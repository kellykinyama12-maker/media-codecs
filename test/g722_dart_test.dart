library;

import 'dart:math' as math;
import 'dart:typed_data';

import 'package:media_codecs/media_codecs.dart';
import 'package:test/test.dart';

/// Pure-Dart G.722 codec — no native library required.
void main() {
  Int16List tone(int sampleRate, double hz, int frames, int frameIndex) {
    final pcm = Int16List(frames);
    final start = frameIndex * frames;
    for (var i = 0; i < frames; i++) {
      final t = (start + i) / sampleRate;
      pcm[i] = (math.sin(2 * math.pi * hz * t) * 12000).round();
    }
    return pcm;
  }

  double rms(Int16List x) {
    var sum = 0.0;
    for (final v in x) {
      sum += v * v.toDouble();
    }
    return math.sqrt(sum / x.length);
  }

  test('encodes two samples per byte', () {
    final enc = G722EncoderDart();
    addTearDown(enc.close);
    final out = enc.encode(Int16List(320));
    expect(out.length, 160);
  });

  test('rejects an odd number of samples', () {
    final enc = G722EncoderDart();
    addTearDown(enc.close);
    expect(() => enc.encode(Int16List(5)), throwsArgumentError);
  });

  test('reconstructs a 440 Hz tone with matching energy', () {
    const sampleRate = 16000, frames = 320; // 20 ms
    final enc = G722EncoderDart();
    final dec = G722DecoderDart();
    addTearDown(enc.close);
    addTearDown(dec.close);

    double inRms = 0, outRms = 0;
    var steady = 0;
    for (var f = 0; f < 10; f++) {
      final pcm = tone(sampleRate, 440, frames, f);
      final decoded = dec.decode(enc.encode(pcm));
      if (f < 2) continue; // let predictors settle
      inRms += rms(pcm);
      outRms += rms(decoded);
      steady++;
    }
    inRms /= steady;
    outRms /= steady;

    expect(outRms, greaterThan(0), reason: 'decoded audio is silent');
    final ratio = outRms / inRms;
    expect(ratio, inInclusiveRange(0.5, 1.5),
        reason: 'decoded energy ${ratio.toStringAsFixed(2)}x off from input');
  });
}
