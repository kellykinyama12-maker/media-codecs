// P65 (foundational): rate (in 1/256-bit units) of the per-MB inter-mode
// signalling fields. Companion to mode_rate.dart (P64). No wiring yet --
// upcoming RD inter-mode phases will call these helpers.
//
// Mirrors libvpx vp8/encoder/rdopt.c bit-accounting:
//   * intra-vs-inter flag (prob = probIntra)
//   * ref-frame: bit0 = (ref != LAST) @ probLast; if set, bit1 = (ref == ALT) @ probGf
//   * mv-ref mode: vp8_mv_ref_tree over ZEROMV/NEAREST/NEAR/NEW/SPLIT

import '../mv.dart'
    show
        Mv,
        newMv,
        refIntra,
        refLast,
        refGolden,
        refAltref,
        vp8ModeContexts,
        vp8MvRefTree;
import 'mode_rate.dart' show treeBitCost;
import 'mv_cost.dart' show boolBitCost, mvBitCost;

/// Cost of the intra/inter discriminator bit. `isInter` true encodes 1.
int intraInterBitCost(bool isInter, int probIntra) =>
    boolBitCost(isInter ? 1 : 0, probIntra);

/// Cost of signalling the reference frame for an inter MB. `refFrame` must
/// be one of `refLast`, `refGolden`, `refAltref` (NOT `refIntra` -- that is
/// the intra/inter bit's job, see [intraInterBitCost]).
int refFrameBitCost(int refFrame, int probLast, int probGf) {
  if (refFrame == refLast) return boolBitCost(0, probLast);
  if (refFrame == refGolden) {
    return boolBitCost(1, probLast) + boolBitCost(0, probGf);
  }
  if (refFrame == refAltref) {
    return boolBitCost(1, probLast) + boolBitCost(1, probGf);
  }
  throw ArgumentError(
    'refFrameBitCost: refFrame=$refFrame is not an inter ref '
    '(expected refLast=$refLast, refGolden=$refGolden, refAltref=$refAltref; '
    'refIntra=$refIntra is signalled by intraInterBitCost)',
  );
}

/// Cost of signalling the MV-ref mode (ZEROMV/NEARESTMV/NEARMV/NEWMV/SPLITMV)
/// through `vp8_mv_ref_tree`. `mvRefProbs` must have 4 entries (one per
/// internal node).
int mvRefModeBitCost(int mode, List<int> mvRefProbs) =>
    treeBitCost(vp8MvRefTree, mvRefProbs, mode);

/// Pick the 4 mv-ref tree probs for the current MB from libvpx's
/// `vp8_mode_contexts[6][4]` table given the neighbour-count vector `cnt`
/// produced by `findNearMvs`. Mirrors the indexing used by frame_writer.dart
/// (`vp8ModeContexts[cnt[i]][i]`).
List<int> mvRefProbsFromCnt(List<int> cnt) => <int>[
      vp8ModeContexts[cnt[0]][0],
      vp8ModeContexts[cnt[1]][1],
      vp8ModeContexts[cnt[2]][2],
      vp8ModeContexts[cnt[3]][3],
    ];

/// Total signalling cost of one inter MB (excluding residue / Y/UV-mode --
/// those are intra-only). Sums intra/inter flag (=1), ref-frame, mv-ref
/// mode, and -- iff `mvRefMode == newMv` -- the MV delta cost computed
/// against `mvContext`.
///
/// `mv` is required when `mvRefMode == newMv` and ignored otherwise. The
/// MV is expressed in 1/8-pel units, same as [Mv] elsewhere in the encoder.
int interMbSignalingRate({
  required int refFrame,
  required int mvRefMode,
  required int probIntra,
  required int probLast,
  required int probGf,
  required List<int> mvRefProbs,
  required List<int> mvContext,
  Mv? mv,
}) {
  var cost = intraInterBitCost(true, probIntra);
  cost += refFrameBitCost(refFrame, probLast, probGf);
  cost += mvRefModeBitCost(mvRefMode, mvRefProbs);
  if (mvRefMode == newMv) {
    if (mv == null) {
      throw ArgumentError('interMbSignalingRate: mv is required for NEWMV');
    }
    cost += mvBitCost(mv, mvContext);
  }
  return cost;
}
