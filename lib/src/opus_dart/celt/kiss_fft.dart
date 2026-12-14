// Pure-Dart port of libopus celt/kiss_fft.c + _kiss_fft_guts.h (v1.5.2,
// FIXED_POINT, static modes only).
//
// Copyright (c) 2003-2004 Mark Borgerding, 2005-2007 Xiph.Org Foundation,
// 2008 Gregory Maxwell. BSD 3-clause licence: LICENSES/opus.txt.
//
// Complex buffers (C `kiss_fft_cpx *`) are Int32Lists of interleaved r,i
// pairs plus an int offset (in ints, i.e. 2 per complex value).

import 'dart:typed_data';

import 'fixed.dart';
import 'modes.dart';

@pragma('vm:prefer-inline')
int _sMul(int a, int b) => MULT16_32_Q15(b, a);

void _bfly2(Int32List f, int o, int n) {
  const tw = 23170; // QCONST16(0.7071067812, 15)
  for (var i = 0; i < n; i++) {
    final o2 = o + 8;
    var tr = f[o2], ti = f[o2 + 1];
    f[o2] = s32(f[o] - tr);
    f[o2 + 1] = s32(f[o + 1] - ti);
    f[o] = s32(f[o] + tr);
    f[o + 1] = s32(f[o + 1] + ti);

    tr = _sMul(s32(f[o2 + 2] + f[o2 + 3]), tw);
    ti = _sMul(s32(f[o2 + 3] - f[o2 + 2]), tw);
    f[o2 + 2] = s32(f[o + 2] - tr);
    f[o2 + 3] = s32(f[o + 3] - ti);
    f[o + 2] = s32(f[o + 2] + tr);
    f[o + 3] = s32(f[o + 3] + ti);

    tr = f[o2 + 5];
    ti = -f[o2 + 4];
    f[o2 + 4] = s32(f[o + 4] - tr);
    f[o2 + 5] = s32(f[o + 5] - ti);
    f[o + 4] = s32(f[o + 4] + tr);
    f[o + 5] = s32(f[o + 5] + ti);

    tr = _sMul(s32(f[o2 + 7] - f[o2 + 6]), tw);
    ti = _sMul(s32(-s32(f[o2 + 7] + f[o2 + 6])), tw);
    f[o2 + 6] = s32(f[o + 6] - tr);
    f[o2 + 7] = s32(f[o + 7] - ti);
    f[o + 6] = s32(f[o + 6] + tr);
    f[o + 7] = s32(f[o + 7] + ti);
    o += 16;
  }
}

void _bfly4(
  Int32List f,
  int o,
  int fstride,
  List<int> tw,
  int m,
  int n,
  int mm,
) {
  if (m == 1) {
    for (var i = 0; i < n; i++) {
      final s0r = s32(f[o] - f[o + 4]), s0i = s32(f[o + 1] - f[o + 5]);
      f[o] = s32(f[o] + f[o + 4]);
      f[o + 1] = s32(f[o + 1] + f[o + 5]);
      var s1r = s32(f[o + 2] + f[o + 6]), s1i = s32(f[o + 3] + f[o + 7]);
      f[o + 4] = s32(f[o] - s1r);
      f[o + 5] = s32(f[o + 1] - s1i);
      f[o] = s32(f[o] + s1r);
      f[o + 1] = s32(f[o + 1] + s1i);
      s1r = s32(f[o + 2] - f[o + 6]);
      s1i = s32(f[o + 3] - f[o + 7]);
      f[o + 2] = s32(s0r + s1i);
      f[o + 3] = s32(s0i - s1r);
      f[o + 6] = s32(s0r - s1i);
      f[o + 7] = s32(s0i + s1r);
      o += 8;
    }
    return;
  }
  final m1 = 2 * m, m2 = 4 * m, m3 = 6 * m;
  for (var i = 0; i < n; i++) {
    var p = o + 2 * i * mm;
    var t1 = 0, t2 = 0, t3 = 0;
    for (var j = 0; j < m; j++) {
      // C_MUL(scratch[k], Fout[mk], *twk)
      var ar = f[p + m1], ai = f[p + m1 + 1];
      var br = tw[t1], bi = tw[t1 + 1];
      final s0r = s32(_sMul(ar, br) - _sMul(ai, bi));
      final s0i = s32(_sMul(ar, bi) + _sMul(ai, br));
      ar = f[p + m2];
      ai = f[p + m2 + 1];
      br = tw[t2];
      bi = tw[t2 + 1];
      final s1r = s32(_sMul(ar, br) - _sMul(ai, bi));
      final s1i = s32(_sMul(ar, bi) + _sMul(ai, br));
      ar = f[p + m3];
      ai = f[p + m3 + 1];
      br = tw[t3];
      bi = tw[t3 + 1];
      final s2r = s32(_sMul(ar, br) - _sMul(ai, bi));
      final s2i = s32(_sMul(ar, bi) + _sMul(ai, br));

      final s5r = s32(f[p] - s1r), s5i = s32(f[p + 1] - s1i);
      f[p] = s32(f[p] + s1r);
      f[p + 1] = s32(f[p + 1] + s1i);
      final s3r = s32(s0r + s2r), s3i = s32(s0i + s2i);
      final s4r = s32(s0r - s2r), s4i = s32(s0i - s2i);
      f[p + m2] = s32(f[p] - s3r);
      f[p + m2 + 1] = s32(f[p + 1] - s3i);
      t1 += 2 * fstride;
      t2 += 4 * fstride;
      t3 += 6 * fstride;
      f[p] = s32(f[p] + s3r);
      f[p + 1] = s32(f[p + 1] + s3i);
      f[p + m1] = s32(s5r + s4i);
      f[p + m1 + 1] = s32(s5i - s4r);
      f[p + m3] = s32(s5r - s4i);
      f[p + m3 + 1] = s32(s5i + s4r);
      p += 2;
    }
  }
}

