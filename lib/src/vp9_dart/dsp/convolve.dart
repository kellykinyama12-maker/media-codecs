// Pure-Dart port of libvpx 1.16.0's VP9 sub-pixel interpolation:
// vp9/common/vp9_filter.c (kernel tables) and the 8-bit functions of
// vpx_dsp/vpx_convolve.c (generic C versions), bit-exact.
//
// All functions mirror the C signature
//   (src, src_stride, dst, dst_stride, filter, x0_q4, x_step_q4,
//    y0_q4, y_step_q4, w, h)
// with each pointer split into a typed-data list plus an offset. The 8-tap
// filters read 3 pixels before and 4 after each source position (rows for
// the vertical pass), so [srcOff] must leave that margin in [src].

import 'dart:typed_data';

/// FILTER_BITS.
const int filterBits = 7;

/// SUBPEL_BITS.
const int subpelBits = 4;

/// SUBPEL_MASK.
const int subpelMask = (1 << subpelBits) - 1;

/// SUBPEL_SHIFTS.
const int subpelShifts = 1 << subpelBits;

/// SUBPEL_TAPS.
const int subpelTaps = 8;

/// INTERP_FILTER values (vp9/common/vp9_filter.h).
const int eighttap = 0;
const int eighttapSmooth = 1;
const int eighttapSharp = 2;
const int bilinear = 3;
const int fourtap = 4;

/// An InterpKernel array: 16 sub-pixel positions of 8 taps.
typedef InterpKernels = List<Int16List>;

InterpKernels _k(List<List<int>> rows) =>
    List.unmodifiable([for (final r in rows) Int16List.fromList(r)]);

/// bilinear_filters.
final InterpKernels bilinearFilters = _k(const [
  [0, 0, 0, 128, 0, 0, 0, 0],
  [0, 0, 0, 120, 8, 0, 0, 0],
  [0, 0, 0, 112, 16, 0, 0, 0],
  [0, 0, 0, 104, 24, 0, 0, 0],
  [0, 0, 0, 96, 32, 0, 0, 0],
  [0, 0, 0, 88, 40, 0, 0, 0],
  [0, 0, 0, 80, 48, 0, 0, 0],
  [0, 0, 0, 72, 56, 0, 0, 0],
  [0, 0, 0, 64, 64, 0, 0, 0],
  [0, 0, 0, 56, 72, 0, 0, 0],
  [0, 0, 0, 48, 80, 0, 0, 0],
  [0, 0, 0, 40, 88, 0, 0, 0],
  [0, 0, 0, 32, 96, 0, 0, 0],
  [0, 0, 0, 24, 104, 0, 0, 0],
  [0, 0, 0, 16, 112, 0, 0, 0],
  [0, 0, 0, 8, 120, 0, 0, 0],
]);

/// sub_pel_filters_8 (Lagrangian, EIGHTTAP).
final InterpKernels subPelFilters8 = _k(const [
  [0, 0, 0, 128, 0, 0, 0, 0],
  [0, 1, -5, 126, 8, -3, 1, 0],
  [-1, 3, -10, 122, 18, -6, 2, 0],
  [-1, 4, -13, 118, 27, -9, 3, -1],
  [-1, 4, -16, 112, 37, -11, 4, -1],
  [-1, 5, -18, 105, 48, -14, 4, -1],
  [-1, 5, -19, 97, 58, -16, 5, -1],
  [-1, 6, -19, 88, 68, -18, 5, -1],
  [-1, 6, -19, 78, 78, -19, 6, -1],
  [-1, 5, -18, 68, 88, -19, 6, -1],
  [-1, 5, -16, 58, 97, -19, 5, -1],
  [-1, 4, -14, 48, 105, -18, 5, -1],
  [-1, 4, -11, 37, 112, -16, 4, -1],
  [-1, 3, -9, 27, 118, -13, 4, -1],
  [0, 2, -6, 18, 122, -10, 3, -1],
  [0, 1, -3, 8, 126, -5, 1, 0],
]);

