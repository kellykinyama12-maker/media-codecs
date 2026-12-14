// Fixed-point primitives: Dart port of libopus celt/arch.h (FIXED_POINT) and
// celt/fixed_generic.h (v1.5.2), using the OPUS_FAST_INT64 variants (as built
// on x86_64 / arm64).
//
// Copyright (c) 2003-2008 Jean-Marc Valin, 2007-2009 Xiph.Org Foundation.
// BSD 3-clause licence: LICENSES/opus.txt.
//
// Dart ints are 64-bit, so C's implicit truncations are explicit here:
// `opus_val16` results go through [s16], `opus_val32` wraparound through [s32].
// Everything that touches Q-format values should use these helpers so the
// port stays bit-exact with libopus.

// ignore_for_file: non_constant_identifier_names

const int q15One = 32767;
const int sigShift = 12;
const int sigSat = 300000000;
const int normScaling = 16384;
const int dbShift = 10;
const int epsilon = 1;
const int veryLarge16 = 32767;

/// C cast to `opus_int16`.
@pragma('vm:prefer-inline')
int s16(int x) => x.toSigned(16);

/// C cast to `opus_int32`.
@pragma('vm:prefer-inline')
int s32(int x) => x.toSigned(32);

/// C cast to `opus_uint16`.
@pragma('vm:prefer-inline')
int u16(int x) => x & 0xFFFF;

/// C cast to `opus_uint32`.
@pragma('vm:prefer-inline')
int u32(int x) => x & 0xFFFFFFFF;

@pragma('vm:prefer-inline')
int imin(int a, int b) => a < b ? a : b;
@pragma('vm:prefer-inline')
int imax(int a, int b) => a > b ? a : b;

@pragma('vm:prefer-inline')
int ABS16(int x) => x < 0 ? -x : x;
@pragma('vm:prefer-inline')
int ABS32(int x) => x < 0 ? -x : x;

/// C `SAT16`.
@pragma('vm:prefer-inline')
int SAT16(int x) => x > 32767 ? 32767 : (x < -32768 ? -32768 : x);

@pragma('vm:prefer-inline')
int MULT16_16SU(int a, int b) => s16(a) * u16(b);

@pragma('vm:prefer-inline')
int MULT16_32_Q16(int a, int b) => s32((s16(a) * b) >> 16);

@pragma('vm:prefer-inline')
int MULT16_32_P16(int a, int b) => s32((s16(a) * b + 32768) >> 16);

@pragma('vm:prefer-inline')
int MULT16_32_Q15(int a, int b) => s32((s16(a) * b) >> 15);

@pragma('vm:prefer-inline')
int MULT32_32_Q16(int a, int b) => s32((a * b) >> 16);

@pragma('vm:prefer-inline')
int MULT32_32_Q31(int a, int b) => s32((a * b) >> 31);

/// C `QCONST16(x, bits)`.
int QCONST16(double x, int bits) => s16((.5 + x * (1 << bits)).toInt());

/// C `QCONST32(x, bits)`.
int QCONST32(double x, int bits) => s32((.5 + x * (1 << bits)).toInt());

@pragma('vm:prefer-inline')
int EXTRACT16(int x) => s16(x);

@pragma('vm:prefer-inline')
int SHR16(int a, int shift) => a >> shift;

@pragma('vm:prefer-inline')
int SHL16(int a, int shift) => s16(u16(a) << shift);

@pragma('vm:prefer-inline')
int SHR32(int a, int shift) => a >> shift;

@pragma('vm:prefer-inline')
int SHL32(int a, int shift) => s32(u32(a) << shift);

@pragma('vm:prefer-inline')
int PSHR32(int a, int shift) => (a + ((1 << shift) >> 1)) >> shift;

@pragma('vm:prefer-inline')
int VSHR32(int a, int shift) => shift > 0 ? a >> shift : SHL32(a, -shift);

@pragma('vm:prefer-inline')
int SHR(int a, int shift) => a >> shift;

@pragma('vm:prefer-inline')
int SHL(int a, int shift) => SHL32(a, shift);

