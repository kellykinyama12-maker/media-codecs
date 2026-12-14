@TestOn('vm')
library;

import 'dart:ffi';
import 'dart:math';
import 'dart:typed_data';

import 'package:media_codecs/src/opus_dart/opus_decoder.dart';
import 'package:test/test.dart';

import 'opus_ref.dart';

typedef _P = Pointer<Void>;

const _setBitrate = 4002;
const _setBandwidth = 4008;
const _setInbandFec = 4012;
const _setPacketLoss = 4014;
const _setForceChannels = 4022;
const _setForceMode = 11002;
const _setGain = 4034;
const _getFinalRange = 4031;
const _autoValue = -1000;

/// Mixed test audio: speech-like harmonics, music-like chords, noise and
/// silence, switching every 200 ms.
Int16List _audio(Random r, int frames, int channels, int t0) {
  final pcm = Int16List(frames * channels);
  for (var i = 0; i < frames; i++) {
    final t = t0 + i;
    final seg = (t ~/ 9600) % 5;
    for (var c = 0; c < channels; c++) {
      double v;
      switch (seg) {
        case 0:
          final f0 = 120 + 50 * sin(t / 6000) + c * 5;
          v = 0;
          for (var h = 1; h < 15; h++) {
            v += sin(2 * pi * f0 * h * t / 48000) / h;
          }
          v *= 7000;
        case 1:
          v = 0;
          for (final f in [261.6, 329.6, 392.0, 523.2, 1046.5, 4186.0]) {
            v += sin(2 * pi * f * (1 + 0.002 * c) * t / 48000);
          }
          v *= 3500;
        case 2:
          v = (r.nextDouble() * 2 - 1) * 9000;
        case 3:
          v = 0;
        default:
          v = 25000 * sin(2 * pi * (200 + t * 0.02) * t / 48000);
      }
      pcm[i * channels + c] = v.round().clamp(-32768, 32767);
    }
  }
  return pcm;
}

void main() {
  group('Opus decoder matches libopus opus_decode', skip: opusRefSkip, () {
    for (final channels in [1, 2]) {
      for (final rate in [48000, 24000, 16000, 12000, 8000]) {
        test('$channels ch at $rate Hz', () => _run(channels, rate));
      }
    }
  });

  test('packet parsing helpers', () {
    final pkt = Uint8List.fromList([0x1B, 1, 2, 3]); // SILK NB 60 ms, code 3
    expect(opusPacketGetMode(pkt[0]), modeSilkOnly);
    expect(opusPacketGetSamplesPerFrame(pkt[0], 48000), 2880);
    expect(
      opusPacketParse(Uint8List.fromList([0xFC, 1, 2]), 0, 3),
      isA<OpusPacketInfo>().having((p) => p.count, 'count', 1),
    );
    expect(opusPacketParse(Uint8List(0), 0, 0), opusInvalidPacket);
  });
}

