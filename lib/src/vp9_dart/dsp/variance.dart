// Block metrics for the encoder: port of libvpx 1.16.0 vpx_dsp/sad.c,
// variance.c, avg.c (8-bit parts), subtract.c, psnr.c (get_sse) and
// vp9_block_error{,_fp} from vp9/encoder/vp9_rdopt.c, generic C, bit-exact.
//
// Pixel blocks are `buf[off + row * stride + col]`. Functions that produce
// two values (variance + sse) return the first and leave the second in
// [varSse] / [varSum].

import 'dart:typed_data';

/// The `*sse` output of the last variance-type call.
int varSse = 0;

/// The `*sum` output of the last vpx_get*var call.
int varSum = 0;

/// The `*ssz` output of the last [vp9BlockError] call.
int blockErrorSsz = 0;

/// The `*min` / `*max` outputs of the last [vpxMinmax8x8] call.
int minmaxMin = 0, minmaxMax = 0;

/// vpx_sad{w}x{h}_c.
int vpxSad(Uint8List src, int so, int ss, Uint8List ref, int ro, int rs, int w,
    int h) {
  var sad = 0;
  // Block widths are multiples of 4.
  for (var y = 0; y < h; y++) {
    for (var x = 0; x < w; x += 4) {
      final a = so + x, b = ro + x;
      final d0 = src[a] - ref[b], d1 = src[a + 1] - ref[b + 1];
      final d2 = src[a + 2] - ref[b + 2], d3 = src[a + 3] - ref[b + 3];
      sad += (d0 < 0 ? -d0 : d0) +
          (d1 < 0 ? -d1 : d1) +
          (d2 < 0 ? -d2 : d2) +
          (d3 < 0 ? -d3 : d3);
    }
    so += ss;
    ro += rs;
  }
  return sad;
}

/// vpx_sad_skip_{w}x{h}_c.
int vpxSadSkip(Uint8List src, int so, int ss, Uint8List ref, int ro, int rs,
        int w, int h) =>
    2 * vpxSad(src, so, 2 * ss, ref, ro, 2 * rs, w, h ~/ 2);

/// vpx_comp_avg_pred_c: `comp[0..w*h)` = round((pred + ref) / 2), pred and
/// comp packed with stride w.
void vpxCompAvgPred(Uint8List comp, int co, Uint8List pred, int po, int w,
    int h, Uint8List ref, int ro, int rs) {
  for (var i = 0; i < h; ++i) {
    for (var j = 0; j < w; ++j) {
      comp[co + j] = (pred[po + j] + ref[ro + j] + 1) >> 1;
    }
    co += w;
    po += w;
    ro += rs;
  }
}

final Uint8List _compPred = Uint8List(64 * 64);

/// vpx_sad{w}x{h}_avg_c.
int vpxSadAvg(Uint8List src, int so, int ss, Uint8List ref, int ro, int rs,
    int w, int h, Uint8List second, int secOff) {
  vpxCompAvgPred(_compPred, 0, second, secOff, w, h, ref, ro, rs);
  return vpxSad(src, so, ss, _compPred, 0, w, w, h);
}

/// vpx_sad{w}x{h}x4d_c: SADs against the 4 refs at `refOffs` into `out`.
void vpxSadX4d(Uint8List src, int so, int ss, Uint8List ref, Int32List refOffs,
    int rs, int w, int h, Int32List out) {
  for (var i = 0; i < 4; ++i) {
    out[i] = vpxSad(src, so, ss, ref, refOffs[i], rs, w, h);
  }
}

/// variance(): sets [varSse] and [varSum].
void _variance(Uint8List src, int so, int ss, Uint8List ref, int ro, int rs,
    int w, int h) {
  var sum = 0, sse = 0;
  // Block widths are multiples of 4.
  for (var i = 0; i < h; ++i) {
    for (var j = 0; j < w; j += 4) {
      final a = so + j, b = ro + j;
      final d0 = src[a] - ref[b], d1 = src[a + 1] - ref[b + 1];
      final d2 = src[a + 2] - ref[b + 2], d3 = src[a + 3] - ref[b + 3];
      sum += d0 + d1 + d2 + d3;
      sse += d0 * d0 + d1 * d1 + d2 * d2 + d3 * d3;
    }
    so += ss;
    ro += rs;
  }
  varSse = sse;
  varSum = sum;
}

