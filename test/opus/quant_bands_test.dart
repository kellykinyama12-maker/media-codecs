@TestOn('vm')
library;

import 'dart:ffi';
import 'dart:math';
import 'dart:typed_data';

import 'package:media_codecs/src/opus_dart/celt/entcode.dart';
import 'package:media_codecs/src/opus_dart/celt/modes.dart';
import 'package:media_codecs/src/opus_dart/celt/quant_bands.dart';
import 'package:test/test.dart';

import 'opus_ref.dart';

typedef _P = Pointer<Void>;
typedef _I = Pointer<Int32>;
typedef _S = Pointer<Int16>;

void main() {
  group('quant_bands matches libopus', skip: opusRefSkip, () {
    const m = mode48000_960_120;
    late final _P cMode;
    setUpAll(() {
      final create = ref.lib
          .lookupFunction<
            _P Function(Int32, Int32, _I),
            _P Function(int, int, _I)
          >('opus_custom_mode_create');
      final err = NativeScope();
      cMode = create(48000, 960, err.alloc<Int32>(4));
      err.free();
    });

    test('coarse/fine/finalise encode and decode', () {
      final lib = ref.lib;
      final encInit = lib
          .lookupFunction<
            Void Function(_P, Pointer<Uint8>, Uint32),
            void Function(_P, Pointer<Uint8>, int)
          >('ec_enc_init');
      final decInit = lib
          .lookupFunction<
            Void Function(_P, Pointer<Uint8>, Uint32),
            void Function(_P, Pointer<Uint8>, int)
          >('ec_dec_init');
      final encDone = lib.lookupFunction<Void Function(_P), void Function(_P)>(
        'ec_enc_done',
      );
      final decBitLogp = lib
          .lookupFunction<Int32 Function(_P, Uint32), int Function(_P, int)>(
            'ec_dec_bit_logp',
          );
      final cCoarse = lib
          .lookupFunction<
            Void Function(
              _P,
              Int32,
              Int32,
              Int32,
              _S,
              _S,
              Uint32,
              _S,
              _P,
              Int32,
              Int32,
              Int32,
              Int32,
              _I,
              Int32,
              Int32,
              Int32,
            ),
            void Function(
              _P,
              int,
              int,
              int,
              _S,
              _S,
              int,
              _S,
              _P,
              int,
              int,
              int,
              int,
              _I,
              int,
              int,
              int,
            )
          >('quant_coarse_energy');
      final cFine = lib
          .lookupFunction<
            Void Function(_P, Int32, Int32, _S, _S, _I, _P, Int32),
            void Function(_P, int, int, _S, _S, _I, _P, int)
          >('quant_fine_energy');
      final cFinal = lib
          .lookupFunction<
            Void Function(_P, Int32, Int32, _S, _S, _I, _I, Int32, _P, Int32),
            void Function(_P, int, int, _S, _S, _I, _I, int, _P, int)
          >('quant_energy_finalise');
      final cUnCoarse = lib
          .lookupFunction<
            Void Function(_P, Int32, Int32, _S, Int32, _P, Int32, Int32),
            void Function(_P, int, int, _S, int, _P, int, int)
          >('unquant_coarse_energy');
      final cUnFine = lib
          .lookupFunction<
            Void Function(_P, Int32, Int32, _S, _I, _P, Int32),
            void Function(_P, int, int, _S, _I, _P, int)
          >('unquant_fine_energy');
      final cUnFinal = lib
          .lookupFunction<
            Void Function(_P, Int32, Int32, _S, _I, _I, Int32, _P, Int32),
            void Function(_P, int, int, _S, _I, _I, int, _P, int)
          >('unquant_energy_finalise');

      final r = Random(17);
      final scope = NativeScope();
      try {
        final ctx = scope.alloc<Void>(ref.ecCtxSize);
        final cBuf = scope.alloc<Uint8>(1275);
        final cE = scope.alloc<Int16>(2 * 42);
        final cOld = scope.alloc<Int16>(2 * 42);
        final cErr = scope.alloc<Int16>(2 * 42);
        final cFq = scope.alloc<Int32>(4 * 21);
        final cFp = scope.alloc<Int32>(4 * 21);
        final cDelayed = scope.alloc<Int32>(4);

        for (var iter = 0; iter < 3000; iter++) {
          final ch = 1 + r.nextInt(2);
          final lm = r.nextInt(4);
          final start = r.nextInt(5) == 0 ? 17 : 0;
          final end = start == 17 ? 21 : 13 + r.nextInt(9);
          final effEnd = end;
          final nbBytes = 2 + r.nextInt(r.nextBool() ? 20 : 1273);
          final budget = nbBytes * 8;
          final n = 2 * 21;
          final e = Int16List(n), old = Int16List(n);
          for (var i = 0; i < n; i++) {
            e[i] = r.nextInt(32000) - 20000;
            old[i] = r.nextBool()
                ? e[i] + r.nextInt(4000) - 2000
                : r.nextInt(32000) - 28672;
          }
          final fq = Int32List(21), fp = Int32List(21);
          for (var i = 0; i < 21; i++) {
            fq[i] = r.nextInt(9);
            fp[i] = r.nextInt(2);
          }
          final forceIntra = r.nextInt(8) == 0;
          final twoPass = r.nextBool();
          final lossRate = r.nextInt(30);
          final lfe = r.nextInt(20) == 0;
          final delayed0 = r.nextInt(400);
          final bitsLeft = r.nextInt(60);
          final why =
              'iter=$iter c=$ch lm=$lm start=$start end=$end '
              'bytes=$nbBytes';

          // C encode.
          cE.asTypedList(n).setAll(0, e);
          cOld.asTypedList(n).setAll(0, old);
          cErr.asTypedList(n).fillRange(0, n, 0);
          cFq.asTypedList(21).setAll(0, fq);
          cFp.asTypedList(21).setAll(0, fp);
          cDelayed.value = delayed0;
          encInit(ctx, cBuf, nbBytes);
          cCoarse(
            cMode,
            start,
            end,
            effEnd,
            cE,
            cOld,
            budget,
            cErr,
            ctx,
            ch,
            lm,
            nbBytes,
            forceIntra ? 1 : 0,
            cDelayed,
            twoPass ? 1 : 0,
            lossRate,
            lfe ? 1 : 0,
          );
          final cOldCoarse = Int16List.fromList(cOld.asTypedList(n));
          cFine(cMode, start, end, cOld, cErr, cFq, ctx, ch);
          cFinal(cMode, start, end, cOld, cErr, cFq, cFp, bitsLeft, ctx, ch);
          encDone(ctx);

          // Dart encode.
          final dOld = Int16List.fromList(old), dErr = Int16List(n);
          final dBuf = Uint8List(nbBytes);
          final enc = EcEnc(dBuf, nbBytes);
          final delayed = quantCoarseEnergy(
            m,
            start,
            end,
            effEnd,
            e,
            dOld,
            budget,
            dErr,
            enc,
            ch,
            lm,
            nbBytes,
            forceIntra,
            delayed0,
            twoPass,
            lossRate,
            lfe,
          );
          expect(dOld, cOldCoarse, reason: 'coarse old $why');
          expect(delayed, cDelayed.value, reason: 'delayedIntra $why');
          quantFineEnergy(m, start, end, dOld, dErr, fq, enc, ch);
          quantEnergyFinalise(
            m,
            start,
            end,
            dOld,
            dErr,
            fq,
            fp,
            bitsLeft,
            enc,
            ch,
          );
          enc.done();
          expect(dOld, cOld.asTypedList(n), reason: 'old $why');
          // Outside [start, end) C's `error` holds uninitialised stack data.
          for (var c = 0; c < ch; c++) {
            for (var i = start; i < end; i++) {
              expect(dErr[i + 21 * c], cErr[i + 21 * c], reason: 'error $why');
            }
          }
          expect(dBuf, cBuf.asTypedList(nbBytes), reason: 'bytes $why');

          // Decode both (intra flag read as celt_decoder does).
          final oldDec = Int16List.fromList(old);
          cOld.asTypedList(n).setAll(0, old);
          decInit(ctx, cBuf, nbBytes);
          final dec = EcDec(dBuf, nbBytes);
          final cIntra = dec.tell() + 3 <= budget ? decBitLogp(ctx, 3) : 0;
          final dIntra = dec.tell() + 3 <= budget ? dec.bitLogp(3) : 0;
          expect(dIntra, cIntra);
          cUnCoarse(cMode, start, end, cOld, cIntra, ctx, ch, lm);
          unquantCoarseEnergy(m, start, end, oldDec, dIntra, dec, ch, lm);
          expect(oldDec, cOld.asTypedList(n), reason: 'unquant coarse $why');
          cUnFine(cMode, start, end, cOld, cFq, ctx, ch);
          unquantFineEnergy(m, start, end, oldDec, fq, dec, ch);
          cUnFinal(cMode, start, end, cOld, cFq, cFp, bitsLeft, ctx, ch);
          unquantEnergyFinalise(
            m,
            start,
            end,
            oldDec,
            fq,
            fp,
            bitsLeft,
            dec,
            ch,
          );
          expect(oldDec, cOld.asTypedList(n), reason: 'unquant $why');
          // Decoder reconstructs the encoder's quantised energies (when the
          // random fine-bit allocation actually fit in the packet).
          if (enc.error != 0) continue;
          for (var c = 0; c < ch; c++) {
            for (var i = start; i < end; i++) {
              expect(oldDec[i + c * 21], dOld[i + c * 21], reason: why);
            }
          }
        }
      } finally {
        scope.free();
      }
    });

    test('amp2Log2', () {
      final c = ref.lib
          .lookupFunction<
            Void Function(_P, Int32, Int32, _I, _S, Int32),
            void Function(_P, int, int, _I, _S, int)
          >('amp2Log2');
      final r = Random(19);
      final scope = NativeScope();
      final cE = scope.alloc<Int32>(4 * 42);
      final cL = scope.alloc<Int16>(2 * 42);
      for (var iter = 0; iter < 2000; iter++) {
        final ch = 1 + r.nextInt(2);
        final end = 13 + r.nextInt(9);
        final effEnd = end - r.nextInt(3);
        final e = Int32List.fromList([
          for (var i = 0; i < 42; i++) r.nextInt(1 << (1 + r.nextInt(30))),
        ]);
        cE.asTypedList(42).setAll(0, e);
        c(cMode, effEnd, end, cE, cL, ch);
        final d = Int16List(42);
        amp2Log2(m, effEnd, end, e, d, ch);
        for (var k = 0; k < ch; k++) {
          for (var i = 0; i < end; i++) {
            expect(d[i + 21 * k], cL[i + 21 * k], reason: 'iter $iter');
          }
        }
      }
      scope.free();
    });
  });
}
