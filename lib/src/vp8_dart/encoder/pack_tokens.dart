// Pack a stream of [Token]s into a [BoolEncoder].
//
// Port of `vp8_pack_tokens` in `vp8/encoder/bitstream.c`. The C version
// hand-inlines the bool encoder for speed; we just reuse [BoolEncoder]
// because the rest of the codec already does.
//
// The bit stream produced here is exactly what `decodeMbTokens` (the
// existing dart decoder) consumes — the round-trip test asserts this.

import 'dart:typed_data';

import '../constants/coef_probs.dart';
import 'bool_encoder.dart';
import 'token_tables.dart';
import 'tokenize.dart';

/// Encode every token in [tokens] into [bc] using [coefProbs] (default or
/// frame-updated VP8 coef-prob table; same flat layout the decoder uses).
void packTokens(
  BoolEncoder bc,
  List<Token> tokens,
  List<int> coefProbs,
) {
  for (final t in tokens) {
    // Probability vector for this token slot: 11 entries selected by
    // (blockType, band, ctx) — only the first few are exercised per token.
    final probBase = coefProbIndex(t.blockType, t.band, t.ctx, 0);

    // ----- Tree-coded token id -----
    final enc = kCoefEncodings[t.tokenId];
    var v = enc.value;
    var n = enc.length;
    var i = 0;
    if (t.skipEob) {
      n--;
      i = 2; // start at the ZERO tree node, skip the EOB decision.
    }
    while (n > 0) {
      n--;
      final bb = (v >> n) & 1;
      // libvpx uses prob index `i >> 1` (each tree node has 2 entries).
      bc.writeBool(bb, coefProbs[probBase + (i >> 1)]);
      i = kCoefTree[i + bb];
    }

    // ----- Extra magnitude bits + sign for non-{ZERO,EOB} tokens -----
    final spec = kExtraBits[t.tokenId];
    if (spec.baseVal != 0) {
      final extra = t.extra;

      // Magnitude bits (for cat1..6 only; tokens 1..4 have len=0).
      if (spec.len > 0) {
        final probs = spec.prob!;
        final tree = spec.tree!;
        final mag = extra >> 1;
        var n2 = spec.len;
        var j = 0;
        while (n2 > 0) {
          n2--;
          final bb = (mag >> n2) & 1;
          bc.writeBool(bb, probs[j >> 1]);
          j = tree[j + bb];
        }
      }

      // Sign bit: extra & 1, written at probability 128.
      bc.writeBool(extra & 1, 128);
    }
  }
}

/// As [packTokens] for packed tokens ([packToken]): [data] entries
/// `[start, end)`.
void packTokensPacked(
  BoolEncoder bc,
  Int32List data,
  int start,
  int end,
  List<int> coefProbs,
) {
  for (var k = start; k < end; k++) {
    final t = data[k];
    final tokenId = t & 15;
    final probBase = t >> 17;
    final enc = kCoefEncodings[tokenId];
    final v = enc.value;
    var n = enc.length;
    var i = 0;
    if ((t & 16) != 0) {
      n--;
      i = 2; // start at the ZERO tree node, skip the EOB decision.
    }
    while (n > 0) {
      n--;
      final bb = (v >> n) & 1;
      bc.writeBool(bb, coefProbs[probBase + (i >> 1)]);
      i = kCoefTree[i + bb];
    }
    if (tokenId == kDctEobToken || tokenId == 0) continue;
    final extra = (t >> 5) & 0xfff;
    final spec = kExtraBits[tokenId];
    if (spec.len > 0) {
      final probs = spec.prob!;
      final tree = spec.tree!;
      final mag = extra >> 1;
      var n2 = spec.len;
      var j = 0;
      while (n2 > 0) {
        n2--;
        final bb = (mag >> n2) & 1;
        bc.writeBool(bb, probs[j >> 1]);
        j = tree[j + bb];
      }
    }
    bc.writeBool(extra & 1, 128);
  }
}
