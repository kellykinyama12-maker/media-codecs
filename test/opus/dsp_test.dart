@TestOn('vm')
library;

import 'dart:ffi';
import 'dart:math';
import 'dart:typed_data';

import 'package:media_codecs/src/opus_dart/celt/celt_lpc.dart';
import 'package:media_codecs/src/opus_dart/celt/cwrs.dart';
import 'package:media_codecs/src/opus_dart/celt/entcode.dart';
import 'package:media_codecs/src/opus_dart/celt/pitch.dart';
import 'package:media_codecs/src/opus_dart/celt/vq.dart';
import 'package:test/test.dart';

import 'opus_ref.dart';

typedef _P = Pointer<Void>;
typedef _I = Pointer<Int32>;
typedef _S = Pointer<Int16>;

final _r = Random(23);

/// Whether CELT can code [k] pulses in [n] dimensions (see cwrs_test.dart).
bool _fitsPvq(int n, int k) {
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

  return inTable(n, k) && inTable(n, k + 1) && pvqV(n, k) <= 0xFFFFFFFF;
}

Int16List _sig16(int n, {int bits = 16}) => Int16List.fromList([
  for (var i = 0; i < n; i++) _r.nextInt(1 << bits) - (1 << (bits - 1)),
]);

/// A noisy periodic signal (so pitch analysis has something to find).
Int16List _periodic(int n, int period, int amp) {
  final phase = _r.nextDouble() * 6.28;
  return Int16List.fromList([
    for (var i = 0; i < n; i++)
      (amp * sin(phase + 2 * pi * i / period) +
              amp * 0.4 * sin(4 * pi * i / period) +
              _r.nextInt(amp ~/ 4 + 1) -
              amp ~/ 8)
          .round()
          .clamp(-32768, 32767),
  ]);
}

/// A unit-norm-ish celt_norm vector of N values (Q14), like a coded band.
Int16List _band(int n) {
  final v = [for (var i = 0; i < n; i++) _r.nextDouble() * 2 - 1];
  if (_r.nextInt(6) == 0) {
    for (var i = 0; i < n; i++) {
      if (_r.nextInt(4) != 0) v[i] = 0;
    }
    v[_r.nextInt(n)] = 1;
  }
  final norm = sqrt(v.fold<double>(0, (s, e) => s + e * e)) + 1e-9;
  return Int16List.fromList([
    for (final e in v) (e / norm * 16384).round().clamp(-32768, 32767),
  ]);
}

