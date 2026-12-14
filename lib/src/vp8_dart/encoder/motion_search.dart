// Naive integer-pel motion search for the Phase 8 high-level encoder.
//
// A full-window SAD search over a small ±N pel window. No sub-pel
// refinement — the returned MV is always integer-pel (a multiple of 8 in
// 1/8-pel units), which writeMv truncates losslessly to quarter-pel on
// the wire. Adequate for our naive encoder; real VP8 encoders use
// diamond/hexagon search plus half/quarter-pel refinement with rate-
// distortion costing.

import 'dart:typed_data';

import '../constants/mode_mv_probs.dart' show defaultMvContext;
import '../inter_pred.dart';
import '../mv.dart';
import '../ref_frame.dart';
import 'mv_cost.dart';

class MotionSearchResult {
  MotionSearchResult({required this.mv, required this.sad});

  /// Motion vector in 1/8-pel units; integer-pel (row/col are even
  /// multiples of 8 from the naive search).
  final Mv mv;

  /// Sum of absolute differences over the 16x16 luma block.
  final int sad;
}

// ---------------------------------------------------------------------------
// Float32x4 SAD and six-tap kernels for the motion search, bit-exact.
//
// Dart SIMD has no byte lanes, so each reference luma plane gets float
// copies, built once and cached per RefFrame (reference frames are immutable
// once handed to the search). Copy k is shifted left by k samples
// (copy[k][i] == y[i + k]), so 16 samples starting at any offset p are four
// aligned vectors of copy p & 3. yStride is a multiple of 16, so the shift is
// the same on every row of a block. Every |a - b| sum is an exact small
// integer in float32, so results are identical to the scalar SAD.
// ---------------------------------------------------------------------------

// int.toDouble() costs ~5 ns per sample in the VM; a table lookup is ~10x
// cheaper.
final Float32List _byteToFloat =
    Float32List.fromList([for (var i = 0; i < 256; i++) i.toDouble()]);

final class _RefMirror {
  WeakReference<RefFrame>? _owner;
  int stride = 0;
  int _len = 0;
  final List<Float32x4List> v = List.filled(4, Float32x4List(0));
  final List<Float32List> _f = List.filled(4, Float32List(0));

  void build(RefFrame ref) {
    _owner = WeakReference(ref);
    stride = ref.yStride;
    final y = ref.y;
    final n = y.length;
    // +16 floats so a 16-sample read at the very end stays in range.
    final len = ((n + 3) & ~3) + 16;
    if (len != _len) {
      _len = len;
      for (var k = 0; k < 4; k++) {
        _f[k] = Float32List(len);
        v[k] = Float32x4List.view(_f[k].buffer);
      }
    }
    final f0 = _f[0];
    final lut = _byteToFloat;
    for (var i = 0; i < n; i++) {
      f0[i] = lut[y[i]];
    }
    for (var k = 1; k < 4; k++) {
      _f[k].setRange(0, len - k, f0, k);
    }
  }
}

// Mirrors are rebuilt per reference frame, which is new every frame, so the
// float buffers are pooled rather than reallocated (6+ MB per frame at
// 640x480). A slot is matched by reference identity; reusing the least
// recently used slot only ever costs a rebuild, never stale data.
final List<_RefMirror> _mirrorPool = List.generate(4, (_) => _RefMirror());
int _mirrorNext = 0;

// A mirror over caller-owned buffers (e.g. shared memory filled by several
// isolates with [fillMirrorRows]); takes precedence for its reference.
final _RefMirror _shared = _RefMirror();

/// Number of floats in each of the four mirror planes of a Y plane of
/// [yLength] bytes.
int mirrorPlaneLength(int yLength) => ((yLength + 3) & ~3) + 16;

/// Fills elements [from, to) of the four mirror [planes] of [y] (each
/// [mirrorPlaneLength] floats; plane k holds y shifted left by k samples).
/// Disjoint ranges may be filled by different isolates.
void fillMirrorRows(Uint8List y, List<Float32List> planes, int from, int to) {
  final n = y.length;
  final lut = _byteToFloat;
  for (var k = 0; k < 4; k++) {
    final f = planes[k];
    final end = to < n - k ? to : n - k;
    for (var i = from; i < end; i++) {
      f[i] = lut[y[i + k]];
    }
    for (var i = end < from ? from : end; i < to; i++) {
      f[i] = 0;
    }
  }
}

/// Makes the motion search use [planes] (filled by [fillMirrorRows]) as the
/// float mirror of [ref], replacing any previous shared mirror. The caller
/// keeps the buffers alive and unchanged while searching against [ref].
void useSharedMirror(RefFrame ref, List<Float32List> planes) {
  final m = _shared
    .._owner = WeakReference(ref)
    ..stride = ref.yStride
    .._len = -1;
  for (var k = 0; k < 4; k++) {
    m._f[k] = planes[k];
    m.v[k] = Float32x4List.view(
        planes[k].buffer, planes[k].offsetInBytes, planes[k].length >> 2);
  }
}

_RefMirror _refMirror(RefFrame ref) {
  if (identical(_shared._owner?.target, ref)) return _shared;
  for (final m in _mirrorPool) {
    if (identical(m._owner?.target, ref)) return m;
  }
  // Prefer a slot whose frame is gone, else round-robin.
  for (final m in _mirrorPool) {
    if (m._owner == null || m._owner!.target == null) {
      return m..build(ref);
    }
  }
  final m = _mirrorPool[_mirrorNext];
  _mirrorNext = (_mirrorNext + 1) % _mirrorPool.length;
  return m..build(ref);
}

