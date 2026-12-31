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

void _roundTrip(int speed, int w, int h) {
  final enc =
      Vp8EncoderDart(width: w, height: h, bitrate: 600000, speed: speed);
  final dec = Vp8DecoderDart();
  var decoded = 0;
  for (var t = 0; t < 30; t++) {
    final src = _frame(w, h, t);
    final pkt = enc.encode(src, forceKeyframe: t == 20);
    if (t == 0 || t == 20) expect(pkt.keyframe, isTrue);
    if (pkt.data.isEmpty) continue; // dropped by rate control
    final out = dec.decode(pkt.data)!;
    expect(out.width, w);
    expect(out.height, h);
    expect(out.data.length, I420Frame.sizeFor(w, h));
    expect(_psnrY(src, out.data, w * h), greaterThan(30),
        reason: 'speed $speed ${w}x$h frame $t');
    decoded++;
  }
  expect(decoded, 30);
  enc.close();
  dec.close();
}

void main() {
  // Byte-exactness against libvpx is checked in test/vp8/ (needs the
  // reference DLL); these run anywhere.
  test('pure-Dart VP8 round trip at WebRTC speeds and odd sizes', () {
    for (final speed in [-6, -8, -12]) {
      _roundTrip(speed, 176, 144);
    }
    _roundTrip(-6, 97, 61);
  });

  test('pure-Dart VP8 encoder holds its target bitrate', () {
    const w = 320, h = 240;
    final enc = Vp8EncoderDart(width: w, height: h, bitrate: 300000);
    addTearDown(enc.close);
    final r = Random(3);
    var bits = 0, late = 0;
    for (var t = 0; t < 150; t++) {
      // Detailed, noisy texture.
      final src = _frame(w, h, t);
      for (var i = 0; i < w * h; i++) {
        final v = 128 +
            50 * sin((i % w + 3 * t) / 9) * cos((i ~/ w + t) / 13) +
            r.nextInt(7) -
            3;
        src[i] = v.round().clamp(0, 255);
      }
      if (t == 90) enc.setBitrate(150000);
      final n = enc.encode(src).data.length * 8;
      if (t < 90) {
        bits += n;
      } else if (t >= 105) {
        late += n;
      }
    }
    expect(bits * 30 / 90, closeTo(300000, 300000 * 0.15));
    expect(late * 30 / 45, closeTo(150000, 150000 * 0.2));
  });

  test(
      'temporal layers follow WebRTC\'s pattern; the base layer decodes '
      'alone', () {
    const w = 176, h = 144;
    final enc =
        Vp8EncoderDart(width: w, height: h, bitrate: 400000, temporalLayers: 3);
    addTearDown(enc.close);
    final base = Vp8DecoderDart(), all = Vp8DecoderDart();
    final ids = <int>[];
    for (var t = 0; t < 24; t++) {
      final src = _frame(w, h, t);
      final pkt = enc.encode(src);
      expect(pkt.data, isNotEmpty);
      ids.add(pkt.temporalLayerId);
      expect(_psnrY(src, all.decode(pkt.data)!.data, w * h), greaterThan(30));
      if (pkt.temporalLayerId == 0) {
        expect(
            _psnrY(src, base.decode(pkt.data)!.data, w * h), greaterThan(30));
      }
    }
    expect(ids, [
      for (var t = 0; t < 24; t++) const [0, 2, 1, 2][t % 4]
    ]);
    enc.setBitrate(300000, layerBitrates: [150000, 50000, 100000]);
    expect(enc.encode(_frame(w, h, 24)).data, isNotEmpty);
    expect(() => enc.setBitrate(300000, layerBitrates: [1000, 2000]),
        throwsArgumentError);
  });

  test('encodeAsync gives the same stream as encode', () async {
    const w = 160, h = 120;
    final a = Vp8EncoderDart(width: w, height: h, threads: 3);
    final b = Vp8EncoderDart(width: w, height: h);
    addTearDown(a.close);
    addTearDown(b.close);
    final futures = [
      for (var t = 0; t < 10; t++) a.encodeAsync(_frame(w, h, t))
    ];
    // Calls queue up in order; sync encode() is refused while one is pending.
    expect(() => a.encode(_frame(w, h, 0)), throwsStateError);
    final out = await Future.wait(futures);
    for (var t = 0; t < 10; t++) {
      expect(out[t].data, b.encode(_frame(w, h, t)).data);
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

  test('VpxEncoder / VpxDecoder handle VP8 without the native library', () {
    final enc = VpxEncoder(codec: VpxCodec.vp8, width: 64, height: 48);
    final dec = VpxDecoder();
    addTearDown(enc.close);
    addTearDown(dec.close);
    final ef = enc.encode(_frame(64, 48, 0));
    expect(ef.keyframe, isTrue);
    final out = dec.decode(ef.data)!;
    expect(out.width, 64);
    expect(out.height, 48);
  });

  test('rejects bad input', () {
    for (final make in <Object Function()>[
      () => Vp8EncoderDart(width: 0, height: 64),
      () => Vp8EncoderDart(width: 64, height: 48, speed: -2),
      () => Vp8EncoderDart(width: 64, height: 48, speed: 17),
      () => Vp8EncoderDart(width: 64, height: 48, temporalLayers: 5),
      () => Vp8EncoderDart(width: 64, height: 48, bitrate: 999),
      () => Vp8EncoderDart(width: 64, height: 48, fps: 0),
      () => Vp8EncoderDart(width: 64, height: 48, tokenPartitions: 4),
    ]) {
      expect(make, throwsArgumentError);
    }
    final enc = Vp8EncoderDart(width: 64, height: 48);
    expect(() => enc.encode(Uint8List(100)), throwsArgumentError);
    enc.close();
    expect(() => enc.encode(_frame(64, 48, 0)), throwsStateError);
    final dec = Vp8DecoderDart();
    expect(
        () => dec.decode(Uint8List.fromList([1, 2, 3])), throwsFormatException);
    dec.close();
    expect(() => dec.decode(Uint8List(10)), throwsStateError);
  });
}
