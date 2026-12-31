// Pure-Dart VP8 encoder, real-time path: a port of the libvpx 1.16.0 VP8
// encoder as configured for real-time use (one pass, no lag, deadline
// VPX_DL_REALTIME, single thread): vp8/vp8_cx_iface.c,
// vp8/encoder/{onyx_if, ratectrl, pickinter, encodeframe, encodeintra,
// encodemb, tokenize, bitstream, encodemv, mcomp, vp8_quantize, picklpf,
// segmentation, modecosts, rdopt (costs and mv prediction), dct,
// boolhuff, treewriter}.c and the parts of vp8/common they use. Packets
// are byte-identical to libvpx's for the supported configurations
// (cpu_used -16..-4 and auto speed 0..16; cpu_used -3..-1 select the RD
// path, which is not ported).

import 'dart:math' as math;
import 'dart:typed_data';

import 'enc_dsp.dart';
import 'idct.dart';
import 'inter_pred.dart';
import 'intra_pred.dart' show predict16x16, predict8x8, predict4x4;
import 'loop_filter.dart';
import 'quant.dart' show dcQLookup, acQLookup;

part 'enc/types.dart';
part 'enc/tables.dart';
part 'enc/state.dart';
part 'enc/ratectrl.dart';
part 'enc/quantize.dart';
part 'enc/mcomp.dart';
part 'enc/encodemb.dart';
part 'enc/pickinter.dart';
part 'enc/tokenize.dart';
part 'enc/bitstream.dart';
part 'enc/picklpf.dart';
part 'enc/rdcost.dart';
part 'enc/onyx.dart';
part 'enc/encodeframe.dart';
part 'enc/frame.dart';

/// Rate control mode (`rc_end_usage`).
enum Vp8RateControl { vbr, cbr }

/// Per-frame encode flags (`VP8_EFLAG_*`, `VPX_EFLAG_FORCE_KF`).
abstract final class Vp8EncodeFlags {
  static const int forceKeyframe = _eflagForceKf;
  static const int noRefLast = _eflagNoRefLast;
  static const int noRefGolden = _eflagNoRefGf;
  static const int noRefAltref = _eflagNoRefArf;
  static const int noUpdateLast = _eflagNoUpdLast;
  static const int noUpdateGolden = _eflagNoUpdGf;
  static const int noUpdateAltref = _eflagNoUpdArf;
  static const int forceGolden = _eflagForceGf;
  static const int forceAltref = _eflagForceArf;
  static const int noUpdateEntropy = _eflagNoUpdEntropy;
}

/// Encoder configuration: the `vpx_codec_enc_cfg_t` fields and VP8
/// controls the real-time path uses. Defaults follow WebRTC's
/// LibvpxVp8Encoder (CBR, 1000/500/600 ms buffers, undershoot 100,
/// overshoot 15, quantizers 2..56, cpu_used -6, static threshold 1).
final class Vp8EncoderConfig {
  Vp8EncoderConfig({
    required this.width,
    required this.height,
    this.timebaseNum = 1,
    this.timebaseDen = 90000,
    this.targetBitrateKbps = 500,
    this.rateControl = Vp8RateControl.cbr,
    this.cpuUsed = -6,
    this.profile = 0,
    this.autoKeyframes = true,
    this.kfMinDist = 0,
    this.kfMaxDist = 3000,
    this.errorResilient = 0,
    this.dropFrameThreshold = 0,
    this.undershootPct = 100,
    this.overshootPct = 15,
    this.bufferSizeMs = 1000,
    this.bufferInitialSizeMs = 500,
    this.bufferOptimalSizeMs = 600,
    this.minQuantizer = 2,
    this.maxQuantizer = 56,
    this.staticThreshold = 1,
    this.tokenPartitions = 0,
    this.maxIntraBitratePct = 0,
    this.screenContentMode = 0,
    this.sharpness = 0,
    this.noiseSensitivity = 0,
    this.gfCbrBoostPct = 0,
    this.threads = 1,
    this.tsNumberLayers = 1,
    List<int>? tsTargetBitrate,
    List<int>? tsRateDecimator,
    this.tsPeriodicity = 0,
    List<int>? tsLayerId,
  })  : tsTargetBitrate = List<int>.of(tsTargetBitrate ?? const <int>[]),
        tsRateDecimator = List<int>.of(tsRateDecimator ?? const <int>[]),
        tsLayerId = List<int>.of(tsLayerId ?? const <int>[]) {
    validate();
  }