// The current 16x16 source MB as floats (16 rows x 4 vectors), shared by
// all searches. Several searches run per MB on the same block, so the
// conversion is cached by (buffer, offset, stride, epoch); the encoder bumps
// the epoch every frame because callers may reuse a buffer with new pixels.
final Float32x4List _srcBlock = Float32x4List(64);
final Float32List _srcBlockF = Float32List.view(_srcBlock.buffer);
Uint8List? _srcKey;
int _srcKeyOff = -1;
int _srcKeyStride = -1;
int _srcKeyEpoch = -1;
int _epoch = 0;

/// Invalidates cached per-frame state. [Vp8Encoder] calls this at the start
/// of every frame; other callers must call it before searching a source
/// buffer whose pixels changed since the last search.
void motionSearchNewFrame() => _epoch++;

Float32x4List _loadSrc(Uint8List srcY, int srcOff, int srcStride) {
  if (identical(srcY, _srcKey) &&
      srcOff == _srcKeyOff &&
      srcStride == _srcKeyStride &&
      _epoch == _srcKeyEpoch) {
    return _srcBlock;
  }
  final dst = _srcBlockF;
  final lut = _byteToFloat;
  for (var r = 0; r < 16; r++) {
    final sRow = srcOff + r * srcStride;
    final d = r * 16;
    for (var c = 0; c < 16; c++) {
      dst[d + c] = lut[srcY[sRow + c]];
    }
  }
  _srcKey = srcY;
  _srcKeyOff = srcOff;
  _srcKeyStride = srcStride;
  _srcKeyEpoch = _epoch;
  return _srcBlock;
}

final class _SimdSad {
  Float32x4List _src = _srcBlock;
  late _RefMirror _ref;

  void begin(Uint8List srcY, int srcOff, int srcStride, RefFrame ref) {
    _ref = _refMirror(ref);
    _src = _loadSrc(srcY, srcOff, srcStride);
  }

  /// SAD at reference sample offset [p]. Once the partial sum reaches
  /// [limit] the (partial, >= limit) value is returned early: callers
  /// compare `sad + rateTerm < bestCost` with `limit = bestCost - rateTerm`,
  /// so such a candidate is rejected either way.
  int sad(int p, int limit) {
    final ref = _ref.v[p & 3];
    final q4 = _ref.stride >> 2;
    final s = _src;
    var q = p >> 2;
    var total = 0.0;
    // Four rows per step in straight-line code (no Float32x4 carried across
    // iterations), then an early-exit check on the running total.
    for (var si = 0; si < 64; si += 16) {
      final v = _rowAbs(s, si, ref, q) +
          _rowAbs(s, si + 4, ref, q + q4) +
          _rowAbs(s, si + 8, ref, q + 2 * q4) +
          _rowAbs(s, si + 12, ref, q + 3 * q4);
      total += v.x + v.y + v.z + v.w;
      if (si != 48 && total >= limit) return total.toInt();
      q += 4 * q4;
    }
    return total.toInt();
  }
}

@pragma('vm:prefer-inline')
Float32x4 _rowAbs(Float32x4List s, int si, Float32x4List r, int q) =>
    (s[si] - r[q]).abs() +
    (s[si + 1] - r[q + 1]).abs() +
    (s[si + 2] - r[q + 2]).abs() +
    (s[si + 3] - r[q + 3]).abs();

final _SimdSad _simd = _SimdSad();

// Sub-pel SAD: six-tap prediction + SAD.
//
// Every 6-tap sum t is an integer with |t| < 2^17, so it is exact in float32.
// libvpx's `(t + 64) >> 7` equals round((t + 0.5) / 128): the fractional part
// is never exactly .5, so the 1.5 * 2^23 add-and-subtract trick (round to
// nearest) gives the same integer. The result is then clamped to 0..255,
// as in libvpx.
//
// The horizontal pass is cached per candidate column MV (3x3 refinement
// steps share columns) over a band of rows around the start MV; candidates
// whose rows fall outside the band use the scalar path.

// Taps pre-scaled by 1/128: every product and partial sum is then a
// multiple of 2^-7 below 2^11, still exact in float32. Adding 1/256 and
// rounding to nearest gives floor(t / 128 + 1/2) == (t + 64) >> 7.
final List<List<Float32x4>> _tapSplats = [
  for (final f in subPelFilters) [for (final t in f) Float32x4.splat(t / 128)],
];
final Float32x4 _bias = Float32x4.splat(1 / 256);
final Float32x4 _magic = Float32x4.splat(12582912.0); // 1.5 * 2^23
final Float32x4 _zero4 = Float32x4.zero();
final Float32x4 _max255 = Float32x4.splat(255);

Float32x4 _round7Clamp(Float32x4 t) =>
    (((t + _bias) + _magic) - _magic).clamp(_zero4, _max255);

final class _SubpelSimd {
  // Band margin in integer pels around the start MV row.
  static const int _m = 1;
  static const int _rows = 16 + 5 + 2 * _m;
  static const int _maxCached = 16;

  Float32x4List _src = _srcBlock;
  final List<int> _hKeys = List.filled(_maxCached, 0);
  // Band rows [_hLo[i], _hHi[i]) of buffer i that have been computed; rows
  // are filled lazily as candidates need them.
  final List<int> _hLo = List.filled(_maxCached + 1, 0);
  final List<int> _hHi = List.filled(_maxCached + 1, 0);
  final List<Float32x4List> _hBufs = List.generate(
    _maxCached + 1,
    (_) => Float32x4List(_rows * 4),
  );
  int _hCount = 0;
  late _RefMirror _ref;

