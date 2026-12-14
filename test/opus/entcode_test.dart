@TestOn('vm')
library;

import 'dart:ffi';
import 'dart:math';
import 'dart:typed_data';

import 'package:media_codecs/src/opus_dart/celt/entcode.dart';
import 'package:media_codecs/src/opus_dart/celt/laplace.dart';
import 'package:test/test.dart';

import 'opus_ref.dart';

typedef _Ctx = Pointer<Void>;

/// One random range-coder operation, replayable on encoder and decoder.
class _Op {
  _Op(this.kind, this.a, this.b, this.c, [this.table]);
  final int kind;
  int a; // symbol / value / fl
  final int b;
  final int c;
  final List<int>? table;
}

List<int> _randomIcdf(Random r) {
  final n = 2 + r.nextInt(7);
  final cuts = <int>{};
  while (cuts.length < n - 1) {
    cuts.add(1 + r.nextInt(255));
  }
  return [...(cuts.toList()..sort((x, y) => y - x)), 0];
}

List<_Op> _script(Random r, int count) {
  final ops = <_Op>[];
  for (var i = 0; i < count; i++) {
    switch (r.nextInt(8)) {
      case 0:
        final ft = 2 + r.nextInt(65534);
        final fl = r.nextInt(ft);
        final fh = fl + 1 + r.nextInt(ft - fl);
        ops.add(_Op(0, fl, fh, ft));
      case 1:
        final bits = 1 + r.nextInt(15);
        final ft = 1 << bits;
        final fl = r.nextInt(ft);
        final fh = fl + 1 + r.nextInt(ft - fl);
        ops.add(_Op(1, fl, fh, bits));
      case 2:
        ops.add(_Op(2, r.nextInt(2), 1 + r.nextInt(15), 0));
      case 3:
        final t = _randomIcdf(r);
        ops.add(_Op(3, r.nextInt(t.length), 8, 0, t));
      case 4:
        final ft = 2 + r.nextInt(0xFFFFFFFD);
        ops.add(_Op(4, r.nextInt(ft), ft, 0));
      case 5:
        final nbits = 1 + r.nextInt(25);
        ops.add(_Op(5, r.nextInt(1 << nbits), nbits, 0));
      case 6:
        ops.add(
          _Op(
            6,
            r.nextInt(81) - 40,
            1 + r.nextInt(30000),
            1 + r.nextInt(16000),
          ),
        );
      case 7:
        ops.add(
          _Op(
            7,
            r.nextInt(41) - 20,
            1 + r.nextInt(32766),
            1 + r.nextInt(32000),
          ),
        );
    }
  }
  return ops;
}

