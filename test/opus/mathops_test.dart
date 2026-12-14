@TestOn('vm')
library;

import 'dart:ffi';
import 'dart:math';

import 'package:media_codecs/src/opus_dart/celt/mathops.dart';
import 'package:test/test.dart';

import 'opus_ref.dart';

/// Random int32 values biased towards every magnitude (and edge values).
Iterable<int> _samples(Random r, int n, {int min = -0x80000000}) sync* {
  yield* [
    0,
    1,
    2,
    32767,
    32768,
    65535,
    65536,
    0x3FFFFFFF,
    0x40000000,
    0x7FFFFFFF,
  ].where((v) => v >= min);
  for (var i = 0; i < n; i++) {
    final bits = 1 + r.nextInt(31);
    var v = r.nextInt(1 << 30) * 2 + r.nextInt(2);
    v &= (1 << bits) - 1;
    if (min < 0 && r.nextBool()) v = -v;
    if (v >= min) yield v;
  }
}

void main() {
  group('mathops matches libopus', skip: opusRefSkip, () {
    final r = Random(7);

    void check(
      String cName,
      int Function(int) c,
      int Function(int) d,
      Iterable<int> xs,
    ) {
      for (final x in xs) {
        expect(d(x), c(x), reason: '$cName($x)');
      }
    }

    test('isqrt32', () {
      final c = ref.lib
          .lookupFunction<Uint32 Function(Uint32), int Function(int)>(
            'isqrt32',
          );
      check(
        'isqrt32',
        c,
        isqrt32,
        _samples(r, 20000, min: 1).followedBy([0xFFFFFFFF, 0xFFFFFFFE]),
      );
    });

    test('celt_sqrt', () {
      final c = ref.lib
          .lookupFunction<Int32 Function(Int32), int Function(int)>(
            'celt_sqrt',
          );
      check('celt_sqrt', c, celtSqrt, _samples(r, 50000, min: 0));
    });

    test('celt_rcp', () {
      final c = ref.lib
          .lookupFunction<Int32 Function(Int32), int Function(int)>('celt_rcp');
      check('celt_rcp', c, celtRcp, _samples(r, 50000, min: 1));
    });

    test('celt_rsqrt_norm (domain [0.25, 1) Q16)', () {
      final c = ref.lib
          .lookupFunction<Int16 Function(Int32), int Function(int)>(
            'celt_rsqrt_norm',
          );
      check('celt_rsqrt_norm', c, celtRsqrtNorm, [
        for (var x = 16384; x < 65536; x++) x,
      ]);
    });

    test('celt_cos_norm', () {
      final c = ref.lib
          .lookupFunction<Int16 Function(Int32), int Function(int)>(
            'celt_cos_norm',
          );
      check('celt_cos_norm', c, celtCosNorm, [
        for (var x = -140000; x < 140000; x += 3) x,
      ]);
    });

    test('celt_log2', () {
      final c = ref.lib
          .lookupFunction<Int32 Function(Int32), int Function(int)>(
            'ref_celt_log2',
          );
      check('celt_log2', c, celtLog2, _samples(r, 50000, min: 0));
    });

    test('celt_exp2 (all int16 inputs)', () {
      final c = ref.lib
          .lookupFunction<Int32 Function(Int16), int Function(int)>(
            'ref_celt_exp2',
          );
      check('celt_exp2', c, celtExp2, [for (var x = -32768; x < 32768; x++) x]);
    });

    test('frac_div32', () {
      final c = ref.lib
          .lookupFunction<Int32 Function(Int32, Int32), int Function(int, int)>(
            'frac_div32',
          );
      for (var i = 0; i < 50000; i++) {
        // libopus calls it with |a| <= b (the result is a Q31 fraction).
        final b = 1 + r.nextInt(0x7FFFFFFF);
        final a = r.nextInt(b) * (r.nextBool() ? 1 : -1);
        expect(fracDiv32(a, b), c(a, b), reason: 'frac_div32($a, $b)');
      }
    });

    test('celt_atan2p', () {
      final c = ref.lib
          .lookupFunction<Int32 Function(Int16, Int16), int Function(int, int)>(
            'ref_celt_atan2p',
          );
      for (var i = 0; i < 50000; i++) {
        final y = r.nextInt(32768), x = 1 + r.nextInt(32767);
        if (y == 0 && x == 0) continue;
        expect(celtAtan2p(y, x), c(y, x), reason: 'celt_atan2p($y, $x)');
      }
    });
  });
}
