// Command-line front end for the encoder comparison:
//   dart run test/vp8/vp8_enc_diff_cli.dart [cpu] [kbps] [frames] [src] [w] [h]
//   [layers=N] [parts=N] [er=N] [drop=N] [kf=N] [keys=i,j] [br=i:kbps,..]
//   [rc=vbr] [static=N] [maxintra=N] [screen=N] [profile=N] [minq=N]
//   [maxq=N] [tb=den] [dur=N] [dec=1] [webrtc=0]
// src: 'synth', a VP9 vector (vp90-*) or a VP8 vector (vp80-*). Prints the
// first libvpx/Dart difference.

import 'package:media_codecs/src/vp8_dart/encoder.dart';
import 'package:media_codecs/src/vp8_dart/temporal_layers.dart';

import 'vp8_enc_ref.dart';

void main(List<String> allArgs) {
  final opts = <String, String>{
    for (final a in allArgs.where((a) => a.contains('=')))
      a.substring(0, a.indexOf('=')): a.substring(a.indexOf('=') + 1),
  };
  final args = allArgs.where((a) => !a.contains('=')).toList();
  final cpu = args.isNotEmpty ? int.parse(args[0]) : -6;
  final kbps = args.length > 1 ? int.parse(args[1]) : 300;
  final n = args.length > 2 ? int.parse(args[2]) : 30;
  final src = args.length > 3 ? args[3] : 'synth';
  final w = args.length > 4 ? int.parse(args[4]) : 352;
  final h = args.length > 5 ? int.parse(args[5]) : 288;
  final frames = src == 'synth'
      ? syntheticSource(w, h, n)
      : src.startsWith('vp80')
          ? vp8VectorSource(src, w, h, n)
          : vectorSource(src, w, h, n);
  final layers = int.parse(opts['layers'] ?? '1');
  final tl = Vp8TemporalLayers(layers);
  final cfg = Vp8EncoderConfig(
    width: w,
    height: h,
    cpuUsed: cpu,
    targetBitrateKbps: kbps,
    timebaseDen: int.parse(opts['tb'] ?? '90000'),
    rateControl: opts['rc'] == 'vbr' ? Vp8RateControl.vbr : Vp8RateControl.cbr,
    kfMaxDist: int.parse(opts['kf'] ?? '3000'),
    tokenPartitions: int.parse(opts['parts'] ?? '0'),
    errorResilient: int.parse(opts['er'] ?? (layers > 1 ? '1' : '0')),
    dropFrameThreshold: int.parse(opts['drop'] ?? '0'),
    staticThreshold: int.parse(opts['static'] ?? '1'),
    maxIntraBitratePct: int.parse(opts['maxintra'] ?? '0'),
    screenContentMode: int.parse(opts['screen'] ?? '0'),
    profile: int.parse(opts['profile'] ?? '0'),
    minQuantizer: int.parse(opts['minq'] ?? '2'),
    maxQuantizer: int.parse(opts['maxq'] ?? '56'),
    tsNumberLayers: layers,
    tsTargetBitrate: layers > 1 ? tl.layerBitrates(kbps) : null,
    tsRateDecimator: layers > 1 ? tl.rateDecimators : null,
    tsPeriodicity: layers > 1 ? tl.periodicity : 0,
    tsLayerId: layers > 1 ? tl.layerIds : null,
  );
  final sw = Stopwatch()..start();
  final keys = opts['keys'];
  final br = opts['br'];
  final d = diffEncode(cfg, frames,
      verbose: true,
      duration: int.parse(opts['dur'] ?? '3000'),
      webrtcLayers: opts['webrtc'] != '0',
      forceKeyframes: {
        if (keys != null) ...keys.split(',').map(int.parse),
      },
      bitrateChanges: {
        if (br != null)
          for (final e in br.split(','))
            int.parse(e.split(':')[0]): int.parse(e.split(':')[1]),
      },
      checkDecoder: opts['dec'] == '1');
  print(d ?? 'OK ${frames.length} frames (${sw.elapsedMilliseconds} ms)');
}