void main() {
  test('Dart range coder round-trips a random script', () {
    final r = Random(1);
    for (var iter = 0; iter < 200; iter++) {
      final ops = _script(r, 1 + r.nextInt(200));
      final buf = Uint8List(4000);
      final enc = EcEnc(buf, buf.length);
      for (final op in ops) {
        _encDart(enc, op);
      }
      enc.done();
      expect(enc.error, 0);
      final dec = EcDec(buf, buf.length);
      for (final op in ops) {
        expect(_decDart(dec, op), op.a, reason: 'iter $iter kind ${op.kind}');
      }
    }
  });

  group('matches libopus', skip: opusRefSkip, () {
    late final encInit = ref.lib
        .lookupFunction<
          Void Function(_Ctx, Pointer<Uint8>, Uint32),
          void Function(_Ctx, Pointer<Uint8>, int)
        >('ec_enc_init');
    late final decInit = ref.lib
        .lookupFunction<
          Void Function(_Ctx, Pointer<Uint8>, Uint32),
          void Function(_Ctx, Pointer<Uint8>, int)
        >('ec_dec_init');
    late final encDone = ref.lib
        .lookupFunction<Void Function(_Ctx), void Function(_Ctx)>(
          'ec_enc_done',
        );
    late final encode = ref.lib
        .lookupFunction<
          Void Function(_Ctx, Uint32, Uint32, Uint32),
          void Function(_Ctx, int, int, int)
        >('ec_encode');
    late final encodeBin = ref.lib
        .lookupFunction<
          Void Function(_Ctx, Uint32, Uint32, Uint32),
          void Function(_Ctx, int, int, int)
        >('ec_encode_bin');
    late final encBitLogp = ref.lib
        .lookupFunction<
          Void Function(_Ctx, Int32, Uint32),
          void Function(_Ctx, int, int)
        >('ec_enc_bit_logp');
    late final encIcdf = ref.lib
        .lookupFunction<
          Void Function(_Ctx, Int32, Pointer<Uint8>, Uint32),
          void Function(_Ctx, int, Pointer<Uint8>, int)
        >('ec_enc_icdf');
    late final encUint = ref.lib
        .lookupFunction<
          Void Function(_Ctx, Uint32, Uint32),
          void Function(_Ctx, int, int)
        >('ec_enc_uint');
    late final encBits = ref.lib
        .lookupFunction<
          Void Function(_Ctx, Uint32, Uint32),
          void Function(_Ctx, int, int)
        >('ec_enc_bits');
    late final lapEnc = ref.lib
        .lookupFunction<
          Void Function(_Ctx, Pointer<Int32>, Uint32, Int32),
          void Function(_Ctx, Pointer<Int32>, int, int)
        >('ec_laplace_encode');
    late final lapEncP0 = ref.lib
        .lookupFunction<
          Void Function(_Ctx, Int32, Uint16, Uint16),
          void Function(_Ctx, int, int, int)
        >('ec_laplace_encode_p0');
    late final decode = ref.lib
        .lookupFunction<Uint32 Function(_Ctx, Uint32), int Function(_Ctx, int)>(
          'ec_decode',
        );
    late final decodeBin = ref.lib
        .lookupFunction<Uint32 Function(_Ctx, Uint32), int Function(_Ctx, int)>(
          'ec_decode_bin',
        );
    late final decUpdate = ref.lib
        .lookupFunction<
          Void Function(_Ctx, Uint32, Uint32, Uint32),
          void Function(_Ctx, int, int, int)
        >('ec_dec_update');
    late final decBitLogp = ref.lib
        .lookupFunction<Int32 Function(_Ctx, Uint32), int Function(_Ctx, int)>(
          'ec_dec_bit_logp',
        );
    late final decIcdf = ref.lib
        .lookupFunction<
          Int32 Function(_Ctx, Pointer<Uint8>, Uint32),
          int Function(_Ctx, Pointer<Uint8>, int)
        >('ec_dec_icdf');
    late final decUint = ref.lib
        .lookupFunction<Uint32 Function(_Ctx, Uint32), int Function(_Ctx, int)>(
          'ec_dec_uint',
        );
    late final decBits = ref.lib
        .lookupFunction<Uint32 Function(_Ctx, Uint32), int Function(_Ctx, int)>(
          'ec_dec_bits',
        );
    late final lapDec = ref.lib
        .lookupFunction<
          Int32 Function(_Ctx, Uint32, Int32),
          int Function(_Ctx, int, int)
        >('ec_laplace_decode');
    late final lapDecP0 = ref.lib
        .lookupFunction<
          Int32 Function(_Ctx, Uint16, Uint16),
          int Function(_Ctx, int, int)
        >('ec_laplace_decode_p0');

    void expectSameState(EcCtx d, _Ctx c, String where) {
      expect(d.rng, ref.ecRng(c), reason: '$where rng');
      expect(d.tell(), ref.ecTell(c), reason: '$where tell');
      expect(d.tellFrac(), ref.ecTellFrac(c), reason: '$where tellFrac');
      expect(d.error, ref.ecError(c), reason: '$where error');
    }

    test('encoder and decoder are bit-exact on random scripts', () {
      final r = Random(42);
      for (var iter = 0; iter < 300; iter++) {
        final scope = NativeScope();
        try {
          // Small buffers on some iterations exercise the overflow paths.
          final size = iter.isEven ? 4000 : 20 + r.nextInt(200);
          final ops = _script(r, 1 + r.nextInt(250));

          final cCtx = scope.alloc<Void>(ref.ecCtxSize);
          final cBuf = scope.alloc<Uint8>(size);
          encInit(cCtx, cBuf, size);
          final dBuf = Uint8List(size);
          final dEnc = EcEnc(dBuf, size);
          final cVal = scope.alloc<Int32>(4);

          for (var i = 0; i < ops.length; i++) {
            final op = ops[i];
            switch (op.kind) {
              case 0:
                encode(cCtx, op.a, op.b, op.c);
              case 1:
                encodeBin(cCtx, op.a, op.b, op.c);
              case 2:
                encBitLogp(cCtx, op.a, op.b);
              case 3:
                encIcdf(cCtx, op.a, scope.bytes(op.table!), op.b);
              case 4:
                encUint(cCtx, op.a, op.b);
              case 5:
                encBits(cCtx, op.a, op.b);
              case 6:
                cVal.value = op.a;
                lapEnc(cCtx, cVal, op.b, op.c);
              case 7:
                lapEncP0(cCtx, op.a, op.b, op.c);
            }
            _encDart(dEnc, op);
            if (op.kind == 6) expect(op.a, cVal.value, reason: 'laplace val');
            expectSameState(dEnc, cCtx, 'iter $iter enc op $i');
          }
          encDone(cCtx);
          dEnc.done();
          expectSameState(dEnc, cCtx, 'iter $iter done');
          expect(dBuf, scope.copyBytes(cBuf, size), reason: 'iter $iter');

          final dDec = EcDec(dBuf, size);
          decInit(cCtx, cBuf, size);
          expectSameState(dDec, cCtx, 'iter $iter dec init');
          for (var i = 0; i < ops.length; i++) {
            final op = ops[i];
            int cOut;
            switch (op.kind) {
              case 0:
                cOut = decode(cCtx, op.c);
                decUpdate(cCtx, op.a, op.b, op.c);
              case 1:
                cOut = decodeBin(cCtx, op.c);
                decUpdate(cCtx, op.a, op.b, 1 << op.c);
              case 2:
                cOut = decBitLogp(cCtx, op.b);
              case 3:
                cOut = decIcdf(cCtx, scope.bytes(op.table!), op.b);
              case 4:
                cOut = decUint(cCtx, op.b);
              case 5:
                cOut = decBits(cCtx, op.b);
              case 6:
                cOut = lapDec(cCtx, op.b, op.c);
              default:
                cOut = lapDecP0(cCtx, op.b, op.c);
            }
            final dOut = _decDart(dDec, op, raw: true);
            expect(dOut, cOut, reason: 'iter $iter dec op $i');
            expectSameState(dDec, cCtx, 'iter $iter dec op $i');
          }
        } finally {
          scope.free();
        }
      }
    });
  });
}

