// Forward transforms: port of libvpx 1.16.0 vpx_dsp/fwd_txfm.c and
// vp9/encoder/vp9_dct.c (generic C, 8-bit), bit-exact. `tran_low_t` is
// int16 (outputs and the int16 scratch arrays truncate like the C stores),
// `tran_high_t` is int32; for residual inputs (|x| <= 255) no int32
// intermediate overflows, so Dart's 64-bit ints give the same results.
//
// Residuals are `input[inOff + row * stride + col]`; coefficients are
// written row-major to `output[outOff..]`.
//
// GENERATED in part by a C-to-Dart translation of the libvpx sources; the
// 1-D kernels below mirror the C statement by statement.

// ignore_for_file: prefer_final_locals, unnecessary_parenthesis

import 'dart:typed_data';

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

const _sinpi1 = 5283;
const _sinpi2 = 9929;
const _sinpi3 = 13377;
const _sinpi4 = 15212;

/// fdct_round_shift / dct_32_round: ROUND_POWER_OF_TWO(x, 14).
@pragma('vm:prefer-inline')
int _frs(int x) => (x + 8192) >> 14;

/// half_round_shift.
@pragma('vm:prefer-inline')
int _hrs(int x) => (x + 1 + (x < 0 ? 1 : 0)) >> 2;

/// (tran_low_t) cast.
@pragma('vm:prefer-inline')
int _lo(int x) => x.toSigned(16);

void _fdct4(Int16List input, Int16List output) {
  final step = _step4;
  int temp1, temp2;

  step[0] = input[0] + input[3];
  step[1] = input[1] + input[2];
  step[2] = input[1] - input[2];
  step[3] = input[0] - input[3];

  temp1 = (step[0] + step[1]) * _c16;
  temp2 = (step[0] - step[1]) * _c16;
  output[0] = _lo(_frs(temp1));
  output[2] = _lo(_frs(temp2));
  temp1 = step[2] * _c24 + step[3] * _c8;
  temp2 = -step[2] * _c8 + step[3] * _c24;
  output[1] = _lo(_frs(temp1));
  output[3] = _lo(_frs(temp2));
}

void _fdct8(Int16List input, Int16List output) {
  int s0, s1, s2, s3, s4, s5, s6, s7; // canbe16
  int t0, t1, t2, t3; // needs32
  int x0, x1, x2, x3; // canbe16

  // stage 1
  s0 = input[0] + input[7];
  s1 = input[1] + input[6];
  s2 = input[2] + input[5];
  s3 = input[3] + input[4];
  s4 = input[3] - input[4];
  s5 = input[2] - input[5];
  s6 = input[1] - input[6];
  s7 = input[0] - input[7];

  // fdct4(step, step);
  x0 = s0 + s3;
  x1 = s1 + s2;
  x2 = s1 - s2;
  x3 = s0 - s3;
  t0 = (x0 + x1) * _c16;
  t1 = (x0 - x1) * _c16;
  t2 = x2 * _c24 + x3 * _c8;
  t3 = -x2 * _c8 + x3 * _c24;
  output[0] = _lo(_frs(t0));
  output[2] = _lo(_frs(t2));
  output[4] = _lo(_frs(t1));
  output[6] = _lo(_frs(t3));

  // Stage 2
  t0 = (s6 - s5) * _c16;
  t1 = (s6 + s5) * _c16;
  t2 = _lo(_frs(t0));
  t3 = _lo(_frs(t1));

  // Stage 3
  x0 = s4 + t2;
  x1 = s4 - t2;
  x2 = s7 - t3;
  x3 = s7 + t3;

  // Stage 4
  t0 = x0 * _c28 + x3 * _c4;
  t1 = x1 * _c12 + x2 * _c20;
  t2 = x2 * _c12 + x1 * -_c20;
  t3 = x3 * _c28 + x0 * -_c4;
  output[1] = _lo(_frs(t0));
  output[3] = _lo(_frs(t2));
  output[5] = _lo(_frs(t1));
  output[7] = _lo(_frs(t3));
}

