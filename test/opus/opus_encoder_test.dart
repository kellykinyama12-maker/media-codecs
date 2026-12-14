@TestOn('vm')
library;

import 'dart:ffi';
import 'dart:math';
import 'dart:typed_data';

import 'package:media_codecs/src/opus_dart/opus_decoder.dart'
    show OpusPacketInfo, bandwidthNarrowband, opusPacketParse;
import 'package:media_codecs/src/opus_dart/opus_encoder.dart';
import 'package:test/test.dart';

import 'opus_ref.dart';

typedef _P = Pointer<Void>;

const _setBitrate = 4002;
const _setVbr = 4006;
const _setBandwidth = 4008;
const _setComplexity = 4010;
const _setInbandFec = 4012;
const _setPacketLoss = 4014;
const _setDtx = 4016;
const _setVbrConstraint = 4020;
const _setForceChannels = 4022;
const _setSignal = 4024;
const _setPredictionDisabled = 4042;
const _setForceMode = 11002;

/// Speech-like and music-like test audio, with silence gaps.
Int16List _audio(Random r, int frames, int channels, int phase, int kind) {
  final pcm = Int16List(frames * channels);
  final f0 = 90 + 150 * (kind % 3);
  for (var i = 0; i < frames; i++) {
    final t = (phase + i) / 48000;
    final env = 0.5 + 0.5 * sin(2 * pi * 3 * t);
    for (var c = 0; c < channels; c++) {
      double v;
      switch (kind % 4) {
        case 0: // voiced: harmonics of f0 with vibrato
          v = 0;
          for (var h = 1; h < 12; h++) {
            v += sin(2 * pi * h * f0 * (1 + 0.02 * sin(2 * pi * 5 * t)) * t) /
                h;
          }
          v *= 6000 * env;
        case 1: // noise bursts
          v = (r.nextDouble() * 2 - 1) * 8000 * env;
        case 2: // music: chord, slightly different per channel
          v = 5000 *
              (sin(2 * pi * 440 * t) +
                  sin(2 * pi * 554.37 * (1 + c * 0.003) * t) +
                  sin(2 * pi * 659.25 * t));
        default:
          v = (phase + i) % 24000 < 9000
              ? 0
              : 12000 * sin(2 * pi * 220 * t) * env +
                  500 * (r.nextDouble() - 0.5);
      }
      pcm[i * channels + c] = v.round().clamp(-32768, 32767);
    }
  }
  return pcm;
}