void main() {
  group('vq / pitch / celt_lpc match libopus', skip: opusRefSkip, () {
    late final DynamicLibrary lib;
    late final NativeScope scope;
    setUpAll(() {
      lib = ref.lib;
      scope = NativeScope();
    });
    tearDownAll(() => scope.free());

    test('exp_rotation', () {
      final c = lib
          .lookupFunction<
            Void Function(_S, Int32, Int32, Int32, Int32, Int32),
            void Function(_S, int, int, int, int, int)
          >('exp_rotation');
      final cx = scope.alloc<Int16>(2 * 360);
      for (var iter = 0; iter < 5000; iter++) {
        final b = 1 << _r.nextInt(4);
        final n = b * (2 + _r.nextInt(44));
        final k = 1 + _r.nextInt(n);
        final spread = _r.nextInt(4);
        final dir = _r.nextBool() ? 1 : -1;
        final x = _band(n);
        cx.asTypedList(n).setAll(0, x);
        c(cx, n, dir, b, k, spread);
        expRotation(x, 0, n, dir, b, k, spread);
        expect(x, cx.asTypedList(n), reason: 'iter $iter n=$n k=$k');
      }
    });

    test('alg_quant / alg_unquant / op_pvq_search', () {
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
      final cQuant = lib
          .lookupFunction<
            Uint32 Function(
              _S,
              Int32,
              Int32,
              Int32,
              Int32,
              _P,
              Int16,
              Int32,
              Int32,
            ),
            int Function(_S, int, int, int, int, _P, int, int, int)
          >('alg_quant');
      final cUnquant = lib
          .lookupFunction<
            Uint32 Function(_S, Int32, Int32, Int32, Int32, _P, Int16),
            int Function(_S, int, int, int, int, _P, int)
          >('alg_unquant');
      final ctx = scope.alloc<Void>(ref.ecCtxSize);
      final cBuf = scope.alloc<Uint8>(64);
      final cx = scope.alloc<Int16>(2 * 176);
      // (n, k) pairs whose PVQ codebook fits in 32 bits, as CELT guarantees.
      final valid = <(int, int)>[
        for (var n = 2; n <= 176; n++)
          for (var k = 1; k <= 128; k++)
            if (_fitsPvq(n, k)) (n, k),
      ];
      for (var iter = 0; iter < 5000; iter++) {
        var (n, k) = valid[_r.nextInt(valid.length)];
        var b = 1 << _r.nextInt(4);
        while (n % b != 0) {
          b >>= 1;
        }
        final spread = _r.nextInt(4);
        final gain = 1 + _r.nextInt(32767);
        final resynth = _r.nextBool();
        final x = _band(n);
        final why = 'iter $iter n=$n k=$k b=$b';

        cx.asTypedList(n).setAll(0, x);
        encInit(ctx, cBuf, 64);
        final cMask = cQuant(
          cx,
          n,
          k,
          spread,
          b,
          ctx,
          gain,
          resynth ? 1 : 0,
          0,
        );
        encDone(ctx);
        final dBuf = Uint8List(64);
        final enc = EcEnc(dBuf, 64);
        final dMask = algQuant(x, 0, n, k, spread, b, enc, gain, resynth);
        enc.done();
        expect(dMask, cMask, reason: why);
        expect(x, cx.asTypedList(n), reason: why);
        expect(dBuf, cBuf.asTypedList(64), reason: why);

        decInit(ctx, cBuf, 64);
        final cMask2 = cUnquant(cx, n, k, spread, b, ctx, gain);
        final y = Int16List(n);
        final dMask2 = algUnquant(y, 0, n, k, spread, b, EcDec(dBuf, 64), gain);
        expect(dMask2, cMask2, reason: why);
        expect(y, cx.asTypedList(n), reason: why);
      }
    });

    test('renormalise_vector / stereo_itheta', () {
      final cRenorm = lib
          .lookupFunction<
            Void Function(_S, Int32, Int16, Int32),
            void Function(_S, int, int, int)
          >('renormalise_vector');
      final cItheta = lib
          .lookupFunction<
            Int32 Function(_S, _S, Int32, Int32, Int32),
            int Function(_S, _S, int, int, int)
          >('stereo_itheta');
      final cx = scope.alloc<Int16>(2 * 176);
      final cy = scope.alloc<Int16>(2 * 176);
      for (var iter = 0; iter < 5000; iter++) {
        final n = 1 + _r.nextInt(176);
        final x = _band(n), y = _band(n);
        if (_r.nextInt(5) == 0) y.fillRange(0, n, 0);
        final gain = 1 + _r.nextInt(32767);
        cx.asTypedList(n).setAll(0, x);
        cy.asTypedList(n).setAll(0, y);
        final stereo = _r.nextBool();
        expect(
          stereoItheta(x, 0, y, 0, stereo, n),
          cItheta(cx, cy, stereo ? 1 : 0, n, 0),
          reason: 'itheta $iter',
        );
        cRenorm(cx, n, gain, 0);
        renormaliseVector(x, 0, n, gain);
        expect(x, cx.asTypedList(n), reason: 'renorm $iter');
      }
    });

    test('_celt_autocorr / _celt_lpc / celt_fir / celt_iir', () {
      final cAuto = lib
          .lookupFunction<
            Int32 Function(_S, _I, _S, Int32, Int32, Int32, Int32),
            int Function(_S, _I, _S, int, int, int, int)
          >('_celt_autocorr');
      final cLpc = lib
          .lookupFunction<
            Void Function(_S, _I, Int32),
            void Function(_S, _I, int)
          >('_celt_lpc');
      final cFir = lib
          .lookupFunction<
            Void Function(_S, _S, _S, Int32, Int32, Int32),
            void Function(_S, _S, _S, int, int, int)
          >('celt_fir_c');
      final cIir = lib
          .lookupFunction<
            Void Function(_I, _S, _I, Int32, Int32, _S, Int32),
            void Function(_I, _S, _I, int, int, _S, int)
          >('celt_iir');
      final window = _sig16(120).map((v) => v.abs()).toList();
      final cWin = scope.int16s(window);
      final cx = scope.alloc<Int16>(2 * 2100);
      final cy = scope.alloc<Int16>(2 * 2100);
      final cAc = scope.alloc<Int32>(4 * 32);
      final cLpcOut = scope.alloc<Int16>(2 * 32);
      final c32x = scope.alloc<Int32>(4 * 1100);
      final c32y = scope.alloc<Int32>(4 * 1100);
      final cMem = scope.alloc<Int16>(2 * 24);
      for (var iter = 0; iter < 1500; iter++) {
        final n = [1024, 512, 1984, 300 + _r.nextInt(700)][_r.nextInt(4)];
        final lag = _r.nextBool() ? 24 : 4;
        final overlap = _r.nextBool() ? 0 : 120;
        final x = _r.nextBool()
            ? _periodic(n, 20 + _r.nextInt(700), 100 + _r.nextInt(30000))
            : _sig16(n, bits: 1 + _r.nextInt(16));
        cx.asTypedList(n).setAll(0, x);
        final cShift = cAuto(cx, cAc, cWin, overlap, lag, n, 0);
        final ac = Int32List(lag + 1);
        final dShift = celtAutocorr(x, 0, ac, window, overlap, lag, n);
        expect(dShift, cShift, reason: 'autocorr shift $iter');
        expect(ac, cAc.asTypedList(lag + 1), reason: 'autocorr $iter');

        cLpc(cLpcOut, cAc, lag);
        final lpc = Int16List(lag);
        celtLpc(lpc, ac, lag);
        expect(lpc, cLpcOut.asTypedList(lag), reason: 'lpc $iter');

        // FIR over x with `ord` samples of history.
        const ord = 24;
        final len = n - ord;
        cFir(cx + ord, cLpcOut, cy, len, lag, 0);
        final fy = Int16List(len);
        celtFir(x, ord, lpc, fy, 0, len, lag);
        expect(fy, cy.asTypedList(len), reason: 'fir $iter');

        // IIR (order must be a multiple of 4).
        final iirN = min(n, 1024);
        final x32 = Int32List.fromList([
          for (var i = 0; i < iirN; i++) x[i] << (_r.nextInt(8)),
        ]);
        final mem = _sig16(24, bits: 12);
        c32x.asTypedList(iirN).setAll(0, x32);
        cMem.asTypedList(lag).setAll(0, mem.sublist(0, lag));
        cIir(c32x, cLpcOut, c32y, iirN, lag, cMem, 0);
        final y32 = Int32List(iirN);
        final dMem = Int16List.fromList(mem.sublist(0, lag));
        celtIir(x32, 0, lpc, y32, 0, iirN, lag, dMem);
        expect(y32, c32y.asTypedList(iirN), reason: 'iir $iter');
        expect(dMem, cMem.asTypedList(lag), reason: 'iir mem $iter');
      }
    });

    test('pitch_downsample / pitch_search / remove_doubling', () {
      final cDown = lib
          .lookupFunction<
            Void Function(Pointer<_I>, _S, Int32, Int32, Int32),
            void Function(Pointer<_I>, _S, int, int, int)
          >('pitch_downsample');
      final cSearch = lib
          .lookupFunction<
            Void Function(_S, _S, Int32, Int32, _I, Int32),
            void Function(_S, _S, int, int, _I, int)
          >('pitch_search');
      final cRemove = lib
          .lookupFunction<
            Int16 Function(_S, Int32, Int32, Int32, _I, Int32, Int16, Int32),
            int Function(_S, int, int, int, _I, int, int, int)
          >('remove_doubling');
      final cXcorr = lib
          .lookupFunction<
            Int32 Function(_S, _S, _I, Int32, Int32, Int32),
            int Function(_S, _S, _I, int, int, int)
          >('celt_pitch_xcorr_c');
      final chans = scope.alloc<_I>(16);
      final c0 = scope.alloc<Int32>(4 * 2048);
      final c1 = scope.alloc<Int32>(4 * 2048);
      final cLp = scope.alloc<Int16>(2 * 1024);
      final cPitch = scope.alloc<Int32>(4);
      final cXc = scope.alloc<Int32>(4 * 1024);
      chans[0] = c0;
      chans[1] = c1;
      for (var iter = 0; iter < 600; iter++) {
        final ch = 1 + _r.nextInt(2);
        final enc = _r.nextBool();
        final n = [120, 240, 480, 960][_r.nextInt(4)];
        final len = enc ? 1024 + n : 2048;
        final period = 30 + _r.nextInt(600);
        final amp = 50 + _r.nextInt(32000);
        final sh = _r.nextInt(13);
        final x = [
          for (var c = 0; c < ch; c++)
            Int32List.fromList(
              _periodic(len, period, amp).map((v) => v << sh).toList(),
            ),
        ];
        for (var c = 0; c < ch; c++) {
          (c == 0 ? c0 : c1).asTypedList(len).setAll(0, x[c]);
        }
        cDown(chans, cLp, len, ch, 0);
        final lp = Int16List(len >> 1);
        pitchDownsample(x, [0, 0], lp, len, ch);
        expect(lp, cLp.asTypedList(len >> 1), reason: 'downsample $iter');

        final int sLen, maxPitch, off;
        if (enc) {
          sLen = n;
          maxPitch = 1024 - 45;
          off = 512;
        } else {
          sLen = 2048 - 720;
          maxPitch = 720 - 100;
          off = 360;
        }
        cSearch(cLp + off, cLp, sLen, maxPitch, cPitch, 0);
        final dPitch = pitchSearch(lp, off, lp, 0, sLen, maxPitch);
        expect(dPitch, cPitch.value, reason: 'search $iter');

        final len4 = sLen >> 2;
        final cMax = cXcorr(cLp, cLp, cXc, len4, maxPitch >> 2, 0);
        final xc = Int32List(maxPitch >> 2);
        expect(celtPitchXcorr(lp, 0, lp, 0, xc, len4, maxPitch >> 2), cMax);
        expect(xc, cXc.asTypedList(maxPitch >> 2), reason: 'xcorr $iter');

        if (enc) {
          final t0 = 15 + _r.nextInt(1000);
          final prevPeriod = _r.nextInt(1024);
          final prevGain = _r.nextInt(32768);
          cPitch.value = t0;
          final cPg = cRemove(
            cLp,
            1024,
            15,
            n,
            cPitch,
            prevPeriod,
            prevGain,
            0,
          );
          final (dPg, dT0) = removeDoubling(
            lp,
            0,
            1024,
            15,
            n,
            t0,
            prevPeriod,
            prevGain,
          );
          expect(dPg, cPg, reason: 'remove_doubling gain $iter');
          expect(dT0, cPitch.value, reason: 'remove_doubling T0 $iter');
        }
      }
    });
  });
}
