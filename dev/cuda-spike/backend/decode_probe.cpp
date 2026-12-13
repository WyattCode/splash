// Runs the reference prompts through the engine on the CUDA backend and writes
// the logits it computes, in the reference's files (dev/cuda-spike/
// reference_logits.cpp), for compare_logits.cpp to grade: a prompt is
// prefilled, then decoded in the draft's cycles with every id forced to the
// reference's. The Mac's dev/benchmarks/teacher_logits.mm does the same.
//
// usage: decode-probe [--free] MODEL_ROOT REFERENCE_DIR OUTPUT_DIR [NAME...]
// Runs the prompts of REFERENCE_DIR/manifest.tsv, or only those named. With
// --free nothing is forced or written: the engine generates greedily, and what
// its draft proposed and had accepted is reported.

#include "engine/MemoryGovernor.hpp"
#include "engine/Types.hpp"
#include "metal/MetalBackend.hpp"
#include "model/ModelFactory.hpp"
#include "model/QwenState.hpp"
#include "model/Runtime.hpp"
#include "model/RuntimeInstrumentation.hpp"
#include "model/SsdReaders.hpp"
#include "ops/PageStorage.hpp"
#include "AwakeClock.hpp"

#include <algorithm>
#include <cstdio>
#include <filesystem>
#include <fstream>
#include <sstream>
#include <stdexcept>
#include <string>
#include <string_view>
#include <variant>
#include <vector>

using namespace splash;
using namespace splash::engine;

namespace {

constexpr uint32_t kRows = model::ExecutionLimits::draftQueryRows;

void require(bool met, const std::string &what) {
  if (!met) throw std::runtime_error(what);
}

// One prompt of the manifest: its ids, then the reference's `rows` ids.
struct Prompt {
  std::string name;
  uint32_t length = 0, rows = 0;
  std::vector<uint32_t> tokens;
  // The draft's cycles that reach the last row, and the position past them.
  [[nodiscard]] uint32_t cycles() const { return (rows - 1 + kRows - 1) / kRows; }
  [[nodiscard]] uint32_t end() const { return length + cycles() * kRows; }
};

std::vector<Prompt> readPrompts(const std::filesystem::path &reference, std::span<char *const> names) {
  std::ifstream manifest(reference / "manifest.tsv");
  std::string line;
  require(static_cast<bool>(std::getline(manifest, line)), "cannot read the manifest");
  std::vector<Prompt> prompts;
  while (std::getline(manifest, line)) {
    Prompt prompt;
    std::istringstream(line) >> prompt.name >> prompt.length >> prompt.rows;
    if (!names.empty() && std::ranges::none_of(names, [&](const char *name) { return prompt.name == name; }))
      continue;
    const std::filesystem::path path = reference / (prompt.name + ".u32");
    std::ifstream file(path, std::ios::binary | std::ios::ate);
    require(static_cast<bool>(file), "cannot read " + path.string());
    prompt.tokens.resize(static_cast<size_t>(file.tellg()) / sizeof(uint32_t));
    file.seekg(0);
    file.read(reinterpret_cast<char *>(prompt.tokens.data()),
              static_cast<std::streamsize>(prompt.tokens.size() * sizeof(uint32_t)));
    require(prompt.length && prompt.rows && prompt.tokens.size() >= size_t{prompt.length} + prompt.rows - 1,
            path.string() + " is shorter than its rows");
    // The last cycle may run past the reference's ids: what it is forced to
    // there changes no row that is written.
    const uint32_t padding = prompt.tokens.back();
    prompt.tokens.resize(prompt.end() + 1, padding);
    prompts.push_back(std::move(prompt));
  }
  require(!prompts.empty(), "no prompt to run");
  return prompts;
}

} // namespace

