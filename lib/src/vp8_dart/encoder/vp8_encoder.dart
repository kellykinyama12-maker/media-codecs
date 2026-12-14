// Vendored from dart_vp8; upstream style kept.
// ignore_for_file: unnecessary_non_null_assertion, unused_local_variable, prefer_initializing_formals

// High-level VP8 encoder API.
//
// Wraps `encodeKeyframe` / `encodeInterFrame` with:
//   * Keyframe-interval bookkeeping (`keyframeInterval` frames between
//     intra frames, plus on-demand via `forceKey`).
//   * Reference-frame buffer management (since the encoder writes
//     `refresh_last`/`refresh_golden`/`refresh_altref` = 1 on every
//     inter frame, all three slots track the most recent reconstruction).
//   * A naive per-MB mode decision: integer-pel SAD search vs zero-MV,
//     pick whichever has the lower SAD with a small bias toward
//     ZEROMV (cheaper to encode).
//
// Width/height must be multiples of 16. Source planes must be tightly
// packed (Y stride == width, UV stride == width/2); they may be larger
// (caller-provided strides are honored).

import 'dart:typed_data';
import 'dart:math' as math;

import '../intra_pred.dart' show dcPred;
import '../mode_info.dart';
import '../mv.dart';
import '../ref_frame.dart';
import '../constants/mode_mv_probs.dart'
    show defaultMvContext, kfYModeProb, kfUvModeProb;
import 'frame_writer.dart';
import 'inter_mode_rate.dart';
import 'parallel_motion.dart';
import 'precoded_mbs.dart';
import 'motion_search.dart';
import 'mv_cost.dart' show mvBitCost;
import 'rate_control.dart';
import 'rd_consts.dart';
import 'temporal_denoiser.dart';

class EncodedVp8Frame {
  EncodedVp8Frame({
    required this.bytes,
    required this.isKey,
    required this.reconY,
    required this.reconU,
    required this.reconV,
    required this.yStride,
    required this.uvStride,
    this.isDropped = false,
    this.stats,
  });
  final Uint8List bytes;
  final bool isKey;
  final Uint8List reconY;
  final Uint8List reconU;
  final Uint8List reconV;
  final int yStride;
  final int uvStride;

  /// True when the rate controller decided to skip encoding this frame
  /// (CBR overshoot drop). `bytes` is empty; the receiver should keep
  /// displaying the previous successfully-decoded frame.
  final bool isDropped;

  /// Per-frame encoder telemetry. Always populated except on dropped
  /// frames (where it stays null because no MBs were encoded).
  final Vp8FrameStats? stats;
}

/// Per-frame encoder telemetry surfaced on [EncodedVp8Frame.stats].
/// Useful for VC operations (bitrate dashboards, ABR drivers, etc.)
/// and for unit tests that need to assert on encoder decisions.
class Vp8FrameStats {
  Vp8FrameStats({
    required this.frameIndex,
    required this.isKeyframe,
    required this.qi,
    required this.filterLevel,
    required this.totalMbCount,
    required this.intraMbCount,
    required this.zeroMvMbCount,
    required this.nearestMvMbCount,
    required this.nearMvMbCount,
    required this.newMvMbCount,
    required this.newMvLastMbCount,
    required this.newMvGoldenMbCount,
    required this.newMvAltrefMbCount,
    required this.goldenRefMbCount,
    required this.altrefRefMbCount,
    required this.denoisedMbCount,
    required this.staticShortCircuitMbCount,
    required this.bytesEmitted,
    required this.meanAbsMvQuarterPel,
    required this.maxAbsMvQuarterPel,
    required this.encodeDurationMicros,
    required this.psnrY,
  });

  /// 0-based sequence number of this frame within the encoder's
  /// lifetime (since construction or last [Vp8Encoder.reset]).
  /// Dropped frames do NOT advance this counter, so consecutive
  /// emitted frames are always contiguous (`prev.frameIndex + 1`).
  final int frameIndex;

  /// True iff this frame was encoded as a keyframe (mirrors
  /// [EncodedVp8Frame.isKey]; convenient when only the stats object
  /// is retained, e.g. by a metrics sink).
  final bool isKeyframe;

  /// Final quantizer index actually used to encode this frame.
  final int qi;

  /// In-loop deblocking filter level emitted in the frame header.
  final int filterLevel;

  /// Total number of MBs in the frame (`(width>>4) * (height>>4)`).
  final int totalMbCount;

  /// MBs coded as intra (DC_PRED). On keyframes this equals
  /// [totalMbCount]; on inter frames it counts the cyclic-intra-refresh
  /// MBs forced by [Vp8Encoder.cyclicRefreshPercent].
  final int intraMbCount;

  /// MBs coded as inter (= [totalMbCount] - [intraMbCount]). Always 0
  /// on keyframes.
  int get interMbCount => totalMbCount - intraMbCount;

  final int zeroMvMbCount;
  final int nearestMvMbCount;
  final int nearMvMbCount;
  final int newMvMbCount;

  /// Subset of [newMvMbCount] whose final ref is LAST. The three
  /// `newMv{Last,Golden,Altref}MbCount` fields sum to [newMvMbCount].
  final int newMvLastMbCount;

  /// Subset of [newMvMbCount] whose final ref is GOLDEN.
  final int newMvGoldenMbCount;

  /// Subset of [newMvMbCount] whose final ref is ALTREF.
  final int newMvAltrefMbCount;

  /// MBs whose final pick references the GOLDEN reconstruction
  /// (via [Vp8Encoder.tryGoldenZeroMv] / [tryGoldenNewMv]).
  final int goldenRefMbCount;

  /// MBs whose final pick references the ALTREF reconstruction
  /// (via [Vp8Encoder.tryAltrefZeroMv]). ALTREF is a long-term
  /// recovery anchor distinct from GOLDEN.
  final int altrefRefMbCount;

  /// MBs blended toward the previous reconstruction by the temporal
  /// denoiser this frame. 0 on keyframes (no reference yet).
  final int denoisedMbCount;

  /// MBs whose per-MB decision was short-circuited to LAST-ZEROMV by
  /// [Vp8Encoder.staticMbSadThreshold] (saving motion search + GOLDEN
  /// evaluation work). 0 on keyframes.
  final int staticShortCircuitMbCount;

  /// Size of the encoded frame in bytes (== `EncodedVp8Frame.bytes.length`).
  /// Exposed in stats so dashboards / loggers can consume one struct
  /// rather than touching the byte buffer.
  final int bytesEmitted;

  /// Mean of `max(|mv.row|, |mv.col|)` across non-intra MBs this
  /// frame, in 1/4-pel units (the native VP8 MV resolution). 0 when
  /// every MB is intra or on keyframes. Useful as a cheap proxy for
  /// motion intensity in ABR / activity dashboards.
  final double meanAbsMvQuarterPel;

  /// Maximum of `max(|mv.row|, |mv.col|)` across non-intra MBs this
  /// frame, in 1/4-pel units. 0 when every MB is intra or on
  /// keyframes.
  final int maxAbsMvQuarterPel;

  /// Wall-clock time spent inside [Vp8Encoder.encodeFrame] producing
  /// this frame, measured by a monotonic [Stopwatch] in microseconds.
  /// Includes motion search, entropy coding, in-loop filter --
  /// everything between the input planes and the returned bitstream.
  /// 0 for dropped frames (which never reach this point).
  final int encodeDurationMicros;

  /// Peak signal-to-noise ratio of the reconstructed Y plane vs the
  /// source Y plane, in dB. Capped at 99.0 for an exact match
  /// (avoiding the infinity from MSE==0). A pure-Dart cheap proxy
  /// for visual quality; useful in ABR drivers and regression
  /// dashboards. U/V are not measured. 0 when [Vp8Encoder.computePsnr] is
  /// false.
  final double psnrY;

  /// JSON-friendly snapshot of every field. Useful for log lines,
  /// metrics exporters, and golden tests. All numeric values are
  /// plain [num]s.
  Map<String, num> toMap() => {
        'frameIndex': frameIndex,
        'isKeyframe': isKeyframe ? 1 : 0,
        'qi': qi,
        'filterLevel': filterLevel,
        'totalMbCount': totalMbCount,
        'intraMbCount': intraMbCount,
        'zeroMvMbCount': zeroMvMbCount,
        'nearestMvMbCount': nearestMvMbCount,
        'nearMvMbCount': nearMvMbCount,
        'newMvMbCount': newMvMbCount,
        'newMvLastMbCount': newMvLastMbCount,
        'newMvGoldenMbCount': newMvGoldenMbCount,
        'newMvAltrefMbCount': newMvAltrefMbCount,
        'goldenRefMbCount': goldenRefMbCount,
        'altrefRefMbCount': altrefRefMbCount,
        'denoisedMbCount': denoisedMbCount,
        'staticShortCircuitMbCount': staticShortCircuitMbCount,
        'bytesEmitted': bytesEmitted,
        'meanAbsMvQuarterPel': meanAbsMvQuarterPel,
        'maxAbsMvQuarterPel': maxAbsMvQuarterPel,
        'encodeDurationMicros': encodeDurationMicros,
        'psnrY': psnrY,
      };
}

/// Lifetime-cumulative encoder telemetry. Updated after every
/// non-dropped frame (with `droppedFrames` bumped on drops). Cleared
/// by [Vp8Encoder.reset]. Read-only from outside the encoder.
class Vp8CumulativeStats {
  Vp8CumulativeStats({this.rollingWindowFrames = 0})
      : assert(rollingWindowFrames >= 0, 'rollingWindowFrames must be >= 0'),
        _ringBytes = List<int>.filled(rollingWindowFrames, 0, growable: false),
        _ringMicros = List<int>.filled(rollingWindowFrames, 0, growable: false),
        _ringPsnr =
            List<double>.filled(rollingWindowFrames, 0.0, growable: false);

  /// Size of the rolling-stats ring buffer (0 = rolling stats
  /// disabled; all `rolling*` getters return 0.0). Configured via
  /// [Vp8Encoder.rollingWindowFrames].
  final int rollingWindowFrames;
  final List<int> _ringBytes;
  final List<int> _ringMicros;
  final List<double> _ringPsnr;
  int _ringHead = 0;
  int _ringFill = 0;

  int _framesEncoded = 0;
  int _keyframes = 0;
  int _droppedFrames = 0;
  int _bytesEmitted = 0;
  int _keyframeBytes = 0;
  int _interframeBytes = 0;
  int _intraMbs = 0;
  int _goldenRefMbs = 0;
  int _altrefRefMbs = 0;
  int _newMvLastMbs = 0;
  int _newMvGoldenMbs = 0;
  int _newMvAltrefMbs = 0;
  int _staticShortCircuitMbs = 0;
  int _denoisedMbs = 0;
  int _totalMbs = 0;
  int _zeroMvMbs = 0;
  int _nearestMvMbs = 0;
  int _nearMvMbs = 0;
  double _meanAbsMvSum = 0.0;
  int _lifetimeMaxAbsMvQuarterPel = 0;
  int _totalEncodeMicros = 0;
  double _psnrYSum = 0.0;
  int _qiSum = 0;
  int _minFrameQi = 0;
  int _maxFrameQi = 0;
  int _filterLevelSum = 0;
  int _minFrameFilterLevel = 0;
  int _maxFrameFilterLevel = 0;
  int _maxFrameBytes = 0;
  int _minFrameBytes = 0;
  int _maxEncodeMicros = 0;
  double _minPsnrY = 0.0;
  double _maxPsnrY = 0.0;

  /// Number of non-dropped frames encoded since construction / last
  /// reset.
  int get framesEncoded => _framesEncoded;
  int get keyframes => _keyframes;

  /// Lifetime count of non-dropped non-keyframe frames
  /// (= [framesEncoded] - [keyframes]).
  int get interframes => _framesEncoded - _keyframes;
  int get droppedFrames => _droppedFrames;
  int get bytesEmitted => _bytesEmitted;

  /// Sum of [Vp8FrameStats.bytesEmitted] across all keyframes.
  int get keyframeBytes => _keyframeBytes;

  /// Sum of [Vp8FrameStats.bytesEmitted] across all non-keyframe
  /// frames (= [bytesEmitted] - [keyframeBytes]).
  int get interframeBytes => _interframeBytes;

  /// Mean keyframe byte size (0.0 if no keyframes have been emitted).
  double get meanKeyframeBytes =>
      _keyframes == 0 ? 0.0 : _keyframeBytes / _keyframes;

  /// Mean interframe byte size (0.0 if no interframes have been emitted).
  double get meanInterframeBytes =>
      interframes == 0 ? 0.0 : _interframeBytes / interframes;

  /// Fraction of all attempted frames that were dropped by the rate
  /// controller, expressed as a percent (0.0 .. 100.0). The denominator
  /// is `framesEncoded + droppedFrames`. 0.0 when no frames have been
  /// attempted yet.
  double get dropRatePercent {
    final attempted = _framesEncoded + _droppedFrames;
    return attempted == 0 ? 0.0 : 100.0 * _droppedFrames / attempted;
  }

  /// Keyframes as a percentage of all non-dropped encoded frames
  /// (0.0 .. 100.0). 0.0 when no frames have been encoded.
  double get keyframeRatePercent =>
      _framesEncoded == 0 ? 0.0 : 100.0 * _keyframes / _framesEncoded;

  /// [keyframeBytes] as a percentage of [bytesEmitted] (0.0 .. 100.0).
  /// 0.0 when no bytes have been emitted yet.
  double get keyframeBytesPercent =>
      _bytesEmitted == 0 ? 0.0 : 100.0 * _keyframeBytes / _bytesEmitted;

  /// [interframeBytes] as a percentage of [bytesEmitted] (0.0 .. 100.0).
  /// 0.0 when no bytes have been emitted yet.
  double get interframeBytesPercent =>
      _bytesEmitted == 0 ? 0.0 : 100.0 * _interframeBytes / _bytesEmitted;

  int get intraMbs => _intraMbs;
  int get goldenRefMbs => _goldenRefMbs;
  int get altrefRefMbs => _altrefRefMbs;

  /// Lifetime totals of [Vp8FrameStats.newMvLastMbCount] /
  /// `newMvGoldenMbCount` / `newMvAltrefMbCount` across all encoded
  /// frames. Their sum equals the lifetime NEWMV-MB total.
  int get newMvLastMbs => _newMvLastMbs;
  int get newMvGoldenMbs => _newMvGoldenMbs;
  int get newMvAltrefMbs => _newMvAltrefMbs;
  int get staticShortCircuitMbs => _staticShortCircuitMbs;

  /// Lifetime total of [Vp8FrameStats.totalMbCount] across all
  /// non-dropped frames. Acts as the denominator for all the
  /// `*MbsPercent` getters; equals `framesEncoded * mbsPerFrame`
  /// for a fixed-resolution stream.
  int get totalMbs => _totalMbs;

