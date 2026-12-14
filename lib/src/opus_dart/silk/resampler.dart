// Pure-Dart port of the libopus SILK resampler (v1.5.2): resampler.c,
// resampler_private_up2_HQ.c, resampler_private_IIR_FIR.c,
// resampler_private_down_FIR.c, resampler_private_AR2.c.
//
// Copyright (c) 2006-2011 Skype Limited. BSD 3-clause licence:
// LICENSES/opus.txt.

import 'dart:typed_data';

import 'sigproc.dart';
import 'tables.dart';

const int _orderFir12 = 8;
const int _downOrderFir0 = 18;
const int _downOrderFir1 = 24;
const int _downOrderFir2 = 36;
const int _maxBatchSizeMs = 10;

const List<int> _up2hq0 = [1746, 14986, 39083 - 65536];
const List<int> _up2hq1 = [6854, 25769, 55542 - 65536];

const List<int> _delayMatrixEnc = [
  6, 0, 3, 0, 7, 3, 0, 1, 10, 0, 2, 6, 18, 10, 12, //
];
const List<int> _delayMatrixDec = [
  4, 0, 2, 0, 0, 0, 9, 4, 7, 4, 0, 3, 12, 7, 7, //
];

int _rateId(int r) =>
    ((((r >> 12) - (r > 16000 ? 1 : 0)) >> (r > 24000 ? 1 : 0)) - 1);

enum _Fn { copy, up2Hq, iirFir, downFir }

/// C `silk_resampler_state_struct`.
class SilkResampler {
  final Int32List sIIR = Int32List(6);
  final Int32List sFIR32 = Int32List(36);
  final Int16List sFIR16 = Int16List(36);
  final Int16List delayBuf = Int16List(48);
  _Fn _fn = _Fn.copy;
  int batchSize = 0;
  int invRatioQ16 = 0;
  int firOrder = 0;
  int firFracs = 0;
  int fsInKHz = 0;
  int fsOutKHz = 0;
  int inputDelay = 0;
  List<int> coefs = const [];

  /// C struct assignment `*this = *o`.
  void copyFrom(SilkResampler o) {
    sIIR.setAll(0, o.sIIR);
    sFIR32.setAll(0, o.sFIR32);
    sFIR16.setAll(0, o.sFIR16);
    delayBuf.setAll(0, o.delayBuf);
    _fn = o._fn;
    batchSize = o.batchSize;
    invRatioQ16 = o.invRatioQ16;
    firOrder = o.firOrder;
    firFracs = o.firFracs;
    fsInKHz = o.fsInKHz;
    fsOutKHz = o.fsOutKHz;
    inputDelay = o.inputDelay;
    coefs = o.coefs;
  }

  /// C `memset(S, 0, sizeof(*S))`.
  void clear() {
    sIIR.fillRange(0, 6, 0);
    sFIR32.fillRange(0, 36, 0);
    sFIR16.fillRange(0, 36, 0);
    delayBuf.fillRange(0, 48, 0);
    _fn = _Fn.copy;
    batchSize = invRatioQ16 = firOrder = firFracs = 0;
    fsInKHz = fsOutKHz = inputDelay = 0;
    coefs = const [];
  }

  /// C `silk_resampler_init`. Returns 0, or -1 for unsupported rates.
  int init(int fsHzIn, int fsHzOut, bool forEnc) {
    clear();
    if (forEnc) {
      if (![8000, 12000, 16000, 24000, 48000].contains(fsHzIn) ||
          ![8000, 12000, 16000].contains(fsHzOut)) {
        return -1;
      }
      inputDelay = _delayMatrixEnc[_rateId(fsHzIn) * 3 + _rateId(fsHzOut)];
    } else {
      if (![8000, 12000, 16000].contains(fsHzIn) ||
          ![8000, 12000, 16000, 24000, 48000].contains(fsHzOut)) {
        return -1;
      }
      inputDelay = _delayMatrixDec[_rateId(fsHzIn) * 5 + _rateId(fsHzOut)];
    }
    fsInKHz = fsHzIn ~/ 1000;
    fsOutKHz = fsHzOut ~/ 1000;
    batchSize = fsInKHz * _maxBatchSizeMs;
    var up2x = 0;
    if (fsHzOut > fsHzIn) {
      if (fsHzOut == fsHzIn * 2) {
        _fn = _Fn.up2Hq;
      } else {
        _fn = _Fn.iirFir;
        up2x = 1;
      }
    } else if (fsHzOut < fsHzIn) {
      _fn = _Fn.downFir;
      if (fsHzOut * 4 == fsHzIn * 3) {
        firFracs = 3;
        firOrder = _downOrderFir0;
        coefs = silk_Resampler_3_4_COEFS;
      } else if (fsHzOut * 3 == fsHzIn * 2) {
        firFracs = 2;
        firOrder = _downOrderFir0;
        coefs = silk_Resampler_2_3_COEFS;
      } else if (fsHzOut * 2 == fsHzIn) {
        firFracs = 1;
        firOrder = _downOrderFir1;
        coefs = silk_Resampler_1_2_COEFS;
      } else if (fsHzOut * 3 == fsHzIn) {
        firFracs = 1;
        firOrder = _downOrderFir2;
        coefs = silk_Resampler_1_3_COEFS;
      } else if (fsHzOut * 4 == fsHzIn) {
        firFracs = 1;
        firOrder = _downOrderFir2;
        coefs = silk_Resampler_1_4_COEFS;
      } else if (fsHzOut * 6 == fsHzIn) {
        firFracs = 1;
        firOrder = _downOrderFir2;
        coefs = silk_Resampler_1_6_COEFS;
      } else {
        return -1;
      }
    }
    invRatioQ16 = silk_LSHIFT(silk_DIV32(fsHzIn << (14 + up2x), fsHzOut), 2);
    while (silk_SMULWW(invRatioQ16, fsHzOut) < fsHzIn << up2x) {
      invRatioQ16++;
    }
    return 0;
  }

