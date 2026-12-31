// Port of the 8-bit (non-highbitdepth) VP9 inverse transforms in libvpx
// 1.16.0 vpx_dsp/inv_txfm.c / inv_txfm.h and vp9/common/vp9_idct.c (generic C
// versions), bit-exact.
//
// Configuration being reproduced: CONFIG_VP9_HIGHBITDEPTH=0 and
// CONFIG_EMULATE_HARDWARE=0, so `tran_low_t` is int16, `tran_high_t` is int32
// and WRAPLOW(x) is a plain int32 cast. Values become int16 whenever C stores
// them into a `tran_low_t`/`int16_t` (the Int16List scratch buffers and
// outputs truncate the same way). Dart ints are 64-bit: intermediate sums are
// computed exactly and reduced to int32 (two's complement wrap, as the C code
// does on x86) immediately before each `dct_const_round_shift`, which is the
// only place where the C int32 overflow of the ADST stages is observable.
//
// Coefficient buffers are row-major Int16List blocks starting at `inOff`;
// destination pixels are `dest[destOff + row * stride + col]`.

import 'dart:typed_data';

// cospi_N_64 = round(16384 * cos(N * pi / 64)) (vpx_dsp/txfm_common.h).
const _c1 = 16364;
const _c2 = 16305;
const _c3 = 16207;
const _c4 = 16069;
const _c5 = 15893;
const _c6 = 15679;
const _c7 = 15426;
const _c8 = 15137;
const _c9 = 14811;
const _c10 = 14449;
const _c11 = 14053;
const _c12 = 13623;
const _c13 = 13160;
const _c14 = 12665;
const _c15 = 12140;
const _c16 = 11585;
const _c17 = 11003;
const _c18 = 10394;
const _c19 = 9760;
const _c20 = 9102;
const _c21 = 8423;
const _c22 = 7723;
const _c23 = 7005;
const _c24 = 6270;
const _c25 = 5520;
const _c26 = 4756;
const _c27 = 3981;
const _c28 = 3196;
const _c29 = 2404;
const _c30 = 1606;
const _c31 = 804;

// sinpi_N_9 (vpx_dsp/txfm_common.h).
const _sinpi1 = 5283;
const _sinpi2 = 9929;
const _sinpi3 = 13377;
const _sinpi4 = 15212;

/// `WRAPLOW(dct_const_round_shift(x))` on an int32 `tran_high_t`: the
/// rounding add happens in int32 (wrapping) before the arithmetic shift.
@pragma('vm:prefer-inline')
int _rs(int x) => (x + 8192).toSigned(32) >> 14;

/// `clip_pixel_add(dest, trans)`.
@pragma('vm:prefer-inline')
int _clipAdd(int dest, int trans) {
  final v = dest + trans;
  return v < 0 ? 0 : (v > 255 ? 255 : v);
}

// Scratch: the int16 `step1`/`step2` arrays of the idct functions and the
// `out`/`temp_in`/`temp_out` arrays of the 2-D wrappers.
final _t1 = Int16List(32);
final _t2 = Int16List(32);
final _out = Int16List(32 * 32);
final _tmpIn = Int16List(32);
final _tmpOut = Int16List(32);
final _iwht = Int16List(16);

/// A 1-D inverse transform (`transform_1d`).
typedef InvTxfm1d = void Function(
    Int16List input, int inOff, Int16List output, int outOff);

/// Port of `iadst4_c`.
void iadst4(Int16List input, int inOff, Int16List output, int outOff) {
  int s0, s1, s2, s3, s4, s5, s6, s7;
  var x0 = input[inOff + 0];
  var x1 = input[inOff + 1];
  var x2 = input[inOff + 2];
  var x3 = input[inOff + 3];

  if ((x0 | x1 | x2 | x3) == 0) {
    output.fillRange(outOff, outOff + 4, 0);
    return;
  }

  // 32-bit result is enough for the following multiplications.
  s0 = _sinpi1 * x0;
  s1 = _sinpi2 * x0;
  s2 = _sinpi3 * x1;
  s3 = _sinpi4 * x2;
  s4 = _sinpi1 * x2;
  s5 = _sinpi2 * x3;
  s6 = _sinpi4 * x3;
  s7 = x0 - x2 + x3;

  s0 = s0 + s3 + s5;
  s1 = s1 - s4 - s6;
  s3 = s2;
  s2 = _sinpi3 * s7;

  // 1-D transform scaling factor is sqrt(2).
  // The overall dynamic range is 14b (input) + 14b (multiplication scaling)
  // + 1b (addition) = 29b.
  // Hence the output bit depth is 15b.
  output[outOff + 0] = _rs(s0 + s3);
  output[outOff + 1] = _rs(s1 + s3);
  output[outOff + 2] = _rs(s2);
  output[outOff + 3] = _rs(s0 + s1 - s3);
}

/// Port of `idct4_c`.
void idct4(Int16List input, int inOff, Int16List output, int outOff) {
  int temp1, temp2;

  // stage 1
  temp1 = (input[inOff + 0] + input[inOff + 2]) * _c16;
  temp2 = (input[inOff + 0] - input[inOff + 2]) * _c16;
  _t1[0] = _rs(temp1);
  _t1[1] = _rs(temp2);
  temp1 = input[inOff + 1] * _c24 - input[inOff + 3] * _c8;
  temp2 = input[inOff + 1] * _c8 + input[inOff + 3] * _c24;
  _t1[2] = _rs(temp1);
  _t1[3] = _rs(temp2);

  // stage 2
  output[outOff + 0] = _t1[0] + _t1[3];
  output[outOff + 1] = _t1[1] + _t1[2];
  output[outOff + 2] = _t1[1] - _t1[2];
  output[outOff + 3] = _t1[0] - _t1[3];
}

/// Port of `iadst8_c`.
void iadst8(Int16List input, int inOff, Int16List output, int outOff) {
  int s0, s1, s2, s3, s4, s5, s6, s7;
  var x0 = input[inOff + 7];
  var x1 = input[inOff + 0];
  var x2 = input[inOff + 5];
  var x3 = input[inOff + 2];
  var x4 = input[inOff + 3];
  var x5 = input[inOff + 4];
  var x6 = input[inOff + 1];
  var x7 = input[inOff + 6];

  if ((x0 | x1 | x2 | x3 | x4 | x5 | x6 | x7) == 0) {
    output.fillRange(outOff, outOff + 8, 0);
    return;
  }

  // stage 1
  s0 = _c2 * x0 + _c30 * x1;
  s1 = _c30 * x0 - _c2 * x1;
  s2 = _c10 * x2 + _c22 * x3;
  s3 = _c22 * x2 - _c10 * x3;
  s4 = _c18 * x4 + _c14 * x5;
  s5 = _c14 * x4 - _c18 * x5;
  s6 = _c26 * x6 + _c6 * x7;
  s7 = _c6 * x6 - _c26 * x7;

  x0 = _rs(s0 + s4);
  x1 = _rs(s1 + s5);
  x2 = _rs(s2 + s6);
  x3 = _rs(s3 + s7);
  x4 = _rs(s0 - s4);
  x5 = _rs(s1 - s5);
  x6 = _rs(s2 - s6);
  x7 = _rs(s3 - s7);

  // stage 2
  s0 = x0;
  s1 = x1;
  s2 = x2;
  s3 = x3;
  s4 = _c8 * x4 + _c24 * x5;
  s5 = _c24 * x4 - _c8 * x5;
  s6 = -_c24 * x6 + _c8 * x7;
  s7 = _c8 * x6 + _c24 * x7;

  x0 = s0 + s2;
  x1 = s1 + s3;
  x2 = s0 - s2;
  x3 = s1 - s3;
  x4 = _rs(s4 + s6);
  x5 = _rs(s5 + s7);
  x6 = _rs(s4 - s6);
  x7 = _rs(s5 - s7);

  // stage 3
  s2 = _c16 * (x2 + x3);
  s3 = _c16 * (x2 - x3);
  s6 = _c16 * (x6 + x7);
  s7 = _c16 * (x6 - x7);

  x2 = _rs(s2);
  x3 = _rs(s3);
  x6 = _rs(s6);
  x7 = _rs(s7);

  output[outOff + 0] = x0;
  output[outOff + 1] = -x4;
  output[outOff + 2] = x6;
  output[outOff + 3] = -x2;
  output[outOff + 4] = x3;
  output[outOff + 5] = -x7;
  output[outOff + 6] = x5;
  output[outOff + 7] = -x1;
}