  /// [intraMbs] as a percentage of [totalMbs] (0.0 .. 100.0).
  /// 0.0 when no frames have been encoded.
  double get intraMbsPercent =>
      _totalMbs == 0 ? 0.0 : 100.0 * _intraMbs / _totalMbs;

  /// [goldenRefMbs] as a percentage of [totalMbs] (0.0 .. 100.0).
  double get goldenRefMbsPercent =>
      _totalMbs == 0 ? 0.0 : 100.0 * _goldenRefMbs / _totalMbs;

  /// [altrefRefMbs] as a percentage of [totalMbs] (0.0 .. 100.0).
  double get altrefRefMbsPercent =>
      _totalMbs == 0 ? 0.0 : 100.0 * _altrefRefMbs / _totalMbs;

  /// [newMvLastMbs] as a percentage of [totalMbs] (0.0 .. 100.0).
  double get newMvLastMbsPercent =>
      _totalMbs == 0 ? 0.0 : 100.0 * _newMvLastMbs / _totalMbs;

  /// [newMvGoldenMbs] as a percentage of [totalMbs] (0.0 .. 100.0).
  double get newMvGoldenMbsPercent =>
      _totalMbs == 0 ? 0.0 : 100.0 * _newMvGoldenMbs / _totalMbs;

  /// [newMvAltrefMbs] as a percentage of [totalMbs] (0.0 .. 100.0).
  double get newMvAltrefMbsPercent =>
      _totalMbs == 0 ? 0.0 : 100.0 * _newMvAltrefMbs / _totalMbs;

  /// [staticShortCircuitMbs] as a percentage of [totalMbs] (0.0 .. 100.0).
  double get staticShortCircuitMbsPercent =>
      _totalMbs == 0 ? 0.0 : 100.0 * _staticShortCircuitMbs / _totalMbs;

  /// Lifetime total of [Vp8FrameStats.denoisedMbCount] across all
  /// encoded frames (MBs whose source was replaced by the spatio-temporal
  /// denoiser before being fed to the encoder).
  int get denoisedMbs => _denoisedMbs;

  /// [denoisedMbs] as a percentage of [totalMbs] (0.0 .. 100.0).
  double get denoisedMbsPercent =>
      _totalMbs == 0 ? 0.0 : 100.0 * _denoisedMbs / _totalMbs;

  /// Lifetime count of inter-coded MBs (= [totalMbs] - [intraMbs]).
  int get interMbs => _totalMbs - _intraMbs;

  /// [interMbs] as a percentage of [totalMbs] (0.0 .. 100.0). Always
  /// equals `100.0 - intraMbsPercent` once any frame has been encoded.
  double get interMbsPercent =>
      _totalMbs == 0 ? 0.0 : 100.0 * interMbs / _totalMbs;

  /// Lifetime totals of [Vp8FrameStats.zeroMvMbCount] /
  /// `nearestMvMbCount` / `nearMvMbCount` across all encoded frames.
  int get zeroMvMbs => _zeroMvMbs;
  int get nearestMvMbs => _nearestMvMbs;
  int get nearMvMbs => _nearMvMbs;

  /// [zeroMvMbs] as a percentage of [totalMbs] (0.0 .. 100.0).
  double get zeroMvMbsPercent =>
      _totalMbs == 0 ? 0.0 : 100.0 * _zeroMvMbs / _totalMbs;

  /// [nearestMvMbs] as a percentage of [totalMbs] (0.0 .. 100.0).
  double get nearestMvMbsPercent =>
      _totalMbs == 0 ? 0.0 : 100.0 * _nearestMvMbs / _totalMbs;

  /// [nearMvMbs] as a percentage of [totalMbs] (0.0 .. 100.0).
  double get nearMvMbsPercent =>
      _totalMbs == 0 ? 0.0 : 100.0 * _nearMvMbs / _totalMbs;

  /// Arithmetic mean of [Vp8FrameStats.meanAbsMvQuarterPel] across all
  /// encoded frames (0.0 with no frames yet). Quarter-pel units.
  double get meanFrameMeanAbsMvQuarterPel =>
      _framesEncoded == 0 ? 0.0 : _meanAbsMvSum / _framesEncoded;

  /// Largest [Vp8FrameStats.maxAbsMvQuarterPel] seen since the last
  /// reset, or 0 with no frames yet. Quarter-pel units.
  int get lifetimeMaxAbsMvQuarterPel => _lifetimeMaxAbsMvQuarterPel;

  /// Cumulative wall-clock microseconds spent encoding (sum of
  /// [Vp8FrameStats.encodeDurationMicros]). Useful to derive a
  /// long-running average encode FPS = `framesEncoded * 1e6 /
  /// totalEncodeMicros`.
  int get totalEncodeMicros => _totalEncodeMicros;

  /// Mean per-frame encode time in microseconds, or 0.0 when no
  /// frames have been encoded yet.
  double get meanEncodeMicros =>
      _framesEncoded == 0 ? 0.0 : _totalEncodeMicros / _framesEncoded;

  /// Mean encoded bytes per non-dropped frame, or 0.0 when no
  /// frames have been encoded yet.
  double get meanFrameBytes =>
      _framesEncoded == 0 ? 0.0 : _bytesEmitted / _framesEncoded;

  /// Arithmetic mean of [Vp8FrameStats.psnrY] across all encoded
  /// frames, or 0.0 when no frames have been encoded yet. Capped
  /// values (99.0 for an exact match) are included verbatim.
  double get meanPsnrY =>
      _framesEncoded == 0 ? 0.0 : _psnrYSum / _framesEncoded;

  /// Arithmetic mean of [Vp8FrameStats.qi] across all encoded frames
  /// (0.0 when no frames have been encoded yet). Reflects the
  /// per-frame QI actually used (after clamps / rate controller).
  double get meanFrameQi => _framesEncoded == 0 ? 0.0 : _qiSum / _framesEncoded;

  /// Smallest [Vp8FrameStats.qi] seen since the last reset, or 0 with
  /// no frames yet.
  int get minFrameQi => _minFrameQi;

  /// Largest [Vp8FrameStats.qi] seen since the last reset, or 0 with
  /// no frames yet.
  int get maxFrameQi => _maxFrameQi;

  /// Arithmetic mean of [Vp8FrameStats.filterLevel] across all encoded
  /// frames (0.0 when no frames have been encoded yet).
  double get meanFrameFilterLevel =>
      _framesEncoded == 0 ? 0.0 : _filterLevelSum / _framesEncoded;

  /// Smallest [Vp8FrameStats.filterLevel] seen since the last reset, or
  /// 0 with no frames yet.
  int get minFrameFilterLevel => _minFrameFilterLevel;

  /// Largest [Vp8FrameStats.filterLevel] seen since the last reset, or
  /// 0 with no frames yet.
  int get maxFrameFilterLevel => _maxFrameFilterLevel;

  /// Largest single-frame encoded size in bytes seen since the last
  /// reset, or 0 with no frames yet.
  int get maxFrameBytes => _maxFrameBytes;

  /// Smallest single-frame encoded size in bytes seen since the last
  /// reset, or 0 with no frames yet.
  int get minFrameBytes => _minFrameBytes;

  /// Largest single-frame encode time in microseconds seen since the
  /// last reset, or 0 with no frames yet.
  int get maxEncodeMicros => _maxEncodeMicros;

  /// Smallest [Vp8FrameStats.psnrY] seen since the last reset, or
  /// 0.0 with no frames yet.
  double get minPsnrY => _minPsnrY;

  /// Largest [Vp8FrameStats.psnrY] seen since the last reset, or
  /// 0.0 with no frames yet.
  double get maxPsnrY => _maxPsnrY;

  /// Effective long-running encoder throughput in frames per second
  /// (= `framesEncoded * 1e6 / totalEncodeMicros`). 0.0 when no
  /// frames have been encoded or every recorded frame ran in zero
  /// microseconds (Stopwatch granularity floor).
  double get runningEncodeFps =>
      _totalEncodeMicros == 0 ? 0.0 : _framesEncoded * 1e6 / _totalEncodeMicros;

  /// Derived estimate of the steady-state output bitrate in bits/sec,
  /// assuming the supplied [framerate] (since dropped frames are
  /// excluded from [bytesEmitted] / [framesEncoded], pass the source
  /// framerate -- not the post-drop output rate). Returns 0.0 when
  /// no frames have been encoded yet. [framerate] must be > 0.
  double estimatedBitrateBps({required double framerate}) {
    if (framerate <= 0) {
      throw ArgumentError('framerate must be > 0 (got $framerate)');
    }
    if (_framesEncoded == 0) return 0.0;
    return (_bytesEmitted * 8.0 * framerate) / _framesEncoded;
  }

  /// Number of frames currently held in the rolling-stats ring buffer
  /// (`min(framesEncoded, rollingWindowFrames)`). 0 when rolling stats
  /// are disabled (`rollingWindowFrames == 0`).
  int get rollingWindowFill => _ringFill;

  /// Mean of [Vp8FrameStats.bytesEmitted] across the most recent
  /// up to [rollingWindowFrames] non-dropped frames. 0.0 when rolling
  /// stats are disabled or no frames have been encoded yet.
  double get rollingMeanFrameBytes {
    if (_ringFill == 0) return 0.0;
    var sum = 0;
    for (var i = 0; i < _ringFill; i++) {
      sum += _ringBytes[i];
    }
    return sum / _ringFill;
  }

  /// Mean of [Vp8FrameStats.encodeDurationMicros] across the most
  /// recent up to [rollingWindowFrames] non-dropped frames. 0.0 when
  /// rolling stats are disabled or no frames have been encoded yet.
  double get rollingMeanEncodeMicros {
    if (_ringFill == 0) return 0.0;
    var sum = 0;
    for (var i = 0; i < _ringFill; i++) {
      sum += _ringMicros[i];
    }
    return sum / _ringFill;
  }

  /// Mean of [Vp8FrameStats.psnrY] across the most recent up to
  /// [rollingWindowFrames] non-dropped frames. 0.0 when rolling stats
  /// are disabled or no frames have been encoded yet.
  double get rollingMeanPsnrY {
    if (_ringFill == 0) return 0.0;
    var sum = 0.0;
    for (var i = 0; i < _ringFill; i++) {
      sum += _ringPsnr[i];
    }
    return sum / _ringFill;
  }

  /// Throughput (frames/sec) computed over the rolling window:
  /// `rollingWindowFill * 1e6 / sum(encodeMicros over the window)`.
  /// 0.0 when rolling stats are disabled, the window is empty, or
  /// every recorded micros value in the window is zero.
  double get rollingEncodeFps {
    if (_ringFill == 0) return 0.0;
    var sum = 0;
    for (var i = 0; i < _ringFill; i++) {
      sum += _ringMicros[i];
    }
    if (sum == 0) return 0.0;
    return _ringFill * 1e6 / sum;
  }

  /// Derived rolling-window bitrate estimate (bits/sec) using the
  /// supplied [framerate], analogous to [estimatedBitrateBps] but
  /// computed only over the most recent [rollingWindowFrames]
  /// non-dropped frames. 0.0 when rolling stats are disabled or the
  /// window is empty. [framerate] must be > 0.
  double rollingEstimatedBitrateBps({required double framerate}) {
    if (framerate <= 0) {
      throw ArgumentError('framerate must be > 0 (got $framerate)');
    }
    if (_ringFill == 0) return 0.0;
    var sum = 0;
    for (var i = 0; i < _ringFill; i++) {
      sum += _ringBytes[i];
    }
    return (sum * 8.0 * framerate) / _ringFill;
  }

  /// Linear-interpolation percentile (`q` in `[0, 100]`) of
  /// [Vp8FrameStats.bytesEmitted] over the most recent up to
  /// [rollingWindowFrames] non-dropped frames. Returns 0.0 when
  /// rolling stats are disabled or the window is empty. Uses the
  /// standard "linear interpolation between closest ranks" definition:
  /// rank = q/100 * (n-1).
  double percentileFrameBytes(double q) {
    _validatePercentile(q);
    if (_ringFill == 0) return 0.0;
    final s = List<int>.generate(_ringFill, (i) => _ringBytes[i])..sort();
    return _interpPercentileInt(s, q);
  }

  /// Linear-interpolation percentile (`q` in `[0, 100]`) of
  /// [Vp8FrameStats.encodeDurationMicros] over the most recent
  /// rolling window. Returns 0.0 when rolling stats are disabled or
  /// the window is empty.
  double percentileEncodeMicros(double q) {
    _validatePercentile(q);
    if (_ringFill == 0) return 0.0;
    final s = List<int>.generate(_ringFill, (i) => _ringMicros[i])..sort();
    return _interpPercentileInt(s, q);
  }

  /// Linear-interpolation percentile (`q` in `[0, 100]`) of
  /// [Vp8FrameStats.psnrY] over the most recent rolling window.
  /// Returns 0.0 when rolling stats are disabled or the window is
  /// empty.
  double percentilePsnrY(double q) {
    _validatePercentile(q);
    if (_ringFill == 0) return 0.0;
    final s = List<double>.generate(_ringFill, (i) => _ringPsnr[i])..sort();
    return _interpPercentileDouble(s, q);
  }

  static void _validatePercentile(double q) {
    if (q.isNaN || q < 0.0 || q > 100.0) {
      throw ArgumentError('percentile q must be in [0, 100] (got $q)');
    }
  }

  static double _interpPercentileInt(List<int> sorted, double q) {
    final n = sorted.length;
    if (n == 1) return sorted[0].toDouble();
    final rank = (q / 100.0) * (n - 1);
    final lo = rank.floor();
    final hi = rank.ceil();
    if (lo == hi) return sorted[lo].toDouble();
    final frac = rank - lo;
    return sorted[lo] + frac * (sorted[hi] - sorted[lo]);
  }

  static double _interpPercentileDouble(List<double> sorted, double q) {
    final n = sorted.length;
    if (n == 1) return sorted[0];
    final rank = (q / 100.0) * (n - 1);
    final lo = rank.floor();
    final hi = rank.ceil();
    if (lo == hi) return sorted[lo];
    final frac = rank - lo;
    return sorted[lo] + frac * (sorted[hi] - sorted[lo]);
  }

