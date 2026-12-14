@TestOn('vm')
library;

import 'dart:ffi';
import 'dart:math';
import 'dart:typed_data';

import 'package:media_codecs/src/opus_dart/silk/decoder.dart';
import 'package:media_codecs/src/opus_dart/silk/nlsf.dart';
import 'package:media_codecs/src/opus_dart/silk/nsq.dart';
import 'package:test/test.dart';

import 'opus_ref.dart';

typedef _RefNsqC = Void Function(
  Int32,
  Pointer<Uint8>,
  Int32,
  Int32,
  Int32,
  Int32,
  Int32,
  Int32,
  Int32,
  Int32,
  Int32,
  Int32,
  Int32,
  Int32,
  Pointer<Int32>,
  Pointer<Int16>,
  Pointer<Int8>,
  Pointer<Int16>,
  Pointer<Int16>,
  Pointer<Int16>,
  Pointer<Int32>,
  Pointer<Int32>,
  Pointer<Int32>,
  Pointer<Int32>,
  Pointer<Int32>,
  Int32,
  Int32,
);
typedef _RefNsqDart = void Function(
  int,
  Pointer<Uint8>,
  int,
  int,
  int,
  int,
  int,
  int,
  int,
  int,
  int,
  int,
  int,
  int,
  Pointer<Int32>,
  Pointer<Int16>,
  Pointer<Int8>,
  Pointer<Int16>,
  Pointer<Int16>,
  Pointer<Int16>,
  Pointer<Int32>,
  Pointer<Int32>,
  Pointer<Int32>,
  Pointer<Int32>,
  Pointer<Int32>,
  int,
  int,
);

// C silk_nsq_state byte layout.
const int _offShp = 2 * 640;
const int _offLpc = _offShp + 4 * 640;
const int _offAr2 = _offLpc + 4 * 96;
const int _offScalars = _offAr2 + 4 * 24;
const int _stateSize = _offScalars + 4 * 8;

void main() {
  group('SILK NSQ matches libopus', skip: opusRefSkip, () {
    late final _RefNsqDart refNsq;
    setUpAll(() {
      final lib = ref.lib;
      final size = lib.lookupFunction<Int32 Function(), int Function()>(
        'ref_silk_nsq_state_size',
      )();
      expect(size, _stateSize);
      refNsq = lib.lookupFunction<_RefNsqC, _RefNsqDart>('ref_silk_nsq');
    });

    var seed = 1;
    for (final fs in [8, 12, 16]) {
      for (final nb in [2, 4]) {
        test('NSQ fs=$fs nb_subfr=$nb', () {
          _run(refNsq, seed++, fs, nb, delDec: false, nStates: 1, warp: 0);
        });
        for (final nStates in [1, 2, 3, 4]) {
          for (final warp in nStates == 1 ? [1] : [0, 1]) {
            test('NSQ_del_dec fs=$fs nb_subfr=$nb states=$nStates '
                'warp=$warp', () {
              _run(
                refNsq,
                seed++,
                fs,
                nb,
                delDec: true,
                nStates: nStates,
                warp: warp,
              );
            });
          }
        }
      }
    }
  });
}

/// Random NLSFs (Q15) jittered around a uniform grid (moderate LPC gains),
/// drifting slowly from [prev] if given.
Int16List _randomNlsf(Random r, int order, [Int16List? prev]) {
  final spacing = 32768 / (order + 1);
  final lim = (0.35 * spacing).round();
  return Int16List.fromList([
    for (var i = 0; i < order; i++)
      () {
        final base = ((i + 1) * spacing).round();
        final jit = prev == null
            ? r.nextInt(2 * lim + 1) - lim
            : (prev[i] - base + r.nextInt(601) - 300).clamp(-lim, lim);
        return base + jit;
      }(),
  ]);
}

/// Stable all-pole shaping filter (Q13) from random reflection coefficients.
Int16List _randomShaping(Random r, int order) {
  var a = <double>[];
  for (var m = 0; m < order; m++) {
    final k = (r.nextDouble() * 2 - 1) * 0.7;
    a = [for (var j = 0; j < m; j++) a[j] - k * a[m - 1 - j], k];
  }
  final chirp = 0.85 + 0.1 * r.nextDouble();
  var g = chirp;
  final out = Int16List(24);
  for (var j = 0; j < order; j++) {
    out[j] = (a[j] * g * 8192).round().clamp(-32768, 32767);
    g *= chirp;
  }
  return out;
}

