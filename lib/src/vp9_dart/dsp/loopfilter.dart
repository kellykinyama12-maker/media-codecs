// Port of the 8-bit VP9 loop filter kernels in libvpx 1.16.0
// vpx_dsp/loopfilter.c (generic C versions), bit-exact.
//
// Masks are int8 values 0 (false) or -1 (true) as in C, combined with `&`.
// Every function filters across one edge at s[off]: the "p" pixels sit at
// negative offsets (rows above for horizontal edges, columns to the left for
// vertical edges) and the "q" pixels at offsets >= 0.

import 'dart:typed_data';

/// `signed_char_clamp`: clamps to the int8 range.
int _sclamp(int t) => t < -128 ? -128 : (t > 127 ? 127 : t);

int _abs(int v) => v < 0 ? -v : v;

/// `filter_mask`: -1 if the edge should be filtered, else 0.
int _filterMask(int limit, int blimit, int p3, int p2, int p1, int p0, int q0,
    int q1, int q2, int q3) {
  if (_abs(p3 - p2) > limit ||
      _abs(p2 - p1) > limit ||
      _abs(p1 - p0) > limit ||
      _abs(q1 - q0) > limit ||
      _abs(q2 - q1) > limit ||
      _abs(q3 - q2) > limit ||
      _abs(p0 - q0) * 2 + _abs(p1 - q1) ~/ 2 > blimit) {
    return 0;
  }
  return -1;
}

/// `flat_mask4` with thresh 1 (the only value libvpx uses for 8-bit).
int _flatMask4(int p3, int p2, int p1, int p0, int q0, int q1, int q2, int q3) {
  if (_abs(p1 - p0) > 1 ||
      _abs(q1 - q0) > 1 ||
      _abs(p2 - p0) > 1 ||
      _abs(q2 - q0) > 1 ||
      _abs(p3 - p0) > 1 ||
      _abs(q3 - q0) > 1) {
    return 0;
  }
  return -1;
}

/// `flat_mask5` with thresh 1: the outer pixels p7..p4 / q4..q7 against p0
/// and q0 (C passes them as p4, p3, p2, p1 and q1, q2, q3, q4).
int _flatMask5(int p7, int p6, int p5, int p4, int p0, int q0, int q4, int q5,
    int q6, int q7) {
  if (_abs(p6 - p0) > 1 ||
      _abs(q6 - q0) > 1 ||
      _abs(p5 - p0) > 1 ||
      _abs(q5 - q0) > 1 ||
      _abs(p4 - p0) > 1 ||
      _abs(q4 - q0) > 1 ||
      _abs(p7 - p0) > 1 ||
      _abs(q7 - q0) > 1) {
    return 0;
  }
  return -1;
}

/// `filter4`: [mask] is 0 or -1; pixels p1, p0, q0, q1 at s[i - 2*step],
/// s[i - step], s[i], s[i + step].
void _filter4(int mask, int thresh, Uint8List s, int i, int step) {
  final p1 = s[i - 2 * step], p0 = s[i - step];
  final q0 = s[i], q1 = s[i + step];
  final ps1 = p1 - 128, ps0 = p0 - 128, qs0 = q0 - 128, qs1 = q1 - 128;
  // hev_mask
  final hev = (_abs(p1 - p0) > thresh || _abs(q1 - q0) > thresh) ? -1 : 0;

  var filter = _sclamp(ps1 - qs1) & hev;
  filter = _sclamp(filter + 3 * (qs0 - ps0)) & mask;

  final filter1 = _sclamp(filter + 4) >> 3;
  final filter2 = _sclamp(filter + 3) >> 3;

  s[i] = _sclamp(qs0 - filter1) + 128;
  s[i - step] = _sclamp(ps0 + filter2) + 128;

  filter = ((filter1 + 1) >> 1) & ~hev;

  s[i + step] = _sclamp(qs1 - filter) + 128;
  s[i - 2 * step] = _sclamp(ps1 + filter) + 128;
}