  void _accumulate(Vp8FrameStats s, {required bool isKey}) {
    _framesEncoded += 1;
    if (isKey) _keyframes += 1;
    _bytesEmitted += s.bytesEmitted;
    if (isKey) {
      _keyframeBytes += s.bytesEmitted;
    } else {
      _interframeBytes += s.bytesEmitted;
    }
    _intraMbs += s.intraMbCount;
    _goldenRefMbs += s.goldenRefMbCount;
    _altrefRefMbs += s.altrefRefMbCount;
    _newMvLastMbs += s.newMvLastMbCount;
    _newMvGoldenMbs += s.newMvGoldenMbCount;
    _newMvAltrefMbs += s.newMvAltrefMbCount;
    _staticShortCircuitMbs += s.staticShortCircuitMbCount;
    _denoisedMbs += s.denoisedMbCount;
    _totalMbs += s.totalMbCount;
    _zeroMvMbs += s.zeroMvMbCount;
    _nearestMvMbs += s.nearestMvMbCount;
    _nearMvMbs += s.nearMvMbCount;
    _meanAbsMvSum += s.meanAbsMvQuarterPel;
    if (s.maxAbsMvQuarterPel > _lifetimeMaxAbsMvQuarterPel) {
      _lifetimeMaxAbsMvQuarterPel = s.maxAbsMvQuarterPel;
    }
    _totalEncodeMicros += s.encodeDurationMicros;
    _psnrYSum += s.psnrY;
    _qiSum += s.qi;
    _filterLevelSum += s.filterLevel;
    if (_framesEncoded == 1) {
      _maxFrameBytes = s.bytesEmitted;
      _minFrameBytes = s.bytesEmitted;
      _maxEncodeMicros = s.encodeDurationMicros;
      _minPsnrY = s.psnrY;
      _maxPsnrY = s.psnrY;
      _minFrameQi = s.qi;
      _maxFrameQi = s.qi;
      _minFrameFilterLevel = s.filterLevel;
      _maxFrameFilterLevel = s.filterLevel;
    } else {
      if (s.bytesEmitted > _maxFrameBytes) _maxFrameBytes = s.bytesEmitted;
      if (s.bytesEmitted < _minFrameBytes) _minFrameBytes = s.bytesEmitted;
      if (s.encodeDurationMicros > _maxEncodeMicros) {
        _maxEncodeMicros = s.encodeDurationMicros;
      }
      if (s.psnrY < _minPsnrY) _minPsnrY = s.psnrY;
      if (s.psnrY > _maxPsnrY) _maxPsnrY = s.psnrY;
      if (s.qi < _minFrameQi) _minFrameQi = s.qi;
      if (s.qi > _maxFrameQi) _maxFrameQi = s.qi;
      if (s.filterLevel < _minFrameFilterLevel) {
        _minFrameFilterLevel = s.filterLevel;
      }
      if (s.filterLevel > _maxFrameFilterLevel) {
        _maxFrameFilterLevel = s.filterLevel;
      }
    }
    if (rollingWindowFrames > 0) {
      _ringBytes[_ringHead] = s.bytesEmitted;
      _ringMicros[_ringHead] = s.encodeDurationMicros;
      _ringPsnr[_ringHead] = s.psnrY;
      _ringHead = (_ringHead + 1) % rollingWindowFrames;
      if (_ringFill < rollingWindowFrames) _ringFill += 1;
    }
  }

  void _noteDrop() {
    _droppedFrames += 1;
  }

  /// Zero every counter, byte total, MB tally, distribution bound, and
  /// rolling-window sample in this snapshot. Does NOT touch the owning
  /// [Vp8Encoder]'s reference buffers or rate controller -- use
  /// [Vp8Encoder.reset] for that. Useful for ABR drivers that want a
  /// fresh per-segment telemetry view without forcing a keyframe.
  void resetStats() => _reset();

  void _reset() {
    _framesEncoded = 0;
    _keyframes = 0;
    _droppedFrames = 0;
    _bytesEmitted = 0;
    _keyframeBytes = 0;
    _interframeBytes = 0;
    _intraMbs = 0;
    _goldenRefMbs = 0;
    _altrefRefMbs = 0;
    _newMvLastMbs = 0;
    _newMvGoldenMbs = 0;
    _newMvAltrefMbs = 0;
    _staticShortCircuitMbs = 0;
    _denoisedMbs = 0;
    _totalMbs = 0;
    _zeroMvMbs = 0;
    _nearestMvMbs = 0;
    _nearMvMbs = 0;
    _meanAbsMvSum = 0.0;
    _lifetimeMaxAbsMvQuarterPel = 0;
    _totalEncodeMicros = 0;
    _psnrYSum = 0.0;
    _qiSum = 0;
    _minFrameQi = 0;
    _maxFrameQi = 0;
    _filterLevelSum = 0;
    _minFrameFilterLevel = 0;
    _maxFrameFilterLevel = 0;
    _maxFrameBytes = 0;
    _minFrameBytes = 0;
    _maxEncodeMicros = 0;
    _minPsnrY = 0.0;
    _maxPsnrY = 0.0;
    if (rollingWindowFrames > 0) {
      for (var i = 0; i < rollingWindowFrames; i++) {
        _ringBytes[i] = 0;
        _ringMicros[i] = 0;
        _ringPsnr[i] = 0.0;
      }
    }
    _ringHead = 0;
    _ringFill = 0;
  }

  /// JSON-friendly snapshot of every public counter / derived value.
  /// Useful for log lines, metrics exporters, and golden tests. All
  /// numeric values are plain [num]s.
  Map<String, num> toMap() => {
        'framesEncoded': _framesEncoded,
        'keyframes': _keyframes,
        'interframes': interframes,
        'droppedFrames': _droppedFrames,
        'bytesEmitted': _bytesEmitted,
        'keyframeBytes': _keyframeBytes,
        'interframeBytes': _interframeBytes,
        'meanKeyframeBytes': meanKeyframeBytes,
        'meanInterframeBytes': meanInterframeBytes,
        'dropRatePercent': dropRatePercent,
        'keyframeRatePercent': keyframeRatePercent,
        'keyframeBytesPercent': keyframeBytesPercent,
        'interframeBytesPercent': interframeBytesPercent,
        'intraMbs': _intraMbs,
        'goldenRefMbs': _goldenRefMbs,
        'altrefRefMbs': _altrefRefMbs,
        'newMvLastMbs': _newMvLastMbs,
        'newMvGoldenMbs': _newMvGoldenMbs,
        'newMvAltrefMbs': _newMvAltrefMbs,
        'staticShortCircuitMbs': _staticShortCircuitMbs,
        'denoisedMbs': _denoisedMbs,
        'totalMbs': _totalMbs,
        'intraMbsPercent': intraMbsPercent,
        'goldenRefMbsPercent': goldenRefMbsPercent,
        'altrefRefMbsPercent': altrefRefMbsPercent,
        'newMvLastMbsPercent': newMvLastMbsPercent,
        'newMvGoldenMbsPercent': newMvGoldenMbsPercent,
        'newMvAltrefMbsPercent': newMvAltrefMbsPercent,
        'staticShortCircuitMbsPercent': staticShortCircuitMbsPercent,
        'denoisedMbsPercent': denoisedMbsPercent,
        'interMbs': interMbs,
        'interMbsPercent': interMbsPercent,
        'zeroMvMbs': _zeroMvMbs,
        'nearestMvMbs': _nearestMvMbs,
        'nearMvMbs': _nearMvMbs,
        'zeroMvMbsPercent': zeroMvMbsPercent,
        'nearestMvMbsPercent': nearestMvMbsPercent,
        'nearMvMbsPercent': nearMvMbsPercent,
        'meanFrameMeanAbsMvQuarterPel': meanFrameMeanAbsMvQuarterPel,
        'lifetimeMaxAbsMvQuarterPel': _lifetimeMaxAbsMvQuarterPel,
        'totalEncodeMicros': _totalEncodeMicros,
        'meanEncodeMicros': meanEncodeMicros,
        'meanFrameBytes': meanFrameBytes,
        'meanPsnrY': meanPsnrY,
        'maxFrameBytes': _maxFrameBytes,
        'minFrameBytes': _minFrameBytes,
        'maxEncodeMicros': _maxEncodeMicros,
        'minPsnrY': _minPsnrY,
        'maxPsnrY': _maxPsnrY,
        'meanFrameQi': meanFrameQi,
        'minFrameQi': _minFrameQi,
        'maxFrameQi': _maxFrameQi,
        'meanFrameFilterLevel': meanFrameFilterLevel,
        'minFrameFilterLevel': _minFrameFilterLevel,
        'maxFrameFilterLevel': _maxFrameFilterLevel,
        'runningEncodeFps': runningEncodeFps,
        'rollingWindowFrames': rollingWindowFrames,
        'rollingWindowFill': _ringFill,
        'rollingMeanFrameBytes': rollingMeanFrameBytes,
        'rollingMeanEncodeMicros': rollingMeanEncodeMicros,
        'rollingMeanPsnrY': rollingMeanPsnrY,
        'rollingEncodeFps': rollingEncodeFps,
      };
}

class Vp8Encoder {
  Vp8Encoder({
    required this.width,
    required this.height,
    int qi = 24,
    int keyframeInterval = 30,
    int minKeyframeInterval = 0,
    this.searchRange = 4,
    this.filterLevel = 0,
    this.sharpness = 0,
    this.filterType = 1,
    this.zeroMvSadBias = 64,
    this.mbNoCoeffSkip = false,
    this.probSkipFalse = 240,
    bool refreshGoldenOnInter = true,
    bool refreshAltrefOnInter = true,
    this.subPelRefine = true,
    this.fastSubPelSearch = false,
    this.computePsnr = true,
    this.predictorMotionSearch = true,
    this.useDiamondMotionSearch = false,
    this.nearestSadBias = 16,
    this.nearSadBias = 24,
    this.newMvSadBias = 64,
    this.rateController,
    int cyclicRefreshPercent = 0,
    this.denoiser,
    this.log2NumTokenPartitions = 0,
    this.autoLoopFilter = false,
    this.autoLoopFilterMin = 0,
    this.autoLoopFilterMax = 63,
    this.forceKeyAfterConsecutiveDrops = 0,
    double? sceneCutMeanAbsDiff,
    this.roiRect,
    this.roiQiDelta = -16,
    this.mvRateBias = 0,
    int goldenRefreshPeriod = 0,
    this.tryGoldenZeroMv = false,
    this.goldenSadBias = 32,
    this.tryGoldenNewMv = false,
    this.goldenNewMvSadBias = 96,
    this.activityAq = false,
    this.aqSmoothVarThreshold = 64,
    this.aqTexturedVarThreshold = 1024,
    this.aqSmoothQiDelta = -8,
    this.aqTexturedQiDelta = 4,
    this.staticMbSadThreshold = 0,
    int altrefRefreshPeriod = 0,
    this.tryAltrefZeroMv = false,
    this.altrefSadBias = 48,
    this.tryAltrefNewMv = false,
    this.altrefNewMvSadBias = 96,
    void Function(Vp8FrameStats stats)? onFrameEncoded,
    void Function()? onFrameDropped,
    this.rollingWindowFrames = 0,
    int minQi = 0,
    int maxQi = 127,
    this.useMvRateCost = false,
    this.useRdInterMode = false,
    this.useRdIntraMode = false,
  })  : _qi = qi,
        _minQi = minQi,
        _maxQi = maxQi,
        _keyframeInterval = keyframeInterval,
        _minKeyframeInterval = minKeyframeInterval,
        _sceneCutMeanAbsDiff = sceneCutMeanAbsDiff,
        _onFrameEncoded = onFrameEncoded,
        _onFrameDropped = onFrameDropped,
        _cyclicRefreshPercent = cyclicRefreshPercent,
        _goldenRefreshPeriod = goldenRefreshPeriod,
        _altrefRefreshPeriod = altrefRefreshPeriod,
        _refreshGoldenOnInter = refreshGoldenOnInter,
        _refreshAltrefOnInter = refreshAltrefOnInter {
    if ((width & 15) != 0 || (height & 15) != 0) {
      throw ArgumentError(
          'Vp8Encoder requires width/height multiples of 16 (got $width x $height)');
    }
    if (minQi < 0 || maxQi > 127 || minQi > maxQi) {
      throw ArgumentError(
          'minQi/maxQi must satisfy 0 <= minQi <= maxQi <= 127 (got minQi=$minQi, maxQi=$maxQi)');
    }
    if (keyframeInterval < 1) {
      throw ArgumentError('keyframeInterval must be >= 1');
    }
    if (minKeyframeInterval < 0) {
      throw ArgumentError('minKeyframeInterval must be >= 0');
    }
    if (minKeyframeInterval > keyframeInterval) {
      throw ArgumentError(
          'minKeyframeInterval ($minKeyframeInterval) must be <= keyframeInterval ($keyframeInterval)');
    }
    if (mbNoCoeffSkip && (probSkipFalse < 1 || probSkipFalse > 255)) {
      throw ArgumentError('probSkipFalse must be in [1,255]');
    }
    if (cyclicRefreshPercent < 0 || cyclicRefreshPercent > 100) {
      throw ArgumentError('cyclicRefreshPercent must be in [0,100]');
    }
    if (log2NumTokenPartitions < 0 || log2NumTokenPartitions > 3) {
      throw ArgumentError('log2NumTokenPartitions must be in [0,3]');
    }
    if (autoLoopFilterMin < 0 ||
        autoLoopFilterMax > 63 ||
        autoLoopFilterMin > autoLoopFilterMax) {
      throw ArgumentError(
          'autoLoopFilter range must satisfy 0 <= min <= max <= 63');
    }
    if (forceKeyAfterConsecutiveDrops < 0) {
      throw ArgumentError(
          'forceKeyAfterConsecutiveDrops must be >= 0 (0 disables)');
    }
    if (sceneCutMeanAbsDiff != null && sceneCutMeanAbsDiff! <= 0) {
      throw ArgumentError(
          'sceneCutMeanAbsDiff must be > 0 when non-null (null disables)');
    }
    final r = roiRect;
    if (r != null) {
      if (r.width <= 0 || r.height <= 0) {
        throw ArgumentError('roiRect width/height must be > 0');
      }
      if (r.x < 0 ||
          r.y < 0 ||
          r.x + r.width > width ||
          r.y + r.height > height) {
        throw ArgumentError(
            'roiRect must lie inside frame (got x=${r.x} y=${r.y} w=${r.width} h=${r.height} for ${width}x$height)');
      }
      if (roiQiDelta < -127 || roiQiDelta > 127) {
        throw ArgumentError('roiQiDelta must be in [-127,127]');
      }
    }
    if (mvRateBias < 0) {
      throw ArgumentError('mvRateBias must be >= 0 (0 disables)');
    }
    if (goldenRefreshPeriod < 0) {
      throw ArgumentError(
          'goldenRefreshPeriod must be >= 0 (0 falls back to refreshGoldenOnInter)');
    }
    if (goldenSadBias < 0) {
      throw ArgumentError('goldenSadBias must be >= 0');
    }
    if (goldenNewMvSadBias < 0) {
      throw ArgumentError('goldenNewMvSadBias must be >= 0');
    }
    if (activityAq) {
      if (aqSmoothVarThreshold < 0 || aqTexturedVarThreshold < 0) {
        throw ArgumentError('aq variance thresholds must be >= 0');
      }
      if (aqSmoothVarThreshold > aqTexturedVarThreshold) {
        throw ArgumentError(
            'aqSmoothVarThreshold must be <= aqTexturedVarThreshold');
      }
      if (aqSmoothQiDelta < -127 ||
          aqSmoothQiDelta > 127 ||
          aqTexturedQiDelta < -127 ||
          aqTexturedQiDelta > 127) {
        throw ArgumentError('aq qi deltas must lie in [-127,127]');
      }
    }
    if (staticMbSadThreshold < 0) {
      throw ArgumentError('staticMbSadThreshold must be >= 0 (0 disables)');
    }
    if (altrefRefreshPeriod < 0) {
      throw ArgumentError(
          'altrefRefreshPeriod must be >= 0 (0 disables periodic refresh)');
    }
    if (altrefSadBias < 0) {
      throw ArgumentError('altrefSadBias must be >= 0');
    }
    if (altrefNewMvSadBias < 0) {
      throw ArgumentError('altrefNewMvSadBias must be >= 0');
    }
  }

