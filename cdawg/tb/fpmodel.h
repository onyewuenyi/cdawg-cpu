// fpmodel.h - F, D, Zfh and Zfa results and flags for the checking model, computed with Berkeley SoftFloat
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1
#pragma once
#include <cmath>
#include <cstdint>
#include <cstring>
extern "C" {
#include "softfloat.h"
}
struct Fp {
  typedef uint64_t u64; typedef uint32_t u32;
  // format: 0 single, 1 double, 2 half
  static int bits(int f) { return f == 0 ? 32 : f == 1 ? 64 : 16; }
  static int man(int f) { return f == 0 ? 23 : f == 1 ? 52 : 10; }
  static u64 mask(int f) { return f == 1 ? ~0ull : (1ull << bits(f)) - 1; }
  static u64 sgn(int f) { return 1ull << (bits(f) - 1); }
  static u64 inf(int f) { return (sgn(f) - 1) & ~((1ull << man(f)) - 1); }
  static u64 qnan(int f) { return inf(f) | 1ull << (man(f) - 1); }
  static u64 box(int f, u64 v) { return v | ~mask(f); }
  static u64 unbox(int f, u64 r) { return (r | mask(f)) == ~0ull ? r & mask(f) : qnan(f); }
  static bool nan(int f, u64 v) { return (v & (sgn(f) - 1)) > inf(f); }
  static bool snan(int f, u64 v) { return nan(f, v) && !(v >> (man(f) - 1) & 1); }
  static float16_t H(u64 v) { float16_t r; r.v = (uint16_t)v; return r; }
  static float32_t S(u64 v) { float32_t r; r.v = (u32)v; return r; }
  static float64_t D(u64 v) { float64_t r; r.v = v; return r; }
  static u64 sx32(u64 v) { return (u64)(int64_t)(int32_t)v; }
#define FP2(op) (f == 0 ? (u64)f32_##op(S(a), S(b)).v : f == 1 ? (u64)f64_##op(D(a), D(b)).v : (u64)f16_##op(H(a), H(b)).v)
#define FPC(op) (f == 0 ? f32_##op(S(a), S(b)) : f == 1 ? f64_##op(D(a), D(b)) : f16_##op(H(a), H(b)))
#define FPI(op) (f == 0 ? (u64)f32_##op(S(a), rm, true) : f == 1 ? (u64)f64_##op(D(a), rm, true) : (u64)f16_##op(H(a), rm, true))
#define IFP(op, src) (f == 0 ? (u64)op##_to_f32(src).v : f == 1 ? (u64)op##_to_f64(src).v : (u64)op##_to_f16(src).v)
  static u64 cls(int f, u64 v) {
    bool s = v & sgn(f); u64 m = v & (sgn(f) - 1);
    if (nan(f, v)) return snan(f, v) ? 256 : 512;
    if (m == inf(f)) return s ? 1 : 128;
    if (!m) return s ? 8 : 16;
    if (m < 1ull << man(f)) return s ? 4 : 32;
    return s ? 2 : 64;
  }
  static u64 fli(int f, int n) {
    static const double T[32] = {-1, 0, 0x1p-16, 0x1p-15, 0x1p-8, 0x1p-7, .0625, .125, .25, .3125, .375, .4375, .5, .625, .75, .875,
                                 1, 1.25, 1.5, 1.75, 2, 2.5, 3, 4, 8, 16, 128, 256, 32768, 65536, 0, 0};
    if (n == 1) return 1ull << man(f);
    if (n == 30) return inf(f);
    if (n == 31) return qnan(f);
    u64 v; memcpy(&v, &T[n], 8);
    return f == 0 ? f64_to_f32(D(v)).v : f == 1 ? v : f64_to_f16(D(v)).v;
  }
  static u64 cvtmod(u64 v, unsigned& fl) {
    double d; memcpy(&d, &v, 8);
    if (!std::isfinite(d)) { fl |= 16; return 0; }
    double t = std::trunc(d);
    if (t < -2147483648.0 || t > 2147483647.0) fl |= 16; else if (t != d) fl |= 1;
    double m = std::fmod(t, 4294967296.0);                       // exact
    return sx32((u64)(int64_t)m);
  }
  // Returns the register value; isint says which file it goes to.  A, B, C are raw register contents, X the integer source.
  static u64 exec(u32 i, u64 A, u64 B, u64 C, u64 X, int frm, unsigned& flags, bool& isint) {
    int f = i >> 25 & 3, f3 = i >> 12 & 7, rm = f3 == 7 ? frm : f3, f5 = i >> 27, r2 = i >> 20 & 31; u32 op = i & 0x7f;
    u64 a = unbox(f, A), b = unbox(f, B), c = unbox(f, C), r = 0; unsigned extra = 0; bool isbox = true;
    isint = false; softfloat_exceptionFlags = 0; softfloat_roundingMode = rm; softfloat_detectTininess = softfloat_tininess_afterRounding;
    if (op != 0x53) {
      if (op == 0x4b || op == 0x4f) a ^= sgn(f);
      if (op == 0x47 || op == 0x4f) c ^= sgn(f);
      r = f == 0 ? f32_mulAdd(S(a), S(b), S(c)).v : f == 1 ? f64_mulAdd(D(a), D(b), D(c)).v : f16_mulAdd(H(a), H(b), H(c)).v;
    } else switch (f5) {
      case 0: r = FP2(add); break;
      case 1: r = FP2(sub); break;
      case 2: r = FP2(mul); break;
      case 3: r = FP2(div); break;
      case 11: r = f == 0 ? f32_sqrt(S(a)).v : f == 1 ? f64_sqrt(D(a)).v : f16_sqrt(H(a)).v; break;
      case 4: r = (a & ~sgn(f)) | ((f3 == 0 ? b : f3 == 1 ? ~b : a ^ b) & sgn(f)); break;
      case 5: { bool na = nan(f, a), nb = nan(f, b);
        if (snan(f, a) || snan(f, b)) extra = 16;
        if ((na && nb) || ((f3 & 2) && (na || nb))) r = qnan(f);
        else if (na) r = b; else if (nb) r = a;
        else { bool lt = FPC(lt_quiet) || (FPC(eq) && (a & sgn(f))); r = lt == !(f3 & 1) ? a : b; }
        break; }
      case 8: if (r2 == 4 || r2 == 5) r = f == 0 ? f32_roundToInt(S(a), rm, r2 == 5).v : f == 1 ? f64_roundToInt(D(a), rm, r2 == 5).v : f16_roundToInt(H(a), rm, r2 == 5).v;
        else { u64 s = unbox(r2, A);
          r = f == 0 ? (r2 == 1 ? f64_to_f32(D(s)) : f16_to_f32(H(s))).v : f == 1 ? (r2 == 0 ? f32_to_f64(S(s)) : f16_to_f64(H(s))).v
                     : (r2 == 0 ? f32_to_f16(S(s)) : f64_to_f16(D(s))).v; }
        break;
      case 20: isint = true; r = f3 == 2 ? FPC(eq) : f3 == 1 ? FPC(lt) : f3 == 0 ? FPC(le) : f3 == 5 ? FPC(lt_quiet) : FPC(le_quiet); break;
      case 24: isint = true;
        if (r2 == 8) r = cvtmod(a, extra);
        else r = r2 == 0 ? sx32(FPI(to_i32)) : r2 == 1 ? sx32(FPI(to_ui32)) : r2 == 2 ? FPI(to_i64) : FPI(to_ui64);
        break;
      case 26: r = r2 == 0 ? IFP(i32, (int32_t)X) : r2 == 1 ? IFP(ui32, (u32)X) : r2 == 2 ? IFP(i64, (int64_t)X) : IFP(ui64, X); break;
      case 28: isint = true; r = f3 == 1 ? cls(f, a) : f == 1 ? A : f == 0 ? sx32(A) : (u64)(int64_t)(int16_t)A; break;
      case 30: if (r2 == 1) { r = fli(f, i >> 15 & 31); softfloat_exceptionFlags = 0; } else r = X & mask(f); break;
      default: isbox = false;
    }
    flags |= softfloat_exceptionFlags | extra;
    return isint || !isbox ? r : box(f, r & mask(f));
  }
};
