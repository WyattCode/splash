// The CUDA form of metal/kernels/shared/row_copy.metal.

#include "cuda/Kernels.hpp"
#include "metal/abi/RowCopy.h"

#include <cuda_bf16.h>

namespace splash::cuda {
namespace {

// One thread per copied value (ops::RowCopy).
__global__ void copy_rows_bf16(const __nv_bfloat16 *source, __nv_bfloat16 *destination,
                               RowCopyParams p) {
  const uint32_t index = blockIdx.x * blockDim.x + threadIdx.x;
  if (index >= p.rows * p.width)
    return;
  const uint32_t row = index / p.width, column = index % p.width;
  destination[static_cast<uint64_t>(p.destination_row + row) * p.destination_stride +
              p.destination_column + column] =
      source[static_cast<uint64_t>(p.source_row + row) * p.source_stride + p.source_column +
             column];
}

} // namespace

cudaError_t launchCopyRowsBf16(const Launch &launch) {
  copy_rows_bf16<<<launch.grid, launch.block, 0, launch.stream>>>(
      launch.pointer<const __nv_bfloat16>(0), launch.pointer<__nv_bfloat16>(1),
      launch.value<RowCopyParams>(2));
  return cudaGetLastError();
}

} // namespace splash::cuda