/// sub_pel_filters_8s (DCT based, EIGHTTAP_SHARP).
final InterpKernels subPelFilters8s = _k(const [
  [0, 0, 0, 128, 0, 0, 0, 0],
  [-1, 3, -7, 127, 8, -3, 1, 0],
  [-2, 5, -13, 125, 17, -6, 3, -1],
  [-3, 7, -17, 121, 27, -10, 5, -2],
  [-4, 9, -20, 115, 37, -13, 6, -2],
  [-4, 10, -23, 108, 48, -16, 8, -3],
  [-4, 10, -24, 100, 59, -19, 9, -3],
  [-4, 11, -24, 90, 70, -21, 10, -4],
  [-4, 11, -23, 80, 80, -23, 11, -4],
  [-4, 10, -21, 70, 90, -24, 11, -4],
  [-3, 9, -19, 59, 100, -24, 10, -4],
  [-3, 8, -16, 48, 108, -23, 10, -4],
  [-2, 6, -13, 37, 115, -20, 9, -4],
  [-2, 5, -10, 27, 121, -17, 7, -3],
  [-1, 3, -6, 17, 125, -13, 5, -2],
  [0, 1, -3, 8, 127, -7, 3, -1],
]);

/// sub_pel_filters_8lp (freqmultiplier = 0.5, EIGHTTAP_SMOOTH).
final InterpKernels subPelFilters8lp = _k(const [
  [0, 0, 0, 128, 0, 0, 0, 0],
  [-3, -1, 32, 64, 38, 1, -3, 0],
  [-2, -2, 29, 63, 41, 2, -3, 0],
  [-2, -2, 26, 63, 43, 4, -4, 0],
  [-2, -3, 24, 62, 46, 5, -4, 0],
  [-2, -3, 21, 60, 49, 7, -4, 0],
  [-1, -4, 18, 59, 51, 9, -4, 0],
  [-1, -4, 16, 57, 53, 12, -4, -1],
  [-1, -4, 14, 55, 55, 14, -4, -1],
  [-1, -4, 12, 53, 57, 16, -4, -1],
  [0, -4, 9, 51, 59, 18, -4, -1],
  [0, -4, 7, 49, 60, 21, -3, -2],
  [0, -4, 5, 46, 62, 24, -3, -2],
  [0, -4, 4, 43, 63, 26, -2, -2],
  [0, -3, 2, 41, 63, 29, -2, -2],
  [0, -3, 1, 38, 64, 32, -1, -3],
]);

/// sub_pel_filters_4 (4-tap, FOURTAP; encoder only).
final InterpKernels subPelFilters4 = _k(const [
  [0, 0, 0, 128, 0, 0, 0, 0],
  [0, 0, -4, 126, 8, -2, 0, 0],
  [0, 0, -6, 120, 18, -4, 0, 0],
  [0, 0, -8, 114, 28, -6, 0, 0],
  [0, 0, -10, 108, 36, -6, 0, 0],
  [0, 0, -12, 102, 46, -8, 0, 0],
  [0, 0, -12, 94, 56, -10, 0, 0],
  [0, 0, -12, 84, 66, -10, 0, 0],
  [0, 0, -12, 76, 76, -12, 0, 0],
  [0, 0, -10, 66, 84, -12, 0, 0],
  [0, 0, -10, 56, 94, -12, 0, 0],
  [0, 0, -8, 46, 102, -12, 0, 0],
  [0, 0, -6, 36, 108, -10, 0, 0],
  [0, 0, -6, 28, 114, -8, 0, 0],
  [0, 0, -4, 18, 120, -6, 0, 0],
  [0, 0, -2, 8, 126, -4, 0, 0],
]);

/// vp9_filter_kernels, indexed by INTERP_FILTER (EIGHTTAP, EIGHTTAP_SMOOTH,
/// EIGHTTAP_SHARP, BILINEAR, FOURTAP).
final List<InterpKernels> vp9FilterKernels = List.unmodifiable([
  subPelFilters8,
  subPelFilters8lp,
  subPelFilters8s,
  bilinearFilters,
  subPelFilters4,
]);