  /// C `silk_resampler`: resamples [inLen] samples of [inp] (from [inOff])
  /// into [out] (from [outOff]).
  void resample(
    Int16List out,
    int outOff,
    Int16List inp,
    int inOff,
    int inLen,
  ) {
    final nSamples = fsInKHz - inputDelay;
    delayBuf.setRange(inputDelay, inputDelay + nSamples, inp, inOff);
    switch (_fn) {
      case _Fn.up2Hq:
        _up2Hq(sIIR, out, outOff, delayBuf, 0, fsInKHz);
        _up2Hq(
          sIIR,
          out,
          outOff + fsOutKHz,
          inp,
          inOff + nSamples,
          inLen - fsInKHz,
        );
      case _Fn.iirFir:
        _iirFir(out, outOff, delayBuf, 0, fsInKHz);
        _iirFir(out, outOff + fsOutKHz, inp, inOff + nSamples, inLen - fsInKHz);
      case _Fn.downFir:
        _downFir(out, outOff, delayBuf, 0, fsInKHz);
        _downFir(
          out,
          outOff + fsOutKHz,
          inp,
          inOff + nSamples,
          inLen - fsInKHz,
        );
      case _Fn.copy:
        out.setRange(outOff, outOff + fsInKHz, delayBuf);
        out.setRange(
          outOff + fsOutKHz,
          outOff + fsOutKHz + inLen - fsInKHz,
          inp,
          inOff + nSamples,
        );
    }
    delayBuf.setRange(0, inputDelay, inp, inOff + inLen - inputDelay);
  }

  static void _up2Hq(
    Int32List s,
    Int16List out,
    int outOff,
    Int16List inp,
    int inOff,
    int len,
  ) {
    for (var k = 0; k < len; k++) {
      final in32 = inp[inOff + k] << 10;
      var y = s32(in32 - s[0]);
      var x = silk_SMULWB(y, _up2hq0[0]);
      var out1 = s32(s[0] + x);
      s[0] = in32 + x;
      y = s32(out1 - s[1]);
      x = silk_SMULWB(y, _up2hq0[1]);
      var out2 = s32(s[1] + x);
      s[1] = out1 + x;
      y = s32(out2 - s[2]);
      x = silk_SMLAWB(y, y, _up2hq0[2]);
      out1 = s32(s[2] + x);
      s[2] = out2 + x;
      out[outOff + 2 * k] = silk_SAT16(silk_RSHIFT_ROUND(out1, 10));
      y = s32(in32 - s[3]);
      x = silk_SMULWB(y, _up2hq1[0]);
      out1 = s32(s[3] + x);
      s[3] = in32 + x;
      y = s32(out1 - s[4]);
      x = silk_SMULWB(y, _up2hq1[1]);
      out2 = s32(s[4] + x);
      s[4] = out1 + x;
      y = s32(out2 - s[5]);
      x = silk_SMLAWB(y, y, _up2hq1[2]);
      out1 = s32(s[5] + x);
      s[5] = out2 + x;
      out[outOff + 2 * k + 1] = silk_SAT16(silk_RSHIFT_ROUND(out1, 10));
    }
  }

