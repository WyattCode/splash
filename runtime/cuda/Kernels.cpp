#include "cuda/Kernels.hpp"

#include "metal/abi/RowCopy.h"

#include <deque>
#include <stdexcept>
#include <string>

namespace splash::cuda {

// kernels/row_copy.cu
cudaError_t launchCopyRowsBf16(const Launch &launch);

namespace {

constexpr Slot kRowCopy[] = {buffer(), buffer(), params<RowCopyParams>()};

// A deque, so a registration never moves the kernels already found.
std::deque<Kernel> &kernels() {
  static std::deque<Kernel> all{
      {"copy_rows_bf16", kRowCopy, launchCopyRowsBf16},
  };
  return all;
}

} // namespace

const Kernel *findKernel(std::string_view name) noexcept {
  for (const Kernel &kernel : kernels())
    if (kernel.name == name) return &kernel;
  return nullptr;
}

void registerKernel(const Kernel &kernel) {
  if (kernel.name.empty() || !kernel.launch || findKernel(kernel.name))
    throw std::invalid_argument("invalid or repeated CUDA kernel '" + std::string(kernel.name) + "'");
  kernels().push_back(kernel);
}

} // namespace splash::cuda