  final int width;
  final int height;

  /// Number of 16x16 macroblock columns (= `width >> 4`).
  int get mbColumns => width >> 4;

  /// Number of 16x16 macroblock rows (= `height >> 4`).
  int get mbRows => height >> 4;

  /// Total number of macroblocks per frame (= [mbColumns] * [mbRows]).
  /// Equals [Vp8FrameStats.totalMbCount] for any frame this encoder
  /// emits.
  int get mbsPerFrame => mbColumns * mbRows;

  /// Static base quantizer index (0..127) used when no [Vp8Encoder.rateController]
  /// is configured and no `qiOverride` is supplied to [encodeFrame].
  /// Mutable at runtime via [setBaseQi].
  int get qi => _qi;
  int _qi;

  /// Number of frames between keyframes (`>= 1`). Mutable at runtime
  /// via [setKeyframeInterval].
  int get keyframeInterval => _keyframeInterval;
  int _keyframeInterval;

  /// Minimum number of frames between keyframes. Default 0 disables.
  /// When > 0, "soft" keyframe triggers — [requestKeyframe], scene-cut
  /// detection ([sceneCutMeanAbsDiff]), and drop-recovery escalation
  /// ([forceKeyAfterConsecutiveDrops]) — are deferred until at least
  /// this many frames have elapsed since the last keyframe. A pending
  /// [requestKeyframe] is held and fires on the first eligible frame.
  /// The hard upper bound [keyframeInterval] and `forceKey: true` on
  /// [encodeFrame] still take effect regardless of this minimum.
  /// Must satisfy `0 <= minKeyframeInterval <= keyframeInterval`.
  /// Must satisfy `0 <= minKeyframeInterval <= keyframeInterval`.
  /// Mutable at runtime via [setMinKeyframeInterval].
  int get minKeyframeInterval => _minKeyframeInterval;
  int _minKeyframeInterval;
  final int searchRange;
  final int filterLevel;
  final int sharpness;
  final int filterType;

  /// SAD margin by which a non-zero MV must beat zero-MV to be chosen.
  /// Crude proxy for the rate cost of encoding an explicit delta.
  final int zeroMvSadBias;

  /// When true, emits `mb_no_coeff_skip = 1` and per-MB skip bits so MBs
  /// whose residual quantises to all zero spend no token bits.
  final bool mbNoCoeffSkip;

  /// Wire probability for the skip-coeff bit. `bc.read(probSkipFalse)`
  /// returns 0 (MB has tokens) with probability `probSkipFalse/256`, so
  /// higher values favour "not skipped". Only used when [mbNoCoeffSkip].
  final int probSkipFalse;

  /// When false, inter frames keep the previous GOLDEN slot
  /// (`refresh_golden_frame = 0`, `copy_buffer_to_gf = 0`). This lets a
  /// stable long-term reference persist past short-term LAST updates.
  /// Mutable at runtime via [setRefreshGoldenOnInter].
  bool get refreshGoldenOnInter => _refreshGoldenOnInter;
  bool _refreshGoldenOnInter;

  /// Same as [refreshGoldenOnInter] but for the ALTREF slot. Mutable
  /// at runtime via [setRefreshAltrefOnInter].
  bool get refreshAltrefOnInter => _refreshAltrefOnInter;
  bool _refreshAltrefOnInter;

  /// When true, refine the integer-pel motion search result with a
  /// half-pel then quarter-pel diamond search using the sixtap predictor.
  /// Returned MVs remain quarter-pel aligned (even 1/8-pel) so they
  /// round-trip exactly through `writeMv`.
  final bool subPelRefine;

  /// With [subPelRefine], use libvpx's non-iterative sub-pel step (left,
  /// right, up, down, then one diagonal, at half then quarter pel) instead
  /// of the iterated 3x3 search.
  final bool fastSubPelSearch;

  /// Compute [Vp8FrameStats.psnrY] for each frame (a full pass over the
  /// luma plane). When false it is reported as 0.
  final bool computePsnr;

  /// When true, the per-MB mode decision considers NEAREST/NEAR
  /// predictor MVs (from above/left/aboveleft neighbours) in addition
  /// to ZERO and NEW. Integer motion search for NEW is also seeded at
  /// the best predictor.
  final bool predictorMotionSearch;

  /// When true, integer-pel motion search uses a diamond pattern
  /// (large + small diamond) instead of the default full-window SAD
  /// scan. Trades a small compression cost (typically <2% bytes on VC
  /// content with `searchRange<=4`) for an order-of-magnitude
  /// reduction in SAD evaluations at large search ranges. The seed
  /// MV (when [predictorMotionSearch] is on) is still evaluated, so
  /// the result is no worse than the trivial predictor pick. Default
  /// `false` keeps the bitstream byte-identical to the baseline
  /// full-search encoder.
  final bool useDiamondMotionSearch;

  /// SAD margin by which NEARESTMV must beat the current best to be
  /// preferred. Proxies the rate cost of the NEAREST mode bit vs
  /// ZEROMV (NEAREST is one extra mode bit but no MV bits).
  final int nearestSadBias;

  /// Same as [nearestSadBias] but for NEARMV (one more mode bit than
  /// NEAREST, so a slightly larger bias).
  final int nearSadBias;

  /// SAD margin by which NEWMV must beat ZEROMV to be preferred.
  /// NEWMV writes mode bits + a full MV delta, so this is larger than
  /// the NEAREST/NEAR biases.
  final int newMvSadBias;

  /// Optional frame-level rate controller. When provided, the `qi`
  /// passed to `encodeKeyframe`/`encodeInterFrame` comes from
  /// `rateController.pickQi(isKey: ...)` instead of the static [qi]
  /// field, and the resulting frame size is fed back via
  /// `rateController.update(...)`.
  final CbrRateController? rateController;

  /// When true, the integer motion search scores each candidate by
  /// `SAD + ((sadPerBit16 * mvBitCost(mv, defaultMvContext)) >> 8)` --
  /// the libvpx Lagrangian rate-distortion formula, where `sadPerBit16`
  /// is derived from the current base [qi] via [computeRdConsts] and
  /// `mvBitCost` is the exact theoretical entropy cost of writing the
  /// candidate MV under the default MV probs. When this is true,
  /// [mvRateBias] is ignored by the search.
  ///
  /// Default false keeps existing behaviour byte-identical.
  final bool useMvRateCost;

  /// When true, the LAST-ref per-MB mode pick replaces the four
  /// hand-tuned `*SadBias` constants with `(sadPerBit16 * R) >> 8`
  /// where R = `mvRefModeBitCost(modeToken, mvRefProbs)` (+ `mvBitCost`
  /// for NEWMV). `mvRefProbs` is derived from the [findNearMvs] `cnt`
  /// when `predictorMotionSearch` is on, else from the all-zeros default
  /// context row. Default false keeps existing behaviour byte-identical.
  final bool useRdInterMode;

  /// When true, the keyframe per-MB intra-mode picker replaces the
  /// hand-tuned `_yModeBias`/`_uvModeBias` arrays in
  /// `intra_mode_select.dart` with per-mode Lagrangian biases
  /// `(sadPerBit16 * kfModeBitCost(probs, mode)) >> 8` derived from the
  /// active `kfYModeProb`/`kfUvModeProb` tables. Requires `useMvRateCost`
  /// (otherwise `sadPerBit16` is 0 and the picker is a no-op). Default
  /// false keeps existing behaviour byte-identical.
  final bool useRdIntraMode;

  /// Cyclic intra refresh percentage (0..100). On every inter frame,
  /// `round(cyclicRefreshPercent/100 * mbCount)` MBs are forced to be
  /// coded as intra (DC_PRED 16x16) instead of running motion search.
  /// The set rotates in raster order across frames so the entire frame
  /// is refreshed every `100/cyclicRefreshPercent` inter frames. This
  /// caps inter-prediction error-propagation depth — critical for video
  /// conferencing over lossy networks. Set 0 to disable (default).
  /// Mutable at runtime via [setCyclicRefreshPercent].
  int get cyclicRefreshPercent => _cyclicRefreshPercent;
  int _cyclicRefreshPercent;

  /// Optional temporal denoiser. When non-null, each inter frame's
  /// luma plane is pre-filtered against `_prevLast` (low-motion MBs are
  /// blended toward the reference) before motion search and residual
  /// encode. Reduces bitrate on noisy webcam content without any
  /// decoder change. Keyframes are never denoised (no reference yet).
  final TemporalDenoiser? denoiser;

  /// log2 of the number of residual token partitions (0..3 → 1/2/4/8).
  /// Splitting tokens across multiple partitions isolates packet loss to
  /// a row-group (the decoder discards the affected partition only) and
  /// enables parallel residual decoding. Header partition (mode/MV bits)
  /// is unaffected — only DCT tokens are split.
  final int log2NumTokenPartitions;

  /// When true, the in-loop deblocking filter level passed to the
  /// underlying encoder is derived per-frame from the active quantizer
  /// (via [deriveLoopFilterLevel]) instead of using the static
  /// [filterLevel] field. Default off so existing bit-exact behaviour
  /// is preserved; turn on for VC where deblocking visibly hides
  /// low-bitrate MB edges.
  final bool autoLoopFilter;

  /// Lower clamp applied to [deriveLoopFilterLevel] when
  /// [autoLoopFilter] is true.
  final int autoLoopFilterMin;

  /// Upper clamp applied to [deriveLoopFilterLevel] when
  /// [autoLoopFilter] is true.
  final int autoLoopFilterMax;

  /// When a [rateController] is attached and its `consecutiveDrops`
  /// counter reaches this value, the encoder forces the next non-key
  /// frame to be encoded as a keyframe instead. Gives the receiver a
  /// clean restart after a packet-loss burst that caused a long drop
  /// sequence. 0 disables (default).
  final int forceKeyAfterConsecutiveDrops;

  /// If set, the encoder measures mean absolute luma diff between the
  /// next frame's source Y and the previous reference's Y. When the
  /// mean exceeds this value, the frame is promoted to a keyframe
  /// (cheap scene-cut detector). Typical threshold for VC is ~24..40.
  /// Null disables (default).
  /// Mutable at runtime via [setSceneCutMeanAbsDiff]; `null` disables.
  double? get sceneCutMeanAbsDiff => _sceneCutMeanAbsDiff;
  double? _sceneCutMeanAbsDiff;

  /// Optional region of interest in pixel coordinates. When non-null,
  /// every MB whose top-left lies inside the rect is placed in
  /// segment 1 with a quantizer delta of [roiQiDelta]; MBs outside use
  /// segment 0 (no delta). Translates into an `EncoderSegmentation` on
  /// every key + inter frame. Classic VC use case: lock the camera's
  /// face area to a sharper qi without spending more total bits.
  /// Coordinates are snapped to the 16x16 MB grid.
  final ({int x, int y, int width, int height})? roiRect;

  /// Per-MB qi delta applied to MBs inside [roiRect]. Negative = higher
  /// quality. Ignored when [roiRect] is null.
  final int roiQiDelta;

  /// Bias added to motion-search candidate cost per pel of MV
  /// magnitude: `cost = SAD + mvRateBias * (|dy| + |dx|)`. Trims the
  /// per-MB MV-delta cost on low-motion VC content by preferring
  /// shorter MVs when SAD is comparable. 0 disables (default), keeping
  /// behaviour bit-identical to the pure-SAD search.
  final int mvRateBias;

  /// When > 0, the GOLDEN reference is refreshed once every
  /// [goldenRefreshPeriod] inter frames (the 1st, N+1th, 2N+1th, ...
  /// inter after a keyframe) and held constant in between, regardless of
  /// [refreshGoldenOnInter]. Gives the decoder a stable long-term
  /// reference for packet-loss recovery and lets motion search target a
  /// non-drifting frame on slow VC content. 0 (default) preserves the
  /// original behaviour where [refreshGoldenOnInter] is applied every
  /// inter frame. Mutable at runtime via [setGoldenRefreshPeriod].
  int get goldenRefreshPeriod => _goldenRefreshPeriod;
  int _goldenRefreshPeriod;

  /// When true, each inter MB additionally evaluates ZEROMV against
  /// the GOLDEN reference and may pick it over the [refLast]-based
  /// best candidate. Lets MBs whose LAST-relative SAD has drifted (an
  /// occlusion just ended, a packet-loss artifact still lives in LAST,
  /// etc.) fall back to the cleaner long-term reference. Only the
  /// ZEROMV mode is considered against GOLDEN — no MV bits are spent,
  /// just the extra ref-frame bit. Pairs with [goldenRefreshPeriod].
  /// Default false keeps existing behaviour byte-identical.
  final bool tryGoldenZeroMv;

  /// SAD margin by which GOLDEN ZEROMV must beat the current best to
  /// be preferred. Crude proxy for the rate cost of switching the MB's
  /// reference frame (one extra entropy-coded bit). Only consulted
  /// when [tryGoldenZeroMv] is true.
  final int goldenSadBias;

  /// When true, each inter MB additionally runs the NEWMV integer +
  /// sub-pel motion search against the GOLDEN reference, in addition
  /// to the LAST-relative search. Lets MBs use real motion to track
  /// content that re-enters from behind an occlusion or that the
  /// short-term LAST reference no longer matches. Default false keeps
  /// existing behaviour byte-identical.
  final bool tryGoldenNewMv;

  /// SAD margin by which a GOLDEN NEWMV candidate must beat the
  /// current best to be preferred. Larger than [newMvSadBias] because
  /// the GOLDEN choice also spends the ref-frame bit. Only consulted
  /// when [tryGoldenNewMv] is true.
  final int goldenNewMvSadBias;