void _run(int channels, int rate) {
  final lib = ref.lib;
  final encCreate = lib
      .lookupFunction<
        _P Function(Int32, Int32, Int32, Pointer<Int32>),
        _P Function(int, int, int, Pointer<Int32>)
      >('opus_encoder_create');
  final encDestroy = lib.lookupFunction<Void Function(_P), void Function(_P)>(
    'opus_encoder_destroy',
  );
  final encCtl = lib
      .lookupFunction<
        Int32 Function(_P, Int32, Int32),
        int Function(_P, int, int)
      >('ref_opus_encoder_ctl_set');
  final encode = lib
      .lookupFunction<
        Int32 Function(_P, Pointer<Int16>, Int32, Pointer<Uint8>, Int32),
        int Function(_P, Pointer<Int16>, int, Pointer<Uint8>, int)
      >('opus_encode');
  final decCreate = lib
      .lookupFunction<
        _P Function(Int32, Int32, Pointer<Int32>),
        _P Function(int, int, Pointer<Int32>)
      >('opus_decoder_create');
  final decDestroy = lib.lookupFunction<Void Function(_P), void Function(_P)>(
    'opus_decoder_destroy',
  );
  final decCtlSet = lib
      .lookupFunction<
        Int32 Function(_P, Int32, Int32),
        int Function(_P, int, int)
      >('ref_opus_decoder_ctl_set');
  final decCtlGet = lib
      .lookupFunction<Int32 Function(_P, Int32), int Function(_P, int)>(
        'ref_opus_decoder_ctl_get',
      );
  final decode = lib
      .lookupFunction<
        Int32 Function(_P, Pointer<Uint8>, Int32, Pointer<Int16>, Int32, Int32),
        int Function(_P, Pointer<Uint8>, int, Pointer<Int16>, int, int)
      >('opus_decode');

  final r = Random(channels * 1000 + rate);
  final scope = NativeScope();
  try {
    final err = scope.alloc<Int32>(4);
    final apps = [2048, 2049, 2051]; // VOIP, AUDIO, RESTRICTED_LOWDELAY
    final encoders = [
      for (final app in apps) encCreate(48000, channels, app, err),
    ];
    final cDec = decCreate(rate, channels, err);
    expect(err.value, 0);
    final dDec = OpusDecoderState(rate, channels);
    final cPcm = scope.alloc<Int16>(2 * 5760 * 2);
    final cOut = scope.alloc<Int16>(2 * 5760 * 2);
    final cPkt = scope.alloc<Uint8>(1500);
    final dOut = Int16List(5760 * 2);
    final modes = <int, int>{};
    var t = 0;
    Uint8List? pending;
    for (var frame = 0; frame < 500; frame++) {
      final enc = encoders[r.nextInt(encoders.length)];
      if (r.nextInt(6) == 0) {
        encCtl(
          enc,
          _setForceMode,
          [_autoValue, 1000, 1001, 1002][r.nextInt(4)],
        );
      }
      if (r.nextInt(6) == 0) {
        encCtl(
          enc,
          _setBandwidth,
          [_autoValue, 1101, 1102, 1103, 1104, 1105][r.nextInt(6)],
        );
      }
      if (channels == 2 && r.nextInt(8) == 0) {
        encCtl(enc, _setForceChannels, [_autoValue, 1, 2][r.nextInt(3)]);
      }
      encCtl(
        enc,
        _setBitrate,
        [6000, 10000, 16000, 24000, 32000, 64000, 128000][r.nextInt(7)],
      );
      encCtl(enc, _setInbandFec, r.nextInt(2));
      encCtl(enc, _setPacketLoss, r.nextInt(30));
      final frameSize = [
        120,
        240,
        480,
        960,
        1920,
        2880,
        3840,
        5760,
      ][r.nextInt(8)];
      final pcm = _audio(r, frameSize, channels, t);
      t += frameSize;
      cPcm.asTypedList(pcm.length).setAll(0, pcm);
      final len = encode(enc, cPcm, frameSize, cPkt, 1500);
      expect(len, greaterThan(0), reason: 'encode $frame');
      final pkt = Uint8List.fromList(cPkt.asTypedList(len));
      modes.update(opusPacketGetMode(pkt[0]), (v) => v + 1, ifAbsent: () => 1);
      if (r.nextInt(25) == 0) {
        final g = r.nextInt(3000) - 1500;
        decCtlSet(cDec, _setGain, g);
        dDec.decodeGain = g;
      }

      // 1 in 8 packets is "lost": conceal it, or recover it from the next
      // packet's FEC data.
      final outSize = frameSize * rate ~/ 48000;
      void check(String what, Uint8List? data, int fec) {
        final cData = data == null ? nullptr : scope.bytes(data);
        final cRet = decode(cDec, cData, data?.length ?? 0, cOut, outSize, fec);
        final dRet = dDec.decode(
          data,
          0,
          data?.length ?? 0,
          dOut,
          0,
          outSize,
          decodeFec: fec != 0,
        );
        final why =
            '$what frame $frame size=$frameSize toc=${pkt[0]} '
            'len=$len';
        expect(dRet, cRet, reason: why);
        if (cRet > 0) {
          expect(
            dOut.sublist(0, cRet * channels),
            cOut.asTypedList(cRet * channels),
            reason: 'pcm $why',
          );
        }
        expect(
          dDec.finalRange,
          decCtlGet(cDec, _getFinalRange) & 0xFFFFFFFF,
          reason: 'range $why',
        );
      }

      if (pending != null) {
        // The previous packet was lost; this one may carry its FEC.
        check('fec', pkt, 1);
        pending = null;
      }
      if (r.nextInt(8) == 0) {
        if (r.nextBool()) {
          pending = pkt; // recover via FEC from the next packet
        } else {
          check('plc', null, 0);
        }
        continue;
      }
      check('normal', pkt, 0);
    }
    expect(modes.length, 3, reason: 'all modes exercised: $modes');
    for (final e in encoders) {
      encDestroy(e);
    }
    decDestroy(cDec);
  } finally {
    scope.free();
  }
}
