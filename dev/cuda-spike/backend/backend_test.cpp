// The CUDA backend through metal/MetalBackend.hpp and CommandGraph, as ops and
// the engine use it. Needs an NVIDIA GPU.

#include "ops/RowCopy.hpp"
#include "test_kernels.hpp"

#include <atomic>
#include <chrono>
#include <cstdio>
#include <cstdlib>
#include <thread>
#include <vector>

using namespace splash;
using namespace splash::metal;

#define CHECK(condition)                                                        \
  do {                                                                          \
    if (!(condition)) {                                                         \
      std::fprintf(stderr, "%s:%d: check failed: %s\n", __FILE__, __LINE__,     \
                   #condition);                                                 \
      std::exit(1);                                                             \
    }                                                                           \
  } while (false)

// The statement throws `Type`, whose message holds `part`.
#define CHECK_THROWS(statement, Type, part)                                     \
  do {                                                                          \
    bool thrown = false;                                                        \
    try {                                                                       \
      statement;                                                                \
    } catch (const Type &failure) {                                             \
      thrown = std::string(failure.what()).find(part) != std::string::npos;     \
      if (!thrown) std::fprintf(stderr, "message: %s\n", failure.what());       \
    }                                                                           \
    CHECK(thrown);                                                              \
  } while (false)

namespace {

constexpr uint32_t kCount = 1000;

uint32_t *words(const MetalBuffer &buffer) { return static_cast<uint32_t *>(buffer.contents()); }

MetalBuffer counters(MetalBackend &backend, uint32_t value = 0) {
  MetalBuffer buffer = backend.allocateBuffer(kCount * 4, BufferStorage::Shared, "counters");
  for (uint32_t i = 0; i < kCount; ++i) words(buffer)[i] = value;
  return buffer;
}

void affine(CommandGraph &graph, const MetalBuffer &buffer, uint32_t multiply, uint32_t add) {
  graph.add("test_affine", {buffer}, AffineParams{kCount, multiply, add},
            {(kCount + 255) / 256, 1, 1});
}

bool all(const MetalBuffer &buffer, uint32_t value) {
  for (uint32_t i = 0; i < kCount; ++i)
    if (words(buffer)[i] != value) return false;
  return true;
}

// Rows copied Shared to Private and back through ops::RowCopy, with offsets on
// both sides; bytes outside the region keep their zeros.
void rowCopy(MetalBackend &backend) {
  constexpr uint32_t rows = 37, width = 61, stride = 128;
  constexpr uint64_t bytes = uint64_t{rows + 5} * stride * 2;
  MetalBuffer source = backend.allocateBuffer(bytes, BufferStorage::Shared, "source");
  MetalBuffer middle = backend.allocateBuffer(bytes, BufferStorage::Private, "middle");
  MetalBuffer back = backend.allocateBuffer(bytes, BufferStorage::Shared, "back");
  CHECK(middle.contents() == nullptr);
  auto *in = static_cast<uint16_t *>(source.contents());
  auto *out = static_cast<uint16_t *>(back.contents());
  for (uint64_t i = 0; i < bytes / 2; ++i) {
    CHECK(out[i] == 0);
    in[i] = static_cast<uint16_t>(i * 40503u + 7u);
  }

  CommandGraph graph;
  ops::RowCopy::add(graph, source, {2, stride, 3}, middle, {1, stride, 9}, rows, width);
  ops::RowCopy::add(graph, middle, {1, stride, 9}, back, {4, stride, 0}, rows, width);
  std::atomic<int> completions{0};
  CommandTicket ticket = backend.submitCommandAsync(graph.command(), [&] { ++completions; });
  CHECK(backend.commandInFlight());
  CHECK_THROWS((void)backend.submitCommandAsync(graph.command()), MetalBackendError, "in flight");
  const CommandTiming timing = ticket.wait();
  CHECK(!backend.commandInFlight());
  CHECK(completions == 1);
  CHECK(timing.wallSeconds > 0.0 && timing.gpuSeconds >= 0.0);

  for (uint32_t row = 0; row < rows + 5; ++row)
    for (uint32_t column = 0; column < stride; ++column) {
      const bool copied = row >= 4 && row < 4 + rows && column < width;
      const uint16_t expected = copied ? in[(row - 4 + 2) * stride + column + 3] : 0;
      CHECK(out[row * stride + column] == expected);
    }
}

// The work before a host step, the step and the work after it run in order.
void hostSteps(MetalBackend &backend) {
  MetalBuffer buffer = counters(backend);
  CommandGraph graph;
  std::atomic<int> thens{0}, timed{0};
  affine(graph, buffer, 1, 3);
  graph.host(
      [buffer] {
        CHECK(all(buffer, 3));
        std::this_thread::sleep_for(std::chrono::milliseconds(20));
        for (uint32_t i = 0; i < kCount; ++i) words(buffer)[i] *= 10;
      },
      [&](const HostStepTiming &timing) {
        CHECK(timing.workSeconds >= 0.02);
        ++timed;
      },
      HostStepGpu::Idle, [&] { ++thens; });
  affine(graph, buffer, 2, 1);
  CommandTicket ticket = backend.submitCommandAsync(graph.command());
  (void)ticket.wait();
  CHECK(all(buffer, 61));
  CHECK(thens == 1 && timed == 1);
}

void hostStepFailure(MetalBackend &backend) {
  MetalBuffer buffer = counters(backend);
  CommandGraph graph;
  std::atomic<bool> later{false};
  affine(graph, buffer, 1, 1);
  graph.host([] { throw std::runtime_error("disk gone"); });
  affine(graph, buffer, 1, 1);
  graph.host([&] { later = true; });
  affine(graph, buffer, 1, 1);
  CommandTicket ticket = backend.submitCommandAsync(graph.command());
  CHECK_THROWS((void)ticket.wait(), MetalBackendError, "disk gone");
  CHECK(!later);
  CHECK(all(buffer, 3)); // the GPU work still ran
  CHECK(backend.healthy() && !backend.commandInFlight());
}

void events(MetalBackend &backend) {
  MetalBuffer buffer = counters(backend);
  SharedEvent reached = backend.newSharedEvent(), gate = backend.newSharedEvent();
  std::atomic<int> notified{0};
  reached.notify(1, [&] { ++notified; });
  CommandGraph graph;
  affine(graph, buffer, 1, 5);
  graph.signal(reached, 1);
  graph.wait(gate, 1);
  affine(graph, buffer, 2, 0);
  CommandTicket ticket = backend.submitCommandAsync(graph.command());
  while (!notified) std::this_thread::yield();
  std::this_thread::sleep_for(std::chrono::milliseconds(50));
  CHECK(!ticket.ready());
  CHECK(all(buffer, 5)); // held at the wait
  gate.signal(1);
  (void)ticket.wait();
  CHECK(all(buffer, 10));
}

void addressTable(MetalBackend &backend) {
  auto tables = std::make_shared<std::vector<MetalBuffer>>();
  MetalBuffer whole = backend.allocateBuffer(3 * kCount * 4, BufferStorage::Shared, "tables",
                                             BufferReach::Addressed);
  for (uint32_t i = 0; i < 3 * kCount; ++i) words(whole)[i] = i;
  for (uint32_t i = 0; i < 3; ++i) tables->push_back(backend.view(whole, i * kCount * 4, kCount * 4));
  CHECK((*tables)[1].gpuAddress() == whole.gpuAddress() + kCount * 4);
  MetalBuffer out = backend.allocateBuffer(kCount * 4, BufferStorage::Shared, "sum");
  CommandGraph graph;
  graph.add("test_table_sum", {out}, SumParams{kCount, 3}, {4, 1, 1});
  graph.addresses(tables);
  (void)backend.submitCommandAsync(graph.command()).wait();
  for (uint32_t i = 0; i < kCount; ++i) CHECK(words(out)[i] == 3 * i + 3 * kCount);
}

void memory(MetalBackend &backend) {
  const uint64_t before = backend.memoryStats().allocatedBytes;
  MetalBuffer buffer = backend.allocateBuffer(100, BufferStorage::Private, "small");
  CHECK(buffer.sizeBytes() == 100 && buffer.allocatedBytes() == 16384);
  CHECK(allocationDelta(before, backend.memoryStats().allocatedBytes) == 16384);
  CHECK_THROWS((void)buffer.gpuAddress(), MetalBackendError, "Addressed");
  MetalBuffer part = backend.view(buffer, 4, 8);
  CHECK_THROWS(backend.releaseMemory(part), MetalBackendError, "base buffer");
  CHECK_THROWS((void)backend.view(buffer, 96, 8), MetalBackendError, "outside");
  backend.releaseMemory(buffer);
  CHECK(backend.memoryStats().allocatedBytes == before);
  CommandGraph graph;
  graph.add("test_affine", {part}, AffineParams{2, 1, 1}, {1, 1, 1});
  CHECK_THROWS((void)backend.submitCommandAsync(graph.command()), MetalBackendError, "released");
  backend.restoreMemory(buffer);
  (void)backend.submitCommandAsync(graph.command()).wait();
  CHECK_THROWS((void)backend.allocateBuffer(1ULL << 45, BufferStorage::Private, "huge"),
               MetalBackendError, "maxBufferLength");
  buffer = {};
  part = {};
  graph = {};
  CHECK(backend.memoryStats().allocatedBytes == before);
  CHECK(backend.memoryStats().peakAllocatedBytes >= before + 16384);
}

void refusals(MetalBackend &backend) {
  MetalBuffer buffer = counters(backend);
  const auto refused = [&](CommandGraph &graph, const char *part) {
    CHECK_THROWS((void)backend.submitCommandAsync(graph.command()), MetalBackendError, part);
    CHECK(backend.healthy() && !backend.commandInFlight());
  };
  CommandGraph unknown;
  unknown.add("no_such_kernel", {buffer}, {1, 1, 1});
  refused(unknown, "no CUDA kernel");
  CHECK_THROWS(backend.preparePipelines(unknown.dispatches()), MetalBackendError, "no_such_kernel");
  CommandGraph missing;
  missing.add("test_affine", {buffer}, {1, 1, 1});
  refused(missing, "unbound");
  CommandGraph wide;
  wide.add("test_affine", {buffer}, AffineParams{1, 1, 1}, {1, 1, 1}, {2048, 1, 1});
  refused(wide, "CUDA block");
  CommandGraph none;
  refused(none, "must contain a dispatch");

  // A second part that is refused leaves the first run and nothing in flight.
  CommandGraph first;
  affine(first, buffer, 1, 4);
  CHECK_THROWS((void)backend.submitCommandPartsAsync(
                   first.command(), [&]() -> Command { return unknown.command(); }),
               MetalBackendError, "no CUDA kernel");
  CHECK(all(buffer, 4) && !backend.commandInFlight() && backend.healthy());

  // And one that is accepted is one command with it.
  CommandGraph second;
  affine(second, buffer, 3, 0);
  (void)backend.submitCommandPartsAsync(first.command(), [&] { return second.command(); }).wait();
  CHECK(all(buffer, 24));

  // A ticket let go waits for its command.
  { CommandTicket dropped = backend.submitCommandAsync(first.command()); }
  CHECK(all(buffer, 28) && !backend.commandInFlight());
}

// A host step that outlives the watchdog fails the backend. Last: the backend
// stays unhealthy.
void watchdog() {
  MetalBackend backend("", kResidencyKeepAliveSeconds, 0.5);
  auto release = std::make_shared<std::atomic<bool>>(false);
  CommandGraph graph;
  MetalBuffer buffer = counters(backend);
  affine(graph, buffer, 1, 1);
  graph.host([release] {
    while (!*release) std::this_thread::sleep_for(std::chrono::milliseconds(5));
  });
  CommandTicket ticket = backend.submitCommandAsync(graph.command());
  CHECK_THROWS((void)ticket.wait(), MetalBackendError, "watchdog");
  CHECK(!backend.healthy() && backend.commandInFlight());
  *release = true;
  CHECK_THROWS((void)backend.submitCommandAsync(graph.command()), MetalBackendError, "unhealthy");
}

// A wait no one signals fails its command after Metal's limit; the backend
// lives on.
void waitTimeout(MetalBackend &backend) {
  MetalBuffer buffer = counters(backend);
  SharedEvent never = backend.newSharedEvent();
  CommandGraph graph;
  graph.wait(never, 1);
  affine(graph, buffer, 1, 1);
  CommandTicket ticket = backend.submitCommandAsync(graph.command());
  CHECK_THROWS((void)ticket.wait(), MetalBackendError, "GPU Timeout");
  CHECK(backend.healthy() && !backend.commandInFlight());
}

// The serving loop's check finds a stuck command, and a shutdown ends a wait.
void stuck(bool shutdown) {
  MetalBackend backend("", kResidencyKeepAliveSeconds, shutdown ? 60.0 : 0.3);
  auto release = std::make_shared<std::atomic<bool>>(false);
  if (shutdown) backend.setWaitInterrupt([] { return true; });
  CommandGraph graph;
  MetalBuffer buffer = counters(backend);
  affine(graph, buffer, 1, 1);
  graph.host([release] {
    while (!*release) std::this_thread::sleep_for(std::chrono::milliseconds(5));
  });
  CommandTicket ticket = backend.submitCommandAsync(graph.command());
  if (shutdown) {
    CHECK_THROWS((void)ticket.wait(), MetalBackendError, "shutdown");
  } else {
    CHECK(backend.healthy());
    std::this_thread::sleep_for(std::chrono::milliseconds(400));
    backend.checkHealth();
    CHECK(!backend.healthy());
    CHECK(backend.unhealthyReason().find("watchdog") != std::string::npos);
    CHECK_THROWS((void)ticket.wait(), MetalBackendError, "watchdog");
  }
  CHECK(!backend.healthy() && backend.commandInFlight());
  *release = true;
}

} // namespace

int main() {
  registerTestKernels();
  const DeviceCapabilities capabilities = probeDeviceCapabilities();
  std::printf("device: %s, %.1f GiB\n", capabilities.deviceName.c_str(),
              static_cast<double>(capabilities.physicalMemoryBytes) / (1ULL << 30));
  {
    MetalBackend backend("");
    rowCopy(backend);
    std::puts("row copy ok");
    hostSteps(backend);
    std::puts("host steps ok");
    hostStepFailure(backend);
    std::puts("host step failure ok");
    events(backend);
    std::puts("events ok");
    addressTable(backend);
    std::puts("address table ok");
    memory(backend);
    std::puts("memory ok");
    refusals(backend);
    std::puts("refusals ok");
    waitTimeout(backend);
    std::puts("wait timeout ok");
  }
  watchdog();
  std::puts("watchdog ok");
  stuck(false);
  std::puts("health check ok");
  stuck(true);
  std::puts("shutdown interrupt ok");
  std::puts("cuda backend test passed");
}
