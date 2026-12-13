// The GGUF decode GEMM written for CUDA. It takes the names, bindings and
// thread grid of the Metal register tile (kernels/decode/linear_gguf_sgmatrix.metal)
// and replaces it (cuda/generate_kernels.py): emulating the 8x8 simdgroup
// matrices that tile is made of costs a warp dozens of shuffles a multiply.
//
// A threadgroup computes GGUF_TILE_COLUMNS columns of L request lanes of eight
// rows over one K partition. Its two halves of 64 threads take half the
// partition each, a thread one column: it dequantizes the column's weights a
// group of 32 at a time, through the formats of kernels/common/quant_formats.h,
// and multiplies them into 8 L fp32 sums in registers. The activations are the
// Table16 table decode_linear_gguf_prepare writes, which holds a group's 32
// inputs of eight rows in the order a group's chunks hold its weights.
#pragma clang fp reassociate(off)
#include "metal/abi/Gguf.h"
#include "metal/kernels/common/gguf_tile.h"
#include "metal/kernels/common/quant_formats.h"
#include "metal/kernels/common/split_reduce.h"

namespace gguf_cuda {

struct alignas(16) Words {
  uint word[4];
};
constexpr uint kHalf = GGUF_TILE_COLUMNS;

// The eight weights of chunk `ch`, pair p's element e at 2 p + e. s.x and m.x
// are pairs 0 and 1's coefficients, s.y and m.y pairs 2 and 3's.
template <class F>
__device__ __forceinline__ void chunk_weights(typename F::Chunk ch, const QuantCoef &k, const float *lut,
                                              float (&w)[8]) {
  if constexpr (F::Kind == QuantLinear) {
    const uint4 codes = F::codes(ch);
#pragma unroll
    for (uint p = 0; p < 4; ++p) {
      const float s = p < 2 ? k.s.x : k.s.y, m = p < 2 ? k.m.x : k.m.y;
      w[2 * p] = fma(float(int(codes[p] & 0xFFFFu) - int(F::Zero)), s, m);
      w[2 * p + 1] = fma(float(int(codes[p] >> 16) - int(F::Zero)), s, m);
    }
  } else if constexpr (F::Kind == QuantCodebook) {
    const uint indices = F::indices(ch);
#pragma unroll
    for (uint p = 0; p < 4; ++p) {
      const float s = p < 2 ? k.s.x : k.s.y;
      const uint pair = (indices >> (8 * p)) & 0xFFu;
      w[2 * p] = lut[pair & 15] * s;
      w[2 * p + 1] = lut[pair >> 4] * s;
    }
  } else if constexpr (F::Kind == QuantInt8) {
    const uint2 v = F::values(ch);
#pragma unroll
    for (uint p = 0; p < 4; ++p) {
      const float s = p < 2 ? k.s.x : k.s.y;
      const uint pair = (p < 2 ? v.x : v.y) >> (16 * (p & 1));
      w[2 * p] = float(static_cast<signed char>(pair & 0xFFu)) * s;
      w[2 * p + 1] = float(static_cast<signed char>((pair >> 8) & 0xFFu)) * s;
    }
  } else if constexpr (F::Kind == QuantFloat8) {
    const uint2 v = F::values(ch);
#pragma unroll
    for (uint p = 0; p < 4; ++p) {
      const float s = p < 2 ? k.s.x : k.s.y;
      const uint pair = (p < 2 ? v.x : v.y) >> (16 * (p & 1));
      const half2 value = quant_e4m3_pair((pair & 0xFFu) | (pair & 0xFF00u) << 8);
      w[2 * p] = float(value.x) * s;
      w[2 * p + 1] = float(value.y) * s;
    }
  } else if constexpr (F::Kind == QuantFloat16) {
    typedef vec<typename F::Value, 2> Pair;
    const uint4 v = F::values(ch);
#pragma unroll
    for (uint p = 0; p < 4; ++p) {
      const float s = p < 2 ? k.s.x : k.s.y;
      const Pair value = as_type<Pair>(v[p]);
      w[2 * p] = float(value.x) * s;
      w[2 * p + 1] = float(value.y) * s;
    }
  } else {
    const uint2 grid = F::grid(ch);
    const uint signs = F::signs(ch);
#pragma unroll
    for (uint p = 0; p < 4; ++p) {
      const float s = p < 2 ? k.s.x : k.s.y;
      const uint pair = (p < 2 ? grid.x : grid.y) >> (16 * (p & 1));
      const float e0 = float(pair & 0xFFu) * s, e1 = float((pair >> 8) & 0xFFu) * s;
      w[2 * p] = signs >> (2 * p) & 1 ? -e0 : e0;
      w[2 * p + 1] = signs >> (2 * p + 1) & 1 ? -e1 : e1;
    }
  }
}

// Columns p.out_offset + 64 tg.x on of the destination, K partition tg.y of
// p.splits. `halves` holds 8 L GGUF_TILE_COLUMNS sums, `lut` 16 values.
template <class F, uint L, GgufEpilogue Ep, class Out>
__device__ __forceinline__ void decode(const bfloat *table, uchar *w0, uchar *w1, uchar *meta, Out *out,
                                       float *partials, atomic_uint *counters, const bfloat *aux,
                                       const GgufDecodeParams &p, uint2 tg, uint tid, float *halves, float *lut,
                                       uint *arrival) {
  constexpr uint R = 8 * L;
  const uint K = p.input_size, groups = K / 32, splits = p.splits;
  const uint half_index = tid / kHalf, column = tid % kHalf;
  const uint part = tg.y * 2 + half_index, parts = splits * 2;
  const uint g0 = ulong(part) * groups / parts, g1 = ulong(part + 1) * groups / parts;
  const uint units = groups / F::MetaGroups;
  if constexpr (F::Kind == QuantCodebook) {
    if (tid < 16) lut[tid] = float(F::value(tid));
    __syncthreads();
  }

  float acc[R];
#pragma unroll
  for (uint r = 0; r < R; ++r) acc[r] = 0.0f;
  typename F::Meta unit_meta{};
  uint unit = ~0u;
  for (uint g = g0; g < g1; ++g) {
    const ulong at = (ulong(tg.x) * groups + g) * QUANT_TILE_ROWS + column;
    const typename F::Payload payload = F::load(w0 + at * F::P0, w1 + at * F::P1);
    if (g / F::MetaGroups != unit) {
      unit = g / F::MetaGroups;
      unit_meta = F::loadMeta(meta + ((ulong(tg.x) * units + unit) * QUANT_TILE_ROWS + column) * F::MetaBytes);
    }
    QuantCoef k;
    if constexpr (F::ScaleInChunk) k = F::coef(unit_meta, F::chunk(payload, 0));
    else k = F::coef(unit_meta, ushort(g % F::MetaGroups));
#pragma unroll
    for (uint c = 0; c < 4; ++c) {
      float w[8];
      chunk_weights<F>(F::chunk(payload, c), k, lut, w);
#pragma unroll
      for (uint lane = 0; lane < L; ++lane) {
        // The group's 256 values of lane `lane`: [chunk][element][row pair][pair p][row].
        const Words *x = reinterpret_cast<const Words *>(table + (ulong(lane) * K * 8) + ulong(g) * 256 + c * 64);
#pragma unroll
        for (uint e = 0; e < 2; ++e) {
#pragma unroll
          for (uint rows = 0; rows < 4; ++rows) {
            const Words values = x[e * 4 + rows];
            float &first = acc[lane * 8 + 2 * rows], &second = acc[lane * 8 + 2 * rows + 1];
#pragma unroll
            for (uint pair = 0; pair < 4; ++pair) {
              first = fmaf(__int_as_float(values.word[pair] << 16), w[2 * pair + e], first);
              second = fmaf(__int_as_float(values.word[pair] & 0xFFFF0000u), w[2 * pair + e], second);
            }
          }
        }
      }
    }
  }

  if (half_index == 1)
#pragma unroll
    for (uint r = 0; r < R; ++r) halves[r * kHalf + column] = acc[r];
  __syncthreads();
  if (half_index == 0)
#pragma unroll
    for (uint r = 0; r < R; ++r) acc[r] += halves[r * kHalf + column];

  const uint base = p.out_offset + tg.x * GGUF_TILE_COLUMNS + column, stride = p.out_stride;
  if (splits > 1) {
    // Partials [lane][split][8 rows][destination columns], one counter per
    // tile of destination columns, as the Metal tile lays them out.
    atomic_uint *counter = counters + (p.out_offset + tg.x * GGUF_TILE_COLUMNS) / GGUF_TILE_COLUMNS;
    if (half_index == 0)
#pragma unroll
      for (uint r = 0; r < R; ++r)
        partials[((ulong(r / 8) * splits + tg.y) * 8 + r % 8) * stride + base] = acc[r];
    if (!split_arrive_last(counter, splits, tid, arrival)) return;
    if (half_index == 0)
#pragma unroll
      for (uint r = 0; r < R; ++r)
        acc[r] = split_sum(acc[r], tg.y, splits, [&](uint s) {
          return __ldcg(&partials[((ulong(r / 8) * splits + s) * 8 + r % 8) * stride + base]);
        });
    split_release(counter, tid);
  }
  if (half_index == 0)
#pragma unroll
    for (uint r = 0; r < R; ++r) {
      const ulong o = ulong(r) * stride + base;
      out[o] = gguf_epilogue<Ep, Out>(acc[r], aux, o);
    }
}

} // namespace gguf_cuda