  /// Compute horizontal rows only as candidates need them. The iterated
  /// 3x3 search revisits columns enough that filling the whole band at
  /// once is cheaper; the 5-point step and single-shot SADs are not.
  bool lazyRows = true;
  // Buffer row of band row 0, and the plane offset of the MB's top-left.
  int _bandTop = 0;
  int _mbBase = 0;
  int _mbBufRow = 0;

  void begin(
    Uint8List srcY,
    int srcOff,
    int srcStride,
    RefFrame ref,
    int mbRow,
    int mbCol,
    int r0,
  ) {
    _hCount = 0;
    _ref = _refMirror(ref);
    _src = _loadSrc(srcY, srcOff, srcStride);
    _bufRows = ref.y.length ~/ ref.yStride;
    _mbBufRow = yBorder + mbRow * 16;
    _mbBase = ref.yOrigin + mbRow * 16 * ref.yStride + mbCol * 16;
    recenter(r0);
  }

  int _bufRows = 0;

  /// Moves the cached band to be centred on integer row [r0] (relative to
  /// the MB) and drops the horizontal cache.
  void recenter(int r0) {
    _hCount = 0;
    var top = _mbBufRow + r0 - _m - 2;
    if (top + _rows > _bufRows) top = _bufRows - _rows;
    if (top < 0) top = 0;
    _bandTop = top;
  }

  bool covers(Mv mv) {
    final first = _mbBufRow + (mv.row >> 3) - 2;
    return first >= _bandTop && first + 21 <= _bandTop + _rows;
  }

  /// Horizontal six-tap output for column MV [colMv], with at least band
  /// rows [lo, hi) computed.
  Float32x4List _horizontal(int colMv, int lo, int hi) {
    if (!lazyRows) {
      lo = 0;
      hi = _rows;
    }
    var slot = -1;
    for (var i = 0; i < _hCount; i++) {
      if (_hKeys[i] == colMv) {
        slot = i;
        break;
      }
    }
    if (slot < 0) {
      if (_hCount < _maxCached) {
        _hKeys[_hCount] = colMv;
        slot = _hCount++;
      } else {
        slot = _maxCached;
      }
      _hLo[slot] = lo;
      _hHi[slot] = lo;
    }
    final out = _hBufs[slot];
    final cLo = _hLo[slot], cHi = _hHi[slot];
    if (cLo == cHi) {
      _hFill(out, colMv, lo, hi);
      _hLo[slot] = lo;
      _hHi[slot] = hi;
    } else {
      if (lo < cLo) {
        _hFill(out, colMv, lo, cLo);
        _hLo[slot] = lo;
      }
      if (hi > cHi) {
        _hFill(out, colMv, cHi, hi);
        _hHi[slot] = hi;
      }
    }
    return out;
  }

  void _hFill(Float32x4List out, int colMv, int rLo, int rHi) {
    final stride = _ref.stride;
    final q4 = stride >> 2;
    final sub = colMv & 7;
    // Plane offset of band row rLo, output column 0.
    final o0 = _mbBase + (_bandTop + rLo - _mbBufRow) * stride + (colMv >> 3);
    final v = _ref.v;
    if (sub == 0) {
      final w = v[o0 & 3];
      var q = o0 >> 2;
      for (var r = rLo; r < rHi; r++) {
        final o = r * 4;
        out[o] = w[q];
        out[o + 1] = w[q + 1];
        out[o + 2] = w[q + 2];
        out[o + 3] = w[q + 3];
        q += q4;
      }
      return;
    }
    final f = _tapSplats[sub];
    final f0 = f[0], f1 = f[1], f2 = f[2], f3 = f[3], f4 = f[4], f5 = f[5];
    final b0 = o0 - 2, b1 = o0 - 1, b2 = o0;
    final b3 = o0 + 1, b4 = o0 + 2, b5 = o0 + 3;
    final w0 = v[b0 & 3], w1 = v[b1 & 3], w2 = v[b2 & 3];
    final w3 = v[b3 & 3], w4 = v[b4 & 3], w5 = v[b5 & 3];
    var q0 = b0 >> 2, q1 = b1 >> 2, q2 = b2 >> 2;
    var q3 = b3 >> 2, q4b = b4 >> 2, q5 = b5 >> 2;
    // Odd positions have zero outer taps; skipping them is exact.
    if ((sub & 1) == 0) {
      for (var r = rLo; r < rHi; r++) {
        final o = r * 4;
        out[o] = _round7Clamp(w0[q0] * f0 +
            w1[q1] * f1 +
            w2[q2] * f2 +
            w3[q3] * f3 +
            w4[q4b] * f4 +
            w5[q5] * f5);
        out[o + 1] = _round7Clamp(w0[q0 + 1] * f0 +
            w1[q1 + 1] * f1 +
            w2[q2 + 1] * f2 +
            w3[q3 + 1] * f3 +
            w4[q4b + 1] * f4 +
            w5[q5 + 1] * f5);
        out[o + 2] = _round7Clamp(w0[q0 + 2] * f0 +
            w1[q1 + 2] * f1 +
            w2[q2 + 2] * f2 +
            w3[q3 + 2] * f3 +
            w4[q4b + 2] * f4 +
            w5[q5 + 2] * f5);
        out[o + 3] = _round7Clamp(w0[q0 + 3] * f0 +
            w1[q1 + 3] * f1 +
            w2[q2 + 3] * f2 +
            w3[q3 + 3] * f3 +
            w4[q4b + 3] * f4 +
            w5[q5 + 3] * f5);
        q0 += q4;
        q1 += q4;
        q2 += q4;
        q3 += q4;
        q4b += q4;
        q5 += q4;
      }
    } else {
      for (var r = rLo; r < rHi; r++) {
        final o = r * 4;
        out[o] = _round7Clamp(
            w1[q1] * f1 + w2[q2] * f2 + w3[q3] * f3 + w4[q4b] * f4);
        out[o + 1] = _round7Clamp(w1[q1 + 1] * f1 +
            w2[q2 + 1] * f2 +
            w3[q3 + 1] * f3 +
            w4[q4b + 1] * f4);
        out[o + 2] = _round7Clamp(w1[q1 + 2] * f1 +
            w2[q2 + 2] * f2 +
            w3[q3 + 2] * f3 +
            w4[q4b + 2] * f4);
        out[o + 3] = _round7Clamp(w1[q1 + 3] * f1 +
            w2[q2 + 3] * f2 +
            w3[q3 + 3] * f3 +
            w4[q4b + 3] * f4);
        q1 += q4;
        q2 += q4;
        q3 += q4;
        q4b += q4;
      }
    }
  }