/// `filter8` (the flat branch); the caller already read p3..q3.
void _filter8Flat(Uint8List s, int i, int step, int p3, int p2, int p1, int p0,
    int q0, int q1, int q2, int q3) {
  s[i - 3 * step] = (p3 + p3 + p3 + 2 * p2 + p1 + p0 + q0 + 4) >> 3;
  s[i - 2 * step] = (p3 + p3 + p2 + 2 * p1 + p0 + q0 + q1 + 4) >> 3;
  s[i - step] = (p3 + p2 + p1 + 2 * p0 + q0 + q1 + q2 + 4) >> 3;
  s[i] = (p2 + p1 + p0 + 2 * q0 + q1 + q2 + q3 + 4) >> 3;
  s[i + step] = (p1 + p0 + q0 + 2 * q1 + q2 + q3 + q3 + 4) >> 3;
  s[i + 2 * step] = (p0 + q0 + q1 + 2 * q2 + q3 + q3 + q3 + 4) >> 3;
}

/// Shared body of `vpx_lpf_{horizontal,vertical}_4_c`: [count] positions,
/// starting at [off] and advancing by [adv], filtering across [step].
void _lpf4(Uint8List s, int off, int step, int adv, int count, int blimit,
    int limit, int thresh) {
  for (var n = 0, i = off; n < count; n++, i += adv) {
    final mask = _filterMask(
        limit,
        blimit,
        s[i - 4 * step],
        s[i - 3 * step],
        s[i - 2 * step],
        s[i - step],
        s[i],
        s[i + step],
        s[i + 2 * step],
        s[i + 3 * step]);
    _filter4(mask, thresh, s, i, step);
  }
}

/// Shared body of `vpx_lpf_{horizontal,vertical}_8_c`.
void _lpf8(Uint8List s, int off, int step, int adv, int count, int blimit,
    int limit, int thresh) {
  for (var n = 0, i = off; n < count; n++, i += adv) {
    final p3 = s[i - 4 * step], p2 = s[i - 3 * step];
    final p1 = s[i - 2 * step], p0 = s[i - step];
    final q0 = s[i], q1 = s[i + step];
    final q2 = s[i + 2 * step], q3 = s[i + 3 * step];
    final mask = _filterMask(limit, blimit, p3, p2, p1, p0, q0, q1, q2, q3);
    // filter8: `if (flat && mask)`.
    if (mask != 0 && _flatMask4(p3, p2, p1, p0, q0, q1, q2, q3) != 0) {
      _filter8Flat(s, i, step, p3, p2, p1, p0, q0, q1, q2, q3);
    } else {
      _filter4(mask, thresh, s, i, step);
    }
  }
}