  final int width, height;

  /// The time base (seconds per tick); `encode`'s `pts` and `duration` are
  /// in these units.
  final int timebaseNum, timebaseDen;

  /// Target bitrate in kbit/s (`rc_target_bitrate`); with temporal layers
  /// the total over all layers.
  int targetBitrateKbps;
  Vp8RateControl rateControl;

  /// `VP8E_SET_CPUUSED`, -16..16. Negative values select a fixed speed
  /// (-cpuUsed); 0..16 let libvpx pick the speed from the measured encode
  /// time, which is not deterministic. -3..-1 are not supported (they use
  /// libvpx's RD mode decision, which is not ported).
  final int cpuUsed;

  /// `g_profile` (bitstream version 0..3).
  final int profile;

  /// `kf_mode` (auto when true), `kf_min_dist`, `kf_max_dist`.
  final bool autoKeyframes;
  final int kfMinDist, kfMaxDist;

  /// `g_error_resilient` (0, VPX_ERROR_RESILIENT_DEFAULT = 1,
  /// VPX_ERROR_RESILIENT_PARTITIONS = 2, or both).
  int errorResilient;

  /// `rc_dropframe_thresh` (0 disables frame dropping).
  int dropFrameThreshold;
  int undershootPct, overshootPct;
  int bufferSizeMs, bufferInitialSizeMs, bufferOptimalSizeMs;
  int minQuantizer, maxQuantizer;

  /// `VP8E_SET_STATIC_THRESHOLD`.
  final int staticThreshold;

  /// `VP8E_SET_TOKEN_PARTITIONS`: log2 of the token partition count (0..3).
  final int tokenPartitions;

  /// `VP8E_SET_MAX_INTRA_BITRATE_PCT` (0 = unlimited).
  final int maxIntraBitratePct;

  /// `VP8E_SET_SCREEN_CONTENT_MODE` (0..2).
  final int screenContentMode;

  /// `VP8E_SET_SHARPNESS` (0..7).
  final int sharpness;

  /// `VP8E_SET_NOISE_SENSITIVITY`: only 0 is supported.
  final int noiseSensitivity;

  /// `VP8E_SET_GF_CBR_BOOST_PCT`.
  final int gfCbrBoostPct;

  /// `g_threads` (the encoder runs single threaded; libvpx's output for a
  /// thread count above 1 is not reproduced).
  final int threads;

  /// Temporal scalability: `ts_number_layers` (1..5), cumulative per-layer
  /// bitrates in kbit/s (`ts_target_bitrate`), `ts_rate_decimator`,
  /// `ts_periodicity` and `ts_layer_id`.
  int tsNumberLayers;
  List<int> tsTargetBitrate;
  List<int> tsRateDecimator;
  int tsPeriodicity;
  List<int> tsLayerId;