  void _iirFir(Int16List out, int outOff, Int16List inp, int inOff, int inLen) {
    final buf = Int16List(2 * batchSize + _orderFir12);
    buf.setRange(0, _orderFir12, sFIR16);
    final incr = invRatioQ16;
    const fir = silk_resampler_frac_FIR_12;
    int nSamplesIn;
    while (true) {
      nSamplesIn = silk_min(inLen, batchSize);
      _up2Hq(sIIR, buf, _orderFir12, inp, inOff, nSamplesIn);
      final maxIndexQ16 = nSamplesIn << (16 + 1);
      for (var index = 0; index < maxIndexQ16; index += incr) {
        final t = silk_SMULWB(index & 0xFFFF, 12);
        final b = index >> 16;
        final u = (11 - t) * 4;
        final ti = t * 4;
        var res =
            buf[b] * fir[ti] +
            buf[b + 1] * fir[ti + 1] +
            buf[b + 2] * fir[ti + 2] +
            buf[b + 3] * fir[ti + 3] +
            buf[b + 4] * fir[u + 3] +
            buf[b + 5] * fir[u + 2] +
            buf[b + 6] * fir[u + 1] +
            buf[b + 7] * fir[u];
        res = s32(res);
        out[outOff++] = silk_SAT16(silk_RSHIFT_ROUND(res, 15));
      }
      inOff += nSamplesIn;
      inLen -= nSamplesIn;
      if (inLen > 0) {
        buf.setRange(0, _orderFir12, buf, nSamplesIn << 1);
      } else {
        break;
      }
    }
    sFIR16.setRange(0, _orderFir12, buf, nSamplesIn << 1);
  }

  void _downFir(
    Int16List out,
    int outOff,
    Int16List inp,
    int inOff,
    int inLen,
  ) {
    final buf = Int32List(batchSize + firOrder);
    buf.setRange(0, firOrder, sFIR32);
    final incr = invRatioQ16;
    const c0 = 2; // FIR_Coefs = &Coefs[2]
    final c = coefs;
    int nSamplesIn;
    while (true) {
      nSamplesIn = silk_min(inLen, batchSize);
      // silk_resampler_private_AR2
      for (var k = 0; k < nSamplesIn; k++) {
        var out32 = silk_ADD_LSHIFT32(sIIR[0], inp[inOff + k], 8);
        buf[firOrder + k] = out32;
        out32 = silk_LSHIFT(out32, 2);
        sIIR[0] = silk_SMLAWB(sIIR[1], out32, c[0]);
        sIIR[1] = silk_SMULWB(out32, c[1]);
      }
      final maxIndexQ16 = nSamplesIn << 16;
      switch (firOrder) {
        case _downOrderFir0:
          for (var index = 0; index < maxIndexQ16; index += incr) {
            final b = index >> 16;
            final interpolInd = silk_SMULWB(index & 0xFFFF, firFracs);
            var p = c0 + _downOrderFir0 ~/ 2 * interpolInd;
            var res = silk_SMULWB(buf[b], c[p]);
            for (var j = 1; j < 9; j++) {
              res = silk_SMLAWB(res, buf[b + j], c[p + j]);
            }
            p = c0 + _downOrderFir0 ~/ 2 * (firFracs - 1 - interpolInd);
            for (var j = 0; j < 9; j++) {
              res = silk_SMLAWB(res, buf[b + 17 - j], c[p + j]);
            }
            out[outOff++] = silk_SAT16(silk_RSHIFT_ROUND(res, 6));
          }
        case _downOrderFir1:
          for (var index = 0; index < maxIndexQ16; index += incr) {
            final b = index >> 16;
            var res = silk_SMULWB(s32(buf[b] + buf[b + 23]), c[c0]);
            for (var j = 1; j < 12; j++) {
              res = silk_SMLAWB(
                res,
                s32(buf[b + j] + buf[b + 23 - j]),
                c[c0 + j],
              );
            }
            out[outOff++] = silk_SAT16(silk_RSHIFT_ROUND(res, 6));
          }
        default:
          for (var index = 0; index < maxIndexQ16; index += incr) {
            final b = index >> 16;
            var res = silk_SMULWB(s32(buf[b] + buf[b + 35]), c[c0]);
            for (var j = 1; j < 18; j++) {
              res = silk_SMLAWB(
                res,
                s32(buf[b + j] + buf[b + 35 - j]),
                c[c0 + j],
              );
            }
            out[outOff++] = silk_SAT16(silk_RSHIFT_ROUND(res, 6));
          }
      }
      inOff += nSamplesIn;
      inLen -= nSamplesIn;
      if (inLen > 1) {
        buf.setRange(0, firOrder, buf, nSamplesIn);
      } else {
        break;
      }
    }
    sFIR32.setRange(0, firOrder, buf, nSamplesIn);
  }
}
