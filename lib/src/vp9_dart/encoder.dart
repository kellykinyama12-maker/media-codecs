// Pure-Dart VP9 encoder, real-time path: a port of the libvpx 1.16.0 VP9
// encoder as configured for real-time use (one pass, no lag, deadline
// VPX_DL_REALTIME, speeds 5..8, single thread, 8-bit 4:2:0, profile 0):
// vp9/vp9_cx_iface.c, vp9/encoder/{vp9_encoder, vp9_ratectrl,
// vp9_aq_cyclicrefresh, vp9_speed_features, vp9_encodeframe, vp9_pickmode,
// vp9_mcomp, vp9_encodemb, vp9_tokenize, vp9_bitstream, vp9_rd, vp9_rdopt
// (intra), vp9_segmentation, vp9_subexp, vp9_picklpf, vp9_noise_estimate,
// vp9_skin_detection, vp9_context_tree, vp9_encodemv}.c and the parts of
// vp9/common used by them. Packets are byte-identical to libvpx's for the
// supported configurations.

import 'dart:math' as math;
import 'dart:typed_data';

import 'bit_writer.dart';
import 'common.dart';
import 'dsp/convolve.dart';
import 'dsp/fwd_txfm.dart';
import 'dsp/intrapred.dart';
import 'dsp/inv_txfm.dart';
import 'dsp/quantize.dart';
import 'dsp/variance.dart';
import 'entropy.dart';
import 'loopfilter_frame.dart';
import 'tables.g.dart';

part 'enc/types.dart';
part 'enc/ratectrl.dart';
part 'enc/aq.dart';
part 'enc/rd.dart';
part 'enc/speed.dart';
part 'enc/frame.dart';
part 'enc/encodeframe.dart';
part 'enc/partition.dart';
part 'enc/pickmode.dart';
part 'enc/mcomp.dart';
part 'enc/mvref.dart';
part 'enc/recon_enc.dart';
part 'enc/encodemb.dart';
part 'enc/tokenize.dart';
part 'enc/bitstream.dart';
part 'enc/rdopt.dart';

/// Rate control mode (`rc_end_usage`).
enum Vp9RateControl { vbr, cbr }

/// Encoder configuration: the `vpx_codec_enc_cfg_t` fields and controls the
/// real-time path uses. Defaults follow libvpx's VP9 defaults where WebRTC
/// keeps them and WebRTC's settings for the rate-control buffer.
final class Vp9EncoderConfig {
  Vp9EncoderConfig({
    required this.width,
    required this.height,
    this.timebaseNum = 1,
    this.timebaseDen = 30,
    this.targetBitrateKbps = 500,
    this.rateControl = Vp9RateControl.cbr,
    this.speed = 7,
    this.kfMaxDist = 3000,
    this.kfMinDist = 0,
    this.autoKeyframes = true,
    this.aqMode = 3,
    this.minQuantizer = 2,
    this.maxQuantizer = 52,
    this.undershootPct = 50,
    this.overshootPct = 50,
    this.bufferSizeMs = 1000,
    this.bufferInitialSizeMs = 500,
    this.bufferOptimalSizeMs = 600,
    this.dropFrameThreshold = 0,
    this.log2TileColumns = 0,
    this.frameParallelDecoding = true,
    this.maxIntraBitratePct = 0,
    this.sharpness = 0,
    this.staticThreshold = 0,
  }) {
    if (width < 1 || height < 1 || width > 16384 || height > 16384) {
      throw ArgumentError('invalid frame size ${width}x$height');
    }
    if (timebaseNum < 1 || timebaseDen < 1) {
      throw ArgumentError('invalid timebase $timebaseNum/$timebaseDen');
    }
    if (targetBitrateKbps < 1) {
      throw ArgumentError.value(targetBitrateKbps, 'targetBitrateKbps');
    }
    if (speed < 5 || speed > 8) {
      throw ArgumentError.value(speed, 'speed', 'must be 5..8');
    }
    if (aqMode != 0 && aqMode != 3) {
      throw ArgumentError.value(aqMode, 'aqMode', 'must be 0 or 3');
    }
    if (minQuantizer < 0 || maxQuantizer > 63 || minQuantizer > maxQuantizer) {
      throw ArgumentError(
          'invalid quantizer range $minQuantizer..$maxQuantizer');
    }
    if (kfMaxDist < 0 || kfMinDist < 0) {
      throw ArgumentError('invalid keyframe distance');
    }
    if (undershootPct < 0 || undershootPct > 100) {
      throw ArgumentError.value(undershootPct, 'undershootPct');
    }
    if (overshootPct < 0 || overshootPct > 100) {
      throw ArgumentError.value(overshootPct, 'overshootPct');
    }
    if (dropFrameThreshold < 0 || dropFrameThreshold > 100) {
      throw ArgumentError.value(dropFrameThreshold, 'dropFrameThreshold');
    }
    if (log2TileColumns < 0 || log2TileColumns > 6) {
      throw ArgumentError.value(log2TileColumns, 'log2TileColumns');
    }
    if (sharpness < 0 || sharpness > 7) {
      throw ArgumentError.value(sharpness, 'sharpness');
    }
    if (bufferSizeMs < 0 ||
        bufferInitialSizeMs < 0 ||
        bufferOptimalSizeMs < 0) {
      throw ArgumentError('invalid buffer size');
    }
  }

