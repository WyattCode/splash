// metal/MetalBackend.hpp on CUDA. A build links this file or
// metal/MetalBackend.mm, so ops, model and engine are the same for both.
//
// How Metal's parts map:
// - a command queue is one CUDA stream, and a command a run of work on it;
// - a Shared buffer is pinned host memory the GPU reaches over PCIe, so
//   contents() works as on unified memory; a Private buffer is device memory.
//   Which Shared buffers must move to device memory for speed is P4's to
//   measure;
// - a host step, an event's signal and wait, and a command's completion are
//   host functions on the stream (cudaLaunchHostFunc), which call no CUDA.
//
// Not here: indirect dispatches (only the MoE path uses them), wrapped memory
// (only the Neural Engine's), pipeline statistics and dispatch profiling.

#include "metal/MetalBackend.hpp"

#include "AwakeClock.hpp"
#include "cuda/Kernels.hpp"
#include "metal/CommandWatchdog.hpp"

#include <cuda_runtime.h>

#include <algorithm>
#include <array>
#include <atomic>
#include <cmath>
#include <condition_variable>
#include <cstring>
#include <deque>
#include <future>
#include <limits>
#include <mutex>
#include <thread>
#include <utility>

namespace splash::metal {
namespace {

// Accounting rounds to the 16 KiB page the engine's memory plan predicts
// allocations in.
constexpr uint64_t kAllocationGranule = 16 * 1024;
constexpr uint32_t kMaxBlockThreads = 1024;
constexpr uint64_t kMaxGridX = std::numeric_limits<int32_t>::max();
constexpr uint64_t kMaxGridYZ = 65535;

std::string cudaMessage(const char *what, cudaError_t error) {
  return std::string("CUDA ") + what + " failed: " + cudaGetErrorString(error);
}

void check(cudaError_t error, const char *what) {
  if (error != cudaSuccess)
    throw MetalBackendError(cudaMessage(what, error), error == cudaErrorMemoryAllocation);
}

double nowSeconds() {
  return std::chrono::duration<double>(AwakeClock::now().time_since_epoch()).count();
}

struct Accounting {
  std::atomic<uint64_t> allocated{0};
  std::atomic<uint64_t> peak{0};

  void add(uint64_t bytes) noexcept {
    const uint64_t total = allocated.fetch_add(bytes) + bytes;
    uint64_t seen = peak.load();
    while (seen < total && !peak.compare_exchange_weak(seen, total)) {
    }
  }
  void remove(uint64_t bytes) noexcept { allocated.fetch_sub(bytes); }
};

// One base allocation. Its views share it.
struct Memory {
  std::shared_ptr<Accounting> accounting;
  uint64_t lengthBytes = 0;
  uint64_t accountedBytes = 0;
  BufferStorage storage = BufferStorage::Shared;
  BufferReach reach = BufferReach::Bound;
  std::string label;
  void *host = nullptr;   // Shared only
  void *device = nullptr; // null once released
  bool placed = false;    // Shared, with device its own copy (placeOnDevice)

  Memory() = default;
  Memory(const Memory &) = delete;
  Memory &operator=(const Memory &) = delete;
  ~Memory() { release(); }

  // New memory reads as zeros, as Metal's does. Never call on a callback
  // thread.
  void allocate() {
    const auto refuse = [this](const std::string &why) {
      throw MetalAllocationError("CUDA allocation of " + std::to_string(lengthBytes) + " bytes" +
                                 (label.empty() ? "" : " for " + label) + " " + why);
    };
    if (storage == BufferStorage::Shared) {
      void *memory = nullptr;
      const cudaError_t error =
          cudaHostAlloc(&memory, lengthBytes, cudaHostAllocMapped | cudaHostAllocPortable);
      if (error != cudaSuccess) refuse(cudaMessage("pinned allocation", error));
      std::memset(memory, 0, lengthBytes);
      void *mapped = nullptr;
      const cudaError_t mapping = cudaHostGetDevicePointer(&mapped, memory, 0);
      if (mapping != cudaSuccess) {
        cudaFreeHost(memory);
        refuse(cudaMessage("device mapping", mapping));
      }
      host = memory;
      device = mapped;
    } else {
      // Under Windows an allocation past the free memory succeeds into system
      // memory and runs at a fraction of the speed: refuse it instead.
      size_t available = 0, total = 0;
      check(cudaMemGetInfo(&available, &total), "memory query");
      if (lengthBytes > available) refuse("exceeds what is free on the GPU");
      void *memory = nullptr;
      const cudaError_t error = cudaMalloc(&memory, lengthBytes);
      if (error != cudaSuccess) refuse(cudaMessage("device allocation", error));
      cudaError_t zeroed = cudaMemset(memory, 0, lengthBytes);
      if (zeroed == cudaSuccess) zeroed = cudaStreamSynchronize(cudaStreamLegacy);
      if (zeroed != cudaSuccess) {
        cudaFree(memory);
        refuse(cudaMessage("zeroing", zeroed));
      }
      device = memory;
    }
    accounting->add(accountedBytes);
  }