void _fdct16(Int16List inp, Int16List outp) {
  final step1 = _step18; // canbe16
  final step2 = _step28; // canbe16
  final step3 = _step38; // canbe16
  final input = _input8; // canbe16
  int temp1, temp2; // needs32

  // step 1
  input[0] = inp[0] + inp[15];
  input[1] = inp[1] + inp[14];
  input[2] = inp[2] + inp[13];
  input[3] = inp[3] + inp[12];
  input[4] = inp[4] + inp[11];
  input[5] = inp[5] + inp[10];
  input[6] = inp[6] + inp[9];
  input[7] = inp[7] + inp[8];

  step1[0] = inp[7] - inp[8];
  step1[1] = inp[6] - inp[9];
  step1[2] = inp[5] - inp[10];
  step1[3] = inp[4] - inp[11];
  step1[4] = inp[3] - inp[12];
  step1[5] = inp[2] - inp[13];
  step1[6] = inp[1] - inp[14];
  step1[7] = inp[0] - inp[15];

  // fdct8(step, step);
  {
    int s0, s1, s2, s3, s4, s5, s6, s7; // canbe16
    int t0, t1, t2, t3; // needs32
    int x0, x1, x2, x3; // canbe16

    // stage 1
    s0 = input[0] + input[7];
    s1 = input[1] + input[6];
    s2 = input[2] + input[5];
    s3 = input[3] + input[4];
    s4 = input[3] - input[4];
    s5 = input[2] - input[5];
    s6 = input[1] - input[6];
    s7 = input[0] - input[7];

    // fdct4(step, step);
    x0 = s0 + s3;
    x1 = s1 + s2;
    x2 = s1 - s2;
    x3 = s0 - s3;
    t0 = (x0 + x1) * _c16;
    t1 = (x0 - x1) * _c16;
    t2 = x3 * _c8 + x2 * _c24;
    t3 = x3 * _c24 - x2 * _c8;
    outp[0] = _lo(_frs(t0));
    outp[4] = _lo(_frs(t2));
    outp[8] = _lo(_frs(t1));
    outp[12] = _lo(_frs(t3));

    // Stage 2
    t0 = (s6 - s5) * _c16;
    t1 = (s6 + s5) * _c16;
    t2 = _frs(t0);
    t3 = _frs(t1);

    // Stage 3
    x0 = s4 + t2;
    x1 = s4 - t2;
    x2 = s7 - t3;
    x3 = s7 + t3;

    // Stage 4
    t0 = x0 * _c28 + x3 * _c4;
    t1 = x1 * _c12 + x2 * _c20;
    t2 = x2 * _c12 + x1 * -_c20;
    t3 = x3 * _c28 + x0 * -_c4;
    outp[2] = _lo(_frs(t0));
    outp[6] = _lo(_frs(t2));
    outp[10] = _lo(_frs(t1));
    outp[14] = _lo(_frs(t3));
  }

  // step 2
  temp1 = (step1[5] - step1[2]) * _c16;
  temp2 = (step1[4] - step1[3]) * _c16;
  step2[2] = _frs(temp1);
  step2[3] = _frs(temp2);
  temp1 = (step1[4] + step1[3]) * _c16;
  temp2 = (step1[5] + step1[2]) * _c16;
  step2[4] = _frs(temp1);
  step2[5] = _frs(temp2);

  // step 3
  step3[0] = step1[0] + step2[3];
  step3[1] = step1[1] + step2[2];
  step3[2] = step1[1] - step2[2];
  step3[3] = step1[0] - step2[3];
  step3[4] = step1[7] - step2[4];
  step3[5] = step1[6] - step2[5];
  step3[6] = step1[6] + step2[5];
  step3[7] = step1[7] + step2[4];

  // step 4
  temp1 = step3[1] * -_c8 + step3[6] * _c24;
  temp2 = step3[2] * _c24 + step3[5] * _c8;
  step2[1] = _frs(temp1);
  step2[2] = _frs(temp2);
  temp1 = step3[2] * _c8 - step3[5] * _c24;
  temp2 = step3[1] * _c24 + step3[6] * _c8;
  step2[5] = _frs(temp1);
  step2[6] = _frs(temp2);

  // step 5
  step1[0] = step3[0] + step2[1];
  step1[1] = step3[0] - step2[1];
  step1[2] = step3[3] + step2[2];
  step1[3] = step3[3] - step2[2];
  step1[4] = step3[4] - step2[5];
  step1[5] = step3[4] + step2[5];
  step1[6] = step3[7] - step2[6];
  step1[7] = step3[7] + step2[6];

  // step 6
  temp1 = step1[0] * _c30 + step1[7] * _c2;
  temp2 = step1[1] * _c14 + step1[6] * _c18;
  outp[1] = _lo(_frs(temp1));
  outp[9] = _lo(_frs(temp2));

  temp1 = step1[2] * _c22 + step1[5] * _c10;
  temp2 = step1[3] * _c6 + step1[4] * _c26;
  outp[5] = _lo(_frs(temp1));
  outp[13] = _lo(_frs(temp2));

  temp1 = step1[3] * -_c26 + step1[4] * _c6;
  temp2 = step1[2] * -_c10 + step1[5] * _c22;
  outp[3] = _lo(_frs(temp1));
  outp[11] = _lo(_frs(temp2));

  temp1 = step1[1] * -_c18 + step1[6] * _c14;
  temp2 = step1[0] * -_c2 + step1[7] * _c30;
  outp[7] = _lo(_frs(temp1));
  outp[15] = _lo(_frs(temp2));
}

void _fadst4(Int16List input, Int16List output) {
  int x0, x1, x2, x3;
  int s0, s1, s2, s3, s4, s5, s6, s7;

  x0 = input[0];
  x1 = input[1];
  x2 = input[2];
  x3 = input[3];

  if ((x0 | x1 | x2 | x3) == 0) {
    output[0] = output[1] = output[2] = output[3] = 0;
    return;
  }

  s0 = _sinpi1 * x0;
  s1 = _sinpi4 * x0;
  s2 = _sinpi2 * x1;
  s3 = _sinpi1 * x1;
  s4 = _sinpi3 * x2;
  s5 = _sinpi4 * x3;
  s6 = _sinpi2 * x3;
  s7 = x0 + x1 - x3;

  x0 = s0 + s2 + s5;
  x1 = _sinpi3 * s7;
  x2 = s1 - s3 + s6;
  x3 = s4;

  s0 = x0 + x3;
  s1 = x1;
  s2 = x2 - x3;
  s3 = x2 - x0 + x3;

  // 1-D transform scaling factor is sqrt(2).
  output[0] = _lo(_frs(s0));
  output[1] = _lo(_frs(s1));
  output[2] = _lo(_frs(s2));
  output[3] = _lo(_frs(s3));
}

void _fadst8(Int16List input, Int16List output) {
  int s0, s1, s2, s3, s4, s5, s6, s7;

  int x0 = input[7];
  int x1 = input[0];
  int x2 = input[5];
  int x3 = input[2];
  int x4 = input[3];
  int x5 = input[4];
  int x6 = input[1];
  int x7 = input[6];

  // stage 1
  s0 = _c2 * x0 + _c30 * x1;
  s1 = _c30 * x0 - _c2 * x1;
  s2 = _c10 * x2 + _c22 * x3;
  s3 = _c22 * x2 - _c10 * x3;
  s4 = _c18 * x4 + _c14 * x5;
  s5 = _c14 * x4 - _c18 * x5;
  s6 = _c26 * x6 + _c6 * x7;
  s7 = _c6 * x6 - _c26 * x7;

  x0 = _frs(s0 + s4);
  x1 = _frs(s1 + s5);
  x2 = _frs(s2 + s6);
  x3 = _frs(s3 + s7);
  x4 = _frs(s0 - s4);
  x5 = _frs(s1 - s5);
  x6 = _frs(s2 - s6);
  x7 = _frs(s3 - s7);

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
  x4 = _frs(s4 + s6);
  x5 = _frs(s5 + s7);
  x6 = _frs(s4 - s6);
  x7 = _frs(s5 - s7);

  // stage 3
  s2 = _c16 * (x2 + x3);
  s3 = _c16 * (x2 - x3);
  s6 = _c16 * (x6 + x7);
  s7 = _c16 * (x6 - x7);

  x2 = _frs(s2);
  x3 = _frs(s3);
  x6 = _frs(s6);
  x7 = _frs(s7);

  output[0] = _lo(x0);
  output[1] = _lo(-x4);
  output[2] = _lo(x6);
  output[3] = _lo(-x2);
  output[4] = _lo(x3);
  output[5] = _lo(-x7);
  output[6] = _lo(x5);
  output[7] = _lo(-x1);
}

