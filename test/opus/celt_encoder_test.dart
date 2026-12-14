@TestOn('vm')
library;

import 'dart:ffi';
import 'dart:math';
import 'dart:typed_data';

import 'package:media_codecs/src/opus_dart/celt/celt_encoder.dart';
import 'package:media_codecs/src/opus_dart/celt/entcode.dart';
import 'package:test/test.dart';

import 'opus_ref.dart';

typedef _P = Pointer<Void>;

const _setBitrate = 4002;
const _setVbr = 4006;
const _setComplexity = 4010;
const _setPacketLoss = 4014;
const _setVbrConstraint = 4020;
const _setLsbDepth = 4036;
const _setPhaseInvDisabled = 4046;
const _celtSetPrediction = 10002;
const _celtSetChannels = 10008;
const _celtSetStartBand = 10010;
const _celtSetEndBand = 10012;
const _celtSetSignalling = 10016;

/// Test audio: tones, chirps, noise bursts, silence gaps and clicks.
Int16List _audio(Random r, int frames, int channels, int phase) {
  final pcm = Int16List(frames * channels);
  final kind = r.nextInt(6);
  final f0 = 60 + r.nextDouble() * 6000;
  final amp = [0.0, 30.0, 2000.0, 12000.0, 32767.0][r.nextInt(5)];
  for (var i = 0; i < frames; i++) {
    final t = phase + i;
    for (var c = 0; c < channels; c++) {
      double v;
      switch (kind) {
        case 0:
          v = amp * sin(2 * pi * f0 * (1 + c * 0.01) * t / 48000);
        case 1:
          v = amp * sin(2 * pi * (f0 + t * 0.02) * t / 48000) +
              amp * 0.3 * sin(2 * pi * 2.7 * f0 * t / 48000);
        case 2:
          v = (r.nextDouble() * 2 - 1) * amp;
        case 3:
          v = i < frames ~/ 2 ? 0 : amp * sin(2 * pi * f0 * t / 48000);
        case 4:
          v = i % 97 == 0 ? amp : 0.02 * amp * (r.nextDouble() - 0.5);
        default:
          v = c == 0
              ? amp * sin(2 * pi * f0 * t / 48000)
              : -amp * sin(2 * pi * f0 * t / 48000);
      }
      pcm[i * channels + c] = v.round().clamp(-32768, 32767);
    }
  }
  return pcm;
}

