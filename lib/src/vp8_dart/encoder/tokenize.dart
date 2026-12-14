// Per-macroblock tokenization.
//
// Direct port of `vp8/encoder/tokenize.c`. Walks the 25 4x4 blocks of an MB
// (Y2 first if present, then 16 Y, then 8 UV) and emits a stream of
// [Token]s consumable by [packTokens]. Also updates the running entropy
// context (above/left "any-nonzero" flags) so that the next MB picks the
// correct probability rows — same context layout the decoder uses (see
// `EntropyContext` in `entropy.dart`).
//
// Token records carry exactly the four fields libvpx's `TOKENEXTRA` does:
//   * [tokenId]   — 0..11 token index into `kCoefEncodings` / `kExtraBits`.
//   * [extra]     — sign in bit 0, magnitude extra bits in bits 1+.
//   * [blockType] — 0=Y(no DC), 1=Y2, 2=UV, 3=Y(with DC). Used by the packer
//                   to index `coefProbs[blockType][band][ctx][node]`.
//   * [band]      — coefficient band (0..7).
//   * [ctx]       — previous-token equivalence class (0..2).
//   * [skipEob]   — when true, the packer skips the EOB tree node (because
//                   the previous coefficient already implied non-EOB).

import 'dart:typed_data';

import 'dct_value_tokens.dart';
import 'token_tables.dart';

/// One token record. Allocated by the tokenizer, consumed by the packer.
class Token {
  Token({
    required this.tokenId,
    required this.extra,
    required this.blockType,
    required this.band,
    required this.ctx,
    required this.skipEob,
  });

  int tokenId;
  int extra;
  int blockType;
  int band;
  int ctx;
  bool skipEob;

  @override
  String toString() => 'Token(t=$tokenId extra=$extra bt=$blockType '
      'band=$band ctx=$ctx skipEob=$skipEob)';
}

/// 9-entry above/left "any-nonzero" entropy context for one MB position.
/// Same shape as the decoder's [EntropyContext] (indices 0..3=Y, 4..5=U,
/// 6..7=V, 8=Y2). Each entry is 0 or 1.
class TokenizerContext {
  final Uint8List above = Uint8List(9);
  final Uint8List left = Uint8List(9);

  void resetAll() {
    for (var i = 0; i < 9; i++) {
      above[i] = 0;
      left[i] = 0;
    }
  }
}

/// Tokenize the 25-block quantized-coefficient buffer of one MB.
///
/// * [qcoeff]  — flat Int16List(400) in raster order, written by the
///               forward-quantizer step (blocks 0..15 = Y, 16..23 = UV,
///               24 = Y2).
/// * [eobs]    — Uint8List(25), per-block last-nonzero-zigzag-pos + 1.
/// * [hasY2]   — true when the MB has a Y2 block (mode != B_PRED/SPLITMV).
/// * [ctx]     — running above/left "nonzero flag" context, updated in
///               place. Caller is responsible for stitching neighbouring
///               MBs together (clearing on left edges, etc.) exactly as
///               the decoder side does.
/// * [output]  — append-only list that receives the emitted [Token]s.
void tokenizeMb({
  required Int16List qcoeff,
  required Uint8List eobs,
  required bool hasY2,
  required TokenizerContext ctx,
  required List<Token> output,
}) {
  final above = ctx.above;
  final left = ctx.left;

  // ---------------- Y2 ----------------
  int planeType;
  if (hasY2) {
    _tokenizeBlock(
      qcoeff: qcoeff,
      coeffOffset: 24 * 16,
      eob: eobs[24],
      blockType: 1,
      startC: 0,
      above: above,
      left: left,
      aboveIdx: kBlock2Above[24],
      leftIdx: kBlock2Left[24],
      output: output,
    );
    planeType = 0; // Y AC plane, skip DC.
  } else {
    planeType = 3; // Y with DC.
  }

  // ---------------- 16 Y ----------------
  for (var b = 0; b < 16; b++) {
    _tokenizeBlock(
      qcoeff: qcoeff,
      coeffOffset: b * 16,
      eob: eobs[b],
      blockType: planeType,
      startC: planeType == 0 ? 1 : 0,
      above: above,
      left: left,
      aboveIdx: kBlock2Above[b],
      leftIdx: kBlock2Left[b],
      output: output,
    );
  }

  // ---------------- 8 UV ----------------
  for (var b = 16; b < 24; b++) {
    _tokenizeBlock(
      qcoeff: qcoeff,
      coeffOffset: b * 16,
      eob: eobs[b],
      blockType: 2,
      startC: 0,
      above: above,
      left: left,
      aboveIdx: kBlock2Above[b],
      leftIdx: kBlock2Left[b],
      output: output,
    );
  }
}