void _fadst16(Int16List input, Int16List output) {
  int s0, s1, s2, s3, s4, s5, s6, s7, s8;
  int s9, s10, s11, s12, s13, s14, s15;

  int x0 = input[15];
  int x1 = input[0];
  int x2 = input[13];
  int x3 = input[2];
  int x4 = input[11];
  int x5 = input[4];
  int x6 = input[9];
  int x7 = input[6];
  int x8 = input[7];
  int x9 = input[8];
  int x10 = input[5];
  int x11 = input[10];
  int x12 = input[3];
  int x13 = input[12];
  int x14 = input[1];
  int x15 = input[14];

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

  x0 = _frs(s0 + s8);
  x1 = _frs(s1 + s9);
  x2 = _frs(s2 + s10);
  x3 = _frs(s3 + s11);
  x4 = _frs(s4 + s12);
  x5 = _frs(s5 + s13);
  x6 = _frs(s6 + s14);
  x7 = _frs(s7 + s15);
  x8 = _frs(s0 - s8);
  x9 = _frs(s1 - s9);
  x10 = _frs(s2 - s10);
  x11 = _frs(s3 - s11);
  x12 = _frs(s4 - s12);
  x13 = _frs(s5 - s13);
  x14 = _frs(s6 - s14);
  x15 = _frs(s7 - s15);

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
  x8 = _frs(s8 + s12);
  x9 = _frs(s9 + s13);
  x10 = _frs(s10 + s14);
  x11 = _frs(s11 + s15);
  x12 = _frs(s8 - s12);
  x13 = _frs(s9 - s13);
  x14 = _frs(s10 - s14);
  x15 = _frs(s11 - s15);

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
  x4 = _frs(s4 + s6);
  x5 = _frs(s5 + s7);
  x6 = _frs(s4 - s6);
  x7 = _frs(s5 - s7);
  x8 = s8 + s10;
  x9 = s9 + s11;
  x10 = s8 - s10;
  x11 = s9 - s11;
  x12 = _frs(s12 + s14);
  x13 = _frs(s13 + s15);
  x14 = _frs(s12 - s14);
  x15 = _frs(s13 - s15);

  // stage 4
  s2 = (-_c16) * (x2 + x3);
  s3 = _c16 * (x2 - x3);
  s6 = _c16 * (x6 + x7);
  s7 = _c16 * (-x6 + x7);
  s10 = _c16 * (x10 + x11);
  s11 = _c16 * (-x10 + x11);
  s14 = (-_c16) * (x14 + x15);
  s15 = _c16 * (x14 - x15);

  x2 = _frs(s2);
  x3 = _frs(s3);
  x6 = _frs(s6);
  x7 = _frs(s7);
  x10 = _frs(s10);
  x11 = _frs(s11);
  x14 = _frs(s14);
  x15 = _frs(s15);

  output[0] = _lo(x0);
  output[1] = _lo(-x8);
  output[2] = _lo(x12);
  output[3] = _lo(-x4);
  output[4] = _lo(x6);
  output[5] = _lo(x14);
  output[6] = _lo(x10);
  output[7] = _lo(x2);
  output[8] = _lo(x3);
  output[9] = _lo(x11);
  output[10] = _lo(x15);
  output[11] = _lo(x7);
  output[12] = _lo(x5);
  output[13] = _lo(-x13);
  output[14] = _lo(x9);
  output[15] = _lo(-x1);
}

