// Frame-by-frame comparison of the pure-Dart VP9 decoder with libvpx through
// the debug exports of the reference DLL (tool/vpx_ref/vpx_ref_shim_vp9.c):
// header fields, entropy contexts, mode info and reconstruction. Used to
// localise mismatches; see decoder_diff_test.dart.

import 'dart:io';
import 'dart:typed_data';

import 'package:media_codecs/src/vp9_dart/decoder.dart';
import 'package:path/path.dart' as p;

import 'vp9_ref.dart';

const _infoNames = [
  'frame_type', 'show_frame', 'intra_only', 'width', 'height', //
  'base_qindex', 'y_dc_delta_q', 'uv_dc_delta_q', 'uv_ac_delta_q',
  'filter_level', 'sharpness', 'tx_mode', 'interp_filter', 'reference_mode',
  'allow_hp', 'refresh_frame_context', 'frame_parallel', 'frame_context_idx',
  'log2_tile_cols', 'log2_tile_rows', 'seg.enabled', 'seg.update_map',
  'seg.temporal_update', 'error_resilient', 'show_existing', 'mi_rows',
  'mi_cols', 'ss_x', 'ss_y', 'mode_ref_delta_enabled', 'ref_deltas[0]',
  'ref_deltas[1]', 'ref_deltas[2]', 'ref_deltas[3]', 'mode_deltas[0]',
  'mode_deltas[1]', 'profile', 'bit_depth', 'use_prev_frame_mvs',
  'reset_frame_context', 'sign_bias[1]', 'sign_bias[2]', 'sign_bias[3]',
  'ref_map[0]', 'ref_map[1]', 'ref_map[2]', 'ref_map[3]', 'ref_map[4]',
  'ref_map[5]', 'ref_map[6]', 'ref_map[7]', 'new_fb_idx', 'frame_number',
];

const _miNames = [
  'sb_type', 'mode', 'uv_mode', 'tx_size', 'skip', 'segment_id', 'ref0', //
  'ref1', 'interp_filter', 'mv0.row', 'mv0.col', 'mv1.row', 'mv1.col',
  'bmi1', 'bmi2', 'bmi3',
];

/// Decodes [name] with both decoders, comparing state after every packet.
/// Returns null when everything matches, else a description of the first
/// difference (frame index and stage).
String? diffVector(String name, {int maxFrames = 1 << 30}) {
  final frames =
      ivfFrames(File(p.join(vp9VectorsDir!, name)).readAsBytesSync());
  final ref = RefVp9Decoder();
  final dart = Vp9Decoder();
  try {
    for (var i = 0; i < frames.length && i < maxFrames; i++) {
      final want = ref.decode(frames[i]);
      List<Vp9Frame> got;
      try {
        got = dart.decode(frames[i]);
      } on Vp9DecodeException catch (e) {
        final d = diffState(ref, dart);
        return 'packet $i: Dart decoder threw $e; first state diff: $d';
      }
      final d = diffState(ref, dart);
      if (d != null) return 'packet $i: $d';
      if ((want == null) != got.isEmpty) {
        return 'packet $i: shown frame count differs';
      }
      if (want != null && !_eq(want.data, got.first.toBytes())) {
        return 'packet $i: output picture differs';
      }
    }
    return null;
  } finally {
    ref.close();
  }
}

