@TestOn('vm')
library;

import 'dart:ffi';
import 'dart:math';
import 'dart:typed_data';

import 'package:media_codecs/src/opus_dart/celt/bands.dart';
import 'package:media_codecs/src/opus_dart/celt/celt.dart';
import 'package:media_codecs/src/opus_dart/celt/entcode.dart';
import 'package:media_codecs/src/opus_dart/celt/modes.dart';
import 'package:media_codecs/src/opus_dart/celt/rate.dart';
import 'package:test/test.dart';

import 'opus_ref.dart';

typedef _P = Pointer<Void>;
typedef _I = Pointer<Int32>;
typedef _S = Pointer<Int16>;
typedef _U8 = Pointer<Uint8>;

final _r = Random(29);
const _m = mode48000_960_120;

/// Unit-norm (Q14) bands for one channel of N = 120 << lm coefficients.
Int16List _normBands(int lm) {
  final n = 120 << lm;
  final x = Int16List(n);
  for (var i = 0; i < 21; i++) {
    final a = _m.eBands[i] << lm, b = _m.eBands[i + 1] << lm;
    final v = [for (var j = a; j < b; j++) _r.nextDouble() * 2 - 1];
    if (_r.nextInt(5) == 0) {
      for (var j = 0; j < v.length; j++) {
        if (_r.nextInt(3) != 0) v[j] = 0;
      }
      v[_r.nextInt(v.length)] = 1;
    }
    final norm = sqrt(v.fold<double>(0, (s, e) => s + e * e)) + 1e-9;
    for (var j = a; j < b; j++) {
      x[j] = (v[j - a] / norm * 16384).round().clamp(-32768, 32767);
    }
  }
  return x;
}