void _fdct32(Int32List input, Int32List output, bool round) {
  final step = _step32;
  // Stage 1
  step[0] = input[0] + input[(32 - 1)];
  step[1] = input[1] + input[(32 - 2)];
  step[2] = input[2] + input[(32 - 3)];
  step[3] = input[3] + input[(32 - 4)];
  step[4] = input[4] + input[(32 - 5)];
  step[5] = input[5] + input[(32 - 6)];
  step[6] = input[6] + input[(32 - 7)];
  step[7] = input[7] + input[(32 - 8)];
  step[8] = input[8] + input[(32 - 9)];
  step[9] = input[9] + input[(32 - 10)];
  step[10] = input[10] + input[(32 - 11)];
  step[11] = input[11] + input[(32 - 12)];
  step[12] = input[12] + input[(32 - 13)];
  step[13] = input[13] + input[(32 - 14)];
  step[14] = input[14] + input[(32 - 15)];
  step[15] = input[15] + input[(32 - 16)];
  step[16] = -input[16] + input[(32 - 17)];
  step[17] = -input[17] + input[(32 - 18)];
  step[18] = -input[18] + input[(32 - 19)];
  step[19] = -input[19] + input[(32 - 20)];
  step[20] = -input[20] + input[(32 - 21)];
  step[21] = -input[21] + input[(32 - 22)];
  step[22] = -input[22] + input[(32 - 23)];
  step[23] = -input[23] + input[(32 - 24)];
  step[24] = -input[24] + input[(32 - 25)];
  step[25] = -input[25] + input[(32 - 26)];
  step[26] = -input[26] + input[(32 - 27)];
  step[27] = -input[27] + input[(32 - 28)];
  step[28] = -input[28] + input[(32 - 29)];
  step[29] = -input[29] + input[(32 - 30)];
  step[30] = -input[30] + input[(32 - 31)];
  step[31] = -input[31] + input[(32 - 32)];

  // Stage 2
  output[0] = step[0] + step[16 - 1];
  output[1] = step[1] + step[16 - 2];
  output[2] = step[2] + step[16 - 3];
  output[3] = step[3] + step[16 - 4];
  output[4] = step[4] + step[16 - 5];
  output[5] = step[5] + step[16 - 6];
  output[6] = step[6] + step[16 - 7];
  output[7] = step[7] + step[16 - 8];
  output[8] = -step[8] + step[16 - 9];
  output[9] = -step[9] + step[16 - 10];
  output[10] = -step[10] + step[16 - 11];
  output[11] = -step[11] + step[16 - 12];
  output[12] = -step[12] + step[16 - 13];
  output[13] = -step[13] + step[16 - 14];
  output[14] = -step[14] + step[16 - 15];
  output[15] = -step[15] + step[16 - 16];

  output[16] = step[16];
  output[17] = step[17];
  output[18] = step[18];
  output[19] = step[19];

  output[20] = _frs((-step[20] + step[27]) * _c16);
  output[21] = _frs((-step[21] + step[26]) * _c16);
  output[22] = _frs((-step[22] + step[25]) * _c16);
  output[23] = _frs((-step[23] + step[24]) * _c16);

  output[24] = _frs((step[24] + step[23]) * _c16);
  output[25] = _frs((step[25] + step[22]) * _c16);
  output[26] = _frs((step[26] + step[21]) * _c16);
  output[27] = _frs((step[27] + step[20]) * _c16);

  output[28] = step[28];
  output[29] = step[29];
  output[30] = step[30];
  output[31] = step[31];

  // dump the magnitude by 4, hence the intermediate values are within
  // the range of 16 bits.
  if (round) {
    output[0] = _hrs(output[0]);
    output[1] = _hrs(output[1]);
    output[2] = _hrs(output[2]);
    output[3] = _hrs(output[3]);
    output[4] = _hrs(output[4]);
    output[5] = _hrs(output[5]);
    output[6] = _hrs(output[6]);
    output[7] = _hrs(output[7]);
    output[8] = _hrs(output[8]);
    output[9] = _hrs(output[9]);
    output[10] = _hrs(output[10]);
    output[11] = _hrs(output[11]);
    output[12] = _hrs(output[12]);
    output[13] = _hrs(output[13]);
    output[14] = _hrs(output[14]);
    output[15] = _hrs(output[15]);

    output[16] = _hrs(output[16]);
    output[17] = _hrs(output[17]);
    output[18] = _hrs(output[18]);
    output[19] = _hrs(output[19]);
    output[20] = _hrs(output[20]);
    output[21] = _hrs(output[21]);
    output[22] = _hrs(output[22]);
    output[23] = _hrs(output[23]);
    output[24] = _hrs(output[24]);
    output[25] = _hrs(output[25]);
    output[26] = _hrs(output[26]);
    output[27] = _hrs(output[27]);
    output[28] = _hrs(output[28]);
    output[29] = _hrs(output[29]);
    output[30] = _hrs(output[30]);
    output[31] = _hrs(output[31]);
  }

  // Stage 3
  step[0] = output[0] + output[(8 - 1)];
  step[1] = output[1] + output[(8 - 2)];
  step[2] = output[2] + output[(8 - 3)];
  step[3] = output[3] + output[(8 - 4)];
  step[4] = -output[4] + output[(8 - 5)];
  step[5] = -output[5] + output[(8 - 6)];
  step[6] = -output[6] + output[(8 - 7)];
  step[7] = -output[7] + output[(8 - 8)];
  step[8] = output[8];
  step[9] = output[9];
  step[10] = _frs((-output[10] + output[13]) * _c16);
  step[11] = _frs((-output[11] + output[12]) * _c16);
  step[12] = _frs((output[12] + output[11]) * _c16);
  step[13] = _frs((output[13] + output[10]) * _c16);
  step[14] = output[14];
  step[15] = output[15];

  step[16] = output[16] + output[23];
  step[17] = output[17] + output[22];
  step[18] = output[18] + output[21];
  step[19] = output[19] + output[20];
  step[20] = -output[20] + output[19];
  step[21] = -output[21] + output[18];
  step[22] = -output[22] + output[17];
  step[23] = -output[23] + output[16];
  step[24] = -output[24] + output[31];
  step[25] = -output[25] + output[30];
  step[26] = -output[26] + output[29];
  step[27] = -output[27] + output[28];
  step[28] = output[28] + output[27];
  step[29] = output[29] + output[26];
  step[30] = output[30] + output[25];
  step[31] = output[31] + output[24];

  // Stage 4
  output[0] = step[0] + step[3];
  output[1] = step[1] + step[2];
  output[2] = -step[2] + step[1];
  output[3] = -step[3] + step[0];
  output[4] = step[4];
  output[5] = _frs((-step[5] + step[6]) * _c16);
  output[6] = _frs((step[6] + step[5]) * _c16);
  output[7] = step[7];
  output[8] = step[8] + step[11];
  output[9] = step[9] + step[10];
  output[10] = -step[10] + step[9];
  output[11] = -step[11] + step[8];
  output[12] = -step[12] + step[15];
  output[13] = -step[13] + step[14];
  output[14] = step[14] + step[13];
  output[15] = step[15] + step[12];

  output[16] = step[16];
  output[17] = step[17];
  output[18] = _frs(step[18] * -_c8 + step[29] * _c24);
  output[19] = _frs(step[19] * -_c8 + step[28] * _c24);
  output[20] = _frs(step[20] * -_c24 + step[27] * -_c8);
  output[21] = _frs(step[21] * -_c24 + step[26] * -_c8);
  output[22] = step[22];
  output[23] = step[23];
  output[24] = step[24];
  output[25] = step[25];
  output[26] = _frs(step[26] * _c24 + step[21] * -_c8);
  output[27] = _frs(step[27] * _c24 + step[20] * -_c8);
  output[28] = _frs(step[28] * _c8 + step[19] * _c24);
  output[29] = _frs(step[29] * _c8 + step[18] * _c24);
  output[30] = step[30];
  output[31] = step[31];

  // Stage 5
  step[0] = _frs((output[0] + output[1]) * _c16);
  step[1] = _frs((-output[1] + output[0]) * _c16);
  step[2] = _frs(output[2] * _c24 + output[3] * _c8);
  step[3] = _frs(output[3] * _c24 - output[2] * _c8);
  step[4] = output[4] + output[5];
  step[5] = -output[5] + output[4];
  step[6] = -output[6] + output[7];
  step[7] = output[7] + output[6];
  step[8] = output[8];
  step[9] = _frs(output[9] * -_c8 + output[14] * _c24);
  step[10] = _frs(output[10] * -_c24 + output[13] * -_c8);
  step[11] = output[11];
  step[12] = output[12];
  step[13] = _frs(output[13] * _c24 + output[10] * -_c8);
  step[14] = _frs(output[14] * _c8 + output[9] * _c24);
  step[15] = output[15];

  step[16] = output[16] + output[19];
  step[17] = output[17] + output[18];
  step[18] = -output[18] + output[17];
  step[19] = -output[19] + output[16];
  step[20] = -output[20] + output[23];
  step[21] = -output[21] + output[22];
  step[22] = output[22] + output[21];
  step[23] = output[23] + output[20];
  step[24] = output[24] + output[27];
  step[25] = output[25] + output[26];
  step[26] = -output[26] + output[25];
  step[27] = -output[27] + output[24];
  step[28] = -output[28] + output[31];
  step[29] = -output[29] + output[30];
  step[30] = output[30] + output[29];
  step[31] = output[31] + output[28];

  // Stage 6
  output[0] = step[0];
  output[1] = step[1];
  output[2] = step[2];
  output[3] = step[3];
  output[4] = _frs(step[4] * _c28 + step[7] * _c4);
  output[5] = _frs(step[5] * _c12 + step[6] * _c20);
  output[6] = _frs(step[6] * _c12 + step[5] * -_c20);
  output[7] = _frs(step[7] * _c28 + step[4] * -_c4);
  output[8] = step[8] + step[9];
  output[9] = -step[9] + step[8];
  output[10] = -step[10] + step[11];
  output[11] = step[11] + step[10];
  output[12] = step[12] + step[13];
  output[13] = -step[13] + step[12];
  output[14] = -step[14] + step[15];
  output[15] = step[15] + step[14];

  output[16] = step[16];
  output[17] = _frs(step[17] * -_c4 + step[30] * _c28);
  output[18] = _frs(step[18] * -_c28 + step[29] * -_c4);
  output[19] = step[19];
  output[20] = step[20];
  output[21] = _frs(step[21] * -_c20 + step[26] * _c12);
  output[22] = _frs(step[22] * -_c12 + step[25] * -_c20);
  output[23] = step[23];
  output[24] = step[24];
  output[25] = _frs(step[25] * _c12 + step[22] * -_c20);
  output[26] = _frs(step[26] * _c20 + step[21] * _c12);
  output[27] = step[27];
  output[28] = step[28];
  output[29] = _frs(step[29] * _c28 + step[18] * -_c4);
  output[30] = _frs(step[30] * _c4 + step[17] * _c28);
  output[31] = step[31];

  // Stage 7
  step[0] = output[0];
  step[1] = output[1];
  step[2] = output[2];
  step[3] = output[3];
  step[4] = output[4];
  step[5] = output[5];
  step[6] = output[6];
  step[7] = output[7];
  step[8] = _frs(output[8] * _c30 + output[15] * _c2);
  step[9] = _frs(output[9] * _c14 + output[14] * _c18);
  step[10] = _frs(output[10] * _c22 + output[13] * _c10);
  step[11] = _frs(output[11] * _c6 + output[12] * _c26);
  step[12] = _frs(output[12] * _c6 + output[11] * -_c26);
  step[13] = _frs(output[13] * _c22 + output[10] * -_c10);
  step[14] = _frs(output[14] * _c14 + output[9] * -_c18);
  step[15] = _frs(output[15] * _c30 + output[8] * -_c2);

  step[16] = output[16] + output[17];
  step[17] = -output[17] + output[16];
  step[18] = -output[18] + output[19];
  step[19] = output[19] + output[18];
  step[20] = output[20] + output[21];
  step[21] = -output[21] + output[20];
  step[22] = -output[22] + output[23];
  step[23] = output[23] + output[22];
  step[24] = output[24] + output[25];
  step[25] = -output[25] + output[24];
  step[26] = -output[26] + output[27];
  step[27] = output[27] + output[26];
  step[28] = output[28] + output[29];
  step[29] = -output[29] + output[28];
  step[30] = -output[30] + output[31];
  step[31] = output[31] + output[30];

  // Final stage --- outputs indices are bit-reversed.
  output[0] = step[0];
  output[16] = step[1];
  output[8] = step[2];
  output[24] = step[3];
  output[4] = step[4];
  output[20] = step[5];
  output[12] = step[6];
  output[28] = step[7];
  output[2] = step[8];
  output[18] = step[9];
  output[10] = step[10];
  output[26] = step[11];
  output[6] = step[12];
  output[22] = step[13];
  output[14] = step[14];
  output[30] = step[15];

  output[1] = _frs(step[16] * _c31 + step[31] * _c1);
  output[17] = _frs(step[17] * _c15 + step[30] * _c17);
  output[9] = _frs(step[18] * _c23 + step[29] * _c9);
  output[25] = _frs(step[19] * _c7 + step[28] * _c25);
  output[5] = _frs(step[20] * _c27 + step[27] * _c5);
  output[21] = _frs(step[21] * _c11 + step[26] * _c21);
  output[13] = _frs(step[22] * _c19 + step[25] * _c13);
  output[29] = _frs(step[23] * _c3 + step[24] * _c29);
  output[3] = _frs(step[24] * _c3 + step[23] * -_c29);
  output[19] = _frs(step[25] * _c19 + step[22] * -_c13);
  output[11] = _frs(step[26] * _c11 + step[21] * -_c21);
  output[27] = _frs(step[27] * _c27 + step[20] * -_c5);
  output[7] = _frs(step[28] * _c7 + step[19] * -_c25);
  output[23] = _frs(step[29] * _c23 + step[18] * -_c9);
  output[15] = _frs(step[30] * _c15 + step[17] * -_c17);
  output[31] = _frs(step[31] * _c31 + step[16] * -_c1);
}

