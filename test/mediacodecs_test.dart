@Tags(['native'])
library;

import 'dart:math' as math;
import 'dart:typed_data';

import 'package:media_codecs/media_codecs.dart';
import 'package:test/test.dart';

/// Exercises the native mediacodecs_ffi library. Availability checks run in any
/// build; per-codec round trips self-skip when that codec is not linked.
///   dart test -t native
void main() {
  test('reports a version string', () {
    expect(codecsVersion(), startsWith('mediacodecs'));
  });

  test('availability flags are booleans', () {
    expect(haveOpus, isA<bool>());
    expect(haveVpx, isA<bool>());
    expect(haveH264, isA<bool>());
    expect(haveG722, isA<bool>());
  });

  test('g722 is always available', () {
    expect(haveG722, isTrue);
    expect(codecsVersion(), contains('g722'));
  });

  test('g722 round-trips 16 kHz PCM16', () {
    final enc = G722Encoder();
    final dec = G722Decoder();
    addTearDown(enc.close);
    addTearDown(dec.close);

    // 20 ms frame at 16 kHz = 320 samples.
    final pcm = Int16List(320);
    for (var i = 0; i < pcm.length; i++) {
      pcm[i] = (3000 * (i % 2 == 0 ? 1 : -1));
    }
    final packet = enc.encode(pcm);
    expect(packet.length, 160); // one byte per two samples at 64 kbps

    final out = dec.decode(packet);
    expect(out.length, 320);
  });

  test('g722 native and pure-Dart backends are bit-identical', () {
    final rng = math.Random(1234);
    for (final bitrate in [64000, 56000, 48000]) {
      final nativeEnc = G722Encoder(bitrate: bitrate);
      final dartEnc = G722EncoderDart(bitrate: bitrate);
      final nativeDec = G722Decoder(bitrate: bitrate);
      final dartDec = G722DecoderDart(bitrate: bitrate);

      // Drive several frames of mixed tone + noise so predictor state diverges
      // if the ports differ at all.
      for (var f = 0; f < 8; f++) {
        final pcm = Int16List(320);
        for (var i = 0; i < pcm.length; i++) {
          final tone = (math.sin((f * 320 + i) * 0.11) * 9000).round();
          pcm[i] = (tone + rng.nextInt(4001) - 2000).clamp(-32768, 32767);
        }
        final nativeBytes = nativeEnc.encode(pcm);
        final dartBytes = dartEnc.encode(pcm);
        expect(dartBytes, nativeBytes,
            reason: 'encode mismatch at $bitrate bps, frame $f');

        final nativePcm = nativeDec.decode(nativeBytes);
        final dartPcm = dartDec.decode(dartBytes);
        expect(dartPcm, nativePcm,
            reason: 'decode mismatch at $bitrate bps, frame $f');
      }
      nativeEnc.close();
      dartEnc.close();
      nativeDec.close();
      dartDec.close();
    }
  });

  test('opus round-trips PCM16', () {
    if (!haveOpus) {
      markTestSkipped('opus not linked');
      return;
    }
    final enc = OpusEncoder(sampleRate: 48000, channels: 1, bitrate: 64000);
    final dec = OpusDecoder(sampleRate: 48000, channels: 1);
    addTearDown(enc.close);
    addTearDown(dec.close);

    // 20 ms frame at 48 kHz = 960 samples.
    final pcm = Int16List(960);
    for (var i = 0; i < pcm.length; i++) {
      pcm[i] = (3000 * (i % 2 == 0 ? 1 : -1));
    }
    final packet = enc.encode(pcm, 960);
    expect(packet, isNotEmpty);

    final out = dec.decode(packet);
    expect(out.length, 960);
  }, tags: 'opus');

  test('vp8 encodes and decodes an I420 frame', () {
    if (!haveVpx) {
      markTestSkipped('vpx not linked');
      return;
    }
    const w = 320, h = 240;
    final frame = Uint8List(I420Frame.sizeFor(w, h))
      ..fillRange(0, w * h, 128) // gray Y
      ..fillRange(w * h, I420Frame.sizeFor(w, h), 128); // neutral chroma

    final enc = VpxEncoder(codec: VpxCodec.vp8, width: w, height: h);
    final dec = VpxDecoder(codec: VpxCodec.vp8);
    addTearDown(enc.close);
    addTearDown(dec.close);

    final encoded = enc.encode(frame);
    expect(encoded.data, isNotEmpty);
    expect(encoded.keyframe, isTrue);

    final decoded = dec.decode(encoded.data);
    expect(decoded, isNotNull);
    expect(decoded!.width, w);
    expect(decoded.height, h);
  }, tags: 'vpx');

  test('h264 encodes an I420 frame', () {
    if (!haveH264) {
      markTestSkipped('h264 not linked');
      return;
    }
    const w = 320, h = 240;
    final frame = Uint8List(I420Frame.sizeFor(w, h))..fillRange(0, w * h, 128);

    final enc = H264Encoder(width: w, height: h);
    addTearDown(enc.close);

    var bytes = enc.encode(frame);
    for (var i = 0; i < 5 && bytes.isEmpty; i++) {
      bytes = enc.encode(frame);
    }
    expect(bytes, isNotEmpty);
  }, tags: 'h264');
}
