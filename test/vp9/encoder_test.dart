@TestOn('vm')
library;

import 'dart:typed_data';

import 'package:media_codecs/src/vp9_dart/decoder.dart';
import 'package:media_codecs/src/vp9_dart/encoder.dart';
import 'package:test/test.dart';

import '../vp8/vpx_ref.dart' show vpxRefSkip;
import 'vp9_enc_ref.dart';
import 'vp9_ref.dart' show vp9VectorsDir;

void main() {
  group('Vp9EncoderConfig', () {
    test('rejects invalid configurations', () {
      for (final make in <Vp9EncoderConfig Function()>[
        () => Vp9EncoderConfig(width: 0, height: 10),
        () => Vp9EncoderConfig(width: 10, height: 16385),
        () => Vp9EncoderConfig(width: 16, height: 16, speed: 4),
        () => Vp9EncoderConfig(width: 16, height: 16, speed: 9),
        () => Vp9EncoderConfig(width: 16, height: 16, aqMode: 1),
        () => Vp9EncoderConfig(width: 16, height: 16, targetBitrateKbps: 0),
        () => Vp9EncoderConfig(width: 16, height: 16, timebaseDen: 0),
        () => Vp9EncoderConfig(
            width: 16, height: 16, minQuantizer: 40, maxQuantizer: 30),
        () => Vp9EncoderConfig(width: 16, height: 16, maxQuantizer: 64),
        () => Vp9EncoderConfig(width: 16, height: 16, log2TileColumns: 7),
        () => Vp9EncoderConfig(width: 16, height: 16, undershootPct: 101),
      ]) {
        expect(make, throwsArgumentError);
      }
    });

    test('rejects short planes and bad bitrates', () {
      final enc = Vp9Encoder(Vp9EncoderConfig(width: 16, height: 16));
      expect(() => enc.encode(Uint8List(16 * 15), Uint8List(64), Uint8List(64)),
          throwsArgumentError);
      expect(() => enc.setBitrate(0), throwsArgumentError);
    });
  });

  test('the decoder reproduces the encoder reconstruction', () {
    const w = 96, h = 72;
    final enc = Vp9Encoder(Vp9EncoderConfig(
        width: w, height: h, speed: 6, targetBitrateKbps: 200));
    final dec = Vp9Decoder();
    for (final f in syntheticSource(w, h, 12)) {
      final pkt = enc.encode(f.y, f.u, f.v);
      final out = dec.decode(pkt);
      expect(out, hasLength(1));
      expect(Uint8List.fromList([...out[0].y, ...out[0].u, ...out[0].v]),
          enc.debugRecon());
    }
  });

  group('byte-exact with libvpx', () {
    final skip = vpxRefSkip;
    final vectorSkip =
        skip ?? (vp9VectorsDir == null ? 'VP9 test vectors not fetched' : null);

    void expectSame(Vp9EncoderConfig cfg, List<SourceFrame> frames,
        {Set<int> forceKeyframes = const {},
        Map<int, int> bitrateChanges = const {}}) {
      expect(
          diffEncode(cfg, frames,
              forceKeyframes: forceKeyframes,
              bitrateChanges: bitrateChanges,
              checkDecoder: true),
          isNull);
    }

    for (final speed in [5, 6, 7, 8]) {
      for (final aq in [0, 3]) {
        test('speed $speed aq $aq CBR 352x288', () {
          expectSame(
              Vp9EncoderConfig(
                  width: 352,
                  height: 288,
                  speed: speed,
                  aqMode: aq,
                  targetBitrateKbps: 300),
              syntheticSource(352, 288, 20));
        }, skip: skip);
      }
      test('speed $speed VBR, forced key frames and bitrate changes', () {
        expectSame(
            Vp9EncoderConfig(
                width: 176,
                height: 144,
                speed: speed,
                rateControl: Vp9RateControl.vbr,
                targetBitrateKbps: 150,
                kfMaxDist: 12),
            syntheticSource(176, 144, 30),
            forceKeyframes: {7},
            bitrateChanges: {10: 40, 20: 1000});
      }, skip: skip);
    }

    for (final (w, h) in [(1, 1), (2, 2), (65, 33), (351, 287)]) {
      test('odd size ${w}x$h', () {
        expectSame(
            Vp9EncoderConfig(
                width: w, height: h, speed: 7, targetBitrateKbps: 100),
            syntheticSource(w, h, 10));
      }, skip: skip);
    }

    test('lossless', () {
      expectSame(
          Vp9EncoderConfig(
              width: 64,
              height: 48,
              speed: 6,
              minQuantizer: 0,
              maxQuantizer: 0),
          syntheticSource(64, 48, 6));
    }, skip: skip);

    test('tile columns 1280x720', () {
      expectSame(
          Vp9EncoderConfig(
              width: 1280,
              height: 720,
              speed: 8,
              log2TileColumns: 2,
              targetBitrateKbps: 1500),
          syntheticSource(1280, 720, 3));
    }, skip: skip);

    for (final speed in [5, 8]) {
      test('speed $speed real content 352x288', () {
        expectSame(
            Vp9EncoderConfig(
                width: 352, height: 288, speed: speed, targetBitrateKbps: 400),
            vectorSource('vp90-2-09-aq2.ivf', 352, 288, 20));
      }, skip: vectorSkip);
    }

    test('scene cuts', () {
      expectSame(
          Vp9EncoderConfig(
              width: 352, height: 288, speed: 6, targetBitrateKbps: 120),
          [
            ...vectorSource('vp90-2-09-aq2.ivf', 352, 288, 8),
            ...syntheticSource(352, 288, 8),
            ...vectorSource('vp90-2-22-svc_1280x720_1.ivf', 352, 288, 8),
          ]);
    }, skip: vectorSkip);
  });
}
