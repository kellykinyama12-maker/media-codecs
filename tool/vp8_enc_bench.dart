// Encoder speed benchmark: the pure-Dart real-time VP8 encoder against
// libvpx's (generic C reference DLL, .vpx-ref/vpx_ref.dll).
//
//   dart compile exe tool/vp8_enc_bench.dart -o vp8bench.exe
//   vp8bench.exe <width> <height> <cpu_used> <kbps> <frames> [dart|c|both]
//
// Content: a 1280x720 VP9 test vector (vp90-2-22-svc_1280x720_1.ivf,
// fetched by tool/vpx_ref/fetch_vp9_vectors.py) scaled by cropping, or
// synthetic panning content when the vector is missing.

import 'dart:io';

import 'package:media_codecs/src/vp8_dart/encoder.dart';

import '../test/vp8/vp8_enc_ref.dart';
import '../test/vp9/vp9_ref.dart' show vp9VectorsDir;

void main(List<String> args) {
  final w = args.isNotEmpty ? int.parse(args[0]) : 640;
  final h = args.length > 1 ? int.parse(args[1]) : 480;
  final cpu = args.length > 2 ? int.parse(args[2]) : -6;
  final kbps = args.length > 3 ? int.parse(args[3]) : 800;
  final n = args.length > 4 ? int.parse(args[4]) : 60;
  final which = args.length > 5 ? args[5] : 'both';
  final vec = vp9VectorsDir;
  final frames =
      vec != null && File('$vec/vp90-2-22-svc_1280x720_1.ivf').existsSync()
          ? vectorSource('vp90-2-22-svc_1280x720_1.ivf', w, h, n)
          : syntheticSource(w, h, n);
  final cfg = Vp8EncoderConfig(
      width: w, height: h, cpuUsed: cpu, targetBitrateKbps: kbps);
  if (which != 'c') {
    final enc = Vp8Encoder(cfg);
    var bytes = 0;
    final sw = Stopwatch()..start();
    for (var i = 0; i < frames.length; i++) {
      final f = frames[i];
      bytes += enc.encode(f.y, f.u, f.v, pts: i * 3000, duration: 3000).length;
    }
    final ms = sw.elapsedMicroseconds / 1000;
    print(
        'dart ${w}x$h cpu $cpu: ${(frames.length * 1000 / ms).toStringAsFixed(1)}'
        ' fps (${(ms / frames.length).toStringAsFixed(2)} ms/frame, '
        '${bytes * 8 * 30 ~/ frames.length ~/ 1000} kbps)');
  }
  if (which != 'dart') {
    final ref = RefVp8Encoder(cfg);
    var bytes = 0;
    final sw = Stopwatch()..start();
    for (var i = 0; i < frames.length; i++) {
      final f = frames[i];
      bytes += ref.encode(f.y, f.u, f.v, pts: i * 3000, duration: 3000).length;
    }
    final ms = sw.elapsedMicroseconds / 1000;
    ref.close();
    print(
        'c    ${w}x$h cpu $cpu: ${(frames.length * 1000 / ms).toStringAsFixed(1)}'
        ' fps (${(ms / frames.length).toStringAsFixed(2)} ms/frame, '
        '${bytes * 8 * 30 ~/ frames.length ~/ 1000} kbps)');
  }
}