/// Port of `idct8_c`.
void idct8(Int16List input, int inOff, Int16List output, int outOff) {
  int temp1, temp2;

  // stage 1
  _t1[0] = input[inOff + 0];
  _t1[2] = input[inOff + 4];
  _t1[1] = input[inOff + 2];
  _t1[3] = input[inOff + 6];
  temp1 = input[inOff + 1] * _c28 - input[inOff + 7] * _c4;
  temp2 = input[inOff + 1] * _c4 + input[inOff + 7] * _c28;
  _t1[4] = _rs(temp1);
  _t1[7] = _rs(temp2);
  temp1 = input[inOff + 5] * _c12 - input[inOff + 3] * _c20;
  temp2 = input[inOff + 5] * _c20 + input[inOff + 3] * _c12;
  _t1[5] = _rs(temp1);
  _t1[6] = _rs(temp2);

  // stage 2
  temp1 = (_t1[0] + _t1[2]) * _c16;
  temp2 = (_t1[0] - _t1[2]) * _c16;
  _t2[0] = _rs(temp1);
  _t2[1] = _rs(temp2);
  temp1 = _t1[1] * _c24 - _t1[3] * _c8;
  temp2 = _t1[1] * _c8 + _t1[3] * _c24;
  _t2[2] = _rs(temp1);
  _t2[3] = _rs(temp2);
  _t2[4] = _t1[4] + _t1[5];
  _t2[5] = _t1[4] - _t1[5];
  _t2[6] = -_t1[6] + _t1[7];
  _t2[7] = _t1[6] + _t1[7];

  // stage 3
  _t1[0] = _t2[0] + _t2[3];
  _t1[1] = _t2[1] + _t2[2];
  _t1[2] = _t2[1] - _t2[2];
  _t1[3] = _t2[0] - _t2[3];
  _t1[4] = _t2[4];
  temp1 = (_t2[6] - _t2[5]) * _c16;
  temp2 = (_t2[5] + _t2[6]) * _c16;
  _t1[5] = _rs(temp1);
  _t1[6] = _rs(temp2);
  _t1[7] = _t2[7];

  // stage 4
  output[outOff + 0] = _t1[0] + _t1[7];
  output[outOff + 1] = _t1[1] + _t1[6];
  output[outOff + 2] = _t1[2] + _t1[5];
  output[outOff + 3] = _t1[3] + _t1[4];
  output[outOff + 4] = _t1[3] - _t1[4];
  output[outOff + 5] = _t1[2] - _t1[5];
  output[outOff + 6] = _t1[1] - _t1[6];
  output[outOff + 7] = _t1[0] - _t1[7];
}

