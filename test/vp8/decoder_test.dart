@TestOn('vm')
library;

import 'dart:math';
import 'dart:typed_data';

import 'package:media_codecs/src/vp8_dart/decoder.dart';
import 'package:test/test.dart';

import 'vpx_ref.dart';

/// Streams from libvpx's encoder under many settings: the pure-Dart decoder
/// must output exactly libvpx's decoder's pixels for every frame. (Hidden\n/// alt-ref frames, which one-pass libvpx doesn't make, are covered by the\n/// official vectors in conformance_test.dart.)
void main() {
  group('VP8 decoder matches libvpx', skip: vpxRefSkip, () {
    final configs = <(String, RefEncoder Function())>[
      ('176x144 VBR 300k',
          () => RefEncoder(width: 176, height: 144, kbps: 300)),
      ('odd 33x17, CBR 60k',
          () => RefEncoder(width: 33, height: 17, kbps: 60, rcMode: 1)),
      ('odd 97x61, high quality q0-10',
          () => RefEncoder(width: 97, height: 61, kbps: 4000, minQ: 0, maxQ: 10)),
      ('320x240 starved 40k, q to 63',
          () => RefEncoder(width: 320, height: 240, kbps: 40, maxQ: 63)),
      ('352x288 8 token partitions, sharpness 7',
          () => RefEncoder(
              width: 352, height: 288, kbps: 800, partitions: 3, sharpness: 7)),
      ('208x120 error resilient, kf every 10',
          () => RefEncoder(
              width: 208, height: 120, kbps: 250, errorResilient: true,
              kfMax: 10)),
      ('240x160 noise sensitivity 4 (denoiser)',
          () => RefEncoder(
              width: 240, height: 160, kbps: 350, noiseSensitivity: 4)),
      ('192x108 good quality, cpu 0, lag 16',
          () => RefEncoder(
              width: 192, height: 108, kbps: 400, cpuUsed: 0, lag: 16,
              realtime: false)),
      ('160x96 CQ, 2 partitions, sharpness 3',
          () => RefEncoder(
              width: 160, height: 96, kbps: 600, rcMode: 2, minQ: 20,
              maxQ: 40, partitions: 1, sharpness: 3)),
      ('1x1 and tiny', () => RefEncoder(width: 1, height: 1, kbps: 50)),
      ('640x360 realtime cpu 8',
          () => RefEncoder(width: 640, height: 360, kbps: 900, cpuUsed: 8)),
    ];

    for (final (name, make) in configs) {
      test(name, () {
        final enc = make();
        final video = TestVideo(enc.width, enc.height, seed: name.length);
        final dDec = Vp8Decoder();
        final cDec = RefDecoder();
        var frames = 0;
        void check(Uint8List pkt) {
          final c = cDec.decode(pkt);
          final d = dDec.decodeBytes(pkt);
          expect(d.isShown, c != null, reason: 'shown, frame $frames');
          if (c != null) {
            final di = I420.fromDecoded(d);
            expect(di.width, c.width);
            expect(di.height, c.height);
            expect(di.data, c.data,
                reason: 'frame $frames first diff ${di.firstDiff(c)}');
          }
          frames++;
        }

        try {
          for (var i = 0; i < 60; i++) {
            for (final pkt in enc.encode(video.next(), forceKey: i == 37)) {
              check(pkt);
            }
          }
          for (var k = 0; k < 40; k++) {
            final pkts = enc.encode(null);
            if (pkts.isEmpty) break;
            pkts.forEach(check);
          }
          expect(frames, greaterThanOrEqualTo(60));
        } finally {
          enc.close();
          cDec.close();
        }
      });
    }

    test('corrupted streams: the Dart decoder fails cleanly', () {
      final enc = RefEncoder(width: 176, height: 144, kbps: 400, partitions: 2);
      final video = TestVideo(176, 144, seed: 9);
      final pkts = [for (var i = 0; i < 40; i++) ...enc.encode(video.next())];
      enc.close();
      final r = Random(5);
      for (var trial = 0; trial < 200; trial++) {
        final dec = Vp8Decoder();
        for (var i = 0; i < pkts.length; i++) {
          var pkt = Uint8List.fromList(pkts[i]);
          if (r.nextInt(4) == 0) {
            switch (r.nextInt(3)) {
              case 0:
                for (var k = 0; k < 1 + r.nextInt(8); k++) {
                  pkt[r.nextInt(pkt.length)] = r.nextInt(256);
                }
              case 1:
                pkt = Uint8List.sublistView(pkt, 0, r.nextInt(pkt.length));
              default:
                pkt = Uint8List.fromList([...pkt, ...List.filled(9, 0xff)]);
            }
          }
          try {
            dec.decodeBytes(pkt);
          } on FormatException {
            // rejected: fine
          } on StateError {
            // e.g. an inter frame with no keyframe yet: fine
          } on ArgumentError {
            // invalid header values: fine
          }
        }
      }
    });
  });
}