void main() {
  group('CELT encoder matches libopus', skip: opusRefSkip, () {
    late final int Function(int) encSize;
    late final int Function(_P, int, int, int) encInit;
    late final int Function(
            _P, Pointer<Int16>, int, Pointer<Uint8>, int, Pointer<Uint8>, int)
        encodePrefixed;
    late final int Function(_P, int, int) ctl;
    late final int Function(_P, int, int) silkInfo;
    late final int Function(_P) rng;

    setUpAll(() {
      final lib = ref.lib;
      encSize = lib.lookupFunction<Int32 Function(Int32), int Function(int)>(
          'celt_encoder_get_size');
      encInit = lib.lookupFunction<Int32 Function(_P, Int32, Int32, Int32),
          int Function(_P, int, int, int)>('celt_encoder_init');
      encodePrefixed = lib.lookupFunction<
          Int32 Function(_P, Pointer<Int16>, Int32, Pointer<Uint8>, Int32,
              Pointer<Uint8>, Int32),
          int Function(_P, Pointer<Int16>, int, Pointer<Uint8>, int,
              Pointer<Uint8>, int)>('ref_celt_encode_prefixed');
      ctl = lib.lookupFunction<Int32 Function(_P, Int32, Int32),
          int Function(_P, int, int)>('ref_celt_encoder_ctl_set');
      silkInfo = lib.lookupFunction<Int32 Function(_P, Int32, Int32),
          int Function(_P, int, int)>('ref_celt_encoder_set_silk_info');
      rng = lib.lookupFunction<Uint32 Function(_P), int Function(_P)>(
          'ref_celt_encoder_rng');
    });

    /// Encodes [frames] random frames with both encoders, randomising
    /// settings per frame, and compares packets and final range.
    void run(int seed, int channels, int rate,
        {bool hybrid = false, bool monoStream = false, int frames = 300}) {
      final r = Random(seed);
      final scope = NativeScope();
      try {
        final cEnc = scope.alloc<Void>(encSize(channels));
        expect(encInit(cEnc, rate, channels, 0), 0);
        final dEnc = CeltEncoder(rate, channels);
        final up = 48000 ~/ rate;
        final cPcm = scope.alloc<Int16>(2 * 960 * channels);
        final cPkt = scope.alloc<Uint8>(1275);
        final cPre = scope.alloc<Uint8>(64);

        void set(int req, int v, void Function() dart) {
          expect(ctl(cEnc, req, v), 0, reason: 'ctl $req=$v');
          dart();
        }

        if (monoStream) set(_celtSetChannels, 1, () => dEnc.streamChannels = 1);
        // The Opus layer always disables CELT's own TOC signalling.
        expect(ctl(cEnc, _celtSetSignalling, 0), 0);
        if (hybrid) set(_celtSetStartBand, 17, () => dEnc.start = 17);

        var phase = 0;
        for (var frame = 0; frame < frames; frame++) {
          if (frame % 10 == 0) {
            final cx = r.nextInt(11);
            set(_setComplexity, cx, () => dEnc.complexity = cx);
            final v = r.nextInt(3);
            set(_setVbr, v > 0 ? 1 : 0, () => dEnc.vbr = v > 0);
            set(_setVbrConstraint, v == 1 ? 1 : 0,
                () => dEnc.constrainedVbr = v == 1);
            final br = [
              -1,
              6000,
              12000,
              24000,
              32000,
              48000,
              64000,
              96000,
              128000,
              256000,
              510000
            ][r.nextInt(11)];
            expect(ctl(cEnc, _setBitrate, br), 0);
            dEnc.setBitrate(br);
            final loss = [0, 0, 3, 5, 10, 30][r.nextInt(6)];
            set(_setPacketLoss, loss, () => dEnc.lossRate = loss);
            final pred = [2, 2, 2, 1, 0][r.nextInt(5)];
            set(_celtSetPrediction, pred, () => dEnc.prediction = pred);
            final lsb = [24, 24, 16, 8][r.nextInt(4)];
            set(_setLsbDepth, lsb, () => dEnc.lsbDepth = lsb);
            final inv = r.nextInt(4) == 0 ? 1 : 0;
            set(_setPhaseInvDisabled, inv, () => dEnc.disableInv = inv == 1);
            final end = hybrid ? [19, 21][r.nextInt(2)] : [13, 17, 19, 21, 21][r.nextInt(5)];
            set(_celtSetEndBand, end, () => dEnc.end = end);
            if (hybrid) {
              final st = r.nextInt(3), off = [0, 50, 100, 150][r.nextInt(4)];
              expect(silkInfo(cEnc, st, off), 0);
              dEnc
                ..silkSignalType = st
                ..silkOffset = off;
            }
          }
          final frameSize =
              (hybrid ? [480, 960] : [120, 240, 480, 960])[r.nextInt(hybrid ? 2 : 4)] ~/
                  up;
          final pcm = _audio(r, frameSize, channels, phase);
          phase += frameSize;
          cPcm.asTypedList(pcm.length).setAll(0, pcm);
          final nbBytes = [2, 3, 8, 20, 40, 80, 160, 320, 1275][r.nextInt(9)];
          final dPkt = Uint8List(1275);
          // C dereferences a NULL range coder for CBR with a bitrate set,
          // so always give C one (as the Opus layer does).
          final nPre = hybrid ? imin(nbBytes - 2, r.nextInt(40)) : 0;
          final pre = List.generate(nPre, (_) => r.nextInt(256));
          cPre.asTypedList(64).setAll(0, pre);
          final cLen =
              encodePrefixed(cEnc, cPcm, frameSize, cPkt, nbBytes, cPre, nPre);
          EcEnc? ec;
          if (hybrid || frame.isOdd) {
            ec = EcEnc(dPkt, nbBytes);
            for (final b in pre) {
              ec.uint(b, 256);
            }
          }
          final dLen =
              dEnc.encode(pcm, 0, frameSize, dPkt, 0, nbBytes, enc: ec);
          final why = 'frame $frame size=$frameSize bytes=$nbBytes';
          expect(dLen, cLen, reason: why);
          if (cLen > 0) {
            expect(dPkt.sublist(0, cLen), cPkt.asTypedList(cLen),
                reason: 'packet $why');
          }
          expect(dEnc.rng, rng(cEnc), reason: 'rng $why');
        }
      } finally {
        scope.free();
      }
    }

    for (final channels in [1, 2]) {
      for (final rate in [48000, 24000, 16000, 12000, 8000]) {
        test('$channels ch, input $rate Hz', () {
          run(channels * 1000003 + rate, channels, rate);
        });
      }
      test('$channels ch hybrid (start band 17, prefixed range coder)', () {
        run(channels * 77 + 5, channels, 48000, hybrid: true);
      });
    }
    test('stereo input, mono stream', () {
      run(4242, 2, 48000, monoStream: true);
    });
  });
}

int imin(int a, int b) => a < b ? a : b;
