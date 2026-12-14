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

  var bestDx = 0;
  var bestDy = 0;
  var bestSad = _sad16x16(
    src: srcY,
    srcOff: srcOff,
    srcStride: srcYStride,
    ref: ref.y,
    refOff: refBaseOff,
    refStride: refStride,
  );
  var bestCost = bestSad;

  for (var dy = -searchRange; dy <= searchRange; dy++) {
    for (var dx = -searchRange; dx <= searchRange; dx++) {
      if (dy == 0 && dx == 0) continue;
      final off = refBaseOff + dy * refStride + dx;
      final sad = _sad16x16(
        src: srcY,
        srcOff: srcOff,
        srcStride: srcYStride,
        ref: ref.y,
        refOff: off,
        refStride: refStride,
      );
      final int cost;
      if (sadPerBit > 0) {
        final mvBits = mvBitCost(Mv(dy << 3, dx << 3), defaultMvContext);
        cost = sad + ((sadPerBit * mvBits) >> 8);
      } else if (mvRateBias != 0) {
        cost = sad + mvRateBias * (dy.abs() + dx.abs());
      } else {
        cost = sad;
      }
      if (cost < bestCost) {
        bestCost = cost;
        bestSad = sad;
        bestDy = dy;
        bestDx = dx;
      }
    }
  }
  return MotionSearchResult(
    mv: Mv(bestDy * 8, bestDx * 8),
    sad: bestSad,
  );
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

// SAD between a 16x16 source MB and a 16x16 prediction buffer.
int _sad16x16Pred(Uint8List src, int srcOff, int srcStride, Uint8List pred) {
  var s = 0;
  var pi = 0;
  for (var r = 0; r < 16; r++) {
    final sRow = srcOff + r * srcStride;
    for (var c = 0; c < 16; c++) {
      final d = src[sRow + c] - pred[pi++];
      s += d < 0 ? -d : d;
    }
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
}) {
  final intRow = mv.row >> 3;
  final intCol = mv.col >> 3;
  final subRow = mv.row & 7;
  final subCol = mv.col & 7;
  final refOff =
      ref.yOrigin + (mbRow * 16 + intRow) * ref.yStride + (mbCol * 16 + intCol);
  sixtapPredict16x16(
      ref.y, refOff, ref.yStride, subCol, subRow, predBuf, 0, 16);
  return _sad16x16Pred(srcY, srcOff, srcStride, predBuf);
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
  var bestSad = _sadAtSubpel(
    srcY: srcY,
    srcOff: srcOff,
    srcStride: srcYStride,
    ref: ref,
    mbRow: mbRow,
    mbCol: mbCol,
    mv: bestMv,
    predBuf: predBuf,
  );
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
              Mv(bestMv.row + dr, bestMv.col + dc), ref, mbRow, mbCol);
          final sad = _sadAtSubpel(
            srcY: srcY,
            srcOff: srcOff,
            srcStride: srcYStride,
            ref: ref,
            mbRow: mbRow,
            mbCol: mbCol,
            mv: cand,
            predBuf: predBuf,
          );
          final cost = sadPerBit > 0
              ? sad + ((sadPerBit * mvBitCost(cand, defaultMvContext)) >> 8)
              : sad;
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

  var bestDx = 0;
  var bestDy = 0;
  var bestSad = _sad16x16(
    src: srcY,
    srcOff: srcOff,
    srcStride: srcYStride,
    ref: ref.y,
    refOff: refBaseOff,
    refStride: refStride,
  );
  var bestCost = bestSad;

  for (var dy = -searchRange; dy <= searchRange; dy++) {
    for (var dx = -searchRange; dx <= searchRange; dx++) {
      if (dy == 0 && dx == 0) continue;
      final off = refBaseOff + dy * refStride + dx;
      final sad = _sad16x16(
        src: srcY,
        srcOff: srcOff,
        srcStride: srcYStride,
        ref: ref.y,
        refOff: off,
        refStride: refStride,
      );
      final int cost;
      if (sadPerBit > 0) {
        final mvBits = mvBitCost(Mv(dy << 3, dx << 3), defaultMvContext);
        cost = sad + ((sadPerBit * mvBits) >> 8);
      } else if (mvRateBias != 0) {
        cost = sad + mvRateBias * (dy.abs() + dx.abs());
      } else {
        cost = sad;
      }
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

  int sadAt(int dy, int dx) => _sad16x16(
        src: srcY,
        srcOff: srcOff,
        srcStride: srcYStride,
        ref: ref.y,
        refOff: refBaseOff + dy * refStride + dx,
        refStride: refStride,
      );
  int costOf(int sad, int dy, int dx) {
    if (sadPerBit > 0) {
      final mvBits = mvBitCost(Mv(dy << 3, dx << 3), defaultMvContext);
      return sad + ((sadPerBit * mvBits) >> 8);
    }
    if (mvRateBias != 0) return sad + mvRateBias * (dy.abs() + dx.abs());
    return sad;
  }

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
        final s = sadAt(ny, nx);
        final c = costOf(s, ny, nx);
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

  return MotionSearchResult(
    mv: Mv(bestDy * 8, bestDx * 8),
    sad: bestSad,
  );
}
