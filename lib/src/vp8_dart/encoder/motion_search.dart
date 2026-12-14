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

int _sad16x16({
  required Uint8List src,
  required int srcOff,
  required int srcStride,
  required Uint8List ref,
  required int refOff,
  required int refStride,
}) {
  var s = 0;
  for (var r = 0; r < 16; r++) {
    final sRow = srcOff + r * srcStride;
    final rRow = refOff + r * refStride;
    for (var c = 0; c < 16; c++) {
      final d = src[sRow + c] - ref[rRow + c];
      s += d < 0 ? -d : d;
    }
  }
  return s;
}

// ---------------------------------------------------------------------------
// Float32x4 integer-pel SAD.
//
// Dart SIMD has no byte lanes, so each reference luma plane gets a float
// copy (built once, cached per RefFrame — reference frames are immutable
// once handed to the search). Every |a - b| sum is an exact small integer in
// float32, so results are bit-identical to the scalar SAD.
//
// Candidate offsets are not 4-aligned in x. Instead of keeping four shifted
// reference copies, the 16x16 source block is pre-shifted by k = p & 3 into
// 20-wide rows; the k lanes before and the 4 - k lanes after the block are
// masked out.
// ---------------------------------------------------------------------------

final Expando<Float32x4List> _refMirrors = Expando('vp8RefFloatMirror');

Float32x4List _refMirror(RefFrame ref) {
  final cached = _refMirrors[ref];
  if (cached != null) return cached;
  final y = ref.y;
  // +8 floats so a 20-wide read at the very end stays in range.
  final f = Float32List(((y.length + 3) & ~3) + 8);
  for (var i = 0; i < y.length; i++) {
    f[i] = y[i].toDouble();
  }
  final m = Float32x4List.view(f.buffer);
  _refMirrors[ref] = m;
  return m;
}

final List<Float32x4> _headMask = [
  Float32x4(1, 1, 1, 1),
  Float32x4(0, 1, 1, 1),
  Float32x4(0, 0, 1, 1),
  Float32x4(0, 0, 0, 1),
];
final List<Float32x4> _tailMask = [
  Float32x4(0, 0, 0, 0),
  Float32x4(1, 0, 0, 0),
  Float32x4(1, 1, 0, 0),
  Float32x4(1, 1, 1, 0),
];

/// One 16x16 source MB in shifted float form, reused across candidates.
final class _SimdSad {
  // Shift 0: 16 rows x 4 vectors. Shifts 1..3: 16 rows x 5 vectors.
  final List<Float32x4List> _src = [
    Float32x4List(64),
    Float32x4List(80),
    Float32x4List(80),
    Float32x4List(80),
  ];
  late Float32x4List _ref;
  late int _refStride;

  void begin(Uint8List srcY, int srcOff, int srcStride, RefFrame ref) {
    _ref = _refMirror(ref);
    _refStride = ref.yStride;
    final s0 = Float32List.view(_src[0].buffer);
    for (var r = 0; r < 16; r++) {
      final sRow = srcOff + r * srcStride;
      for (var c = 0; c < 16; c++) {
        s0[r * 16 + c] = srcY[sRow + c].toDouble();
      }
    }
    for (var k = 1; k < 4; k++) {
      final sk = Float32List.view(_src[k].buffer)..fillRange(0, 320, 0);
      for (var r = 0; r < 16; r++) {
        for (var c = 0; c < 16; c++) {
          sk[r * 20 + k + c] = s0[r * 16 + c];
        }
      }
    }
  }

  /// SAD at reference sample offset [p]. Once the partial sum reaches
  /// [limit] the (partial, >= limit) value is returned early: callers
  /// compare `sad + rateTerm < bestCost` with `limit = bestCost - rateTerm`,
  /// so such a candidate is rejected either way.
  int sad(int p, int limit) {
    final ref = _ref;
    final k = p & 3;
    var q = p >> 2;
    // yStride is a multiple of 16, so the shift is the same on every row.
    final q4 = _refStride >> 2;
    var acc = Float32x4.zero();
    if (k == 0) {
      final s = _src[0];
      for (var r = 0; r < 16; r++) {
        final si = r * 4;
        acc += (s[si] - ref[q]).abs() +
            (s[si + 1] - ref[q + 1]).abs() +
            (s[si + 2] - ref[q + 2]).abs() +
            (s[si + 3] - ref[q + 3]).abs();
        q += q4;
        if ((r & 3) == 3 && r != 15) {
          final part = (acc.x + acc.y + acc.z + acc.w).toInt();
          if (part >= limit) return part;
        }
      }
    } else {
      final s = _src[k];
      final hm = _headMask[k];
      final tm = _tailMask[k];
      for (var r = 0; r < 16; r++) {
        final si = r * 5;
        acc += (s[si] - ref[q]).abs() * hm +
            (s[si + 1] - ref[q + 1]).abs() +
            (s[si + 2] - ref[q + 2]).abs() +
            (s[si + 3] - ref[q + 3]).abs() +
            (s[si + 4] - ref[q + 4]).abs() * tm;
        q += q4;
        if ((r & 3) == 3 && r != 15) {
          final part = (acc.x + acc.y + acc.z + acc.w).toInt();
          if (part >= limit) return part;
        }
      }
    }
    return (acc.x + acc.y + acc.z + acc.w).toInt();
  }
}