  /// Checks the values as libvpx's validate_config does.
  void validate() {
    if (width < 1 || height < 1 || width > 16383 || height > 16383) {
      throw ArgumentError('invalid frame size ${width}x$height');
    }
    if (timebaseNum < 1 || timebaseDen < 1) {
      throw ArgumentError('invalid timebase $timebaseNum/$timebaseDen');
    }
    if (cpuUsed < -16 || cpuUsed > 16) {
      throw ArgumentError.value(cpuUsed, 'cpuUsed', 'must be -16..16');
    }
    if (cpuUsed >= -3 && cpuUsed <= -1) {
      throw ArgumentError.value(
          cpuUsed, 'cpuUsed', '-3..-1 (RD mode decision) is not supported');
    }
    if (profile < 0 || profile > 3) {
      throw ArgumentError.value(profile, 'profile', 'must be 0..3');
    }
    if (minQuantizer < 0 || maxQuantizer > 63 || minQuantizer > maxQuantizer) {
      throw ArgumentError(
          'invalid quantizer range $minQuantizer..$maxQuantizer');
    }
    if (autoKeyframes && kfMinDist != kfMaxDist && kfMinDist > 0) {
      throw ArgumentError('kf_min_dist not supported in auto mode');
    }
    if (kfMinDist < 0 || kfMaxDist < 0) {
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
    if (bufferSizeMs < 0 ||
        bufferInitialSizeMs < 0 ||
        bufferOptimalSizeMs < 0) {
      throw ArgumentError('invalid buffer size');
    }
    if (errorResilient < 0 || errorResilient > 3) {
      throw ArgumentError.value(errorResilient, 'errorResilient');
    }
    if (staticThreshold < 0) {
      throw ArgumentError.value(staticThreshold, 'staticThreshold');
    }
    if (tokenPartitions < 0 || tokenPartitions > 3) {
      throw ArgumentError.value(tokenPartitions, 'tokenPartitions');
    }
    if (maxIntraBitratePct < 0) {
      throw ArgumentError.value(maxIntraBitratePct, 'maxIntraBitratePct');
    }
    if (screenContentMode < 0 || screenContentMode > 2) {
      throw ArgumentError.value(screenContentMode, 'screenContentMode');
    }
    if (sharpness < 0 || sharpness > 7) {
      throw ArgumentError.value(sharpness, 'sharpness');
    }
    if (noiseSensitivity != 0) {
      throw ArgumentError.value(
          noiseSensitivity, 'noiseSensitivity', 'only 0 is supported');
    }
    if (threads < 1 || threads > 64) {
      throw ArgumentError.value(threads, 'threads');
    }
    if (targetBitrateKbps < 1) {
      throw ArgumentError.value(targetBitrateKbps, 'targetBitrateKbps');
    }
    if (tsNumberLayers < 1 || tsNumberLayers > 5) {
      throw ArgumentError.value(tsNumberLayers, 'tsNumberLayers');
    }
    if (tsNumberLayers > 1) {
      if (tsPeriodicity < 1 || tsPeriodicity > 16) {
        throw ArgumentError.value(tsPeriodicity, 'tsPeriodicity');
      }
      if (tsTargetBitrate.length < tsNumberLayers ||
          tsRateDecimator.length < tsNumberLayers ||
          tsLayerId.length < tsPeriodicity) {
        throw ArgumentError('temporal layer arrays too short');
      }
      for (var i = 1; i < tsNumberLayers; ++i) {
        if (tsTargetBitrate[i] <= tsTargetBitrate[i - 1]) {
          throw ArgumentError('ts_target_bitrate entries are not increasing');
        }
      }
      if (tsRateDecimator[tsNumberLayers - 1] != 1) {
        throw ArgumentError('the top layer rate decimator must be 1');
      }
      for (var i = tsNumberLayers - 2; i > 0; i--) {
        if (tsRateDecimator[i - 1] != 2 * tsRateDecimator[i]) {
          throw ArgumentError('ts_rate_decimator factors are not powers of 2');
        }
      }
      for (var i = 0; i < tsPeriodicity; ++i) {
        if (tsLayerId[i] < 0 || tsLayerId[i] >= tsNumberLayers) {
          throw ArgumentError('ts_layer_id out of range');
        }
      }
    }
  }

  /// set_vp8e_config: the VP8_CONFIG libvpx builds from this configuration.
  _Oxcf _toOxcf() {
    final o = _Oxcf()
      ..multiThreaded = threads
      ..version = profile
      ..width = width
      ..height = height
      ..timebaseNum = timebaseNum
      ..timebaseDen = timebaseDen
      ..errorResilientMode = errorResilient
      ..mode = _modeBestQuality
      ..allowLag = 0
      ..lagInFrames = 0
      ..allowDf = dropFrameThreshold > 0 ? 1 : 0
      ..dropFramesWaterMark = dropFrameThreshold
      ..endUsage = rateControl == Vp8RateControl.cbr
          ? _usageStreamFromServer
          : _usageLocalFilePlayback
      ..targetBandwidth = math.min(targetBitrateKbps, 1000000)
      ..rcMaxIntraBitratePct = maxIntraBitratePct
      ..gfCbrBoostPct = gfCbrBoostPct
      ..bestAllowedQ = minQuantizer
      ..worstAllowedQ = maxQuantizer
      ..cqLevel = 10
      ..fixedQ = -1
      ..underShootPct = undershootPct
      ..overShootPct = overshootPct
      ..maximumBufferSizeInMs = bufferSizeMs
      ..startingBufferLevelInMs = bufferInitialSizeMs
      ..optimalBufferLevelInMs = bufferOptimalSizeMs
      ..maximumBufferSize = bufferSizeMs
      ..startingBufferLevel = bufferInitialSizeMs
      ..optimalBufferLevel = bufferOptimalSizeMs
      ..twoPassVbrminSection = 0
      ..autoKey = (autoKeyframes && kfMinDist != kfMaxDist) ? 1 : 0
      ..keyFreq = kfMaxDist
      ..numberOfLayers = tsNumberLayers
      ..periodicity = tsPeriodicity
      ..cpuUsed = cpuUsed
      ..encodeBreakout = staticThreshold
      ..playAlternate = 0
      ..noiseSensitivity = noiseSensitivity
      ..sharpness = sharpness
      ..tokenPartitions = tokenPartitions
      ..arnrMaxFrames = 0
      ..tuning = 0
      ..screenContentMode = screenContentMode;
    if (tsNumberLayers > 1) {
      for (var i = 0; i < tsNumberLayers; i++) {
        o.targetBitrate[i] = tsTargetBitrate[i];
        o.rateDecimator[i] = tsRateDecimator[i];
      }
      for (var i = 0; i < tsPeriodicity; i++) {
        o.layerId[i] = tsLayerId[i];
      }
    }
    return o;
  }

  /// The `int cfg[]` layout of `ref_vp8_enc_create` (test shim).
  List<int> toShimConfig() => [
        width, height, timebaseNum, timebaseDen, targetBitrateKbps, //
        rateControl == Vp8RateControl.cbr ? 1 : 0, autoKeyframes ? 1 : 0,
        kfMinDist, kfMaxDist, errorResilient, dropFrameThreshold,
        undershootPct, overshootPct, bufferSizeMs, bufferInitialSizeMs,
        bufferOptimalSizeMs, minQuantizer, maxQuantizer, profile, threads,
        cpuUsed, noiseSensitivity, staticThreshold, tokenPartitions,
        maxIntraBitratePct, screenContentMode, sharpness, gfCbrBoostPct,
        tsNumberLayers, tsPeriodicity,
        for (var i = 0; i < 5; i++)
          i < tsTargetBitrate.length ? tsTargetBitrate[i] : 0,
        for (var i = 0; i < 5; i++)
          i < tsRateDecimator.length ? tsRateDecimator[i] : 0,
        for (var i = 0; i < 16; i++) i < tsLayerId.length ? tsLayerId[i] : 0,
      ];

  /// A copy of [c] with the VP8 control values replaced.
  static Vp8EncoderConfig _withControls(
          Vp8EncoderConfig c,
          int cpuUsed,
          int noise,
          int staticThreshold,
          int tokenPartitions,
          int maxIntra,
          int screen,
          int sharpness,
          int gfCbrBoost) =>
      Vp8EncoderConfig(
        width: c.width,
        height: c.height,
        timebaseNum: c.timebaseNum,
        timebaseDen: c.timebaseDen,
        targetBitrateKbps: c.targetBitrateKbps,
        rateControl: c.rateControl,
        cpuUsed: cpuUsed,
        profile: c.profile,
        autoKeyframes: c.autoKeyframes,
        kfMinDist: c.kfMinDist,
        kfMaxDist: c.kfMaxDist,
        errorResilient: c.errorResilient,
        dropFrameThreshold: c.dropFrameThreshold,
        undershootPct: c.undershootPct,
        overshootPct: c.overshootPct,
        bufferSizeMs: c.bufferSizeMs,
        bufferInitialSizeMs: c.bufferInitialSizeMs,
        bufferOptimalSizeMs: c.bufferOptimalSizeMs,
        minQuantizer: c.minQuantizer,
        maxQuantizer: c.maxQuantizer,
        staticThreshold: staticThreshold,
        tokenPartitions: tokenPartitions,
        maxIntraBitratePct: maxIntra,
        screenContentMode: screen,
        sharpness: sharpness,
        noiseSensitivity: noise,
        gfCbrBoostPct: gfCbrBoost,
        threads: c.threads,
        tsNumberLayers: c.tsNumberLayers,
        tsTargetBitrate: c.tsTargetBitrate,
        tsRateDecimator: c.tsRateDecimator,
        tsPeriodicity: c.tsPeriodicity,
        tsLayerId: c.tsLayerId,
      );

  Vp8EncoderConfig copy() => Vp8EncoderConfig(
        width: width,
        height: height,
        timebaseNum: timebaseNum,
        timebaseDen: timebaseDen,
        targetBitrateKbps: targetBitrateKbps,
        rateControl: rateControl,
        cpuUsed: cpuUsed,
        profile: profile,
        autoKeyframes: autoKeyframes,
        kfMinDist: kfMinDist,
        kfMaxDist: kfMaxDist,
        errorResilient: errorResilient,
        dropFrameThreshold: dropFrameThreshold,
        undershootPct: undershootPct,
        overshootPct: overshootPct,
        bufferSizeMs: bufferSizeMs,
        bufferInitialSizeMs: bufferInitialSizeMs,
        bufferOptimalSizeMs: bufferOptimalSizeMs,
        minQuantizer: minQuantizer,
        maxQuantizer: maxQuantizer,
        staticThreshold: staticThreshold,
        tokenPartitions: tokenPartitions,
        maxIntraBitratePct: maxIntraBitratePct,
        screenContentMode: screenContentMode,
        sharpness: sharpness,
        noiseSensitivity: noiseSensitivity,
        gfCbrBoostPct: gfCbrBoostPct,
        threads: threads,
        tsNumberLayers: tsNumberLayers,
        tsTargetBitrate: tsTargetBitrate,
        tsRateDecimator: tsRateDecimator,
        tsPeriodicity: tsPeriodicity,
        tsLayerId: tsLayerId,
      );
}

/// A real-time VP8 encoder (libvpx `vpx_codec_vp8_cx` with deadline
/// VPX_DL_REALTIME). Feed it I420 frames with [encode].
final class Vp8Encoder {
  Vp8Encoder(Vp8EncoderConfig config) : _cfg = config.copy() {
    final e = _e;
    // vp8e_init: timestamp_ratio = timebase * TICKS_PER_SEC, reduced.
    var num = _cfg.timebaseNum * 10000000, den = _cfg.timebaseDen;
    final g = num.gcd(den);
    num ~/= g;
    den ~/= g;
    e.timestampRatioNum = num;
    e.timestampRatioDen = den;
    e.kfMode = _cfg.autoKeyframes ? 1 : 0;
    e.kfMinDist = _cfg.kfMinDist;
    // Creation with the default VP8 controls, then each control as
    // vpx_codec_control applies it (one vp8_change_config each).
    final base = _cfg.copy();
    final o = Vp8EncoderConfig._withControls(base, 0, 0, 0, 0, 0, 0, 0, 0);
    e.ctxOxcf = o._toOxcf();
    e.create(e.ctxOxcf);
    for (final step in _controlSteps(_cfg)) {
      e.ctxOxcf = step._toOxcf();
      e.changeConfig(e.ctxOxcf);
    }
  }