  /// SAD of the sixtap prediction at [mv] (must satisfy [covers]); early
  /// exit semantics as [_SimdSad.sad].
  int sad(Mv mv, int limit) {
    final sub = mv.row & 7;
    // Band row of output row 0.
    final hr0 = _mbBufRow + (mv.row >> 3) - _bandTop;
    final h = sub == 0
        ? _horizontal(mv.col, hr0, hr0 + 16)
        : _horizontal(mv.col, hr0 - 2, hr0 + 19);
    final s = _src;
    var total = 0.0;
    if (sub == 0) {
      var p = hr0 * 4;
      for (var si = 0; si < 64; si += 16) {
        final v = _rowAbs(s, si, h, p) +
            _rowAbs(s, si + 4, h, p + 4) +
            _rowAbs(s, si + 8, h, p + 8) +
            _rowAbs(s, si + 12, h, p + 12);
        total += v.x + v.y + v.z + v.w;
        if (si != 48 && total >= limit) return total.toInt();
        p += 16;
      }
      return total.toInt();
    }
    final f = _tapSplats[sub];
    final f0 = f[0], f1 = f[1], f2 = f[2], f3 = f[3], f4 = f[4], f5 = f[5];
    var p = (hr0 - 2) * 4;
    var acc = Float32x4.zero();
    // The four vectors of a row are written out: the VM does not unroll the
    // lane loop, and doing it by hand halves the kernel time.
    if ((sub & 1) == 0) {
      for (var r = 0; r < 16; r++) {
        final si = r * 4;
        final t0 = h[p] * f0 +
            h[p + 4] * f1 +
            h[p + 8] * f2 +
            h[p + 12] * f3 +
            h[p + 16] * f4 +
            h[p + 20] * f5;
        final t1 = h[p + 1] * f0 +
            h[p + 5] * f1 +
            h[p + 9] * f2 +
            h[p + 13] * f3 +
            h[p + 17] * f4 +
            h[p + 21] * f5;
        final t2 = h[p + 2] * f0 +
            h[p + 6] * f1 +
            h[p + 10] * f2 +
            h[p + 14] * f3 +
            h[p + 18] * f4 +
            h[p + 22] * f5;
        final t3 = h[p + 3] * f0 +
            h[p + 7] * f1 +
            h[p + 11] * f2 +
            h[p + 15] * f3 +
            h[p + 19] * f4 +
            h[p + 23] * f5;
        acc += (s[si] - _round7Clamp(t0)).abs() +
            (s[si + 1] - _round7Clamp(t1)).abs() +
            (s[si + 2] - _round7Clamp(t2)).abs() +
            (s[si + 3] - _round7Clamp(t3)).abs();
        p += 4;
        if ((r & 3) == 3 && r != 15) {
          final part = (acc.x + acc.y + acc.z + acc.w).toInt();
          if (part >= limit) return part;
        }
      }
    } else {
      p += 4;
      for (var r = 0; r < 16; r++) {
        final si = r * 4;
        final t0 = h[p] * f1 + h[p + 4] * f2 + h[p + 8] * f3 + h[p + 12] * f4;
        final t1 =
            h[p + 1] * f1 + h[p + 5] * f2 + h[p + 9] * f3 + h[p + 13] * f4;
        final t2 =
            h[p + 2] * f1 + h[p + 6] * f2 + h[p + 10] * f3 + h[p + 14] * f4;
        final t3 =
            h[p + 3] * f1 + h[p + 7] * f2 + h[p + 11] * f3 + h[p + 15] * f4;
        acc += (s[si] - _round7Clamp(t0)).abs() +
            (s[si + 1] - _round7Clamp(t1)).abs() +
            (s[si + 2] - _round7Clamp(t2)).abs() +
            (s[si + 3] - _round7Clamp(t3)).abs();
        p += 4;
        if ((r & 3) == 3 && r != 15) {
          final part = (acc.x + acc.y + acc.z + acc.w).toInt();
          if (part >= limit) return part;
        }
      }
    }
    return (acc.x + acc.y + acc.z + acc.w).toInt();
  }
}

final _SubpelSimd _subpel = _SubpelSimd();

const int _noLimit = 0x7fffffff;