final _input8 = Int32List(8);
final _step18 = Int32List(8);
final _step28 = Int32List(8);
final _step32 = Int32List(32);
final _step38 = Int32List(8);
final _step4 = Int32List(4);

/// A 1-D forward transform (`transform_1d`).
typedef _Fwd1d = void Function(Int16List input, Int16List output);

final _tmp4in = Int16List(4), _tmp4out = Int16List(4), _out4 = Int16List(16);
final _tmp8in = Int16List(8), _tmp8out = Int16List(8), _out8 = Int16List(64);
final _tmp16in = Int16List(16), _tmp16out = Int16List(16);
final _out16 = Int16List(256);
final _f32in = Int32List(32), _f32out = Int32List(32);
final _f32 = Int32List(32 * 32);

/// vpx_fdct4x4_c.
void vpxFdct4x4(
    Int16List input, int inOff, int stride, Int16List output, int outOff) {
  final interm = _out4;
  for (var pass = 0; pass < 2; ++pass) {
    final out = pass == 0 ? interm : output;
    final ob = pass == 0 ? 0 : outOff;
    for (var i = 0; i < 4; ++i) {
      int i0, i1, i2, i3;
      if (pass == 0) {
        final p = inOff + i;
        i0 = input[p] * 16;
        i1 = input[p + stride] * 16;
        i2 = input[p + 2 * stride] * 16;
        i3 = input[p + 3 * stride] * 16;
        if (i == 0 && i0 != 0) ++i0;
      } else {
        i0 = interm[i];
        i1 = interm[i + 4];
        i2 = interm[i + 8];
        i3 = interm[i + 12];
      }
      final s0 = i0 + i3, s1 = i1 + i2, s2 = i1 - i2, s3 = i0 - i3;
      final o = ob + i * 4;
      out[o] = _frs((s0 + s1) * _c16);
      out[o + 2] = _frs((s0 - s1) * _c16);
      out[o + 1] = _frs(s2 * _c24 + s3 * _c8);
      out[o + 3] = _frs(-s2 * _c8 + s3 * _c24);
    }
  }
  for (var k = 0; k < 16; ++k) {
    output[outOff + k] = (output[outOff + k] + 1) >> 2;
  }
}