  final Vp8EncoderConfig _cfg;
  final _Enc _e = _Enc();
  int _lastLayer = 0;

  /// The configuration snapshots after each control, in the order the test
  /// shim (and WebRTC) applies them: cpu_used, noise sensitivity, static
  /// threshold, token partitions, max intra bitrate, screen content,
  /// sharpness, gf cbr boost.
  static Iterable<Vp8EncoderConfig> _controlSteps(Vp8EncoderConfig c) sync* {
    final v = [0, 0, 0, 0, 0, 0, 0, 0];
    final target = [
      c.cpuUsed, c.noiseSensitivity, c.staticThreshold, c.tokenPartitions, //
      c.maxIntraBitratePct, c.screenContentMode, c.sharpness, c.gfCbrBoostPct,
    ];
    for (var i = 0; i < 8; i++) {
      v[i] = target[i];
      yield Vp8EncoderConfig._withControls(
          c, v[0], v[1], v[2], v[3], v[4], v[5], v[6], v[7]);
    }
  }

  /// The configuration in use.
  Vp8EncoderConfig get config => _cfg.copy();

  /// Encodes one I420 frame and returns the compressed frame (empty when the
  /// rate controller drops it). [pts] and [duration] are in time-base units
  /// (by default frames are numbered consecutively with duration 1).
  /// [flags] are [Vp8EncodeFlags]; [temporalLayerId] is
  /// VP8E_SET_TEMPORAL_LAYER_ID (when null the layer follows the
  /// `ts_layer_id` pattern).
  Uint8List encode(Uint8List y, Uint8List u, Uint8List v,
      {int? yStride,
      int? uvStride,
      int? pts,
      int duration = 1,
      int flags = 0,
      bool forceKeyframe = false,
      int? temporalLayerId}) {
    final cfg = _cfg;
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
    if (temporalLayerId != null &&
        (temporalLayerId < 0 || temporalLayerId >= cfg.tsNumberLayers)) {
      throw ArgumentError.value(temporalLayerId, 'temporalLayerId');
    }
    final e = _e;
    final p = pts ?? e.nextPts;
    e.nextPts = p + duration;
    if (temporalLayerId != null) e.temporalLayerId = temporalLayerId;
    var f = flags | (forceKeyframe ? Vp8EncodeFlags.forceKeyframe : 0);

    // pick_quickcompress_mode.
    if (e.ctxOxcf.mode != _modeRealtime) {
      e.ctxOxcf.mode = _modeRealtime;
      e.changeConfig(e.ctxOxcf);
    }
    if (f == 0) f = e.controlFrameFlags;
    e.controlFrameFlags = 0;
    e.setReferenceAndUpdate(f);
    if (e.kfMode == 1 && e.kfMinDist == cfg.kfMaxDist) {
      if (++e.fixedKfCntr > e.kfMinDist) {
        f |= _eflagForceKf;
        e.fixedKfCntr = 1;
      }
    }
    final libFlags = (f & _eflagForceKf) != 0 ? _frameflagsKey : 0;
    if (!e.ptsOffsetInitialized) {
      e.ptsOffset = p;
      e.ptsOffsetInitialized = true;
    }
    if (p < e.ptsOffset) throw ArgumentError('pts is smaller than initial pts');
    final rel = p - e.ptsOffset;
    final ts = rel * e.timestampRatioNum ~/ e.timestampRatioDen;
    final te = (rel + duration) * e.timestampRatioNum ~/ e.timestampRatioDen;
    e.copyAndExtendSource(y, u, v, ys, uvs, cfg.width, cfg.height);
    final out = e.getCompressedData(ts, te, libFlags);
    _lastLayer = e.currentLayer;
    return out ?? Uint8List(0);
  }