  /// When true, the encoder estimates each MB's 16x16 luma variance
  /// and routes low-variance MBs (faces, skin, smooth background) to
  /// segment 2 with delta [aqSmoothQiDelta] (default -8, sharper) and
  /// high-variance MBs (heavily textured detail) to segment 3 with
  /// delta [aqTexturedQiDelta] (default +4, coarser). Mid-variance
  /// MBs and any MB also claimed by [roiRect] keep their existing
  /// segment (segment 1 for ROI takes precedence over activity). Net
  /// effect on VC content: faces look noticeably better at the same
  /// total bitrate. Default false keeps existing behaviour
  /// byte-identical.
  final bool activityAq;

  /// Variance ceiling below which a MB is classified as "smooth"
  /// (segment 2) when [activityAq] is true.
  final int aqSmoothVarThreshold;

  /// Variance floor above which a MB is classified as "textured"
  /// (segment 3) when [activityAq] is true. Must be >=
  /// [aqSmoothVarThreshold]; MBs in between stay in segment 0.
  final int aqTexturedVarThreshold;

  /// Per-MB qi delta applied to "smooth" MBs when [activityAq] is
  /// true. Negative = higher quality. Must lie in [-127, 127].
  final int aqSmoothQiDelta;

  /// Per-MB qi delta applied to "textured" MBs when [activityAq] is
  /// true. Positive = coarser quant (bit savings). Must lie in
  /// [-127, 127].
  final int aqTexturedQiDelta;

  /// When > 0, every inter MB whose LAST-relative ZEROMV SAD is at or
  /// below this threshold short-circuits straight to ZEROMV on LAST,
  /// skipping the predictor (NEAREST/NEAR), the NEWMV motion search,
  /// and any GOLDEN-reference evaluation. Saves substantial encoder
  /// CPU on quiet talking-head content and avoids spending NEWMV or
  /// GOLDEN-ref bits on webcam sensor jitter that quantises to zero
  /// anyway. Default 0 keeps existing behaviour byte-identical.
  final int staticMbSadThreshold;

  /// Periodic ALTREF refresh schedule, mirroring [goldenRefreshPeriod].
  /// When > 0, ALTREF is refreshed exactly every Nth inter frame since
  /// the last keyframe and the static [refreshAltrefOnInter] flag is
  /// ignored. Default 0 keeps the legacy static behaviour. ALTREF is
  /// typically refreshed less often than GOLDEN so it stays available
  /// as a much older long-term recovery anchor (e.g. burst-loss
  /// fallback that survives a stale golden). Mutable at runtime via
  /// [setAltrefRefreshPeriod].
  int get altrefRefreshPeriod => _altrefRefreshPeriod;
  int _altrefRefreshPeriod;

  /// When true, every inter MB also evaluates ZEROMV against the
  /// ALTREF reconstruction. If the ALTREF-zero SAD plus [altrefSadBias]
  /// beats the LAST-relative best, the MB's reference is switched to
  /// ALTREF (still ZEROMV, no MV bits spent). Lets a stale ALTREF
  /// rescue MBs whose LAST/GOLDEN content has drifted.
  final bool tryAltrefZeroMv;

  /// Tie-breaker bias added to ALTREF-relative ZEROMV SAD before
  /// comparing against the best LAST-relative pick. Larger values
  /// favour staying on LAST.
  final int altrefSadBias;

  /// When true, every inter MB also runs a NEWMV search against the
  /// ALTREF reconstruction. If the refined MV beats the current best
  /// by [altrefNewMvSadBias], the MB switches to NEWMV-from-ALTREF.
  /// Mirrors [tryGoldenNewMv].
  final bool tryAltrefNewMv;

  /// Tie-breaker bias added to the ALTREF-relative NEWMV SAD before
  /// comparing against the current best.
  final int altrefNewMvSadBias;

  /// Optional callback fired immediately after each non-dropped frame
  /// is encoded, with the same [Vp8FrameStats] surfaced on
  /// [EncodedVp8Frame.stats]. Useful for streaming telemetry sinks
  /// (logger, metrics exporter, ABR driver) that prefer push to
  /// polling [lastFrameStats]. Not fired for dropped frames -- use
  /// [onFrameDropped] instead. Exceptions raised by the callback
  /// propagate out of [encodeFrame]. Mutable at runtime via
  /// [setOnFrameEncoded].
  void Function(Vp8FrameStats stats)? get onFrameEncoded => _onFrameEncoded;
  void Function(Vp8FrameStats stats)? _onFrameEncoded;

  /// Optional callback fired immediately after the rate controller
  /// drops a frame. Mirrors the bookkeeping behaviour of
  /// [Vp8CumulativeStats.droppedFrames]. Exceptions raised by the
  /// callback propagate out of [encodeFrame]. Mutable at runtime via
  /// [setOnFrameDropped].
  void Function()? get onFrameDropped => _onFrameDropped;
  void Function()? _onFrameDropped;

  /// Size of the rolling-stats window in non-dropped frames
  /// (forwarded to [Vp8CumulativeStats.rollingWindowFrames]). 0
  /// (default) disables the rolling ring buffer; all `rolling*`
  /// getters then return 0.0. Must be >= 0.
  final int rollingWindowFrames;

  /// Lower bound (inclusive) clamped onto the final per-frame QI,
  /// regardless of whether it came from [qi], [qiOverride], or the
  /// [rateController]. Useful as a quality floor in ABR drivers.
  /// Must satisfy `0 <= minQi <= maxQi <= 127`. Default 0 (no floor).
  /// Mutable at runtime via [setQiClamps].
  int get minQi => _minQi;
  int _minQi;

  /// Upper bound (inclusive) clamped onto the final per-frame QI.
  /// Useful as a quality ceiling in ABR drivers. Default 127
  /// (no ceiling). Mutable at runtime via [setQiClamps].
  int get maxQi => _maxQi;
  int _maxQi;

  /// Snapshot of [EncodedVp8Frame.stats] from the most recent
  /// non-dropped encoded frame, or `null` if no frame has been
  /// encoded yet (or the most recent one was dropped).
  Vp8FrameStats? get lastFrameStats => _lastStats;
  Vp8FrameStats? _lastStats;

  /// Lifetime-cumulative telemetry across every non-dropped frame
  /// (plus a `droppedFrames` count). Cleared by [reset].
  Vp8CumulativeStats get cumulativeStats => _cum;
  late final Vp8CumulativeStats _cum =
      Vp8CumulativeStats(rollingWindowFrames: rollingWindowFrames);

  /// Clear [cumulativeStats] without touching reference frames,
  /// pending requests, [framesSinceKey], or the rate controller.
  /// Use this to start a fresh telemetry window (e.g. one stats
  /// row per second of streaming) without disturbing the in-flight
  /// encode state.
  void resetCumulativeStats() {
    _cum._reset();
  }

  /// Size in bytes of the bitstream produced by the most recent
  /// non-dropped frame. 0 if no frame has been encoded yet or the
  /// last frame was dropped. Equivalent to
  /// `lastFrameStats?.bytesEmitted ?? 0`.
  int get lastEncodedFrameBytes => _lastStats?.bytesEmitted ?? 0;

  RefFrame? _prevLast;
  RefFrame? _prevGolden;
  RefFrame? _prevAltref;
  int _framesSinceKey = 0;
  int _cirCursor = 0;
  bool _pendingKeyRequest = false;
  bool _pendingGoldenRequest = false;
  bool _pendingAltrefRequest = false;

  /// Number of frames encoded since (and including) the last
  /// keyframe. 0 before the first frame; resets to 1 immediately
  /// after a keyframe is emitted. Includes dropped inter frames.
  int get framesSinceKey => _framesSinceKey;

  /// True iff [requestKeyframe] has been called and the request has
  /// not yet been consumed (either by an emitted keyframe or vetoed
  /// by [minKeyframeInterval] and still pending).
  bool get hasPendingKeyframeRequest => _pendingKeyRequest;

  /// True iff [requestGoldenRefresh] has been called and not yet
  /// consumed by an emitted frame.
  bool get hasPendingGoldenRefreshRequest => _pendingGoldenRequest;

  /// True iff [requestAltrefRefresh] has been called and not yet
  /// consumed by an emitted frame.
  bool get hasPendingAltrefRefreshRequest => _pendingAltrefRequest;

  /// External feedback hook (e.g. RTCP PLI/FIR from a remote receiver):
  /// promote the next [encodeFrame] call to a keyframe even if the
  /// regular [keyframeInterval] / scene-cut / drop-recovery triggers
  /// would not have fired. The request is consumed on the next call.
  /// Calling this between frames is idempotent.
  void requestKeyframe() {
    _pendingKeyRequest = true;
  }

  /// External feedback hook: force a GOLDEN refresh on the next inter
  /// frame, regardless of [goldenRefreshPeriod] / [refreshGoldenOnInter].
  /// The request is consumed on the next encoded frame (a keyframe
  /// also clears it, since keyframes always re-seed GOLDEN). Typical
  /// use: the receiver reported corruption of its long-term reference
  /// and the sender wants a fresh golden snapshot ASAP without paying
  /// for a full keyframe.
  void requestGoldenRefresh() {
    _pendingGoldenRequest = true;
  }

  /// External feedback hook: force an ALTREF refresh on the next
  /// inter frame, regardless of [altrefRefreshPeriod] /
  /// [refreshAltrefOnInter]. The request is consumed on the next
  /// encoded frame (a keyframe also clears it). Use this when the
  /// receiver reports the long-term anchor is unusable.
  void requestAltrefRefresh() {
    _pendingAltrefRequest = true;
  }

  /// Rescind a pending [requestKeyframe]. No-op if no request is
  /// pending. Useful when an ABR driver wants to back out a previously
  /// queued keyframe (e.g. the receiver re-synced before the next
  /// [encodeFrame] call).
  void clearPendingKeyframeRequest() {
    _pendingKeyRequest = false;
  }

  /// Rescind a pending [requestGoldenRefresh]. No-op if no request is
  /// pending.
  void clearPendingGoldenRefreshRequest() {
    _pendingGoldenRequest = false;
  }

  /// Rescind a pending [requestAltrefRefresh]. No-op if no request is
  /// pending.
  void clearPendingAltrefRefreshRequest() {
    _pendingAltrefRequest = false;
  }

  /// Replace the static base [qi] at runtime. Takes effect on the
  /// next [encodeFrame] call that does not pass a `qiOverride` and
  /// has no rate controller. [v] must be in `[0, 127]`. Note that
  /// the active [minQi] / [maxQi] clamps still apply.
  void setBaseQi(int v) {
    if (v < 0 || v > 127) {
      throw ArgumentError('setBaseQi: qi must be in [0,127] (got $v)');
    }
    _qi = v;
  }

  /// Replace [minQi] / [maxQi] at runtime. Same validation as the
  /// ctor (`0 <= minQi <= maxQi <= 127`). Takes effect on the next
  /// [encodeFrame] call.
  void setQiClamps({required int minQi, required int maxQi}) {
    if (minQi < 0 || maxQi > 127 || minQi > maxQi) {
      throw ArgumentError(
          'setQiClamps: must satisfy 0 <= minQi <= maxQi <= 127 (got minQi=$minQi, maxQi=$maxQi)');
    }
    _minQi = minQi;
    _maxQi = maxQi;
  }

  /// Replace [keyframeInterval] at runtime. Must be `>= 1` and must
  /// remain `>= minKeyframeInterval`. Takes effect on the next
  /// [encodeFrame] call; the in-flight [framesSinceKey] counter is
  /// not touched.
  void setKeyframeInterval(int v) {
    if (v < 1) {
      throw ArgumentError('setKeyframeInterval: must be >= 1 (got $v)');
    }
    if (v < _minKeyframeInterval) {
      throw ArgumentError(
          'setKeyframeInterval: must be >= minKeyframeInterval ($_minKeyframeInterval) (got $v)');
    }
    _keyframeInterval = v;
  }

  /// Replace [minKeyframeInterval] at runtime. Must be `>= 0` and
  /// must remain `<= keyframeInterval`.
  void setMinKeyframeInterval(int v) {
    if (v < 0) {
      throw ArgumentError('setMinKeyframeInterval: must be >= 0 (got $v)');
    }
    if (v > _keyframeInterval) {
      throw ArgumentError(
          'setMinKeyframeInterval: must be <= keyframeInterval ($_keyframeInterval) (got $v)');
    }
    _minKeyframeInterval = v;
  }

  /// Replace [sceneCutMeanAbsDiff] at runtime. Pass `null` to disable
  /// scene-cut detection; pass a positive double to set a new
  /// threshold.
  void setSceneCutMeanAbsDiff(double? v) {
    if (v != null && v <= 0) {
      throw ArgumentError(
          'setSceneCutMeanAbsDiff: must be > 0 when non-null (got $v)');
    }
    _sceneCutMeanAbsDiff = v;
  }

  /// Replace [onFrameEncoded] at runtime. Pass `null` to unwire the
  /// callback. Takes effect on the next encoded frame.
  void setOnFrameEncoded(void Function(Vp8FrameStats stats)? cb) {
    _onFrameEncoded = cb;
  }

  /// Replace [onFrameDropped] at runtime. Pass `null` to unwire the
  /// callback. Takes effect on the next dropped frame.
  void setOnFrameDropped(void Function()? cb) {
    _onFrameDropped = cb;
  }

  /// Replace [cyclicRefreshPercent] at runtime. Takes effect on the
  /// next inter frame. [v] must be in `[0, 100]`. The internal raster
  /// cursor is preserved, so the refresh pattern continues from where
  /// it was -- raising the percentage just enlarges the per-frame
  /// stripe; lowering it shrinks it; setting 0 stops cyclic refresh
  /// without disturbing the cursor.
  void setCyclicRefreshPercent(int v) {
    if (v < 0 || v > 100) {
      throw ArgumentError(
          'setCyclicRefreshPercent: v must be in [0,100] (got $v)');
    }
    _cyclicRefreshPercent = v;
  }

  /// Replace [goldenRefreshPeriod] at runtime. Takes effect on the
  /// next inter frame. [v] must be >= 0 (0 falls back to the static
  /// [refreshGoldenOnInter] flag). Does NOT immediately refresh
  /// GOLDEN -- use [requestGoldenRefresh] for that.
  void setGoldenRefreshPeriod(int v) {
    if (v < 0) {
      throw ArgumentError('setGoldenRefreshPeriod: v must be >= 0 (got $v)');
    }
    _goldenRefreshPeriod = v;
  }

  /// Replace [altrefRefreshPeriod] at runtime. Takes effect on the
  /// next inter frame. [v] must be >= 0 (0 falls back to the static
  /// [refreshAltrefOnInter] flag). Does NOT immediately refresh
  /// ALTREF -- use [requestAltrefRefresh] for that.
  void setAltrefRefreshPeriod(int v) {
    if (v < 0) {
      throw ArgumentError('setAltrefRefreshPeriod: v must be >= 0 (got $v)');
    }
    _altrefRefreshPeriod = v;
  }

