// Web / no-FFI stub for the native codecs. Substituted for `native_io.dart`
// when `dart:ffi` is unavailable so the package still imports on the web. The
// pure-Dart codecs (G.711, linear PCM, G722EncoderDart/DecoderDart) work here;
// the native-backed ones throw if actually constructed.

import 'dart:typed_data';

import '../video_frame.dart';

Never _unsupported(String name) => throw UnsupportedError(
      '$name needs the native mediacodecs_ffi library, which is unavailable on '
      'this platform (e.g. web). Use the pure-Dart codecs instead: '
      'G711Encoder/G711Decoder, PcmEncoder/PcmDecoder, or '
      'G722EncoderDart/G722DecoderDart.',
    );

/// Native build/version string (native codecs are unavailable here).
String codecsVersion() => 'mediacodecs (native unavailable on this platform)';

bool get haveOpus => false;
bool get haveVpx => false;
bool get haveH264 => false;

/// False here (the native shim is absent); the pure-Dart `G722EncoderDart` /
/// `G722DecoderDart` still work on every platform.
bool get haveG722 => false;

/// Mirror of the native error type so catching code compiles everywhere.
class NativeLibraryNotFoundError extends Error {
  NativeLibraryNotFoundError(this.message);
  final String message;
  @override
  String toString() => 'NativeLibraryNotFoundError: $message';
}

class OpusEncoder {
  factory OpusEncoder({
    int sampleRate = 48000,
    int channels = 1,
    int bitrate = 64000,
  }) =>
      _unsupported('OpusEncoder');
  Uint8List encode(Int16List pcm, int frames) => _unsupported('OpusEncoder');
  void close() {}
}

class OpusDecoder {
  factory OpusDecoder({int sampleRate = 48000, int channels = 1}) =>
      _unsupported('OpusDecoder');
  Int16List decode(Uint8List packet) => _unsupported('OpusDecoder');
  void close() {}
}

class G722Encoder {
  factory G722Encoder({int sampleRate = 16000, int bitrate = 64000}) =>
      _unsupported('G722Encoder');
  Uint8List encode(Int16List pcm) => _unsupported('G722Encoder');
  void close() {}
}

class G722Decoder {
  factory G722Decoder({int sampleRate = 16000, int bitrate = 64000}) =>
      _unsupported('G722Decoder');
  Int16List decode(Uint8List data) => _unsupported('G722Decoder');
  void close() {}
}

/// VPX codec selection (mirrors the native enum).
enum VpxCodec {
  vp8(8),
  vp9(9);

  const VpxCodec(this.value);
  final int value;
}

/// Result of encoding one frame (mirrors the native type).
class EncodedFrame {
  EncodedFrame(this.data, this.keyframe);
  final Uint8List data;
  final bool keyframe;
}

class VpxEncoder {
  factory VpxEncoder({
    VpxCodec codec = VpxCodec.vp8,
    required int width,
    required int height,
    int fps = 30,
    int bitrate = 1000000,
  }) =>
      _unsupported('VpxEncoder');
  EncodedFrame encode(Uint8List i420) => _unsupported('VpxEncoder');
  void close() {}
}

class VpxDecoder {
  factory VpxDecoder({VpxCodec codec = VpxCodec.vp8}) =>
      _unsupported('VpxDecoder');
  I420Frame? decode(Uint8List data) => _unsupported('VpxDecoder');
  void close() {}
}

class H264Encoder {
  factory H264Encoder({
    required int width,
    required int height,
    int fps = 30,
    int bitrate = 2000000,
  }) =>
      _unsupported('H264Encoder');
  Uint8List encode(Uint8List i420) => _unsupported('H264Encoder');
  void close() {}
}

class H264Decoder {
  factory H264Decoder() => _unsupported('H264Decoder');
  I420Frame? decode(Uint8List data) => _unsupported('H264Decoder');
  void close() {}
}
