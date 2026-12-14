@TestOn('vm')
library;

import 'dart:typed_data';

import 'package:media_codecs/src/vp8_dart/decoder.dart';
import 'package:media_codecs/src/vp8_dart/encoder/parallel_motion.dart';
import 'package:media_codecs/src/vp8_dart/encoder/precoded_mbs.dart';
import 'package:media_codecs/src/vp8_dart/encoder/rate_control.dart';
import 'package:media_codecs/src/vp8_dart/encoder/temporal_denoiser.dart';
import 'package:media_codecs/src/vp8_dart/encoder/vp8_encoder.dart';
import 'package:test/test.dart';

import 'vpx_ref.dart';

/// The pure-Dart encoder under many settings. For every frame: libvpx must
/// accept it, and libvpx's decoded picture, the encoder's own reconstruction
/// and the pure-Dart decoder's output must be identical (any encoder/decoder
/// drift shows up here).
void main() {
  group('VP8 encoder output is valid and drift-free in libvpx',
      skip: vpxRefSkip, () {
    final configs = <(String, Vp8Encoder Function())>[
      ('defaults 176x144', () => Vp8Encoder(width: 176, height: 144)),
      ('q0 (finest quantiser)',
          () => Vp8Encoder(width: 64, height: 48, qi: 0)),
      ('q127 (coarsest)', () => Vp8Encoder(width: 128, height: 96, qi: 127)),
      ('CBR 200 kbit/s with drops',
          () => Vp8Encoder(
              width: 320,
              height: 240,
              rateController:
                  CbrRateController(targetBitrateBps: 200000, framerate: 30))),
      ('model CBR 300 kbit/s, skip, auto loop filter',
          () => Vp8Encoder(
              width: 320,
              height: 240,
              mbNoCoeffSkip: true,
              autoLoopFilter: true,
              rateController: ModelCbrRateController(
                  targetBitrateBps: 300000, framerate: 30, pixels: 320 * 240))),
      ('step search, fast sub-pel (Vp8EncoderDart speed 1)',
          () => Vp8Encoder(
              width: 320,
              height: 240,
              useDiamondMotionSearch: true,
              fastSubPelSearch: true)),
      ('8 token partitions, auto loop filter, sharpness 5',
          () => Vp8Encoder(
              width: 352,
              height: 288,
              log2NumTokenPartitions: 3,
              autoLoopFilter: true,
              sharpness: 5)),
      ('simple loop filter level 40',
          () => Vp8Encoder(
              width: 160, height: 112, filterType: 0, filterLevel: 40)),
      ('skip flags, golden and alt-ref refresh and search',
          () => Vp8Encoder(
              width: 192,
              height: 128,
              mbNoCoeffSkip: true,
              goldenRefreshPeriod: 8,
              tryGoldenZeroMv: true,
              tryGoldenNewMv: true,
              altrefRefreshPeriod: 12,
              tryAltrefZeroMv: true,
              tryAltrefNewMv: true)),
      ('denoiser, cyclic refresh, static MBs',
          () => Vp8Encoder(
              width: 208,
              height: 144,
              denoiser: TemporalDenoiser(),
              cyclicRefreshPercent: 10,
              staticMbSadThreshold: 300)),
      ('activity AQ and ROI (segmentation)',
          () => Vp8Encoder(
              width: 240,
              height: 160,
              activityAq: true,
              roiRect: (x: 32, y: 32, width: 96, height: 64))),
      ('RD inter/intra modes, MV rate cost, diamond search',
          () => Vp8Encoder(
              width: 176,
              height: 144,
              useRdInterMode: true,
              useRdIntraMode: true,
              useMvRateCost: true,
              useDiamondMotionSearch: true,
              searchRange: 16)),
      ('scene cuts, keyframe interval 12',
          () => Vp8Encoder(
              width: 128,
              height: 128,
              keyframeInterval: 12,
              sceneCutMeanAbsDiff: 20)),
      ('16x16 (one macroblock)', () => Vp8Encoder(width: 16, height: 16)),
      // The encodeAsync path: motion precomputed per frame (as the worker
      // isolates do) and handed to encodeFrame.
      ('precomputed motion field, speed 0',
          () => Vp8Encoder(
              width: 320,
              height: 240,
              mbNoCoeffSkip: true,
              autoLoopFilter: true)),
      ('precomputed motion field and precoded MBs, speed 0',
          () => Vp8Encoder(
              width: 320,
              height: 240,
              mbNoCoeffSkip: true,
              autoLoopFilter: true)),
      ('precomputed motion field, speed 1',
          () => Vp8Encoder(
              width: 320,
              height: 240,
              useDiamondMotionSearch: true,
              fastSubPelSearch: true)),
    ];

    for (final (name, make) in configs) {
      test(name, () async {
        final enc = make();
        final w = enc.width, h = enc.height;
        final video = TestVideo(w, h, seed: name.length, cutEvery: 20);
        final cDec = RefDecoder();
        final dDec = Vp8Decoder();
        var coded = 0;
        try {
          for (var i = 0; i < 50; i++) {
            final src = video.next();
            final cw = (w + 1) ~/ 2;
            final motion = name.startsWith('precomputed')
                ? _motionField(enc, Uint8List.sublistView(src, 0, w * h))
                : null;
            final srcY = Uint8List.sublistView(src, 0, w * h);
            final srcU =
                Uint8List.sublistView(src, w * h, w * h + cw * (h ~/ 2));
            final srcV = Uint8List.sublistView(src, w * h + cw * (h ~/ 2));
            final f = name.contains('precoded')
                ? await enc.encodeFrameAsync(
                    motion: motion,
                    srcY: srcY,
                    srcU: srcU,
                    srcV: srcV,
                    srcYStride: w,
                    srcUvStride: cw,
                    forceKey: i == 29 ? true : null,
                    precode: (plan) async => _precode(plan),
                  )
                : enc.encodeFrame(
                    motion: motion,
                    srcY: srcY,
                    srcU: srcU,
                    srcV: srcV,
                    srcYStride: w,
                    srcUvStride: cw,
                    forceKey: i == 29 ? true : null,
                  );
            if (f.isDropped) continue;
            coded++;
            final c = cDec.decode(f.bytes);
            expect(c, isNotNull, reason: 'frame $i not shown by libvpx');
            final recon = I420.fromPlanes(w, h, f.reconY, f.yStride, f.reconU,
                f.reconV, f.uvStride);
            expect(c!.data, recon.data,
                reason: 'frame $i: libvpx vs encoder recon, first diff '
                    '${recon.firstDiff(c)}');
            final d = I420.fromDecoded(dDec.decodeBytes(f.bytes));
            expect(d.data, c.data, reason: 'frame $i: Dart decoder');
          }
          expect(coded, greaterThan(10));
        } finally {
          cDec.close();
        }
      });
    }
  });
}

