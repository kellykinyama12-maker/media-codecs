// VP8 in pure Dart (no native library): the decoder is byte-exact with
// libvpx 1.16.0 (all 62 official test vectors, plus cross-checks against
// libvpx-encoded streams); the encoder is experimental. Both are vendored
// from dart_vp8 (https://github.com/KellyKinyama/dart_vp8) at 42dc37b plus
// its inverse-Walsh fix 624f029, without the WebM/EBML containers, into
// lib/src/vp8_dart (BSD; see LICENSES/vp8.txt).

import 'dart:typed_data';

import 'video_frame.dart';
import 'vp8_dart/decoder.dart';
import 'vp8_dart/encoder/parallel_motion.dart';
import 'vp8_dart/encoder/rate_control.dart';
import 'vp8_dart/encoder/vp8_encoder.dart';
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

/// Encodes I420 frames to VP8, in pure Dart. **Experimental.**
///
/// The bitstream is valid VP8 (libvpx decodes it to exactly the encoder's
/// own reconstruction). Rate control is model-based CBR: it holds the
/// target bitrate (within ~1% on test content) without dropping frames
/// in steady state, dropping only when a burst overfills the buffer.
///
/// [speed] trades compression for encode time. Measured on one core (AOT)
/// at a fixed bitrate on synthetic content (textured and smooth panning);
/// the PSNR cost is relative to speed 0:
///
/// | speed | 640x480 | 1280x720 | PSNR cost |
/// |---|---|---|---|
/// | 0 (default): exhaustive ±4 pel search, iterated sub-pel | ~42 fps | ~13 fps | — |
/// | 1: step search, libvpx's 5-point sub-pel step | ~60 fps | ~17 fps | 0–0.2 dB |
/// | 2: step search, whole-pel motion only | ~100 fps | ~28–30 fps | 0.1–0.6 dB |
///
/// [encodeAsync] with [threads] >= 2 spreads the motion search and the
/// coding of inter macroblocks over worker isolates, at the same quality.
/// Measured (textured content, speed 0 / 1): 640x480 ~75 / ~88 fps on 2
/// threads, ~97 / ~119 fps on 4, ~112 / ~125 fps on 8; 1280x720 ~25 / ~28,
/// ~35 / ~42 and ~42 / ~46 fps. Gains flatten beyond 4 threads, as the
/// mode decision, bitstream writing and loop filter stay sequential.
///
/// For comparison, libvpx's generic C build runs at about 58 fps at
/// 640x480. Use [VpxEncoder] (libvpx) for live HD video where available.
///
/// [width] and [height] must be multiples of 16.
class Vp8EncoderDart {
  Vp8EncoderDart({
    required this.width,
    required this.height,
    int fps = 30,
    int bitrate = 1000000,
    int keyframeInterval = 300,
    int speed = 0,
    this.threads = 1,
  }) : _enc = Vp8Encoder(
          width: width,
          height: height,
          keyframeInterval: keyframeInterval,
          mbNoCoeffSkip: true,
          autoLoopFilter: true,
          useDiamondMotionSearch: _checkSpeed(speed) >= 1,
          fastSubPelSearch: speed == 1,
          subPelRefine: speed < 2,
          computePsnr: false,
          rateController: ModelCbrRateController(
            targetBitrateBps: bitrate,
            framerate: fps.toDouble(),
            pixels: width * height,
          ),
        );

  static int _checkSpeed(int speed) {
    if (speed < 0 || speed > 2) {
      throw ArgumentError.value(speed, 'speed', 'must be 0, 1 or 2');
    }
    return speed;
  }

  final int width;
  final int height;

  /// Cores [encodeAsync] may use. With 2 or more, the motion search of each
  /// frame runs on worker isolates. [encode] always uses one core.
  final int threads;

  final Vp8Encoder _enc;
  bool _closed = false;
  MotionWorkerPool? _pool;
  Future<MotionWorkerPool>? _poolStart;
  Future<void> _queue = Future.value();
  int _inFlight = 0;

