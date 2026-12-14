@TestOn('vm')
library;

import 'dart:io';
import 'dart:typed_data';

import 'package:media_codecs/src/opus_dart/opus_decoder.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

/// Official Opus conformance (RFC 6716 / RFC 8251 test vectors), decoded the
/// way libopus's opus_demo does and judged by libopus's opus_compare.
/// Fetch the vectors with tool/opus_ref/fetch_testvectors.ps1.
void main() {
  final refDir = p.join(Directory.current.path, '.opus-ref');
  final vecDir = p.join(refDir, 'testvectors', 'opus_newvectors');
  final compare = p.join(refDir, 'opus_compare.exe');
  final skip =
      File(p.join(vecDir, 'testvector01.bit')).existsSync() &&
          File(compare).existsSync()
      ? null
      : 'test vectors not fetched (tool/opus_ref/fetch_testvectors.ps1)';

  group('RFC 8251 conformance', skip: skip, () {
    final outDir = Directory(p.join(refDir, 'out'))..createSync();
    for (final rate in [48000, 8000, 16000]) {
      for (final channels in [1, 2]) {
        for (var n = 1; n <= 12; n++) {
          final name = 'testvector${n.toString().padLeft(2, '0')}';
          test('$name ${channels == 2 ? 'stereo' : 'mono'} $rate Hz', () {
            final out = p.join(outDir.path, '$name-$channels-$rate.pcm');
            _decodeVector(p.join(vecDir, '$name.bit'), out, rate, channels);
            final results = [
              for (final ref in ['$name.dec', '${name}m.dec'])
                Process.runSync(compare, [
                  if (channels == 2) '-s',
                  '-r',
                  '$rate',
                  p.join(vecDir, ref),
                  out,
                ]),
            ];
            expect(
              results.any((r) => r.exitCode == 0),
              isTrue,
              reason: results.map((r) => r.stderr).join('\n'),
            );
          });
        }
      }
    }
  });
}

int _be32(Uint8List b, int o) =>
    (b[o] << 24) | (b[o + 1] << 16) | (b[o + 2] << 8) | b[o + 3];

/// Mirrors opus_demo's decode-only loop (`opus_demo -d <rate> <ch>`),
/// including FEC recovery after losses and the final-range check.
void _decodeVector(String bitPath, String outPath, int rate, int channels) {
  final bits = File(bitPath).readAsBytesSync();
  final dec = OpusDecoderState(rate, channels);
  const maxFrameSize = 48000 * 2;
  final out = Int16List(maxFrameSize * channels);
  final sink = BytesBuilder(copy: false);
  var pos = 0;
  var lostCount = 0;
  var lostPrev = true;
  var count = 0;
  while (pos + 8 <= bits.length) {
    final len = _be32(bits, pos);
    final encFinalRange = _be32(bits, pos + 4);
    pos += 8;
    final data = Uint8List.sublistView(bits, pos, pos + len);
    pos += len;
    final lost = len == 0;
    if (lost) lostCount++;
    final runDecoder = lost ? 0 : 1 + lostCount;
    for (var fr = 0; fr < runDecoder; fr++) {
      int n;
      if (fr == lostCount - 1 && opusPacketHasLbrr(data, len) > 0) {
        n = dec.decode(
          data,
          0,
          len,
          out,
          0,
          dec.lastPacketDuration,
          decodeFec: true,
        );
      } else if (fr < lostCount) {
        n = dec.decode(null, 0, 0, out, 0, dec.lastPacketDuration);
      } else {
        n = dec.decode(data, 0, len, out, 0, maxFrameSize);
      }
      expect(n, greaterThan(0), reason: 'decode error $n at packet $count');
      final bytes = Uint8List(n * channels * 2);
      final bd = ByteData.sublistView(bytes);
      for (var i = 0; i < n * channels; i++) {
        bd.setInt16(2 * i, out[i], Endian.little);
      }
      sink.add(bytes);
    }
    if (encFinalRange != 0 && !lost && !lostPrev) {
      expect(
        dec.finalRange,
        encFinalRange,
        reason: 'range coder mismatch at packet $count',
      );
    }
    lostPrev = lost;
    if (!lost) lostCount = 0;
    count++;
  }
  File(outPath).writeAsBytesSync(sink.takeBytes());
}