int _rateTerm(int dy, int dx, int sadPerBit, int mvRateBias) {
  if (sadPerBit > 0) {
    final mvBits = mvBitCost(Mv(dy << 3, dx << 3), defaultMvContext);
    return (sadPerBit * mvBits) >> 8;
  }
  if (mvRateBias != 0) return mvRateBias * (dy.abs() + dx.abs());
  return 0;
}

/// Brute-force integer-pel SAD search in a ±[searchRange] pel window
/// around (0,0). Returns the best MV in 1/8-pel units and its SAD.
///
/// Two candidate-cost modes:
///   * [sadPerBit] > 0: Lagrangian rate-distortion, the libvpx mode.
///     `cost = SAD + ((sadPerBit * mvBitCost(mv, defaultMvContext)) >> 8)`.
///     This is the foundation for proper RD mode decisions; pass
///     `RdConsts.sadPerBit16` here. When this mode is active [mvRateBias]
///     is ignored.
///   * [sadPerBit] == 0 (default): legacy hand-tuned bias mode.
///     `cost = SAD + mvRateBias * (|dy| + |dx|)` (dy/dx in pel units),
///     preserving bit-exact behaviour for callers that don't opt in.
///
/// The returned [MotionSearchResult.sad] is always the un-biased SAD so
/// downstream mode decisions are unaffected by the cost term.
MotionSearchResult naiveIntegerMotionSearch({
  required Uint8List srcY,
  required int srcYStride,
  required RefFrame ref,
  required int mbRow,
  required int mbCol,
  int searchRange = 4,
  int mvRateBias = 0,
  int sadPerBit = 0,
}) {
  final srcOff = mbRow * 16 * srcYStride + mbCol * 16;
  final refStride = ref.yStride;
  final refBaseOff = ref.yOrigin + mbRow * 16 * refStride + mbCol * 16;
  final simd = _simd..begin(srcY, srcOff, srcYStride, ref);

  var bestDx = 0;
  var bestDy = 0;
  var bestSad = simd.sad(refBaseOff, _noLimit);
  var bestCost = bestSad;

  for (var dy = -searchRange; dy <= searchRange; dy++) {
    for (var dx = -searchRange; dx <= searchRange; dx++) {
      if (dy == 0 && dx == 0) continue;
      final term = _rateTerm(dy, dx, sadPerBit, mvRateBias);
      final sad = simd.sad(refBaseOff + dy * refStride + dx, bestCost - term);
      final cost = sad + term;
      if (cost < bestCost) {
        bestCost = cost;
        bestSad = sad;
        bestDy = dy;
        bestDx = dx;
      }
    }
  }
  return MotionSearchResult(mv: Mv(bestDy * 8, bestDx * 8), sad: bestSad);
}

/// Convenience: SAD of a 16x16 luma block at MB (mbRow, mbCol) between
/// `srcY` and `ref` at integer offset (dy, dx) pels. Used by callers
/// that want to compare the zero-MV cost against a search result.
int sad16x16At({
  required Uint8List srcY,
  required int srcYStride,
  required RefFrame ref,
  required int mbRow,
  required int mbCol,
  int dy = 0,
  int dx = 0,
}) {
  final srcOff = mbRow * 16 * srcYStride + mbCol * 16;
  final refStride = ref.yStride;
  final refOff =
      ref.yOrigin + (mbRow * 16 + dy) * refStride + (mbCol * 16 + dx);
  return (_simd..begin(srcY, srcOff, srcYStride, ref)).sad(refOff, _noLimit);
}

// SAD between a 16x16 source MB and a 16x16 prediction buffer. Returns a
// partial sum (>= [limit]) as soon as the candidate can no longer win.
int _sad16x16Pred(
  Uint8List src,
  int srcOff,
  int srcStride,
  Uint8List pred, [
  int predOff = 0,
  int predStride = 16,
  int limit = _noLimit,
]) {
  var s = 0;
  for (var r = 0; r < 16; r++) {
    final sRow = srcOff + r * srcStride;
    final pRow = predOff + r * predStride;
    for (var c = 0; c < 16; c++) {
      final d = src[sRow + c] - pred[pRow + c];
      s += d < 0 ? -d : d;
    }
    if ((r & 3) == 3 && s >= limit) return s;
  }
  return s;
}

// Clamp a candidate 1/8-pel MV so the sixtap access region stays inside
// the bordered reference. Mirrors the clamp in `recon.dart` (interPredictY).
Mv _clampSubpelMv(Mv mv, RefFrame ref, int mbRow, int mbCol) {
  var intRow = mv.row >> 3;
  var intCol = mv.col >> 3;
  final subRow = mv.row & 7;
  final subCol = mv.col & 7;
  final bufRows = ref.y.length ~/ ref.yStride;
  final rowBase = yBorder + mbRow * 16;
  final colBase = yBorder + mbCol * 16;
  final loRow = -(rowBase - 2);
  final hiRow = bufRows - 1 - 18 - rowBase;
  final loCol = -(colBase - 2);
  final hiCol = ref.yStride - 1 - 18 - colBase;
  if (intRow < loRow) intRow = loRow;
  if (intRow > hiRow) intRow = hiRow;
  if (intCol < loCol) intCol = loCol;
  if (intCol > hiCol) intCol = hiCol;
  return Mv(intRow * 8 + subRow, intCol * 8 + subCol);
}