/// Scratch for the 2D path: uint8_t temp[64 * 135] in vpx_convolve8_c.
final Uint8List _temp = Uint8List(64 * 135);

/// Scratch for the averaging 2D path: temp[64 * 64] in vpx_convolve8_avg_c.
final Uint8List _temp2 = Uint8List(64 * 64);

int _clip(int v) => v < 0 ? 0 : (v > 255 ? 255 : v);

/// convolve_horiz / convolve_avg_horiz.
void _horiz(
    Uint8List src,
    int srcOff,
    int srcStride,
    Uint8List dst,
    int dstOff,
    int dstStride,
    InterpKernels filters,
    int x0q4,
    int xStepQ4,
    int w,
    int h,
    bool avg) {
  var s = srcOff - (subpelTaps ~/ 2 - 1);
  var d = dstOff;
  for (var y = 0; y < h; y++) {
    var xq4 = x0q4;
    for (var x = 0; x < w; x++) {
      final p = s + (xq4 >> subpelBits);
      final f = filters[xq4 & subpelMask];
      final sum = src[p] * f[0] +
          src[p + 1] * f[1] +
          src[p + 2] * f[2] +
          src[p + 3] * f[3] +
          src[p + 4] * f[4] +
          src[p + 5] * f[5] +
          src[p + 6] * f[6] +
          src[p + 7] * f[7];
      final v = _clip((sum + 64) >> filterBits);
      dst[d + x] = avg ? (dst[d + x] + v + 1) >> 1 : v;
      xq4 += xStepQ4;
    }
    s += srcStride;
    d += dstStride;
  }
}

/// convolve_vert / convolve_avg_vert.
void _vert(
    Uint8List src,
    int srcOff,
    int srcStride,
    Uint8List dst,
    int dstOff,
    int dstStride,
    InterpKernels filters,
    int y0q4,
    int yStepQ4,
    int w,
    int h,
    bool avg) {
  final s0 = srcOff - srcStride * (subpelTaps ~/ 2 - 1);
  final st = srcStride;
  for (var x = 0; x < w; x++) {
    var yq4 = y0q4;
    var d = dstOff + x;
    for (var y = 0; y < h; y++) {
      final p = s0 + x + (yq4 >> subpelBits) * st;
      final f = filters[yq4 & subpelMask];
      final sum = src[p] * f[0] +
          src[p + st] * f[1] +
          src[p + 2 * st] * f[2] +
          src[p + 3 * st] * f[3] +
          src[p + 4 * st] * f[4] +
          src[p + 5 * st] * f[5] +
          src[p + 6 * st] * f[6] +
          src[p + 7 * st] * f[7];
      final v = _clip((sum + 64) >> filterBits);
      dst[d] = avg ? (dst[d] + v + 1) >> 1 : v;
      yq4 += yStepQ4;
      d += dstStride;
    }
  }
}

/// vpx_convolve8_horiz_c.
void vpxConvolve8Horiz(
        Uint8List src,
        int srcOff,
        int srcStride,
        Uint8List dst,
        int dstOff,
        int dstStride,
        InterpKernels filter,
        int x0q4,
        int xStepQ4,
        int y0q4,
        int yStepQ4,
        int w,
        int h) =>
    _horiz(src, srcOff, srcStride, dst, dstOff, dstStride, filter, x0q4,
        xStepQ4, w, h, false);

/// vpx_convolve8_avg_horiz_c.
void vpxConvolve8AvgHoriz(
        Uint8List src,
        int srcOff,
        int srcStride,
        Uint8List dst,
        int dstOff,
        int dstStride,
        InterpKernels filter,
        int x0q4,
        int xStepQ4,
        int y0q4,
        int yStepQ4,
        int w,
        int h) =>
    _horiz(src, srcOff, srcStride, dst, dstOff, dstStride, filter, x0q4,
        xStepQ4, w, h, true);