  void release() noexcept {
    if (!device) return;
    if (storage == BufferStorage::Shared)
      cudaFreeHost(host);
    if (storage != BufferStorage::Shared || placed)
      cudaFree(device);
    host = device = nullptr;
    placed = false;
    accounting->remove(accountedBytes);
  }
};

// Runs notify() callbacks one at a time on a thread of its own.
class EventQueue {
public:
  EventQueue() : state_(std::make_shared<State>()), thread_([state = state_] { run(*state); }) {}
  ~EventQueue() {
    {
      std::lock_guard lock(state_->mutex);
      state_->stopping = true;
    }
    state_->changed.notify_all();
    if (thread_.get_id() == std::this_thread::get_id())
      thread_.detach();
    else
      thread_.join();
  }
  void post(std::function<void()> callback) {
    {
      std::lock_guard lock(state_->mutex);
      state_->callbacks.push_back(std::move(callback));
    }
    state_->changed.notify_all();
  }

private:
  struct State {
    std::mutex mutex;
    std::condition_variable changed;
    std::deque<std::function<void()>> callbacks;
    bool stopping = false;
  };

  static void run(State &state) {
    for (;;) {
      std::function<void()> callback;
      {
        std::unique_lock lock(state.mutex);
        state.changed.wait(lock, [&] { return state.stopping || !state.callbacks.empty(); });
        if (state.callbacks.empty()) return;
        callback = std::move(state.callbacks.front());
        state.callbacks.pop_front();
      }
      callback();
    }
  }

  std::shared_ptr<State> state_;
  std::thread thread_;
};

} // namespace

struct MetalBuffer::Impl {
  std::shared_ptr<Memory> memory;
  uint64_t offsetBytes = 0;
  uint64_t lengthBytes = 0;

  [[nodiscard]] char *devicePointer() const {
    return memory->device ? static_cast<char *>(memory->device) + offsetBytes : nullptr;
  }
};

MetalBuffer::MetalBuffer() = default;
MetalBuffer::~MetalBuffer() = default;
MetalBuffer::MetalBuffer(const MetalBuffer &) = default;
MetalBuffer &MetalBuffer::operator=(const MetalBuffer &) = default;
MetalBuffer::MetalBuffer(MetalBuffer &&) noexcept = default;
MetalBuffer &MetalBuffer::operator=(MetalBuffer &&) noexcept = default;
MetalBuffer::MetalBuffer(std::shared_ptr<Impl> impl) : impl_(std::move(impl)) {}

MetalBuffer::operator bool() const noexcept { return impl_ != nullptr; }
uint64_t MetalBuffer::sizeBytes() const noexcept { return impl_ ? impl_->lengthBytes : 0; }
uint64_t MetalBuffer::allocatedBytes() const noexcept {
  return impl_ ? impl_->memory->accountedBytes : 0;
}
BufferStorage MetalBuffer::storage() const noexcept {
  return impl_ ? impl_->memory->storage : BufferStorage::Shared;
}
void *MetalBuffer::contents() const noexcept {
  if (!impl_ || !impl_->memory->host) return nullptr;
  return static_cast<char *>(impl_->memory->host) + impl_->offsetBytes;
}
uint64_t MetalBuffer::gpuAddress() const {
  if (impl_ && impl_->memory->reach != BufferReach::Addressed)
    throw MetalBackendError("only a buffer allocated BufferReach::Addressed has a GPU address");
  return impl_ ? reinterpret_cast<uint64_t>(impl_->devicePointer()) : 0;
}
bool MetalBuffer::sameView(const MetalBuffer &other) const noexcept {
  if (impl_ == other.impl_) return true;
  return impl_ && other.impl_ && impl_->memory == other.impl_->memory &&
         impl_->offsetBytes == other.impl_->offsetBytes &&
         impl_->lengthBytes == other.impl_->lengthBytes;
}

struct SharedEvent::Impl {
  std::shared_ptr<EventQueue> queue;
  std::mutex mutex;
  uint64_t value = 0;
  std::vector<std::pair<uint64_t, std::function<void()>>> waiting;

  void raise(uint64_t to) noexcept {
    std::vector<std::function<void()>> due;
    {
      std::lock_guard lock(mutex);
      if (to <= value) return;
      value = to;
      const auto met = std::stable_partition(
          waiting.begin(), waiting.end(), [to](const auto &entry) { return entry.first > to; });
      for (auto entry = met; entry != waiting.end(); ++entry) due.push_back(std::move(entry->second));
      waiting.erase(met, waiting.end());
    }
    for (auto &callback : due) queue->post(std::move(callback));
  }
};

SharedEvent::SharedEvent() = default;
SharedEvent::~SharedEvent() = default;
SharedEvent::SharedEvent(const SharedEvent &) = default;
SharedEvent &SharedEvent::operator=(const SharedEvent &) = default;
SharedEvent::SharedEvent(SharedEvent &&) noexcept = default;
SharedEvent &SharedEvent::operator=(SharedEvent &&) noexcept = default;
SharedEvent::SharedEvent(std::shared_ptr<Impl> impl) : impl_(std::move(impl)) {}

SharedEvent::operator bool() const noexcept { return impl_ != nullptr; }
void *SharedEvent::nativeHandle() const noexcept { return impl_.get(); }
void SharedEvent::signal(uint64_t value) const noexcept {
  if (impl_) impl_->raise(value);
}
void SharedEvent::notify(uint64_t value, std::function<void()> callback) const {
  if (!impl_) throw MetalBackendError("an empty shared event cannot notify");
  {
    std::lock_guard lock(impl_->mutex);
    if (impl_->value < value) {
      impl_->waiting.emplace_back(value, std::move(callback));
      return;
    }
  }
  impl_->queue->post(std::move(callback));
}

namespace {

// What the backend and its commands share.
struct Core {
  cudaStream_t stream = nullptr;
  std::shared_ptr<Accounting> accounting = std::make_shared<Accounting>();
  std::atomic<uint64_t> devicePeak{0};
  std::atomic<bool> inFlight{false};
  std::atomic<bool> healthy{true};
  std::mutex mutex; // the reason, the watchdog
  std::string reason;
  CommandWatchdog watchdog;
  std::function<bool()> shuttingDown;

