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

Never _noWebOpus(String name) => throw UnsupportedError(
  '$name (pure Dart) needs 64-bit integers and is not supported on the web; '
  'on Flutter web use the browser codecs (WebCodecs AudioEncoder / '
  'AudioDecoder or WebRTC) through the JS API.',
);

/// Opus coding application (mirrors the native-platform enum).
enum OpusApplication {
  voip(2048),
  audio(2049),
  restrictedLowDelay(2051);

  const OpusApplication(this.value);
  final int value;
}

class OpusEncoder {
  factory OpusEncoder({
    int sampleRate = 48000,
    int channels = 1,
    int bitrate = 64000,
    OpusApplication application = OpusApplication.audio,
  }) => _noWebOpus('OpusEncoder');
  int get sampleRate => _noWebOpus('OpusEncoder');
  int get channels => _noWebOpus('OpusEncoder');
  int get bitrate => _noWebOpus('OpusEncoder');
  set bitrate(int value) => _noWebOpus('OpusEncoder');
  void setMaxBitrate() => _noWebOpus('OpusEncoder');
  int get complexity => _noWebOpus('OpusEncoder');
  set complexity(int value) => _noWebOpus('OpusEncoder');
  bool get vbr => _noWebOpus('OpusEncoder');
  set vbr(bool value) => _noWebOpus('OpusEncoder');
  bool get constrainedVbr => _noWebOpus('OpusEncoder');
  set constrainedVbr(bool value) => _noWebOpus('OpusEncoder');
  bool get inbandFec => _noWebOpus('OpusEncoder');
  set inbandFec(bool value) => _noWebOpus('OpusEncoder');
  int get packetLossPercent => _noWebOpus('OpusEncoder');
  set packetLossPercent(int value) => _noWebOpus('OpusEncoder');
  bool get dtx => _noWebOpus('OpusEncoder');
  set dtx(bool value) => _noWebOpus('OpusEncoder');
  int get lookahead => _noWebOpus('OpusEncoder');
  int get finalRange => _noWebOpus('OpusEncoder');
  Uint8List encode(Int16List pcm, int frames) => _noWebOpus('OpusEncoder');
  void reset() => _noWebOpus('OpusEncoder');
  void close() {}
}

class OpusDecoder {
  factory OpusDecoder({int sampleRate = 48000, int channels = 1}) =>
      _noWebOpus('OpusDecoder');
  Int16List decode(Uint8List packet) => _unsupported('OpusDecoder');
  Int16List decodeLost([int? frames]) => _unsupported('OpusDecoder');
  Int16List decodeFec(Uint8List nextPacket, [int? frames]) =>
      _unsupported('OpusDecoder');
  static bool packetHasFec(Uint8List packet) => _unsupported('OpusDecoder');
  int get sampleRate => _unsupported('OpusDecoder');
  int get channels => _unsupported('OpusDecoder');
  int get finalRange => _unsupported('OpusDecoder');
  int get lastPacketDuration => _unsupported('OpusDecoder');
  int get gain => _unsupported('OpusDecoder');
  set gain(int q8Db) => _unsupported('OpusDecoder');
  void reset() => _unsupported('OpusDecoder');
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
  EncodedFrame(this.data, this.keyframe, {this.temporalLayerId = 0});
  final Uint8List data;
  final bool keyframe;

  /// The temporal layer of the frame (0 without temporal layers).
  final int temporalLayerId;
}

class VpxEncoder {
  factory VpxEncoder({
    VpxCodec codec = VpxCodec.vp8,
    required int width,
    required int height,
    int fps = 30,
    int bitrate = 1000000,
  }) => _unsupported('VpxEncoder');
  EncodedFrame encode(Uint8List i420) => _unsupported('VpxEncoder');
  bool get isPureDart => _unsupported('VpxEncoder');
  void close() {}
}

class VpxDecoder {
  factory VpxDecoder({VpxCodec codec = VpxCodec.vp8}) =>
      _unsupported('VpxDecoder');
  I420Frame? decode(Uint8List data) => _unsupported('VpxDecoder');
  bool get isPureDart => _unsupported('VpxDecoder');
  void close() {}
}

Never _noWebVp8(String name) => throw UnsupportedError(
  '$name (pure Dart) is not supported on the web; on Flutter web use the '
  'browser codecs (WebCodecs VideoEncoder / VideoDecoder or WebRTC) through '
  'the JS API.',
);

class Vp8DecoderDart {
  factory Vp8DecoderDart() => _noWebVp8('Vp8DecoderDart');
  I420Frame? decode(Uint8List data) => _noWebVp8('Vp8DecoderDart');
  void close() {}
}

class Vp8EncoderDart {
  factory Vp8EncoderDart({
    required int width,
    required int height,
    int fps = 30,
    int bitrate = 1000000,
    int keyframeInterval = 3000,
    int speed = -6,
    int threads = 1,
    int temporalLayers = 1,
    bool? errorResilient,
    int dropFrameThreshold = 0,
    int tokenPartitions = 0,
    int staticThreshold = 1,
    int screenContent = 0,
    int minQuantizer = 2,
    int maxQuantizer = 56,
  }) => _noWebVp8('Vp8EncoderDart');
  int get width => _noWebVp8('Vp8EncoderDart');
  int get height => _noWebVp8('Vp8EncoderDart');
  int get threads => _noWebVp8('Vp8EncoderDart');
  int get fps => _noWebVp8('Vp8EncoderDart');
  int get temporalLayers => _noWebVp8('Vp8EncoderDart');
  EncodedFrame encode(Uint8List i420, {bool forceKeyframe = false}) =>
      _noWebVp8('Vp8EncoderDart');
  Future<EncodedFrame> encodeAsync(Uint8List i420,
          {bool forceKeyframe = false}) =>
      _noWebVp8('Vp8EncoderDart');
  void setBitrate(int bitrate, {List<int>? layerBitrates}) =>
      _noWebVp8('Vp8EncoderDart');
  void close() {}
}

class Vp9DecoderDart {
  factory Vp9DecoderDart() => _noWebVp8('Vp9DecoderDart');
  I420Frame? decode(Uint8List data) => _noWebVp8('Vp9DecoderDart');
  void close() {}
}

class Vp9EncoderDart {
  factory Vp9EncoderDart({
    required int width,
    required int height,
    int fps = 30,
    int bitrate = 1000000,
    int speed = 7,
    int keyframeInterval = 3000,
    int dropFrameThreshold = 0,
  }) => _noWebVp8('Vp9EncoderDart');
  int get width => _noWebVp8('Vp9EncoderDart');
  int get height => _noWebVp8('Vp9EncoderDart');
  EncodedFrame encode(Uint8List i420, {bool forceKeyframe = false}) =>
      _noWebVp8('Vp9EncoderDart');
  void setBitrate(int bitrate) => _noWebVp8('Vp9EncoderDart');
  void close() {}
}

class H264Encoder {
  factory H264Encoder({
    required int width,
    required int height,
    int fps = 30,
    int bitrate = 2000000,
  }) => _unsupported('H264Encoder');
  Uint8List encode(Uint8List i420) => _unsupported('H264Encoder');
  void close() {}
}

class H264Decoder {
  factory H264Decoder() => _unsupported('H264Decoder');
  I420Frame? decode(Uint8List data) => _unsupported('H264Decoder');
  void close() {}
}