int _sadAtSubpel({
  required Uint8List srcY,
  required int srcOff,
  required int srcStride,
  required RefFrame ref,
  required int mbRow,
  required int mbCol,
  required Mv mv,
  required Uint8List predBuf,
  int limit = _noLimit,
}) {
  final intRow = mv.row >> 3;
  final intCol = mv.col >> 3;
  final subRow = mv.row & 7;
  final subCol = mv.col & 7;
  final refOff =
      ref.yOrigin + (mbRow * 16 + intRow) * ref.yStride + (mbCol * 16 + intCol);
  if (subRow == 0 && subCol == 0) {
    // Full-pel: the sixtap output would be an exact copy of the reference.
    return _sad16x16Pred(
      srcY,
      srcOff,
      srcStride,
      ref.y,
      refOff,
      ref.yStride,
      limit,
    );
  }
  sixtapPredict16x16(
    ref.y,
    refOff,
    ref.yStride,
    subCol,
    subRow,
    predBuf,
    0,
    16,
  );
  return _sad16x16Pred(srcY, srcOff, srcStride, predBuf, 0, 16, limit);
}

// Memo for [subPelRefineSearch]: even 1/8-pel offsets within ?3 pels.
const int _memoReach = 24;
const int _memoSide = _memoReach + 1;
final Int32List _memoStamps = Int32List(_memoSide * _memoSide);
final Int32List _memoSads = Int32List(_memoSide * _memoSide);
final Uint8List _memoComplete = Uint8List(_memoSide * _memoSide);
int _memoStamp = 0;

/// Sub-pel refine around an integer-pel result. Performs a half-pel
/// (±4 in 1/8-pel) then quarter-pel (±2 in 1/8-pel) diamond search, each
/// using the sixtap predictor to build the candidate block. Returned MV
/// always has even row/col (quarter-pel aligned) so it round-trips
/// exactly through `writeMv`.
///
/// When [sadPerBit] > 0, each candidate is scored by
/// `SAD + ((sadPerBit * mvBitCost(cand, defaultMvContext)) >> 8)` where
/// `cand` is the full sub-pel MV in 1/8-pel units. The MV-cost term is
/// applied to the seed [integerMv] as well so half/quarter-pel
/// refinements compete apples-to-apples against the integer-only result
/// — i.e. a sub-pel offset is only chosen when its SAD improvement
/// outweighs its added MV bits.
MotionSearchResult subPelRefineSearch({
  required Uint8List srcY,
  required int srcYStride,
  required RefFrame ref,
  required int mbRow,
  required int mbCol,
  required Mv integerMv,
  int sadPerBit = 0,
  bool fast = false,
}) {
  final srcOff = mbRow * 16 * srcYStride + mbCol * 16;
  final predBuf = Uint8List(256);

  var bestMv = _clampSubpelMv(integerMv, ref, mbRow, mbCol);
  final simd = _subpel
    ..lazyRows = fast
    ..begin(
      srcY,
      srcOff,
      srcYStride,
      ref,
      mbRow,
      mbCol,
      bestMv.row >> 3,
    );
  // 3x3 steps revisit positions, so SADs are memoised by offset from the
  // start.
  final startRow = bestMv.row, startCol = bestMv.col;
  final stamp = ++_memoStamp;
  int sadOf(Mv mv, int limit) {
    final dr = mv.row - startRow, dc = mv.col - startCol;
    var slot = -1;
    if (dr >= -_memoReach &&
        dr <= _memoReach &&
        dc >= -_memoReach &&
        dc <= _memoReach &&
        (dr | dc) & 1 == 0) {
      slot = ((dr + _memoReach) >> 1) * _memoSide + ((dc + _memoReach) >> 1);
      if (_memoStamps[slot] == stamp) {
        final v = _memoSads[slot];
        // A complete SAD is always reusable; an early-exit value (>= the
        // limit it was computed with) still rejects when it is >= [limit].
        if (_memoComplete[slot] != 0 || v >= limit) return v;
      }
    }
    if (!simd.covers(mv)) simd.recenter(mv.row >> 3);
    final sad = simd.covers(mv)
        ? simd.sad(mv, limit)
        : _sadAtSubpel(
            srcY: srcY,
            srcOff: srcOff,
            srcStride: srcYStride,
            ref: ref,
            mbRow: mbRow,
            mbCol: mbCol,
            mv: mv,
            predBuf: predBuf,
            limit: limit,
          );
    if (slot >= 0) {
      _memoStamps[slot] = stamp;
      _memoSads[slot] = sad;
      _memoComplete[slot] = sad < limit ? 1 : 0;
    }
    return sad;
  }

  var bestSad = sadOf(bestMv, _noLimit);
  var bestCost = sadPerBit > 0
      ? bestSad + ((sadPerBit * mvBitCost(bestMv, defaultMvContext)) >> 8)
      : bestSad;

  // 8-neighbour diamond at given step (in 1/8-pel units).
  void searchStep(int step) {
    while (true) {
      Mv? improved;
      var improvedSad = bestSad;
      var improvedCost = bestCost;
      for (var dr = -step; dr <= step; dr += step) {
        for (var dc = -step; dc <= step; dc += step) {
          if (dr == 0 && dc == 0) continue;
          final cand = _clampSubpelMv(
            Mv(bestMv.row + dr, bestMv.col + dc),
            ref,
            mbRow,
            mbCol,
          );
          final term = sadPerBit > 0
              ? (sadPerBit * mvBitCost(cand, defaultMvContext)) >> 8
              : 0;
          final sad = sadOf(cand, improvedCost - term);
          final cost = sad + term;
          if (cost < improvedCost) {
            improvedCost = cost;
            improvedSad = sad;
            improved = cand;
          }
        }
      }
      if (improved == null) return;
      bestMv = improved;
      bestSad = improvedSad;
      bestCost = improvedCost;
    }
  }

  // libvpx's vp8_find_best_sub_pixel_step: left/right/up/down, then the
  // diagonal between the better horizontal and vertical neighbours.
  int costOf(Mv m, int sad) => sadPerBit > 0
      ? sad + ((sadPerBit * mvBitCost(m, defaultMvContext)) >> 8)
      : sad;
  void fastStep(int step) {
    final r0 = bestMv.row, c0 = bestMv.col;
    var best = bestMv;
    var bSad = bestSad, bCost = bestCost;
    final costs = List<int>.filled(4, 0);
    const dirs = [(0, -1), (0, 1), (-1, 0), (1, 0)]; // left, right, up, down
    for (var k = 0; k < 4; k++) {
      final cand = _clampSubpelMv(
        Mv(r0 + dirs[k].$1 * step, c0 + dirs[k].$2 * step),
        ref,
        mbRow,
        mbCol,
      );
      final sad = sadOf(cand, _noLimit);
      final cost = costs[k] = costOf(cand, sad);
      if (cost < bCost) {
        bCost = cost;
        bSad = sad;
        best = cand;
      }
    }
    final diag = _clampSubpelMv(
      Mv(r0 + (costs[2] < costs[3] ? -step : step),
          c0 + (costs[0] < costs[1] ? -step : step)),
      ref,
      mbRow,
      mbCol,
    );
    final term = costOf(diag, 0);
    final sad = sadOf(diag, bCost - term);
    if (sad + term < bCost) {
      bCost = sad + term;
      bSad = sad;
      best = diag;
    }
    bestMv = best;
    bestSad = bSad;
    bestCost = bCost;
  }

  // Half-pel step = 4 in 1/8-pel; quarter-pel step = 2.
  if (fast) {
    fastStep(4);
    fastStep(2);
  } else {
    searchStep(4);
    searchStep(2);
  }

  return MotionSearchResult(mv: bestMv, sad: bestSad);
}

