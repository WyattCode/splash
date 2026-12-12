#pragma once

// The kernels compiled from runtime/metal/kernels: cuda/generate_kernels.py
// embeds their sources and entries, and each is compiled with NVRTC when first
// asked for (its build is cached on disk under SPLASH_CUDA_CACHE, or
// ~/.cache/splash/cuda).

#include "cuda/Kernels.hpp"

#include <span>
#include <string_view>

namespace splash::cuda {

// A buffer argument of an entry and the Metal index that binds it.
struct MetalSlot {
  uint32_t index;
  SlotKind kind;
};

struct MetalKernelSource {
  const char *name;
  const char *source; // shared by the kernels of one Metal file
  const char *entry;  // this kernel's `splash_<name>`
  std::span<const MetalSlot> slots; // in the entry's parameter order
};

// Defined by the generated file.
[[nodiscard]] std::span<const MetalKernelSource> metalKernelSources() noexcept;

// The kernel `name` specialized by `constants`; null if no source has it.
// Throws metal::MetalBackendError where it does not compile.
[[nodiscard]] const Kernel *compiledKernel(std::string_view name, std::span<const uint32_t> constants);

} // namespace splash::cuda
