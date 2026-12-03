library;

import 'dart:typed_data';

import 'package:media_codecs/media_codecs.dart';
import 'package:test/test.dart';

/// Pure-Dart PCM codecs — no native library required.
void main() {
  group('linear PCM (L16)', () {
    test('round-trips samples losslessly (little-endian)', () {
      final pcm = Int16List.fromList([0, 1, -1, 32767, -32768, 1234, -4321]);
      final bytes = PcmEncoder().encode(pcm);
      expect(bytes.length, pcm.length * 2);
      final out = PcmDecoder().decode(bytes);
      expect(out, pcm);
    });

    test('honors byte order', () {
      final pcm = Int16List.fromList([0x0102]);
      final le = PcmEncoder().encode(pcm);
      final be = PcmEncoder(endian: Endian.big).encode(pcm);
      expect(le, [0x02, 0x01]);
      expect(be, [0x01, 0x02]);
      expect(PcmDecoder(endian: Endian.big).decode(be), pcm);
    });

    test('rejects odd-length byte input', () {
      expect(() => PcmDecoder().decode(Uint8List(3)), throwsArgumentError);
    });
  });

  group('G.711', () {
    Int16List tone(int n) {
      final pcm = Int16List(n);
      for (var i = 0; i < n; i++) {
        pcm[i] = ((i % 32) - 16) * 1500;
      }
      return pcm;
    }

    void roundTrip(G711Law law) {
      final pcm = tone(256);
      final enc = G711Encoder(law: law);
      final dec = G711Decoder(law: law);
      final encoded = enc.encode(pcm);
      expect(encoded.length, pcm.length); // 2:1 (16-bit -> 8-bit)

      final out = dec.decode(encoded);
      expect(out.length, pcm.length);

      // Companding is lossy but close; check RMS error stays small.
      var err = 0.0, ref = 0.0;
      for (var i = 0; i < pcm.length; i++) {
        final d = (out[i] - pcm[i]).toDouble();
        err += d * d;
        ref += pcm[i].toDouble() * pcm[i];
      }
      final ratio = err / ref;
      expect(ratio, lessThan(0.01),
          reason: '${law.name} relative error too high: $ratio');
    }

    test('mu-law round-trips with low error', () => roundTrip(G711Law.uLaw));
    test('a-law round-trips with low error', () => roundTrip(G711Law.aLaw));

    test('all byte values decode within 16-bit range', () {
      final data = Uint8List.fromList(List.generate(256, (i) => i));
      for (final law in G711Law.values) {
        final out = G711Decoder(law: law).decode(data);
        for (final s in out) {
          expect(s, inInclusiveRange(-32768, 32767));
        }
      }
    });
  });
}