/// Integer-pel SAD search in a ±[searchRange] pel window centered on
/// the integer-pel portion of [centerMv] (in 1/8-pel units). Sub-pel
/// bits of [centerMv] are ignored — use [subPelRefineSearch] afterward
/// to recover them.
///
/// Two candidate-cost modes (mirror of [naiveIntegerMotionSearch]):
///   * [sadPerBit] > 0 (RD mode): candidate cost is
///     `SAD + ((sadPerBit * mvBitCost(Mv(dy<<3, dx<<3), defaultMvContext)) >> 8)`,
///     where (dy, dx) is the integer-pel delta *from the search center*.
///     This matches libvpx's `mv_err_cost(mv - best_ref_mv)` convention
///     because the seeded center is exactly the predictor MV the encoder
///     would later subtract when writing the NEWMV delta. [mvRateBias]
///     is ignored.
///   * [sadPerBit] == 0 (default): legacy mode,
///     `SAD + mvRateBias * (|dy| + |dx|)` — biases against the seeded
///     center directly, trimming MV delta bits.
MotionSearchResult naiveIntegerMotionSearchSeeded({
  required Uint8List srcY,
  required int srcYStride,
  required RefFrame ref,
  required int mbRow,
  required int mbCol,
  required Mv centerMv,
  int searchRange = 4,
  int mvRateBias = 0,
  int sadPerBit = 0,
}) {
  final cy = centerMv.row >> 3;
  final cx = centerMv.col >> 3;
  // Clamp center to keep the search window inside the bordered ref
  // (yBorder=32 — plenty of slack for typical small searches, but be
  // safe for larger predictor MVs).
  final bufRows = ref.y.length ~/ ref.yStride;
  final rowBase = yBorder + mbRow * 16;
  final colBase = yBorder + mbCol * 16;
  final loRow = -(rowBase) + searchRange;
  final hiRow = bufRows - 16 - rowBase - searchRange;
  final loCol = -(colBase) + searchRange;
  final hiCol = ref.yStride - 16 - colBase - searchRange;
  final ccy = cy.clamp(loRow, hiRow);
  final ccx = cx.clamp(loCol, hiCol);

  final srcOff = mbRow * 16 * srcYStride + mbCol * 16;
  final refStride = ref.yStride;
  final refBaseOff =
      ref.yOrigin + (mbRow * 16 + ccy) * refStride + (mbCol * 16 + ccx);
  final simd = _simd..begin(srcY, srcOff, srcYStride, ref);

  var bestDx = 0;
  var bestDy = 0;
  var bestSad = simd.sad(refBaseOff, _noLimit);
  var bestCost = bestSad;

  for (var dy = -searchRange; dy <= searchRange; dy++) {
    for (var dx = -searchRange; dx <= searchRange; dx++) {
      if (dy == 0 && dx == 0) continue;
      final term = _rateTerm(dy, dx, sadPerBit, mvRateBias);
      final sad = simd.sad(refBaseOff + dy * refStride + dx, bestCost - term);
      final cost = sad + term;
      if (cost < bestCost) {
        bestCost = cost;
        bestSad = sad;
        bestDy = dy;
        bestDx = dx;
      }
    }
  }
  return MotionSearchResult(
    mv: Mv((ccy + bestDy) * 8, (ccx + bestDx) * 8),
    sad: bestSad,
  );
}