/// Port of `iadst16_c`.
void iadst16(Int16List input, int inOff, Int16List output, int outOff) {
  int s0, s1, s2, s3, s4, s5, s6, s7, s8;
  int s9, s10, s11, s12, s13, s14, s15;
  var x0 = input[inOff + 15];
  var x1 = input[inOff + 0];
  var x2 = input[inOff + 13];
  var x3 = input[inOff + 2];
  var x4 = input[inOff + 11];
  var x5 = input[inOff + 4];
  var x6 = input[inOff + 9];
  var x7 = input[inOff + 6];
  var x8 = input[inOff + 7];
  var x9 = input[inOff + 8];
  var x10 = input[inOff + 5];
  var x11 = input[inOff + 10];
  var x12 = input[inOff + 3];
  var x13 = input[inOff + 12];
  var x14 = input[inOff + 1];
  var x15 = input[inOff + 14];

  if ((x0 |
          x1 |
          x2 |
          x3 |
          x4 |
          x5 |
          x6 |
          x7 |
          x8 |
          x9 |
          x10 |
          x11 |
          x12 |
          x13 |
          x14 |
          x15) ==
      0) {
    output.fillRange(outOff, outOff + 16, 0);
    return;
  }

  // stage 1
  s0 = x0 * _c1 + x1 * _c31;
  s1 = x0 * _c31 - x1 * _c1;
  s2 = x2 * _c5 + x3 * _c27;
  s3 = x2 * _c27 - x3 * _c5;
  s4 = x4 * _c9 + x5 * _c23;
  s5 = x4 * _c23 - x5 * _c9;
  s6 = x6 * _c13 + x7 * _c19;
  s7 = x6 * _c19 - x7 * _c13;
  s8 = x8 * _c17 + x9 * _c15;
  s9 = x8 * _c15 - x9 * _c17;
  s10 = x10 * _c21 + x11 * _c11;
  s11 = x10 * _c11 - x11 * _c21;
  s12 = x12 * _c25 + x13 * _c7;
  s13 = x12 * _c7 - x13 * _c25;
  s14 = x14 * _c29 + x15 * _c3;
  s15 = x14 * _c3 - x15 * _c29;

  x0 = _rs(s0 + s8);
  x1 = _rs(s1 + s9);
  x2 = _rs(s2 + s10);
  x3 = _rs(s3 + s11);
  x4 = _rs(s4 + s12);
  x5 = _rs(s5 + s13);
  x6 = _rs(s6 + s14);
  x7 = _rs(s7 + s15);
  x8 = _rs(s0 - s8);
  x9 = _rs(s1 - s9);
  x10 = _rs(s2 - s10);
  x11 = _rs(s3 - s11);
  x12 = _rs(s4 - s12);
  x13 = _rs(s5 - s13);
  x14 = _rs(s6 - s14);
  x15 = _rs(s7 - s15);

  // stage 2
  s0 = x0;
  s1 = x1;
  s2 = x2;
  s3 = x3;
  s4 = x4;
  s5 = x5;
  s6 = x6;
  s7 = x7;
  s8 = x8 * _c4 + x9 * _c28;
  s9 = x8 * _c28 - x9 * _c4;
  s10 = x10 * _c20 + x11 * _c12;
  s11 = x10 * _c12 - x11 * _c20;
  s12 = -x12 * _c28 + x13 * _c4;
  s13 = x12 * _c4 + x13 * _c28;
  s14 = -x14 * _c12 + x15 * _c20;
  s15 = x14 * _c20 + x15 * _c12;

  x0 = s0 + s4;
  x1 = s1 + s5;
  x2 = s2 + s6;
  x3 = s3 + s7;
  x4 = s0 - s4;
  x5 = s1 - s5;
  x6 = s2 - s6;
  x7 = s3 - s7;
  x8 = _rs(s8 + s12);
  x9 = _rs(s9 + s13);
  x10 = _rs(s10 + s14);
  x11 = _rs(s11 + s15);
  x12 = _rs(s8 - s12);
  x13 = _rs(s9 - s13);
  x14 = _rs(s10 - s14);
  x15 = _rs(s11 - s15);

  // stage 3
  s0 = x0;
  s1 = x1;
  s2 = x2;
  s3 = x3;
  s4 = x4 * _c8 + x5 * _c24;
  s5 = x4 * _c24 - x5 * _c8;
  s6 = -x6 * _c24 + x7 * _c8;
  s7 = x6 * _c8 + x7 * _c24;
  s8 = x8;
  s9 = x9;
  s10 = x10;
  s11 = x11;
  s12 = x12 * _c8 + x13 * _c24;
  s13 = x12 * _c24 - x13 * _c8;
  s14 = -x14 * _c24 + x15 * _c8;
  s15 = x14 * _c8 + x15 * _c24;

  x0 = s0 + s2;
  x1 = s1 + s3;
  x2 = s0 - s2;
  x3 = s1 - s3;
  x4 = _rs(s4 + s6);
  x5 = _rs(s5 + s7);
  x6 = _rs(s4 - s6);
  x7 = _rs(s5 - s7);
  x8 = s8 + s10;
  x9 = s9 + s11;
  x10 = s8 - s10;
  x11 = s9 - s11;
  x12 = _rs(s12 + s14);
  x13 = _rs(s13 + s15);
  x14 = _rs(s12 - s14);
  x15 = _rs(s13 - s15);

  // stage 4
  s2 = (-_c16) * (x2 + x3);
  s3 = _c16 * (x2 - x3);
  s6 = _c16 * (x6 + x7);
  s7 = _c16 * (-x6 + x7);
  s10 = _c16 * (x10 + x11);
  s11 = _c16 * (-x10 + x11);
  s14 = (-_c16) * (x14 + x15);
  s15 = _c16 * (x14 - x15);

  x2 = _rs(s2);
  x3 = _rs(s3);
  x6 = _rs(s6);
  x7 = _rs(s7);
  x10 = _rs(s10);
  x11 = _rs(s11);
  x14 = _rs(s14);
  x15 = _rs(s15);

  output[outOff + 0] = x0;
  output[outOff + 1] = -x8;
  output[outOff + 2] = x12;
  output[outOff + 3] = -x4;
  output[outOff + 4] = x6;
  output[outOff + 5] = x14;
  output[outOff + 6] = x10;
  output[outOff + 7] = x2;
  output[outOff + 8] = x3;
  output[outOff + 9] = x11;
  output[outOff + 10] = x15;
  output[outOff + 11] = x7;
  output[outOff + 12] = x5;
  output[outOff + 13] = -x13;
  output[outOff + 14] = x9;
  output[outOff + 15] = -x1;
}

