library;

import 'dart:math' as math;
import 'dart:typed_data';

import 'package:media_codecs/media_codecs.dart';
import 'package:test/test.dart';

/// Comfort Noise (RFC 3389) — pure Dart.
void main() {
  double rms(Int16List x) {
    var sum = 0.0;
    for (final v in x) {
      sum += v * v.toDouble();
    }
    return math.sqrt(sum / x.length);
  }

  test('encodes a single level byte in range', () {
    final pcm = Int16List(320);
    for (var i = 0; i < pcm.length; i++) {
      pcm[i] = ((i % 7) - 3) * 2000;
    }
    final payload = ComfortNoiseEncoder().encode(pcm);
    expect(payload.length, 1);
    expect(payload[0], inInclusiveRange(0, 127));
  });

  test('louder input yields a lower -dBov level', () {
    final quiet = Int16List(320)..fillRange(0, 320, 50);
    final loud = Int16List(320)..fillRange(0, 320, 8000);
    final lq = ComfortNoiseEncoder().encode(quiet)[0];
    final ll = ComfortNoiseEncoder().encode(loud)[0];
    expect(ll, lessThan(lq));
  });

  test('decoded noise RMS approximates the requested level', () {
    final input = Int16List(4000);
    final src = math.Random(7);
    for (var i = 0; i < input.length; i++) {
      input[i] = ((src.nextDouble() * 2 - 1) * 4000).round();
    }
    final payload = ComfortNoiseEncoder().encode(input);
    final dec = ComfortNoiseDecoder(random: math.Random(99));
    final noise = dec.decode(payload, input.length);

    final ratio = rms(noise) / rms(input);
    expect(ratio, inInclusiveRange(0.6, 1.6),
        reason: 'CN level off by ${ratio.toStringAsFixed(2)}x');
  });

  test('empty payload reuses the last level', () {
    final dec = ComfortNoiseDecoder(random: math.Random(1));
    final first = dec.decode(Uint8List.fromList([40]), 160);
    final second = dec.decode(Uint8List(0), 160);
    expect(rms(second), greaterThan(0));
    // Same level -> comparable energy.
    expect(rms(second) / rms(first), inInclusiveRange(0.5, 2.0));
  });
}