  explicit Core(double timeoutSeconds) : watchdog(timeoutSeconds) {}

  void unhealthy(const std::string &why) {
    std::lock_guard lock(mutex);
    if (healthy.exchange(false)) reason = why;
  }
  void progress(uint64_t sequence) {
    std::lock_guard lock(mutex);
    watchdog.progress(sequence, nowSeconds());
  }
  bool expired() {
    std::lock_guard lock(mutex);
    return watchdog.expired(nowSeconds());
  }
};

} // namespace

struct CommandTicket::State {
  // A host step, or an event's signal or wait, as its host function reads it.
  struct Step {
    State *state = nullptr;
    EventStep step;
    double workSeconds = 0.0;
  };

  std::shared_ptr<Core> core;
  uint64_t sequence = 0;
  std::deque<Step> steps; // stable addresses
  std::vector<MetalBuffer> retained;
  std::vector<void *> tables; // pinned address tables
  cudaEvent_t begin = nullptr;
  cudaEvent_t end = nullptr;
  AwakeClock::time_point started{};
  CommandCompletion completion;

  std::mutex mutex;
  std::condition_variable changed;
  bool completed = false;
  std::string error;
  // The device stopped the stream: host functions still queued may run later or
  // never, so the state is kept.
  bool lost = false;
  double wallSeconds = 0.0;
  // Set on the stream's callback thread alone.
  bool skipHostSteps = false;

  ~State() {
    for (void *table : tables) cudaFreeHost(table);
    if (begin) cudaEventDestroy(begin);
    if (end) cudaEventDestroy(end);
  }

  void fail(const std::string &why) {
    std::lock_guard lock(mutex);
    if (error.empty()) error = why;
  }

  // Marks the command done and tells the host; once. Touches nothing of this
  // state after `completed` is visible, so a waiter may then destroy it.
  void finish() {
    CommandCompletion notify;
    std::shared_ptr<Core> shared = core;
    {
      std::lock_guard lock(mutex);
      if (completed) return;
      completed = true;
      wallSeconds = millisecondsSince(started) / 1000.0;
      notify = std::move(completion);
      {
        std::lock_guard guard(shared->mutex);
        shared->watchdog.complete(sequence);
      }
      changed.notify_all();
    }
    if (!notify) return;
    try {
      notify();
    } catch (const std::exception &failure) {
      shared->unhealthy(std::string("command completion threw: ") + failure.what());
    }
  }

  // Tells the host of a command whose host functions may never run.
  void lose(const std::string &why) {
    CommandCompletion notify;
    {
      std::lock_guard lock(mutex);
      if (completed || lost) return;
      lost = true;
      if (error.empty()) error = why;
      notify = std::move(completion);
      changed.notify_all();
    }
    if (notify) notify();
  }

  // Waits for the command; false once it is given up: by the watchdog, by a
  // shutdown or because the device stopped the stream.
  bool await(bool interruptible) {
    for (;;) {
      {
        std::unique_lock lock(mutex);
        changed.wait_until(lock, AwakeClock::now() + std::chrono::seconds(1),
                           [&] { return completed || lost; });
        if (lost) return false;
        if (completed) return true;
      }
      if (interruptible && core->shuttingDown && core->shuttingDown()) {
        core->unhealthy("the wait for a command was interrupted by shutdown");
        return false;
      }
      // A device fault stops the stream, whose host functions may not run.
      const cudaError_t status = cudaStreamQuery(core->stream);
      if (status != cudaSuccess && status != cudaErrorNotReady) {
        core->unhealthy(cudaMessage("command", status));
        return false;
      }
      if (core->expired()) {
        core->unhealthy("command watchdog: no progress within the command timeout");
        return false;
      }
    }
  }

  static void CUDART_CB runStep(void *argument);
  static void CUDART_CB runCompletion(void *argument);

  // Keeps a command the backend gave up for the life of the process: the GPU may
  // still use its memory, and the stream may still call its host functions. The
  // backend stays busy with it.
  static void abandon(std::shared_ptr<State> state) {
    static std::mutex keeping;
    static auto *kept = new std::vector<std::shared_ptr<State>>;
    std::lock_guard lock(keeping);
    kept->push_back(std::move(state));
  }