/// vpx_variance{w}x{h}_c; the sse goes to [varSse].
int vpxVariance(Uint8List src, int so, int ss, Uint8List ref, int ro, int rs,
    int w, int h) {
  _variance(src, so, ss, ref, ro, rs, w, h);
  return (varSse - (varSum * varSum) ~/ (w * h)) & 0xffffffff;
}

/// vpx_get{w}x{h}var_c: sse to [varSse], sum to [varSum]; returns sse.
int vpxGetVar(Uint8List src, int so, int ss, Uint8List ref, int ro, int rs,
    int w, int h) {
  _variance(src, so, ss, ref, ro, rs, w, h);
  return varSse;
}

/// vpx_mse{w}x{h}_c (sse also in [varSse]).
int vpxMse(Uint8List src, int so, int ss, Uint8List ref, int ro, int rs, int w,
    int h) {
  _variance(src, so, ss, ref, ro, rs, w, h);
  return varSse;
}

/// bilinear_filters[8][2] taps (first tap; second = 128 - first).
const List<int> _bil = [128, 112, 96, 80, 64, 48, 32, 16];

final Uint16List _fdata3 = Uint16List(65 * 64);
final Uint8List _temp2 = Uint8List(64 * 64);
final Uint8List _temp3 = Uint8List(64 * 64);

void _bilinear(Uint8List src, int so, int ss, int xo, int yo, int w, int h) {
  final f0 = _bil[xo], f1 = 128 - f0;
  final fd = _fdata3, t2 = _temp2;
  var o = 0;
  // A zero offset is the identity: (v * 128 + 64) >> 7 == v.
  if (xo == 0) {
    for (var i = 0; i < h + 1; ++i) {
      for (var j = 0; j < w; ++j) {
        fd[o + j] = src[so + j];
      }
      so += ss;
      o += w;
    }
  } else {
    for (var i = 0; i < h + 1; ++i) {
      for (var j = 0; j < w; ++j) {
        fd[o + j] = (src[so + j] * f0 + src[so + j + 1] * f1 + 64) >> 7;
      }
      so += ss;
      o += w;
    }
  }
  final g0 = _bil[yo], g1 = 128 - g0;
  final n = w * h;
  if (yo == 0) {
    for (var k = 0; k < n; ++k) {
      t2[k] = fd[k];
    }
  } else {
    for (var k = 0; k < n; ++k) {
      t2[k] = (fd[k] * g0 + fd[k + w] * g1 + 64) >> 7;
    }
  }
}

/// vpx_sub_pixel_variance{w}x{h}_c (offsets in 1/8 pel); sse to [varSse].
int vpxSubPixelVariance(Uint8List src, int so, int ss, int xOffset, int yOffset,
    Uint8List ref, int ro, int rs, int w, int h) {
  _bilinear(src, so, ss, xOffset, yOffset, w, h);
  return vpxVariance(_temp2, 0, w, ref, ro, rs, w, h);
}

/// vpx_sub_pixel_avg_variance{w}x{h}_c; sse to [varSse].
int vpxSubPixelAvgVariance(
    Uint8List src,
    int so,
    int ss,
    int xOffset,
    int yOffset,
    Uint8List ref,
    int ro,
    int rs,
    int w,
    int h,
    Uint8List second,
    int secOff) {
  _bilinear(src, so, ss, xOffset, yOffset, w, h);
  vpxCompAvgPred(_temp3, 0, second, secOff, w, h, _temp2, 0, w);
  return vpxVariance(_temp3, 0, w, ref, ro, rs, w, h);
}

/// vpx_avg_8x8_c.
int vpxAvg8x8(Uint8List s, int o, int p) {
  var sum = 0;
  for (var i = 0; i < 8; ++i, o += p) {
    for (var j = 0; j < 8; ++j) {
      sum += s[o + j];
    }
  }
  return (sum + 32) >> 6;
}

