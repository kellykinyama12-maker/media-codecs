@TestOn('vm')
library;

import 'dart:ffi';
import 'dart:math';
import 'dart:typed_data';

import 'package:media_codecs/src/opus_dart/celt/celt.dart';
import 'package:media_codecs/src/opus_dart/celt/entcode.dart';
import 'package:media_codecs/src/opus_dart/celt/modes.dart';
import 'package:media_codecs/src/opus_dart/celt/rate.dart';
import 'package:test/test.dart';

import 'opus_ref.dart';

typedef _P = Pointer<Void>;
typedef _I = Pointer<Int32>;

void main() {
  group('CELT rate / caps / comb filter match libopus', skip: opusRefSkip, () {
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
      expect(cMode, isNot(nullptr));
    });

    test('init_caps', () {
      final c = ref.lib
          .lookupFunction<
            Void Function(_P, _I, Int32, Int32),
            void Function(_P, _I, int, int)
          >('init_caps');
      final scope = NativeScope();
      final cCap = scope.alloc<Int32>(4 * 21);
      for (var lm = 0; lm <= 3; lm++) {
        for (var ch = 1; ch <= 2; ch++) {
          final d = Int32List(21);
          initCaps(m, d, lm, ch);
          c(cMode, cCap, lm, ch);
          expect(d, cCap.asTypedList(21), reason: 'lm=$lm c=$ch');
        }
      }
      scope.free();
    });

    test('bits2pulses / pulses2bits', () {
      final b2p = ref.lib
          .lookupFunction<
            Int32 Function(_P, Int32, Int32, Int32),
            int Function(_P, int, int, int)
          >('ref_bits2pulses');
      final p2b = ref.lib
          .lookupFunction<
            Int32 Function(_P, Int32, Int32, Int32),
            int Function(_P, int, int, int)
          >('ref_pulses2bits');
      for (var lm = -1; lm <= 3; lm++) {
        for (var band = 0; band < 21; band++) {
          final idx = m.cache.index[(lm + 1) * 21 + band];
          if (idx < 0) continue;
          final maxK = m.cache.bits[idx];
          for (var bits = 0; bits < 300; bits++) {
            expect(
              bits2pulses(m, band, lm, bits),
              b2p(cMode, band, lm, bits),
              reason: 'b2p band=$band lm=$lm bits=$bits',
            );
          }
          for (var k = 0; k <= maxK; k++) {
            expect(pulses2bits(m, band, lm, k), p2b(cMode, band, lm, k));
          }
        }
      }
    });

    test('clt_compute_allocation (encode and decode)', () {
      final cAlloc = ref.lib
          .lookupFunction<
            Int32 Function(
              _P,
              Int32,
              Int32,
              _I,
              _I,
              Int32,
              _I,
              _I,
              Int32,
              _I,
              _I,
              _I,
              _I,
              Int32,
              Int32,
              _P,
              Int32,
              Int32,
              Int32,
            ),
            int Function(
              _P,
              int,
              int,
              _I,
              _I,
              int,
              _I,
              _I,
              int,
              _I,
              _I,
              _I,
              _I,
              int,
              int,
              _P,
              int,
              int,
              int,
            )
          >('clt_compute_allocation');
      final encInit = ref.lib
          .lookupFunction<
            Void Function(_P, Pointer<Uint8>, Uint32),
            void Function(_P, Pointer<Uint8>, int)
          >('ec_enc_init');
      final decInit = ref.lib
          .lookupFunction<
            Void Function(_P, Pointer<Uint8>, Uint32),
            void Function(_P, Pointer<Uint8>, int)
          >('ec_dec_init');
      final encDone = ref.lib
          .lookupFunction<Void Function(_P), void Function(_P)>('ec_enc_done');

      final r = Random(5);
      final scope = NativeScope();
      try {
        final ctx = scope.alloc<Void>(ref.ecCtxSize);
        final cBuf = scope.alloc<Uint8>(64);
        final cOffsets = scope.alloc<Int32>(4 * 21);
        final cCap = scope.alloc<Int32>(4 * 21);
        final cIntensity = scope.alloc<Int32>(4);
        final cDual = scope.alloc<Int32>(4);
        final cBalance = scope.alloc<Int32>(4);
        final cPulses = scope.alloc<Int32>(4 * 21);
        final cEbits = scope.alloc<Int32>(4 * 21);
        final cFine = scope.alloc<Int32>(4 * 21);

        for (var iter = 0; iter < 4000; iter++) {
          final ch = 1 + r.nextInt(2);
          final lm = r.nextInt(4);
          final start = r.nextInt(5) == 0 ? 17 : 0;
          final end = start == 17 ? 21 : 13 + r.nextInt(9);
          final cap = Int32List(21);
          initCaps(m, cap, lm, ch);
          final offsets = Int32List(21);
          for (var j = start; j < end; j++) {
            if (r.nextInt(6) == 0) offsets[j] = 8 * (1 + r.nextInt(40));
          }
          final trim = r.nextInt(11);
          final total = r.nextInt(r.nextBool() ? 2000 : 1275 * 64);
          final intensity = start + r.nextInt(end - start + 1);
          final dual = r.nextInt(2);
          final prev = r.nextInt(22);
          final sigBw = r.nextInt(21);
          final why =
              'iter=$iter c=$ch lm=$lm start=$start end=$end '
              'total=$total trim=$trim';

          // Encode with both.
          cOffsets.asTypedList(21).setAll(0, offsets);
          cCap.asTypedList(21).setAll(0, cap);
          cIntensity.value = intensity;
          cDual.value = dual;
          encInit(ctx, cBuf, 64);
          final cCoded = cAlloc(
            cMode,
            start,
            end,
            cOffsets,
            cCap,
            trim,
            cIntensity,
            cDual,
            total,
            cBalance,
            cPulses,
            cEbits,
            cFine,
            ch,
            lm,
            ctx,
            1,
            prev,
            sigBw,
          );
          encDone(ctx);

          final dBuf = Uint8List(64);
          final enc = EcEnc(dBuf, 64);
          final out = AllocResult()
            ..intensity = intensity
            ..dualStereo = dual;
          final pulses = Int32List(21), ebits = Int32List(21);
          final fine = Int32List(21);
          final dCoded = cltComputeAllocation(
            m,
            start,
            end,
            offsets,
            cap,
            trim,
            out,
            total,
            pulses,
            ebits,
            fine,
            ch,
            lm,
            enc,
            true,
            prev,
            sigBw,
          );
          enc.done();

          void same(String what) {
            expect(dCoded, cCoded, reason: '$what codedBands $why');
            expect(out.intensity, cIntensity.value, reason: '$what int $why');
            expect(out.dualStereo, cDual.value, reason: '$what dual $why');
            expect(out.balance, cBalance.value, reason: '$what bal $why');
            for (var j = start; j < end; j++) {
              expect(pulses[j], cPulses[j], reason: '$what pulses[$j] $why');
              expect(ebits[j], cEbits[j], reason: '$what ebits[$j] $why');
              expect(fine[j], cFine[j], reason: '$what fine[$j] $why');
            }
          }

          same('enc');
          expect(dBuf, cBuf.asTypedList(64), reason: 'bytes $why');

          // Decode both from the coded bytes.
          decInit(ctx, cBuf, 64);
          final cCoded2 = cAlloc(
            cMode,
            start,
            end,
            cOffsets,
            cCap,
            trim,
            cIntensity,
            cDual,
            total,
            cBalance,
            cPulses,
            cEbits,
            cFine,
            ch,
            lm,
            ctx,
            0,
            prev,
            sigBw,
          );
          final out2 = AllocResult();
          pulses.fillRange(0, 21, 0);
          final dCoded2 = cltComputeAllocation(
            m,
            start,
            end,
            offsets,
            cap,
            trim,
            out2,
            total,
            pulses,
            ebits,
            fine,
            ch,
            lm,
            EcDec(dBuf, 64),
            false,
            prev,
            sigBw,
          );
          expect(dCoded2, cCoded2);
          expect(dCoded2, dCoded, reason: 'decode agrees with encode $why');
          out.intensity = out2.intensity;
          out.dualStereo = out2.dualStereo;
          out.balance = out2.balance;
          same('dec');
        }
      } finally {
        scope.free();
      }
    });

    test('comb_filter (out-of-place and in-place)', () {
      final c = ref.lib
          .lookupFunction<
            Void Function(
              _I,
              _I,
              Int32,
              Int32,
              Int32,
              Int16,
              Int16,
              Int32,
              Int32,
              Pointer<Int16>,
              Int32,
              Int32,
            ),
            void Function(
              _I,
              _I,
              int,
              int,
              int,
              int,
              int,
              int,
              int,
              Pointer<Int16>,
              int,
              int,
            )
          >('comb_filter');
      final r = Random(9);
      final scope = NativeScope();
      try {
        const hist = 1030;
        final cWin = scope.int16s(m.window);
        final cX = scope.alloc<Int32>(4 * (hist + 960));
        final cY = scope.alloc<Int32>(4 * (hist + 960));
        for (var iter = 0; iter < 2000; iter++) {
          final n = [120, 240, 480, 960][r.nextInt(4)];
          final x = Int32List(hist + n);
          for (var i = 0; i < x.length; i++) {
            x[i] = r.nextInt(1 << 26) - (1 << 25);
          }
          final t0 = 10 + r.nextInt(1015), t1 = 10 + r.nextInt(1015);
          final g0 = r.nextInt(4) == 0 ? 0 : r.nextInt(24576);
          final g1 = r.nextInt(4) == 0 ? 0 : r.nextInt(24576);
          final tap0 = r.nextInt(3), tap1 = r.nextInt(3);
          final overlap = r.nextBool() ? 120 : 0;
          final inPlace = r.nextBool();

          cX.asTypedList(x.length).setAll(0, x);
          final cOut = inPlace ? cX : cY;
          c(
            cOut + hist,
            cX + hist,
            t0,
            t1,
            n,
            g0,
            g1,
            tap0,
            tap1,
            cWin,
            overlap,
            0,
          );
          final dX = Int32List.fromList(x);
          final dY = inPlace ? dX : Int32List(hist + n);
          combFilter(
            dY,
            hist,
            dX,
            hist,
            t0,
            t1,
            n,
            g0,
            g1,
            tap0,
            tap1,
            m.window,
            overlap,
          );
          expect(
            dY.sublist(hist),
            cOut.asTypedList(hist + n).sublist(hist),
            reason: 'iter $iter',
          );
        }
      } finally {
        scope.free();
      }
    });
  });
}
