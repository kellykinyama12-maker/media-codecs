@TestOn('vm')
library;

import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:media_codecs/src/vp9_dart/decoder.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import 'vp9_ref.dart';

/// Corrupt and truncated input must make the decoder throw
/// [Vp9DecodeException] (or decode something), never crash or hang, and
/// the decoder must recover at the next key frame.
void main() {
  final dir = vp9VectorsDir;
  final skip = dir == null ? 'VP9 vectors not fetched' : null;

  List<Uint8List> load(String name) =>
      ivfFrames(File(p.join(dir!, name)).readAsBytesSync());

  /// Decodes [data], allowing only Vp9DecodeException.
  void feed(Vp9Decoder d, Uint8List data) {
    try {
      d.decode(data);
    } on Vp9DecodeException {
      // expected for corrupt data
    }
  }

  test('garbage and empty packets', skip: skip, () {
    final d = Vp9Decoder();
    expect(d.decode(Uint8List(0)), isEmpty);
    expect(() => d.decode(Uint8List.fromList([0xff, 0x00, 0x12])),
        throwsA(isA<Vp9DecodeException>()));
    expect(() => d.decode(Uint8List(100)), throwsA(isA<Vp9DecodeException>()));
    // An inter frame before any key frame.
    final frames = load('vp90-2-00-quantizer-10.ivf');
    expect(() => Vp9Decoder().decode(frames[1]),
        throwsA(isA<Vp9DecodeException>()));
  });

  for (final name in [
    'vp90-2-00-quantizer-10.ivf',
    'vp90-2-08-tile-4x4.ivf',
    'vp91-2-04-yuv444.ivf',
  ]) {
    test('truncated and bit-flipped packets: $name',
        skip: skip, timeout: const Timeout(Duration(minutes: 5)), () {
      final frames = load(name);
      final clean = Vp9Decoder().decode(frames[0]).single.toBytes();
      final rnd = Random(42);
      final d = Vp9Decoder();
      for (var i = 0; i < 6 && i < frames.length; i++) {
        final f = frames[i];
        for (final cut in [1, 2, 5, 10, f.length ~/ 3, f.length - 1]) {
          if (cut > 0 && cut < f.length) {
            feed(d, Uint8List.sublistView(f, 0, cut));
          }
        }
        for (var k = 0; k < 8; k++) {
          final g = Uint8List.fromList(f);
          final n = 1 + rnd.nextInt(8);
          for (var j = 0; j < n; j++) {
            final pos = rnd.nextInt(g.length);
            g[pos] ^= 1 << rnd.nextInt(8);
          }
          feed(d, g);
        }
        // Random bytes with a valid-looking frame header prefix.
        final junk = Uint8List(f.length);
        for (var j = 0; j < junk.length; j++) {
          junk[j] = rnd.nextInt(256);
        }
        junk.setRange(0, min(12, f.length), f);
        feed(d, junk);
      }
      // Recovery: the key frame decodes exactly as on a fresh decoder.
      final again = d.decode(frames[0]);
      expect(again.single.toBytes(), clean);
    });
  }
}
