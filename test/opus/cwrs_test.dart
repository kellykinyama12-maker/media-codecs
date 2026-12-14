@TestOn('vm')
library;

import 'dart:ffi';
import 'dart:math';
import 'dart:typed_data';

import 'package:media_codecs/src/opus_dart/celt/cwrs.dart';
import 'package:media_codecs/src/opus_dart/celt/entcode.dart';
import 'package:test/test.dart';

import 'opus_ref.dart';

typedef _Ctx = Pointer<Void>;

/// (n, k) pairs CELT can code: both U(n, k) and U(n, k+1) are in the packed
/// table. Row `a` of C `CELT_PVQ_U_ROW` holds U(a, b) for a <= b < end(a).
List<(int, int)> _validNk() {
  const row = [
    0, 176, 351, 525, 698, 870, 1041, 1131, 1178, 1207, 1226, //
    1240, 1248, 1254, 1257,
  ];
  bool inTable(int n, int k) {
    final a = min(n, k), b = max(n, k);
    if (a > 14) return false;
    final end = a < 14 ? row[a + 1] + a + 1 : 1272;
    return row[a] + b < end;
  }

  return [
    for (var n = 2; n <= 176; n++)
      for (var k = 1; k <= 128; k++)
        if (inTable(n, k) && inTable(n, k + 1) && pvqV(n, k) <= 0xFFFFFFFF)
          (n, k),
  ];
}

Int32List _randomPulses(Random r, int n, int k) {
  final y = Int32List(n);
  for (var p = 0; p < k; p++) {
    y[r.nextInt(n)]++;
  }
  for (var i = 0; i < n; i++) {
    if (r.nextBool()) y[i] = -y[i];
  }
  return y;
}

void main() {
  test('pulse vectors round-trip', () {
    final r = Random(3);
    final nk = _validNk();
    for (var iter = 0; iter < 3000; iter++) {
      final (n, k) = nk[r.nextInt(nk.length)];
      final y = _randomPulses(r, n, k);
      final buf = Uint8List(64);
      final enc = EcEnc(buf, buf.length);
      encodePulses(y, 0, n, k, enc);
      enc.done();
      final out = Int32List(n + 2);
      final yy = decodePulses(out, 1, n, k, EcDec(buf, buf.length));
      expect(out.sublist(1, n + 1), y, reason: 'n=$n k=$k');
      expect(yy, y.fold<int>(0, (s, v) => s + v * v));
    }
  });

  test('matches libopus', skip: opusRefSkip, () {
    final encInit = ref.lib
        .lookupFunction<
          Void Function(_Ctx, Pointer<Uint8>, Uint32),
          void Function(_Ctx, Pointer<Uint8>, int)
        >('ec_enc_init');
    final decInit = ref.lib
        .lookupFunction<
          Void Function(_Ctx, Pointer<Uint8>, Uint32),
          void Function(_Ctx, Pointer<Uint8>, int)
        >('ec_dec_init');
    final encDone = ref.lib
        .lookupFunction<Void Function(_Ctx), void Function(_Ctx)>(
          'ec_enc_done',
        );
    final cEncode = ref.lib
        .lookupFunction<
          Void Function(Pointer<Int32>, Int32, Int32, _Ctx),
          void Function(Pointer<Int32>, int, int, _Ctx)
        >('encode_pulses');
    final cDecode = ref.lib
        .lookupFunction<
          Int32 Function(Pointer<Int32>, Int32, Int32, _Ctx),
          int Function(Pointer<Int32>, int, int, _Ctx)
        >('decode_pulses');

    final r = Random(11);
    final nk = _validNk();
    // Every (n, k) at least once, then random ones.
    final cases = [
      ...nk,
      for (var i = 0; i < 5000; i++) nk[r.nextInt(nk.length)],
    ];
    final scope = NativeScope();
    try {
      final ctx = scope.alloc<Void>(ref.ecCtxSize);
      final cBuf = scope.alloc<Uint8>(64);
      final cY = scope.alloc<Int32>(4 * 180);
      for (final (n, k) in cases) {
        final y = _randomPulses(r, n, k);
        cY.asTypedList(n).setAll(0, y);
        encInit(ctx, cBuf, 64);
        cEncode(cY, n, k, ctx);
        encDone(ctx);
        final dBuf = Uint8List(64);
        final enc = EcEnc(dBuf, 64);
        encodePulses(y, 0, n, k, enc);
        enc.done();
        expect(dBuf, cBuf.asTypedList(64), reason: 'encode n=$n k=$k');

        decInit(ctx, cBuf, 64);
        final cYy = cDecode(cY, n, k, ctx);
        final dY = Int32List(n);
        final dYy = decodePulses(dY, 0, n, k, EcDec(dBuf, 64));
        expect(dY, cY.asTypedList(n), reason: 'decode n=$n k=$k');
        expect(dYy, cYy, reason: 'yy n=$n k=$k');
      }
    } finally {
      scope.free();
    }
  });
}