void _run(
  _RefNsqDart refNsq,
  int seed,
  int fs,
  int nb, {
  required bool delDec,
  required int nStates,
  required int warp,
}) {
  final r = Random(seed * 7919);
  final order = fs == 16 ? 16 : 10;
  final subfrLength = 5 * fs;
  final frameLength = nb * subfrLength;
  final shapingOrder = 12 + 2 * r.nextInt(7);
  final params = SilkNsqParams(
    fsKHz: fs,
    nbSubfr: nb,
    frameLength: frameLength,
    subfrLength: subfrLength,
    ltpMemLength: 20 * fs,
    predictLPCOrder: order,
    shapingLPCOrder: shapingOrder,
    warpingQ16: warp == 0 ? 0 : fs * 983 + r.nextInt(2000),
    nStatesDelayedDecision: nStates,
  );

  final scope = NativeScope();
  try {
    final cState = scope.alloc<Uint8>(_stateSize);
    final cScalars = cState.cast<Int32>() + _offScalars ~/ 4;
    cScalars[6] = 65536; // prevGainQ16
    var dState = SilkNsqState()
      ..reset()
      ..prevGainQ16 = 65536;
    final cSeed = scope.alloc<Int32>(4);
    final cX = scope.alloc<Int16>(2 * frameLength);
    final cPulses = scope.alloc<Int8>(frameLength);
    final cPred = scope.alloc<Int16>(2 * 32);
    final cLtp = scope.alloc<Int16>(2 * 20);
    final cAr = scope.alloc<Int16>(2 * 96);
    final cHarm = scope.alloc<Int32>(16);
    final cTilt = scope.alloc<Int32>(16);
    final cLf = scope.alloc<Int32>(16);
    final cGains = scope.alloc<Int32>(16);
    final cPitch = scope.alloc<Int32>(16);

    final idx = SilkIndices();
    final x = Int16List(frameLength);
    final pulses = Int8List(frameLength);
    final pred = Int16List(32);
    final ltp = Int16List(20);
    final ar = Int16List(96);
    final harm = Int32List(4);
    final tilt = Int32List(4);
    final lf = Int32List(4);
    final gains = Int32List(4);
    final pitch = Int32List(4);

    final prevNlsf = _randomNlsf(r, order);
    var frameSigma = 30.0;
    var baseLag = 2 * fs + r.nextInt(16 * fs);
    final exc = List<double>.filled(20 * fs, 0, growable: true);
    final syn = List<double>.filled(16, 0, growable: true);
    for (var frame = 0; frame < 40; frame++) {
      final signalType = r.nextInt(3);
      idx
        ..signalType = signalType
        ..quantOffsetType = r.nextInt(2)
        ..nlsfInterpCoefQ2 = nb == 2 || r.nextInt(3) == 0 ? 4 : r.nextInt(4)
        ..seed = r.nextInt(4);
      pred.fillRange(0, 32, 0);
      // Row 1: this frame's filter; row 0: interpolated from the previous
      // frame's NLSFs (as silk_process_NLSFs does).
      final nlsf = _randomNlsf(r, order, prevNlsf);
      final nlsf0 = Int16List.fromList([
        for (var j = 0; j < order; j++)
          prevNlsf[j] + ((idx.nlsfInterpCoefQ2 * (nlsf[j] - prevNlsf[j])) >> 2),
      ]);
      silkNlsf2a(pred, nlsf0, order);
      silkNlsf2a(pred, nlsf, order, 16);
      prevNlsf.setAll(0, nlsf);
      final ltpCb = silkLtpVqPtrsQ7[r.nextInt(3)];
      frameSigma = (frameSigma * exp(r.nextDouble() * 1.6 - 0.7)).clamp(
        3.0,
        3000.0,
      );
      final levelSigma = signalType == typeNoVoiceActivity
          ? min(frameSigma, 1 + r.nextDouble() * 19)
          : frameSigma;
      for (var k = 0; k < nb; k++) {
        final aRow = k < 2 && idx.nlsfInterpCoefQ2 < 4 ? 0 : 16;
        final row = r.nextInt(ltpCb.length ~/ 5);
        for (var j = 0; j < 5; j++) {
          ltp[k * 5 + j] = signalType == typeVoiced
              ? ltpCb[row * 5 + j] << 7
              : 0;
        }
        ar.setAll(k * 24, _randomShaping(r, shapingOrder));
        harm[k] = signalType == typeVoiced ? r.nextInt(9000) : 0;
        tilt[k] = -r.nextInt(7000) + 1000;
        final lfAr = 6000 + r.nextInt(10000);
        final lfMa = -16000 + r.nextInt(12000);
        lf[k] = (lfMa << 16) | (lfAr & 0xFFFF);
        if (signalType == typeVoiced) {
          baseLag = (baseLag + r.nextInt(9) - 4).clamp(2 * fs, 18 * fs);
          // Contours move the lag only a few samples between subframes.
          pitch[k] = (baseLag + r.nextInt(13) - 6).clamp(2 * fs, 18 * fs);
        } else {
          pitch[k] = 0;
        }
        // Speech-like input: excitation (pitch pulses when voiced) through
        // the frame's LPC synthesis filter; gain ~ excitation RMS.
        final sigma = levelSigma * (0.7 + 0.6 * r.nextDouble());
        var energy = 0.0;
        for (var i = 0; i < subfrLength; i++) {
          var e = (r.nextDouble() * 2 - 1) * sigma * 1.7;
          if (signalType == typeVoiced) {
            e = 0.4 * e + 0.8 * exc[exc.length - pitch[k]];
          }
          exc.add(e);
          energy += e * e;
          var v = e;
          for (var j = 0; j < order; j++) {
            v += pred[aRow + j] / 4096 * syn[j];
          }
          // Synthesis state holds the integer samples, so the int16 input's
          // true LPC residual is e (up to rounding).
          v = v.clamp(-32768.0, 32767.0).roundToDouble();
          syn.insert(0, v);
          syn.removeLast();
          x[k * subfrLength + i] = v.toInt();
        }
        var gain =
            sqrt(energy / subfrLength) * 65536 * (0.7 + 0.6 * r.nextDouble());
        if (r.nextInt(12) == 0) gain *= 1 + r.nextInt(300);
        gains[k] = gain.round().clamp(81920, 1686000000);
      }
      final lambda = 300 + r.nextInt(3800);
      final ltpScale = const [15565, 12288, 8192][r.nextInt(3)];

      cSeed.value = idx.seed;
      cX.asTypedList(frameLength).setAll(0, x);
      cPred.asTypedList(32).setAll(0, pred);
      cLtp.asTypedList(20).setAll(0, ltp);
      cAr.asTypedList(96).setAll(0, ar);
      cHarm.asTypedList(4).setAll(0, harm);
      cTilt.asTypedList(4).setAll(0, tilt);
      cLf.asTypedList(4).setAll(0, lf);
      cGains.asTypedList(4).setAll(0, gains);
      cPitch.asTypedList(4).setAll(0, pitch);
      refNsq(
        delDec ? 1 : 0,
        cState,
        fs,
        nb,
        frameLength,
        subfrLength,
        params.ltpMemLength,
        order,
        shapingOrder,
        params.warpingQ16,
        nStates,
        idx.signalType,
        idx.quantOffsetType,
        idx.nlsfInterpCoefQ2,
        cSeed,
        cX,
        cPulses,
        cPred,
        cLtp,
        cAr,
        cHarm,
        cTilt,
        cLf,
        cGains,
        cPitch,
        lambda,
        ltpScale,
      );

      // Run on a copy to exercise SilkNsqState.copyFrom.
      final work = SilkNsqState()..copyFrom(dState);
      (delDec ? silkNsqDelDec : silkNsq)(
        params,
        work,
        idx,
        x,
        0,
        pulses,
        0,
        pred,
        ltp,
        ar,
        harm,
        tilt,
        lf,
        gains,
        pitch,
        lambda,
        ltpScale,
      );
      dState = work;

      final what = 'frame $frame type=$signalType';
      expect(pulses, cPulses.asTypedList(frameLength), reason: '$what pulses');
      expect(idx.seed, cSeed.value, reason: '$what seed');
      _expectState(dState, cState, what);
    }
  } finally {
    scope.free();
  }
}

void _expectState(SilkNsqState d, Pointer<Uint8> c, String what) {
  expect(d.xq, c.cast<Int16>().asTypedList(640), reason: '$what xq');
  expect(
    d.sLtpShpQ14,
    (c + _offShp).cast<Int32>().asTypedList(640),
    reason: '$what sLtpShpQ14',
  );
  expect(
    d.sLpcQ14,
    (c + _offLpc).cast<Int32>().asTypedList(96),
    reason: '$what sLpcQ14',
  );
  expect(
    d.sAr2Q14,
    (c + _offAr2).cast<Int32>().asTypedList(24),
    reason: '$what sAr2Q14',
  );
  final s = (c + _offScalars).cast<Int32>().asTypedList(8);
  expect(
    [
      d.sLfArShpQ14,
      d.sDiffShpQ14,
      d.lagPrev,
      d.sLtpBufIdx,
      d.sLtpShpBufIdx,
      d.randSeed,
      d.prevGainQ16,
      d.rewhiteFlag,
    ],
    s,
    reason: '$what scalars',
  );
}