  /// The temporal layer of the last encoded (or dropped) frame.
  int get lastTemporalLayerId => _lastLayer;

  /// VP8E_SET_FRAME_FLAGS: flags for the next [encode] called with no
  /// flags; applied immediately as libvpx does.
  void setFrameFlags(int flags) {
    _e.controlFrameFlags = flags;
    _e.setReferenceAndUpdate(flags);
  }

  /// Applies a new configuration (vpx_codec_enc_config_set). The frame
  /// size, profile and controls cannot change.
  void setConfig(Vp8EncoderConfig cfg) {
    cfg.validate();
    if (cfg.width != _cfg.width ||
        cfg.height != _cfg.height ||
        cfg.profile != _cfg.profile ||
        cfg.timebaseNum != _cfg.timebaseNum ||
        cfg.timebaseDen != _cfg.timebaseDen) {
      throw ArgumentError('frame size, profile and time base are fixed');
    }
    _cfg
      ..targetBitrateKbps = cfg.targetBitrateKbps
      ..rateControl = cfg.rateControl
      ..errorResilient = cfg.errorResilient
      ..dropFrameThreshold = cfg.dropFrameThreshold
      ..undershootPct = cfg.undershootPct
      ..overshootPct = cfg.overshootPct
      ..bufferSizeMs = cfg.bufferSizeMs
      ..bufferInitialSizeMs = cfg.bufferInitialSizeMs
      ..bufferOptimalSizeMs = cfg.bufferOptimalSizeMs
      ..minQuantizer = cfg.minQuantizer
      ..maxQuantizer = cfg.maxQuantizer
      ..tsNumberLayers = cfg.tsNumberLayers
      ..tsTargetBitrate = List<int>.of(cfg.tsTargetBitrate)
      ..tsRateDecimator = List<int>.of(cfg.tsRateDecimator)
      ..tsPeriodicity = cfg.tsPeriodicity
      ..tsLayerId = List<int>.of(cfg.tsLayerId);
    _e.ctxOxcf = _cfg._toOxcf();
    _e.changeConfig(_e.ctxOxcf);
  }