/// vpx_fdct8x8_c.
void vpxFdct8x8(
    Int16List input, int inOff, int stride, Int16List output, int outOff) {
  final interm = _out8;
  for (var pass = 0; pass < 2; ++pass) {
    final out = pass == 0 ? interm : output;
    var o = pass == 0 ? 0 : outOff;
    for (var i = 0; i < 8; i++) {
      int s0, s1, s2, s3, s4, s5, s6, s7;
      if (pass == 0) {
        final p = inOff + i;
        int x(int r) => input[p + r * stride];
        s0 = (x(0) + x(7)) * 4;
        s1 = (x(1) + x(6)) * 4;
        s2 = (x(2) + x(5)) * 4;
        s3 = (x(3) + x(4)) * 4;
        s4 = (x(3) - x(4)) * 4;
        s5 = (x(2) - x(5)) * 4;
        s6 = (x(1) - x(6)) * 4;
        s7 = (x(0) - x(7)) * 4;
      } else {
        int x(int r) => interm[i + r * 8];
        s0 = x(0) + x(7);
        s1 = x(1) + x(6);
        s2 = x(2) + x(5);
        s3 = x(3) + x(4);
        s4 = x(3) - x(4);
        s5 = x(2) - x(5);
        s6 = x(1) - x(6);
        s7 = x(0) - x(7);
      }
      var x0 = s0 + s3;
      var x1 = s1 + s2;
      var x2 = s1 - s2;
      var x3 = s0 - s3;
      var t0 = (x0 + x1) * _c16;
      var t1 = (x0 - x1) * _c16;
      var t2 = x2 * _c24 + x3 * _c8;
      var t3 = -x2 * _c8 + x3 * _c24;
      out[o] = _frs(t0);
      out[o + 2] = _frs(t2);
      out[o + 4] = _frs(t1);
      out[o + 6] = _frs(t3);
      t0 = (s6 - s5) * _c16;
      t1 = (s6 + s5) * _c16;
      t2 = _frs(t0);
      t3 = _frs(t1);
      x0 = s4 + t2;
      x1 = s4 - t2;
      x2 = s7 - t3;
      x3 = s7 + t3;
      t0 = x0 * _c28 + x3 * _c4;
      t1 = x1 * _c12 + x2 * _c20;
      t2 = x2 * _c12 + x1 * -_c20;
      t3 = x3 * _c28 + x0 * -_c4;
      out[o + 1] = _frs(t0);
      out[o + 3] = _frs(t2);
      out[o + 5] = _frs(t1);
      out[o + 7] = _frs(t3);
      o += 8;
    }
  }
  for (var k = 0; k < 64; ++k) {
    output[outOff + k] = output[outOff + k] ~/ 2;
  }
}