final _SimdSad _simd = _SimdSad();

// ---------------------------------------------------------------------------
// Float32x4 sub-pel SAD (sixtap prediction + SAD), bit-exact.
//
// Every 6-tap sum t is an integer with |t| < 2^17, so it is exact in float32.
// libvpx's `(t + 64) >> 7` equals round((t + 0.5) / 128): the fractional part
// is never exactly .5, so the 1.5 * 2^23 add-and-subtract trick (round to
// nearest) gives the same integer. The result is then clamped to 0..255,
// as in libvpx.
//
// Per MB, a float window of the reference around the integer-pel start is
// built in 4 horizontally shifted copies (so any column has aligned
// loads). Horizontal filter output is cached per candidate column MV,
// since 3x3 refinement steps share columns. Candidates that fall outside
// the window use the scalar path.
// ---------------------------------------------------------------------------

final List<List<Float32x4>> _tapSplats = [
  for (final f in subPelFilters)
    [for (final t in f) Float32x4.splat(t.toDouble())],
];
final Float32x4 _half = Float32x4.splat(0.5);
final Float32x4 _inv128 = Float32x4.splat(1 / 128);
final Float32x4 _magic = Float32x4.splat(12582912.0); // 1.5 * 2^23
final Float32x4 _zero4 = Float32x4.zero();
final Float32x4 _max255 = Float32x4.splat(255);

Float32x4 _round7Clamp(Float32x4 t) =>
    ((((t + _half) * _inv128) + _magic) - _magic).clamp(_zero4, _max255);

final class _SubpelSimd {
  // Window margin in integer pels around the start MV.
  static const int _m = 3;
  static const int _rows = 16 + 5 + 2 * _m;
  static const int _s = 32; // floats per window row (multiple of 4)
  static const int _maxCached = 16;

  final List<Float32x4List> _win = List.generate(
    4,
    (_) => Float32x4List(_rows * _s ~/ 4),
  );
  final Float32x4List _src = Float32x4List(64);
  final List<int> _hKeys = List.filled(_maxCached, 0);
  final List<Float32x4List> _hBufs = List.generate(
    _maxCached + 1,
    (_) => Float32x4List(_rows * 4),
  );
  int _hCount = 0;
  int _r0 = 0;
  int _c0 = 0;

  void begin(
    Uint8List srcY,
    int srcOff,
    int srcStride,
    RefFrame ref,
    int mbRow,
    int mbCol,
    int r0,
    int c0,
  ) {
    _r0 = r0;
    _c0 = c0;
    _hCount = 0;
    final s0 = _srcF;
    for (var r = 0; r < 16; r++) {
      final sRow = srcOff + r * srcStride;
      for (var c = 0; c < 16; c++) {
        s0[r * 16 + c] = srcY[sRow + c].toDouble();
      }
    }
    final y = ref.y;
    final stride = ref.yStride;
    final bufRows = y.length ~/ stride;
    // Buffer coordinates of window (0, 0).
    final row0 = yBorder + mbRow * 16 + r0 - 2 - _m;
    final col0 = yBorder + mbCol * 16 + c0 - 2 - _m;
    final tmp = _rowTmp;
    final w0 = _winF[0];
    final w1 = _winF[1];
    final w2 = _winF[2];
    final w3 = _winF[3];
    for (var r = 0; r < _rows; r++) {
      final br = row0 + r;
      final rowOk = br >= 0 && br < bufRows;
      final rowBase = br * stride;
      for (var e = 0; e < _s + 3; e++) {
        final bc = col0 + e;
        tmp[e] = (rowOk && bc >= 0 && bc < stride)
            ? y[rowBase + bc].toDouble()
            : 0.0;
      }
      final o = r * _s;
      for (var e = 0; e < _s; e++) {
        w0[o + e] = tmp[e];
        w1[o + e] = tmp[e + 1];
        w2[o + e] = tmp[e + 2];
        w3[o + e] = tmp[e + 3];
      }
    }
  }

  final Float64List _rowTmp = Float64List(_s + 3);
  late final List<Float32List> _winF = [
    for (final w in _win) Float32List.view(w.buffer),
  ];
  late final Float32List _srcF = Float32List.view(_src.buffer);

  bool covers(Mv mv) {
    final dr = (mv.row >> 3) - _r0;
    final dc = (mv.col >> 3) - _c0;
    return dr >= -_m && dr <= _m && dc >= -_m && dc <= _m;
  }

