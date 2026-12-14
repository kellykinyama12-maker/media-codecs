// Pure-Dart port of libopus celt/mdct.c (v1.5.2, FIXED_POINT): forward and
// backward MDCT via the N/4-point complex FFT.
//
// Copyright (c) 2007-2008 CSIRO, 2007-2008 Xiph.Org Foundation.
// Written by Jean-Marc Valin. BSD 3-clause licence: LICENSES/opus.txt.

import 'dart:typed_data';

import 'fixed.dart';
import 'kiss_fft.dart';
import 'modes.dart';

@pragma('vm:prefer-inline')
int _sMul(int a, int b) => MULT16_32_Q15(b, a);

/// C `clt_mdct_forward_c`. Reads N samples of [inp] from [inOff]; writes N/2
/// coefficients to [out] from [outOff] with [stride].
void cltMdctForward(
  MdctLookup l,
  Int32List inp,
  int inOff,
  Int32List out,
  int outOff,
  List<int> window,
  int overlap,
  int shift,
  int stride,
) {
  final st = l.kfft[shift];
  final trig = l.trig;
  final scale = st.scale;
  final scaleShift = st.scaleShift - 1;
  var n = l.n;
  var t = 0;
  for (var i = 0; i < shift; i++) {
    n >>= 1;
    t += n;
  }
  final n2 = n >> 1, n4 = n >> 2;
  final f = Int32List(n2);
  final f2 = Int32List(2 * n4);

  // Window, shuffle, fold.
  var xp1 = inOff + (overlap >> 1);
  var xp2 = inOff + n2 - 1 + (overlap >> 1);
  var yp = 0;
  var wp1 = overlap >> 1;
  var wp2 = (overlap >> 1) - 1;
  var i = 0;
  for (; i < ((overlap + 3) >> 2); i++) {
    f[yp++] =
        MULT16_32_Q15(window[wp2], inp[xp1 + n2]) +
        MULT16_32_Q15(window[wp1], inp[xp2]);
    f[yp++] =
        MULT16_32_Q15(window[wp1], inp[xp1]) -
        MULT16_32_Q15(window[wp2], inp[xp2 - n2]);
    xp1 += 2;
    xp2 -= 2;
    wp1 += 2;
    wp2 -= 2;
  }
  wp1 = 0;
  wp2 = overlap - 1;
  for (; i < n4 - ((overlap + 3) >> 2); i++) {
    f[yp++] = inp[xp2];
    f[yp++] = inp[xp1];
    xp1 += 2;
    xp2 -= 2;
  }
  for (; i < n4; i++) {
    f[yp++] =
        -MULT16_32_Q15(window[wp1], inp[xp1 - n2]) +
        MULT16_32_Q15(window[wp2], inp[xp2]);
    f[yp++] =
        MULT16_32_Q15(window[wp2], inp[xp1]) +
        MULT16_32_Q15(window[wp1], inp[xp2 + n2]);
    xp1 += 2;
    xp2 -= 2;
    wp1 += 2;
    wp2 -= 2;
  }

  // Pre-rotation.
  yp = 0;
  final bitrev = st.bitrev;
  for (i = 0; i < n4; i++) {
    final t0 = trig[t + i], t1 = trig[t + n4 + i];
    final re = f[yp++], im = f[yp++];
    final yr = _sMul(re, t0) - _sMul(im, t1);
    final yi = _sMul(im, t0) + _sMul(re, t1);
    final d = 2 * bitrev[i];
    f2[d] = PSHR32(MULT16_32_Q16(scale, yr), scaleShift);
    f2[d + 1] = PSHR32(MULT16_32_Q16(scale, yi), scaleShift);
  }

  opusFftImpl(st, f2, 0);

  // Post-rotation.
  var fp = 0;
  var yp1 = outOff;
  var yp2 = outOff + stride * (n2 - 1);
  for (i = 0; i < n4; i++) {
    final fr = f2[fp], fi = f2[fp + 1];
    out[yp1] = _sMul(fi, trig[t + n4 + i]) - _sMul(fr, trig[t + i]);
    out[yp2] = _sMul(fr, trig[t + n4 + i]) + _sMul(fi, trig[t + i]);
    fp += 2;
    yp1 += 2 * stride;
    yp2 -= 2 * stride;
  }
}

/// C `clt_mdct_backward_c`. Reads N/2 coefficients of [inp] from [inOff] with
/// [stride]; writes N samples (windowed overlap at both ends) to [out] from
/// [outOff].
void cltMdctBackward(
  MdctLookup l,
  Int32List inp,
  int inOff,
  Int32List out,
  int outOff,
  List<int> window,
  int overlap,
  int shift,
  int stride,
) {
  final trig = l.trig;
  var n = l.n;
  var t = 0;
  for (var i = 0; i < shift; i++) {
    n >>= 1;
    t += n;
  }
  final n2 = n >> 1, n4 = n >> 2;

  // Pre-rotation.
  {
    var xp1 = inOff;
    var xp2 = inOff + stride * (n2 - 1);
    final yp = outOff + (overlap >> 1);
    final bitrev = l.kfft[shift].bitrev;
    for (var i = 0; i < n4; i++) {
      final rev = bitrev[i];
      final x1 = inp[xp1], x2 = inp[xp2];
      final ti = trig[t + i], tn = trig[t + n4 + i];
      out[yp + 2 * rev + 1] = s32(_sMul(x2, ti) + _sMul(x1, tn));
      out[yp + 2 * rev] = s32(_sMul(x1, ti) - _sMul(x2, tn));
      xp1 += 2 * stride;
      xp2 -= 2 * stride;
    }
  }

  opusFftImpl(l.kfft[shift], out, outOff + (overlap >> 1));

  // Post-rotation and de-shuffle from both ends to allow in-place.
  {
    var yp0 = outOff + (overlap >> 1);
    var yp1 = outOff + (overlap >> 1) + n2 - 2;
    for (var i = 0; i < (n4 + 1) >> 1; i++) {
      var re = out[yp0 + 1], im = out[yp0];
      var t0 = trig[t + i], t1 = trig[t + n4 + i];
      var yr = s32(_sMul(re, t0) + _sMul(im, t1));
      var yi = s32(_sMul(re, t1) - _sMul(im, t0));
      re = out[yp1 + 1];
      im = out[yp1];
      out[yp0] = yr;
      out[yp1 + 1] = yi;
      t0 = trig[t + n4 - i - 1];
      t1 = trig[t + n2 - i - 1];
      yr = s32(_sMul(re, t0) + _sMul(im, t1));
      yi = s32(_sMul(re, t1) - _sMul(im, t0));
      out[yp1] = yr;
      out[yp0 + 1] = yi;
      yp0 += 2;
      yp1 -= 2;
    }
  }

  // Mirror on both sides for TDAC.
  {
    var xp1 = outOff + overlap - 1;
    var yp1 = outOff;
    var wp1 = 0;
    var wp2 = overlap - 1;
    for (var i = 0; i < overlap ~/ 2; i++) {
      final x1 = out[xp1], x2 = out[yp1];
      out[yp1++] = s32(
        MULT16_32_Q15(window[wp2], x2) - MULT16_32_Q15(window[wp1], x1),
      );
      out[xp1--] = s32(
        MULT16_32_Q15(window[wp1], x2) + MULT16_32_Q15(window[wp2], x1),
      );
      wp1++;
      wp2--;
    }
  }
}
