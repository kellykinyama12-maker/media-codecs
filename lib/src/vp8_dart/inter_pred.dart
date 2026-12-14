// VP8 inter prediction: 6-tap subpel filter and 2-tap bilinear filter.
//
// Verbatim port of vp8/common/filter.c. Supports the four block sizes the
// VP8 decoder needs: 4x4, 8x4, 8x8, 16x16.
//
// Filter math (per libvpx):
//   * 6-tap, weights sum to 128 (`VP8_FILTER_WEIGHT`), result `>> 7`
//     (`VP8_FILTER_SHIFT`), with `+64` rounding before the shift.
//   * Bilinear, two taps sum to 128 likewise.
//   * Both filters run as separable 2-D (horizontal first into an int temp,
//     then vertical to byte output, clamped 0..255).
//
// Sample addressing matches libvpx: callers pass a `src` buffer and an
// `srcOff` pointing at the top-left output pixel position. The filter
// reads 2 samples above / 2 to the left and 3 samples below / 3 to the
// right for the 6-tap variant. The caller is responsible for providing
// a backing buffer with enough surrounding context (libvpx does the same).

import 'dart:typed_data';

/// Bilinear filter taps (8 sub-pel positions, 2 taps).
const List<List<int>> bilinearFilters = [
  [128, 0],
  [112, 16],
  [96, 32],
  [80, 48],
  [64, 64],
  [48, 80],
  [32, 96],
  [16, 112],
];

/// VP8 6-tap sub-pel filters (8 positions x 6 taps).
const List<List<int>> subPelFilters = [
  [0, 0, 128, 0, 0, 0],
  [0, -6, 123, 12, -1, 0],
  [2, -11, 108, 36, -8, 1],
  [0, -9, 93, 50, -6, 0],
  [3, -16, 77, 77, -16, 3],
  [0, -6, 50, 93, -9, 0],
  [1, -8, 36, 108, -11, 2],
  [0, -1, 12, 123, -6, 0],
];

const int _filterWeight = 128;
const int _filterShift = 7;
const int _filterRound = _filterWeight ~/ 2; // 64

// One six-tap pass: dst = clamp((sum of src[-2..3] * step x taps + 64) >> 7).
// libvpx stores the first pass clamped to 0..255 as well, so a byte temp is
// exact. Odd filter positions have zero outer taps and run as 4-tap loops.
void _sixtapPass(Uint8List src, int sp, int srcStride, int step, Uint8List dst,
    int dp, int dstStride, int width, int height, List<int> f) {
  final int f0 = f[0], f1 = f[1], f2 = f[2], f3 = f[3], f4 = f[4], f5 = f[5];
  final int s2 = 2 * step, s3 = 3 * step;
  if (f0 == 0 && f5 == 0) {
    for (int i = 0; i < height; i++) {
      for (int j = 0; j < width; j++) {
        final int s = sp + j;
        final int t = (src[s - step] * f1 +
                src[s] * f2 +
                src[s + step] * f3 +
                src[s + s2] * f4 +
                _filterRound) >>
            _filterShift;
        dst[dp + j] = t < 0 ? 0 : (t > 255 ? 255 : t);
      }
      sp += srcStride;
      dp += dstStride;
    }
  } else {
    for (int i = 0; i < height; i++) {
      for (int j = 0; j < width; j++) {
        final int s = sp + j;
        final int t = (src[s - s2] * f0 +
                src[s - step] * f1 +
                src[s] * f2 +
                src[s + step] * f3 +
                src[s + s2] * f4 +
                src[s + s3] * f5 +
                _filterRound) >>
            _filterShift;
        dst[dp + j] = t < 0 ? 0 : (t > 255 ? 255 : t);
      }
      sp += srcStride;
      dp += dstStride;
    }
  }
}

// Largest block is 16x16: (16 + 5) rows of 16.
final Uint8List _sixtapTmp = Uint8List(21 * 16);

