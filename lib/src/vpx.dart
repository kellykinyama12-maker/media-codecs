// High-level VP8/VP9 video encoder/decoder over the native shim.

import 'dart:ffi';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';

import 'ffi/bindings.dart';
import 'ffi/loader.dart' show NativeLibraryNotFoundError;
import 'video_frame.dart';
import 'vp8.dart';
import 'vp9.dart';

/// VPX codec selection.
enum VpxCodec {
  vp8(8),
  vp9(9);

  const VpxCodec(this.value);
  final int value;
}

/// Result of encoding one frame.
class EncodedFrame {
  EncodedFrame(this.data, this.keyframe, {this.temporalLayerId = 0});
  final Uint8List data;
  final bool keyframe;

  /// The temporal layer of the frame (0 without temporal layers).
  final int temporalLayerId;
}

/// Encodes I420 frames to VP8/VP9.
///
/// Uses libvpx through the native library when it is available. Without it,
/// falls back to the pure-Dart [Vp8EncoderDart] or [Vp9EncoderDart]
/// (ports of libvpx's real-time encoders, configured as WebRTC configures
/// them; slower than libvpx).
class VpxEncoder {
  VpxEncoder._(CodecBindings this._b, this._handle, this.width, this.height)
      : _out = calloc<Uint8>(width * height * 2),
        _kf = calloc<Int32>(),
        _outCap = width * height * 2,
        _dart = null;
  VpxEncoder._dart(_DartVideoEncoder d)
      : _b = null,
        _handle = nullptr,
        width = d.width,
        height = d.height,
        _out = nullptr,
        _outCap = 0,
        _kf = nullptr,
        _dart = d;

  final CodecBindings? _b;
  final Pointer<Void> _handle;
  final int width;
  final int height;
  final Pointer<Uint8> _out;
  final int _outCap;
  final Pointer<Int32> _kf;
  final _DartVideoEncoder? _dart;
  bool _closed = false;

  /// Whether this encoder runs on the pure-Dart VP8 / VP9 encoder.
  bool get isPureDart => _dart != null;

  factory VpxEncoder({
    VpxCodec codec = VpxCodec.vp8,
    required int width,
    required int height,
    int fps = 30,
    int bitrate = 1000000,
  }) {
    CodecBindings? b;
    try {
      b = codecBindings();
    } on NativeLibraryNotFoundError {
      // Pure-Dart fallback below.
    } on ArgumentError {
      // The library exists but its dependencies failed to load.
    }
    final h =
        b?.vpxEncCreate(codec.value, width, height, fps, bitrate) ?? nullptr;
    if (h == nullptr) {
      return VpxEncoder._dart(codec == VpxCodec.vp9
          ? _DartVideoEncoder.vp9(Vp9EncoderDart(
              width: width, height: height, fps: fps, bitrate: bitrate))
          : _DartVideoEncoder.vp8(Vp8EncoderDart(
              width: width, height: height, fps: fps, bitrate: bitrate)));
    }
    return VpxEncoder._(b!, h, width, height);
  }

  /// Encodes one tightly packed I420 frame.
  EncodedFrame encode(Uint8List i420) {
    _check();
    final dart = _dart;
    if (dart != null) return dart.encode(i420);
    final input = calloc<Uint8>(i420.length);
    try {
      input.asTypedList(i420.length).setAll(0, i420);
      final n = _b!.vpxEncode(_handle, input, i420.length, _out, _outCap, _kf);
      if (n < 0) throw StateError('VPX encode failed');
      return EncodedFrame(
        Uint8List.fromList(_out.asTypedList(n)),
        _kf.value != 0,
      );
    } finally {
      calloc.free(input);
    }
  }

  void _check() {
    if (_closed) throw StateError('VpxEncoder is closed');
  }

  void close() {
    if (_closed) return;
    _closed = true;
    final dart = _dart;
    if (dart != null) {
      dart.close();
      return;
    }
    _b!.vpxEncDestroy(_handle);
    calloc
      ..free(_out)
      ..free(_kf);
  }
}