int main(int argc, char **argv) {
  const bool generates = argc > 1 && std::string_view(argv[1]) == "--free";
  if (generates) {
    --argc;
    ++argv;
  }
  if (argc < 4) {
    std::fprintf(stderr, "usage: decode-probe [--free] MODEL_ROOT REFERENCE_DIR OUTPUT_DIR [NAME...]\n");
    return 2;
  }
  try {
    const std::filesystem::path root(argv[1]), reference(argv[2]), output(argv[3]);
    const std::vector<Prompt> prompts = readPrompts(reference, {argv + 4, argv + argc});

    const model::ModelDescriptor descriptor = model::inspectModelRoot(root);
    // The watchdog's usual bound is for kernels tuned to run fast; a long
    // prefill through the emulated matrix operations outlasts it.
    metal::MetalBackend backend("", metal::kResidencyKeepAliveSeconds, 3600.0);
    model::ModelLoadOptions loadOptions;
    loadOptions.readers = std::make_shared<model::SsdReaders>(model::kSsdReaders);
    model::LoadedModel model = model::loadModel(backend, root, descriptor, loadOptions);
    ops::ExecutionPlans operators(backend.capabilities(), descriptor.activations());
    const uint32_t vocabulary =
        std::visit([](const auto &layout) { return layout.vocabularySize; }, model.descriptor.target);

    const kv::Layout kvLayout = model.targetKvLayout(kv::Format::Int8);
    const uint32_t extentPages = kvLayout.maximumExtentPages();
    const uint32_t longest = std::ranges::max(prompts, {}, &Prompt::end).end();
    const uint32_t lanePages = (longest + kRows + kv::kPageTokens - 1) / kv::kPageTokens;
    const uint32_t pageCount = (lanePages * kvLayout.blockPages() + extentPages - 1) / extentPages * extentPages;
    MemoryGovernor governor(backend, backend.capabilities().recommendedMaxWorkingSetBytes, 1, 1, queryHostMemory, 0);
    const MemoryGovernor::Scope run(governor, governor.ledger().open({.cls = ClaimClass::Floor}));
    kv::PageStorage pages(backend, governor.allocationAdmission(), kvLayout, pageCount, extentPages);
    for (uint32_t extent = 0; extent < pageCount / extentPages; ++extent)
      require(static_cast<bool>(pages.allocateExtent(extent)), "could not allocate the KV extents");
    model::QwenStateStorage states(backend, governor.allocationAdmission(),
                                   model.stateLayout(ops::GdnStateFormat::Float32), nullptr);
    model::RuntimeContext context{backend, model, pages, states, operators};
    context.verifyRows = model::VerifyRows::All;
    model::Runtime executor(context);

    std::vector<uint32_t> pageTable(lanePages);
    for (uint32_t page = 0; page < lanePages; ++page) pageTable[page] = page;
    std::vector<std::vector<uint32_t>> windowTables(kvLayout.blockPages() - 1);
    for (uint32_t table = 0; table < windowTables.size(); ++table)
      for (uint32_t page = 0; page < lanePages; ++page)
        windowTables[table].push_back(page + (table + 1) * lanePages);

    std::filesystem::create_directories(output);
    uint64_t id = 0, allCycles = 0, allIds = 0, allDrafted = 0, allAccepted = 0;
    for (const Prompt &prompt : prompts) {
      ++id;
      const uint32_t start = prompt.length;
      const std::span<const uint32_t> all(prompt.tokens);
      const std::span<const uint32_t> forced = all.subspan(start);
      uint32_t sentinel = vocabulary - 1;
      while (std::ranges::find(forced, sentinel) != forced.end()) --sentinel;
      EngineRequest request;
      request.id = id;
      request.prompt.assign(all.begin(), all.begin() + start);
      request.maxNewTokens = generates ? prompt.rows : static_cast<uint32_t>(forced.size()) + 2 * kRows;
      if (!generates) {
        ThinkingBudget budget{0, {forced.begin(), forced.end()}, sentinel};
        budget.end.push_back(sentinel);
        require(!budget.unusable(), "the forced ids cannot form a thinking end");
        request.thinkingBudget = std::move(budget);
      }
      executor.beginColdRequest(request.modelView(), 0);

      const std::filesystem::path path =
          output / (prompt.name + "-" + std::to_string(start + prompt.rows - 1) + ".f32");
      std::ofstream logits;
      if (!generates) logits.open(path, std::ios::binary);
      uint32_t written = 0;
      const auto put = [&](std::span<const float> row) {
        if (generates || written == prompt.rows) return;
        logits.write(reinterpret_cast<const char *>(row.data()),
                     static_cast<std::streamsize>(vocabulary * sizeof(float)));
        ++written;
      };

      const auto started = AwakeClock::now();
      const uint32_t chunk = executor.commandLimits().commandRows;
      for (uint32_t offset = 0; offset < start;) {
        const uint32_t count = std::min(chunk, start - offset);
        BatchPlan plan{.kind = WorkKind::Prefill, .items = {{id, count, offset}}, .decodeStage = DecodeStage::Regular};
        ModelBatchItem item{id, offset, count, pageTable, 1};
        item.windowTables = windowTables;
        item.inputTokens = all.subspan(offset, count);
        const std::vector<ModelStepResult> results = executor.prefill(plan, std::span(&item, 1));
        require(results.size() == 1 && results[0].failure.empty() && results[0].consumedPromptTokens == count,
                "prefill failed: " + (results.empty() ? std::string("no result") : results[0].failure));
        offset += count;
      }
      put(model::RuntimeInstrumentation::lastLogits(executor, 0).first(vocabulary));
      const double prefillSeconds = millisecondsSince(started) / 1000.0;

      const auto decoding = AwakeClock::now();
      uint32_t position = start;
      std::vector<uint32_t> generated;
      uint32_t cycles = 0, drafted = 0, accepted = 0;
      for (bool finished = false; generates && !finished && generated.size() < prompt.rows; ++cycles) {
        BatchPlan plan{.kind = WorkKind::Decode, .items = {{id, 0}}, .decodeStage = DecodeStage::Regular};
        ModelBatchItem item{id, position, 0, pageTable, 1};
        item.windowTables = windowTables;
        const std::vector<ModelStepResult> results = executor.decode(plan, std::span(&item, 1));
        require(results.size() == 1 && results[0].failure.empty() && !results[0].outputTokens.empty(),
                "decode failed: " + (results.empty() ? std::string("no result") : results[0].failure));
        const ModelStepResult &step = results[0];
        generated.insert(generated.end(), step.outputTokens.begin(), step.outputTokens.end());
        position += static_cast<uint32_t>(step.outputTokens.size()) - step.outputTokensWithoutKv;
        drafted += step.draftedTokens;
        accepted += step.acceptedDraftTokens;
        finished = step.finished;
      }
      for (uint32_t cycle = 0; !generates && cycle < prompt.cycles(); ++cycle) {
        BatchPlan plan{.kind = WorkKind::Decode, .items = {{id, 0}}, .decodeStage = DecodeStage::Regular};
        ModelBatchItem item{id, position, 0, pageTable, 1};
        item.windowTables = windowTables;
        const std::vector<ModelStepResult> results = executor.decode(plan, std::span(&item, 1));
        require(results.size() == 1 && results[0].failure.empty(),
                "decode failed: " + (results.empty() ? std::string("no result") : results[0].failure));
        // A reference that ends in an end-of-turn id stops the request in its
        // last cycle, which still computes every row.
        const std::vector<uint32_t> &emitted = results[0].outputTokens;
        require(!emitted.empty() && (emitted.size() == kRows || cycle + 1 == prompt.cycles()) &&
                    std::ranges::equal(emitted, all.subspan(position, emitted.size())),
                "decode cycle " + std::to_string(cycle) + " did not retain the forced ids: " +
                    std::to_string(emitted.size()) + " emitted");
        const std::span<const float> computed = model::RuntimeInstrumentation::lastLogits(executor, 0);
        for (uint32_t row = 0; row < kRows; ++row) put(computed.subspan(uint64_t{row} * vocabulary, vocabulary));
        position += kRows;
      }
      const double decodeSeconds = millisecondsSince(decoding) / 1000.0;
      executor.end(id);
      if (generates) {
        const auto reference = all.subspan(start, std::min<size_t>(prompt.rows, generated.size()));
        const size_t same = std::ranges::mismatch(generated, reference).in1 - generated.begin();
        std::printf("%-22s %3zu ids in %3u cycles (%.2f per cycle), draft %4u of %4u accepted (%.0f%%), "
                    "same as the reference for %zu; %.1f s\n",
                    prompt.name.c_str(), generated.size(), cycles, double(generated.size()) / cycles, accepted,
                    drafted, drafted ? 100.0 * accepted / drafted : 0.0, same, decodeSeconds);
        std::fflush(stdout);
        allCycles += cycles;
        allIds += generated.size();
        allDrafted += drafted;
        allAccepted += accepted;
        continue;
      }
      require(written == prompt.rows && static_cast<bool>(logits.flush()), "cannot write " + path.string());
      std::printf("%-22s prompt %5u prefill %7.1f s, %3u ids decoded in %7.1f s\n", prompt.name.c_str(), start,
                  prefillSeconds, prompt.cycles() * kRows, decodeSeconds);
      std::fflush(stdout);
    }
    if (generates)
      std::printf("total: %.2f ids per cycle, %.0f%% of the draft accepted\n", double(allIds) / allCycles,
                  allDrafted ? 100.0 * double(allAccepted) / double(allDrafted) : 0.0);
  } catch (const std::exception &failure) {
    std::fprintf(stderr, "stopped: %s\n", failure.what());
    return 1;
  }
  return 0;
}