// Two-pass six-tap prediction as libvpx's vp8_sixtap_predict*_c. Filter 0
// is the identity ({0,0,128,0,0,0}: (128*x + 64) >> 7 == x), so a zero
// offset in either direction skips that pass; this is bit-exact.
void _sixtapPredict({
  required int width,
  required int height,
  required Uint8List src,
  required int srcOff,
  required int srcStride,
  required int xoffset,
  required int yoffset,
  required Uint8List dst,
  required int dstOff,
  required int dstStride,
}) {
  if (yoffset == 0) {
    if (xoffset == 0) {
      // A plain loop: setRange's per-call overhead dominates 4..16-byte rows.
      for (int i = 0; i < height; i++) {
        final int s = srcOff + i * srcStride, d = dstOff + i * dstStride;
        for (int j = 0; j < width; j++) {
          dst[d + j] = src[s + j];
        }
      }
      return;
    }
    _sixtapPass(src, srcOff, srcStride, 1, dst, dstOff, dstStride, width,
        height, subPelFilters[xoffset]);
    return;
  }
  if (xoffset == 0) {
    _sixtapPass(src, srcOff, srcStride, srcStride, dst, dstOff, dstStride,
        width, height, subPelFilters[yoffset]);
    return;
  }
  // Horizontal pass over (height + 5) rows starting 2 rows above, then the
  // vertical pass from row 2 of the temp.
  final Uint8List tmp = _sixtapTmp;
  _sixtapPass(src, srcOff - 2 * srcStride, srcStride, 1, tmp, 0, width, width,
      height + 5, subPelFilters[xoffset]);
  _sixtapPass(tmp, 2 * width, width, width, dst, dstOff, dstStride, width,
      height, subPelFilters[yoffset]);
}

/// VP8 6-tap subpel predict for a 4x4 block. `xoffset`/`yoffset` are 0..7.
void sixtapPredict4x4(Uint8List src, int srcOff, int srcStride, int xoffset,
    int yoffset, Uint8List dst, int dstOff, int dstStride) {
  _sixtapPredict(
    width: 4,
    height: 4,
    src: src,
    srcOff: srcOff,
    srcStride: srcStride,
    xoffset: xoffset,
    yoffset: yoffset,
    dst: dst,
    dstOff: dstOff,
    dstStride: dstStride,
  );
}

/// VP8 6-tap subpel predict for an 8x4 block.
void sixtapPredict8x4(Uint8List src, int srcOff, int srcStride, int xoffset,
    int yoffset, Uint8List dst, int dstOff, int dstStride) {
  _sixtapPredict(
    width: 8,
    height: 4,
    src: src,
    srcOff: srcOff,
    srcStride: srcStride,
    xoffset: xoffset,
    yoffset: yoffset,
    dst: dst,
    dstOff: dstOff,
    dstStride: dstStride,
  );
}

/// VP8 6-tap subpel predict for an 8x8 block.
void sixtapPredict8x8(Uint8List src, int srcOff, int srcStride, int xoffset,
    int yoffset, Uint8List dst, int dstOff, int dstStride) {
  _sixtapPredict(
    width: 8,
    height: 8,
    src: src,
    srcOff: srcOff,
    srcStride: srcStride,
    xoffset: xoffset,
    yoffset: yoffset,
    dst: dst,
    dstOff: dstOff,
    dstStride: dstStride,
  );
}

/// VP8 6-tap subpel predict for a 16x16 block.
void sixtapPredict16x16(Uint8List src, int srcOff, int srcStride, int xoffset,
    int yoffset, Uint8List dst, int dstOff, int dstStride) {
  _sixtapPredict(
    width: 16,
    height: 16,
    src: src,
    srcOff: srcOff,
    srcStride: srcStride,
    xoffset: xoffset,
    yoffset: yoffset,
    dst: dst,
    dstOff: dstOff,
    dstStride: dstStride,
  );
}

// ---------------------------------------------------------------------------
// Bilinear (2-tap) filter.
//
// See the SIMD note on `_sixtapFirstPass`: the same regression applies here
// — Dart AOT does not eliminate the per-iteration `Float32x4(...)` gather,
// so the scalar form (which JIT/AOT compiles to a tight unboxed-int inner
// body) is faster in practice.