/// vpx_fdct16x16_c.
void vpxFdct16x16(
    Int16List input, int inOff, int stride, Int16List output, int outOff) {
  final interm = _out16;
  final inHigh = Int32List(8);
  final step1 = Int32List(8), step2 = Int32List(8), step3 = Int32List(8);
  for (var pass = 0; pass < 2; ++pass) {
    final out = pass == 0 ? interm : output;
    var o = pass == 0 ? 0 : outOff;
    for (var i = 0; i < 16; i++) {
      if (pass == 0) {
        final p = inOff + i;
        int x(int r) => input[p + r * stride];
        for (var k = 0; k < 8; k++) {
          inHigh[k] = (x(k) + x(15 - k)) * 4;
          step1[k] = (x(7 - k) - x(8 + k)) * 4;
        }
      } else {
        int x(int r) => (interm[i + r * 16] + 1) >> 2;
        for (var k = 0; k < 8; k++) {
          inHigh[k] = x(k) + x(15 - k);
          step1[k] = x(7 - k) - x(8 + k);
        }
      }
      {
        final s0 = inHigh[0] + inHigh[7];
        final s1 = inHigh[1] + inHigh[6];
        final s2 = inHigh[2] + inHigh[5];
        final s3 = inHigh[3] + inHigh[4];
        final s4 = inHigh[3] - inHigh[4];
        final s5 = inHigh[2] - inHigh[5];
        final s6 = inHigh[1] - inHigh[6];
        final s7 = inHigh[0] - inHigh[7];
        var x0 = s0 + s3;
        var x1 = s1 + s2;
        var x2 = s1 - s2;
        var x3 = s0 - s3;
        var t0 = (x0 + x1) * _c16;
        var t1 = (x0 - x1) * _c16;
        var t2 = x3 * _c8 + x2 * _c24;
        var t3 = x3 * _c24 - x2 * _c8;
        out[o] = _frs(t0);
        out[o + 4] = _frs(t2);
        out[o + 8] = _frs(t1);
        out[o + 12] = _frs(t3);
        t0 = (s6 - s5) * _c16;
        t1 = (s6 + s5) * _c16;
        t2 = _frs(t0);
        t3 = _frs(t1);
        x0 = s4 + t2;
        x1 = s4 - t2;
        x2 = s7 - t3;
        x3 = s7 + t3;
        t0 = x0 * _c28 + x3 * _c4;
        t1 = x1 * _c12 + x2 * _c20;
        t2 = x2 * _c12 + x1 * -_c20;
        t3 = x3 * _c28 + x0 * -_c4;
        out[o + 2] = _frs(t0);
        out[o + 6] = _frs(t2);
        out[o + 10] = _frs(t1);
        out[o + 14] = _frs(t3);
      }
      {
        var temp1 = (step1[5] - step1[2]) * _c16;
        var temp2 = (step1[4] - step1[3]) * _c16;
        step2[2] = _frs(temp1);
        step2[3] = _frs(temp2);
        temp1 = (step1[4] + step1[3]) * _c16;
        temp2 = (step1[5] + step1[2]) * _c16;
        step2[4] = _frs(temp1);
        step2[5] = _frs(temp2);
        step3[0] = step1[0] + step2[3];
        step3[1] = step1[1] + step2[2];
        step3[2] = step1[1] - step2[2];
        step3[3] = step1[0] - step2[3];
        step3[4] = step1[7] - step2[4];
        step3[5] = step1[6] - step2[5];
        step3[6] = step1[6] + step2[5];
        step3[7] = step1[7] + step2[4];
        temp1 = step3[1] * -_c8 + step3[6] * _c24;
        temp2 = step3[2] * _c24 + step3[5] * _c8;
        step2[1] = _frs(temp1);
        step2[2] = _frs(temp2);
        temp1 = step3[2] * _c8 - step3[5] * _c24;
        temp2 = step3[1] * _c24 + step3[6] * _c8;
        step2[5] = _frs(temp1);
        step2[6] = _frs(temp2);
        step1[0] = step3[0] + step2[1];
        step1[1] = step3[0] - step2[1];
        step1[2] = step3[3] + step2[2];
        step1[3] = step3[3] - step2[2];
        step1[4] = step3[4] - step2[5];
        step1[5] = step3[4] + step2[5];
        step1[6] = step3[7] - step2[6];
        step1[7] = step3[7] + step2[6];
        temp1 = step1[0] * _c30 + step1[7] * _c2;
        temp2 = step1[1] * _c14 + step1[6] * _c18;
        out[o + 1] = _frs(temp1);
        out[o + 9] = _frs(temp2);
        temp1 = step1[2] * _c22 + step1[5] * _c10;
        temp2 = step1[3] * _c6 + step1[4] * _c26;
        out[o + 5] = _frs(temp1);
        out[o + 13] = _frs(temp2);
        temp1 = step1[3] * -_c26 + step1[4] * _c6;
        temp2 = step1[2] * -_c10 + step1[5] * _c22;
        out[o + 3] = _frs(temp1);
        out[o + 11] = _frs(temp2);
        temp1 = step1[1] * -_c18 + step1[6] * _c14;
        temp2 = step1[0] * -_c2 + step1[7] * _c30;
        out[o + 7] = _frs(temp1);
        out[o + 15] = _frs(temp2);
      }
      o += 16;
    }
  }
}

