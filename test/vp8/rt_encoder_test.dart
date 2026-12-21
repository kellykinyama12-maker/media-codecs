@TestOn('vm')
library;

import 'dart:typed_data';

import 'package:media_codecs/media_codecs.dart' show Vp8EncoderDart;
import 'package:media_codecs/src/vp8_dart/encoder.dart';
import 'package:media_codecs/src/vp8_dart/temporal_layers.dart';
import 'package:test/test.dart';

import '../vp9/vp9_ref.dart' show vp9VectorsDir;
import 'vp8_enc_ref.dart';
import 'vpx_ref.dart' show vpxRefSkip, vectorsDir;

Vp8EncoderConfig _cfg(int w, int h,
    {int cpu = -6,
    int kbps = 300,
    int layers = 1,
    int parts = 0,
    int? er,
    int drop = 0,
    int kf = 3000,
    Vp8RateControl rc = Vp8RateControl.cbr,
    int profile = 0,
    int screen = 0,
    int maxIntra = 0,
    int staticThreshold = 1}) {
  final tl = Vp8TemporalLayers(layers);
  return Vp8EncoderConfig(
    width: w,
    height: h,
    cpuUsed: cpu,
    targetBitrateKbps: kbps,
    rateControl: rc,
    kfMaxDist: kf,
    tokenPartitions: parts,
    errorResilient: er ?? (layers > 1 ? 1 : 0),
    dropFrameThreshold: drop,
    profile: profile,
    screenContentMode: screen,
    maxIntraBitratePct: maxIntra,
    staticThreshold: staticThreshold,
    tsNumberLayers: layers,
    tsTargetBitrate: layers > 1 ? tl.layerBitrates(kbps) : null,
    tsRateDecimator: layers > 1 ? tl.rateDecimators : null,
    tsPeriodicity: layers > 1 ? tl.periodicity : 0,
    tsLayerId: layers > 1 ? tl.layerIds : null,
  );
}

