// P70 (foundational): rate (in 1/256-bit units) of intra-mode signalling
// fields. Companion to inter_mode_rate.dart (P65/P66). No wiring yet --
// upcoming RD intra-mode phases will call these helpers.
//
// Trees used (all defined in lib/src/tree.dart):
//   * ymodeTree    (inter-frame: DC/V/H/TM/B), 4 probs from yModeProb
//   * kfYmodeTree  (keyframe: B/DC/V/H/TM),    4 probs from kfYModeProb
//   * uvModeTree   (DC/V/H/TM),                3 probs from {uv,kfUv}ModeProb
//   * bmodeTree    (10 per-4x4 B-modes),       9 probs from kfBmodeProb[a][l]

import '../tree.dart' show ymodeTree, kfYmodeTree, uvModeTree, bmodeTree;
import 'mode_rate.dart' show treeBitCost;

/// Cost of signalling the inter-frame Y mode through `ymodeTree`.
/// `yMode` is one of dcPredM/vPredM/hPredM/tmPredM/bPredM (0..4).
int yModeBitCost(int yMode, List<int> ymodeProbs) =>
    treeBitCost(ymodeTree, ymodeProbs, yMode);

/// Cost of signalling the keyframe Y mode through `kfYmodeTree`.
int kfYModeBitCost(int yMode, List<int> kfYmodeProbs) =>
    treeBitCost(kfYmodeTree, kfYmodeProbs, yMode);

/// Cost of signalling the UV mode through `uvModeTree`. `uvMode` is one
/// of dcPredM/vPredM/hPredM/tmPredM (0..3).
int uvModeBitCost(int uvMode, List<int> uvModeProbs) =>
    treeBitCost(uvModeTree, uvModeProbs, uvMode);

/// Cost of signalling a single 4x4 B-mode through `bmodeTree`. `bmode`
/// is one of bDcPred..bHuPred (0..9). `bmodeProbs` must have 9 entries
/// (one per internal node).
int bModeBitCost(int bmode, List<int> bmodeProbs) =>
    treeBitCost(bmodeTree, bmodeProbs, bmode);

/// P72: total cost of the 16 per-4x4 B-mode signals for a B_PRED MB.
/// `bModes` and `bmodeProbsPerBlock` must both have length 16; each
/// inner prob list has 9 entries (one per internal `bmodeTree` node).
/// Callers build the per-block prob list from `kfBmodeProb[a][l]` using
/// the same above/left context resolution as the keyframe writer.
int kfBPredRate(List<int> bModes, List<List<int>> bmodeProbsPerBlock) {
  if (bModes.length != 16 || bmodeProbsPerBlock.length != 16) {
    throw ArgumentError(
        'kfBPredRate: bModes (${bModes.length}) and bmodeProbsPerBlock '
        '(${bmodeProbsPerBlock.length}) must both have length 16');
  }
  var cost = 0;
  for (var b = 0; b < 16; b++) {
    cost += bModeBitCost(bModes[b], bmodeProbsPerBlock[b]);
  }
  return cost;
}

/// P72: total signalling cost of one keyframe intra MB (Y mode + UV mode,
/// plus the per-block B_PRED costs when `yMode == bPredM`). Excludes
/// residual tokens and the segment-id / skip flag, matching the
/// `interMbSignalingRate` convention.
///
/// For B_PRED MBs, callers must supply `bModes` (length 16) and
/// `bmodeProbsPerBlock` (length 16, each 9 probs). For non-B_PRED MBs
/// both must be null.
int kfIntraMbSignalingRate({
  required int yMode,
  required int uvMode,
  required List<int> kfYProbs,
  required List<int> kfUvProbs,
  List<int>? bModes,
  List<List<int>>? bmodeProbsPerBlock,
}) {
  var cost = kfYModeBitCost(yMode, kfYProbs) + uvModeBitCost(uvMode, kfUvProbs);
  // 4 == bPredM; avoids importing the tree constants here.
  final isBPred = yMode == 4;
  if (isBPred) {
    if (bModes == null || bmodeProbsPerBlock == null) {
      throw ArgumentError(
          'kfIntraMbSignalingRate: yMode==bPredM requires bModes and '
          'bmodeProbsPerBlock');
    }
    cost += kfBPredRate(bModes, bmodeProbsPerBlock);
  } else if (bModes != null || bmodeProbsPerBlock != null) {
    throw ArgumentError(
        'kfIntraMbSignalingRate: bModes/bmodeProbsPerBlock must be null '
        'when yMode != bPredM');
  }
  return cost;
}