  // Ends a command its ticket lets go unconsumed.
  static void retire(std::shared_ptr<State> state) noexcept {
    if (!state) return;
    const std::shared_ptr<Core> owner = state->core;
    if (!state->await(false)) {
      abandon(std::move(state));
      return;
    }
    state.reset();
    owner->inFlight = false;
  }
};

void CUDART_CB CommandTicket::State::runStep(void *argument) {
  Step &step = *static_cast<Step *>(argument);
  State &state = *step.state;
  EventStep &event = step.step;
  switch (event.kind) {
  case EventStep::Kind::Signal:
    event.event.signal(event.value);
    break;
  case EventStep::Kind::Wait: {
    const auto met = std::make_shared<std::promise<void>>();
    std::future<void> arrived = met->get_future();
    event.event.notify(event.value, [met] { met->set_value(); });
    if (arrived.wait_until(AwakeClock::now() + supervision::kGpuWaitLimit) !=
        std::future_status::ready) {
      state.fail("Caused GPU Timeout Error: a command's event wait was not met");
      state.skipHostSteps = true;
    }
    break;
  }
  case EventStep::Kind::Host: {
    if (state.skipHostSteps) break;
    state.core->progress(state.sequence);
    const auto start = AwakeClock::now();
    try {
      if (event.work) event.work();
      step.workSeconds = millisecondsSince(start) / 1000.0;
    } catch (const std::exception &failure) {
      state.fail(std::string("host step failed: ") + failure.what());
      state.skipHostSteps = true;
      break;
    }
    state.core->progress(state.sequence);
    try {
      if (event.then) event.then();
    } catch (const std::exception &failure) {
      state.core->unhealthy(std::string("a host step's then threw: ") + failure.what());
    }
    break;
  }
  }
}

void CUDART_CB CommandTicket::State::runCompletion(void *argument) {
  State &state = *static_cast<State *>(argument);
  bool failed = false;
  {
    std::lock_guard lock(state.mutex);
    failed = !state.error.empty();
  }
  if (!failed) {
    for (Step &step : state.steps) {
      if (step.step.kind != EventStep::Kind::Host || !step.step.timed) continue;
      try {
        // The stream does not report when the work around a step ran.
        step.step.timed({0.0, step.workSeconds, 0.0});
      } catch (const std::exception &failure) {
        state.core->unhealthy(std::string("a host step's timing threw: ") + failure.what());
      }
    }
  }
  state.finish();
}

CommandTicket::CommandTicket() = default;
CommandTicket::CommandTicket(std::shared_ptr<State> state) : state_(std::move(state)) {}
CommandTicket::CommandTicket(CommandTicket &&) noexcept = default;

CommandTicket::~CommandTicket() { State::retire(std::move(state_)); }

CommandTicket &CommandTicket::operator=(CommandTicket &&other) noexcept {
  if (this == &other) return *this;
  State::retire(std::move(state_));
  state_ = std::move(other.state_);
  return *this;
}

bool CommandTicket::ready() const noexcept {
  if (!state_) return false;
  std::lock_guard lock(state_->mutex);
  return state_->completed || state_->lost;
}

CommandTiming CommandTicket::wait() {
  if (!state_) throw MetalBackendError("CUDA command ticket is empty");
  std::shared_ptr<State> state = std::move(state_);
  const std::shared_ptr<Core> core = state->core;
  if (!state->await(true)) {
    State::abandon(std::move(state));
    std::lock_guard lock(core->mutex);
    throw MetalBackendError(core->reason);
  }
  CommandTiming timing;
  timing.wallSeconds = state->wallSeconds;
  std::string error;
  {
    std::lock_guard lock(state->mutex);
    error = state->error;
  }
  if (error.empty()) {
    float milliseconds = 0.0F;
    if (cudaEventElapsedTime(&milliseconds, state->begin, state->end) == cudaSuccess)
      timing.gpuSeconds = milliseconds / 1000.0;
  }
  state.reset();
  core->inFlight = false;
  if (!error.empty()) throw MetalBackendError(error);
  return timing;
}

struct MetalBackend::Impl {
  std::shared_ptr<Core> core;
  std::shared_ptr<EventQueue> events = std::make_shared<EventQueue>();
  DeviceCapabilities capabilities;
  std::function<void()> guard;
  std::atomic<bool> stopped{false};
  std::weak_ptr<CommandTicket::State> current;
  std::mutex currentMutex;
  uint64_t sequence = 0;

  [[nodiscard]] bool owns(const MetalBuffer::Impl *buffer) const {
    return buffer && buffer->memory->accounting == core->accounting;
  }