/// The pure-Dart encoder behind a [VpxEncoder].
final class _DartVideoEncoder {
  _DartVideoEncoder.vp8(Vp8EncoderDart e)
      : width = e.width,
        height = e.height,
        encode = e.encode,
        close = e.close;
  _DartVideoEncoder.vp9(Vp9EncoderDart e)
      : width = e.width,
        height = e.height,
        encode = e.encode,
        close = e.close;

  final int width, height;
  final EncodedFrame Function(Uint8List i420, {bool forceKeyframe}) encode;
  final void Function() close;
}

/// Decodes VP8/VP9 to I420 frames.
///
/// Uses libvpx through the native library when it is available. Without it,
/// falls back to the pure-Dart [Vp8DecoderDart] or [Vp9DecoderDart] (same
/// output, slower), so VP8 and VP9 decoding work on every Dart native
/// platform.
class VpxDecoder {
  VpxDecoder._(this._b, this._handle)
      : _dart8 = null,
        _dart9 = null;
  VpxDecoder._dart8(Vp8DecoderDart d)
      : _b = null,
        _handle = nullptr,
        _dart8 = d,
        _dart9 = null;
  VpxDecoder._dart9(Vp9DecoderDart d)
      : _b = null,
        _handle = nullptr,
        _dart8 = null,
        _dart9 = d;

  final CodecBindings? _b;
  final Pointer<Void> _handle;
  final Vp8DecoderDart? _dart8;
  final Vp9DecoderDart? _dart9;
  bool _closed = false;

  /// Whether this decoder runs on a pure-Dart decoder.
  bool get isPureDart => _dart8 != null || _dart9 != null;

  factory VpxDecoder({VpxCodec codec = VpxCodec.vp8}) {
    CodecBindings? b;
    try {
      b = codecBindings();
    } on NativeLibraryNotFoundError {
      // Both codecs have a pure-Dart fallback.
    } on ArgumentError {
      // The library exists but its dependencies failed to load.
    }
    final h = b?.vpxDecCreate(codec.value) ?? nullptr;
    if (h == nullptr) {
      return switch (codec) {
        VpxCodec.vp8 => VpxDecoder._dart8(Vp8DecoderDart()),
        VpxCodec.vp9 => VpxDecoder._dart9(Vp9DecoderDart()),
      };
    }
    return VpxDecoder._(b!, h);
  }

  /// Decodes one compressed frame. Returns null when no frame is produced.
  I420Frame? decode(Uint8List data,
      {int maxWidth = 3840, int maxHeight = 2160}) {
    _check();
    if (isPureDart) {
      try {
        final d8 = _dart8;
        return d8 != null ? d8.decode(data) : _dart9!.decode(data);
      } on FormatException {
        throw StateError('VPX decode failed');
      }
    }
    final cap = I420Frame.sizeFor(maxWidth, maxHeight);
    final input = calloc<Uint8>(data.length);
    final out = calloc<Uint8>(cap);
    final wp = calloc<Int32>();
    final hp = calloc<Int32>();
    try {
      input.asTypedList(data.length).setAll(0, data);
      final n = _b!.vpxDecode(_handle, input, data.length, out, cap, wp, hp);
      if (n < 0) throw StateError('VPX decode failed');
      if (n == 0) return null;
      return I420Frame(
        width: wp.value,
        height: hp.value,
        data: Uint8List.fromList(out.asTypedList(n)),
      );
    } finally {
      calloc
        ..free(input)
        ..free(out)
        ..free(wp)
        ..free(hp);
    }
  }

  void _check() {
    if (_closed) throw StateError('VpxDecoder is closed');
  }

  void close() {
    if (_closed) return;
    _closed = true;
    if (isPureDart) {
      _dart8?.close();
      _dart9?.close();
    } else {
      _b!.vpxDecDestroy(_handle);
    }
  }
}