void _bfly3(
  Int32List f,
  int o,
  int fstride,
  List<int> tw,
  int m,
  int n,
  int mm,
) {
  const epi3i = -28378;
  final m1 = 2 * m, m2 = 4 * m;
  for (var i = 0; i < n; i++) {
    var p = o + 2 * i * mm;
    var t1 = 0, t2 = 0;
    var k = m;
    do {
      var ar = f[p + m1], ai = f[p + m1 + 1];
      var br = tw[t1], bi = tw[t1 + 1];
      final s1r = s32(_sMul(ar, br) - _sMul(ai, bi));
      final s1i = s32(_sMul(ar, bi) + _sMul(ai, br));
      ar = f[p + m2];
      ai = f[p + m2 + 1];
      br = tw[t2];
      bi = tw[t2 + 1];
      final s2r = s32(_sMul(ar, br) - _sMul(ai, bi));
      final s2i = s32(_sMul(ar, bi) + _sMul(ai, br));
      final s3r = s32(s1r + s2r), s3i = s32(s1i + s2i);
      var s0r = s32(s1r - s2r), s0i = s32(s1i - s2i);
      t1 += 2 * fstride;
      t2 += 4 * fstride;
      f[p + m1] = s32(f[p] - (s3r >> 1));
      f[p + m1 + 1] = s32(f[p + 1] - (s3i >> 1));
      s0r = _sMul(s0r, epi3i);
      s0i = _sMul(s0i, epi3i);
      f[p] = s32(f[p] + s3r);
      f[p + 1] = s32(f[p + 1] + s3i);
      f[p + m2] = s32(f[p + m1] + s0i);
      f[p + m2 + 1] = s32(f[p + m1 + 1] - s0r);
      f[p + m1] = s32(f[p + m1] - s0i);
      f[p + m1 + 1] = s32(f[p + m1 + 1] + s0r);
      p += 2;
    } while (--k > 0);
  }
}