void _encDart(EcEnc enc, _Op op) {
  switch (op.kind) {
    case 0:
      enc.encode(op.a, op.b, op.c);
    case 1:
      enc.encodeBin(op.a, op.b, op.c);
    case 2:
      enc.bitLogp(op.a, op.b);
    case 3:
      enc.icdf(op.a, op.table!, op.b);
    case 4:
      enc.uint(op.a, op.b);
    case 5:
      enc.bits(op.a, op.b);
    case 6:
      op.a = ecLaplaceEncode(enc, op.a, op.b, op.c);
    case 7:
      ecLaplaceEncodeP0(enc, op.a, op.b, op.c);
  }
}

/// Decodes [op]; returns the decoded symbol/value. With [raw], returns what
/// the C decode entry point returns (before `ec_dec_update`).
int _decDart(EcDec dec, _Op op, {bool raw = false}) {
  switch (op.kind) {
    case 0:
      final s = dec.decode(op.c);
      dec.update(op.a, op.b, op.c);
      return raw || (s >= op.a && s < op.b) ? (raw ? s : op.a) : -1;
    case 1:
      final s = dec.decodeBin(op.c);
      dec.update(op.a, op.b, 1 << op.c);
      return raw || (s >= op.a && s < op.b) ? (raw ? s : op.a) : -1;
    case 2:
      return dec.bitLogp(op.b);
    case 3:
      return dec.icdf(op.table!, op.b);
    case 4:
      return dec.uint(op.b);
    case 5:
      return dec.bits(op.b);
    case 6:
      return ecLaplaceDecode(dec, op.b, op.c);
    default:
      return ecLaplaceDecodeP0(dec, op.b, op.c);
  }
}