  /// Encodes one tightly packed I420 frame. A frame the rate controller
  /// drops comes back with empty [EncodedFrame.data]: send nothing.
  EncodedFrame encode(Uint8List i420, {bool forceKeyframe = false}) {
    if (_closed) throw StateError('Vp8EncoderDart is closed');
    if (_inFlight > 0) {
      throw StateError('encode() called while encodeAsync() is pending');
    }
    return _encode(i420, forceKeyframe, null);
  }

  /// As [encode], using [threads] cores: the motion search and the coding of
  /// inter macroblocks run on worker isolates (started on the first call)
  /// while this isolate takes a share.
  /// Calls are processed in order. The output is valid VP8 but not
  /// byte-identical to [encode]: the parallel search is seeded from the
  /// previous frame's motion rather than from neighbouring macroblocks.
  Future<EncodedFrame> encodeAsync(Uint8List i420,
      {bool forceKeyframe = false}) {
    if (_closed) throw StateError('Vp8EncoderDart is closed');
    _checkSize(i420);
    _inFlight++;
    final result = _queue.then((_) => _encodeParallel(i420, forceKeyframe));
    _queue = result.then((_) {}, onError: (_) {}).whenComplete(() {
      _inFlight--;
      if (_closed && _inFlight == 0) _pool?.close();
    });
    return result;
  }

  Future<EncodedFrame> _encodeParallel(Uint8List i420, bool forceKey) async {
    final ref = _enc.lastRef;
    final params = _enc.motionSearchParams;
    if (threads < 2 || ref == null || forceKey || params == null) {
      return _encode(i420, forceKey, null);
    }
    final pool = _pool ??= await (_poolStart ??=
        MotionWorkerPool.start(width: width, height: height, threads: threads));
    final ySize = width * height;
    final cSize = (width ~/ 2) * (height ~/ 2);
    final motion = await pool.search(
      srcY: Uint8List.sublistView(i420, 0, ySize),
      ref: ref,
      seeds: _enc.motionSeeds,
      params: params,
    );
    final f = await _enc.encodeFrameAsync(
      srcY: Uint8List.sublistView(i420, 0, ySize),
      srcU: Uint8List.sublistView(i420, ySize, ySize + cSize),
      srcV: Uint8List.sublistView(i420, ySize + cSize, ySize + 2 * cSize),
      srcYStride: width,
      srcUvStride: width ~/ 2,
      motion: motion,
      precode: pool.code,
    );
    return EncodedFrame(f.isDropped ? Uint8List(0) : f.bytes, f.isKey);
  }

  void _checkSize(Uint8List i420) {
    final ySize = width * height;
    final cSize = (width ~/ 2) * (height ~/ 2);
    if (i420.length < ySize + 2 * cSize) {
      throw ArgumentError('i420 is smaller than ${width}x$height');
    }
  }

  EncodedFrame _encode(
      Uint8List i420, bool forceKeyframe, MotionField? motion) {
    _checkSize(i420);
    final ySize = width * height;
    final cSize = (width ~/ 2) * (height ~/ 2);
    final f = _enc.encodeFrame(
      srcY: Uint8List.sublistView(i420, 0, ySize),
      srcU: Uint8List.sublistView(i420, ySize, ySize + cSize),
      srcV: Uint8List.sublistView(i420, ySize + cSize, ySize + 2 * cSize),
      srcYStride: width,
      srcUvStride: width ~/ 2,
      forceKey: forceKeyframe ? true : null,
      motion: motion,
    );
    return EncodedFrame(f.isDropped ? Uint8List(0) : f.bytes, f.isKey);
  }

  /// Releases the encoder. Worker isolates stop once pending [encodeAsync]
  /// calls have finished.
  void close() {
    if (_closed) return;
    _closed = true;
    if (_inFlight == 0) {
      _pool?.close();
      // A pool still starting is closed when it arrives.
      _poolStart?.then((p) => p.close(), onError: (_) {});
    }
  }
}
