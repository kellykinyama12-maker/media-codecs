// Phase 78: token-stream rate estimator.
//
// Pure-add foundational module. Given a list of [Token]s (already
// produced by `tokenize`) and the active coefficient probability table
// (frame-default or frame-updated), returns the total entropy cost in
// 1/256 bit units -- the same scale used by [boolBitCost],
// [treeBitCost], [mvBitCost], etc.
//
// Mirrors `packTokens` branch-for-branch: every `bc.writeBool(bit, p)`
// is replaced by `boolBitCost(bit, p)`. So the returned value is
// exactly the bit-budget the bool coder *would* consume to emit
// [tokens] (modulo arithmetic-coding rounding, which the
// `vp8_prob_cost` table also approximates).
//
// Intended consumer (later phases): the trellis / `vp8_optimize_b`
// port and `preferSkip` (P73), which both need an honest per-block
// rate estimate to weigh against SSE in a Lagrangian rdCost.

import '../constants/coef_probs.dart' show coefProbIndex;
import 'mv_cost.dart' show boolBitCost;
import 'token_tables.dart' show kCoefEncodings, kCoefTree, kExtraBits;
import 'tokenize.dart' show Token;

/// Entropy cost in 1/256 bits of writing [tokens] into a bool encoder
/// seeded with [coefProbs]. Mirrors `packTokens` -- token-tree walk,
/// extra-magnitude-bit walk (cat1..6), and the prob-128 sign bit.
int tokensBitCost(List<Token> tokens, List<int> coefProbs) {
  var cost = 0;
  for (final t in tokens) {
    cost += tokenBitCost(t, coefProbs);
  }
  return cost;
}

/// Entropy cost in 1/256 bits of writing a single [t].
int tokenBitCost(Token t, List<int> coefProbs) {
  return tokenTreeCost(
        tokenId: t.tokenId,
        blockType: t.blockType,
        band: t.band,
        ctx: t.ctx,
        skipEob: t.skipEob,
        coefProbs: coefProbs,
      ) +
      tokenExtraSignCost(t.tokenId, t.extra);
}

/// Tree-only entropy cost (1/256 bits) of writing token [tokenId] at the
/// given (blockType, band, ctx) prob slot. Excludes extra magnitude /
/// sign bits.
int tokenTreeCost({
  required int tokenId,
  required int blockType,
  required int band,
  required int ctx,
  required bool skipEob,
  required List<int> coefProbs,
}) {
  var cost = 0;
  final probBase = coefProbIndex(blockType, band, ctx, 0);
  final enc = kCoefEncodings[tokenId];
  final v = enc.value;
  var n = enc.length;
  var i = 0;
  if (skipEob) {
    n--;
    i = 2; // skip the EOB decision -- start at the ZERO tree node.
  }
  while (n > 0) {
    n--;
    final bb = (v >> n) & 1;
    cost += boolBitCost(bb, coefProbs[probBase + (i >> 1)]);
    i = kCoefTree[i + bb];
  }
  return cost;
}

/// Extra-magnitude + sign-bit entropy cost (1/256 bits) for the
/// concrete coefficient value encoded as ([tokenId], [extra]). Zero
/// for ZERO / EOB tokens; for ONE..FOUR it is the prob-128 sign bit;
/// for CAT1..6 it is the magnitude-tree walk plus the sign bit.
int tokenExtraSignCost(int tokenId, int extra) {
  final spec = kExtraBits[tokenId];
  if (spec.baseVal == 0) return 0;
  var cost = 0;
  if (spec.len > 0) {
    final probs = spec.prob!;
    final tree = spec.tree!;
    final mag = extra >> 1;
    var n2 = spec.len;
    var j = 0;
    while (n2 > 0) {
      n2--;
      final bb = (mag >> n2) & 1;
      cost += boolBitCost(bb, probs[j >> 1]);
      j = tree[j + bb];
    }
  }
  cost += boolBitCost(extra & 1, 128);
  return cost;
}