  /// Changes the target bitrate (kbit/s); with temporal layers pass the
  /// cumulative per-layer bitrates in [layerKbps].
  void setBitrate(int kbps, {List<int>? layerKbps}) {
    final c = _cfg.copy()..targetBitrateKbps = kbps;
    if (layerKbps != null) c.tsTargetBitrate = List<int>.of(layerKbps);
    setConfig(c);
  }

  /// The reconstruction of the last encoded frame (cropped I420, Y then U
  /// then V), for tests.
  Uint8List debugRecon() {
    final e = _e;
    final f = e.yv12Fb[e.newFbIdx];
    final w = _cfg.width, h = _cfg.height;
    final cw = (w + 1) >> 1, ch = (h + 1) >> 1;
    final out = Uint8List(w * h + 2 * cw * ch);
    var o = 0;
    for (var r = 0; r < h; r++, o += w) {
      out.setRange(o, o + w, f.buf, f.yOff + r * f.yStride);
    }
    for (final p in [f.uOff, f.vOff]) {
      for (var r = 0; r < ch; r++, o += cw) {
        out.setRange(o, o + cw, f.buf, p + r * f.uvStride);
      }
    }
    return out;
  }

  /// Internal state in the layout of `ref_vp8_enc_info` (test shim).
  List<int> debugInfo() {
    final e = _e;
    return [
      e.lastFrameType, e.baseQindex, e.filterLevel, e.thisFrameTarget, //
      e.projectedFrameSize, _i32(e.bufferLevel), _i32(e.bitsOffTarget),
      e.activeWorstQuality, e.activeBestQuality,
      (e.rateCorrectionFactor * 1000000).truncate(),
      (e.keyFrameRateCorrectionFactor * 1000000).truncate(),
      e.speed, e.currentVideoFrame, e.framesSinceKey, e.segmentationEnabled,
      e.probSkipFalse, e.probIntraCoded, e.probLastCoded, e.probGfCoded,
      e.lstFbIdx, e.gldFbIdx, e.altFbIdx, e.currentLayer, e.perFrameBandwidth,
      e.avPerFrameBandwidth, e.niAvQi, e.avgFrameQindex,
      e.cyclicRefreshModeIndex, e.zeromvCount, e.framesTillGfUpdateDue,
      e.gfActiveCount, e.sharpnessLevel, e.decimationFactor, e.skipTrueCount,
      e.errorperbit, e.rdmultFrame, (e.framerate * 1000).truncate(),
      e.closestReferenceFrame, e.refFrameFlags, e.temporalPatternCounter,
      (e.gfRateCorrectionFactor * 1000000).truncate(), e.y2dcDeltaQ,
      e.uvdcDeltaQ, e.lastSkipFalseProbs[0],
    ];
  }

  /// Mode info (8 ints per macroblock: mode, uv mode, reference, mv row,
  /// mv col, skip, segment, partitioning) in the layout of
  /// `ref_vp8_enc_mode_info`.
  Int32List debugModeInfo() {
    final e = _e;
    final out = Int32List(e.mbRows * e.mbCols * 8);
    var k = 0;
    for (var r = 0; r < e.mbRows; r++) {
      for (var c = 0; c < e.mbCols; c++) {
        final m = (r + 1) * e.miStride + c + 1;
        out[k++] = e.miMode[m];
        out[k++] = e.miUvMode[m];
        out[k++] = e.miRefFrame[m];
        out[k++] = e.miMvRow[m];
        out[k++] = e.miMvCol[m];
        out[k++] = e.miMbSkipCoeff[m];
        out[k++] = e.miSegmentId[m];
        out[k++] = e.miPartitioning[m];
      }
    }
    return out;
  }
}