/// vpx_avg_4x4_c.
int vpxAvg4x4(Uint8List s, int o, int p) {
  var sum = 0;
  for (var i = 0; i < 4; ++i, o += p) {
    for (var j = 0; j < 4; ++j) {
      sum += s[o + j];
    }
  }
  return (sum + 8) >> 4;
}

/// vpx_minmax_8x8_c: results in [minmaxMin] / [minmaxMax].
void vpxMinmax8x8(Uint8List s, int so, int p, Uint8List d, int dO, int dp) {
  var mn = 255, mx = 0;
  for (var i = 0; i < 8; ++i, so += p, dO += dp) {
    for (var j = 0; j < 8; ++j) {
      var diff = s[so + j] - d[dO + j];
      if (diff < 0) diff = -diff;
      if (diff < mn) mn = diff;
      if (diff > mx) mx = diff;
    }
  }
  minmaxMin = mn;
  minmaxMax = mx;
}

int _s16(int v) => v.toSigned(16);

void _hadamardCol8(Int16List src, int so, int ss, Int16List coeff, int co) {
  final b0 = _s16(src[so] + src[so + ss]);
  final b1 = _s16(src[so] - src[so + ss]);
  final b2 = _s16(src[so + 2 * ss] + src[so + 3 * ss]);
  final b3 = _s16(src[so + 2 * ss] - src[so + 3 * ss]);
  final b4 = _s16(src[so + 4 * ss] + src[so + 5 * ss]);
  final b5 = _s16(src[so + 4 * ss] - src[so + 5 * ss]);
  final b6 = _s16(src[so + 6 * ss] + src[so + 7 * ss]);
  final b7 = _s16(src[so + 6 * ss] - src[so + 7 * ss]);
  final c0 = _s16(b0 + b2);
  final c1 = _s16(b1 + b3);
  final c2 = _s16(b0 - b2);
  final c3 = _s16(b1 - b3);
  final c4 = _s16(b4 + b6);
  final c5 = _s16(b5 + b7);
  final c6 = _s16(b4 - b6);
  final c7 = _s16(b5 - b7);
  coeff[co] = c0 + c4;
  coeff[co + 7] = c1 + c5;
  coeff[co + 3] = c2 + c6;
  coeff[co + 4] = c3 + c7;
  coeff[co + 2] = c0 - c4;
  coeff[co + 6] = c1 - c5;
  coeff[co + 1] = c2 - c6;
  coeff[co + 5] = c3 - c7;
}

final Int16List _hbuf1 = Int16List(64), _hbuf2 = Int16List(64);

/// vpx_hadamard_8x8_c.
void vpxHadamard8x8(Int16List src, int so, int ss, Int16List coeff, int co) {
  for (var idx = 0; idx < 8; ++idx) {
    _hadamardCol8(src, so + idx, ss, _hbuf1, idx * 8);
  }
  for (var idx = 0; idx < 8; ++idx) {
    _hadamardCol8(_hbuf1, idx, 8, _hbuf2, 8 * idx);
  }
  coeff.setRange(co, co + 64, _hbuf2);
}

/// vpx_hadamard_16x16_c.
void vpxHadamard16x16(Int16List src, int so, int ss, Int16List coeff, int co) {
  for (var idx = 0; idx < 4; ++idx) {
    vpxHadamard8x8(src, so + (idx >> 1) * 8 * ss + (idx & 1) * 8, ss, coeff,
        co + idx * 64);
  }
  for (var idx = 0; idx < 64; ++idx) {
    final c = co + idx;
    final a0 = coeff[c], a1 = coeff[c + 64];
    final a2 = coeff[c + 128], a3 = coeff[c + 192];
    final b0 = _s16((a0 + a1) >> 1), b1 = _s16((a0 - a1) >> 1);
    final b2 = _s16((a2 + a3) >> 1), b3 = _s16((a2 - a3) >> 1);
    coeff[c] = b0 + b2;
    coeff[c + 64] = b1 + b3;
    coeff[c + 128] = b0 - b2;
    coeff[c + 192] = b1 - b3;
  }
}

