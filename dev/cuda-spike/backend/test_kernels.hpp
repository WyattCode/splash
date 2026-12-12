#pragma once

#include "cuda/Kernels.hpp"

#include <cstdint>

struct AffineParams {
  uint32_t count;
  uint32_t multiply;
  uint32_t add;
};

struct SumParams {
  uint32_t count;
  uint32_t buffers;
};

void registerTestKernels();
