// Phase 79: per-block token rate estimator.
//
// Pure-add foundational module. Computes the same total cost (in
// 1/256 bits) as `tokensBitCost(tokens, coefProbs)` would yield for
// the tokens that `_tokenizeBlock` produces for one 4x4 block --
// without allocating a Token list. Mirrors `_tokenizeBlock` branch-
// for-branch; intended to be the inner loop of a future trellis
// (vp8_optimize_b) port where every candidate change to a single
// coefficient must be re-priced cheaply.
//
// Returns the cost of *just* this block's tokens. Does NOT mutate
// the above/left entropy context -- the caller can update those
// based on the block's final EOB and first non-zero token class
// after a trellis decision has been made.

import 'dart:typed_data';

import '../entropy.dart' show kZigzag;
import 'dct_value_tokens.dart' show dctExtraForValue, dctTokenForValue;
import 'token_rate.dart' show tokenBitCost;
import 'token_tables.dart'
    show kCoefBands, kDctEobToken, kDctMaxValue, kPrevTokenClass;
import 'tokenize.dart' show Token;

/// Cost in 1/256 bits of writing the tokens for one 4x4 block.
/// [abovePt] / [leftPt] are the 0/1 nonzero-entropy context bits from
/// the per-MB above/left vectors. [startC] is 0 for Y/UV blocks and 1
/// for Y-after-Y2 blocks. [blockType] is one of the four entropy
/// classes (Y-after-Y2=0, Y2=1, UV=2, Y-no-Y2=3).
int blockTokenRate({
  required Int16List qcoeff,
  required int coeffOffset,
  required int eob,
  required int blockType,
  required int startC,
  required int abovePt,
  required int leftPt,
  required List<int> coefProbs,
}) {
  var pt = abovePt + leftPt;
  var c = startC;
  var cost = 0;

  if (c >= eob) {
    cost += tokenBitCost(
      _eobTokenAt(blockType: blockType, band: c, ctx: pt),
      coefProbs,
    );
    return cost;
  }

  var rc = kZigzag[c];
  var v = qcoeff[coeffOffset + rc];
  var token = dctTokenForValue[v + kDctMaxValue];
  var extra = dctExtraForValue[v + kDctMaxValue];

  cost += tokenBitCost(
    Token(
      tokenId: token,
      extra: extra,
      blockType: blockType,
      band: kCoefBands[c],
      ctx: pt,
      skipEob: false,
    ),
    coefProbs,
  );
  pt = kPrevTokenClass[token];
  c++;

  for (; c < eob; c++) {
    rc = kZigzag[c];
    v = qcoeff[coeffOffset + rc];
    token = dctTokenForValue[v + kDctMaxValue];
    extra = dctExtraForValue[v + kDctMaxValue];

    cost += tokenBitCost(
      Token(
        tokenId: token,
        extra: extra,
        blockType: blockType,
        band: kCoefBands[c],
        ctx: pt,
        skipEob: pt == 0,
      ),
      coefProbs,
    );
    pt = kPrevTokenClass[token];
  }

  if (c < 16) {
    cost += tokenBitCost(
      _eobTokenAt(blockType: blockType, band: c, ctx: pt),
      coefProbs,
    );
  }

  return cost;
}

Token _eobTokenAt({
  required int blockType,
  required int band,
  required int ctx,
}) =>
    Token(
      tokenId: kDctEobToken,
      extra: 0,
      blockType: blockType,
      band: kCoefBands[band],
      ctx: ctx,
      skipEob: false,
    );
