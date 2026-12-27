#pragma once
// tela-rocm (new file): RDNA3/RDNA4 (gfx11/gfx12, wave32) WMMA wrappers and wave32 emulation fallback.
//
// v_wmma_i32_16x16x16_iu8 register layout on gfx1201 (non-replicated):
//   A (16 x 16 int8, row-major): lane l holds row l%16, K bytes [8*(l/16), 8*(l/16)+8)  (2 VGPRs)
//   B (16 x 16 int8, stored N x K): lane l holds column l%16, the same K bytes          (2 VGPRs)
//   D (16 x 16 int32): lane l, element v holds row 8*(l/16)+v, column l%16             (8 VGPRs)
//
// v_wmma_*_16x16x16_*_w32 register layout on gfx11 (half-wave replicated):
//   A (16 x 16): lane l holds row l%16, ALL 16 K elements (lanes 0..15 and 16..31 duplicate each other)
//   B (16 x 16, N x K): lane l holds column l%16, ALL 16 K elements
//   D (16 x 16): lane l, element v holds row 2*v+(l/16), column l%16                   (8 VGPRs)
#include "tela_hip/runtime.h"

namespace tela_hip::wmma {

typedef int v2i __attribute__((ext_vector_type(2)));
typedef int v4i __attribute__((ext_vector_type(4)));
typedef int v8i __attribute__((ext_vector_type(8)));
typedef float v8f __attribute__((ext_vector_type(8)));
typedef __bf16 v8bf __attribute__((ext_vector_type(8)));
typedef __bf16 v16bf __attribute__((ext_vector_type(16)));
typedef _Float16 v8h __attribute__((ext_vector_type(8)));
typedef _Float16 v16h __attribute__((ext_vector_type(16)));

// Row index within a 16x16 WMMA accumulator tile for lane l and element v (0..7).
__device__ __forceinline__ int d_row(int lane, int v) {
#if defined(TELA_HIP_GFX11)
  return 2 * v + (lane >> 4);
#else
  return 8 * (lane >> 4) + v;
#endif
}

__device__ __forceinline__ v2i lds_v2i(const void* p) { return *static_cast<const v2i*>(p); }
// 8-byte LDS read at a 32-bit shared-window offset (the value __cvta_generic_to_shared returns).
__device__ __forceinline__ v2i lds_v2i(std::uint32_t addr) { return *static_cast<const v2i*>(tela_hip_shared_ptr(addr)); }

// 16-byte aligned LDS read.
__device__ __forceinline__ v4i lds_v4i(const void* p) { return *static_cast<const v4i*>(p); }
__device__ __forceinline__ v4i lds_v4i(std::uint32_t addr) { return *static_cast<const v4i*>(tela_hip_shared_ptr(addr)); }

// 8-byte aligned fallback for 16-byte LDS reads.
__device__ __forceinline__ v4i lds_v4i_u8(const void* p) {
  const auto* q = static_cast<const v2i*>(p);
  const v2i lo = q[0], hi = q[1];
  return v4i{lo[0], lo[1], hi[0], hi[1]};
}

#if defined(TELA_HIP_GFX11)
// Native RDNA3 (gfx11, wave32) half-wave-replicated WMMA wrappers.
// Guarded by TELA_HIP_GFX11 so host-pass parsing sees the signatures; builtins run only on TELA_HIP_DEV_GFX11 device pass.
__device__ __forceinline__ v8i mma_s8(v4i a, v4i b, v8i c) {
#if defined(TELA_HIP_DEV_GFX11)
  return __builtin_amdgcn_wmma_i32_16x16x16_iu8_w32(true, a, true, b, c, false);
#else
  (void)a; (void)b; return c;
#endif
}

__device__ __forceinline__ v8i mma_s8u8(v4i a, v4i b, v8i c) {
#if defined(TELA_HIP_DEV_GFX11)
  return __builtin_amdgcn_wmma_i32_16x16x16_iu8_w32(true, a, false, b, c, false);
#else
  (void)a; (void)b; return c;
#endif
}

__device__ __forceinline__ v8i mma_u8s8(v4i a, v4i b, v8i c) {
#if defined(TELA_HIP_DEV_GFX11)
  return __builtin_amdgcn_wmma_i32_16x16x16_iu8_w32(false, a, true, b, c, false);
#else
  (void)a; (void)b; return c;
#endif
}

__device__ __forceinline__ v8f mma_bf16(v16bf a, v16bf b, v8f c) {
#if defined(TELA_HIP_DEV_GFX11)
  return __builtin_amdgcn_wmma_f32_16x16x16_bf16_w32(a, b, c);
#else
  (void)a; (void)b; return c;
#endif
}

__device__ __forceinline__ v8f mma_f16(v16h a, v16h b, v8f c) {
#if defined(TELA_HIP_DEV_GFX11)
  return __builtin_amdgcn_wmma_f32_16x16x16_f16_w32(a, b, c);
#else
  (void)a; (void)b; return c;
#endif
}

// Gather even (lanes 0..15) and odd (lanes 16..31) packed u8x4 pairs into a half-wave-replicated v4i [r0..r15].
__device__ __forceinline__ v4i pack_v4i_from_even_odd(int own0, int own1, int lane) {
  const int other0 = __shfl_xor(own0, 16);
  const int other1 = __shfl_xor(own1, 16);
  const bool odd = (lane >> 4) != 0;
  const unsigned e0 = static_cast<unsigned>(odd ? other0 : own0);
  const unsigned o0 = static_cast<unsigned>(odd ? own0 : other0);
  const unsigned e1 = static_cast<unsigned>(odd ? other1 : own1);
  const unsigned o1 = static_cast<unsigned>(odd ? own1 : other1);
#if defined(TELA_HIP_DEV_GFX11)
  return v4i{int(__builtin_amdgcn_perm(o0, e0, 0x05010400u)),
             int(__builtin_amdgcn_perm(o0, e0, 0x07030602u)),
             int(__builtin_amdgcn_perm(o1, e1, 0x05010400u)),
             int(__builtin_amdgcn_perm(o1, e1, 0x07030602u))};
#else
  (void)e0; (void)o0; (void)e1; (void)o1; return v4i{};
#endif
}
#endif

#if defined(TELA_HIP_DEV_GFX12)
// D += A (signed int8) x B (signed int8); the int32 accumulator wraps like mma.sync without .satfinite.
__device__ __forceinline__ v8i mma_s8(v2i a, v2i b, v8i c) {
  return __builtin_amdgcn_wmma_i32_16x16x16_iu8_w32_gfx12(true, a, true, b, c, false);
}

// D += A (signed int8) x B (unsigned int8), e.g. V^T x P^T with softmax probabilities quantized to u8.
__device__ __forceinline__ v8i mma_s8u8(v2i a, v2i b, v8i c) {
  return __builtin_amdgcn_wmma_i32_16x16x16_iu8_w32_gfx12(true, a, false, b, c, false);
}

// D += A (unsigned int8) x B (signed int8), e.g. P x V with P quantized to u8.
__device__ __forceinline__ v8i mma_u8s8(v2i a, v2i b, v8i c) {
  return __builtin_amdgcn_wmma_i32_16x16x16_iu8_w32_gfx12(false, a, true, b, c, false);
}

__device__ __forceinline__ v8f mma_bf16(v8bf a, v8bf b, v8f c) {
  return __builtin_amdgcn_wmma_f32_16x16x16_bf16_w32_gfx12(a, b, c);
}

__device__ __forceinline__ v8f mma_f16(v8h a, v8h b, v8f c) {
  return __builtin_amdgcn_wmma_f32_16x16x16_f16_w32_gfx12(a, b, c);
}
#else
// Wave32 shuffle-emulated gfx12-layout WMMA fallback (exact integer dot products, FP32 sums).
// Used for Stage 1 validation on non-gfx12 GPUs and as a safe fallback for any unported kernel.
namespace detail {

template <bool ASigned, bool BSigned>
__device__ __forceinline__ int dot4(int a, int b, int c) {
#if defined(TELA_HIP_DEV_GFX11)
  return __builtin_amdgcn_sudot4(ASigned, a, BSigned, b, c, false);
#else
#pragma unroll
  for (int i = 0; i < 4; ++i) {
    const int av = ASigned ? int(static_cast<signed char>(a >> (8 * i))) : int(static_cast<unsigned char>(a >> (8 * i)));
    const int bv = BSigned ? int(static_cast<signed char>(b >> (8 * i))) : int(static_cast<unsigned char>(b >> (8 * i)));
    c += av * bv;
  }
  return c;
#endif
}

template <bool ASigned, bool BSigned>
__device__ __forceinline__ v8i mma_iu8_emu(v2i a, v2i b, v8i c) {
  const int l = static_cast<int>(__lane_id());
  const int col = l & 15, half = (l >> 4) * 8;
  const int b00 = __shfl(b[0], col);
  const int b01 = __shfl(b[1], col);
  const int b10 = __shfl(b[0], col + 16);
  const int b11 = __shfl(b[1], col + 16);
  v8i d = c;
#pragma unroll
  for (int v = 0; v < 8; ++v) {
    const int r = half + v;
    const int a00 = __shfl(a[0], r);
    const int a01 = __shfl(a[1], r);
    const int a10 = __shfl(a[0], r + 16);
    const int a11 = __shfl(a[1], r + 16);
    int acc = d[v];
    acc = dot4<ASigned, BSigned>(a00, b00, acc);
    acc = dot4<ASigned, BSigned>(a01, b01, acc);
    acc = dot4<ASigned, BSigned>(a10, b10, acc);
    acc = dot4<ASigned, BSigned>(a11, b11, acc);
    d[v] = acc;
  }
  return d;
}

__device__ __forceinline__ float dot_bf16x2(int a, int b) {
  const unsigned ua = static_cast<unsigned>(a), ub = static_cast<unsigned>(b);
  return __uint_as_float(ua << 16) * __uint_as_float(ub << 16) +
         __uint_as_float(ua & 0xFFFF0000u) * __uint_as_float(ub & 0xFFFF0000u);
}

__device__ __forceinline__ float dot_f16x2(int a, int b) {
  __half2 ha, hb;
  __builtin_memcpy(&ha, &a, sizeof(ha));
  __builtin_memcpy(&hb, &b, sizeof(hb));
  const float2 fa = __half22float2(ha), fb = __half22float2(hb);
  return fa.x * fb.x + fa.y * fb.y;
}

template <class Vec, class DotFn>
__device__ __forceinline__ v8f mma_f16bf16_emu(Vec a, Vec b, v8f c, DotFn dot) {
  int aw[4], bw[4];
  __builtin_memcpy(aw, &a, sizeof(aw));
  __builtin_memcpy(bw, &b, sizeof(bw));
  const int l = static_cast<int>(__lane_id());
  const int col = l & 15, half = (l >> 4) * 8;
  int b0[4], b1[4];
#pragma unroll
  for (int i = 0; i < 4; ++i) {
    b0[i] = __shfl(bw[i], col);
    b1[i] = __shfl(bw[i], col + 16);
  }
  v8f d = c;
#pragma unroll
  for (int v = 0; v < 8; ++v) {
    const int r = half + v;
    float acc = d[v];
#pragma unroll
    for (int i = 0; i < 4; ++i) {
      acc += dot(__shfl(aw[i], r), b0[i]);
      acc += dot(__shfl(aw[i], r + 16), b1[i]);
    }
    d[v] = acc;
  }
  return d;
}

}  // namespace detail

__device__ __forceinline__ v8i mma_s8(v2i a, v2i b, v8i c) { return detail::mma_iu8_emu<true, true>(a, b, c); }
__device__ __forceinline__ v8i mma_s8u8(v2i a, v2i b, v8i c) { return detail::mma_iu8_emu<true, false>(a, b, c); }
__device__ __forceinline__ v8i mma_u8s8(v2i a, v2i b, v8i c) { return detail::mma_iu8_emu<false, true>(a, b, c); }

__device__ __forceinline__ v8f mma_bf16(v8bf a, v8bf b, v8f c) {
  return detail::mma_f16bf16_emu(a, b, c, [](int x, int y) { return detail::dot_bf16x2(x, y); });
}

__device__ __forceinline__ v8f mma_f16(v8h a, v8h b, v8f c) {
  return detail::mma_f16bf16_emu(a, b, c, [](int x, int y) { return detail::dot_f16x2(x, y); });
}
#endif

}  // namespace tela_hip::wmma
