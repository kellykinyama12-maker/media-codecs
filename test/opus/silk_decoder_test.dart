@TestOn('vm')
library;

import 'dart:ffi';
import 'dart:math';
import 'dart:typed_data';

import 'package:media_codecs/src/opus_dart/celt/entcode.dart';
import 'package:media_codecs/src/opus_dart/silk/decoder.dart';
import 'package:test/test.dart';

import 'opus_ref.dart';

typedef _P = Pointer<Void>;

/// Speech-like test audio: voiced harmonics with pitch glides, noise
/// bursts (unvoiced) and silence, so all SILK signal types occur.
Int16List _speech(Random r, int frames, int channels, int t0) {
  final pcm = Int16List(frames * channels);
  for (var i = 0; i < frames; i++) {
    final t = t0 + i;
    final seg = (t ~/ 9600) % 4;
    for (var c = 0; c < channels; c++) {
      double v;
      switch (seg) {
        case 0:
        case 1:
          final f0 = 110 + 60 * sin(t / 7000) + c * 7;
          v = 0;
          for (var h = 1; h < 12; h++) {
            v += sin(2 * pi * f0 * h * t / 48000) / h;
          }
          v *= 6000 * (0.6 + 0.4 * sin(t / 2000));
        case 2:
          v = (r.nextDouble() * 2 - 1) * 3000;
        default:
          v = (r.nextDouble() * 2 - 1) * 20;
      }
      pcm[i * channels + c] = v.round().clamp(-32768, 32767);
    }
  }
  return pcm;
}

void main() {
  group('SILK decoder matches libopus', skip: opusRefSkip, () {
    late final DynamicLibrary lib;
    setUpAll(() => lib = ref.lib);

    for (final channels in [1, 2]) {
      for (final bw in [1101, 1102, 1103]) {
        for (final apiRate in [48000, 16000, 8000, 24000, 12000]) {
          test('ch=$channels bw=$bw api=$apiRate', () {
            _run(lib, channels, bw, apiRate);
          });
        }
      }
    }
  });
}

