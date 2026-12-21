// VP8 in pure Dart (no native library). The decoder is byte-exact with
// libvpx 1.16.0 (all 62 official test vectors, plus cross-checks against
// libvpx-encoded streams); it is vendored from dart_vp8
// (https://github.com/KellyKinyama/dart_vp8) at 42dc37b plus its
// inverse-Walsh fix 624f029, without the WebM/EBML containers (BSD; see
// LICENSES/vp8.txt). The encoder is a port of libvpx 1.16.0's real-time
// VP8 encoder (BSD) whose packets are byte-identical to libvpx's.

import 'dart:math' as math;
import 'dart:typed_data';

import 'video_frame.dart';
import 'vp8_dart/decoder.dart';
import 'vp8_dart/encoder.dart';
import 'vp8_dart/temporal_layers.dart';
import 'vpx.dart' show EncodedFrame;

/// Decodes VP8 to I420 frames, in pure Dart.
///
/// Output is identical to libvpx's. Roughly 3-4x slower than libvpx's C
/// decoder: about 80 fps at 640x480 and 30 fps at 1280x720 on one core
/// (AOT). [VpxDecoder] uses it for VP8 when libvpx isn't available.
class Vp8DecoderDart {
  final Vp8Decoder _dec = Vp8Decoder();
  bool _closed = false;

  /// Decodes one compressed frame. Returns null for a frame that is not
  /// shown (a hidden alt-ref update). Throws [FormatException] on a
  /// malformed frame.
  I420Frame? decode(Uint8List data) {
    if (_closed) throw StateError('Vp8DecoderDart is closed');
    final DecodedFrame f;
    try {
      f = _dec.decodeBytes(data);
    } on FormatException {
      rethrow;
    } on Error catch (e) {
      // Truncated or corrupt input can fail inside the decoder.
      throw FormatException('invalid VP8 frame: $e');
    }
    if (!f.isShown) return null;
    final w = f.width, h = f.height;
    final cw = (w + 1) ~/ 2, ch = (h + 1) ~/ 2;
    final out = Uint8List(I420Frame.sizeFor(w, h));
    var o = 0;
    for (var r = 0; r < h; r++, o += w) {
      out.setRange(o, o + w, f.y, r * f.yStride);
    }
    for (final plane in [f.u, f.v]) {
      for (var r = 0; r < ch; r++, o += cw) {
        out.setRange(o, o + cw, plane, r * f.uvStride);
      }
    }
    return I420Frame(width: w, height: h, data: out);
  }

  void close() => _closed = true;
}