void main() {
  group('Opus encoder matches libopus', skip: opusRefSkip, () {
    late final _P Function(int, int, int, Pointer<Int32>) create;
    late final void Function(_P) destroy;
    late final int Function(_P, Pointer<Int16>, int, Pointer<Uint8>, int)
        encode;
    late final int Function(_P, int, int) ctl;

    setUpAll(() {
      final lib = ref.lib;
      create = lib.lookupFunction<_P Function(Int32, Int32, Int32, Pointer<Int32>),
          _P Function(int, int, int, Pointer<Int32>)>('opus_encoder_create');
      destroy = lib.lookupFunction<Void Function(_P), void Function(_P)>(
          'opus_encoder_destroy');
      encode = lib.lookupFunction<
          Int32 Function(_P, Pointer<Int16>, Int32, Pointer<Uint8>, Int32),
          int Function(
              _P, Pointer<Int16>, int, Pointer<Uint8>, int)>('opus_encode');
      ctl = lib.lookupFunction<Int32 Function(_P, Int32, Int32),
          int Function(_P, int, int)>('ref_opus_encoder_ctl_set');
    });

    void run(int seed, int fs, int channels, int application,
        {int frames = 150, int? forceMode}) {
      final r = Random(seed);
      final scope = NativeScope();
      final err = scope.alloc<Int32>(4);
      final cEnc = create(fs, channels, application, err);
      expect(err.value, 0);
      try {
        final dEnc = OpusEncoderState(fs, channels, application);
        final cPcm = scope.alloc<Int16>(2 * 5760 * channels);
        final cPkt = scope.alloc<Uint8>(1500);
        void set(int req, int v, void Function() dart) {
          expect(ctl(cEnc, req, v), 0, reason: 'ctl $req=$v');
          dart();
        }

        if (forceMode != null) {
          set(_setForceMode, forceMode, () => dEnc.forcedMode = forceMode);
        }
        var phase = 0;
        var kind = r.nextInt(4);
        var frameMs = 20.0;
        for (var frame = 0; frame < frames; frame++) {
          if (frame % 15 == 0) {
            kind = r.nextInt(4);
            final br = [
              opusAuto,
              6000,
              10000,
              16000,
              24000,
              32000,
              48000,
              64000,
              96000,
              160000
            ][r.nextInt(10)];
            set(_setBitrate, br, () => dEnc.setBitrate(br));
            final cx = r.nextInt(11);
            set(_setComplexity, cx, () => dEnc.complexity = cx);
            final vbr = r.nextInt(4) != 0;
            set(_setVbr, vbr ? 1 : 0, () => dEnc.vbr = vbr);
            final cvbr = r.nextBool();
            set(_setVbrConstraint, cvbr ? 1 : 0,
                () => dEnc.vbrConstraint = cvbr);
            final fec = r.nextInt(3);
            set(_setInbandFec, fec, () => dEnc.inbandFec = fec);
            final loss = [0, 0, 5, 10, 25][r.nextInt(5)];
            set(_setPacketLoss, loss, () => dEnc.packetLossPerc = loss);
            final dtx = r.nextInt(4) == 0;
            set(_setDtx, dtx ? 1 : 0, () => dEnc.useDtx = dtx);
            final bw = r.nextInt(3) == 0
                ? bandwidthNarrowband + r.nextInt(5)
                : opusAuto;
            set(_setBandwidth, bw, () => dEnc.setBandwidth(bw));
            final sig = [opusAuto, opusSignalVoice, opusSignalMusic][r.nextInt(3)];
            set(_setSignal, sig, () => dEnc.signalType = sig);
            if (channels == 2) {
              final fc = [opusAuto, opusAuto, 1, 2][r.nextInt(4)];
              set(_setForceChannels, fc, () => dEnc.forcedChannels = fc);
            }
            final pd = r.nextInt(8) == 0;
            set(_setPredictionDisabled, pd ? 1 : 0,
                () => dEnc.predictionDisabled = pd);
            frameMs = <double>[2.5, 5, 10, 20, 20, 20, 40, 60, 80, 100, 120][r.nextInt(11)];
          }
          final frameSize = (fs * frameMs / 1000).round();
          final pcm = _audio(r, frameSize, channels, phase, kind);
          phase += frameSize * 48000 ~/ fs;
          cPcm.asTypedList(pcm.length).setAll(0, pcm);
          final maxBytes = [1275, 1275, 1275, 400, 120, 60, 20][r.nextInt(7)];
          final cLen = encode(cEnc, cPcm, frameSize, cPkt, maxBytes);
          final dPkt = Uint8List(1500);
          final dLen = dEnc.encode(pcm, 0, frameSize, dPkt, 0, maxBytes);
          final why = 'frame $frame size=$frameSize max=$maxBytes';
          expect(dLen, cLen, reason: why);
          if (cLen > 0) {
            final c = cPkt.asTypedList(cLen);
            var diff = -1;
            for (var i = 0; i < cLen; i++) {
              if (dPkt[i] != c[i]) {
                diff = i;
                break;
              }
            }
            var where = '';
            if (diff >= 0) {
              final info = opusPacketParse(Uint8List.fromList(c), 0, cLen);
              if (info is OpusPacketInfo) {
                for (var k = 0; k < info.count; k++) {
                  final o = info.frameOffsets[k];
                  if (diff >= o && diff < o + info.sizes[k]) {
                    where = 'subframe $k/${info.count} at ${diff - o} of '
                        '${info.sizes[k]} sizes=${info.sizes}';
                  }
                }
              }
            }
            expect(diff, -1,
                reason: 'packet $why toc=${c[0].toRadixString(16)} '
                    'len=$cLen $where');
          }
        }
      } finally {
        destroy(cEnc);
        scope.free();
      }
    }

    for (final app in [
      opusApplicationVoip,
      opusApplicationAudio,
      opusApplicationRestrictedLowdelay
    ]) {
      for (final channels in [1, 2]) {
        for (final fs in [48000, 16000, 8000]) {
          test('app $app, $channels ch, $fs Hz', () {
            run(app * 7 + channels * 100000 + fs, fs, channels, app);
          });
        }
      }
    }
    for (final m in [1000, 1001, 1002]) {
      test('forced mode $m, stereo 48 kHz', () {
        run(m, 48000, 2, opusApplicationAudio, forceMode: m);
      });
    }
    test('24 and 12 kHz input', () {
      run(1, 24000, 2, opusApplicationVoip);
      run(2, 12000, 1, opusApplicationAudio);
    });
  });
}
