import 'dart:math';
import 'dart:typed_data';

import 'package:media_codecs/src/vp8_dart/enc_dsp.dart';
import 'package:media_codecs/src/vp9_dart/bit_reader.dart';
import 'package:test/test.dart';

// The VP8 encoder's Vp8BoolEncoder is bit-exact with libvpx's bool writer,
// which VP9 uses unchanged (vpx_dsp/bitwriter); VP9 partitions start with
// a 0 marker bit (vpx_start_encode).
void main() {
  test('BoolReader decodes what libvpx\'s bool writer encodes', () {
    final r = Random(9);
    for (var trial = 0; trial < 200; trial++) {
      final n = r.nextInt(3000);
      final probs = [for (var i = 0; i < n; i++) 1 + r.nextInt(255)];
      // Skewed bits, so long runs of likely symbols occur.
      final bits = [
        for (var i = 0; i < n; i++) r.nextInt(256) >= probs[i] ? 1 : 0
      ];
      final enc = Vp8BoolEncoder()
        ..start()
        ..encodeBool(0, 128);
      for (var i = 0; i < n; i++) {
        enc.encodeBool(bits[i], probs[i]);
      }
      enc.stop();
      final bytes = enc.bytes;
      // Embed in a larger buffer to check the start/end offsets.
      final buf = Uint8List(bytes.length + 20)..setAll(7, bytes);
      final dec = BoolReader(buf, 7, 7 + bytes.length);
      expect(dec.markerOk, isTrue);
      for (var i = 0; i < n; i++) {
        expect(dec.read(probs[i]), bits[i], reason: 'trial $trial bit $i');
      }
      expect(dec.hasError, isFalse);
      expect(dec.findEnd(), lessThanOrEqualTo(7 + bytes.length));
    }
  });

  test('literals, trees, and the end-of-data error', () {
    // Tree with 3 symbols: 0 -> "0", 1 -> "10", 2 -> "11".
    const tree = [0, 2, -1, -2];
    final enc = Vp8BoolEncoder()
      ..start()
      ..encodeBool(0, 128)
      ..encodeValue(0x2a5, 10)
      ..encodeBool(1, 40)
      ..encodeBool(1, 200)
      ..encodeBool(0, 40);
    enc.stop();
    final bytes = enc.bytes;
    final dec = BoolReader(bytes, 0, bytes.length);
    expect(dec.readLiteral(10), 0x2a5);
    expect(dec.readTree(tree, const [40, 200]), 2);
    expect(dec.readTree(tree, const [40, 200]), 0);
    // Keep reading well past the end of the data.
    for (var i = 0; i < 200; i++) {
      dec.read(128);
    }
    expect(dec.hasError, isTrue);
  });

  test('BitReader reads MSB first and flags reads past the end', () {
    final b = BitReader(Uint8List.fromList([0, 0xb6, 0x80, 0]), 1, 3);
    expect(b.readLiteral(3), 5);
    expect(b.readSignedLiteral(3), -5);
    expect(b.bytesRead, 1);
    // Bit 7 of 0xb6, the 8 bits of 0x80, then one bit past the end.
    expect(b.readLiteral(10), 0x100);
    expect(b.error, isTrue);
  });
}
