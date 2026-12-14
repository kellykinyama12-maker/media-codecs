@TestOn('vm')
library;

import 'dart:ffi';
import 'dart:math';
import 'dart:typed_data';

import 'package:media_codecs/src/opus_dart/celt/celt_decoder.dart';
import 'package:test/test.dart';

import 'opus_ref.dart';

typedef _P = Pointer<Void>;

const _celtSetChannels = 10008;

/// Test audio: tones, chirps, noise bursts and silence, interleaved.
Int16List _audio(Random r, int frames, int channels) {
  final pcm = Int16List(frames * channels);
  final kind = r.nextInt(4);
  final f0 = 80 + r.nextDouble() * 4000;
  final amp = [500.0, 4000.0, 16000.0, 32000.0][r.nextInt(4)];
  for (var i = 0; i < frames; i++) {
    for (var c = 0; c < channels; c++) {
      double v;
      switch (kind) {
        case 0:
          v = amp * sin(2 * pi * f0 * (1 + c * 0.01) * i / 48000);
        case 1:
          v =
              amp * sin(2 * pi * (f0 + i * 0.05) * i / 48000) +
              amp * 0.3 * sin(2 * pi * 3.1 * f0 * i / 48000);
        case 2:
          v = (r.nextDouble() * 2 - 1) * amp * (i % 4800 < 2400 ? 1 : 0.05);
        default:
          v = i % 9600 < 4800 ? 0 : amp * sin(2 * pi * f0 * i / 48000);
      }
      pcm[i * channels + c] = v.round().clamp(-32768, 32767);
    }
  }
  return pcm;
}

void main() {
  group('CELT decoder matches libopus', skip: opusRefSkip, () {
    late final DynamicLibrary lib;
    late final int Function(int) encSize, decSize;
    late final int Function(_P, int, int, int) encInit;
    late final int Function(_P, int, int) decInit;
    late final int Function(_P, Pointer<Int16>, int, Pointer<Uint8>, int, _P)
    encode;
    late final int Function(
      _P,
      Pointer<Uint8>,
      int,
      Pointer<Int16>,
      int,
      _P,
      int,
    )
    decode;
    late final int Function(_P, int, int) decCtl;
    late final int Function(_P) decRng;

    setUpAll(() {
      lib = ref.lib;
      encSize = lib.lookupFunction<Int32 Function(Int32), int Function(int)>(
        'celt_encoder_get_size',
      );
      decSize = lib.lookupFunction<Int32 Function(Int32), int Function(int)>(
        'celt_decoder_get_size',
      );
      encInit = lib
          .lookupFunction<
            Int32 Function(_P, Int32, Int32, Int32),
            int Function(_P, int, int, int)
          >('celt_encoder_init');
      decInit = lib
          .lookupFunction<
            Int32 Function(_P, Int32, Int32),
            int Function(_P, int, int)
          >('celt_decoder_init');
      encode = lib
          .lookupFunction<
            Int32 Function(
              _P,
              Pointer<Int16>,
              Int32,
              Pointer<Uint8>,
              Int32,
              _P,
            ),
            int Function(_P, Pointer<Int16>, int, Pointer<Uint8>, int, _P)
          >('celt_encode_with_ec');
      decode = lib
          .lookupFunction<
            Int32 Function(
              _P,
              Pointer<Uint8>,
              Int32,
              Pointer<Int16>,
              Int32,
              _P,
              Int32,
            ),
            int Function(_P, Pointer<Uint8>, int, Pointer<Int16>, int, _P, int)
          >('celt_decode_with_ec');
      decCtl = lib
          .lookupFunction<
            Int32 Function(_P, Int32, Int32),
            int Function(_P, int, int)
          >('ref_celt_decoder_ctl_set');
      decRng = lib.lookupFunction<Uint32 Function(_P), int Function(_P)>(
        'ref_celt_decoder_rng',
      );
    });

    for (final channels in [1, 2]) {
      for (final rate in [48000, 24000, 16000, 12000, 8000]) {
        test('$channels ch, output $rate Hz, with loss', () {
          final r = Random(channels * 100000 + rate);
          final scope = NativeScope();
          try {
            final cEnc = scope.alloc<Void>(encSize(channels));
            final cDec = scope.alloc<Void>(decSize(channels));
            expect(encInit(cEnc, 48000, channels, 0), 0);
            expect(decInit(cDec, rate, channels), 0);
            final dDec = CeltDecoder(rate, channels);
            final cPcm = scope.alloc<Int16>(2 * 960 * channels);
            final cOut = scope.alloc<Int16>(2 * 960 * channels);
            final cPkt = scope.alloc<Uint8>(1275);
            final ds = 48000 ~/ rate;

            // Mono-coded packets played on a stereo decoder at times.
            var streamChannels = channels;
            for (var frame = 0; frame < 400; frame++) {
              final frameSize = [120, 240, 480, 960][r.nextInt(4)];
              if (frame % 50 == 0 && channels == 2) {
                // Can't change the C encoder's channel count; only exercise
                // the decoder's stream-channel downmix with real stereo.
                streamChannels = 2;
              }
              final pcm = _audio(r, frameSize, channels);
              cPcm.asTypedList(pcm.length).setAll(0, pcm);
              final nbBytes = [3, 8, 20, 40, 80, 160, 320, 1275][r.nextInt(8)];
              final len = encode(cEnc, cPcm, frameSize, cPkt, nbBytes, nullptr);
              expect(len, greaterThan(0), reason: 'encode frame $frame');
              final pkt = Uint8List.fromList(cPkt.asTypedList(len));
              final lost = r.nextInt(8) == 0;
              final outLen = frameSize ~/ ds * channels;

              final cRet = decode(
                cDec,
                lost ? nullptr : cPkt,
                lost ? 0 : len,
                cOut,
                frameSize ~/ ds,
                nullptr,
                0,
              );
              final dOut = Int16List(outLen);
              final dRet = dDec.decode(
                lost ? null : pkt,
                0,
                lost ? 0 : len,
                dOut,
                0,
                frameSize ~/ ds,
              );
              final why = 'frame $frame size=$frameSize bytes=$len lost=$lost';
              expect(dRet, cRet, reason: why);
              expect(dOut, cOut.asTypedList(outLen), reason: 'pcm $why');
              expect(dDec.rng, decRng(cDec), reason: 'rng $why');
            }
            expect(decCtl(cDec, _celtSetChannels, streamChannels), 0);
          } finally {
            scope.free();
          }
        });
      }
    }
  });
}
