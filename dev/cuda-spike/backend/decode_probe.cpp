// Runs a reference prompt through the engine on the CUDA backend and writes the
// logits it computes, in the reference's format (dev/cuda-spike/
// reference_logits.cpp): the last ROWS positions before END, each row the
// vocabulary's fp32 values for one position, forced to the prompt's ids.
// The benchmark dev/benchmarks/teacher_logits.mm does the same on a Mac.
//
// usage: decode-probe MODEL_ROOT TOKENS.u32 OUTPUT_DIR END ROWS
// ROWS 1 prefills only; otherwise ROWS - 1 is a multiple of the draft's block.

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
#include <stdexcept>
#include <string>
#include <variant>
#include <vector>

using namespace splash;
using namespace splash::engine;

namespace {

constexpr uint32_t kRows = model::ExecutionLimits::draftQueryRows;

void require(bool met, const std::string &what) {
  if (!met) throw std::runtime_error(what);
}

std::vector<uint32_t> readTokens(const std::filesystem::path &path) {
  std::ifstream file(path, std::ios::binary | std::ios::ate);
  require(static_cast<bool>(file), "cannot read " + path.string());
  const auto bytes = static_cast<size_t>(file.tellg());
  std::vector<uint32_t> tokens(bytes / sizeof(uint32_t));
  file.seekg(0);
  file.read(reinterpret_cast<char *>(tokens.data()), static_cast<std::streamsize>(bytes));
  return tokens;
}

} // namespace

int main(int argc, char **argv) {
  if (argc != 6) {
    std::fprintf(stderr, "usage: decode-probe MODEL_ROOT TOKENS.u32 OUTPUT_DIR END ROWS\n");
    return 2;
  }
  try {
    const std::filesystem::path root(argv[1]), tokenFile(argv[2]), output(argv[3]);
    const std::vector<uint32_t> tokens = readTokens(tokenFile);
    const uint32_t end = static_cast<uint32_t>(std::stoul(argv[4]));
    const uint32_t rows = static_cast<uint32_t>(std::stoul(argv[5]));
    require(rows && end < tokens.size() && rows <= end && (rows - 1) % kRows == 0, "no such window");

    const model::ModelDescriptor descriptor = model::inspectModelRoot(root);
    metal::MetalBackend backend("");
    model::ModelLoadOptions loadOptions;
    loadOptions.readers = std::make_shared<model::SsdReaders>(model::kSsdReaders);
    model::LoadedModel model = model::loadModel(backend, root, descriptor, loadOptions);
    ops::ExecutionPlans operators(backend.capabilities(), descriptor.activations());
    const uint32_t vocabulary =
        std::visit([](const auto &layout) { return layout.vocabularySize; }, model.descriptor.target);

    const kv::Layout kvLayout = model.targetKvLayout(kv::Format::Int8);
    const uint32_t extentPages = kvLayout.maximumExtentPages();
    const uint32_t lanePages = (end + kRows + kv::kPageTokens - 1) / kv::kPageTokens;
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

    const uint32_t start = end - (rows - 1);
    const std::span<const uint32_t> all(tokens);
    const std::span<const uint32_t> prompt = all.first(start);
    const std::span<const uint32_t> forced = all.subspan(start, rows);
    uint32_t sentinel = vocabulary - 1;
    while (std::ranges::find(forced, sentinel) != forced.end()) --sentinel;
    constexpr uint64_t id = 1;
    EngineRequest request;
    request.id = id;
    request.prompt.assign(prompt.begin(), prompt.end());
    request.maxNewTokens = rows + 2 * kRows;
    ThinkingBudget budget{0, {forced.begin(), forced.end()}, sentinel};
    budget.end.push_back(sentinel);
    require(!budget.unusable(), "the forced ids cannot form a thinking end");
    request.thinkingBudget = std::move(budget);
    executor.beginColdRequest(request.modelView(), 0);

    std::filesystem::create_directories(output);
    const std::filesystem::path path =
        output / (tokenFile.stem().string() + "-" + std::to_string(end) + ".f32");
    std::ofstream logits(path, std::ios::binary);
    const auto put = [&](std::span<const float> row) {
      logits.write(reinterpret_cast<const char *>(row.data()), static_cast<std::streamsize>(vocabulary * sizeof(float)));
    };

    const auto started = AwakeClock::now();
    const uint32_t chunk = executor.commandLimits().commandRows;
    uint32_t first = 0;
    for (uint32_t offset = 0; offset < start;) {
      const uint32_t count = std::min(chunk, start - offset);
      BatchPlan plan{.kind = WorkKind::Prefill, .items = {{id, count, offset}}, .decodeStage = DecodeStage::Regular};
      ModelBatchItem item{id, offset, count, pageTable, 1};
      item.windowTables = windowTables;
      item.inputTokens = prompt.subspan(offset, count);
      const std::vector<ModelStepResult> results = executor.prefill(plan, std::span(&item, 1));
      require(results.size() == 1 && results[0].failure.empty() && results[0].consumedPromptTokens == count,
              "prefill failed: " + (results.empty() ? std::string("no result") : results[0].failure));
      offset += count;
      if (results[0].firstToken) first = *results[0].firstToken;
    }
    put(model::RuntimeInstrumentation::lastLogits(executor, 0).first(vocabulary));
    std::printf("prefill of %u ids in %.1f s: first token %u, the reference's %u (%s)\n", start,
                millisecondsSince(started) / 1000.0, first, forced[0], first == forced[0] ? "same" : "DIFFERENT");
    std::fflush(stdout);

    const auto decoding = AwakeClock::now();
    uint32_t position = start;
    for (uint32_t cycle = 0; cycle < (rows - 1) / kRows; ++cycle) {
      BatchPlan plan{.kind = WorkKind::Decode, .items = {{id, 0}}, .decodeStage = DecodeStage::Regular};
      ModelBatchItem item{id, position, 0, pageTable, 1};
      item.windowTables = windowTables;
      const std::vector<ModelStepResult> results = executor.decode(plan, std::span(&item, 1));
      require(results.size() == 1 && results[0].failure.empty(),
              "decode failed: " + (results.empty() ? std::string("no result") : results[0].failure));
      require(results[0].outputTokens.size() == kRows &&
                  std::ranges::equal(results[0].outputTokens, all.subspan(position, kRows)),
              "decode cycle " + std::to_string(cycle) + " did not retain the forced ids");
      const std::span<const float> computed = model::RuntimeInstrumentation::lastLogits(executor, 0);
      for (uint32_t row = 0; row < kRows; ++row) put(computed.subspan(uint64_t{row} * vocabulary, vocabulary));
      position += kRows;
    }
    if (rows > 1)
      std::printf("decoded %u ids in %.1f s\n", rows - 1, millisecondsSince(decoding) / 1000.0);
    executor.end(id);
    require(static_cast<bool>(logits), "cannot write " + path.string());
    std::printf("wrote %s\n", path.c_str());
  } catch (const std::exception &failure) {
    std::fprintf(stderr, "stopped: %s\n", failure.what());
    return 1;
  }
  return 0;
}