/// Port of `idct16_c`.
void idct16(Int16List input, int inOff, Int16List output, int outOff) {
  int temp1, temp2;

  // stage 1
  _t1[0] = input[inOff + 0];
  _t1[1] = input[inOff + 8];
  _t1[2] = input[inOff + 4];
  _t1[3] = input[inOff + 12];
  _t1[4] = input[inOff + 2];
  _t1[5] = input[inOff + 10];
  _t1[6] = input[inOff + 6];
  _t1[7] = input[inOff + 14];
  _t1[8] = input[inOff + 1];
  _t1[9] = input[inOff + 9];
  _t1[10] = input[inOff + 5];
  _t1[11] = input[inOff + 13];
  _t1[12] = input[inOff + 3];
  _t1[13] = input[inOff + 11];
  _t1[14] = input[inOff + 7];
  _t1[15] = input[inOff + 15];

  // stage 2
  _t2[0] = _t1[0];
  _t2[1] = _t1[1];
  _t2[2] = _t1[2];
  _t2[3] = _t1[3];
  _t2[4] = _t1[4];
  _t2[5] = _t1[5];
  _t2[6] = _t1[6];
  _t2[7] = _t1[7];

  temp1 = _t1[8] * _c30 - _t1[15] * _c2;
  temp2 = _t1[8] * _c2 + _t1[15] * _c30;
  _t2[8] = _rs(temp1);
  _t2[15] = _rs(temp2);

  temp1 = _t1[9] * _c14 - _t1[14] * _c18;
  temp2 = _t1[9] * _c18 + _t1[14] * _c14;
  _t2[9] = _rs(temp1);
  _t2[14] = _rs(temp2);

  temp1 = _t1[10] * _c22 - _t1[13] * _c10;
  temp2 = _t1[10] * _c10 + _t1[13] * _c22;
  _t2[10] = _rs(temp1);
  _t2[13] = _rs(temp2);

  temp1 = _t1[11] * _c6 - _t1[12] * _c26;
  temp2 = _t1[11] * _c26 + _t1[12] * _c6;
  _t2[11] = _rs(temp1);
  _t2[12] = _rs(temp2);

  // stage 3
  _t1[0] = _t2[0];
  _t1[1] = _t2[1];
  _t1[2] = _t2[2];
  _t1[3] = _t2[3];

  temp1 = _t2[4] * _c28 - _t2[7] * _c4;
  temp2 = _t2[4] * _c4 + _t2[7] * _c28;
  _t1[4] = _rs(temp1);
  _t1[7] = _rs(temp2);
  temp1 = _t2[5] * _c12 - _t2[6] * _c20;
  temp2 = _t2[5] * _c20 + _t2[6] * _c12;
  _t1[5] = _rs(temp1);
  _t1[6] = _rs(temp2);

  _t1[8] = _t2[8] + _t2[9];
  _t1[9] = _t2[8] - _t2[9];
  _t1[10] = -_t2[10] + _t2[11];
  _t1[11] = _t2[10] + _t2[11];
  _t1[12] = _t2[12] + _t2[13];
  _t1[13] = _t2[12] - _t2[13];
  _t1[14] = -_t2[14] + _t2[15];
  _t1[15] = _t2[14] + _t2[15];

  // stage 4
  temp1 = (_t1[0] + _t1[1]) * _c16;
  temp2 = (_t1[0] - _t1[1]) * _c16;
  _t2[0] = _rs(temp1);
  _t2[1] = _rs(temp2);
  temp1 = _t1[2] * _c24 - _t1[3] * _c8;
  temp2 = _t1[2] * _c8 + _t1[3] * _c24;
  _t2[2] = _rs(temp1);
  _t2[3] = _rs(temp2);
  _t2[4] = _t1[4] + _t1[5];
  _t2[5] = _t1[4] - _t1[5];
  _t2[6] = -_t1[6] + _t1[7];
  _t2[7] = _t1[6] + _t1[7];

  _t2[8] = _t1[8];
  _t2[15] = _t1[15];
  temp1 = -_t1[9] * _c8 + _t1[14] * _c24;
  temp2 = _t1[9] * _c24 + _t1[14] * _c8;
  _t2[9] = _rs(temp1);
  _t2[14] = _rs(temp2);
  temp1 = -_t1[10] * _c24 - _t1[13] * _c8;
  temp2 = -_t1[10] * _c8 + _t1[13] * _c24;
  _t2[10] = _rs(temp1);
  _t2[13] = _rs(temp2);
  _t2[11] = _t1[11];
  _t2[12] = _t1[12];

  // stage 5
  _t1[0] = _t2[0] + _t2[3];
  _t1[1] = _t2[1] + _t2[2];
  _t1[2] = _t2[1] - _t2[2];
  _t1[3] = _t2[0] - _t2[3];
  _t1[4] = _t2[4];
  temp1 = (_t2[6] - _t2[5]) * _c16;
  temp2 = (_t2[5] + _t2[6]) * _c16;
  _t1[5] = _rs(temp1);
  _t1[6] = _rs(temp2);
  _t1[7] = _t2[7];

  _t1[8] = _t2[8] + _t2[11];
  _t1[9] = _t2[9] + _t2[10];
  _t1[10] = _t2[9] - _t2[10];
  _t1[11] = _t2[8] - _t2[11];
  _t1[12] = -_t2[12] + _t2[15];
  _t1[13] = -_t2[13] + _t2[14];
  _t1[14] = _t2[13] + _t2[14];
  _t1[15] = _t2[12] + _t2[15];

  // stage 6
  _t2[0] = _t1[0] + _t1[7];
  _t2[1] = _t1[1] + _t1[6];
  _t2[2] = _t1[2] + _t1[5];
  _t2[3] = _t1[3] + _t1[4];
  _t2[4] = _t1[3] - _t1[4];
  _t2[5] = _t1[2] - _t1[5];
  _t2[6] = _t1[1] - _t1[6];
  _t2[7] = _t1[0] - _t1[7];
  _t2[8] = _t1[8];
  _t2[9] = _t1[9];
  temp1 = (-_t1[10] + _t1[13]) * _c16;
  temp2 = (_t1[10] + _t1[13]) * _c16;
  _t2[10] = _rs(temp1);
  _t2[13] = _rs(temp2);
  temp1 = (-_t1[11] + _t1[12]) * _c16;
  temp2 = (_t1[11] + _t1[12]) * _c16;
  _t2[11] = _rs(temp1);
  _t2[12] = _rs(temp2);
  _t2[14] = _t1[14];
  _t2[15] = _t1[15];

  // stage 7
  output[outOff + 0] = _t2[0] + _t2[15];
  output[outOff + 1] = _t2[1] + _t2[14];
  output[outOff + 2] = _t2[2] + _t2[13];
  output[outOff + 3] = _t2[3] + _t2[12];
  output[outOff + 4] = _t2[4] + _t2[11];
  output[outOff + 5] = _t2[5] + _t2[10];
  output[outOff + 6] = _t2[6] + _t2[9];
  output[outOff + 7] = _t2[7] + _t2[8];
  output[outOff + 8] = _t2[7] - _t2[8];
  output[outOff + 9] = _t2[6] - _t2[9];
  output[outOff + 10] = _t2[5] - _t2[10];
  output[outOff + 11] = _t2[4] - _t2[11];
  output[outOff + 12] = _t2[3] - _t2[12];
  output[outOff + 13] = _t2[2] - _t2[13];
  output[outOff + 14] = _t2[1] - _t2[14];
  output[outOff + 15] = _t2[0] - _t2[15];
}

