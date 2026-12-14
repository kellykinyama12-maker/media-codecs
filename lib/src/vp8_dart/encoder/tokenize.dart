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

import '../constants/coef_probs.dart'
    show coefBands, entropyNodes, prevCoefContexts;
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
  final buf = _scratch..clear();
  tokenizeMbPacked(
      qcoeff: qcoeff, eobs: eobs, hasY2: hasY2, ctx: ctx, output: buf);
  final d = buf.data;
  for (var i = 0; i < buf.length; i++) {
    output.add(unpackToken(d[i]));
  }
}

final TokenBuffer _scratch = TokenBuffer();

/// Growable buffer of packed tokens (see [packToken]); reused across MBs and
/// frames so tokenizing allocates nothing per coefficient.
final class TokenBuffer {
  Int32List data = Int32List(1024);
  int length = 0;

  void clear() => length = 0;

  @pragma('vm:prefer-inline')
  void add(int packed) {
    if (length == data.length) {
      data = Int32List(data.length * 2)..setRange(0, length, data);
    }
    data[length++] = packed;
  }
}

/// Packs one token: id (bits 0-3), skipEob (bit 4), extra (bits 5-16, sign
/// in bit 0 and magnitude bits above), and the coefficient-probability base
/// index `coefProbIndex(blockType, band, ctx, 0)` (bits 17+).
@pragma('vm:prefer-inline')
int packToken(int tokenId, int extra, int probBase, bool skipEob) =>
    tokenId | (skipEob ? 16 : 0) | (extra << 5) | (probBase << 17);

Token unpackToken(int p) {
  final q = (p >> 17) ~/ entropyNodes;
  return Token(
    tokenId: p & 15,
    extra: (p >> 5) & 0xfff,
    blockType: q ~/ (coefBands * prevCoefContexts),
    band: (q ~/ prevCoefContexts) % coefBands,
    ctx: q % prevCoefContexts,
    skipEob: (p & 16) != 0,
  );
}

/// As [tokenizeMb], appending packed tokens to [output].
void tokenizeMbPacked({
  required Int16List qcoeff,
  required Uint8List eobs,
  required bool hasY2,
  required TokenizerContext ctx,
  required TokenBuffer output,
}) {
  final above = ctx.above;
  final left = ctx.left;
  int planeType;
  if (hasY2) {
    _tokenizeBlock(qcoeff, 24 * 16, eobs[24], 1, 0, above, left,
        kBlock2Above[24], kBlock2Left[24], output);
    planeType = 0; // Y AC plane, skip DC.
  } else {
    planeType = 3; // Y with DC.
  }
  final startC = planeType == 0 ? 1 : 0;
  for (var b = 0; b < 16; b++) {
    _tokenizeBlock(qcoeff, b * 16, eobs[b], planeType, startC, above, left,
        kBlock2Above[b], kBlock2Left[b], output);
  }
  for (var b = 16; b < 24; b++) {
    _tokenizeBlock(qcoeff, b * 16, eobs[b], 2, 0, above, left, kBlock2Above[b],
        kBlock2Left[b], output);
  }
}

void _tokenizeBlock(
  Int16List qcoeff,
  int coeffOffset,
  int eob,
  int blockType,
  int startC,
  Uint8List above,
  Uint8List left,
  int aboveIdx,
  int leftIdx,
  TokenBuffer output,
) {
  // Probability base for (blockType, band, ctx) is
  // ((blockType * 8 + band) * 3 + ctx) * 11.
  final typeBase = blockType * coefBands;
  int probBase(int c, int pt) =>
      ((typeBase + kCoefBands[c]) * prevCoefContexts + pt) * entropyNodes;

  var pt = above[aboveIdx] + left[leftIdx];
  var c = startC;

  // No nonzero coefficient at or beyond startC: a single EOB token.
  if (c >= eob) {
    output.add(packToken(kDctEobToken, 0, probBase(c, pt), false));
    above[aboveIdx] = 0;
    left[leftIdx] = 0;
    return;
  }

  // The first token carries the leading EOB-or-not decision.
  var v = qcoeff[coeffOffset + _kZigZag[c]];
  var token = dctTokenForValue[v + kDctMaxValue];
  output.add(packToken(
      token, dctExtraForValue[v + kDctMaxValue], probBase(c, pt), false));
  pt = kPrevTokenClass[token];
  c++;

  for (; c < eob; c++) {
    v = qcoeff[coeffOffset + _kZigZag[c]];
    token = dctTokenForValue[v + kDctMaxValue];
    // libvpx: `skip_eob_node = (pt == 0)`. After a ZERO token the decoder
    // does not read an EOB decision, so the encoder must not write one.
    output.add(packToken(
        token, dctExtraForValue[v + kDctMaxValue], probBase(c, pt), pt == 0));
    pt = kPrevTokenClass[token];
  }

  // Trailing EOB if we haven't reached the end of the block.
  if (c < 16) {
    output.add(packToken(kDctEobToken, 0, probBase(c, pt), false));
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