/// vpx_hadamard_32x32_c.
void vpxHadamard32x32(Int16List src, int so, int ss, Int16List coeff, int co) {
  for (var idx = 0; idx < 4; ++idx) {
    vpxHadamard16x16(src, so + (idx >> 1) * 16 * ss + (idx & 1) * 16, ss, coeff,
        co + idx * 256);
  }
  for (var idx = 0; idx < 256; ++idx) {
    final c = co + idx;
    final a0 = coeff[c], a1 = coeff[c + 256];
    final a2 = coeff[c + 512], a3 = coeff[c + 768];
    final b0 = _s16((a0 + a1) >> 2), b1 = _s16((a0 - a1) >> 2);
    final b2 = _s16((a2 + a3) >> 2), b3 = _s16((a2 - a3) >> 2);
    coeff[c] = b0 + b2;
    coeff[c + 256] = b1 + b3;
    coeff[c + 512] = b0 - b2;
    coeff[c + 768] = b1 - b3;
  }
}

/// vpx_satd_c.
int vpxSatd(Int16List coeff, int co, int length) {
  var satd = 0;
  for (var i = 0; i < length; ++i) {
    final v = coeff[co + i];
    satd += v < 0 ? -v : v;
  }
  return satd;
}

/// vpx_int_pro_row_c: `hbuf[ho..ho+16)`.
void vpxIntProRow(
    Int16List hbuf, int ho, Uint8List ref, int ro, int refStride, int height) {
  final norm = height >> 1;
  for (var idx = 0; idx < 16; ++idx) {
    var s = 0;
    for (var i = 0; i < height; ++i) {
      s += ref[ro + idx + i * refStride];
    }
    hbuf[ho + idx] = _s16(s) ~/ norm;
  }
}

/// vpx_int_pro_col_c.
int vpxIntProCol(Uint8List ref, int ro, int width) {
  var sum = 0;
  for (var idx = 0; idx < width; ++idx) {
    sum += ref[ro + idx];
  }
  return _s16(sum);
}

/// vpx_vector_var_c.
int vpxVectorVar(Int16List ref, int ro, Int16List src, int so, int bwl) {
  final width = 4 << bwl;
  var sse = 0, mean = 0;
  for (var i = 0; i < width; ++i) {
    final diff = ref[ro + i] - src[so + i];
    mean += diff;
    sse += diff * diff;
  }
  return sse - ((mean * mean) >> (bwl + 2));
}

/// vpx_subtract_block_c.
void vpxSubtractBlock(
    int rows,
    int cols,
    Int16List diff,
    int dOff,
    int diffStride,
    Uint8List src,
    int so,
    int ss,
    Uint8List pred,
    int po,
    int ps) {
  for (var r = 0; r < rows; r++) {
    for (var c = 0; c < cols; c++) {
      diff[dOff + c] = src[so + c] - pred[po + c];
    }
    dOff += diffStride;
    po += ps;
    so += ss;
  }
}

/// vp9_block_error_c; the ssz goes to [blockErrorSsz].
int vp9BlockError(Int16List coeff, int co, Int16List dq, int dqo, int n) {
  var error = 0, sq = 0;
  for (var i = 0; i < n; i++) {
    final c = coeff[co + i];
    final diff = c - dq[dqo + i];
    error += diff * diff;
    sq += c * c;
  }
  blockErrorSsz = sq;
  return error;
}

/// vp9_block_error_fp_c.
int vp9BlockErrorFp(Int16List coeff, int co, Int16List dq, int dqo, int n) {
  var error = 0;
  for (var i = 0; i < n; i++) {
    final diff = coeff[co + i] - dq[dqo + i];
    error += diff * diff;
  }
  return error;
}

/// get_sse / vpx_get_y_sse over a w x h area.
int getSse(
    Uint8List a, int ao, int as, Uint8List b, int bo, int bs, int w, int h) {
  var sse = 0;
  for (var i = 0; i < h; i++) {
    for (var j = 0; j < w; j++) {
      final d = a[ao + j] - b[bo + j];
      sse += d * d;
    }
    ao += as;
    bo += bs;
  }
  return sse;
}
