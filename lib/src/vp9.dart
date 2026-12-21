// VP9 in pure Dart (no native library), ported from libvpx 1.16.0 (BSD; see
// LICENSES/vp9.txt) into lib/src/vp9_dart. The decoder covers profiles 0
// and 1 (8-bit) and matches the published MD5s of all 281 libvpx test
// vectors; the encoder is libvpx's real-time path and produces packets
// byte-identical to libvpx's for the same settings.

import 'dart:typed_data';

import 'video_frame.dart';
import 'vp9_dart/decoder.dart';
import 'vp9_dart/encoder.dart';
import 'vpx.dart' show EncodedFrame;

/// Decodes VP9 to I420 frames, in pure Dart.
///
/// Output is identical to libvpx's. Measured on one core (AOT): about
/// 110-195 fps at 352x288, 22 fps at 1280x720 and 10 fps at 1920x1080.
/// [VpxDecoder] uses it for VP9 when libvpx isn't available.
///
/// Only 4:2:0 streams (profile 0, what WebRTC sends) can be returned as
/// [I420Frame]; 4:2:2, 4:4:0 and 4:4:4 streams (profile 1) are decoded but
/// rejected with a [FormatException].
class Vp9DecoderDart {
  final Vp9Decoder _dec = Vp9Decoder();
  bool _closed = false;

  /// Decodes one compressed frame (which may be a superframe). Returns null
  /// when no frame is shown. Throws [FormatException] on a malformed frame.
  I420Frame? decode(Uint8List data) {
    if (_closed) throw StateError('Vp9DecoderDart is closed');
    final List<Vp9Frame> frames;
    try {
      frames = _dec.decode(data);
    } on Vp9DecodeException catch (e) {
      throw FormatException('invalid VP9 frame: ${e.message}');
    } on Error catch (e) {
      throw FormatException('invalid VP9 frame: $e');
    }
    if (frames.isEmpty) return null;
    final f = frames.last;
    if (f.subsamplingX != 1 || f.subsamplingY != 1) {
      throw const FormatException(
          'VP9 stream is not 4:2:0; only I420 output is supported');
    }
    return I420Frame(width: f.width, height: f.height, data: f.toBytes());
  }

  void close() => _closed = true;
}

/// Encodes I420 frames to VP9, in pure Dart.
///
/// A port of libvpx's real-time VP9 encoder (one pass, no lag, as WebRTC
/// uses it): CBR rate control, cyclic-refresh adaptive quantization and
/// real-time [speed] 5-8. With the same settings the packets are
/// byte-identical to libvpx's (`VP8E_SET_CPUUSED` = [speed], deadline
/// `VPX_DL_REALTIME`, `rc_end_usage` = CBR, `VP9E_SET_AQ_MODE` = 3).
///
/// Measured on one core (AOT), roughly 5-6x slower than libvpx's generic C
/// build:
///
/// | speed | 352x288 | 1280x720 |
/// |---|---|---|
/// | 5 | ~6 fps | ~2 fps |
/// | 6 | ~8 fps | ~2.6 fps |
/// | 7 (default) | ~12 fps | ~3.8 fps |
/// | 8 | ~15 fps | ~4.8 fps |
///
/// Use [VpxEncoder] (libvpx) for live video where available.
///
/// [keyframeInterval] is the maximum distance between keyframes
/// (`kf_max_dist`). [dropFrameThreshold] (0-100, `rc_dropframe_thresh`)
/// lets the rate controller drop frames when the buffer runs low; 0 never
/// drops.
class Vp9EncoderDart {
  Vp9EncoderDart({
    required this.width,
    required this.height,
    int fps = 30,
    int bitrate = 1000000,
    int speed = 7,
    int keyframeInterval = 3000,
    int dropFrameThreshold = 0,
  }) : _enc = Vp9Encoder(Vp9EncoderConfig(
          width: width,
          height: height,
          timebaseDen: _checkFps(fps),
          targetBitrateKbps: _kbps(bitrate),
          speed: speed,
          kfMaxDist: keyframeInterval,
          dropFrameThreshold: dropFrameThreshold,
        ));

  static int _checkFps(int fps) {
    if (fps < 1) throw ArgumentError.value(fps, 'fps', 'must be positive');
    return fps;
  }

  static int _kbps(int bitrate) {
    if (bitrate < 1000) {
      throw ArgumentError.value(bitrate, 'bitrate', 'must be >= 1000 bit/s');
    }
    return bitrate ~/ 1000;
  }

  final int width;
  final int height;
  final Vp9Encoder _enc;
  bool _closed = false;

  /// Encodes one tightly packed I420 frame. A frame the rate controller
  /// drops comes back with empty [EncodedFrame.data]: send nothing.
  EncodedFrame encode(Uint8List i420, {bool forceKeyframe = false}) {
    if (_closed) throw StateError('Vp9EncoderDart is closed');
    final ySize = width * height;
    final cSize = ((width + 1) >> 1) * ((height + 1) >> 1);
    if (i420.length < ySize + 2 * cSize) {
      throw ArgumentError('i420 is smaller than ${width}x$height');
    }
    final pkt = _enc.encode(
      Uint8List.sublistView(i420, 0, ySize),
      Uint8List.sublistView(i420, ySize, ySize + cSize),
      Uint8List.sublistView(i420, ySize + cSize, ySize + 2 * cSize),
      forceKeyframe: forceKeyframe,
    );
    // Profile 0 uncompressed header: frame_marker(2) profile(2)
    // show_existing_frame(1) frame_type(1, 0 = key).
    final key = pkt.isNotEmpty && (pkt[0] & 0x0C) == 0;
    return EncodedFrame(pkt, key);
  }

  /// Changes the target bitrate (bit/s) from the next frame on.
  void setBitrate(int bitrate) {
    if (_closed) throw StateError('Vp9EncoderDart is closed');
    _enc.setBitrate(_kbps(bitrate));
  }

  void close() => _closed = true;
}
