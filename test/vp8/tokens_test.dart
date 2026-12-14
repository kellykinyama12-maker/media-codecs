// The encoder tokenizes into packed ints; the Token-list API is kept for the
// rate estimators (it unpacks the same tokens). The packed packer is
// separate code from packTokens and must produce the same bitstream.
// Tokenization itself is checked end to end by the libvpx encoder tests.

import 'dart:math';
import 'dart:typed_data';

import 'package:media_codecs/src/vp8_dart/constants/coef_probs.dart';
import 'package:media_codecs/src/vp8_dart/encoder/bool_encoder.dart';
import 'package:media_codecs/src/vp8_dart/encoder/pack_tokens.dart';
import 'package:media_codecs/src/vp8_dart/encoder/tokenize.dart';
import 'package:test/test.dart';

void main() {
  test('packed tokens match Token lists and pack to the same bytes', () {
    final r = Random(5);
    final listCtx = TokenizerContext()..resetAll();
    final packedCtx = TokenizerContext()..resetAll();
    final list = <Token>[];
    final packed = TokenBuffer();
    for (var mb = 0; mb < 200; mb++) {
      final q = Int16List(400);
      final eobs = Uint8List(25);
      for (var b = 0; b < 25; b++) {
        // Mostly sparse blocks, some dense, values up to the cat6 range.
        final eob = r.nextInt(3) == 0 ? 0 : r.nextInt(17);
        eobs[b] = eob;
        for (var i = 0; i < eob; i++) {
          final big = r.nextInt(20) == 0;
          final v = big ? r.nextInt(4096) - 2048 : r.nextInt(9) - 4;
          q[b * 16 + kZigZagForTest[i]] = i == eob - 1 && v == 0 ? 1 : v;
        }
      }
      final hasY2 = r.nextBool();
      tokenizeMb(
          qcoeff: q, eobs: eobs, hasY2: hasY2, ctx: listCtx, output: list);
      tokenizeMbPacked(
          qcoeff: q, eobs: eobs, hasY2: hasY2, ctx: packedCtx, output: packed);
      expect(packedCtx.above, listCtx.above);
      expect(packedCtx.left, listCtx.left);
    }
    expect(packed.length, list.length);
    for (var i = 0; i < list.length; i++) {
      expect(unpackToken(packed.data[i]).toString(), list[i].toString());
    }
    final a = BoolEncoder();
    packTokens(a, list, defaultCoefProbs);
    final b = BoolEncoder();
    packTokensPacked(b, packed.data, 0, packed.length, defaultCoefProbs);
    expect(b.finish(), a.finish());
  });
}

const kZigZagForTest = [0, 1, 4, 8, 5, 2, 3, 6, 9, 12, 13, 10, 7, 11, 14, 15];
