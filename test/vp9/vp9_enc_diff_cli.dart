// Command-line front end for the encoder comparison:
//   dart run test/vp9/vp9_enc_diff_cli.dart [speed] [aq] [kbps] [frames] [src]
//   [rc=vbr] [kf=N] [tiles=N] [minq=N] [maxq=N] [keys=i,j] [br=i:kbps,..]
//   [dec=1]
// src: 'synth', 'mix' (scene cuts) or a vector name. Prints the first libvpx/Dart difference.

import 'package:media_codecs/src/vp9_dart/encoder.dart';

import 'vp9_enc_ref.dart';

void main(List<String> allArgs) {
  final opts = <String, String>{
    for (final a in allArgs.where((a) => a.contains('=')))
      a.substring(0, a.indexOf('=')): a.substring(a.indexOf('=') + 1),
  };
  final args = allArgs.where((a) => !a.contains('=')).toList();
  final speed = args.isNotEmpty ? int.parse(args[0]) : 8;
  final aq = args.length > 1 ? int.parse(args[1]) : 3;
  final kbps = args.length > 2 ? int.parse(args[2]) : 300;
  final n = args.length > 3 ? int.parse(args[3]) : 30;
  final src = args.length > 4 ? args[4] : 'synth';
  final w = args.length > 5 ? int.parse(args[5]) : 352;
  final h = args.length > 6 ? int.parse(args[6]) : 288;
  final frames = switch (src) {
    'synth' => syntheticSource(w, h, n),
    // Scene cuts: 20-frame chunks of different content.
    'mix' => [
        for (var i = 0; i < n; i += 20)
          ...switch ((i ~/ 20) % 3) {
            0 => vectorSource('vp90-2-09-aq2.ivf', w, h, 20),
            1 => syntheticSource(w, h, 20, seed: i),
            _ => vectorSource('vp90-2-22-svc_1280x720_1.ivf', w, h, 20),
          },
      ].take(n).toList(),
    _ => vectorSource(src, w, h, n),
  };
  final cfg = Vp9EncoderConfig(
      width: w,
      height: h,
      speed: speed,
      aqMode: aq,
      targetBitrateKbps: kbps,
      rateControl:
          opts['rc'] == 'vbr' ? Vp9RateControl.vbr : Vp9RateControl.cbr,
      kfMaxDist: int.parse(opts['kf'] ?? '3000'),
      log2TileColumns: int.parse(opts['tiles'] ?? '0'),
      minQuantizer: int.parse(opts['minq'] ?? '2'),
      maxQuantizer: int.parse(opts['maxq'] ?? '52'));
  final sw = Stopwatch()..start();
  final keys = opts['keys'];
  final br = opts['br'];
  final d = diffEncode(cfg, frames,
      verbose: true,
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