/// Encodes I420 frames to VP8, in pure Dart.
///
/// A port of libvpx's real-time VP8 encoder configured the way WebRTC's
/// LibvpxVp8Encoder configures it: one pass, no lag, deadline
/// `VPX_DL_REALTIME`, CBR with 1000/500/600 ms buffers, 100% undershoot and
/// 15% overshoot, quantizers [minQuantizer]..[maxQuantizer], static
/// threshold, the max intra bitrate WebRTC derives from the frame rate,
/// cyclic refresh, and WebRTC's temporal layer patterns
/// (DefaultTemporalLayers) with their per-frame reference / update flags.
/// With the same settings and input the packets are byte-identical to
/// libvpx 1.16.0's.
///
/// [speed] is libvpx's `VP8E_SET_CPUUSED`: -6 (the default, as WebRTC on
/// desktop) and -8 / -10 / -12 (WebRTC on mobile) select a fixed speed
/// (higher is faster). -16..-4 are supported and deterministic. 0..16 let
/// libvpx pick the speed from the measured encode time, which depends on
/// the wall clock, so that output is not reproducible. -3..-1 (libvpx's
/// RD mode decision) are not supported.
///
/// Measured on one core (AOT, real content at ~800 / 1500 kbit/s), roughly
/// 1.5x slower than libvpx's generic C build:
///
/// | speed | 640x480 | 1280x720 |
/// |---|---|---|
/// | -6 (default) | ~90 fps | ~30 fps |
/// | -8 | ~115 fps | ~35 fps |
/// | -12 | ~150 fps | ~45 fps |
///
/// With one temporal layer WebRTC's pattern predicts from the last frame
/// only, which is ~15% faster still.
///
/// Any frame size from 1x1 up is accepted. [keyframeInterval] is the
/// maximum distance between key frames (`kf_max_dist`; 0 disables
/// automatic key frames). [temporalLayers] (1-4) selects WebRTC's
/// temporal pattern; [EncodedFrame.temporalLayerId] tells each frame's
/// layer. [errorResilient] defaults to on with temporal layers, as in
/// WebRTC. [dropFrameThreshold] (0-100, `rc_dropframe_thresh`; WebRTC uses
/// 30) lets the rate controller drop frames when the buffer runs low.
/// [tokenPartitions] is log2 of the number of token partitions (0-3).
/// [staticThreshold] is `VP8E_SET_STATIC_THRESHOLD`. [screenContent] is
/// `VP8E_SET_SCREEN_CONTENT_MODE` (0-2; for screen sharing WebRTC uses 2,
/// which also drops frames on large overshoots, with a static threshold of
/// 100 and a minimum quantizer of 12).
class Vp8EncoderDart {
  Vp8EncoderDart({
    required this.width,
    required this.height,
    int fps = 30,
    int bitrate = 1000000,
    int keyframeInterval = 3000,
    int speed = -6,
    this.threads = 1,
    int temporalLayers = 1,
    bool? errorResilient,
    int dropFrameThreshold = 0,
    int tokenPartitions = 0,
    int staticThreshold = 1,
    int screenContent = 0,
    int minQuantizer = 2,
    int maxQuantizer = 56,
  })  : _layers = Vp8TemporalLayers(_checkLayers(temporalLayers)),
        _fps = _checkFps(fps) {
    if (threads < 1) throw ArgumentError.value(threads, 'threads');
    if (keyframeInterval < 0) {
      throw ArgumentError.value(keyframeInterval, 'keyframeInterval');
    }
    final kbps = _kbps(bitrate);
    final tl = _layers;
    _enc = Vp8Encoder(Vp8EncoderConfig(
      width: width,
      height: height,
      timebaseDen: fps,
      targetBitrateKbps: kbps,
      cpuUsed: speed,
      autoKeyframes: keyframeInterval > 0,
      kfMaxDist: keyframeInterval > 0 ? keyframeInterval : 3000,
      errorResilient: (errorResilient ?? temporalLayers > 1) ? 1 : 0,
      dropFrameThreshold: dropFrameThreshold,
      minQuantizer: minQuantizer,
      maxQuantizer: maxQuantizer,
      staticThreshold: staticThreshold,
      tokenPartitions: tokenPartitions,
      maxIntraBitratePct: math.max(300, 600 * fps ~/ 20),
      screenContentMode: screenContent,
      tsNumberLayers: temporalLayers,
      tsTargetBitrate: temporalLayers > 1 ? tl.layerBitrates(kbps) : null,
      tsRateDecimator: temporalLayers > 1 ? tl.rateDecimators : null,
      tsPeriodicity: temporalLayers > 1 ? tl.periodicity : 0,
      tsLayerId: temporalLayers > 1 ? tl.layerIds : null,
    ));
  }

  static int _checkFps(int fps) {
    if (fps < 1) throw ArgumentError.value(fps, 'fps', 'must be positive');
    return fps;
  }

  static int _checkLayers(int n) {
    if (n < 1 || n > 4) {
      throw ArgumentError.value(n, 'temporalLayers', 'must be 1..4');
    }
    return n;
  }

  static int _kbps(int bitrate) {
    if (bitrate < 1000) {
      throw ArgumentError.value(bitrate, 'bitrate', 'must be >= 1000 bit/s');
    }
    return bitrate ~/ 1000;
  }

  final int width;
  final int height;

