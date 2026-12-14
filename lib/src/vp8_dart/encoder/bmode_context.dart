// Phase 75: bmode above/left context resolver.
//
// Pure-add foundational module. Exposes the same logic that
// `frame_writer.dart` and `mode_info.dart` use as private helpers
// (`_aboveBmodeCtx`/`_leftBmodeCtx`/`_ymodeToBmode`/`_macroBlockToBmode`)
// so future RD-picker phases can compute the *exact* per-block
// `kfBmodeProb[above][left]` row for each of the 16 sub-blocks in a
// candidate B_PRED MB, instead of approximating with the fixed
// `kfBmodeProb[bDcPred][bDcPred]` row used in P74.
//
// No wiring is done here; the existing private helpers are kept in
// place to preserve byte-identical writer output. A later refactor
// can delete them and route both call sites through this module.

import 'dart:typed_data';

import '../constants/mode_mv_probs.dart' show kfBmodeProb;
import '../intra_pred.dart'
    show
        bDcPred,
        bVePred,
        bHePred,
        bTmPred,
        bPred,
        dcPred,
        vPred,
        hPred,
        tmPred;

/// Project a 16x16 Y mode to the equivalent 4x4 B-mode that a neighbour
/// of a B_PRED block would use for context lookup. Mirrors the private
/// `_ymodeToBmode` / `_macroBlockToBmode` in frame_writer / mode_info.
int ymodeToBmodeContext(int yMode) {
  switch (yMode) {
    case dcPred:
      return bDcPred;
    case vPred:
      return bVePred;
    case hPred:
      return bHePred;
    case tmPred:
      return bTmPred;
    default:
      return bDcPred;
  }
}

/// B-mode of the sub-block above raster-index [b] (0..15) within the
/// current MB. [curBmodes] holds the already-resolved bmodes for the
/// current MB in raster order. [mbCol] is the column of the current MB.
/// [topRow] is true at the top row of MBs. [aboveYModes] holds the
/// Y-mode of each MB in the row above (length = mbsPerRow); only used
/// for the top sub-block row of the current MB. [aboveBmodes] holds
/// the bottom row (column 3) bmodes of every MB in the row above,
/// indexed as `mbCol * 4 + (b & 3)`.
int aboveBmodeContext({
  required int b,
  required int mbCol,
  required List<int> curBmodes,
  required Uint8List aboveBmodes,
  required Int8List aboveYModes,
  required bool topRow,
}) {
  if ((b >> 2) == 0) {
    if (topRow) return bDcPred;
    final yModeAbove = aboveYModes[mbCol];
    if (yModeAbove == bPred) {
      return aboveBmodes[mbCol * 4 + (b & 3)];
    }
    return ymodeToBmodeContext(yModeAbove);
  }
  return curBmodes[b - 4];
}

/// B-mode to the left of raster-index [b] within the current MB.
/// [leftYMode] is the Y-mode of the MB immediately to the left, or
/// null at the left edge of the frame. [leftBmodes] holds column 3
/// of that MB (4 entries, top-to-bottom).
int leftBmodeContext({
  required int b,
  required List<int> curBmodes,
  required int? leftYMode,
  required Uint8List leftBmodes,
}) {
  if ((b & 3) == 0) {
    if (leftYMode == null) return bDcPred;
    if (leftYMode == bPred) {
      return leftBmodes[b >> 2];
    }
    return ymodeToBmodeContext(leftYMode);
  }
  return curBmodes[b - 1];
}

/// Build the 16 per-sub-block keyframe bmode probability rows for a
/// candidate B_PRED macroblock, in raster order. Each entry is
/// `kfBmodeProb[above][left]` (length 9). The returned lists share
/// storage with [kfBmodeProb]; do not mutate.
List<List<int>> kfBmodeProbsPerBlock({
  required List<int> curBmodes,
  required int mbCol,
  required Uint8List aboveBmodes,
  required Int8List aboveYModes,
  required int? leftYMode,
  required Uint8List leftBmodes,
  required bool topRow,
}) {
  if (curBmodes.length != 16) {
    throw ArgumentError('curBmodes.length=${curBmodes.length} must be 16');
  }
  final out = List<List<int>>.filled(16, const <int>[], growable: false);
  for (var b = 0; b < 16; b++) {
    final a = aboveBmodeContext(
      b: b,
      mbCol: mbCol,
      curBmodes: curBmodes,
      aboveBmodes: aboveBmodes,
      aboveYModes: aboveYModes,
      topRow: topRow,
    );
    final l = leftBmodeContext(
      b: b,
      curBmodes: curBmodes,
      leftYMode: leftYMode,
      leftBmodes: leftBmodes,
    );
    out[b] = kfBmodeProb[a][l];
  }
  return out;
}