void _run(DynamicLibrary lib, int channels, int bw, int apiRate) {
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
  final getSize = lib
      .lookupFunction<
        Int32 Function(Pointer<Int32>),
        int Function(Pointer<Int32>)
      >('silk_Get_Decoder_Size');
  final initDec = lib.lookupFunction<Int32 Function(_P), int Function(_P)>(
    'silk_InitDecoder',
  );
  final silkDecode = lib
      .lookupFunction<
        Int32 Function(
          _P,
          Pointer<Int32>,
          Int32,
          Int32,
          _P,
          Pointer<Int16>,
          Pointer<Int32>,
          Int32,
        ),
        int Function(
          _P,
          Pointer<Int32>,
          int,
          int,
          _P,
          Pointer<Int16>,
          Pointer<Int32>,
          int,
        )
      >('silk_Decode');
  final decInit = lib
      .lookupFunction<
        Void Function(_P, Pointer<Uint8>, Uint32),
        void Function(_P, Pointer<Uint8>, int)
      >('ec_dec_init');

  final r = Random(channels * 7 + bw * 13 + apiRate);
  final scope = NativeScope();
  try {
    final err = scope.alloc<Int32>(4);
    final enc = encCreate(48000, channels, 2048, err);
    expect(err.value, 0);
    encCtl(enc, 11002, 1000); // OPUS_SET_FORCE_MODE(MODE_SILK_ONLY)
    encCtl(enc, 4008, bw); // OPUS_SET_BANDWIDTH
    encCtl(enc, 4012, 1); // OPUS_SET_INBAND_FEC
    encCtl(enc, 4014, 20); // OPUS_SET_PACKET_LOSS_PERC

    final sizePtr = scope.alloc<Int32>(4);
    getSize(sizePtr);
    final cDec = scope.alloc<Void>(sizePtr.value);
    initDec(cDec);
    final ctl = scope.alloc<Int32>(4 * 8);
    final ecCtx = scope.alloc<Void>(ref.ecCtxSize);
    final cOut = scope.alloc<Int16>(2 * 4096);
    final cN = scope.alloc<Int32>(4);
    final cPcm = scope.alloc<Int16>(2 * 2880 * 2);
    final cPkt = scope.alloc<Uint8>(1500);

    final dDec = SilkDecoder()..init();
    final dCtl = SilkDecControl();

    var t = 0;
    final counts = <int, int>{};
    Uint8List? prevPkt;
    for (var frame = 0; frame < 250; frame++) {
      final ms = [10, 20, 40, 60][r.nextInt(4)];
      final frameSize = 48 * ms;
      encCtl(enc, 4002, [6000, 12000, 20000, 32000, 40000][r.nextInt(5)]);
      final pcm = _speech(r, frameSize, channels, t);
      t += frameSize;
      cPcm.asTypedList(pcm.length).setAll(0, pcm);
      final len = encode(enc, cPcm, frameSize, cPkt, 1500);
      expect(len, greaterThan(0));
      final pkt = Uint8List.fromList(cPkt.asTypedList(len));
      final toc = pkt[0];
      final config = toc >> 3;
      if (config >= 12 || (toc & 3) != 0 || len < 2) {
        prevPkt = null;
        continue; // only single-frame SILK-only packets here
      }
      final internalRate = [8000, 12000, 16000][config >> 2];
      final stereo = (toc & 4) != 0 ? 2 : 1;

      // Occasionally lose a packet (PLC) or recover it from FEC.
      final mode = r.nextInt(10);
      final lostFlag = mode == 0
          ? flagPacketLost
          : (mode == 1 && prevPkt != null ? flagDecodeLbrr : flagDecodeNormal);
      final data = pkt.sublist(1);
      final payloadMs = ms;

      // C: ctl = {nChannelsAPI, nChannelsInternal, API_sampleRate,
      //           internalSampleRate, payloadSize_ms, prevPitchLag, deep_plc}
      final c = ctl.asTypedList(8);
      c.setAll(0, [
        channels,
        stereo,
        apiRate,
        internalRate,
        payloadMs,
        0,
        0,
        0,
      ]);
      final cData = scope.bytes(data);
      decInit(ecCtx, cData, data.length);
      final dEc = EcDec(data, data.length);
      dCtl
        ..nChannelsApi = channels
        ..nChannelsInternal = stereo
        ..apiSampleRate = apiRate
        ..internalSampleRate = internalRate
        ..payloadSizeMs = payloadMs;

      final total = apiRate * ms ~/ 1000;
      var decoded = 0;
      var first = true;
      final dOut = Int16List(4096);
      while (decoded < total) {
        final cRet = silkDecode(
          cDec,
          ctl,
          lostFlag,
          first ? 1 : 0,
          lostFlag == flagPacketLost ? nullptr : ecCtx,
          cOut,
          cN,
          0,
        );
        final (dRet, dN) = dDec.decode(
          dCtl,
          lostFlag,
          first,
          lostFlag == flagPacketLost ? null : dEc,
          dOut,
          0,
        );
        final why =
            'frame $frame ms=$ms lost=$lostFlag stereo=$stereo '
            'internal=$internalRate decoded=$decoded';
        expect(dRet, cRet, reason: why);
        expect(dN, cN.value, reason: why);
        expect(
          dOut.sublist(0, dN * channels),
          cOut.asTypedList(dN * channels),
          reason: 'pcm $why',
        );
        expect(dCtl.prevPitchLag, c[5], reason: 'pitch $why');
        if (lostFlag != flagPacketLost) {
          expect(dEc.rng, ref.ecRng(ecCtx), reason: 'rng $why');
          expect(dEc.tell(), ref.ecTell(ecCtx), reason: 'tell $why');
        }
        decoded += dN;
        first = false;
      }
      prevPkt = pkt;
      counts[lostFlag] = (counts[lostFlag] ?? 0) + 1;
    }
    expect(counts[flagDecodeNormal], greaterThan(150), reason: '$counts');
    expect(counts[flagPacketLost], greaterThan(5), reason: '$counts');
    expect(counts[flagDecodeLbrr], greaterThan(5), reason: '$counts');
    encDestroy(enc);
  } finally {
    scope.free();
  }
}
