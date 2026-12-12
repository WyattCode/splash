#pragma once

// The CUDA kernels, under the names ops give their Metal pipelines, and what a
// dispatch binds to them. CudaBackend.cpp checks a dispatch against its
// kernel's slots before anything is queued, so a launcher only launches.

#include <cuda_runtime.h>

#include <cstddef>
#include <cstdint>
#include <span>
#include <string_view>

namespace splash::cuda {

// What a kernel takes at one Metal binding index.
enum class SlotKind : uint8_t {
  Buffer, // a device pointer
  Bytes,  // a parameter struct of `bytes` bytes, passed by value
  Table,  // the device pointers of an address table (metal::AddressTable)
};

struct Slot {
  SlotKind kind = SlotKind::Buffer;
  uint32_t bytes = 0; // of a Bytes slot
};

constexpr Slot buffer() { return {SlotKind::Buffer, 0}; }
template <class Params> constexpr Slot params() { return {SlotKind::Bytes, sizeof(Params)}; }
constexpr Slot table() { return {SlotKind::Table, 0}; }

// One dispatch as its launcher reads it.
struct Launch {
  cudaStream_t stream = nullptr;
  dim3 grid;  // Metal's threadgroups
  dim3 block; // Metal's threads per threadgroup
  // By binding index: a buffer's or table's device pointer, or the bytes of a
  // parameter struct, valid while the launcher runs.
  std::span<const void *const> bindings;
  std::span<const uint32_t> constants; // Metal's function constants

  template <class T> T *pointer(size_t index) const {
    return static_cast<T *>(const_cast<void *>(bindings[index]));
  }
  template <class T> const T &value(size_t index) const {
    return *static_cast<const T *>(bindings[index]);
  }
};

using Launcher = cudaError_t (*)(const Launch &);

struct Kernel {
  std::string_view name;
  std::span<const Slot> slots; // index 0 up
  Launcher launch = nullptr;
};

// Null for a name no kernel has.
[[nodiscard]] const Kernel *findKernel(std::string_view name) noexcept;
// Adds a kernel, such as a test's; its name and slots must outlive every
// backend. Called before the first backend submits.
void registerKernel(const Kernel &kernel);

} // namespace splash::cuda
