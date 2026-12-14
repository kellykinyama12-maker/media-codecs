@TestOn('vm')
library;

import 'dart:typed_data';

import 'package:media_codecs/media_codecs.dart';
import 'package:test/test.dart';

/// Pure-Dart OpusDecoder: no native library needed. Packets were produced by
/// libopus 1.5.2 (220 Hz + 1760 Hz tone, mono, 20 ms); each comes with the
/// encoder's final range, which a correct decoder reproduces exactly.
const _packets = [
  // (mode, encoder final range, packet)
  (
    'SILK',
    596922588,
    '48a00503420e6ca47d3f943cf5a9ead8fb588751c7ec4f73cbf0f3e646745d2548900ec0'
        '967a16c9e0',
  ),
  (
    'hybrid',
    29664768,
    '78e744d19232981b3e513bfcbd8b44d1cacb4c0c08b95e80bf4bdaf8d54cf5e4c9782731'
        '3c18784d8ca3f5328205dbb7361be43f2dd23fcebcb1ab1495e26b0e1b5f6565997c',
  ),
  (
    'CELT',
    45586944,
    'f86b5c3634fc0597e622e9612da30d6d693c4ea129c7f6a4ce7ed44bbed8fec4de51ad6f'
        '35ecd01d6476a1623005a6718c5a51edefc1bf185c1f109e6f6c57b3473fac7c64be09'
        '6b2f80b1b58a05c98d020106baaa4129b72705279a765da946242b155aa495550eea90'
        'cfc66591be5e5db744b0d212abed1bdf17a90d9b8cfeecbe79dbce2f4a75fbbcb760f9'
        'e0231f86bfadee6b4c015fd0a7937b22c45f1cabe07242bdbd23e0',
  ),
];

Uint8List _hex(String s) => Uint8List.fromList([
  for (var i = 0; i < s.length; i += 2)
    int.parse(s.substring(i, i + 2), radix: 16),
]);

void main() {
  for (final (mode, range, hex) in _packets) {
    test('decodes a libopus $mode packet bit-exactly (final range)', () {
      final dec = OpusDecoder(sampleRate: 48000, channels: 1);
      addTearDown(dec.close);
      final pcm = dec.decode(_hex(hex));
      expect(pcm.length, 960);
      expect(dec.finalRange, range);
      expect(dec.lastPacketDuration, 960);
    });
  }

  test('decodes at lower rates and in stereo', () {
    for (final rate in [8000, 12000, 16000, 24000]) {
      final dec = OpusDecoder(sampleRate: rate, channels: 2);
      final pcm = dec.decode(_hex(_packets[2].$3));
      expect(pcm.length, 2 * rate ~/ 50);
      expect(dec.finalRange, _packets[2].$2);
    }
  });

  test('conceals loss and recovers FEC', () {
    final dec = OpusDecoder(sampleRate: 48000, channels: 1);
    addTearDown(dec.close);
    final silk = _hex(_packets[0].$3);
    dec.decode(silk);
    expect(dec.decodeLost().length, 960);
    // Without LBRR data in the next packet, FEC falls back to concealment.
    expect(OpusDecoder.packetHasFec(silk), isFalse);
    expect(dec.decodeFec(silk).length, 960);
    expect(dec.decode(silk).length, 960);
  });

  test('rejects invalid packets and use after close', () {
    final dec = OpusDecoder();
    // Code 1 (two CBR frames) needs an even payload length.
    expect(
      () => dec.decode(Uint8List.fromList([0x01, 1, 2, 3])),
      throwsStateError,
    );
    dec.close();
    expect(() => dec.decode(_hex(_packets[0].$3)), throwsStateError);
  });
}