bool _eq(Uint8List a, Uint8List b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

/// Compares the decoders' state after the same packet.
String? diffState(RefVp9Decoder ref, Vp9Decoder dart) {
  final out = <String>[];
  for (final s in _stages) {
    final d = s(ref, dart);
    if (d != null) out.add(d);
  }
  return out.isEmpty ? null : out.join('; ');
}

final _stages = <String? Function(RefVp9Decoder, Vp9Decoder)>[
  _diffHeader,
  _diffContexts,
  _diffModes,
  _diffRecon
];

String? _diffHeader(RefVp9Decoder ref, Vp9Decoder dart) {
  final ri = ref.frameInfo(), di = dart.debugFrameInfo();
  for (var k = 0; k < ri.length && k < di.length; k++) {
    // new_fb_idx / ref map / frame number are bookkeeping; compare anyway.
    if (ri[k] != di[k]) {
      return 'header ${_infoNames[k]}: libvpx ${ri[k]}, dart ${di[k]}';
    }
  }
  return null;
}

String? _diffContexts(RefVp9Decoder ref, Vp9Decoder dart) {
  if (ref.frameInfo()[24] != 0) return null; // show_existing_frame
  for (var w = -1; w < 4; w++) {
    final rc = ref.frameContext(w), dc = dart.debugFrameContext(w);
    for (var k = 0; k < rc.length - 1 && k < dc.length; k++) {
      if (rc[k] != dc[k]) {
        return 'frame context ${w < 0 ? 'fc' : '[$w]'} byte $k: '
            'libvpx ${rc[k]}, dart ${dc[k]}';
      }
    }
  }
  return null;
}

String? _diffModes(RefVp9Decoder ref, Vp9Decoder dart) {
  final ri = ref.frameInfo();
  if (ri[24] != 0) return null;
  final intraFrame = ri[0] == 0 || ri[2] != 0;
  final rm = ref.modeInfo(), dm = dart.debugModeInfo();
  final cols = ri[26];
  if (rm.length != dm.length) return 'mode info size differs';
  for (final m in _sbOrder(ri[25], cols)) {
    final o = m * 16;
    final inter = rm[o + 6] > 0;
    for (var f = 0; f < 16; f++) {
      if (f == 8 && (intraFrame || !inter)) continue;
      if (f == 2 && inter) continue; // uv_mode is stale for inter blocks
      if (f >= 9 && f <= 10 && !inter) continue;
      if (f >= 11 && f <= 12 && rm[o + 7] <= 0) continue;
      if (f >= 13 && inter) continue;
      if (rm[o + f] != dm[o + f]) {
        return 'mode info (row ${m ~/ cols}, col ${m % cols}) ${_miNames[f]}: '
            'libvpx ${rm[o + f]}, dart ${dm[o + f]}';
      }
    }
  }
  final rb = ref.bmiMvs(), db = dart.debugBmiMvs();
  for (var m = 0; m * 16 < rm.length && m * 16 < db.length; m++) {
    final o = m * 16;
    if (rm[o + 6] <= 0 || rm[o] >= 3) continue; // inter sub8x8 only
    for (var f = 0; f < 16; f++) {
      if ((f & 2) != 0 && rm[o + 7] <= 0) continue;
      if (rb[o + f] != db[o + f]) {
        return 'bmi mv (row ${m ~/ cols}, col ${m % cols}) b${f >> 2} '
            'ref${(f >> 1) & 1} ${f & 1 == 0 ? 'row' : 'col'}: '
            'libvpx ${rb[o + f]}, dart ${db[o + f]}';
      }
    }
  }
  return null;
}

String? _diffRecon(RefVp9Decoder ref, Vp9Decoder dart) {
  final ri = ref.frameInfo();
  final rf = ref.lastFrame();
  final df = dart.debugLastFrame()?.toBytes();
  if (df == null || !_eq(rf, df)) {
    if (df == null || df.length != rf.length) return 'recon size differs';
    final w = ri[3], h = ri[4];
    for (var k = 0; k < rf.length; k++) {
      if (rf[k] != df[k]) {
        final plane =
            k < w * h ? 0 : (k < w * h + (rf.length - w * h) ~/ 2 ? 1 : 2);
        return 'recon (after loop filter) plane $plane byte $k '
            '(luma ${w}x$h): libvpx ${rf[k]}, dart ${df[k]}';
      }
    }
  }
  return null;
}

/// mi indices in superblock order (raster within each 64x64).
Iterable<int> _sbOrder(int rows, int cols) sync* {
  for (var sr = 0; sr < rows; sr += 8) {
    for (var sc = 0; sc < cols; sc += 8) {
      for (var r = sr; r < sr + 8 && r < rows; r++) {
        for (var c = sc; c < sc + 8 && c < cols; c++) {
          yield r * cols + c;
        }
      }
    }
  }
}
