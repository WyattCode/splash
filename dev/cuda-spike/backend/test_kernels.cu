// Kernels of the backend test alone.

#include "test_kernels.hpp"

#include <cstdint>

namespace {

__global__ void test_affine(uint32_t *values, AffineParams p) {
  const uint32_t index = blockIdx.x * blockDim.x + threadIdx.x;
  if (index < p.count) values[index] = values[index] * p.multiply + p.add;
}

__global__ void test_table_sum(const uint32_t *const *tables, uint32_t *out, SumParams p) {
  const uint32_t index = blockIdx.x * blockDim.x + threadIdx.x;
  if (index >= p.count) return;
  uint32_t sum = 0;
  for (uint32_t table = 0; table < p.buffers; ++table) sum += tables[table][index];
  out[index] = sum;
}

cudaError_t launchAffine(const splash::cuda::Launch &launch) {
  test_affine<<<launch.grid, launch.block, 0, launch.stream>>>(launch.pointer<uint32_t>(0),
                                                               launch.value<AffineParams>(1));
  return cudaGetLastError();
}

// Binds [out, params, table], as CommandGraph::addresses() places the table.
cudaError_t launchTableSum(const splash::cuda::Launch &launch) {
  test_table_sum<<<launch.grid, launch.block, 0, launch.stream>>>(
      launch.pointer<const uint32_t *const>(2), launch.pointer<uint32_t>(0),
      launch.value<SumParams>(1));
  return cudaGetLastError();
}

constexpr splash::cuda::Slot kAffine[] = {splash::cuda::buffer(), splash::cuda::params<AffineParams>()};
constexpr splash::cuda::Slot kSum[] = {splash::cuda::buffer(), splash::cuda::params<SumParams>(),
                                       splash::cuda::table()};

} // namespace

void registerTestKernels() {
  splash::cuda::registerKernel({"test_affine", kAffine, launchAffine});
  splash::cuda::registerKernel({"test_table_sum", kSum, launchTableSum});
}