  /// Replace [refreshGoldenOnInter] at runtime. Takes effect on the
  /// next inter frame. Only consulted when [goldenRefreshPeriod] is 0.
  void setRefreshGoldenOnInter(bool v) {
    _refreshGoldenOnInter = v;
  }

  /// Replace [refreshAltrefOnInter] at runtime. Takes effect on the
  /// next inter frame. Only consulted when [altrefRefreshPeriod] is 0.
  void setRefreshAltrefOnInter(bool v) {
    _refreshAltrefOnInter = v;
  }

  /// Reset all in-flight encoder state: reference frames, framesSinceKey
  /// counter, pending KF/GOLDEN/ALTREF requests, and the cached
  /// [lastFrameStats]. The next [encodeFrame] call will produce a
  /// keyframe regardless of [keyframeInterval]. The configured
  /// rate controller (if any) is NOT touched — reset it separately
  /// if you need a fresh leaky-bucket state. Useful when rebinding to
  /// a new peer or restarting a session without rebuilding the
  /// encoder object.
  void reset() {
    _prevLast = null;
    _motionSeeds = null;
    _prevGolden = null;
    _prevAltref = null;
    _framesSinceKey = 0;
    _cirCursor = 0;
    _pendingKeyRequest = false;
    _pendingGoldenRequest = false;
    _pendingAltrefRequest = false;
    _lastStats = null;
    _cum._reset();
  }

  /// Convenience wrapper around [encodeFrame] for tightly-packed I420
  /// (a.k.a. YUV 4:2:0 planar). The input must contain exactly
  /// `width*height + 2*(width/2)*(height/2) == width*height*3/2`
  /// bytes laid out as Y plane, then U plane, then V plane. Y stride
  /// is taken as [width]; UV stride as [width]/2. Throws
  /// [ArgumentError] on a wrong-sized buffer.
  EncodedVp8Frame encodeI420Frame(Uint8List i420,
      {bool? forceKey, int? qiOverride}) {
    final ySize = width * height;
    final uvSize = (width >> 1) * (height >> 1);
    final expected = ySize + 2 * uvSize;
    if (i420.length != expected) {
      throw ArgumentError(
          'encodeI420Frame: expected $expected bytes for ${width}x$height '
          'I420, got ${i420.length}');
    }
    final y = Uint8List.sublistView(i420, 0, ySize);
    final u = Uint8List.sublistView(i420, ySize, ySize + uvSize);
    final v = Uint8List.sublistView(i420, ySize + uvSize, expected);
    return encodeFrame(
      srcY: y,
      srcU: u,
      srcV: v,
      srcYStride: width,
      srcUvStride: width >> 1,
      forceKey: forceKey,
      qiOverride: qiOverride,
    );
  }

  /// Convenience wrapper around [encodeFrame] for NV12 input (Y plane
  /// followed by an interleaved UV plane: U0 V0 U1 V1 ...). [yPlane]
  /// must be `width*height` bytes; [uvInterleaved] must be
  /// `2*(width/2)*(height/2) == width*(height/2)` bytes. Internally
  /// de-interleaves UV into two planar `Uint8List`s before calling
  /// [encodeFrame] with the canonical strides. Throws [ArgumentError]
  /// on a wrong-sized buffer.
  EncodedVp8Frame encodeNv12Frame(Uint8List yPlane, Uint8List uvInterleaved,
      {bool? forceKey, int? qiOverride}) {
    final ySize = width * height;
    final uvHalfW = width >> 1;
    final uvHalfH = height >> 1;
    final uvPlaneSize = uvHalfW * uvHalfH;
    final uvInterleavedSize = 2 * uvPlaneSize;
    if (yPlane.length != ySize) {
      throw ArgumentError(
          'encodeNv12Frame: yPlane expected $ySize bytes (got ${yPlane.length})');
    }
    if (uvInterleaved.length != uvInterleavedSize) {
      throw ArgumentError(
          'encodeNv12Frame: uvInterleaved expected $uvInterleavedSize bytes '
          '(got ${uvInterleaved.length})');
    }
    final u = Uint8List(uvPlaneSize);
    final v = Uint8List(uvPlaneSize);
    for (var i = 0; i < uvPlaneSize; i++) {
      u[i] = uvInterleaved[2 * i];
      v[i] = uvInterleaved[2 * i + 1];
    }
    return encodeFrame(
      srcY: yPlane,
      srcU: u,
      srcV: v,
      srcYStride: width,
      srcUvStride: uvHalfW,
      forceKey: forceKey,
      qiOverride: qiOverride,
    );
  }

  EncodedVp8Frame encodeFrame({
    required Uint8List srcY,
    required Uint8List srcU,
    required Uint8List srcV,
    required int srcYStride,
    required int srcUvStride,
    bool? forceKey,
    int? qiOverride,
    MotionField? motion,
  }) {
    _wantPlan = false;
    for (final _ in _encodeSteps(
        srcY: srcY,
        srcU: srcU,
        srcV: srcV,
        srcYStride: srcYStride,
        srcUvStride: srcUvStride,
        forceKey: forceKey,
        qiOverride: qiOverride,
        motion: motion)) {}
    return _takeResult();
  }

  /// As [encodeFrame], but for an inter frame without segmentation it
  /// awaits [precode] after the mode decision with the frame's
  /// [InterFramePlan]; inter MBs in the returned [PrecodedMbs] (null: none)
  /// are not coded again. Calls must not overlap.
  Future<EncodedVp8Frame> encodeFrameAsync({
    required Uint8List srcY,
    required Uint8List srcU,
    required Uint8List srcV,
    required int srcYStride,
    required int srcUvStride,
    bool? forceKey,
    int? qiOverride,
    MotionField? motion,
    required Future<PrecodedMbs?> Function(InterFramePlan plan) precode,
  }) async {
    _wantPlan = true;
    final steps = _encodeSteps(
            srcY: srcY,
            srcU: srcU,
            srcV: srcV,
            srcYStride: srcYStride,
            srcUvStride: srcUvStride,
            forceKey: forceKey,
            qiOverride: qiOverride,
            motion: motion)
        .iterator;
    while (steps.moveNext()) {
      _stepPrecoded = await precode(steps.current);
    }
    return _takeResult();
  }

  bool _wantPlan = false;
  PrecodedMbs? _stepPrecoded;
  EncodedVp8Frame? _stepResult;

  EncodedVp8Frame _takeResult() {
    final r = _stepResult!;
    _stepResult = null;
    return r;
  }