/// Port of `idct32_c`.
void idct32(Int16List input, int inOff, Int16List output, int outOff) {
  int temp1, temp2;

  // stage 1
  _t1[0] = input[inOff + 0];
  _t1[1] = input[inOff + 16];
  _t1[2] = input[inOff + 8];
  _t1[3] = input[inOff + 24];
  _t1[4] = input[inOff + 4];
  _t1[5] = input[inOff + 20];
  _t1[6] = input[inOff + 12];
  _t1[7] = input[inOff + 28];
  _t1[8] = input[inOff + 2];
  _t1[9] = input[inOff + 18];
  _t1[10] = input[inOff + 10];
  _t1[11] = input[inOff + 26];
  _t1[12] = input[inOff + 6];
  _t1[13] = input[inOff + 22];
  _t1[14] = input[inOff + 14];
  _t1[15] = input[inOff + 30];

  temp1 = input[inOff + 1] * _c31 - input[inOff + 31] * _c1;
  temp2 = input[inOff + 1] * _c1 + input[inOff + 31] * _c31;
  _t1[16] = _rs(temp1);
  _t1[31] = _rs(temp2);

  temp1 = input[inOff + 17] * _c15 - input[inOff + 15] * _c17;
  temp2 = input[inOff + 17] * _c17 + input[inOff + 15] * _c15;
  _t1[17] = _rs(temp1);
  _t1[30] = _rs(temp2);

  temp1 = input[inOff + 9] * _c23 - input[inOff + 23] * _c9;
  temp2 = input[inOff + 9] * _c9 + input[inOff + 23] * _c23;
  _t1[18] = _rs(temp1);
  _t1[29] = _rs(temp2);

  temp1 = input[inOff + 25] * _c7 - input[inOff + 7] * _c25;
  temp2 = input[inOff + 25] * _c25 + input[inOff + 7] * _c7;
  _t1[19] = _rs(temp1);
  _t1[28] = _rs(temp2);

  temp1 = input[inOff + 5] * _c27 - input[inOff + 27] * _c5;
  temp2 = input[inOff + 5] * _c5 + input[inOff + 27] * _c27;
  _t1[20] = _rs(temp1);
  _t1[27] = _rs(temp2);

  temp1 = input[inOff + 21] * _c11 - input[inOff + 11] * _c21;
  temp2 = input[inOff + 21] * _c21 + input[inOff + 11] * _c11;
  _t1[21] = _rs(temp1);
  _t1[26] = _rs(temp2);

  temp1 = input[inOff + 13] * _c19 - input[inOff + 19] * _c13;
  temp2 = input[inOff + 13] * _c13 + input[inOff + 19] * _c19;
  _t1[22] = _rs(temp1);
  _t1[25] = _rs(temp2);

  temp1 = input[inOff + 29] * _c3 - input[inOff + 3] * _c29;
  temp2 = input[inOff + 29] * _c29 + input[inOff + 3] * _c3;
  _t1[23] = _rs(temp1);
  _t1[24] = _rs(temp2);

  // stage 2
  _t2[0] = _t1[0];
  _t2[1] = _t1[1];
  _t2[2] = _t1[2];
  _t2[3] = _t1[3];
  _t2[4] = _t1[4];
  _t2[5] = _t1[5];
  _t2[6] = _t1[6];
  _t2[7] = _t1[7];

  temp1 = _t1[8] * _c30 - _t1[15] * _c2;
  temp2 = _t1[8] * _c2 + _t1[15] * _c30;
  _t2[8] = _rs(temp1);
  _t2[15] = _rs(temp2);

  temp1 = _t1[9] * _c14 - _t1[14] * _c18;
  temp2 = _t1[9] * _c18 + _t1[14] * _c14;
  _t2[9] = _rs(temp1);
  _t2[14] = _rs(temp2);

  temp1 = _t1[10] * _c22 - _t1[13] * _c10;
  temp2 = _t1[10] * _c10 + _t1[13] * _c22;
  _t2[10] = _rs(temp1);
  _t2[13] = _rs(temp2);

  temp1 = _t1[11] * _c6 - _t1[12] * _c26;
  temp2 = _t1[11] * _c26 + _t1[12] * _c6;
  _t2[11] = _rs(temp1);
  _t2[12] = _rs(temp2);

  _t2[16] = _t1[16] + _t1[17];
  _t2[17] = _t1[16] - _t1[17];
  _t2[18] = -_t1[18] + _t1[19];
  _t2[19] = _t1[18] + _t1[19];
  _t2[20] = _t1[20] + _t1[21];
  _t2[21] = _t1[20] - _t1[21];
  _t2[22] = -_t1[22] + _t1[23];
  _t2[23] = _t1[22] + _t1[23];
  _t2[24] = _t1[24] + _t1[25];
  _t2[25] = _t1[24] - _t1[25];
  _t2[26] = -_t1[26] + _t1[27];
  _t2[27] = _t1[26] + _t1[27];
  _t2[28] = _t1[28] + _t1[29];
  _t2[29] = _t1[28] - _t1[29];
  _t2[30] = -_t1[30] + _t1[31];
  _t2[31] = _t1[30] + _t1[31];

  // stage 3
  _t1[0] = _t2[0];
  _t1[1] = _t2[1];
  _t1[2] = _t2[2];
  _t1[3] = _t2[3];

  temp1 = _t2[4] * _c28 - _t2[7] * _c4;
  temp2 = _t2[4] * _c4 + _t2[7] * _c28;
  _t1[4] = _rs(temp1);
  _t1[7] = _rs(temp2);
  temp1 = _t2[5] * _c12 - _t2[6] * _c20;
  temp2 = _t2[5] * _c20 + _t2[6] * _c12;
  _t1[5] = _rs(temp1);
  _t1[6] = _rs(temp2);

  _t1[8] = _t2[8] + _t2[9];
  _t1[9] = _t2[8] - _t2[9];
  _t1[10] = -_t2[10] + _t2[11];
  _t1[11] = _t2[10] + _t2[11];
  _t1[12] = _t2[12] + _t2[13];
  _t1[13] = _t2[12] - _t2[13];
  _t1[14] = -_t2[14] + _t2[15];
  _t1[15] = _t2[14] + _t2[15];

  _t1[16] = _t2[16];
  _t1[31] = _t2[31];
  temp1 = -_t2[17] * _c4 + _t2[30] * _c28;
  temp2 = _t2[17] * _c28 + _t2[30] * _c4;
  _t1[17] = _rs(temp1);
  _t1[30] = _rs(temp2);
  temp1 = -_t2[18] * _c28 - _t2[29] * _c4;
  temp2 = -_t2[18] * _c4 + _t2[29] * _c28;
  _t1[18] = _rs(temp1);
  _t1[29] = _rs(temp2);
  _t1[19] = _t2[19];
  _t1[20] = _t2[20];
  temp1 = -_t2[21] * _c20 + _t2[26] * _c12;
  temp2 = _t2[21] * _c12 + _t2[26] * _c20;
  _t1[21] = _rs(temp1);
  _t1[26] = _rs(temp2);
  temp1 = -_t2[22] * _c12 - _t2[25] * _c20;
  temp2 = -_t2[22] * _c20 + _t2[25] * _c12;
  _t1[22] = _rs(temp1);
  _t1[25] = _rs(temp2);
  _t1[23] = _t2[23];
  _t1[24] = _t2[24];
  _t1[27] = _t2[27];
  _t1[28] = _t2[28];

  // stage 4
  temp1 = (_t1[0] + _t1[1]) * _c16;
  temp2 = (_t1[0] - _t1[1]) * _c16;
  _t2[0] = _rs(temp1);
  _t2[1] = _rs(temp2);
  temp1 = _t1[2] * _c24 - _t1[3] * _c8;
  temp2 = _t1[2] * _c8 + _t1[3] * _c24;
  _t2[2] = _rs(temp1);
  _t2[3] = _rs(temp2);
  _t2[4] = _t1[4] + _t1[5];
  _t2[5] = _t1[4] - _t1[5];
  _t2[6] = -_t1[6] + _t1[7];
  _t2[7] = _t1[6] + _t1[7];

  _t2[8] = _t1[8];
  _t2[15] = _t1[15];
  temp1 = -_t1[9] * _c8 + _t1[14] * _c24;
  temp2 = _t1[9] * _c24 + _t1[14] * _c8;
  _t2[9] = _rs(temp1);
  _t2[14] = _rs(temp2);
  temp1 = -_t1[10] * _c24 - _t1[13] * _c8;
  temp2 = -_t1[10] * _c8 + _t1[13] * _c24;
  _t2[10] = _rs(temp1);
  _t2[13] = _rs(temp2);
  _t2[11] = _t1[11];
  _t2[12] = _t1[12];

  _t2[16] = _t1[16] + _t1[19];
  _t2[17] = _t1[17] + _t1[18];
  _t2[18] = _t1[17] - _t1[18];
  _t2[19] = _t1[16] - _t1[19];
  _t2[20] = -_t1[20] + _t1[23];
  _t2[21] = -_t1[21] + _t1[22];
  _t2[22] = _t1[21] + _t1[22];
  _t2[23] = _t1[20] + _t1[23];

  _t2[24] = _t1[24] + _t1[27];
  _t2[25] = _t1[25] + _t1[26];
  _t2[26] = _t1[25] - _t1[26];
  _t2[27] = _t1[24] - _t1[27];
  _t2[28] = -_t1[28] + _t1[31];
  _t2[29] = -_t1[29] + _t1[30];
  _t2[30] = _t1[29] + _t1[30];
  _t2[31] = _t1[28] + _t1[31];

  // stage 5
  _t1[0] = _t2[0] + _t2[3];
  _t1[1] = _t2[1] + _t2[2];
  _t1[2] = _t2[1] - _t2[2];
  _t1[3] = _t2[0] - _t2[3];
  _t1[4] = _t2[4];
  temp1 = (_t2[6] - _t2[5]) * _c16;
  temp2 = (_t2[5] + _t2[6]) * _c16;
  _t1[5] = _rs(temp1);
  _t1[6] = _rs(temp2);
  _t1[7] = _t2[7];

  _t1[8] = _t2[8] + _t2[11];
  _t1[9] = _t2[9] + _t2[10];
  _t1[10] = _t2[9] - _t2[10];
  _t1[11] = _t2[8] - _t2[11];
  _t1[12] = -_t2[12] + _t2[15];
  _t1[13] = -_t2[13] + _t2[14];
  _t1[14] = _t2[13] + _t2[14];
  _t1[15] = _t2[12] + _t2[15];

  _t1[16] = _t2[16];
  _t1[17] = _t2[17];
  temp1 = -_t2[18] * _c8 + _t2[29] * _c24;
  temp2 = _t2[18] * _c24 + _t2[29] * _c8;
  _t1[18] = _rs(temp1);
  _t1[29] = _rs(temp2);
  temp1 = -_t2[19] * _c8 + _t2[28] * _c24;
  temp2 = _t2[19] * _c24 + _t2[28] * _c8;
  _t1[19] = _rs(temp1);
  _t1[28] = _rs(temp2);
  temp1 = -_t2[20] * _c24 - _t2[27] * _c8;
  temp2 = -_t2[20] * _c8 + _t2[27] * _c24;
  _t1[20] = _rs(temp1);
  _t1[27] = _rs(temp2);
  temp1 = -_t2[21] * _c24 - _t2[26] * _c8;
  temp2 = -_t2[21] * _c8 + _t2[26] * _c24;
  _t1[21] = _rs(temp1);
  _t1[26] = _rs(temp2);
  _t1[22] = _t2[22];
  _t1[23] = _t2[23];
  _t1[24] = _t2[24];
  _t1[25] = _t2[25];
  _t1[30] = _t2[30];
  _t1[31] = _t2[31];

  // stage 6
  _t2[0] = _t1[0] + _t1[7];
  _t2[1] = _t1[1] + _t1[6];
  _t2[2] = _t1[2] + _t1[5];
  _t2[3] = _t1[3] + _t1[4];
  _t2[4] = _t1[3] - _t1[4];
  _t2[5] = _t1[2] - _t1[5];
  _t2[6] = _t1[1] - _t1[6];
  _t2[7] = _t1[0] - _t1[7];
  _t2[8] = _t1[8];
  _t2[9] = _t1[9];
  temp1 = (-_t1[10] + _t1[13]) * _c16;
  temp2 = (_t1[10] + _t1[13]) * _c16;
  _t2[10] = _rs(temp1);
  _t2[13] = _rs(temp2);
  temp1 = (-_t1[11] + _t1[12]) * _c16;
  temp2 = (_t1[11] + _t1[12]) * _c16;
  _t2[11] = _rs(temp1);
  _t2[12] = _rs(temp2);
  _t2[14] = _t1[14];
  _t2[15] = _t1[15];

  _t2[16] = _t1[16] + _t1[23];
  _t2[17] = _t1[17] + _t1[22];
  _t2[18] = _t1[18] + _t1[21];
  _t2[19] = _t1[19] + _t1[20];
  _t2[20] = _t1[19] - _t1[20];
  _t2[21] = _t1[18] - _t1[21];
  _t2[22] = _t1[17] - _t1[22];
  _t2[23] = _t1[16] - _t1[23];

  _t2[24] = -_t1[24] + _t1[31];
  _t2[25] = -_t1[25] + _t1[30];
  _t2[26] = -_t1[26] + _t1[29];
  _t2[27] = -_t1[27] + _t1[28];
  _t2[28] = _t1[27] + _t1[28];
  _t2[29] = _t1[26] + _t1[29];
  _t2[30] = _t1[25] + _t1[30];
  _t2[31] = _t1[24] + _t1[31];

  // stage 7
  _t1[0] = _t2[0] + _t2[15];
  _t1[1] = _t2[1] + _t2[14];
  _t1[2] = _t2[2] + _t2[13];
  _t1[3] = _t2[3] + _t2[12];
  _t1[4] = _t2[4] + _t2[11];
  _t1[5] = _t2[5] + _t2[10];
  _t1[6] = _t2[6] + _t2[9];
  _t1[7] = _t2[7] + _t2[8];
  _t1[8] = _t2[7] - _t2[8];
  _t1[9] = _t2[6] - _t2[9];
  _t1[10] = _t2[5] - _t2[10];
  _t1[11] = _t2[4] - _t2[11];
  _t1[12] = _t2[3] - _t2[12];
  _t1[13] = _t2[2] - _t2[13];
  _t1[14] = _t2[1] - _t2[14];
  _t1[15] = _t2[0] - _t2[15];

  _t1[16] = _t2[16];
  _t1[17] = _t2[17];
  _t1[18] = _t2[18];
  _t1[19] = _t2[19];
  temp1 = (-_t2[20] + _t2[27]) * _c16;
  temp2 = (_t2[20] + _t2[27]) * _c16;
  _t1[20] = _rs(temp1);
  _t1[27] = _rs(temp2);
  temp1 = (-_t2[21] + _t2[26]) * _c16;
  temp2 = (_t2[21] + _t2[26]) * _c16;
  _t1[21] = _rs(temp1);
  _t1[26] = _rs(temp2);
  temp1 = (-_t2[22] + _t2[25]) * _c16;
  temp2 = (_t2[22] + _t2[25]) * _c16;
  _t1[22] = _rs(temp1);
  _t1[25] = _rs(temp2);
  temp1 = (-_t2[23] + _t2[24]) * _c16;
  temp2 = (_t2[23] + _t2[24]) * _c16;
  _t1[23] = _rs(temp1);
  _t1[24] = _rs(temp2);
  _t1[28] = _t2[28];
  _t1[29] = _t2[29];
  _t1[30] = _t2[30];
  _t1[31] = _t2[31];

  // final stage
  output[outOff + 0] = _t1[0] + _t1[31];
  output[outOff + 1] = _t1[1] + _t1[30];
  output[outOff + 2] = _t1[2] + _t1[29];
  output[outOff + 3] = _t1[3] + _t1[28];
  output[outOff + 4] = _t1[4] + _t1[27];
  output[outOff + 5] = _t1[5] + _t1[26];
  output[outOff + 6] = _t1[6] + _t1[25];
  output[outOff + 7] = _t1[7] + _t1[24];
  output[outOff + 8] = _t1[8] + _t1[23];
  output[outOff + 9] = _t1[9] + _t1[22];
  output[outOff + 10] = _t1[10] + _t1[21];
  output[outOff + 11] = _t1[11] + _t1[20];
  output[outOff + 12] = _t1[12] + _t1[19];
  output[outOff + 13] = _t1[13] + _t1[18];
  output[outOff + 14] = _t1[14] + _t1[17];
  output[outOff + 15] = _t1[15] + _t1[16];
  output[outOff + 16] = _t1[15] - _t1[16];
  output[outOff + 17] = _t1[14] - _t1[17];
  output[outOff + 18] = _t1[13] - _t1[18];
  output[outOff + 19] = _t1[12] - _t1[19];
  output[outOff + 20] = _t1[11] - _t1[20];
  output[outOff + 21] = _t1[10] - _t1[21];
  output[outOff + 22] = _t1[9] - _t1[22];
  output[outOff + 23] = _t1[8] - _t1[23];
  output[outOff + 24] = _t1[7] - _t1[24];
  output[outOff + 25] = _t1[6] - _t1[25];
  output[outOff + 26] = _t1[5] - _t1[26];
  output[outOff + 27] = _t1[4] - _t1[27];
  output[outOff + 28] = _t1[3] - _t1[28];
  output[outOff + 29] = _t1[2] - _t1[29];
  output[outOff + 30] = _t1[1] - _t1[30];
  output[outOff + 31] = _t1[0] - _t1[31];
}