@pragma('vm:prefer-inline')
int PSHR(int a, int shift) => (a + ((1 << shift) >> 1)) >> shift;

@pragma('vm:prefer-inline')
int SATURATE(int x, int a) => x > a ? a : (x < -a ? -a : x);

@pragma('vm:prefer-inline')
int SATURATE16(int x) => x > 32767 ? 32767 : (x < -32768 ? -32768 : x);

@pragma('vm:prefer-inline')
int ROUND16(int x, int a) => s16(PSHR32(x, a));

@pragma('vm:prefer-inline')
int SROUND16(int x, int a) => s16(SATURATE(PSHR32(x, a), 32767));

@pragma('vm:prefer-inline')
int HALF16(int x) => x >> 1;

@pragma('vm:prefer-inline')
int HALF32(int x) => x >> 1;

@pragma('vm:prefer-inline')
int ADD16(int a, int b) => s16(s16(a) + s16(b));

@pragma('vm:prefer-inline')
int SUB16(int a, int b) => s16(a) - s16(b);

@pragma('vm:prefer-inline')
int ADD32(int a, int b) => a + b;

@pragma('vm:prefer-inline')
int SUB32(int a, int b) => a - b;

@pragma('vm:prefer-inline')
int ADD32_ovflw(int a, int b) => s32(a + b);

@pragma('vm:prefer-inline')
int SUB32_ovflw(int a, int b) => s32(a - b);

@pragma('vm:prefer-inline')
int NEG32_ovflw(int a) => s32(-a);

@pragma('vm:prefer-inline')
int MULT16_16_16(int a, int b) => s16(a) * s16(b);

@pragma('vm:prefer-inline')
int MULT32_32_32(int a, int b) => s32(a * b);

@pragma('vm:prefer-inline')
int MULT16_16(int a, int b) => s16(a) * s16(b);

@pragma('vm:prefer-inline')
int MAC16_16(int c, int a, int b) => c + s16(a) * s16(b);

@pragma('vm:prefer-inline')
int MAC16_32_Q15(int c, int a, int b) =>
    c + MULT16_16(a, b >> 15) + (MULT16_16(a, b & 0x7fff) >> 15);

@pragma('vm:prefer-inline')
int MAC16_32_Q16(int c, int a, int b) =>
    c + MULT16_16(a, b >> 16) + (MULT16_16SU(a, b & 0xffff) >> 16);

@pragma('vm:prefer-inline')
int MULT16_16_Q11_32(int a, int b) => MULT16_16(a, b) >> 11;
@pragma('vm:prefer-inline')
int MULT16_16_Q11(int a, int b) => MULT16_16(a, b) >> 11;
@pragma('vm:prefer-inline')
int MULT16_16_Q13(int a, int b) => MULT16_16(a, b) >> 13;
@pragma('vm:prefer-inline')
int MULT16_16_Q14(int a, int b) => MULT16_16(a, b) >> 14;
@pragma('vm:prefer-inline')
int MULT16_16_Q15(int a, int b) => MULT16_16(a, b) >> 15;
@pragma('vm:prefer-inline')
int MULT16_16_P13(int a, int b) => (4096 + MULT16_16(a, b)) >> 13;
@pragma('vm:prefer-inline')
int MULT16_16_P14(int a, int b) => (8192 + MULT16_16(a, b)) >> 14;
@pragma('vm:prefer-inline')
int MULT16_16_P15(int a, int b) => (16384 + MULT16_16(a, b)) >> 15;

/// C `DIV32_16` (truncating division, result cast to `opus_val16`).
@pragma('vm:prefer-inline')
int DIV32_16(int a, int b) => s16(a ~/ s16(b));

/// C `DIV32` (truncating division).
@pragma('vm:prefer-inline')
int DIV32(int a, int b) => a ~/ b;

/// C `SIG2WORD16`.
@pragma('vm:prefer-inline')
int SIG2WORD16(int x) {
  x = PSHR32(x, sigShift);
  x = x < -32768 ? -32768 : x;
  x = x > 32767 ? 32767 : x;
  return s16(x);
}
