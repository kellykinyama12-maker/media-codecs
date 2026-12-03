library;

import 'dart:typed_data';

import 'package:media_codecs/media_codecs.dart';
import 'package:test/test.dart';

/// RED redundant audio (RFC 2198) framing — pure Dart.
void main() {
  Uint8List bytes(List<int> xs) => Uint8List.fromList(xs);

  test('round-trips a primary plus two redundant blocks', () {
    final blocks = [
      RedBlock(payloadType: 0, timestampOffset: 320, data: bytes([1, 2, 3])),
      RedBlock(payloadType: 0, timestampOffset: 160, data: bytes([4, 5])),
      RedBlock(payloadType: 9, data: bytes([6, 7, 8, 9])), // primary
    ];
    final packet = RedEncoder().encode(blocks);
    final out = RedDecoder().decode(packet);

    expect(out.length, 3);
    expect(out[0].payloadType, 0);
    expect(out[0].timestampOffset, 320);
    expect(out[0].data, [1, 2, 3]);
    expect(out[1].timestampOffset, 160);
    expect(out[1].data, [4, 5]);
    expect(out[2].payloadType, 9);
    expect(out[2].timestampOffset, 0);
    expect(out[2].data, [6, 7, 8, 9]);
  });

  test('primary-only packet is a single header byte plus data', () {
    final packet =
        RedEncoder().encode([RedBlock(payloadType: 8, data: bytes([42]))]);
    expect(packet, [8, 42]); // F=0|PT=8, then payload
    final out = RedDecoder().decode(packet);
    expect(out.single.payloadType, 8);
    expect(out.single.data, [42]);
  });

  test('rejects out-of-range fields', () {
    final enc = RedEncoder();
    expect(
        () => enc.encode([
              RedBlock(payloadType: 200, data: bytes([0])),
            ]),
        throwsArgumentError);
    expect(
        () => enc.encode([
              RedBlock(payloadType: 0, timestampOffset: 99999, data: bytes([0])),
              RedBlock(payloadType: 0, data: bytes([1])),
            ]),
        throwsArgumentError);
  });

  test('throws on truncated packet', () {
    // F=1 header claims a 4-byte block but no data follows.
    expect(() => RedDecoder().decode(bytes([0x80, 0, 1, 4, 0x08])),
        throwsFormatException);
  });
}