  Iterable<InterFramePlan> _encodeSteps({
    required Uint8List srcY,
    required Uint8List srcU,
    required Uint8List srcV,
    required int srcYStride,
    required int srcUvStride,
    bool? forceKey,
    int? qiOverride,
    MotionField? motion,
  }) sync* {
    if (qiOverride != null && (qiOverride < 0 || qiOverride > 127)) {
      throw ArgumentError('qiOverride must be in [0,127] (got $qiOverride)');
    }
    final sw = Stopwatch()..start();
    final hardKey = forceKey == true ||
        _prevLast == null ||
        _framesSinceKey >= keyframeInterval;
    var isKey = hardKey || _pendingKeyRequest;

    motionSearchNewFrame();
    final rc = rateController;

    // Phase 22 — escalate to keyframe when adaptive triggers fire.
    // Done BEFORE the drop check so a recovery key isn't itself dropped.
    if (!isKey) {
      if (rc != null &&
          forceKeyAfterConsecutiveDrops > 0 &&
          rc.consecutiveDrops >= forceKeyAfterConsecutiveDrops) {
        isKey = true;
      } else if (sceneCutMeanAbsDiff != null && _prevLast != null) {
        final m = _meanAbsDiffY(srcY, srcYStride, _prevLast!);
        if (m > sceneCutMeanAbsDiff!) {
          isKey = true;
        }
      }
    }

    // Phase 34 — minKeyframeInterval veto: defer soft KF triggers
    // (request / scene-cut / drop-recovery) when the previous KF is
    // too recent. Hard triggers (forceKey, missing reference, hitting
    // the keyframeInterval cap) always win. A pending request that is
    // vetoed here remains pending and fires on the first eligible
    // frame.
    if (isKey &&
        !hardKey &&
        minKeyframeInterval > 0 &&
        _framesSinceKey < minKeyframeInterval) {
      isKey = false;
    } else {
      _pendingKeyRequest = false;
    }

    // Rate-controller frame drop: only for inter frames; preserves all
    // reference buffers so the next encoded frame still motion-searches
    // against what the decoder last received.
    if (!isKey && rc != null && rc.shouldDrop(isKey: false)) {
      rc.noteDrop();
      _framesSinceKey += 1;
      _lastStats = null;
      _cum._noteDrop();
      onFrameDropped?.call();
      _stepResult = EncodedVp8Frame(
        bytes: Uint8List(0),
        isKey: false,
        reconY: Uint8List(0),
        reconU: Uint8List(0),
        reconV: Uint8List(0),
        yStride: 0,
        uvStride: 0,
        isDropped: true,
      );
      return;
    }

    final pickedQi = qiOverride ?? (rc != null ? rc.pickQi(isKey: isKey) : qi);
    final frameQi =
        pickedQi < minQi ? minQi : (pickedQi > maxQi ? maxQi : pickedQi);
    final frameSadPerBit16 =
        useMvRateCost ? computeRdConsts(frameQi).sadPerBit16 : 0;
    final frameFilterLevel = autoLoopFilter
        ? deriveLoopFilterLevel(frameQi,
            min: autoLoopFilterMin, max: autoLoopFilterMax)
        : filterLevel;

    if (isKey) {
      // A keyframe always re-seeds GOLDEN and ALTREF, so any pending
      // refresh requests are satisfied implicitly.
      _pendingGoldenRequest = false;
      _pendingAltrefRequest = false;
      final segPair = _buildSegmentation(width, height, srcY, srcYStride);
      final enc = encodeKeyframe(
        width: width,
        height: height,
        qi: frameQi,
        srcY: srcY,
        srcU: srcU,
        srcV: srcV,
        srcYStride: srcYStride,
        srcUvStride: srcUvStride,
        filterLevel: frameFilterLevel,
        sharpness: sharpness,
        filterType: filterType,
        mbNoCoeffSkip: mbNoCoeffSkip,
        probSkipFalse: probSkipFalse,
        log2NumTokenPartitions: log2NumTokenPartitions,
        segmentation: segPair?.spec,
        perMbSegmentIds: segPair?.ids,
        rdSadPerBit16: useRdIntraMode ? frameSadPerBit16 : 0,
        kfYModeProbs: useRdIntraMode ? kfYModeProb : null,
        kfUvModeProbs: useRdIntraMode ? kfUvModeProb : null,
      );
      final fresh = _refFromEnc(enc);
      _prevLast = fresh;
      _recordMotionSeeds(null);
      _prevGolden = cloneRefFrame(fresh);
      _prevAltref = cloneRefFrame(fresh);
      _framesSinceKey = 1;
      rc?.update(frameBytes: enc.bytes.length, isKey: true, qi: frameQi);
      final mbCountKf = (width >> 4) * (height >> 4);
      final statsKf = Vp8FrameStats(
        frameIndex: _cum._framesEncoded,
        isKeyframe: true,
        qi: frameQi,
        filterLevel: frameFilterLevel,
        totalMbCount: mbCountKf,
        intraMbCount: mbCountKf,
        zeroMvMbCount: 0,
        nearestMvMbCount: 0,
        nearMvMbCount: 0,
        newMvMbCount: 0,
        newMvLastMbCount: 0,
        newMvGoldenMbCount: 0,
        newMvAltrefMbCount: 0,
        goldenRefMbCount: 0,
        altrefRefMbCount: 0,
        denoisedMbCount: 0,
        staticShortCircuitMbCount: 0,
        bytesEmitted: enc.bytes.length,
        meanAbsMvQuarterPel: 0.0,
        maxAbsMvQuarterPel: 0,
        encodeDurationMicros: sw.elapsedMicroseconds,
        psnrY: computePsnr
            ? _psnrY(srcY, srcYStride, enc.reconY, enc.yStride, width, height)
            : 0.0,
      );
      _lastStats = statsKf;
      _cum._accumulate(statsKf, isKey: true);
      onFrameEncoded?.call(statsKf);
      _stepResult = EncodedVp8Frame(
        bytes: enc.bytes,
        isKey: true,
        reconY: enc.reconY,
        reconU: enc.reconU,
        reconV: enc.reconV,
        yStride: enc.yStride,
        uvStride: enc.uvStride,
        stats: statsKf,
      );
      return;
    }

    final prevLast = _prevLast!;
    final prevGolden = _prevGolden!;
    final prevAltref = _prevAltref!;
    final mbCols = width >> 4;
    final mbRows = height >> 4;

    // Optional temporal denoise on Y against the previous reconstruction.
    // The result replaces `srcY` for both motion search and the encode.
    Uint8List effSrcY = srcY;
    int effSrcYStride = srcYStride;
    final dn = denoiser;
    if (dn != null) {
      effSrcY = dn.denoiseY(
        width: width,
        height: height,
        srcY: srcY,
        srcYStride: srcYStride,
        prevRef: prevLast,
      );
      effSrcYStride = srcYStride;
    }

    final clamped = searchRange.clamp(0, 16);
    final signBias = <bool>[false, false, false, false];
    final miList = List<ModeInfo>.generate(mbCols * mbRows, (_) => ModeInfo());
    final nearMvs = List<Mv>.generate(4, (_) => Mv(0, 0));
    final cnt = Int32List(4);
    final predBuf = Uint8List(256);
    final specs = <InterMbSpec>[];

    // Build the set of MB indices forced to intra-refresh this frame.
    final mbCount = mbCols * mbRows;
    final cirCount = cyclicRefreshPercent == 0
        ? 0
        : ((cyclicRefreshPercent * mbCount + 50) ~/ 100).clamp(0, mbCount);
    final cirSet = cirCount == 0 ? null : <int>{};
    if (cirSet != null) {
      for (var k = 0; k < cirCount; k++) {
        cirSet.add((_cirCursor + k) % mbCount);
      }
      _cirCursor = (_cirCursor + cirCount) % mbCount;
    }

    // Precomputed NEW-motion results (see [MotionField]) replace the
    // per-MB LAST search when they were made against this reference and
    // the search depends on nothing computed during this frame.
    final preMotion = (motion != null &&
            identical(motion.ref, prevLast) &&
            dn == null &&
            !useMvRateCost)
        ? motion
        : null;

    var staticShortCircuitMbCount = 0;
    for (var r = 0; r < mbRows; r++) {
      for (var c = 0; c < mbCols; c++) {
        final mbIdx = r * mbCols + c;
        final mi = miList[mbIdx];

        // Cyclic intra refresh: force this MB to be coded as intra.
        if (cirSet != null && cirSet.contains(mbIdx)) {
          mi.refFrame = refIntra;
          mi.yMode = dcPred;
          mi.uvMode = dcPred;
          mi.mv.row = 0;
          mi.mv.col = 0;
          specs.add(const InterIntraMbSpec(yMode: dcPred, uvMode: dcPred));
          continue;
        }

        final zeroSad = sad16x16At(
          srcY: effSrcY,
          srcYStride: effSrcYStride,
          ref: prevLast,
          mbRow: r,
          mbCol: c,
        );

        // Static-MB short-circuit: when the LAST-ZEROMV SAD is at or
        // below the configured threshold, lock the MB to LAST-ZEROMV
        // and skip every other candidate (NEAREST/NEAR/NEW/GOLDEN).
        if (staticMbSadThreshold > 0 && zeroSad <= staticMbSadThreshold) {
          mi.refFrame = refLast;
          mi.yMode = zeroMv;
          mi.mv.row = 0;
          mi.mv.col = 0;
          specs.add(const InterZeroMvMbSpec(refFrame: refLast));
          staticShortCircuitMbCount += 1;
          continue;
        }

        InterMbSpec pick;
        var bestSad = zeroSad;
        Mv bestMv = Mv(0, 0);
        int bestMode = 0; // 0=ZERO, 1=NEAREST, 2=NEAR, 3=NEW

        // P68: mv-ref probability context for the optional Lagrangian
        // per-mode bias. Defaulted to vp8_mode_contexts row 0
        // (cnt = [0,0,0,0]); recomputed below if findNearMvs runs.
        var mvRefProbs = const <int>[7, 1, 1, 143];
        int rdBias(int modeToken, [Mv? mv]) {
          if (!useRdInterMode || frameSadPerBit16 <= 0) return 0;
          var rate = mvRefModeBitCost(modeToken, mvRefProbs);
          if (modeToken == newMv) rate += mvBitCost(mv!, defaultMvContext);
          return (frameSadPerBit16 * rate) >> 8;
        }

        // Predictor candidates (NEAREST/NEAR), if enabled.
        Mv nearestCand = Mv(0, 0);
        Mv nearCand = Mv(0, 0);
        var haveNearest = false;
        var haveNear = false;
        if (predictorMotionSearch) {
          final above = r > 0 ? miList[(r - 1) * mbCols + c] : offFrameMi;
          final left = c > 0 ? miList[r * mbCols + (c - 1)] : offFrameMi;
          final aboveLeft = (r > 0 && c > 0)
              ? miList[(r - 1) * mbCols + (c - 1)]
              : offFrameMi;
          findNearMvs(
            above: above,
            left: left,
            aboveLeft: aboveLeft,
            refFrame: refLast,
            signBias: signBias,
            nearMvs: nearMvs,
            cnt: cnt,
          );
          // Swap+tiebreak (mirrors writer's NEAREST/NEAR path).
          if (cnt[3] > 0 && nearMvs[3].asInt == nearMvs[1].asInt) {
            cnt[1] += 1;
          }
          if (cnt[2] > cnt[1]) {
            final tc = cnt[1];
            cnt[1] = cnt[2];
            cnt[2] = tc;
            final tr = nearMvs[1].row;
            final tco = nearMvs[1].col;
            nearMvs[1].row = nearMvs[2].row;
            nearMvs[1].col = nearMvs[2].col;
            nearMvs[2].row = tr;
            nearMvs[2].col = tco;
          }
          if (useRdInterMode) {
            mvRefProbs = mvRefProbsFromCnt(cnt);
          }
          // ZEROMV baseline bias is added now that mvRefProbs is final.
          bestSad += rdBias(zeroMv);
          final mbToLeftEdge = -((c * 16) << 3) - mvMarginEdge;
          final mbToRightEdge = (((mbCols - 1 - c) * 16) << 3) + mvMarginEdge;
          final mbToTopEdge = -((r * 16) << 3) - mvMarginEdge;
          final mbToBottomEdge = (((mbRows - 1 - r) * 16) << 3) + mvMarginEdge;

          // NEAREST candidate = nearMvs[1] after clamp.
          final nm1 = Mv(nearMvs[1].row, nearMvs[1].col);
          clampMv2(
              nm1, mbToLeftEdge, mbToRightEdge, mbToTopEdge, mbToBottomEdge);
          if (nm1.row != 0 || nm1.col != 0) {
            nearestCand = nm1;
            haveNearest = true;
            final sad = sad16x16Subpel(
              srcY: effSrcY,
              srcYStride: effSrcYStride,
              ref: prevLast,
              mbRow: r,
              mbCol: c,
              mv: nm1,
              predBuf: predBuf,
            );
            if (sad + (useRdInterMode ? rdBias(nearestMv) : nearestSadBias) <
                bestSad) {
              bestSad =
                  sad + (useRdInterMode ? rdBias(nearestMv) : nearestSadBias);
              bestMv = nm1;
              bestMode = 1;
            }
          }
          // NEAR candidate = nearMvs[2] after clamp.
          final nm2 = Mv(nearMvs[2].row, nearMvs[2].col);
          clampMv2(
              nm2, mbToLeftEdge, mbToRightEdge, mbToTopEdge, mbToBottomEdge);
          if (nm2.row != 0 || nm2.col != 0) {
            nearCand = nm2;
            haveNear = true;
            final sad = sad16x16Subpel(
              srcY: effSrcY,
              srcYStride: effSrcYStride,
              ref: prevLast,
              mbRow: r,
              mbCol: c,
              mv: nm2,
              predBuf: predBuf,
            );
            if (sad + (useRdInterMode ? rdBias(nearMv) : nearSadBias) <
                bestSad) {
              bestSad = sad + (useRdInterMode ? rdBias(nearMv) : nearSadBias);
              bestMv = nm2;
              bestMode = 2;
            }
          }
        }

        // NEW candidate: integer search (seeded at nearest predictor if
        // we have one) + sub-pel refinement.
        if (clamped > 0) {
          // If predictorMotionSearch ran above, bestSad already includes
          // the ZEROMV RD bias; if not, add it here so NEW competes on
          // the same footing.
          if (!predictorMotionSearch) bestSad += rdBias(zeroMv);
          final MotionSearchResult refined;
          final pre = preMotion;
          if (pre != null) {
            refined = pre.resultAt(r * mbCols + c);
          } else {
            final MotionSearchResult integer;
            if (useDiamondMotionSearch) {
              integer = diamondIntegerMotionSearch(
                srcY: effSrcY,
                srcYStride: effSrcYStride,
                ref: prevLast,
                mbRow: r,
                mbCol: c,
                searchRange: clamped,
                mvRateBias: mvRateBias,
                sadPerBit: frameSadPerBit16,
                seedMv:
                    predictorMotionSearch && haveNearest ? nearestCand : null,
              );
            } else if (predictorMotionSearch && haveNearest) {
              integer = naiveIntegerMotionSearchSeeded(
                srcY: effSrcY,
                srcYStride: effSrcYStride,
                ref: prevLast,
                mbRow: r,
                mbCol: c,
                centerMv: nearestCand,
                searchRange: clamped,
                mvRateBias: mvRateBias,
                sadPerBit: frameSadPerBit16,
              );
            } else {
              integer = naiveIntegerMotionSearch(
                srcY: effSrcY,
                srcYStride: effSrcYStride,
                ref: prevLast,
                mbRow: r,
                mbCol: c,
                searchRange: clamped,
                mvRateBias: mvRateBias,
                sadPerBit: frameSadPerBit16,
              );
            }
            refined = subPelRefine
                ? subPelRefineSearch(
                    srcY: effSrcY,
                    srcYStride: effSrcYStride,
                    ref: prevLast,
                    mbRow: r,
                    mbCol: c,
                    integerMv: integer.mv,
                    sadPerBit: frameSadPerBit16,
                    fast: fastSubPelSearch,
                  )
                : integer;
          }
          if (refined.mv.row != 0 || refined.mv.col != 0) {
            final newBias = useRdInterMode
                ? rdBias(newMv, refined.mv)
                : (zeroMvSadBias > newMvSadBias ? zeroMvSadBias : newMvSadBias);
            if (refined.sad + newBias < bestSad) {
              bestSad = refined.sad + newBias;
              bestMv = refined.mv;
              bestMode = 3;
            }
          }
        }

        switch (bestMode) {
          case 1:
            pick = InterNearestMvMbSpec(refFrame: refLast);
            mi.refFrame = refLast;
            mi.yMode = nearestMv;
            mi.mv.row = nearestCand.row;
            mi.mv.col = nearestCand.col;
            break;
          case 2:
            pick = InterNearMvMbSpec(refFrame: refLast);
            mi.refFrame = refLast;
            mi.yMode = nearMv;
            mi.mv.row = nearCand.row;
            mi.mv.col = nearCand.col;
            break;
          case 3:
            pick = InterNewMvMbSpec(mv: bestMv, refFrame: refLast);
            mi.refFrame = refLast;
            mi.yMode = newMv;
            mi.mv.row = bestMv.row;
            mi.mv.col = bestMv.col;
            break;
          default:
            pick = const InterZeroMvMbSpec(refFrame: refLast);
            mi.refFrame = refLast;
            mi.yMode = zeroMv;
            mi.mv.row = 0;
            mi.mv.col = 0;
        }

        // P69: cross-ref RD bias helper. When useRdInterMode is on we
        // re-base bestSad so it represents the LAST pick's *full*
        // signalling rate (mode tree + refFrameBitCost(refLast)) and
        // each cross-ref candidate is compared with its own full rate
        // (refFrameBitCost(refX) + mvRefModeBitCost + maybe mvBitCost).
        // Cross-ref mvRefProbs default to vp8_mode_contexts row 0
        // because the per-ref cnt vector is not recomputed.
        const crossProbLast = 128, crossProbGf = 128;
        const crossMvRefProbs = <int>[7, 1, 1, 143];
        int crossRefRdBias(int refFrame, int modeToken, [Mv? mv]) {
          if (!useRdInterMode || frameSadPerBit16 <= 0) return 0;
          var rate = refFrameBitCost(refFrame, crossProbLast, crossProbGf) +
              mvRefModeBitCost(modeToken, crossMvRefProbs);
          if (modeToken == newMv) rate += mvBitCost(mv!, defaultMvContext);
          return (frameSadPerBit16 * rate) >> 8;
        }

        if (useRdInterMode && frameSadPerBit16 > 0) {
          bestSad += (frameSadPerBit16 *
                  refFrameBitCost(refLast, crossProbLast, crossProbGf)) >>
              8;
        }

        // Optional: NEWMV search against the GOLDEN reference. If a
        // valid (non-zero) refined MV beats the current best by
        // [goldenNewMvSadBias], switch the MB to NEWMV-from-GOLDEN.
        if (tryGoldenNewMv && clamped > 0) {
          final integerG = useDiamondMotionSearch
              ? diamondIntegerMotionSearch(
                  srcY: effSrcY,
                  srcYStride: effSrcYStride,
                  ref: prevGolden,
                  mbRow: r,
                  mbCol: c,
                  searchRange: clamped,
                  mvRateBias: mvRateBias,
                  sadPerBit: frameSadPerBit16,
                )
              : naiveIntegerMotionSearch(
                  srcY: effSrcY,
                  srcYStride: effSrcYStride,
                  ref: prevGolden,
                  mbRow: r,
                  mbCol: c,
                  searchRange: clamped,
                  mvRateBias: mvRateBias,
                  sadPerBit: frameSadPerBit16,
                );
          final refinedG = subPelRefine
              ? subPelRefineSearch(
                  srcY: effSrcY,
                  srcYStride: effSrcYStride,
                  ref: prevGolden,
                  mbRow: r,
                  mbCol: c,
                  integerMv: integerG.mv,
                  sadPerBit: frameSadPerBit16,
                  fast: fastSubPelSearch,
                )
              : integerG;
          if (refinedG.mv.row != 0 || refinedG.mv.col != 0) {
            final gBias = useRdInterMode
                ? crossRefRdBias(refGolden, newMv, refinedG.mv)
                : goldenNewMvSadBias;
            if (refinedG.sad + gBias < bestSad) {
              bestSad = refinedG.sad + gBias;
              pick = InterNewMvMbSpec(mv: refinedG.mv, refFrame: refGolden);
              mi.refFrame = refGolden;
              mi.yMode = newMv;
              mi.mv.row = refinedG.mv.row;
              mi.mv.col = refinedG.mv.col;
            }
          }
        }
        // Optional: also try ZEROMV against the GOLDEN reference. If it
        // beats the LAST-relative best by [goldenSadBias], switch the
        // MB's ref to GOLDEN (still ZEROMV, no MV bits spent).
        if (tryGoldenZeroMv) {
          final goldenZeroSad = sad16x16At(
            srcY: effSrcY,
            srcYStride: effSrcYStride,
            ref: prevGolden,
            mbRow: r,
            mbCol: c,
          );
          if (goldenZeroSad +
                  (useRdInterMode
                      ? crossRefRdBias(refGolden, zeroMv)
                      : goldenSadBias) <
              bestSad) {
            pick = const InterZeroMvMbSpec(refFrame: refGolden);
            mi.refFrame = refGolden;
            mi.yMode = zeroMv;
            mi.mv.row = 0;
            mi.mv.col = 0;
            bestSad = goldenZeroSad +
                (useRdInterMode ? crossRefRdBias(refGolden, zeroMv) : 0);
          }
        }
        // Symmetric ALTREF ZEROMV eval. Compared against the current
        // best (which may already be GOLDEN); the winner of the three
        // refs takes the slot.
        if (tryAltrefZeroMv) {
          final altrefZeroSad = sad16x16At(
            srcY: effSrcY,
            srcYStride: effSrcYStride,
            ref: prevAltref,
            mbRow: r,
            mbCol: c,
          );
          if (altrefZeroSad +
                  (useRdInterMode
                      ? crossRefRdBias(refAltref, zeroMv)
                      : altrefSadBias) <
              bestSad) {
            pick = const InterZeroMvMbSpec(refFrame: refAltref);
            mi.refFrame = refAltref;
            mi.yMode = zeroMv;
            mi.mv.row = 0;
            mi.mv.col = 0;
            bestSad = altrefZeroSad +
                (useRdInterMode ? crossRefRdBias(refAltref, zeroMv) : 0);
          }
        }
        // Symmetric ALTREF NEWMV search. Mirrors the GOLDEN NEWMV
        // block above.
        if (tryAltrefNewMv && clamped > 0) {
          final integerA = useDiamondMotionSearch
              ? diamondIntegerMotionSearch(
                  srcY: effSrcY,
                  srcYStride: effSrcYStride,
                  ref: prevAltref,
                  mbRow: r,
                  mbCol: c,
                  searchRange: clamped,
                  mvRateBias: mvRateBias,
                  sadPerBit: frameSadPerBit16,
                )
              : naiveIntegerMotionSearch(
                  srcY: effSrcY,
                  srcYStride: effSrcYStride,
                  ref: prevAltref,
                  mbRow: r,
                  mbCol: c,
                  searchRange: clamped,
                  mvRateBias: mvRateBias,
                  sadPerBit: frameSadPerBit16,
                );
          final refinedA = subPelRefine
              ? subPelRefineSearch(
                  srcY: effSrcY,
                  srcYStride: effSrcYStride,
                  ref: prevAltref,
                  mbRow: r,
                  mbCol: c,
                  integerMv: integerA.mv,
                  sadPerBit: frameSadPerBit16,
                  fast: fastSubPelSearch,
                )
              : integerA;
          if (refinedA.mv.row != 0 || refinedA.mv.col != 0) {
            final aBias = useRdInterMode
                ? crossRefRdBias(refAltref, newMv, refinedA.mv)
                : altrefNewMvSadBias;
            if (refinedA.sad + aBias < bestSad) {
              bestSad = refinedA.sad + aBias;
              pick = InterNewMvMbSpec(mv: refinedA.mv, refFrame: refAltref);
              mi.refFrame = refAltref;
              mi.yMode = newMv;
              mi.mv.row = refinedA.mv.row;
              mi.mv.col = refinedA.mv.col;
            }
          }
        }
        specs.add(pick);
      }
    }

    final segPair = _buildSegmentation(width, height, effSrcY, effSrcYStride);
    // Decide whether to refresh GOLDEN this inter. With a non-zero
    // [goldenRefreshPeriod] we refresh exactly every Nth inter since
    // the last keyframe, ignoring [refreshGoldenOnInter]; otherwise we
    // honour the static flag.
    final interIndex = _framesSinceKey + 1;
    final periodicGoldenRefresh = goldenRefreshPeriod > 0
        ? (interIndex % goldenRefreshPeriod == 0)
        : refreshGoldenOnInter;
    final refreshGoldenThisFrame =
        _pendingGoldenRequest || periodicGoldenRefresh;
    // Symmetric ALTREF refresh decision.
    final periodicAltrefRefresh = altrefRefreshPeriod > 0
        ? (interIndex % altrefRefreshPeriod == 0)
        : refreshAltrefOnInter;
    final refreshAltrefThisFrame =
        _pendingAltrefRequest || periodicAltrefRefresh;
    // Consume the external request — the next inter is now guaranteed
    // to carry a fresh golden, so subsequent inters revert to the
    // configured periodic/static schedule.
    _pendingGoldenRequest = false;
    _pendingAltrefRequest = false;
    PrecodedMbs? precoded;
    if (_wantPlan && segPair == null) {
      final plan = Int32List(3 * mbCount);
      for (var i = 0; i < mbCount; i++) {
        final m = miList[i];
        if (m.refFrame == refLast) {
          plan[3 * i] = refLast;
          plan[3 * i + 1] = m.mv.row;
          plan[3 * i + 2] = m.mv.col;
        }
      }
      _stepPrecoded = null;
      yield InterFramePlan(
        ref: prevLast,
        qi: frameQi,
        srcY: effSrcY,
        srcYStride: effSrcYStride,
        srcU: srcU,
        srcV: srcV,
        srcUvStride: srcUvStride,
        plan: plan,
      );
      precoded = _stepPrecoded;
      _stepPrecoded = null;
    }
    final enc = encodeInterFrame(
      width: width,
      height: height,
      qi: frameQi,
      srcY: effSrcY,
      srcU: srcU,
      srcV: srcV,
      srcYStride: effSrcYStride,
      srcUvStride: srcUvStride,
      mbs: specs,
      prevRef: prevLast,
      prevGolden: prevGolden,
      prevAltref: prevAltref,
      filterLevel: frameFilterLevel,
      sharpness: sharpness,
      filterType: filterType,
      mbNoCoeffSkip: mbNoCoeffSkip,
      probSkipFalse: probSkipFalse,
      refreshLast: true,
      refreshGolden: refreshGoldenThisFrame,
      refreshAltref: refreshAltrefThisFrame,
      log2NumTokenPartitions: log2NumTokenPartitions,
      segmentation: segPair?.spec,
      perMbSegmentIds: segPair?.ids,
      precoded: precoded,
    );

    final fresh = _refFromEnc(enc);
    _prevLast = fresh;
    _recordMotionSeeds(miList);
    if (refreshGoldenThisFrame) {
      _prevGolden = cloneRefFrame(fresh);
    }
    if (refreshAltrefThisFrame) {
      _prevAltref = cloneRefFrame(fresh);
    }
    _framesSinceKey += 1;
    rc?.update(frameBytes: enc.bytes.length, isKey: false, qi: frameQi);

    // Stats: walk specs/miList once to tally MB-mode + ref counts.
    var intraMbCount = 0;
    var zeroMvMbCount = 0;
    var nearestMvMbCount = 0;
    var nearMvMbCount = 0;
    var newMvMbCount = 0;
    var newMvLastMbCount = 0;
    var newMvGoldenMbCount = 0;
    var newMvAltrefMbCount = 0;
    var goldenRefMbCount = 0;
    var altrefRefMbCount = 0;
    var mvAbsSum = 0;
    var mvAbsMax = 0;
    var mvCount = 0;
    for (var i = 0; i < specs.length; i++) {
      final m = miList[i];
      if (m.refFrame == refIntra) {
        intraMbCount += 1;
        continue;
      }
      if (m.refFrame == refGolden) goldenRefMbCount += 1;
      if (m.refFrame == refAltref) altrefRefMbCount += 1;
      final ar = m.mv.row >= 0 ? m.mv.row : -m.mv.row;
      final ac = m.mv.col >= 0 ? m.mv.col : -m.mv.col;
      final amax = ar > ac ? ar : ac;
      mvAbsSum += amax;
      if (amax > mvAbsMax) mvAbsMax = amax;
      mvCount += 1;
      switch (m.yMode) {
        case nearestMv:
          nearestMvMbCount += 1;
          break;
        case nearMv:
          nearMvMbCount += 1;
          break;
        case newMv:
          newMvMbCount += 1;
          if (m.refFrame == refGolden) {
            newMvGoldenMbCount += 1;
          } else if (m.refFrame == refAltref) {
            newMvAltrefMbCount += 1;
          } else {
            newMvLastMbCount += 1;
          }
          break;
        default:
          zeroMvMbCount += 1;
      }
    }
    final stats = Vp8FrameStats(
      frameIndex: _cum._framesEncoded,
      isKeyframe: false,
      qi: frameQi,
      filterLevel: frameFilterLevel,
      totalMbCount: mbCount,
      intraMbCount: intraMbCount,
      zeroMvMbCount: zeroMvMbCount,
      nearestMvMbCount: nearestMvMbCount,
      nearMvMbCount: nearMvMbCount,
      newMvMbCount: newMvMbCount,
      newMvLastMbCount: newMvLastMbCount,
      newMvGoldenMbCount: newMvGoldenMbCount,
      newMvAltrefMbCount: newMvAltrefMbCount,
      goldenRefMbCount: goldenRefMbCount,
      altrefRefMbCount: altrefRefMbCount,
      denoisedMbCount: dn?.lastDenoisedMbCount ?? 0,
      staticShortCircuitMbCount: staticShortCircuitMbCount,
      bytesEmitted: enc.bytes.length,
      meanAbsMvQuarterPel: mvCount == 0 ? 0.0 : mvAbsSum / mvCount,
      maxAbsMvQuarterPel: mvAbsMax,
      encodeDurationMicros: sw.elapsedMicroseconds,
      psnrY: computePsnr
          ? _psnrY(srcY, srcYStride, enc.reconY, enc.yStride, width, height)
          : 0.0,
    );
    _lastStats = stats;
    _cum._accumulate(stats, isKey: false);
    onFrameEncoded?.call(stats);
    _stepResult = EncodedVp8Frame(
      bytes: enc.bytes,
      isKey: false,
      reconY: enc.reconY,
      reconU: enc.reconU,
      reconV: enc.reconV,
      yStride: enc.yStride,
      uvStride: enc.uvStride,
      stats: stats,
    );
    return;
  }