void main() {
  group('bands matches libopus', skip: opusRefSkip, () {
    late final DynamicLibrary lib;
    late final _P cMode;
    late final NativeScope scope;
    setUpAll(() {
      lib = ref.lib;
      scope = NativeScope();
      final create = lib
          .lookupFunction<
            _P Function(Int32, Int32, _I),
            _P Function(int, int, _I)
          >('opus_custom_mode_create');
      cMode = create(48000, 960, scope.alloc<Int32>(4));
    });
    tearDownAll(() => scope.free());

    test('bitexact_cos / bitexact_log2tan / haar1', () {
      final cCos = lib.lookupFunction<Int16 Function(Int16), int Function(int)>(
        'bitexact_cos',
      );
      final cTan = lib
          .lookupFunction<Int32 Function(Int32, Int32), int Function(int, int)>(
            'bitexact_log2tan',
          );
      for (var x = 0; x <= 16384; x++) {
        expect(bitexactCos(x), cCos(x), reason: 'cos $x');
      }
      for (var i = 0; i < 20000; i++) {
        final s = 1 + _r.nextInt(32767), c = 1 + _r.nextInt(32767);
        expect(bitexactLog2tan(s, c), cTan(s, c));
      }
      final cHaar = lib
          .lookupFunction<
            Void Function(_S, Int32, Int32),
            void Function(_S, int, int)
          >('haar1');
      final cx = scope.alloc<Int16>(2 * 960);
      for (var i = 0; i < 500; i++) {
        final stride = 1 << _r.nextInt(4);
        final n0 = 2 * (1 + _r.nextInt(960 ~/ (2 * stride)));
        final x = Int16List.fromList([
          for (var j = 0; j < n0 * stride; j++) _r.nextInt(65536) - 32768,
        ]);
        cx.asTypedList(x.length).setAll(0, x);
        cHaar(cx, n0, stride);
        haar1(x, 0, n0, stride);
        expect(x, cx.asTypedList(x.length));
      }
    });

    test('band energies / normalise / denormalise / anti_collapse', () {
      final cEner = lib
          .lookupFunction<
            Void Function(_P, _I, _I, Int32, Int32, Int32, Int32),
            void Function(_P, _I, _I, int, int, int, int)
          >('compute_band_energies');
      final cNorm = lib
          .lookupFunction<
            Void Function(_P, _I, _S, _I, Int32, Int32, Int32),
            void Function(_P, _I, _S, _I, int, int, int)
          >('normalise_bands');
      final cDenorm = lib
          .lookupFunction<
            Void Function(_P, _S, _I, _S, Int32, Int32, Int32, Int32, Int32),
            void Function(_P, _S, _I, _S, int, int, int, int, int)
          >('denormalise_bands');
      final cAnti = lib
          .lookupFunction<
            Void Function(
              _P,
              _S,
              _U8,
              Int32,
              Int32,
              Int32,
              Int32,
              Int32,
              _S,
              _S,
              _S,
              _I,
              Uint32,
              Int32,
            ),
            void Function(
              _P,
              _S,
              _U8,
              int,
              int,
              int,
              int,
              int,
              _S,
              _S,
              _S,
              _I,
              int,
              int,
            )
          >('anti_collapse');
      final cFreq = scope.alloc<Int32>(4 * 1920);
      final cE = scope.alloc<Int32>(4 * 42);
      final cX = scope.alloc<Int16>(2 * 1920);
      final cLogE = scope.alloc<Int16>(2 * 42);
      final cP1 = scope.alloc<Int16>(2 * 42);
      final cP2 = scope.alloc<Int16>(2 * 42);
      final cMasks = scope.alloc<Uint8>(42);
      final cPulses = scope.alloc<Int32>(4 * 21);
      for (var iter = 0; iter < 800; iter++) {
        final lm = _r.nextInt(4);
        final ch = 1 + _r.nextInt(2);
        final n = 120 << lm;
        final end = 13 + _r.nextInt(9);
        final mag = 1 + _r.nextInt(30);
        final freq = Int32List.fromList([
          for (var i = 0; i < ch * n; i++)
            _r.nextInt(4) == 0 ? 0 : _r.nextInt(1 << mag) - (1 << (mag - 1)),
        ]);
        cFreq.asTypedList(ch * n).setAll(0, freq);
        cEner(cMode, cFreq, cE, end, ch, lm, 0);
        final e = Int32List(42);
        computeBandEnergies(_m, freq, e, end, ch, lm);
        for (var c = 0; c < ch; c++) {
          for (var i = 0; i < end; i++) {
            expect(e[i + 21 * c], cE[i + 21 * c], reason: 'bandE $iter');
          }
        }
        cNorm(cMode, cFreq, cX, cE, end, ch, 1 << lm);
        final x = Int16List(ch * n);
        normaliseBands(_m, freq, x, e, end, ch, 1 << lm);
        for (var c = 0; c < ch; c++) {
          for (var j = 0; j < (_m.eBands[end] << lm); j++) {
            expect(x[c * n + j], cX[c * n + j], reason: 'norm $iter');
          }
        }

        // denormalise from random log energies.
        final logE = Int16List.fromList([
          for (var i = 0; i < 42; i++) _r.nextInt(40000) - 28672,
        ]);
        final start = _r.nextInt(4) == 0 ? 17 : 0;
        final downsample = [1, 1, 2, 3, 6][_r.nextInt(5)];
        final silence = _r.nextInt(10) == 0;
        cLogE.asTypedList(42).setAll(0, logE);
        cX.asTypedList(ch * n).setAll(0, x);
        cDenorm(
          cMode,
          cX,
          cFreq,
          cLogE,
          start,
          end,
          1 << lm,
          downsample,
          silence ? 1 : 0,
        );
        final f2 = Int32List(n);
        denormaliseBands(
          _m,
          x,
          0,
          f2,
          0,
          logE,
          0,
          start,
          end,
          1 << lm,
          downsample,
          silence,
        );
        expect(f2, cFreq.asTypedList(n), reason: 'denorm $iter');

        // anti_collapse.
        final masks = Uint8List.fromList([
          for (var i = 0; i < 42; i++) _r.nextInt(1 << (1 << lm)),
        ]);
        final p1 = Int16List.fromList([
          for (var i = 0; i < 42; i++) _r.nextInt(40000) - 28672,
        ]);
        final p2 = Int16List.fromList([
          for (var i = 0; i < 42; i++) _r.nextInt(40000) - 28672,
        ]);
        final pulses = Int32List.fromList([
          for (var i = 0; i < 21; i++) _r.nextInt(400),
        ]);
        final seed = _r.nextInt(1 << 32);
        cX.asTypedList(ch * n).setAll(0, x);
        cMasks.asTypedList(42).setAll(0, masks);
        cP1.asTypedList(42).setAll(0, p1);
        cP2.asTypedList(42).setAll(0, p2);
        cPulses.asTypedList(21).setAll(0, pulses);
        cAnti(
          cMode,
          cX,
          cMasks,
          lm,
          ch,
          n,
          start,
          end,
          cLogE,
          cP1,
          cP2,
          cPulses,
          seed,
          0,
        );
        antiCollapse(
          _m,
          x,
          masks,
          lm,
          ch,
          n,
          start,
          end,
          logE,
          p1,
          p2,
          pulses,
          seed,
        );
        expect(x, cX.asTypedList(ch * n), reason: 'anti_collapse $iter');
      }
    });

    test('spreading_decision', () {
      final c = lib
          .lookupFunction<
            Int32 Function(
              _P,
              _S,
              _I,
              Int32,
              _I,
              _I,
              Int32,
              Int32,
              Int32,
              Int32,
              _I,
            ),
            int Function(_P, _S, _I, int, _I, _I, int, int, int, int, _I)
          >('spreading_decision');
      final cX = scope.alloc<Int16>(2 * 1920);
      final cAvg = scope.alloc<Int32>(4);
      final cHf = scope.alloc<Int32>(4);
      final cTap = scope.alloc<Int32>(4);
      final cW = scope.alloc<Int32>(4 * 21);
      for (var iter = 0; iter < 1000; iter++) {
        final lm = _r.nextInt(4);
        final ch = 1 + _r.nextInt(2);
        final end = 13 + _r.nextInt(9);
        final x = Int16List(ch * (120 << lm));
        for (var c = 0; c < ch; c++) {
          x.setRange(c * (120 << lm), (c + 1) * (120 << lm), _normBands(lm));
        }
        final st = SpreadState()
          ..average = _r.nextInt(512)
          ..hfAverage = _r.nextInt(40)
          ..tapsetDecision = _r.nextInt(3);
        final w = [for (var i = 0; i < 21; i++) 1 + _r.nextInt(32)];
        final last = _r.nextInt(4);
        final upd = _r.nextBool();
        cX.asTypedList(x.length).setAll(0, x);
        cAvg.value = st.average;
        cHf.value = st.hfAverage;
        cTap.value = st.tapsetDecision;
        cW.asTypedList(21).setAll(0, w);
        final cd = c(
          cMode,
          cX,
          cAvg,
          last,
          cHf,
          cTap,
          upd ? 1 : 0,
          end,
          ch,
          1 << lm,
          cW,
        );
        final dd = spreadingDecision(_m, x, st, last, upd, end, ch, 1 << lm, w);
        expect(dd, cd, reason: 'iter $iter');
        expect(st.average, cAvg.value);
        expect(st.hfAverage, cHf.value);
        expect(st.tapsetDecision, cTap.value);
      }
    });

    test('quant_all_bands encode + decode', () {
      final encInit = lib
          .lookupFunction<
            Void Function(_P, _U8, Uint32),
            void Function(_P, _U8, int)
          >('ec_enc_init');
      final decInit = lib
          .lookupFunction<
            Void Function(_P, _U8, Uint32),
            void Function(_P, _U8, int)
          >('ec_dec_init');
      final encDone = lib.lookupFunction<Void Function(_P), void Function(_P)>(
        'ec_enc_done',
      );
      final tellFrac = lib
          .lookupFunction<Uint32 Function(_P), int Function(_P)>(
            'ec_tell_frac',
          );
      final cAlloc = lib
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
      final cQuant = lib
          .lookupFunction<
            Void Function(
              Int32,
              _P,
              Int32,
              Int32,
              _S,
              _S,
              _U8,
              _I,
              _I,
              Int32,
              Int32,
              Int32,
              Int32,
              _I,
              Int32,
              Int32,
              _P,
              Int32,
              Int32,
              Pointer<Uint32>,
              Int32,
              Int32,
              Int32,
            ),
            void Function(
              int,
              _P,
              int,
              int,
              _S,
              _S,
              _U8,
              _I,
              _I,
              int,
              int,
              int,
              int,
              _I,
              int,
              int,
              _P,
              int,
              int,
              Pointer<Uint32>,
              int,
              int,
              int,
            )
          >('quant_all_bands');

      final ctx = scope.alloc<Void>(ref.ecCtxSize);
      final cBuf = scope.alloc<Uint8>(1275);
      final cX = scope.alloc<Int16>(2 * 1920);
      final cMasks = scope.alloc<Uint8>(42);
      final cE = scope.alloc<Int32>(4 * 42);
      final cOff = scope.alloc<Int32>(4 * 21);
      final cCap = scope.alloc<Int32>(4 * 21);
      final cInt = scope.alloc<Int32>(4);
      final cDual = scope.alloc<Int32>(4);
      final cBal = scope.alloc<Int32>(4);
      final cPulses = scope.alloc<Int32>(4 * 21);
      final cEbits = scope.alloc<Int32>(4 * 21);
      final cFine = scope.alloc<Int32>(4 * 21);
      final cTf = scope.alloc<Int32>(4 * 21);
      final cSeed = scope.alloc<Uint32>(4);

      for (var iter = 0; iter < 2500; iter++) {
        final lm = _r.nextInt(4);
        final ch = 1 + _r.nextInt(2);
        final n = 120 << lm;
        final start = _r.nextInt(5) == 0 ? 17 : 0;
        final end = start == 17 ? 21 : 13 + _r.nextInt(9);
        final nbBytes = 8 + _r.nextInt(_r.nextBool() ? 60 : 1260);
        final complexity = _r.nextInt(11);
        final shortBlocks = lm > 0 && _r.nextInt(3) == 0;
        final tfSelect = _r.nextInt(2);
        final tfRes = Int32List(21);
        for (var i = 0; i < 21; i++) {
          tfRes[i] =
              tfSelectTable[lm * 8 +
                  4 * (shortBlocks ? 1 : 0) +
                  2 * tfSelect +
                  _r.nextInt(2)];
        }
        final spread = _r.nextInt(4);
        final disableInv = _r.nextInt(5) == 0;
        final seed0 = _r.nextInt(1 << 32);
        final bandE = Int32List.fromList([
          for (var i = 0; i < 42; i++) 1 + _r.nextInt(1 << 20),
        ]);
        final x = Int16List(ch * n);
        for (var c = 0; c < ch; c++) {
          x.setRange(c * n, (c + 1) * n, _normBands(lm));
        }
        final cap = Int32List(21);
        initCaps(_m, cap, lm, ch);
        final offsets = Int32List(21);
        final trim = _r.nextInt(11);
        final intensity0 = start + _r.nextInt(end - start + 1);
        final dual0 = _r.nextInt(2);
        final why =
            'iter=$iter lm=$lm c=$ch start=$start end=$end '
            'bytes=$nbBytes cx=$complexity short=$shortBlocks';

        // ---- C encode
        encInit(ctx, cBuf, nbBytes);
        final bits = nbBytes * 64 - tellFrac(ctx) - 1;
        cOff.asTypedList(21).setAll(0, offsets);
        cCap.asTypedList(21).setAll(0, cap);
        cInt.value = intensity0;
        cDual.value = dual0;
        final cCoded = cAlloc(
          cMode,
          start,
          end,
          cOff,
          cCap,
          trim,
          cInt,
          cDual,
          bits,
          cBal,
          cPulses,
          cEbits,
          cFine,
          ch,
          lm,
          ctx,
          1,
          0,
          20,
        );
        cX.asTypedList(ch * n).setAll(0, x);
        cE.asTypedList(42).setAll(0, bandE);
        cTf.asTypedList(21).setAll(0, tfRes);
        cSeed.value = seed0;
        cQuant(
          1,
          cMode,
          start,
          end,
          cX,
          ch == 2 ? cX + n : nullptr,
          cMasks,
          cE,
          cPulses,
          shortBlocks ? 1 : 0,
          spread,
          cDual.value,
          cInt.value,
          cTf,
          nbBytes * 64,
          cBal.value,
          ctx,
          lm,
          cCoded,
          cSeed,
          complexity,
          0,
          disableInv ? 1 : 0,
        );
        encDone(ctx);

        // ---- Dart encode
        final buf = Uint8List(nbBytes);
        final enc = EcEnc(buf, nbBytes);
        final out = AllocResult()
          ..intensity = intensity0
          ..dualStereo = dual0;
        final pulses = Int32List(21), ebits = Int32List(21);
        final fine = Int32List(21);
        final coded = cltComputeAllocation(
          _m,
          start,
          end,
          offsets,
          cap,
          trim,
          out,
          bits,
          pulses,
          ebits,
          fine,
          ch,
          lm,
          enc,
          true,
          0,
          20,
        );
        expect(coded, cCoded, reason: why);
        final masks = Uint8List(42);
        final dx = Int16List.fromList(x);
        final dSeed = quantAllBands(
          true,
          _m,
          start,
          end,
          dx,
          ch == 2 ? Int16List.sublistView(dx, n) : null,
          masks,
          bandE,
          pulses,
          shortBlocks,
          spread,
          out.dualStereo != 0,
          out.intensity,
          tfRes,
          nbBytes * 64,
          out.balance,
          enc,
          lm,
          coded,
          seed0,
          complexity,
          disableInv,
        );
        enc.done();
        expect(dSeed, cSeed.value, reason: 'enc seed $why');
        expect(buf, cBuf.asTypedList(nbBytes), reason: 'enc bytes $why');
        for (var i = start; i < end; i++) {
          for (var c = 0; c < ch; c++) {
            expect(
              masks[i * ch + c],
              cMasks[i * ch + c],
              reason: 'enc mask $i $why',
            );
          }
        }
        final resynth = ch == 2 && out.dualStereo == 0 && complexity >= 8;
        if (resynth) {
          final e0 = _m.eBands[start] << lm, e1 = _m.eBands[end] << lm;
          for (var c = 0; c < ch; c++) {
            for (var j = e0; j < e1; j++) {
              expect(dx[c * n + j], cX[c * n + j], reason: 'enc X $why');
            }
          }
        }

        // ---- decode both
        decInit(ctx, cBuf, nbBytes);
        final dec = EcDec(buf, nbBytes);
        final bitsD = nbBytes * 64 - dec.tellFrac() - 1;
        cInt.value = 0;
        cDual.value = 0;
        final cCodedD = cAlloc(
          cMode,
          start,
          end,
          cOff,
          cCap,
          trim,
          cInt,
          cDual,
          bitsD,
          cBal,
          cPulses,
          cEbits,
          cFine,
          ch,
          lm,
          ctx,
          0,
          0,
          0,
        );
        final outD = AllocResult();
        final codedD = cltComputeAllocation(
          _m,
          start,
          end,
          offsets,
          cap,
          trim,
          outD,
          bitsD,
          pulses,
          ebits,
          fine,
          ch,
          lm,
          dec,
          false,
          0,
          0,
        );
        expect(codedD, cCodedD);
        cSeed.value = seed0;
        cX.asTypedList(ch * n).fillRange(0, ch * n, 0);
        cQuant(
          0,
          cMode,
          start,
          end,
          cX,
          ch == 2 ? cX + n : nullptr,
          cMasks,
          cE,
          cPulses,
          shortBlocks ? 1 : 0,
          spread,
          cDual.value,
          cInt.value,
          cTf,
          nbBytes * 64,
          cBal.value,
          ctx,
          lm,
          cCodedD,
          cSeed,
          complexity,
          0,
          disableInv ? 1 : 0,
        );
        final xd = Int16List(ch * n);
        final seedD = quantAllBands(
          false,
          _m,
          start,
          end,
          xd,
          ch == 2 ? Int16List.sublistView(xd, n) : null,
          masks,
          null,
          pulses,
          shortBlocks,
          spread,
          outD.dualStereo != 0,
          outD.intensity,
          tfRes,
          nbBytes * 64,
          outD.balance,
          dec,
          lm,
          codedD,
          seed0,
          complexity,
          disableInv,
        );
        expect(seedD, cSeed.value, reason: 'dec seed $why');
        expect(xd, cX.asTypedList(ch * n), reason: 'dec X $why');
        for (var i = start; i < end; i++) {
          for (var c = 0; c < ch; c++) {
            expect(
              masks[i * ch + c],
              cMasks[i * ch + c],
              reason: 'dec mask $i $why',
            );
          }
        }
        if (resynth) {
          // Encoder-side resynthesis must equal what the decoder produces.
          final e0 = _m.eBands[start] << lm, e1 = _m.eBands[end] << lm;
          for (var c = 0; c < ch; c++) {
            for (var j = e0; j < e1; j++) {
              expect(dx[c * n + j], xd[c * n + j], reason: 'resynth $why');
            }
          }
        }
      }
    });
  });
}