MotionField? _motionField(Vp8Encoder enc, Uint8List srcY) {
  final ref = enc.lastRef, params = enc.motionSearchParams;
  if (ref == null || params == null) return null;
  final mbCount = (enc.width >> 4) * (enc.height >> 4);
  final out = Int32List(3 * mbCount);
  searchMotionRows(
    srcY: srcY,
    srcYStride: enc.width,
    ref: ref,
    rowStart: 0,
    rowEnd: enc.height >> 4,
    seeds: enc.motionSeeds ?? Int32List(2 * mbCount),
    params: params,
    out: out,
  );
  return MotionField(ref, out);
}

// Codes every planned MB in this isolate, as the worker isolates do.
PrecodedMbs _precode(InterFramePlan plan) {
  final mbCols = (plan.ref.width + 15) >> 4;
  final mbRows = (plan.ref.height + 15) >> 4;
  final out = PrecodedMbs(
    plan: plan.plan,
    reconY: Uint8List(mbCols * 16 * mbRows * 16),
    reconU: Uint8List(mbCols * 8 * mbRows * 8),
    reconV: Uint8List(mbCols * 8 * mbRows * 8),
    qcoeff: Int16List(400 * mbCols * mbRows),
    eobs: Uint8List(25 * mbCols * mbRows),
  );
  codeInterRows(
      plan: plan, ref: plan.ref, rowStart: 0, rowEnd: mbRows, out: out);
  return out;
}