void _tokenizeBlock({
  required Int16List qcoeff,
  required int coeffOffset,
  required int eob,
  required int blockType,
  required int startC,
  required Uint8List above,
  required Uint8List left,
  required int aboveIdx,
  required int leftIdx,
  required List<Token> output,
}) {
  var pt = above[aboveIdx] + left[leftIdx];
  var c = startC;

  // Block has no nonzero coefficients at or beyond startC -> emit a single
  // EOB token, mark context as 0.
  if (c >= eob) {
    output.add(Token(
      tokenId: kDctEobToken,
      extra: 0,
      blockType: blockType,
      band: kCoefBands[c],
      ctx: pt,
      skipEob: false,
    ));
    above[aboveIdx] = 0;
    left[leftIdx] = 0;
    return;
  }

  // First non-skip coefficient (always at zigzag pos `c`, raster pos zigzag[c]).
  // For startC==1 the raster position of zigzag[1] is index 1 (zigzag[1]=1).
  // For startC==0 the raster position is zigzag[0]=0 (DC).
  var rc = _zigzag(c);
  var v = qcoeff[coeffOffset + rc];
  var token = dctTokenForValue[v + kDctMaxValue];
  var extra = dctExtraForValue[v + kDctMaxValue];

  output.add(Token(
    tokenId: token,
    extra: extra,
    blockType: blockType,
    band: kCoefBands[c],
    ctx: pt,
    skipEob: false, // first coef has the leading EOB-or-not decision.
  ));
  pt = kPrevTokenClass[token];
  c++;

  for (; c < eob; c++) {
    rc = _zigzag(c);
    v = qcoeff[coeffOffset + rc];
    token = dctTokenForValue[v + kDctMaxValue];
    extra = dctExtraForValue[v + kDctMaxValue];

    output.add(Token(
      tokenId: token,
      extra: extra,
      blockType: blockType,
      band: kCoefBands[c],
      ctx: pt,
      // libvpx: `skip_eob_node = (pt == 0)`. `pt == 0` means the previous
      // coefficient was ZERO (or it's the start of the block sans-nonzero,
      // which can't reach this branch). After a zero coefficient the
      // decoder does NOT read an EOB prob, so the encoder must also skip
      // emitting that node.
      skipEob: pt == 0,
    ));
    pt = kPrevTokenClass[token];
  }

  // Trailing EOB if we haven't reached the end of the block.
  if (c < 16) {
    output.add(Token(
      tokenId: kDctEobToken,
      extra: 0,
      blockType: blockType,
      band: kCoefBands[c],
      ctx: pt,
      skipEob: false,
    ));
  }

  above[aboveIdx] = 1;
  left[leftIdx] = 1;
}

// kZigzag lives in entropy.dart; re-declared here to keep this module
// self-contained (and the table is tiny / immutable).
const List<int> _kZigZag = <int>[
  0,
  1,
  4,
  8,
  5,
  2,
  3,
  6,
  9,
  12,
  13,
  10,
  7,
  11,
  14,
  15,
];
int _zigzag(int n) => _kZigZag[n];