void _bfly5(
  Int32List f,
  int o,
  int fstride,
  List<int> tw,
  int m,
  int n,
  int mm,
) {
  const yar = 10126, yai = -31164, ybr = -26510, ybi = -19261;
  for (var i = 0; i < n; i++) {
    var f0 = o + 2 * i * mm;
    var f1 = f0 + 2 * m, f2 = f0 + 4 * m, f3 = f0 + 6 * m, f4 = f0 + 8 * m;
    for (var u = 0; u < m; u++) {
      final s0r = f[f0], s0i = f[f0 + 1];
      var ar = f[f1], ai = f[f1 + 1];
      var w = 2 * u * fstride;
      var br = tw[w], bi = tw[w + 1];
      final s1r = s32(_sMul(ar, br) - _sMul(ai, bi));
      final s1i = s32(_sMul(ar, bi) + _sMul(ai, br));
      ar = f[f2];
      ai = f[f2 + 1];
      w = 4 * u * fstride;
      br = tw[w];
      bi = tw[w + 1];
      final s2r = s32(_sMul(ar, br) - _sMul(ai, bi));
      final s2i = s32(_sMul(ar, bi) + _sMul(ai, br));
      ar = f[f3];
      ai = f[f3 + 1];
      w = 6 * u * fstride;
      br = tw[w];
      bi = tw[w + 1];
      final s3r = s32(_sMul(ar, br) - _sMul(ai, bi));
      final s3i = s32(_sMul(ar, bi) + _sMul(ai, br));
      ar = f[f4];
      ai = f[f4 + 1];
      w = 8 * u * fstride;
      br = tw[w];
      bi = tw[w + 1];
      final s4r = s32(_sMul(ar, br) - _sMul(ai, bi));
      final s4i = s32(_sMul(ar, bi) + _sMul(ai, br));

      final s7r = s32(s1r + s4r), s7i = s32(s1i + s4i);
      final s10r = s32(s1r - s4r), s10i = s32(s1i - s4i);
      final s8r = s32(s2r + s3r), s8i = s32(s2i + s3i);
      final s9r = s32(s2r - s3r), s9i = s32(s2i - s3i);

      f[f0] = s32(f[f0] + s32(s7r + s8r));
      f[f0 + 1] = s32(f[f0 + 1] + s32(s7i + s8i));

      final s5r = s32(s0r + s32(_sMul(s7r, yar) + _sMul(s8r, ybr)));
      final s5i = s32(s0i + s32(_sMul(s7i, yar) + _sMul(s8i, ybr)));
      final s6r = s32(_sMul(s10i, yai) + _sMul(s9i, ybi));
      final s6i = s32(-s32(_sMul(s10r, yai) + _sMul(s9r, ybi)));
      f[f1] = s32(s5r - s6r);
      f[f1 + 1] = s32(s5i - s6i);
      f[f4] = s32(s5r + s6r);
      f[f4 + 1] = s32(s5i + s6i);

      final s11r = s32(s0r + s32(_sMul(s7r, ybr) + _sMul(s8r, yar)));
      final s11i = s32(s0i + s32(_sMul(s7i, ybr) + _sMul(s8i, yar)));
      final s12r = s32(_sMul(s9i, yai) - _sMul(s10i, ybi));
      final s12i = s32(_sMul(s10r, ybi) - _sMul(s9r, yai));
      f[f2] = s32(s11r + s12r);
      f[f2 + 1] = s32(s11i + s12i);
      f[f3] = s32(s11r - s12r);
      f[f3 + 1] = s32(s11i - s12i);
      f0 += 2;
      f1 += 2;
      f2 += 2;
      f3 += 2;
      f4 += 2;
    }
  }
}

/// C `opus_fft_impl`: in-place FFT of the bit-reversed complex data in
/// [fout] starting at int offset [o].
void opusFftImpl(KissFftState st, Int32List fout, int o) {
  final fstride = List<int>.filled(9, 0);
  final shift = st.shift > 0 ? st.shift : 0;
  final factors = st.factors;
  final tw = st.twiddles;
  fstride[0] = 1;
  var l = 0;
  int p, m;
  do {
    p = factors[2 * l];
    m = factors[2 * l + 1];
    fstride[l + 1] = fstride[l] * p;
    l++;
  } while (m != 1);
  m = factors[2 * l - 1];
  for (var i = l - 1; i >= 0; i--) {
    final m2 = i != 0 ? factors[2 * i - 1] : 1;
    switch (factors[2 * i]) {
      case 2:
        _bfly2(fout, o, fstride[i]);
      case 4:
        _bfly4(fout, o, fstride[i] << shift, tw, m, fstride[i], m2);
      case 3:
        _bfly3(fout, o, fstride[i] << shift, tw, m, fstride[i], m2);
      case 5:
        _bfly5(fout, o, fstride[i] << shift, tw, m, fstride[i], m2);
    }
    m = m2;
  }
}

/// C `opus_fft_c` (forward, scaled). [fin] and [fout] must not overlap.
void opusFft(
  KissFftState st,
  Int32List fin,
  int inOff,
  Int32List fout,
  int outOff,
) {
  final scale = st.scale;
  final scaleShift = st.scaleShift - 1;
  for (var i = 0; i < st.nfft; i++) {
    final d = outOff + 2 * st.bitrev[i];
    fout[d] = MULT16_32_Q16(scale, fin[inOff + 2 * i]) >> scaleShift;
    fout[d + 1] = MULT16_32_Q16(scale, fin[inOff + 2 * i + 1]) >> scaleShift;
  }
  opusFftImpl(st, fout, outOff);
}

/// C `opus_ifft_c` (inverse, unscaled).
void opusIfft(
  KissFftState st,
  Int32List fin,
  int inOff,
  Int32List fout,
  int outOff,
) {
  for (var i = 0; i < st.nfft; i++) {
    final d = outOff + 2 * st.bitrev[i];
    fout[d] = fin[inOff + 2 * i];
    fout[d + 1] = fin[inOff + 2 * i + 1];
  }
  for (var i = 0; i < st.nfft; i++) {
    fout[outOff + 2 * i + 1] = -fout[outOff + 2 * i + 1];
  }
  opusFftImpl(st, fout, outOff);
  for (var i = 0; i < st.nfft; i++) {
    fout[outOff + 2 * i + 1] = -fout[outOff + 2 * i + 1];
  }
}