/// Shared 2-D body: `rows` 1-D transforms of the first `rows` input rows into
/// `out` (remaining rows zero, as the `out[] = { 0 }` initialisers), then
/// column transforms, `ROUND_POWER_OF_TWO(.., shift)` and `clip_pixel_add`.
void _inv2d(InvTxfm1d rowFn, InvTxfm1d colFn, int n, int rows, int shift,
    Int16List input, int inOff, Uint8List dest, int destOff, int stride,
    {bool skipZeroRows = false}) {
  final out = _out;
  for (var i = 0; i < rows; ++i) {
    final ip = inOff + i * n, op = i * n;
    if (skipZeroRows) {
      var nz = 0;
      for (var j = 0; j < n; ++j) {
        nz |= input[ip + j];
      }
      if (nz == 0) {
        out.fillRange(op, op + n, 0);
        continue;
      }
    }
    rowFn(input, ip, out, op);
  }
  if (rows < n) out.fillRange(rows * n, n * n, 0);
  final tin = _tmpIn, tout = _tmpOut;
  final round = 1 << (shift - 1);
  for (var i = 0; i < n; ++i) {
    for (var j = 0; j < n; ++j) {
      tin[j] = out[j * n + i];
    }
    colFn(tin, 0, tout, 0);
    var d = destOff + i;
    for (var j = 0; j < n; ++j) {
      dest[d] = _clipAdd(dest[d], (tout[j] + round) >> shift);
      d += stride;
    }
  }
}