/// vpx_convolve8_vert_c.
void vpxConvolve8Vert(
        Uint8List src,
        int srcOff,
        int srcStride,
        Uint8List dst,
        int dstOff,
        int dstStride,
        InterpKernels filter,
        int x0q4,
        int xStepQ4,
        int y0q4,
        int yStepQ4,
        int w,
        int h) =>
    _vert(src, srcOff, srcStride, dst, dstOff, dstStride, filter, y0q4, yStepQ4,
        w, h, false);

/// vpx_convolve8_avg_vert_c.
void vpxConvolve8AvgVert(
        Uint8List src,
        int srcOff,
        int srcStride,
        Uint8List dst,
        int dstOff,
        int dstStride,
        InterpKernels filter,
        int x0q4,
        int xStepQ4,
        int y0q4,
        int yStepQ4,
        int w,
        int h) =>
    _vert(src, srcOff, srcStride, dst, dstOff, dstStride, filter, y0q4, yStepQ4,
        w, h, true);

/// vpx_convolve8_c: horizontal pass into a 64-wide temp of
/// `(((h - 1) * yStepQ4 + y0q4) >> 4) + 8` rows starting 3 rows above the
/// block, then a vertical pass from the temp into [dst].
///
/// Requires w <= 64, h <= 64, xStepQ4 <= 64 and
/// (yStepQ4 <= 32 || (yStepQ4 <= 64 && h <= 32)), as asserted in C.
void vpxConvolve8(
    Uint8List src,
    int srcOff,
    int srcStride,
    Uint8List dst,
    int dstOff,
    int dstStride,
    InterpKernels filter,
    int x0q4,
    int xStepQ4,
    int y0q4,
    int yStepQ4,
    int w,
    int h) {
  assert(w <= 64);
  assert(h <= 64);
  assert(yStepQ4 <= 32 || (yStepQ4 <= 64 && h <= 32));
  assert(xStepQ4 <= 64);
  final intermediateHeight =
      (((h - 1) * yStepQ4 + y0q4) >> subpelBits) + subpelTaps;
  _horiz(src, srcOff - srcStride * (subpelTaps ~/ 2 - 1), srcStride, _temp, 0,
      64, filter, x0q4, xStepQ4, w, intermediateHeight, false);
  _vert(_temp, 64 * (subpelTaps ~/ 2 - 1), 64, dst, dstOff, dstStride, filter,
      y0q4, yStepQ4, w, h, false);
}

/// vpx_convolve8_avg_c: [vpxConvolve8] into a 64x64 temp, then
/// [vpxConvolveAvg] into [dst].
void vpxConvolve8Avg(
    Uint8List src,
    int srcOff,
    int srcStride,
    Uint8List dst,
    int dstOff,
    int dstStride,
    InterpKernels filter,
    int x0q4,
    int xStepQ4,
    int y0q4,
    int yStepQ4,
    int w,
    int h) {
  assert(w <= 64);
  assert(h <= 64);
  vpxConvolve8(src, srcOff, srcStride, _temp2, 0, 64, filter, x0q4, xStepQ4,
      y0q4, yStepQ4, w, h);
  vpxConvolveAvg(
      _temp2, 0, 64, dst, dstOff, dstStride, filter, 0, 0, 0, 0, w, h);
}

/// vpx_convolve_copy_c (filter and positions are ignored).
void vpxConvolveCopy(
    Uint8List src,
    int srcOff,
    int srcStride,
    Uint8List dst,
    int dstOff,
    int dstStride,
    InterpKernels? filter,
    int x0q4,
    int xStepQ4,
    int y0q4,
    int yStepQ4,
    int w,
    int h) {
  var s = srcOff, d = dstOff;
  for (var r = h; r > 0; r--) {
    dst.setRange(d, d + w, src, s);
    s += srcStride;
    d += dstStride;
  }
}