  // A buffer a dispatch may use now; `what` names the use for the refusal.
  [[nodiscard]] const void *resolve(const MetalBuffer::Impl *buffer, const std::string &what) const {
    if (!buffer) throw MetalBackendError(what + " is empty");
    if (!owns(buffer)) throw MetalBackendError(what + " belongs to another backend");
    const void *pointer = buffer->devicePointer();
    if (!pointer) throw MetalBackendError(what + " is released memory");
    return pointer;
  }
};

namespace {

// A dispatch checked and resolved: what is left can only fail in the driver.
struct Prepared {
  const cuda::Kernel *kernel = nullptr;
  const ComputeDispatch *dispatch = nullptr;
  std::vector<const void *> bindings;
  // The table slot's addresses, written to pinned memory when queued.
  size_t tableSlot = 0;
  std::vector<const void *> addresses;
};

uint64_t product(const DispatchSize &size) { return size.x * size.y * size.z; }

} // namespace

DeviceCapabilities probeDeviceCapabilities() {
  int device = 0;
  check(cudaGetDevice(&device), "device query");
  cudaDeviceProp properties{};
  check(cudaGetDeviceProperties(&properties, device), "device properties query");
  DeviceCapabilities capabilities;
  capabilities.deviceName = properties.name;
  // The planner reads these as one memory the GPU and the engine share; on a
  // discrete card they are the card's (P4: plan the two apart).
  capabilities.physicalMemoryBytes = properties.totalGlobalMem;
  capabilities.recommendedMaxWorkingSetBytes = properties.totalGlobalMem;
  capabilities.maxBufferLengthBytes = properties.totalGlobalMem;
  capabilities.maxThreadgroupMemoryBytes = properties.sharedMemPerBlock;
  capabilities.maxThreadgroupWidth = static_cast<uint64_t>(properties.maxThreadsPerBlock);
  capabilities.hasUnifiedMemory = false;
  return capabilities;
}

// metallibPath is unused: the kernels are compiled into the program.
MetalBackend::MetalBackend(std::string, double residencyKeepAliveSeconds,
                           double commandTimeoutSeconds)
    : impl_(std::make_unique<Impl>()) {
  if (!(residencyKeepAliveSeconds > 0.0))
    throw MetalBackendError("residency keep-alive must be positive");
  impl_->core = std::make_shared<Core>(commandTimeoutSeconds);
  impl_->capabilities = probeDeviceCapabilities();
  check(cudaStreamCreateWithFlags(&impl_->core->stream, cudaStreamNonBlocking), "stream creation");
}

MetalBackend::~MetalBackend() {
  // The stream stays for a command given up: its work may still be queued.
  if (impl_->core->healthy && !impl_->core->inFlight) cudaStreamDestroy(impl_->core->stream);
}

void MetalBackend::setOperationGuard(std::function<void()> guard) { impl_->guard = std::move(guard); }
void MetalBackend::setWaitInterrupt(std::function<bool()> shuttingDown) {
  impl_->core->shuttingDown = std::move(shuttingDown);
}
void MetalBackend::checkOperation() const {
  if (impl_->guard) impl_->guard();
}
void MetalBackend::stop() noexcept { impl_->stopped = true; }
const DeviceCapabilities &MetalBackend::capabilities() const noexcept { return impl_->capabilities; }

MetalBuffer MetalBackend::reserveBuffer(uint64_t bytes, BufferStorage storage,
                                        std::string_view label, BufferReach reach) {
  checkOperation();
  if (!bytes) throw MetalBackendError("buffer size must be positive");
  if (bytes > impl_->capabilities.maxBufferLengthBytes)
    throw MetalBackendError("buffer exceeds maxBufferLength");
  auto memory = std::make_shared<Memory>();
  memory->accounting = impl_->core->accounting;
  memory->lengthBytes = bytes;
  memory->accountedBytes = (bytes + kAllocationGranule - 1) / kAllocationGranule * kAllocationGranule;
  memory->storage = storage;
  memory->reach = reach;
  memory->label = label;
  return MetalBuffer(std::make_shared<MetalBuffer::Impl>(
      MetalBuffer::Impl{std::move(memory), 0, bytes}));
}

MetalBuffer MetalBackend::allocateBuffer(uint64_t bytes, BufferStorage storage,
                                         std::string_view label, BufferReach reach) {
  MetalBuffer buffer = reserveBuffer(bytes, storage, label, reach);
  buffer.impl_->memory->allocate();
  return buffer;
}

MetalBuffer MetalBackend::wrapSharedMemory(void *, uint64_t, std::shared_ptr<void>,
                                           std::string_view) {
  throw MetalBackendError("the CUDA backend does not wrap another owner's memory");
}

MetalBuffer MetalBackend::view(const MetalBuffer &base, uint64_t offsetBytes,
                               uint64_t lengthBytes) const {
  if (!base.impl_) throw MetalBackendError("cannot view an empty buffer");
  if (!impl_->owns(base.impl_.get())) throw MetalBackendError("buffer belongs to another backend");
  if (!lengthBytes || offsetBytes > base.impl_->lengthBytes ||
      lengthBytes > base.impl_->lengthBytes - offsetBytes)
    throw MetalBackendError("view of " + std::to_string(lengthBytes) + " bytes at " +
                            std::to_string(offsetBytes) + " is outside its " +
                            std::to_string(base.impl_->lengthBytes) + "-byte buffer");
  return MetalBuffer(std::make_shared<MetalBuffer::Impl>(MetalBuffer::Impl{
      base.impl_->memory, base.impl_->offsetBytes + offsetBytes, lengthBytes}));
}

SharedEvent MetalBackend::newSharedEvent() {
  auto event = std::make_shared<SharedEvent::Impl>();
  event->queue = impl_->events;
  return SharedEvent(std::move(event));
}

void MetalBackend::releaseMemory(const MetalBuffer &buffer) {
  if (!impl_->owns(buffer.impl_.get())) throw MetalBackendError("buffer is not a buffer of this backend");
  Memory &memory = *buffer.impl_->memory;
  if (buffer.impl_->offsetBytes || buffer.impl_->lengthBytes != memory.lengthBytes)
    throw MetalBackendError("a view's memory is its base buffer's");
  if (impl_->core->inFlight) throw MetalBackendError("cannot release memory with a command in flight");
  if (!memory.device) throw MetalBackendError("buffer memory is already released");
  memory.release();
}

void MetalBackend::restoreMemory(const MetalBuffer &buffer) {
  if (!impl_->owns(buffer.impl_.get())) throw MetalBackendError("buffer is not a buffer of this backend");
  Memory &memory = *buffer.impl_->memory;
  if (memory.device) throw MetalBackendError("buffer memory is not released");
  memory.allocate();
}

void MetalBackend::placeOnDevice(const MetalBuffer &buffer) {
  if (!impl_->owns(buffer.impl_.get())) throw MetalBackendError("buffer is not a buffer of this backend");
  Memory &memory = *buffer.impl_->memory;
  if (buffer.impl_->offsetBytes || buffer.impl_->lengthBytes != memory.lengthBytes)
    throw MetalBackendError("a view's memory is its base buffer's");
  if (memory.storage != BufferStorage::Shared || memory.reach != BufferReach::Bound)
    throw MetalBackendError("only a Bound Shared buffer moves to GPU memory");
  if (impl_->core->inFlight) throw MetalBackendError("cannot move memory with a command in flight");
  if (!memory.device) throw MetalBackendError("buffer memory is released");
  if (memory.placed) return;
  const auto refuse = [&memory](const std::string &why) {
    throw MetalAllocationError("CUDA allocation of " + std::to_string(memory.lengthBytes) + " bytes" +
                               (memory.label.empty() ? "" : " for " + memory.label) + " " + why);
  };
  size_t available = 0, total = 0;
  check(cudaMemGetInfo(&available, &total), "memory query");
  if (memory.lengthBytes > available) refuse("exceeds what is free on the GPU");
  void *copy = nullptr;
  const cudaError_t error = cudaMalloc(&copy, memory.lengthBytes);
  if (error != cudaSuccess) refuse(cudaMessage("device allocation", error));
  cudaError_t copied = cudaMemcpy(copy, memory.host, memory.lengthBytes, cudaMemcpyHostToDevice);
  if (copied == cudaSuccess) copied = cudaStreamSynchronize(cudaStreamLegacy);
  if (copied != cudaSuccess) {
    cudaFree(copy);
    refuse(cudaMessage("copy to the GPU", copied));
  }
  memory.device = copy;
  memory.placed = true;
}

void MetalBackend::readDevice(const MetalBuffer &buffer, void *to) const {
  if (!impl_->owns(buffer.impl_.get())) throw MetalBackendError("buffer is not a buffer of this backend");
  check(cudaMemcpy(to, buffer.impl_->devicePointer(), buffer.impl_->lengthBytes, cudaMemcpyDeviceToHost),
        "copy from the GPU");
}

void MetalBackend::writeDevice(const MetalBuffer &buffer, const void *from) const {
  if (!impl_->owns(buffer.impl_.get())) throw MetalBackendError("buffer is not a buffer of this backend");
  check(cudaMemcpy(buffer.impl_->devicePointer(), from, buffer.impl_->lengthBytes, cudaMemcpyHostToDevice),
        "copy to the GPU");
}

void MetalBackend::copyBytes(const MetalBuffer &to, uint64_t toOffset, const MetalBuffer &from, uint64_t fromOffset,
                             uint64_t bytes) {
  const auto holds = [bytes](const MetalBuffer &buffer, uint64_t offset) {
    return buffer && buffer.impl_->memory->device && offset <= buffer.impl_->lengthBytes &&
           bytes <= buffer.impl_->lengthBytes - offset;
  };
  if (!holds(to, toOffset) || !holds(from, fromOffset)) throw MetalBackendError("copy outside a buffer");
  if (!bytes) return;
  check(cudaMemcpy(to.impl_->devicePointer() + toOffset, from.impl_->devicePointer() + fromOffset, bytes,
                   cudaMemcpyDefault),
        "copy");
  // A copy between two places in GPU memory returns before it is done.
  check(cudaStreamSynchronize(cudaStreamLegacy), "copy");
}

void MetalBackend::zeroBytes(const MetalBuffer &buffer) {
  if (!buffer || !buffer.impl_->memory->device) throw MetalBackendError("cannot zero released memory");
  check(cudaMemset(buffer.impl_->devicePointer(), 0, buffer.impl_->lengthBytes), "zeroing");
  check(cudaStreamSynchronize(cudaStreamLegacy), "zeroing");
}

// Every allocation is resident here, so there is nothing to declare: only the
// same refusals.
void MetalBackend::setTableReach(const MetalBuffer &table, std::span<const MetalBuffer> reached) {
  if (!impl_->owns(table.impl_.get())) throw MetalBackendError("buffer is not a buffer of this backend");
  if (table.impl_->memory->storage != BufferStorage::Shared)
    throw MetalBackendError("only a Shared buffer holds addresses the host writes");
  for (const MetalBuffer &buffer : reached) {
    if (!impl_->owns(buffer.impl_.get())) throw MetalBackendError("buffer is not a buffer of this backend");
    if (buffer.impl_->memory->reach != BufferReach::Addressed)
      throw MetalBackendError("only a buffer allocated BufferReach::Addressed is reached by address");
  }
}

CommandTiming MetalBackend::submit(const ComputeDispatch &dispatch) {
  return submitCommandAsync(std::span<const ComputeDispatch>(&dispatch, 1)).wait();
}

CommandTicket MetalBackend::submitCommandAsync(std::span<const ComputeDispatch> dispatches,
                                               CommandCompletion completion) {
  return submitCommandAsync(Command{dispatches, {}}, std::move(completion));
}

CommandTicket MetalBackend::submitCommandAsync(const Command &command, CommandCompletion completion) {
  return submitCommandPartsAsync(command, {}, std::move(completion));
}

CommandTicket MetalBackend::submitCommandPartsAsync(const Command &first,
                                                    const std::function<Command()> &rest,
                                                    CommandCompletion completion) {
  Core &core = *impl_->core;
  if (!core.healthy) throw MetalBackendError("CUDA backend is unhealthy: " + unhealthyReason());
  if (impl_->stopped) throw MetalBackendError("CUDA backend is stopping");
  if (core.inFlight) throw MetalBackendError("a command is already in flight");
  checkOperation();
  if (rest && !first.events.empty())
    throw MetalBackendError("a command's first part has no event steps");

  // Checks and resolves one part; nothing is queued if it throws.
  const auto prepare = [this](const Command &command) {
    if (command.dispatches.empty()) throw MetalBackendError("a command must contain a dispatch");
    size_t previous = 0;
    for (const EventStep &step : command.events) {
      if (step.before < previous || step.before > command.dispatches.size())
        throw MetalBackendError("event steps are out of dispatch order");
      previous = step.before;
      if (step.kind != EventStep::Kind::Host) {
        if (!step.event) throw MetalBackendError("an event step needs an event");
        if (step.beside || !step.writes.empty())
          throw MetalBackendError("only a host step has beside dispatches and writes buffers");
      } else if (step.beside > command.dispatches.size() - step.before) {
        throw MetalBackendError("a host step's beside dispatches run past its command");
      }
    }
    std::vector<Prepared> prepared;
    prepared.reserve(command.dispatches.size());
    for (const ComputeDispatch &dispatch : command.dispatches) {
      const std::string &name = dispatch.pipelineName;
      const auto refuse = [&name](const std::string &why) {
        throw MetalBackendError("dispatch '" + name + "' " + why);
      };
      Prepared &out = prepared.emplace_back();
      out.dispatch = &dispatch;
      out.kernel = cuda::findKernel(name, dispatch.constants);
      if (!out.kernel) refuse("names no CUDA kernel");
      if (dispatch.indirectThreadgroups.buffer) refuse("is indirect, which the CUDA backend does not run yet");
      const DispatchSize &grid = dispatch.threadgroups, &block = dispatch.threadsPerThreadgroup;
      if (!grid.x || !grid.y || !grid.z || !block.x || !block.y || !block.z) refuse("has an empty grid");
      if (grid.x > kMaxGridX || grid.y > kMaxGridYZ || grid.z > kMaxGridYZ) refuse("has too large a grid");
      if (block.x > kMaxBlockThreads || block.y > kMaxBlockThreads || block.z > kMaxBlockThreads ||
          product(block) > kMaxBlockThreads)
        refuse("has more threads per threadgroup than a CUDA block holds");

      const std::span<const cuda::Slot> slots = out.kernel->slots;
      out.bindings.assign(slots.size(), nullptr);
      std::vector<bool> bound(slots.size(), false);
      for (size_t i = 0; i < slots.size(); ++i) bound[i] = slots[i].kind == cuda::SlotKind::Unused;
      const auto slot = [&](uint32_t index, cuda::SlotKind kind) {
        if (index >= slots.size() || slots[index].kind != kind)
          refuse("binds what its kernel does not take at index " + std::to_string(index));
        if (bound[index]) refuse("binds index " + std::to_string(index) + " twice");
        bound[index] = true;
      };
      for (const BufferBinding &binding : dispatch.buffers) {
        slot(binding.index, cuda::SlotKind::Buffer);
        out.bindings[binding.index] = impl_->resolve(
            binding.buffer.impl_.get(), "dispatch '" + name + "' buffer " + std::to_string(binding.index));
      }
      for (const BytesBinding &binding : dispatch.bytes) {
        slot(binding.index, cuda::SlotKind::Bytes);
        if (!binding.data || binding.sizeBytes != slots[binding.index].bytes)
          refuse("binds " + std::to_string(binding.sizeBytes) + " parameter bytes, its kernel takes " +
                 std::to_string(slots[binding.index].bytes));
        out.bindings[binding.index] = binding.data;
      }
      if (dispatch.addresses.buffers) {
        slot(dispatch.addresses.index, cuda::SlotKind::Table);
        out.tableSlot = dispatch.addresses.index;
        for (const MetalBuffer &buffer : *dispatch.addresses.buffers)
          out.addresses.push_back(
              impl_->resolve(buffer.impl_.get(), "dispatch '" + name + "' table entry"));
      }
      if (std::find(bound.begin(), bound.end(), false) != bound.end())
        refuse("leaves a binding of its kernel unbound");
    }
    return prepared;
  };

  std::vector<Prepared> prepared = prepare(first);

  auto state = std::make_shared<CommandTicket::State>();
  state->core = impl_->core;
  state->sequence = ++impl_->sequence;
  state->completion = std::move(completion);
  check(cudaEventCreate(&state->begin), "event creation");
  check(cudaEventCreate(&state->end), "event creation");

  const auto retain = [&state](const Command &command) {
    for (const ComputeDispatch &dispatch : command.dispatches) {
      for (const BufferBinding &binding : dispatch.buffers) state->retained.push_back(binding.buffer);
      if (dispatch.addresses.buffers)
        state->retained.insert(state->retained.end(), dispatch.addresses.buffers->begin(),
                               dispatch.addresses.buffers->end());
    }
    for (const EventStep &step : command.events)
      state->retained.insert(state->retained.end(), step.writes.begin(), step.writes.end());
  };

  const auto launch = [&](const Prepared &one) {
    const ComputeDispatch &dispatch = *one.dispatch;
    std::vector<const void *> bindings = one.bindings;
    if (!one.addresses.empty()) {
      void *table = nullptr;
      const size_t bytes = one.addresses.size() * sizeof(void *);
      check(cudaHostAlloc(&table, bytes, cudaHostAllocMapped), "address table allocation");
      state->tables.push_back(table);
      std::memcpy(table, one.addresses.data(), bytes);
      void *mapped = nullptr;
      check(cudaHostGetDevicePointer(&mapped, table, 0), "address table mapping");
      bindings[one.tableSlot] = mapped;
    }
    const auto dimensions = [](const DispatchSize &size) {
      return dim3(static_cast<unsigned>(size.x), static_cast<unsigned>(size.y),
                  static_cast<unsigned>(size.z));
    };
    const cuda::Launch arguments{core.stream, dimensions(dispatch.threadgroups),
                                 dimensions(dispatch.threadsPerThreadgroup), bindings,
                                 dispatch.constants, one.kernel};
    check(one.kernel->launch(arguments), "kernel launch");
  };

  // Queues one checked part. A host step's beside dispatches go before it: they
  // touch nothing its work reads or writes, so either order gives the same
  // result (running them at the same time needs a second stream).
  const auto queue = [&](const Command &command, const std::vector<Prepared> &dispatches) {
    retain(command);
    size_t next = 0;
    for (const EventStep &event : command.events) {
      const size_t until = event.before + (event.kind == EventStep::Kind::Host ? event.beside : 0);
      for (; next < until; ++next) launch(dispatches[next]);
      CommandTicket::State::Step &step = state->steps.emplace_back();
      step.state = state.get();
      step.step = event;
      check(cudaLaunchHostFunc(core.stream, CommandTicket::State::runStep, &step), "host step");
    }
    for (; next < dispatches.size(); ++next) launch(dispatches[next]);
  };

  core.inFlight = true;
  state->started = AwakeClock::now();
  {
    std::lock_guard lock(core.mutex);
    core.watchdog.start(state->sequence, nowSeconds());
  }

  // Ends what was queued after a failure, then lets the command go.
  const auto drain = [&] {
    if (cudaStreamSynchronize(core.stream) != cudaSuccess) {
      core.unhealthy("the stream failed after a command could not be queued");
      CommandTicket::State::abandon(std::move(state));
      return;
    }
    state.reset();
    core.inFlight = false;
  };

  std::exception_ptr refused;
  try {
    check(cudaEventRecord(state->begin, core.stream), "event record");
    queue(first, prepared);
    if (rest) {
      Command second;
      std::vector<Prepared> more;
      try {
        second = rest();
        more = prepare(second);
      } catch (...) {
        refused = std::current_exception();
      }
      if (!refused) queue(second, more);
    }
    if (!refused) {
      check(cudaEventRecord(state->end, core.stream), "event record");
      check(cudaLaunchHostFunc(core.stream, CommandTicket::State::runCompletion, state.get()),
            "completion");
    }
  } catch (const std::exception &failure) {
    core.unhealthy(failure.what());
    drain();
    throw;
  }
  if (refused) {
    drain();
    std::rethrow_exception(refused);
  }
  {
    std::lock_guard lock(impl_->currentMutex);
    impl_->current = state;
  }
  return CommandTicket(std::move(state));
}

void MetalBackend::preparePipelines(std::span<const ComputeDispatch> dispatches) {
  for (const ComputeDispatch &dispatch : dispatches)
    if (!cuda::findKernel(dispatch.pipelineName, dispatch.constants))
      throw MetalBackendError("dispatch '" + dispatch.pipelineName + "' names no CUDA kernel");
}

// Kernels are compiled ahead of time: no pipeline is ever created while serving.
void MetalBackend::beginServing() noexcept {}
uint64_t MetalBackend::pipelinesCreatedWhileServing() const noexcept { return 0; }

MetalMemoryStats MetalBackend::memoryStats() const noexcept {
  MetalMemoryStats stats;
  stats.allocatedBytes = impl_->core->accounting->allocated;
  stats.peakAllocatedBytes = impl_->core->accounting->peak;
  // CUDA reports the whole card's use, other processes included, so the
  // process's own is what this backend holds; the driver's overhead is not
  // counted.
  stats.deviceCurrentAllocatedBytes = stats.allocatedBytes;
  uint64_t seen = impl_->core->devicePeak.load();
  while (seen < stats.allocatedBytes &&
         !impl_->core->devicePeak.compare_exchange_weak(seen, stats.allocatedBytes)) {
  }
  stats.devicePeakAllocatedBytes = std::max(seen, stats.peakAllocatedBytes);
  return stats;
}
MetalMemoryStats MetalBackend::refreshMemoryStats() const noexcept { return memoryStats(); }
void MetalBackend::restartPeaks() noexcept {
  const uint64_t now = impl_->core->accounting->allocated;
  impl_->core->accounting->peak = now;
  impl_->core->devicePeak = now;
}

bool MetalBackend::commandInFlight() const noexcept { return impl_->core->inFlight; }
bool MetalBackend::healthy() const noexcept { return impl_->core->healthy; }

void MetalBackend::checkHealth() {
  Core &core = *impl_->core;
  if (!core.inFlight) return;
  std::shared_ptr<CommandTicket::State> state;
  {
    std::lock_guard lock(impl_->currentMutex);
    state = impl_->current.lock();
  }
  if (!state) return;
  {
    std::lock_guard lock(state->mutex);
    if (state->completed || state->lost) return;
  }
  const cudaError_t status = cudaStreamQuery(core.stream);
  if (status != cudaSuccess && status != cudaErrorNotReady) {
    core.unhealthy(cudaMessage("command", status));
    state->lose(cudaMessage("command", status));
  } else if (core.expired()) {
    core.unhealthy("command watchdog: no progress within the command timeout");
  }
}

std::string MetalBackend::unhealthyReason() const {
  std::lock_guard lock(impl_->core->mutex);
  return impl_->core->reason;
}

} // namespace splash::metal