  Int32List? _motionSeeds;

  /// LAST-reference MVs (row, col per MB, 1/8 pel; zero for other MBs) of
  /// the previous frame: seeds for a [MotionField] search of the next frame.
  /// Null before the first frame.
  Int32List? get motionSeeds => _motionSeeds;

  /// The reference the next inter frame predicts from (null before the
  /// first frame). A [MotionField] must be computed against this object.
  RefFrame? get lastRef => _prevLast;

  /// Search settings for a [MotionField] matching this encoder, or null if
  /// its NEW-motion search cannot be precomputed (temporal denoiser or MV
  /// rate costs enabled).
  MotionSearchParams? get motionSearchParams =>
      (denoiser != null || useMvRateCost)
          ? null
          : MotionSearchParams(
              searchRange: searchRange.clamp(0, 16),
              diamond: useDiamondMotionSearch,
              subPel: subPelRefine,
              fastSubPel: fastSubPelSearch,
              mvRateBias: mvRateBias,
            );

  void _recordMotionSeeds(List<ModeInfo>? miList) {
    final n = (width >> 4) * (height >> 4);
    final s = _motionSeeds ??= Int32List(2 * n);
    if (miList == null) {
      s.fillRange(0, s.length, 0);
      return;
    }
    for (var i = 0; i < n; i++) {
      final m = miList[i];
      final last = m.refFrame == refLast;
      s[2 * i] = last ? m.mv.row : 0;
      s[2 * i + 1] = last ? m.mv.col : 0;
    }
  }

  RefFrame _refFromEnc(EncodedKeyframe enc) {
    final ref = RefFrame(width: width, height: height);
    refFrameFromPlanes(
      dst: ref,
      srcY: enc.reconY,
      srcYStride: enc.yStride,
      srcU: enc.reconU,
      srcV: enc.reconV,
      srcUvStride: enc.uvStride,
    );
    return ref;
  }

  /// Build a unified `EncoderSegmentation` + per-MB id map combining
  /// [roiRect] (segment 1, [roiQiDelta]) and the [activityAq] classifier
  /// (segment 2 = smooth/[aqSmoothQiDelta], segment 3 = textured/
  /// [aqTexturedQiDelta]). Returns null when neither feature is active.
  /// ROI MBs always win over activity classification.
  ({EncoderSegmentation spec, Uint8List ids})? _buildSegmentation(
      int w, int h, Uint8List srcY, int srcYStride) {
    final r = roiRect;
    if (r == null && !activityAq) return null;
    final mbCols = w >> 4;
    final mbRows = h >> 4;
    final ids = Uint8List(mbCols * mbRows);

    if (activityAq) {
      for (var mr = 0; mr < mbRows; mr++) {
        for (var mc = 0; mc < mbCols; mc++) {
          final variance = _mbLumaVariance(srcY, srcYStride, mr, mc);
          if (variance <= aqSmoothVarThreshold) {
            ids[mr * mbCols + mc] = 2;
          } else if (variance >= aqTexturedVarThreshold) {
            ids[mr * mbCols + mc] = 3;
          }
        }
      }
    }

    if (r != null) {
      final mbX0 = r.x >> 4;
      final mbY0 = r.y >> 4;
      final mbX1 = (r.x + r.width + 15) >> 4;
      final mbY1 = (r.y + r.height + 15) >> 4;
      for (var mr = mbY0; mr < mbY1 && mr < mbRows; mr++) {
        for (var mc = mbX0; mc < mbX1 && mc < mbCols; mc++) {
          ids[mr * mbCols + mc] = 1;
        }
      }
    }

    final spec = EncoderSegmentation(qiDeltas: [
      0,
      r != null ? roiQiDelta : 0,
      activityAq ? aqSmoothQiDelta : 0,
      activityAq ? aqTexturedQiDelta : 0,
    ]);
    return (spec: spec, ids: ids);
  }

  /// Mean of (sample - mean)^2 over a 16x16 luma block, computed as
  /// (sum_of_squares / 256 - (sum/256)^2). Stays in plain int math.
  int _mbLumaVariance(Uint8List srcY, int srcYStride, int mbRow, int mbCol) {
    final base = mbRow * 16 * srcYStride + mbCol * 16;
    var sum = 0;
    var sumSq = 0;
    for (var r = 0; r < 16; r++) {
      final rowOff = base + r * srcYStride;
      for (var c = 0; c < 16; c++) {
        final v = srcY[rowOff + c];
        sum += v;
        sumSq += v * v;
      }
    }
    final mean = sum >> 8; // sum / 256
    return (sumSq >> 8) - mean * mean;
  }

  /// Mean absolute difference of source luma vs `ref.y` over the
  /// visible frame, used by the scene-cut detector. O(width*height).
  double _meanAbsDiffY(Uint8List srcY, int srcYStride, RefFrame ref) {
    final ys = ref.yStride;
    final origin = ref.yOrigin;
    var sum = 0;
    for (var r = 0; r < height; r++) {
      final srcRow = r * srcYStride;
      final refRow = origin + r * ys;
      for (var c = 0; c < width; c++) {
        final d = srcY[srcRow + c] - ref.y[refRow + c];
        sum += d >= 0 ? d : -d;
      }
    }
    return sum / (width * height);
  }

  static double _psnrY(Uint8List srcY, int srcYStride, Uint8List reconY,
      int reconStride, int w, int h) {
    var sse = 0;
    for (var r = 0; r < h; r++) {
      final sRow = r * srcYStride;
      final dRow = r * reconStride;
      for (var c = 0; c < w; c++) {
        final d = srcY[sRow + c] - reconY[dRow + c];
        sse += d * d;
      }
    }
    if (sse == 0) return 99.0;
    final mse = sse / (w * h);
    final psnr = 10.0 * (math.log(255.0 * 255.0 / mse) / math.ln10);
    return psnr > 99.0 ? 99.0 : psnr;
  }
}

/// Map a VP8 quantizer index in [0,127] to an in-loop deblocking
/// filter_level in [min,max] (clamped to [0,63] by the bitstream).
///
/// Formula is a simple linear ramp inspired by libvpx's
/// `pick_filter_level_fast` mid-range behaviour: filter strength rises
/// with qi so that block edges introduced by coarser quantization are
/// progressively smoothed. At qi=0 the result is `min`; at qi>=85 the
/// result saturates at `max` (typically 63).
int deriveLoopFilterLevel(int qi, {int min = 0, int max = 63}) {
  if (qi < 0) qi = 0;
  if (qi > 127) qi = 127;
  // (qi * 6 + 6) >> 3 gives ~0..96; clamp into [min,max].
  var lvl = (qi * 6 + 6) >> 3;
  if (lvl < min) lvl = min;
  if (lvl > max) lvl = max;
  return lvl;
}