/// vpx_convolve_avg_c (filter and positions are ignored).
void vpxConvolveAvg(
    Uint8List src,
    int srcOff,
    int srcStride,
    Uint8List dst,
    int dstOff,
    int dstStride,
    InterpKernels? filter,
    int x0q4,
    int xStepQ4,
    int y0q4,
    int yStepQ4,
    int w,
    int h) {
  var s = srcOff, d = dstOff;
  for (var y = 0; y < h; y++) {
    for (var x = 0; x < w; x++) {
      dst[d + x] = (dst[d + x] + src[s + x] + 1) >> 1;
    }
    s += srcStride;
    d += dstStride;
  }
}

/// vpx_scaled_horiz_c (= vpx_convolve8_horiz_c).
void vpxScaledHoriz(
        Uint8List src,
        int srcOff,
        int srcStride,
        Uint8List dst,
        int dstOff,
        int dstStride,
        InterpKernels filter,
        int x0q4,
        int xStepQ4,
        int y0q4,
        int yStepQ4,
        int w,
        int h) =>
    vpxConvolve8Horiz(src, srcOff, srcStride, dst, dstOff, dstStride, filter,
        x0q4, xStepQ4, y0q4, yStepQ4, w, h);

/// vpx_scaled_vert_c (= vpx_convolve8_vert_c).
void vpxScaledVert(
        Uint8List src,
        int srcOff,
        int srcStride,
        Uint8List dst,
        int dstOff,
        int dstStride,
        InterpKernels filter,
        int x0q4,
        int xStepQ4,
        int y0q4,
        int yStepQ4,
        int w,
        int h) =>
    vpxConvolve8Vert(src, srcOff, srcStride, dst, dstOff, dstStride, filter,
        x0q4, xStepQ4, y0q4, yStepQ4, w, h);

/// vpx_scaled_2d_c (= vpx_convolve8_c).
void vpxScaled2d(
        Uint8List src,
        int srcOff,
        int srcStride,
        Uint8List dst,
        int dstOff,
        int dstStride,
        InterpKernels filter,
        int x0q4,
        int xStepQ4,
        int y0q4,
        int yStepQ4,
        int w,
        int h) =>
    vpxConvolve8(src, srcOff, srcStride, dst, dstOff, dstStride, filter, x0q4,
        xStepQ4, y0q4, yStepQ4, w, h);

/// vpx_scaled_avg_horiz_c (= vpx_convolve8_avg_horiz_c).
void vpxScaledAvgHoriz(
        Uint8List src,
        int srcOff,
        int srcStride,
        Uint8List dst,
        int dstOff,
        int dstStride,
        InterpKernels filter,
        int x0q4,
        int xStepQ4,
        int y0q4,
        int yStepQ4,
        int w,
        int h) =>
    vpxConvolve8AvgHoriz(src, srcOff, srcStride, dst, dstOff, dstStride, filter,
        x0q4, xStepQ4, y0q4, yStepQ4, w, h);

/// vpx_scaled_avg_vert_c (= vpx_convolve8_avg_vert_c).
void vpxScaledAvgVert(
        Uint8List src,
        int srcOff,
        int srcStride,
        Uint8List dst,
        int dstOff,
        int dstStride,
        InterpKernels filter,
        int x0q4,
        int xStepQ4,
        int y0q4,
        int yStepQ4,
        int w,
        int h) =>
    vpxConvolve8AvgVert(src, srcOff, srcStride, dst, dstOff, dstStride, filter,
        x0q4, xStepQ4, y0q4, yStepQ4, w, h);

/// vpx_scaled_avg_2d_c (= vpx_convolve8_avg_c).
void vpxScaledAvg2d(
        Uint8List src,
        int srcOff,
        int srcStride,
        Uint8List dst,
        int dstOff,
        int dstStride,
        InterpKernels filter,
        int x0q4,
        int xStepQ4,
        int y0q4,
        int yStepQ4,
        int w,
        int h) =>
    vpxConvolve8Avg(src, srcOff, srcStride, dst, dstOff, dstStride, filter,
        x0q4, xStepQ4, y0q4, yStepQ4, w, h);