/// `mb_lpf_horizontal_edge_w` / `mb_lpf_vertical_edge_w`.
void _lpf16(Uint8List s, int off, int step, int adv, int count, int blimit,
    int limit, int thresh) {
  for (var n = 0, i = off; n < count; n++, i += adv) {
    final p3 = s[i - 4 * step], p2 = s[i - 3 * step];
    final p1 = s[i - 2 * step], p0 = s[i - step];
    final q0 = s[i], q1 = s[i + step];
    final q2 = s[i + 2 * step], q3 = s[i + 3 * step];
    final mask = _filterMask(limit, blimit, p3, p2, p1, p0, q0, q1, q2, q3);
    if (mask == 0 || _flatMask4(p3, p2, p1, p0, q0, q1, q2, q3) == 0) {
      // filter16 -> filter8 -> filter4 (also the mask == 0 no-op case).
      _filter4(mask, thresh, s, i, step);
      continue;
    }
    final p7 = s[i - 8 * step], p6 = s[i - 7 * step];
    final p5 = s[i - 6 * step], p4 = s[i - 5 * step];
    final q4 = s[i + 4 * step], q5 = s[i + 5 * step];
    final q6 = s[i + 6 * step], q7 = s[i + 7 * step];
    if (_flatMask5(p7, p6, p5, p4, p0, q0, q4, q5, q6, q7) == 0) {
      _filter8Flat(s, i, step, p3, p2, p1, p0, q0, q1, q2, q3);
      continue;
    }
    // 15-tap filter [1, 1, 1, 1, 1, 1, 1, 2, 1, 1, 1, 1, 1, 1, 1]
    s[i - 7 * step] =
        (p7 * 7 + p6 * 2 + p5 + p4 + p3 + p2 + p1 + p0 + q0 + 8) >> 4;
    s[i - 6 * step] =
        (p7 * 6 + p6 + p5 * 2 + p4 + p3 + p2 + p1 + p0 + q0 + q1 + 8) >> 4;
    s[i - 5 * step] =
        (p7 * 5 + p6 + p5 + p4 * 2 + p3 + p2 + p1 + p0 + q0 + q1 + q2 + 8) >> 4;
    s[i - 4 * step] = (p7 * 4 +
            p6 +
            p5 +
            p4 +
            p3 * 2 +
            p2 +
            p1 +
            p0 +
            q0 +
            q1 +
            q2 +
            q3 +
            8) >>
        4;
    s[i - 3 * step] = (p7 * 3 +
            p6 +
            p5 +
            p4 +
            p3 +
            p2 * 2 +
            p1 +
            p0 +
            q0 +
            q1 +
            q2 +
            q3 +
            q4 +
            8) >>
        4;
    s[i - 2 * step] = (p7 * 2 +
            p6 +
            p5 +
            p4 +
            p3 +
            p2 +
            p1 * 2 +
            p0 +
            q0 +
            q1 +
            q2 +
            q3 +
            q4 +
            q5 +
            8) >>
        4;
    s[i - step] = (p7 +
            p6 +
            p5 +
            p4 +
            p3 +
            p2 +
            p1 +
            p0 * 2 +
            q0 +
            q1 +
            q2 +
            q3 +
            q4 +
            q5 +
            q6 +
            8) >>
        4;
    s[i] = (p6 +
            p5 +
            p4 +
            p3 +
            p2 +
            p1 +
            p0 +
            q0 * 2 +
            q1 +
            q2 +
            q3 +
            q4 +
            q5 +
            q6 +
            q7 +
            8) >>
        4;
    s[i + step] = (p5 +
            p4 +
            p3 +
            p2 +
            p1 +
            p0 +
            q0 +
            q1 * 2 +
            q2 +
            q3 +
            q4 +
            q5 +
            q6 +
            q7 * 2 +
            8) >>
        4;
    s[i + 2 * step] = (p4 +
            p3 +
            p2 +
            p1 +
            p0 +
            q0 +
            q1 +
            q2 * 2 +
            q3 +
            q4 +
            q5 +
            q6 +
            q7 * 3 +
            8) >>
        4;
    s[i + 3 * step] = (p3 +
            p2 +
            p1 +
            p0 +
            q0 +
            q1 +
            q2 +
            q3 * 2 +
            q4 +
            q5 +
            q6 +
            q7 * 4 +
            8) >>
        4;
    s[i + 4 * step] =
        (p2 + p1 + p0 + q0 + q1 + q2 + q3 + q4 * 2 + q5 + q6 + q7 * 5 + 8) >> 4;
    s[i + 5 * step] =
        (p1 + p0 + q0 + q1 + q2 + q3 + q4 + q5 * 2 + q6 + q7 * 6 + 8) >> 4;
    s[i + 6 * step] =
        (p0 + q0 + q1 + q2 + q3 + q4 + q5 + q6 * 2 + q7 * 7 + 8) >> 4;
  }
}

/// Port of `vpx_lpf_horizontal_4_c`: 8 columns across the horizontal edge
/// between rows `off - pitch` and `off`.
void vpxLpfHorizontal4(
        Uint8List s, int off, int pitch, int blimit, int limit, int thresh) =>
    _lpf4(s, off, pitch, 1, 8, blimit, limit, thresh);