/// DC-only body shared by the `vpx_idctNxN_1_add_c` functions.
void _dcAdd(int n, int shift, Int16List input, int inOff, Uint8List dest,
    int destOff, int stride) {
  // `out` is a tran_low_t (int16) in C.
  var out = _rs(input[inOff] * _c16).toSigned(16);
  out = _rs(out * _c16).toSigned(16);
  final a1 = (out + (1 << (shift - 1))) >> shift;
  for (var j = 0; j < n; ++j) {
    final row = destOff + j * stride;
    for (var i = 0; i < n; ++i) {
      dest[row + i] = _clipAdd(dest[row + i], a1);
    }
  }
}

/// Port of `vpx_iwht4x4_16_add_c` (lossless inverse Walsh-Hadamard).
void iwht4x4_16Add(
    Int16List input, int inOff, Uint8List dest, int destOff, int stride) {
  final op = _iwht;
  for (var i = 0; i < 4; i++) {
    final ip = inOff + 4 * i;
    var a1 = input[ip] >> 2;
    var c1 = input[ip + 1] >> 2;
    var d1 = input[ip + 2] >> 2;
    var b1 = input[ip + 3] >> 2;
    a1 += c1;
    d1 -= b1;
    final e1 = (a1 - d1) >> 1;
    b1 = e1 - b1;
    c1 = e1 - c1;
    a1 -= b1;
    d1 += c1;
    op[4 * i] = a1;
    op[4 * i + 1] = b1;
    op[4 * i + 2] = c1;
    op[4 * i + 3] = d1;
  }
  for (var i = 0; i < 4; i++) {
    var a1 = op[i];
    var c1 = op[4 + i];
    var d1 = op[8 + i];
    var b1 = op[12 + i];
    a1 += c1;
    d1 -= b1;
    final e1 = (a1 - d1) >> 1;
    b1 = e1 - b1;
    c1 = e1 - c1;
    a1 -= b1;
    d1 += c1;
    final d = destOff + i;
    dest[d] = _clipAdd(dest[d], a1);
    dest[d + stride] = _clipAdd(dest[d + stride], b1);
    dest[d + 2 * stride] = _clipAdd(dest[d + 2 * stride], c1);
    dest[d + 3 * stride] = _clipAdd(dest[d + 3 * stride], d1);
  }
}

/// Port of `vpx_iwht4x4_1_add_c`.
void iwht4x4_1Add(
    Int16List input, int inOff, Uint8List dest, int destOff, int stride) {
  var a1 = input[inOff] >> 2;
  final e1 = a1 >> 1;
  a1 -= e1;
  // tmp[] is tran_low_t: op[0] = a1, op[1..3] = e1.
  for (var i = 0; i < 4; i++) {
    final t = i == 0 ? a1.toSigned(16) : e1.toSigned(16);
    final e = t >> 1;
    final a = t - e;
    final d = destOff + i;
    dest[d] = _clipAdd(dest[d], a);
    dest[d + stride] = _clipAdd(dest[d + stride], e);
    dest[d + 2 * stride] = _clipAdd(dest[d + 2 * stride], e);
    dest[d + 3 * stride] = _clipAdd(dest[d + 3 * stride], e);
  }
}

/// Port of `vpx_idct4x4_16_add_c`.
void idct4x4_16Add(
        Int16List input, int inOff, Uint8List dest, int destOff, int stride) =>
    _inv2d(idct4, idct4, 4, 4, 4, input, inOff, dest, destOff, stride);

/// Port of `vpx_idct4x4_1_add_c`.
void idct4x4_1Add(
        Int16List input, int inOff, Uint8List dest, int destOff, int stride) =>
    _dcAdd(4, 4, input, inOff, dest, destOff, stride);

/// Port of `vpx_idct8x8_64_add_c`.
void idct8x8_64Add(
        Int16List input, int inOff, Uint8List dest, int destOff, int stride) =>
    _inv2d(idct8, idct8, 8, 8, 5, input, inOff, dest, destOff, stride);

/// Port of `vpx_idct8x8_12_add_c` (non-zero coefficients in the first 4 rows).
void idct8x8_12Add(
        Int16List input, int inOff, Uint8List dest, int destOff, int stride) =>
    _inv2d(idct8, idct8, 8, 4, 5, input, inOff, dest, destOff, stride);

/// Port of `vpx_idct8x8_1_add_c`.
void idct8x8_1Add(
        Int16List input, int inOff, Uint8List dest, int destOff, int stride) =>
    _dcAdd(8, 5, input, inOff, dest, destOff, stride);

/// Port of `vpx_idct16x16_256_add_c`.
void idct16x16_256Add(
        Int16List input, int inOff, Uint8List dest, int destOff, int stride) =>
    _inv2d(idct16, idct16, 16, 16, 6, input, inOff, dest, destOff, stride);

/// Port of `vpx_idct16x16_38_add_c` (non-zero coefficients in the upper-left
/// 8x8).
void idct16x16_38Add(
        Int16List input, int inOff, Uint8List dest, int destOff, int stride) =>
    _inv2d(idct16, idct16, 16, 8, 6, input, inOff, dest, destOff, stride);