void main() {
  group('Vp8EncoderConfig', () {
    test('rejects invalid configurations', () {
      for (final make in <Vp8EncoderConfig Function()>[
        () => Vp8EncoderConfig(width: 0, height: 10),
        () => Vp8EncoderConfig(width: 10, height: 16384),
        () => Vp8EncoderConfig(width: 16, height: 16, cpuUsed: 17),
        () => Vp8EncoderConfig(width: 16, height: 16, cpuUsed: -2),
        () => Vp8EncoderConfig(width: 16, height: 16, profile: 4),
        () => Vp8EncoderConfig(width: 16, height: 16, targetBitrateKbps: 0),
        () => Vp8EncoderConfig(width: 16, height: 16, timebaseDen: 0),
        () => Vp8EncoderConfig(
            width: 16, height: 16, minQuantizer: 40, maxQuantizer: 30),
        () => Vp8EncoderConfig(width: 16, height: 16, maxQuantizer: 64),
        () => Vp8EncoderConfig(width: 16, height: 16, tokenPartitions: 4),
        () => Vp8EncoderConfig(width: 16, height: 16, noiseSensitivity: 1),
        () => Vp8EncoderConfig(width: 16, height: 16, tsNumberLayers: 6),
        () => Vp8EncoderConfig(
            width: 16,
            height: 16,
            tsNumberLayers: 2,
            tsPeriodicity: 2,
            tsTargetBitrate: [200, 100],
            tsRateDecimator: [2, 1],
            tsLayerId: [0, 1]),
      ]) {
        expect(make, throwsArgumentError);
      }
    });

    test('rejects short planes and bad layer ids', () {
      final enc = Vp8Encoder(Vp8EncoderConfig(width: 16, height: 16));
      expect(() => enc.encode(Uint8List(16 * 15), Uint8List(64), Uint8List(64)),
          throwsArgumentError);
      expect(
          () => enc.encode(Uint8List(256), Uint8List(64), Uint8List(64),
              temporalLayerId: 1),
          throwsArgumentError);
    });
  });

  test('WebRTC temporal patterns', () {
    final tl = Vp8TemporalLayers(3);
    expect(tl.layerIds, [0, 2, 1, 2]);
    expect(tl.rateDecimators, [4, 2, 1]);
    expect(tl.layerBitrates(1000), [400, 600, 1000]);
    final frames = <Vp8LayerFrame>[];
    for (var i = 0; i < 9; i++) {
      frames.add(tl.next());
      tl.onEncoded(dropped: false, keyframe: i == 0);
    }
    expect([for (final f in frames) f.layerId], [0, 2, 1, 2, 0, 2, 1, 2, 0]);
    const noRefGf = Vp8EncodeFlags.noRefGolden;
    const noUpd = Vp8EncodeFlags.noUpdateLast |
        Vp8EncodeFlags.noUpdateGolden |
        Vp8EncodeFlags.noUpdateAltref;
    expect(frames[0].flags, Vp8EncodeFlags.forceKeyframe);
    // TL2 before TL1 has refreshed golden references only last.
    expect(
        frames[1].flags,
        noRefGf |
            Vp8EncodeFlags.noRefAltref |
            noUpd |
            Vp8EncodeFlags.noUpdateEntropy);
    expect(
        frames[2].flags,
        noRefGf |
            Vp8EncodeFlags.noRefAltref |
            Vp8EncodeFlags.noUpdateLast |
            Vp8EncodeFlags.noUpdateAltref);
    expect(frames[3].flags,
        Vp8EncodeFlags.noRefAltref | noUpd | Vp8EncodeFlags.noUpdateEntropy);
    // A key frame restarts the pattern; a dropped TL1 frame leaves golden
    // stale, so the following TL2 frame does not reference it.
    final t2 = Vp8TemporalLayers(3);
    t2.next(keyframe: true);
    t2.onEncoded(dropped: false, keyframe: true);
    t2.next();
    t2.onEncoded(dropped: false, keyframe: false);
    t2.next(keyframe: true);
    t2.onEncoded(dropped: false, keyframe: true);
    expect(t2.next().layerId, 2);
    t2.onEncoded(dropped: false, keyframe: false);
    expect(t2.next().layerId, 1);
    t2.onEncoded(dropped: true, keyframe: false);
    expect(t2.next().flags & noRefGf, 0);
    expect(Vp8TemporalLayers(1).next().flags, Vp8EncodeFlags.forceKeyframe);
  });

  group('byte-exact with libvpx', () {
    final skip = vpxRefSkip;
    final vp9Skip =
        skip ?? (vp9VectorsDir == null ? 'VP9 test vectors not fetched' : null);
    final vp8Skip =
        skip ?? (vectorsDir == null ? 'VP8 test vectors not fetched' : null);

    void expectSame(Vp8EncoderConfig cfg, List<SourceFrame> frames,
        {Set<int> forceKeyframes = const {},
        Map<int, int> bitrateChanges = const {},
        bool webrtcLayers = true,
        bool checkDecoder = true}) {
      expect(
          diffEncode(cfg, frames,
              forceKeyframes: forceKeyframes,
              bitrateChanges: bitrateChanges,
              webrtcLayers: webrtcLayers,
              duration: 3000,
              checkDecoder: checkDecoder),
          isNull);
    }

    for (final cpu in [-4, -5, -6, -8, -10, -12, -16]) {
      test('cpu_used $cpu 176x144', () {
        expectSame(
            _cfg(176, 144, cpu: cpu, kbps: 200), syntheticSource(176, 144, 30));
      }, skip: skip);
    }

    for (final cpu in [-6, -12]) {
      test('cpu_used $cpu real content 352x288', () {
        expectSame(_cfg(352, 288, cpu: cpu, kbps: 400),
            vectorSource('vp90-2-09-aq2.ivf', 352, 288, 60));
      }, skip: vp9Skip);
    }

    test('VP8 test vector content', () {
      expectSame(_cfg(176, 144, cpu: -8, kbps: 150),
          vp8VectorSource('vp80-00-comprehensive-007.ivf', 176, 144, 29));
    }, skip: vp8Skip);

    for (final cpu in [-6, -8, -12]) {
      test('cpu_used  without WebRTC frame flags', () {
        expectSame(_cfg(352, 288, cpu: cpu, kbps: 500),
            vectorSource('vp90-2-09-aq2.ivf', 352, 288, 90),
            webrtcLayers: false);
      }, skip: vp9Skip);
    }

    test('4 temporal layers', () {
      expectSame(_cfg(176, 144, kbps: 300, layers: 4, drop: 30),
          syntheticSource(176, 144, 40),
          forceKeyframes: {21});
    }, skip: skip);

    for (final layers in [2, 3]) {
      for (final cpu in [-6, -10]) {
        test('$layers temporal layers cpu_used $cpu', () {
          expectSame(_cfg(352, 288, cpu: cpu, kbps: 300, layers: layers),
              syntheticSource(352, 288, 48));
        }, skip: skip);
      }
      test('$layers temporal layers: drops, key frames, bitrate changes', () {
        expectSame(_cfg(176, 144, cpu: -8, kbps: 100, layers: layers, drop: 30),
            syntheticSource(176, 144, 60),
            forceKeyframes: {13}, bitrateChanges: {20: 40, 40: 400});
      }, skip: skip);
    }

    for (final parts in [1, 2, 3]) {
      test('$parts token partitions', () {
        expectSame(_cfg(176, 144, parts: parts), syntheticSource(176, 144, 20));
      }, skip: skip);
    }

    for (final er in [1, 2, 3]) {
      test('error resilient $er', () {
        expectSame(_cfg(176, 144, er: er), syntheticSource(176, 144, 20));
      }, skip: skip);
    }

    test('frame dropping', () {
      expectSame(_cfg(352, 288, kbps: 150, drop: 30),
          vectorSource('vp90-2-09-aq2.ivf', 352, 288, 60));
    }, skip: vp9Skip);

    for (final (w, h) in [(1, 1), (2, 2), (33, 17), (351, 287)]) {
      test('odd size ${w}x$h', () {
        expectSame(_cfg(w, h, kbps: 100), syntheticSource(w, h, 12));
      }, skip: skip);
    }

    test('key frame interval, forced key frames and bitrate changes', () {
      expectSame(
          _cfg(176, 144, kf: 10, kbps: 300), syntheticSource(176, 144, 40),
          forceKeyframes: {5, 17}, bitrateChanges: {12: 50, 25: 1000});
    }, skip: skip);

    test('VBR', () {
      expectSame(_cfg(176, 144, rc: Vp8RateControl.vbr),
          syntheticSource(176, 144, 30));
    }, skip: skip);

    for (final profile in [1, 2, 3]) {
      test('profile $profile', () {
        expectSame(
            _cfg(176, 144, profile: profile), syntheticSource(176, 144, 15));
      }, skip: skip);
    }

    for (final screen in [1, 2]) {
      test('screen content mode $screen', () {
        expectSame(_cfg(176, 144, screen: screen, drop: 30, maxIntra: 300),
            syntheticSource(176, 144, 30));
      }, skip: skip);
    }

    for (final layers in [1, 3]) {
      test(
          'Vp8EncoderDart ($layers layers) matches libvpx set up as WebRTC '
          'does', () {
        const w = 176, h = 144, fps = 30;
        final frames = syntheticSource(w, h, 40);
        final enc = Vp8EncoderDart(
            width: w,
            height: h,
            fps: fps,
            bitrate: 250000,
            temporalLayers: layers,
            dropFrameThreshold: 30);
        final tl = Vp8TemporalLayers(layers);
        Vp8EncoderConfig cfg(int kbps, [List<int>? layerKbps]) =>
            Vp8EncoderConfig(
              width: w,
              height: h,
              timebaseDen: fps,
              targetBitrateKbps: kbps,
              errorResilient: layers > 1 ? 1 : 0,
              dropFrameThreshold: 30,
              maxIntraBitratePct: 900,
              tsNumberLayers: layers,
              tsTargetBitrate:
                  layers > 1 ? layerKbps ?? tl.layerBitrates(kbps) : null,
              tsRateDecimator: layers > 1 ? tl.rateDecimators : null,
              tsPeriodicity: layers > 1 ? tl.periodicity : 0,
              tsLayerId: layers > 1 ? tl.layerIds : null,
            );
        final ref = RefVp8Encoder(cfg(250));
        addTearDown(ref.close);
        for (var i = 0; i < frames.length; i++) {
          final f = frames[i];
          if (i == 15) {
            enc.setBitrate(120000);
            ref.setConfig(cfg(120));
          }
          if (i == 30 && layers == 3) {
            enc.setBitrate(0, layerBitrates: [100000, 60000, 140000]);
            ref.setConfig(cfg(300, [100, 160, 300]));
          }
          final key = i == 22;
          final lf = tl.next(keyframe: key);
          final a = ref.encode(f.y, f.u, f.v,
              pts: i, flags: lf.flags, layerId: layers > 1 ? lf.layerId : -1);
          final i420 = Uint8List.fromList([...f.y, ...f.u, ...f.v]);
          final b = enc.encode(i420, forceKeyframe: key);
          final isKey = a.isNotEmpty && a[0] & 1 == 0;
          tl.onEncoded(dropped: a.isEmpty, keyframe: isKey);
          expect(b.data, a, reason: 'frame $i');
          expect(b.keyframe, isKey);
          expect(b.temporalLayerId, isKey ? 0 : lf.layerId);
        }
      }, skip: skip);
    }
    test('640x480 and 1280x720', () {
      expectSame(_cfg(640, 480, kbps: 800, cpu: -8),
          vectorSource('vp90-2-22-svc_1280x720_1.ivf', 640, 480, 10));
      expectSame(_cfg(1280, 720, kbps: 1500, cpu: -12),
          vectorSource('vp90-2-22-svc_1280x720_1.ivf', 1280, 720, 6));
    }, skip: vp9Skip);
  });
}