/// Port of `vpx_lpf_horizontal_4_dual_c`: two 8-column segments.
void vpxLpfHorizontal4Dual(Uint8List s, int off, int pitch, int blimit0,
    int limit0, int thresh0, int blimit1, int limit1, int thresh1) {
  _lpf4(s, off, pitch, 1, 8, blimit0, limit0, thresh0);
  _lpf4(s, off + 8, pitch, 1, 8, blimit1, limit1, thresh1);
}

/// Port of `vpx_lpf_vertical_4_c`: 8 rows across the vertical edge between
/// columns `off - 1` and `off`.
void vpxLpfVertical4(
        Uint8List s, int off, int pitch, int blimit, int limit, int thresh) =>
    _lpf4(s, off, 1, pitch, 8, blimit, limit, thresh);

/// Port of `vpx_lpf_vertical_4_dual_c`: two 8-row segments.
void vpxLpfVertical4Dual(Uint8List s, int off, int pitch, int blimit0,
    int limit0, int thresh0, int blimit1, int limit1, int thresh1) {
  _lpf4(s, off, 1, pitch, 8, blimit0, limit0, thresh0);
  _lpf4(s, off + 8 * pitch, 1, pitch, 8, blimit1, limit1, thresh1);
}

/// Port of `vpx_lpf_horizontal_8_c`.
void vpxLpfHorizontal8(
        Uint8List s, int off, int pitch, int blimit, int limit, int thresh) =>
    _lpf8(s, off, pitch, 1, 8, blimit, limit, thresh);

/// Port of `vpx_lpf_horizontal_8_dual_c`.
void vpxLpfHorizontal8Dual(Uint8List s, int off, int pitch, int blimit0,
    int limit0, int thresh0, int blimit1, int limit1, int thresh1) {
  _lpf8(s, off, pitch, 1, 8, blimit0, limit0, thresh0);
  _lpf8(s, off + 8, pitch, 1, 8, blimit1, limit1, thresh1);
}

/// Port of `vpx_lpf_vertical_8_c`.
void vpxLpfVertical8(
        Uint8List s, int off, int pitch, int blimit, int limit, int thresh) =>
    _lpf8(s, off, 1, pitch, 8, blimit, limit, thresh);

/// Port of `vpx_lpf_vertical_8_dual_c`.
void vpxLpfVertical8Dual(Uint8List s, int off, int pitch, int blimit0,
    int limit0, int thresh0, int blimit1, int limit1, int thresh1) {
  _lpf8(s, off, 1, pitch, 8, blimit0, limit0, thresh0);
  _lpf8(s, off + 8 * pitch, 1, pitch, 8, blimit1, limit1, thresh1);
}

/// Port of `vpx_lpf_horizontal_16_c` (`mb_lpf_horizontal_edge_w`, count 1):
/// 8 columns, reading 8 rows on each side of the edge.
void vpxLpfHorizontal16(
        Uint8List s, int off, int pitch, int blimit, int limit, int thresh) =>
    _lpf16(s, off, pitch, 1, 8, blimit, limit, thresh);

/// Port of `vpx_lpf_horizontal_16_dual_c` (count 2): 16 columns. Unlike the
/// 4/8 dual variants, libvpx 1.16.0 takes a single blimit/limit/thresh set.
void vpxLpfHorizontal16Dual(
        Uint8List s, int off, int pitch, int blimit, int limit, int thresh) =>
    _lpf16(s, off, pitch, 1, 16, blimit, limit, thresh);

/// Port of `vpx_lpf_vertical_16_c` (`mb_lpf_vertical_edge_w`, count 8).
void vpxLpfVertical16(
        Uint8List s, int off, int pitch, int blimit, int limit, int thresh) =>
    _lpf16(s, off, 1, pitch, 8, blimit, limit, thresh);

/// Port of `vpx_lpf_vertical_16_dual_c` (count 16): single parameter set,
/// as in libvpx 1.16.0.
void vpxLpfVertical16Dual(
        Uint8List s, int off, int pitch, int blimit, int limit, int thresh) =>
    _lpf16(s, off, 1, pitch, 16, blimit, limit, thresh);
