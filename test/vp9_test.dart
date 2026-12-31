import 'dart:math';
import 'dart:typed_data';

import 'package:media_codecs/media_codecs.dart';
import 'package:test/test.dart';

/// A moving gradient with a moving square, packed I420.
Uint8List _frame(int w, int h, int t) {
  final cw = (w + 1) ~/ 2, ch = (h + 1) ~/ 2;
  final out = Uint8List(I420Frame.sizeFor(w, h));
  for (var y = 0; y < h; y++) {
    for (var x = 0; x < w; x++) {
      final inSquare = (x - 2 * t) % w < 24 && (y - t) % h < 24;
      out[y * w + x] = inSquare ? 230 : (x + 2 * y + 3 * t) & 0xff;
    }
  }
  out.fillRange(w * h, w * h + cw * ch, 110);
  out.fillRange(w * h + cw * ch, out.length, 150);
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

void main() {
  // Bit-exactness against libvpx is checked in test/vp9/ (needs the
  // reference DLL); these run anywhere.
  test('pure-Dart VP9 round trip, odd frame size', () {
    const w = 177, h = 99;
    final enc = Vp9EncoderDart(width: w, height: h, bitrate: 600000);
    final dec = Vp9DecoderDart();
    addTearDown(enc.close);
    addTearDown(dec.close);
    for (var t = 0; t < 12; t++) {
      final src = _frame(w, h, t);
      final pkt = enc.encode(src, forceKeyframe: t == 8);
      expect(pkt.keyframe, t == 0 || t == 8, reason: 'frame $t');
      final out = dec.decode(pkt.data)!;
      expect(out.width, w);
      expect(out.height, h);
      expect(out.data.length, I420Frame.sizeFor(w, h));
      expect(_psnrY(src, out.data, w * h), greaterThan(30), reason: 'frame $t');
    }
  });

  test('pure-Dart VP9 encoder follows bitrate changes', () {
    const w = 160, h = 120;
    final enc = Vp9EncoderDart(width: w, height: h, bitrate: 1000000);
    addTearDown(enc.close);
    final r = Random(7);
    // Noisy content, so the encoder has a use for the higher bitrate.
    int bytesOver(int from) {
      var n = 0;
      for (var t = from; t < from + 30; t++) {
        final src = _frame(w, h, t);
        for (var i = 0; i < w * h; i++) {
          src[i] = (src[i] + r.nextInt(41) - 20).clamp(0, 255);
        }
        n += enc.encode(src).data.length;
      }
      return n;
    }

    final high = bytesOver(0);
    enc.setBitrate(100000);
    bytesOver(30); // let the buffer settle
    final low = bytesOver(60);
    expect(low, lessThan(high ~/ 3));
    // 30 frames at 30 fps and 100 kbit/s.
    expect(low * 8, closeTo(100000, 30000));
  });

  test('VpxEncoder / VpxDecoder handle VP9 without the native library', () {
    final enc = VpxEncoder(codec: VpxCodec.vp9, width: 64, height: 48);
    final dec = VpxDecoder(codec: VpxCodec.vp9);
    addTearDown(enc.close);
    addTearDown(dec.close);
    final ef = enc.encode(_frame(64, 48, 0));
    expect(ef.keyframe, isTrue);
    final out = dec.decode(ef.data)!;
    expect(out.width, 64);
    expect(out.height, 48);
  });

  test('rejects bad input', () {
    expect(() => Vp9EncoderDart(width: 0, height: 48), throwsArgumentError);
    expect(() => Vp9EncoderDart(width: 64, height: 48, speed: 4),
        throwsArgumentError);
    expect(() => Vp9EncoderDart(width: 64, height: 48, bitrate: 10),
        throwsArgumentError);
    final enc = Vp9EncoderDart(width: 64, height: 48);
    expect(() => enc.encode(Uint8List(100)), throwsArgumentError);
    enc.close();
    expect(() => enc.encode(_frame(64, 48, 0)), throwsStateError);
    final dec = Vp9DecoderDart();
    expect(() => dec.decode(Uint8List.fromList([0x82, 0x49, 0x83])),
        throwsFormatException);
    dec.close();
    expect(() => dec.decode(Uint8List(10)), throwsStateError);
  });
}