  /// Cores [encodeAsync] may use. Kept for compatibility: the encoder runs on
  /// one core (libvpx's row-parallel encoder is not ported), and the output
  /// is libvpx's with g_threads = 1.
  final int threads;

  final int _fps;
  final Vp8TemporalLayers _layers;
  late final Vp8Encoder _enc;
  bool _closed = false;
  Future<void> _queue = Future.value();
  int _inFlight = 0;

  /// The number of temporal layers.
  int get temporalLayers => _layers.numLayers;

  /// Encodes one tightly packed I420 frame. A frame the rate controller
  /// drops comes back with empty [EncodedFrame.data]: send nothing.
  EncodedFrame encode(Uint8List i420, {bool forceKeyframe = false}) {
    if (_closed) throw StateError('Vp8EncoderDart is closed');
    if (_inFlight > 0) {
      throw StateError('encode() called while encodeAsync() is pending');
    }
    return _encode(i420, forceKeyframe);
  }

  /// As [encode], asynchronously (on this isolate); calls are processed in
  /// order.
  Future<EncodedFrame> encodeAsync(Uint8List i420,
      {bool forceKeyframe = false}) {
    if (_closed) throw StateError('Vp8EncoderDart is closed');
    _checkSize(i420);
    _inFlight++;
    final result = _queue.then((_) => _encode(i420, forceKeyframe));
    _queue = result.then((_) {}, onError: (_) {}).whenComplete(() {
      _inFlight--;
    });
    return result;
  }

  void _checkSize(Uint8List i420) {
    final cSize = ((width + 1) >> 1) * ((height + 1) >> 1);
    if (i420.length < width * height + 2 * cSize) {
      throw ArgumentError('i420 is smaller than ${width}x$height');
    }
  }

  EncodedFrame _encode(Uint8List i420, bool forceKeyframe) {
    _checkSize(i420);
    final ySize = width * height;
    final cSize = ((width + 1) >> 1) * ((height + 1) >> 1);
    final lf = _layers.next(keyframe: forceKeyframe);
    final pkt = _enc.encode(
      Uint8List.sublistView(i420, 0, ySize),
      Uint8List.sublistView(i420, ySize, ySize + cSize),
      Uint8List.sublistView(i420, ySize + cSize, ySize + 2 * cSize),
      flags: lf.flags,
      temporalLayerId: temporalLayers > 1 ? lf.layerId : null,
    );
    // Frame tag bit 0: 0 = key frame.
    final key = pkt.isNotEmpty && (pkt[0] & 1) == 0;
    _layers.onEncoded(dropped: pkt.isEmpty, keyframe: key);
    return EncodedFrame(pkt, key, temporalLayerId: key ? 0 : lf.layerId);
  }

  /// Changes the target bitrate (bit/s) from the next frame on. With
  /// temporal layers it is split as WebRTC does, unless [layerBitrates]
  /// gives each layer's own bitrate (bit/s, base layer first); the total is
  /// then their sum and [bitrate] is ignored.
  void setBitrate(int bitrate, {List<int>? layerBitrates}) {
    if (_closed) throw StateError('Vp8EncoderDart is closed');
    final int kbps;
    final List<int> cumulative;
    if (layerBitrates != null) {
      if (layerBitrates.length != temporalLayers ||
          layerBitrates.any((b) => b < 0)) {
        throw ArgumentError.value(layerBitrates, 'layerBitrates',
            'needs one non-negative bitrate per temporal layer');
      }
      // WebRTC's OnRatesUpdated: accumulate in bit/s, then kbit/s.
      var sum = 0;
      cumulative = [for (final b in layerBitrates) (sum += b) ~/ 1000];
      kbps = _kbps(sum);
    } else {
      kbps = _kbps(bitrate);
      cumulative = _layers.layerBitrates(kbps);
    }
    _enc.setBitrate(kbps, layerKbps: temporalLayers > 1 ? cumulative : null);
  }

  /// The frame rate the encoder was configured with.
  int get fps => _fps;

  void close() => _closed = true;
}