/// vpx_fdct32x32_c (rd = false) / vpx_fdct32x32_rd_c (rd = true).
void vpxFdct32x32(
    Int16List input, int inOff, int stride, Int16List output, int outOff,
    {bool rd = false}) {
  final out = _f32, tin = _f32in, tout = _f32out;
  for (var i = 0; i < 32; ++i) {
    for (var j = 0; j < 32; ++j) {
      tin[j] = input[inOff + j * stride + i] * 4;
    }
    _fdct32(tin, tout, false);
    for (var j = 0; j < 32; ++j) {
      out[j * 32 + i] = (tout[j] + 1 + (tout[j] > 0 ? 1 : 0)) >> 2;
    }
  }
  for (var i = 0; i < 32; ++i) {
    for (var j = 0; j < 32; ++j) {
      tin[j] = out[j + i * 32];
    }
    _fdct32(tin, tout, rd);
    final o = outOff + i * 32;
    if (rd) {
      for (var j = 0; j < 32; ++j) {
        output[o + j] = tout[j];
      }
    } else {
      for (var j = 0; j < 32; ++j) {
        output[o + j] = (tout[j] + 1 + (tout[j] < 0 ? 1 : 0)) >> 2;
      }
    }
  }
}

final List<List<_Fwd1d>> _fht4 = [
  [_fdct4, _fdct4],
  [_fadst4, _fdct4],
  [_fdct4, _fadst4],
  [_fadst4, _fadst4],
];
final List<List<_Fwd1d>> _fht8 = [
  [_fdct8, _fdct8],
  [_fadst8, _fdct8],
  [_fdct8, _fadst8],
  [_fadst8, _fadst8],
];
final List<List<_Fwd1d>> _fht16 = [
  [_fdct16, _fdct16],
  [_fadst16, _fdct16],
  [_fdct16, _fadst16],
  [_fadst16, _fadst16],
];

/// vp9_fht4x4_c.
void vp9Fht4x4(Int16List input, int inOff, int stride, Int16List output,
    int outOff, int txType) {
  if (txType == 0) {
    vpxFdct4x4(input, inOff, stride, output, outOff);
    return;
  }
  final out = _out4, tin = _tmp4in, tout = _tmp4out;
  final cols = _fht4[txType][0], rows = _fht4[txType][1];
  for (var i = 0; i < 4; ++i) {
    for (var j = 0; j < 4; ++j) {
      tin[j] = input[inOff + j * stride + i] * 16;
    }
    if (i == 0 && tin[0] != 0) tin[0] += 1;
    cols(tin, tout);
    for (var j = 0; j < 4; ++j) {
      out[j * 4 + i] = tout[j];
    }
  }
  for (var i = 0; i < 4; ++i) {
    for (var j = 0; j < 4; ++j) {
      tin[j] = out[j + i * 4];
    }
    rows(tin, tout);
    for (var j = 0; j < 4; ++j) {
      output[outOff + j + i * 4] = (tout[j] + 1) >> 2;
    }
  }
}

/// vp9_fht8x8_c.
void vp9Fht8x8(Int16List input, int inOff, int stride, Int16List output,
    int outOff, int txType) {
  if (txType == 0) {
    vpxFdct8x8(input, inOff, stride, output, outOff);
    return;
  }
  final out = _out8, tin = _tmp8in, tout = _tmp8out;
  final cols = _fht8[txType][0], rows = _fht8[txType][1];
  for (var i = 0; i < 8; ++i) {
    for (var j = 0; j < 8; ++j) {
      tin[j] = input[inOff + j * stride + i] * 4;
    }
    cols(tin, tout);
    for (var j = 0; j < 8; ++j) {
      out[j * 8 + i] = tout[j];
    }
  }
  for (var i = 0; i < 8; ++i) {
    for (var j = 0; j < 8; ++j) {
      tin[j] = out[j + i * 8];
    }
    rows(tin, tout);
    for (var j = 0; j < 8; ++j) {
      output[outOff + j + i * 8] = (tout[j] + (tout[j] < 0 ? 1 : 0)) >> 1;
    }
  }
}

/// vp9_fht16x16_c.
void vp9Fht16x16(Int16List input, int inOff, int stride, Int16List output,
    int outOff, int txType) {
  if (txType == 0) {
    vpxFdct16x16(input, inOff, stride, output, outOff);
    return;
  }
  final out = _out16, tin = _tmp16in, tout = _tmp16out;
  final cols = _fht16[txType][0], rows = _fht16[txType][1];
  for (var i = 0; i < 16; ++i) {
    for (var j = 0; j < 16; ++j) {
      tin[j] = input[inOff + j * stride + i] * 4;
    }
    cols(tin, tout);
    for (var j = 0; j < 16; ++j) {
      out[j * 16 + i] = (tout[j] + 1 + (tout[j] < 0 ? 1 : 0)) >> 2;
    }
  }
  for (var i = 0; i < 16; ++i) {
    for (var j = 0; j < 16; ++j) {
      tin[j] = out[j + i * 16];
    }
    rows(tin, tout);
    for (var j = 0; j < 16; ++j) {
      output[outOff + j + i * 16] = tout[j];
    }
  }
}

/// vp9_fwht4x4_c.
void vp9Fwht4x4(
    Int16List input, int inOff, int stride, Int16List output, int outOff) {
  for (var i = 0; i < 4; i++) {
    final p = inOff + i;
    var a1 = input[p];
    var b1 = input[p + stride];
    var c1 = input[p + 2 * stride];
    var d1 = input[p + 3 * stride];
    a1 += b1;
    d1 = d1 - c1;
    final e1 = (a1 - d1) >> 1;
    b1 = e1 - b1;
    c1 = e1 - c1;
    a1 -= c1;
    d1 += b1;
    final o = outOff + i;
    output[o] = a1;
    output[o + 4] = c1;
    output[o + 8] = d1;
    output[o + 12] = b1;
  }
  for (var i = 0; i < 4; i++) {
    final o = outOff + i * 4;
    var a1 = output[o];
    var b1 = output[o + 1];
    var c1 = output[o + 2];
    var d1 = output[o + 3];
    a1 += b1;
    d1 -= c1;
    final e1 = (a1 - d1) >> 1;
    b1 = e1 - b1;
    c1 = e1 - c1;
    a1 -= c1;
    d1 += b1;
    output[o] = a1 * 4;
    output[o + 1] = c1 * 4;
    output[o + 2] = d1 * 4;
    output[o + 3] = b1 * 4;
  }
}