void _bilinearFirstPass({
  required Uint8List src,
  required int srcOff,
  required int srcStride,
  required int height,
  required int width,
  required List<int> filter,
  required Uint16List out,
}) {
  final int f0 = filter[0];
  final int f1 = filter[1];
  int sp = srcOff;
  int op = 0;
  for (int i = 0; i < height; i++) {
    for (int j = 0; j < width; j++) {
      final int t =
          (src[sp] * f0 + src[sp + 1] * f1 + _filterRound) >> _filterShift;
      out[op + j] = t;
      sp++;
    }
    sp += srcStride - width;
    op += width;
  }
}

void _bilinearSecondPass({
  required Uint16List src,
  required int srcOff,
  required int height,
  required int width,
  required List<int> filter,
  required Uint8List dst,
  required int dstOff,
  required int dstStride,
}) {
  final int f0 = filter[0];
  final int f1 = filter[1];
  int sp = srcOff;
  int dp = dstOff;
  for (int i = 0; i < height; i++) {
    for (int j = 0; j < width; j++) {
      final int t =
          (src[sp] * f0 + src[sp + width] * f1 + _filterRound) >> _filterShift;
      dst[dp + j] = t;
      sp++;
    }
    dp += dstStride;
  }
}

void _bilinearPredict({
  required int width,
  required int height,
  required Uint8List src,
  required int srcOff,
  required int srcStride,
  required int xoffset,
  required int yoffset,
  required Uint8List dst,
  required int dstOff,
  required int dstStride,
}) {
  final List<int> hFilter = bilinearFilters[xoffset];
  final List<int> vFilter = bilinearFilters[yoffset];
  final Uint16List tmp = Uint16List((height + 1) * width);

  _bilinearFirstPass(
    src: src,
    srcOff: srcOff,
    srcStride: srcStride,
    height: height + 1,
    width: width,
    filter: hFilter,
    out: tmp,
  );
  _bilinearSecondPass(
    src: tmp,
    srcOff: 0,
    height: height,
    width: width,
    filter: vFilter,
    dst: dst,
    dstOff: dstOff,
    dstStride: dstStride,
  );
}

/// VP8 bilinear predict for a 4x4 block.
void bilinearPredict4x4(Uint8List src, int srcOff, int srcStride, int xoffset,
    int yoffset, Uint8List dst, int dstOff, int dstStride) {
  _bilinearPredict(
    width: 4,
    height: 4,
    src: src,
    srcOff: srcOff,
    srcStride: srcStride,
    xoffset: xoffset,
    yoffset: yoffset,
    dst: dst,
    dstOff: dstOff,
    dstStride: dstStride,
  );
}

/// VP8 bilinear predict for an 8x4 block.
void bilinearPredict8x4(Uint8List src, int srcOff, int srcStride, int xoffset,
    int yoffset, Uint8List dst, int dstOff, int dstStride) {
  _bilinearPredict(
    width: 8,
    height: 4,
    src: src,
    srcOff: srcOff,
    srcStride: srcStride,
    xoffset: xoffset,
    yoffset: yoffset,
    dst: dst,
    dstOff: dstOff,
    dstStride: dstStride,
  );
}

/// VP8 bilinear predict for an 8x8 block.
void bilinearPredict8x8(Uint8List src, int srcOff, int srcStride, int xoffset,
    int yoffset, Uint8List dst, int dstOff, int dstStride) {
  _bilinearPredict(
    width: 8,
    height: 8,
    src: src,
    srcOff: srcOff,
    srcStride: srcStride,
    xoffset: xoffset,
    yoffset: yoffset,
    dst: dst,
    dstOff: dstOff,
    dstStride: dstStride,
  );
}

/// VP8 bilinear predict for a 16x16 block.
void bilinearPredict16x16(Uint8List src, int srcOff, int srcStride, int xoffset,
    int yoffset, Uint8List dst, int dstOff, int dstStride) {
  _bilinearPredict(
    width: 16,
    height: 16,
    src: src,
    srcOff: srcOff,
    srcStride: srcStride,
    xoffset: xoffset,
    yoffset: yoffset,
    dst: dst,
    dstOff: dstOff,
    dstStride: dstStride,
  );
}