/// 16x16 luma SAD at an arbitrary 1/8-pel MV (sixtap-predicted).
/// Used by the encoder mode decision to score NEAREST/NEAR predictor
/// candidates which may already be sub-pel.
int sad16x16Subpel({
  required Uint8List srcY,
  required int srcYStride,
  required RefFrame ref,
  required int mbRow,
  required int mbCol,
  required Mv mv,
  Uint8List? predBuf,
}) {
  final srcOff = mbRow * 16 * srcYStride + mbCol * 16;
  final clamped = _clampSubpelMv(mv, ref, mbRow, mbCol);
  final simd = _subpel
    ..lazyRows = true
    ..begin(srcY, srcOff, srcYStride, ref, mbRow, mbCol, clamped.row >> 3);
  if (simd.covers(clamped)) return simd.sad(clamped, _noLimit);
  final pb = predBuf ?? Uint8List(256);
  return _sadAtSubpel(
    srcY: srcY,
    srcOff: srcOff,
    srcStride: srcYStride,
    ref: ref,
    mbRow: mbRow,
    mbCol: mbCol,
    mv: clamped,
    predBuf: pb,
  );
}

/// Logarithmic step-halving integer-pel motion search ("three-step
/// search"-style). Drop-in for [naiveIntegerMotionSearch] /
/// [naiveIntegerMotionSearchSeeded] that trades a small compression
/// cost for an order-of-magnitude reduction in SAD evaluations on
/// large search ranges.
///
/// Algorithm: starting at the origin (and optionally a clamped
/// [seedMv]), evaluate the 8 neighbours at distance `searchRange`,
/// jump to the best, halve the step, repeat until step==1.
///
/// Each evaluated candidate is clamped to `[-searchRange, +searchRange]`
/// from the origin, so the final MV stays inside the same window the
/// full-search version would consider. The seed MV (when supplied) is
/// also evaluated, so the result is no worse than NEAREST/NEAR
/// predictor matching.
///
/// MV cost biasing has two modes (identical to [naiveIntegerMotionSearch]):
///   * [sadPerBit] > 0: RD mode, candidate cost is
///     `SAD + ((sadPerBit * mvBitCost(Mv(dy<<3, dx<<3), defaultMvContext)) >> 8)`.
///     [mvRateBias] is ignored.
///   * [sadPerBit] == 0 (default): legacy Manhattan-distance bias,
///     `SAD + mvRateBias * (|dy| + |dx|)`.
MotionSearchResult diamondIntegerMotionSearch({
  required Uint8List srcY,
  required int srcYStride,
  required RefFrame ref,
  required int mbRow,
  required int mbCol,
  int searchRange = 16,
  int mvRateBias = 0,
  int sadPerBit = 0,
  Mv? seedMv,
}) {
  final srcOff = mbRow * 16 * srcYStride + mbCol * 16;
  final refStride = ref.yStride;
  final refBaseOff = ref.yOrigin + mbRow * 16 * refStride + mbCol * 16;
  final simd = _simd..begin(srcY, srcOff, srcYStride, ref);

  int sadAt(int dy, int dx, [int limit = _noLimit]) =>
      simd.sad(refBaseOff + dy * refStride + dx, limit);
  int costOf(int sad, int dy, int dx) =>
      sad + _rateTerm(dy, dx, sadPerBit, mvRateBias);

  var bestDy = 0;
  var bestDx = 0;
  var bestSad = sadAt(0, 0);
  var bestCost = costOf(bestSad, 0, 0);

  // Always evaluate the seed integer offset (clamped) so the result
  // is no worse than NEAREST/NEAR predictor matching.
  if (seedMv != null) {
    final sy = (seedMv.row >> 3).clamp(-searchRange, searchRange);
    final sx = (seedMv.col >> 3).clamp(-searchRange, searchRange);
    if (sy != 0 || sx != 0) {
      final s = sadAt(sy, sx);
      final c = costOf(s, sy, sx);
      if (c < bestCost) {
        bestCost = c;
        bestSad = s;
        bestDy = sy;
        bestDx = sx;
      }
    }
  }

  // Logarithmic step-halving search ("three-step search"-style): at
  // each iteration, evaluate the 8 neighbours of the current best at
  // distance `step`, accept the lowest-cost neighbour, then halve
  // `step`. Terminates when `step < 1`. With searchRange = R this
  // performs at most ~8 * (log2(R) + 1) SAD evaluations (vs
  // (2R+1)^2 - 1 for the full window), which is the main attraction
  // for large search ranges. The step pattern (rather than a pure
  // 4-point diamond) is markedly more robust on textured / high-
  // frequency content where pure diamond search can stall in a saddle.
  var step = searchRange;
  if (step < 1) step = 1;
  while (step >= 1) {
    final centerDy = bestDy;
    final centerDx = bestDx;
    for (var dy = -1; dy <= 1; dy++) {
      for (var dx = -1; dx <= 1; dx++) {
        if (dy == 0 && dx == 0) continue;
        final ny = centerDy + dy * step;
        final nx = centerDx + dx * step;
        if (ny < -searchRange ||
            ny > searchRange ||
            nx < -searchRange ||
            nx > searchRange) {
          continue;
        }
        final term = _rateTerm(ny, nx, sadPerBit, mvRateBias);
        final s = sadAt(ny, nx, bestCost - term);
        final c = s + term;
        if (c < bestCost) {
          bestCost = c;
          bestSad = s;
          bestDy = ny;
          bestDx = nx;
        }
      }
    }
    if (step == 1) break;
    step = step >> 1;
    if (step < 1) step = 1;
  }

  return MotionSearchResult(mv: Mv(bestDy * 8, bestDx * 8), sad: bestSad);
}