  final int width, height;

  /// The time base (seconds per tick) as a fraction; `encode`'s `pts` and
  /// `duration` are in these units.
  final int timebaseNum, timebaseDen;

  /// Target bitrate in kbit/s (`rc_target_bitrate`).
  int targetBitrateKbps;
  final Vp9RateControl rateControl;

  /// `VP8E_SET_CPUUSED` (5..8).
  final int speed;

  /// Keyframe placement (`kf_mode` = VPX_KF_AUTO when [autoKeyframes],
  /// else VPX_KF_DISABLED; `kf_min_dist`, `kf_max_dist`).
  final int kfMaxDist, kfMinDist;
  final bool autoKeyframes;

  /// `VP9E_SET_AQ_MODE`: 0 (none) or 3 (cyclic refresh).
  final int aqMode;

  /// `rc_min_quantizer` / `rc_max_quantizer` (0..63).
  final int minQuantizer, maxQuantizer;
  final int undershootPct, overshootPct;
  final int bufferSizeMs, bufferInitialSizeMs, bufferOptimalSizeMs;

  /// `rc_dropframe_thresh` (0 disables frame dropping).
  final int dropFrameThreshold;

  /// `VP9E_SET_TILE_COLUMNS` (log2; clamped to what the width allows).
  final int log2TileColumns;

  /// `VP9E_SET_FRAME_PARALLEL_DECODING` (libvpx default on: no backward
  /// probability adaptation).
  final bool frameParallelDecoding;

  /// `VP8E_SET_MAX_INTRA_BITRATE_PCT` (0 = unlimited).
  final int maxIntraBitratePct;

  /// `VP8E_SET_SHARPNESS`, `VP8E_SET_STATIC_THRESHOLD`.
  final int sharpness, staticThreshold;

  /// The `int cfg[]` layout of `ref_vp9_enc_create` (test shim).
  List<int> toShimConfig() => [
        width, height, timebaseNum, timebaseDen, targetBitrateKbps, //
        rateControl == Vp9RateControl.cbr ? 1 : 0, autoKeyframes ? 0 : 1,
        kfMaxDist, kfMinDist, speed, aqMode, minQuantizer, maxQuantizer,
        undershootPct, overshootPct, bufferSizeMs, bufferInitialSizeMs,
        bufferOptimalSizeMs, dropFrameThreshold, log2TileColumns,
        frameParallelDecoding ? 1 : 0, 0, maxIntraBitratePct, 0, sharpness,
        staticThreshold, 0,
      ];
}

/// A real-time VP9 encoder (libvpx `vpx_codec_vp9_cx` with deadline
/// VPX_DL_REALTIME). Feed it I420 frames with [encode].
final class Vp9Encoder {
  Vp9Encoder(Vp9EncoderConfig config) : _e = _Enc(config);

  final _Enc _e;

  /// Encodes one I420 frame and returns the compressed frame (empty when the
  /// rate controller drops the frame). [pts] and [duration] are in time-base
  /// units; by default frames are numbered consecutively with duration 1.
  Uint8List encode(Uint8List y, Uint8List u, Uint8List v,
      {int? yStride,
      int? uvStride,
      int? pts,
      int duration = 1,
      bool forceKeyframe = false}) {
    final cfg = _e.cfg;
    final ys = yStride ?? cfg.width;
    final uvs = uvStride ?? (cfg.width + 1) >> 1;
    final ch = (cfg.height + 1) >> 1, cw = (cfg.width + 1) >> 1;
    if (ys < cfg.width || uvs < cw) throw ArgumentError('stride too small');
    if (y.length < ys * (cfg.height - 1) + cfg.width ||
        u.length < uvs * (ch - 1) + cw ||
        v.length < uvs * (ch - 1) + cw) {
      throw ArgumentError('plane too small');
    }
    if (duration < 1) throw ArgumentError.value(duration, 'duration');
    return _e.encode(
        y, u, v, ys, uvs, pts ?? _e.nextPts, duration, forceKeyframe);
  }

  /// Changes the target bitrate (`vpx_codec_enc_config_set`).
  void setBitrate(int kbps) {
    if (kbps < 1) throw ArgumentError.value(kbps, 'kbps');
    _e.setBitrate(kbps);
  }

  /// The reconstruction of the last encoded frame (cropped I420, Y then U
  /// then V), for tests.
  Uint8List debugRecon() => _e.debugRecon();

  /// Internal state in the layout of `ref_vp9_enc_info` (test shim).
  List<int> debugInfo() => _e.debugInfo();

  /// Mode info in the layout of `ref_vp9_enc_mode_info`.
  Int32List debugModeInfo() => _e.debugModeInfo();

  /// The current frame context (`cm->fc`) bytes.
  Uint8List debugFrameContext() => Uint8List.fromList(_e.cm.fc);
}
