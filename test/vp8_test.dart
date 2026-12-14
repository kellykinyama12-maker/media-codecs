import 'dart:math';
import 'dart:typed_data';

import 'package:media_codecs/media_codecs.dart';
import 'package:test/test.dart';

/// A moving gradient with a moving square, packed I420.
Uint8List _frame(int w, int h, int t) {
  final out = Uint8List(I420Frame.sizeFor(w, h));
  for (var y = 0; y < h; y++) {
    for (var x = 0; x < w; x++) {
      final inSquare = (x - 2 * t) % w < 24 && (y - t) % h < 24;
      out[y * w + x] = inSquare ? 230 : (x + 2 * y + 3 * t) & 0xff;
    }
  }
  out.fillRange(w * h, w * h + (w ~/ 2) * (h ~/ 2), 110);
  out.fillRange(w * h + (w ~/ 2) * (h ~/ 2), out.length, 150);
  return out;
}

double _psnrY(Uint8List a, Uint8List b, int n) {
  var se = 0;
  for (var i = 0; i < n; i++) {
    final d = a[i] - b[i];
    se += d * d;
  }
  return se == 0 ? 99 : 10 * log(255 * 255 * n / se) / ln10;
}

void _roundTrip(int speed) {
  const w = 176, h = 144;
  final enc =
      Vp8EncoderDart(width: w, height: h, bitrate: 600000, speed: speed);
  final dec = Vp8DecoderDart();
  var decoded = 0;
  for (var t = 0; t < 30; t++) {
    final src = _frame(w, h, t);
    final pkt = enc.encode(src, forceKeyframe: t == 0);
    if (t == 0) expect(pkt.keyframe, isTrue);
    if (pkt.data.isEmpty) continue; // dropped by rate control
    final out = dec.decode(pkt.data)!;
    expect(out.width, w);
    expect(out.height, h);
    expect(out.data.length, I420Frame.sizeFor(w, h));
    expect(_psnrY(src, out.data, w * h), greaterThan(30),
        reason: 'speed $speed');
    decoded++;
  }
  expect(decoded, greaterThan(10));
  enc.close();
  dec.close();
}

void main() {
  // Bit-exactness against libvpx is checked in test/vp8/ (needs the
  // reference DLL); these run anywhere.
  test('pure-Dart VP8 round trip at every speed', () {
    for (final speed in [0, 1, 2]) {
      _roundTrip(speed);
    }
  });

  test('pure-Dart VP8 encoder holds its target bitrate without drops', () {
    const w = 320, h = 240, bitrate = 300000;
    final enc = Vp8EncoderDart(width: w, height: h, bitrate: bitrate);
    addTearDown(enc.close);
    final r = Random(3);
    var bits = 0, dropped = 0;
    for (var t = 0; t < 90; t++) {
      // Detailed, noisy texture: too expensive for the budget at mid qi.
      final src = _frame(w, h, t);
      for (var i = 0; i < w * h; i++) {
        final v = 128 +
            50 * sin((i % w + 3 * t) / 9) * cos((i ~/ w + t) / 13) +
            r.nextInt(7) -
            3;
        src[i] = v.round().clamp(0, 255);
      }
      final pkt = enc.encode(src);
      if (pkt.data.isEmpty) {
        dropped++;
      } else {
        bits += pkt.data.length * 8;
      }
    }
    expect(dropped, 0);
    // CBR over the whole run, keyframe included.
    expect(bits * 30 / 90, closeTo(bitrate, bitrate * 0.1));
  });

  test('encodeAsync on several cores gives a valid, accurate stream',
      () async {
    const w = 320, h = 240;
    final enc =
        Vp8EncoderDart(width: w, height: h, bitrate: 600000, threads: 3);
    final dec = Vp8DecoderDart();
    addTearDown(enc.close);
    addTearDown(dec.close);
    for (var t = 0; t < 30; t++) {
      final src = _frame(w, h, t);
      final pkt = await enc.encodeAsync(src);
      if (pkt.data.isEmpty) continue;
      final out = dec.decode(pkt.data)!;
      expect(_psnrY(src, out.data, w * h), greaterThan(30), reason: 'frame $t');
    }
    // Calls queue up in order; sync encode() is refused while one is pending.
    final a = enc.encodeAsync(_frame(w, h, 30));
    final b = enc.encodeAsync(_frame(w, h, 31));
    expect(() => enc.encode(_frame(w, h, 32)), throwsStateError);
    for (final p in await Future.wait([a, b])) {
      if (p.data.isNotEmpty) dec.decode(p.data);
    }
  });

  test('VpxDecoder decodes VP8 without the native library if needed', () {
    final dec = VpxDecoder();
    addTearDown(dec.close);
    final enc = Vp8EncoderDart(width: 64, height: 48);
    addTearDown(enc.close);
    final out = dec.decode(enc.encode(_frame(64, 48, 0)).data)!;
    expect(out.width, 64);
    expect(out.height, 48);
  });

  test('rejects bad input', () {
    expect(() => Vp8EncoderDart(width: 100, height: 64), throwsArgumentError);
    expect(() => Vp8EncoderDart(width: 64, height: 48, speed: 3),
        throwsArgumentError);
    final dec = Vp8DecoderDart();
    expect(() => dec.decode(Uint8List.fromList([1, 2, 3])),
        throwsFormatException);
    dec.close();
    expect(() => dec.decode(Uint8List(10)), throwsStateError);
  });
}