#define GGUF_CUDA_KERNEL(Name, F, L, EP, Out)                                                                 \
  kernel void Name(device const bfloat *table [[buffer(0)]], device const float *sums [[buffer(1)]],          \
                   device uchar *w0 [[buffer(2)]], device uchar *w1 [[buffer(3)]],                            \
                   device uchar *meta [[buffer(4)]], device Out *out [[buffer(5)]],                           \
                   device coherent(device) float *partials [[buffer(6)]],                                     \
                   device atomic_uint *counters [[buffer(7)]], device const bfloat *aux [[buffer(8)]],        \
                   constant GgufDecodeParams &p [[buffer(9)]], uint2 tg [[threadgroup_position_in_grid]],     \
                   uint tid [[thread_index_in_threadgroup]]) {                                                \
    threadgroup float halves[8 * L * GGUF_TILE_COLUMNS];                                                      \
    threadgroup float lut[16];                                                                                \
    threadgroup uint arrival;                                                                                 \
    gguf_cuda::decode<F, L, EP>(table, w0, w1, meta, out, partials, counters, aux, p, tg, tid, halves, lut,   \
                                &arrival);                                                                    \
  }
#define GGUF_CUDA_EPILOGUES(F, f, L)                                                                          \
  GGUF_CUDA_KERNEL(gguf_decode_sg_##f##_l##L##_a, F, L, EpNone, bfloat)                                       \
  GGUF_CUDA_KERNEL(gguf_decode_sg_##f##_l##L##_a_f32, F, L, EpNone, float)                                    \
  GGUF_CUDA_KERNEL(gguf_decode_sg_##f##_l##L##_r, F, L, EpResidual, bfloat)                                   \
  GGUF_CUDA_KERNEL(gguf_decode_sg_##f##_l##L##_g, F, L, EpUpWithGate, bfloat)
#define GGUF_CUDA_FORMAT(F, f) \
  GGUF_CUDA_EPILOGUES(F, f, 1) GGUF_CUDA_EPILOGUES(F, f, 2) GGUF_CUDA_EPILOGUES(F, f, 3) GGUF_CUDA_EPILOGUES(F, f, 4)
QUANT_REGISTER_FORMATS(GGUF_CUDA_FORMAT)
#undef GGUF_CUDA_FORMAT
#undef GGUF_CUDA_EPILOGUES
#undef GGUF_CUDA_KERNEL

// Fused projections: up to three column segments, each threadgroup's tile
// decoding its segment's planes and format.
#define GGUF_CUDA_SEGMENT(i, w0, w1, m) \
  device uchar *w0 [[buffer(i)]], device uchar *w1 [[buffer(i + 1)]], device uchar *m [[buffer(i + 2)]]
#define GGUF_CUDA_FUSED(L)                                                                                    \
  kernel void gguf_decode_sg_fused_l##L(                                                                      \
      device const bfloat *table [[buffer(0)]], device const float *sums [[buffer(1)]],                       \
      GGUF_CUDA_SEGMENT(2, w0a, w1a, ma), GGUF_CUDA_SEGMENT(5, w0b, w1b, mb),                                 \
      GGUF_CUDA_SEGMENT(8, w0c, w1c, mc), device bfloat *out [[buffer(11)]],                                  \
      device coherent(device) float *partials [[buffer(12)]], device atomic_uint *counters [[buffer(13)]],    \
      constant GgufDecodeFusedParams &p [[buffer(14)]], uint2 tg [[threadgroup_position_in_grid]],            \
      uint tid [[thread_index_in_threadgroup]]) {                                                             \
    threadgroup float halves[8 * L * GGUF_TILE_COLUMNS];                                                      \
    threadgroup float lut[16];                                                                                \
    threadgroup uint arrival;                                                                                 \
    const uint t0 = p.cols[0] / GGUF_TILE_COLUMNS, t1 = t0 + p.cols[1] / GGUF_TILE_COLUMNS;                   \
    const uint s = tg.x < t0 ? 0 : tg.x < t1 ? 1 : 2;                                                         \
    uchar *w0 = s == 0 ? w0a : s == 1 ? w0b : w0c;                                                            \
    uchar *w1 = s == 0 ? w1a : s == 1 ? w1b : w1c;                                                            \
    uchar *meta = s == 0 ? ma : s == 1 ? mb : mc;                                                             \
    const GgufDecodeParams q{p.input_size, p.splits, p.out_stride, p.offset[s], 0};                           \
    const uint2 local(tg.x - (s == 0 ? 0 : s == 1 ? t0 : t1), tg.y);                                          \
    quant_register_format_switch(p.fmt[s], [&](auto format) {                                                 \
      typedef decltype(format) F;                                                                             \
      gguf_cuda::decode<F, L, EpNone>(table, w0, w1, meta, out, partials, counters, out, q, local, tid,       \
                                      halves, lut, &arrival);                                                 \
    });                                                                                                       \
  }
GGUF_CUDA_FUSED(1)
GGUF_CUDA_FUSED(2)
GGUF_CUDA_FUSED(3)
GGUF_CUDA_FUSED(4)
#undef GGUF_CUDA_FUSED
#undef GGUF_CUDA_SEGMENT
