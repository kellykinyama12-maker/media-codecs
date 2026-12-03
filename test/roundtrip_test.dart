@Tags(['native'])
library;

import 'dart:math' as math;
import 'dart:typed_data';

import 'package:media_codecs/media_codecs.dart';
import 'package:test/test.dart';

/// Round-trip fidelity tests using realistic signal data (textured frames,
/// tones) and quality metrics (PSNR / energy), not just "output is non-empty".
void main() {
  group('video round-trip (PSNR)', () {
    const w = 320, h = 240;
    final original = _texturedI420(w, h);

    void roundTrip(VpxCodec codec) {
      if (!haveVpx) {
        markTestSkipped('vpx not linked');
        return;
      }
      final enc = VpxEncoder(codec: codec, width: w, height: h, bitrate: 2000000);
      final dec = VpxDecoder(codec: codec);
      addTearDown(enc.close);
      addTearDown(dec.close);

      final ef = enc.encode(original);
      expect(ef.keyframe, isTrue, reason: 'first frame should be a keyframe');

      final decoded = dec.decode(ef.data);
      expect(decoded, isNotNull);
      expect(decoded!.width, w);
      expect(decoded.height, h);

      final psnr = _psnrY(original, decoded.data, w, h);
      expect(psnr, greaterThan(30.0),
          reason: '${codec.name} Y-plane PSNR too low: '
              '${psnr.toStringAsFixed(1)} dB');
    }

    test('vp8 reconstructs a textured frame at high PSNR',
        () => roundTrip(VpxCodec.vp8),
        tags: 'vpx');
    test('vp9 reconstructs a textured frame at high PSNR',
        () => roundTrip(VpxCodec.vp9),
        tags: 'vpx');

    test('h264 reconstructs a textured frame at high PSNR', () {
      if (!haveH264) {
        markTestSkipped('h264 not linked');
        return;
      }
      final enc = H264Encoder(width: w, height: h, bitrate: 2000000);
      final dec = H264Decoder();
      addTearDown(enc.close);
      addTearDown(dec.close);

      // Drive a few frames; openh264 may buffer before emitting.
      Uint8List bytes = enc.encode(original);
      for (var i = 0; i < 5 && bytes.isEmpty; i++) {
        bytes = enc.encode(original);
      }
      expect(bytes, isNotEmpty);

      I420Frame? decoded = dec.decode(bytes);
      for (var i = 0; i < 5 && decoded == null; i++) {
        decoded = dec.decode(enc.encode(original));
      }
      expect(decoded, isNotNull);
      expect(decoded!.width, w);
      expect(decoded.height, h);

      final psnr = _psnrY(original, decoded.data, w, h);
      expect(psnr, greaterThan(30.0),
          reason: 'h264 Y-plane PSNR too low: ${psnr.toStringAsFixed(1)} dB');
    }, tags: 'h264');
  });

  test('opus reconstructs a 440 Hz tone with matching energy', () {
    if (!haveOpus) {
      markTestSkipped('opus not linked');
      return;
    }
    const sampleRate = 48000, frames = 960; // 20 ms
    final enc = OpusEncoder(sampleRate: sampleRate, channels: 1, bitrate: 96000);
    final dec = OpusDecoder(sampleRate: sampleRate, channels: 1);
    addTearDown(enc.close);
    addTearDown(dec.close);

    double inRms = 0, outRms = 0;
    var steadyFrames = 0;
    // Skip the first couple frames to let encoder look-ahead/delay settle.
    for (var f = 0; f < 10; f++) {
      final pcm = _tone(sampleRate, 440, frames, f);
      final decoded = dec.decode(enc.encode(pcm, frames));
      if (f < 2) continue;
      inRms += _rms(pcm);
      outRms += _rms(decoded);
      steadyFrames++;
    }
    inRms /= steadyFrames;
    outRms /= steadyFrames;

    expect(outRms, greaterThan(0), reason: 'decoded audio is silent');
    final ratio = outRms / inRms;
    expect(ratio, inInclusiveRange(0.5, 1.5),
        reason: 'decoded energy ${ratio.toStringAsFixed(2)}x off from input');
  }, tags: 'opus');

  test('g722 reconstructs a 440 Hz tone with matching energy', () {
    const sampleRate = 16000, frames = 320; // 20 ms
    final enc = G722Encoder();
    final dec = G722Decoder();
    addTearDown(enc.close);
    addTearDown(dec.close);

    double inRms = 0, outRms = 0;
    var steadyFrames = 0;
    // Skip the first couple frames to let the sub-band predictors settle.
    for (var f = 0; f < 10; f++) {
      final pcm = _tone(sampleRate, 440, frames, f);
      final decoded = dec.decode(enc.encode(pcm));
      if (f < 2) continue;
      inRms += _rms(pcm);
      outRms += _rms(decoded);
      steadyFrames++;
    }
    inRms /= steadyFrames;
    outRms /= steadyFrames;

    expect(outRms, greaterThan(0), reason: 'decoded audio is silent');
    final ratio = outRms / inRms;
    expect(ratio, inInclusiveRange(0.5, 1.5),
        reason: 'decoded energy ${ratio.toStringAsFixed(2)}x off from input');
  });
}

/// Builds a textured I420 frame (gradients + checkerboard high-frequency
/// detail) so the codec has real content to compress.
Uint8List _texturedI420(int w, int h) {
  final cw = (w + 1) ~/ 2, ch = (h + 1) ~/ 2;
  final out = Uint8List(w * h + 2 * cw * ch);
  for (var y = 0; y < h; y++) {
    for (var x = 0; x < w; x++) {
      final grad = (x * 255 ~/ w);
      final chec1 = ((x ~/ 8) + (y ~/ 8)) & 1;
      out[y * w + x] = (grad + (chec1 == 1 ? 40 : -40)).clamp(0, 255);
    }
  }
  final uOff = w * h, vOff = w * h + cw * ch;
  for (var y = 0; y < ch; y++) {
    for (var x = 0; x < cw; x++) {
      out[uOff + y * cw + x] = (x * 255 ~/ cw).clamp(0, 255);
      out[vOff + y * cw + x] = (y * 255 ~/ ch).clamp(0, 255);
    }
  }
  return out;
}

Int16List _tone(int sampleRate, double hz, int frames, int frameIndex) {
  final pcm = Int16List(frames);
  final start = frameIndex * frames;
  for (var i = 0; i < frames; i++) {
    final t = (start + i) / sampleRate;
    pcm[i] = (math.sin(2 * math.pi * hz * t) * 12000).round();
  }
  return pcm;
}

double _rms(Int16List x) {
  var sum = 0.0;
  for (final v in x) {
    sum += v * v.toDouble();
  }
  return math.sqrt(sum / x.length);
}

/// Peak-signal-to-noise ratio over the Y plane (first w*h bytes).
double _psnrY(Uint8List a, Uint8List b, int w, int h) {
  final n = w * h;
  var mse = 0.0;
  for (var i = 0; i < n; i++) {
    final d = a[i] - b[i];
    mse += d * d;
  }
  mse /= n;
  if (mse == 0) return double.infinity;
  return 10 * (math.log(255 * 255 / mse) / math.ln10);
}