  Float32x4List _horizontal(int colMv) {
    for (var i = 0; i < _hCount; i++) {
      if (_hKeys[i] == colMv) return _hBufs[i];
    }
    final Float32x4List out;
    if (_hCount < _maxCached) {
      _hKeys[_hCount] = colMv;
      out = _hBufs[_hCount++];
    } else {
      out = _hBufs[_maxCached];
    }
    final sub = colMv & 7;
    // Window column of output column 0.
    final base0 = (colMv >> 3) - _c0 + 2 + _m;
    const s4 = _s >> 2;
    if (sub == 0) {
      final k = base0 & 3;
      final w = _win[k];
      var q = (base0 - k) >> 2;
      for (var r = 0; r < _rows; r++) {
        final o = r * 4;
        out[o] = w[q];
        out[o + 1] = w[q + 1];
        out[o + 2] = w[q + 2];
        out[o + 3] = w[q + 3];
        q += s4;
      }
      return out;
    }
    final f = _tapSplats[sub];
    final f0 = f[0], f1 = f[1], f2 = f[2], f3 = f[3], f4 = f[4], f5 = f[5];
    final b0 = base0 - 2, b1 = base0 - 1, b2 = base0;
    final b3 = base0 + 1, b4 = base0 + 2, b5 = base0 + 3;
    final w0 = _win[b0 & 3], w1 = _win[b1 & 3], w2 = _win[b2 & 3];
    final w3 = _win[b3 & 3], w4 = _win[b4 & 3], w5 = _win[b5 & 3];
    var q0 = b0 >> 2, q1 = b1 >> 2, q2 = b2 >> 2;
    var q3 = b3 >> 2, q4 = b4 >> 2, q5 = b5 >> 2;
    // Odd positions have zero outer taps; skipping them is exact.
    final sixTaps = (sub & 1) == 0;
    for (var r = 0; r < _rows; r++) {
      final o = r * 4;
      for (var i = 0; i < 4; i++) {
        var t = w1[q1 + i] * f1 +
            w2[q2 + i] * f2 +
            w3[q3 + i] * f3 +
            w4[q4 + i] * f4;
        if (sixTaps) t += w0[q0 + i] * f0 + w5[q5 + i] * f5;
        out[o + i] = _round7Clamp(t);
      }
      q0 += s4;
      q1 += s4;
      q2 += s4;
      q3 += s4;
      q4 += s4;
      q5 += s4;
    }
    return out;
  }

  /// SAD of the sixtap prediction at [mv] (must satisfy [covers]); early
  /// exit semantics as [_SimdSad.sad].
  int sad(Mv mv, int limit) {
    final h = _horizontal(mv.col);
    final sub = mv.row & 7;
    // Window row of output row 0.
    final hr0 = (mv.row >> 3) - _r0 + 2 + _m;
    final s = _src;
    var acc = Float32x4.zero();
    if (sub == 0) {
      var p = hr0 * 4;
      for (var r = 0; r < 16; r++) {
        final si = r * 4;
        acc += (s[si] - h[p]).abs() +
            (s[si + 1] - h[p + 1]).abs() +
            (s[si + 2] - h[p + 2]).abs() +
            (s[si + 3] - h[p + 3]).abs();
        p += 4;
        if ((r & 3) == 3 && r != 15) {
          final part = (acc.x + acc.y + acc.z + acc.w).toInt();
          if (part >= limit) return part;
        }
      }
    } else {
      final f = _tapSplats[sub];
      final f0 = f[0], f1 = f[1], f2 = f[2], f3 = f[3], f4 = f[4], f5 = f[5];
      final sixTaps = (sub & 1) == 0;
      var p = (hr0 - 2) * 4;
      for (var r = 0; r < 16; r++) {
        final si = r * 4;
        for (var i = 0; i < 4; i++) {
          final c = p + i;
          var t =
              h[c + 4] * f1 + h[c + 8] * f2 + h[c + 12] * f3 + h[c + 16] * f4;
          if (sixTaps) t += h[c] * f0 + h[c + 20] * f5;
          acc += (s[si + i] - _round7Clamp(t)).abs();
        }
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
  return _sad16x16(
    src: srcY,
    srcOff: srcOff,
    srcStride: srcYStride,
    ref: ref.y,
    refOff: refOff,
    refStride: refStride,
  );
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
}) {
  final srcOff = mbRow * 16 * srcYStride + mbCol * 16;
  final predBuf = Uint8List(256);

  var bestMv = _clampSubpelMv(integerMv, ref, mbRow, mbCol);
  final simd = _subpel
    ..begin(
      srcY,
      srcOff,
      srcYStride,
      ref,
      mbRow,
      mbCol,
      bestMv.row >> 3,
      bestMv.col >> 3,
    );
  int sadOf(Mv mv, int limit) => simd.covers(mv)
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

  // Half-pel step = 4 in 1/8-pel; quarter-pel step = 2.
  searchStep(4);
  searchStep(2);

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
  final pb = predBuf ?? Uint8List(256);
  final srcOff = mbRow * 16 * srcYStride + mbCol * 16;
  final clamped = _clampSubpelMv(mv, ref, mbRow, mbCol);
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