/// Port of `vpx_idct16x16_10_add_c` (non-zero coefficients in the upper-left
/// 4x4).
void idct16x16_10Add(
        Int16List input, int inOff, Uint8List dest, int destOff, int stride) =>
    _inv2d(idct16, idct16, 16, 4, 6, input, inOff, dest, destOff, stride);

/// Port of `vpx_idct16x16_1_add_c`.
void idct16x16_1Add(
        Int16List input, int inOff, Uint8List dest, int destOff, int stride) =>
    _dcAdd(16, 6, input, inOff, dest, destOff, stride);

/// Port of `vpx_idct32x32_1024_add_c` (all-zero input rows are skipped).
void idct32x32_1024Add(
        Int16List input, int inOff, Uint8List dest, int destOff, int stride) =>
    _inv2d(idct32, idct32, 32, 32, 6, input, inOff, dest, destOff, stride,
        skipZeroRows: true);

/// Port of `vpx_idct32x32_135_add_c` (non-zero coefficients in the upper-left
/// 16x16).
void idct32x32_135Add(
        Int16List input, int inOff, Uint8List dest, int destOff, int stride) =>
    _inv2d(idct32, idct32, 32, 16, 6, input, inOff, dest, destOff, stride);

/// Port of `vpx_idct32x32_34_add_c` (non-zero coefficients in the upper-left
/// 8x8).
void idct32x32_34Add(
        Int16List input, int inOff, Uint8List dest, int destOff, int stride) =>
    _inv2d(idct32, idct32, 32, 8, 6, input, inOff, dest, destOff, stride);

/// Port of `vpx_idct32x32_1_add_c`.
void idct32x32_1Add(
        Int16List input, int inOff, Uint8List dest, int destOff, int stride) =>
    _dcAdd(32, 6, input, inOff, dest, destOff, stride);

// `IHT_4` / `IHT_8` / `IHT_16` of vp9_idct.c, indexed by TX_TYPE
// (DCT_DCT, ADST_DCT, DCT_ADST, ADST_ADST). Note `transform_2d` is
// `{ cols, rows }`: ADST_DCT means ADST vertically, DCT horizontally.
const List<InvTxfm1d> _iht4Rows = [idct4, idct4, iadst4, iadst4];
const List<InvTxfm1d> _iht4Cols = [idct4, iadst4, idct4, iadst4];
const List<InvTxfm1d> _iht8Rows = [idct8, idct8, iadst8, iadst8];
const List<InvTxfm1d> _iht8Cols = [idct8, iadst8, idct8, iadst8];
const List<InvTxfm1d> _iht16Rows = [idct16, idct16, iadst16, iadst16];
const List<InvTxfm1d> _iht16Cols = [idct16, iadst16, idct16, iadst16];

/// Port of `vp9_iht4x4_16_add_c`.
void iht4x4_16Add(Int16List input, int inOff, Uint8List dest, int destOff,
        int stride, int txType) =>
    _inv2d(_iht4Rows[txType], _iht4Cols[txType], 4, 4, 4, input, inOff, dest,
        destOff, stride);

/// Port of `vp9_iht8x8_64_add_c`.
void iht8x8_64Add(Int16List input, int inOff, Uint8List dest, int destOff,
        int stride, int txType) =>
    _inv2d(_iht8Rows[txType], _iht8Cols[txType], 8, 8, 5, input, inOff, dest,
        destOff, stride);

/// Port of `vp9_iht16x16_256_add_c`.
void iht16x16_256Add(Int16List input, int inOff, Uint8List dest, int destOff,
        int stride, int txType) =>
    _inv2d(_iht16Rows[txType], _iht16Cols[txType], 16, 16, 6, input, inOff,
        dest, destOff, stride);

/// Port of `vp9_idct4x4_add`.
void vp9Idct4x4Add(Int16List input, int inOff, Uint8List dest, int destOff,
    int stride, int eob) {
  if (eob > 1) {
    idct4x4_16Add(input, inOff, dest, destOff, stride);
  } else {
    idct4x4_1Add(input, inOff, dest, destOff, stride);
  }
}

/// Port of `vp9_iwht4x4_add`.
void vp9Iwht4x4Add(Int16List input, int inOff, Uint8List dest, int destOff,
    int stride, int eob) {
  if (eob > 1) {
    iwht4x4_16Add(input, inOff, dest, destOff, stride);
  } else {
    iwht4x4_1Add(input, inOff, dest, destOff, stride);
  }
}

/// Port of `vp9_idct8x8_add`.
void vp9Idct8x8Add(Int16List input, int inOff, Uint8List dest, int destOff,
    int stride, int eob) {
  if (eob == 1) {
    idct8x8_1Add(input, inOff, dest, destOff, stride);
  } else if (eob <= 12) {
    idct8x8_12Add(input, inOff, dest, destOff, stride);
  } else {
    idct8x8_64Add(input, inOff, dest, destOff, stride);
  }
}

/// Port of `vp9_idct16x16_add`.
void vp9Idct16x16Add(Int16List input, int inOff, Uint8List dest, int destOff,
    int stride, int eob) {
  if (eob == 1) {
    idct16x16_1Add(input, inOff, dest, destOff, stride);
  } else if (eob <= 10) {
    idct16x16_10Add(input, inOff, dest, destOff, stride);
  } else if (eob <= 38) {
    idct16x16_38Add(input, inOff, dest, destOff, stride);
  } else {
    idct16x16_256Add(input, inOff, dest, destOff, stride);
  }
}

/// Port of `vp9_idct32x32_add`.
void vp9Idct32x32Add(Int16List input, int inOff, Uint8List dest, int destOff,
    int stride, int eob) {
  if (eob == 1) {
    idct32x32_1Add(input, inOff, dest, destOff, stride);
  } else if (eob <= 34) {
    idct32x32_34Add(input, inOff, dest, destOff, stride);
  } else if (eob <= 135) {
    idct32x32_135Add(input, inOff, dest, destOff, stride);
  } else {
    idct32x32_1024Add(input, inOff, dest, destOff, stride);
  }
}

/// Port of `vp9_iht4x4_add` (`txType` 0 = DCT_DCT uses the eob dispatch).
void vp9Iht4x4Add(Int16List input, int inOff, Uint8List dest, int destOff,
    int stride, int eob, int txType) {
  if (txType == 0) {
    vp9Idct4x4Add(input, inOff, dest, destOff, stride, eob);
  } else {
    iht4x4_16Add(input, inOff, dest, destOff, stride, txType);
  }
}

/// Port of `vp9_iht8x8_add`.
void vp9Iht8x8Add(Int16List input, int inOff, Uint8List dest, int destOff,
    int stride, int eob, int txType) {
  if (txType == 0) {
    vp9Idct8x8Add(input, inOff, dest, destOff, stride, eob);
  } else {
    iht8x8_64Add(input, inOff, dest, destOff, stride, txType);
  }
}

/// Port of `vp9_iht16x16_add`.
void vp9Iht16x16Add(Int16List input, int inOff, Uint8List dest, int destOff,
    int stride, int eob, int txType) {
  if (txType == 0) {
    vp9Idct16x16Add(input, inOff, dest, destOff, stride, eob);
  } else {
    iht16x16_256Add(input, inOff, dest, destOff, stride, txType);
  }
}
