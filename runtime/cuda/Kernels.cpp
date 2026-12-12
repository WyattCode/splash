#include "cuda/Kernels.hpp"

#include "cuda/MetalKernels.hpp"

#include <deque>
#include <stdexcept>
#include <string>

namespace splash::cuda {
namespace {

// Kernels written for CUDA. A deque, so a registration never moves the ones
// already found.
std::deque<Kernel> &registered() {
  static std::deque<Kernel> all;
  return all;
}

const Kernel *findRegistered(std::string_view name) noexcept {
  for (const Kernel &kernel : registered())
    if (kernel.name == name) return &kernel;
  return nullptr;
}

} // namespace

const Kernel *findKernel(std::string_view name, std::span<const uint32_t> constants) {
  if (const Kernel *kernel = findRegistered(name)) return kernel;
  return compiledKernel(name, constants);
}

void registerKernel(const Kernel &kernel) {
  if (kernel.name.empty() || !kernel.launch || findRegistered(kernel.name))
    throw std::invalid_argument("invalid or repeated CUDA kernel '" + std::string(kernel.name) + "'");
  registered().push_back(kernel);
}

} // namespace splash::cuda
