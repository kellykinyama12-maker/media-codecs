// High-level VP8/VP9 video encoder/decoder over the native shim.

import 'dart:ffi';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';

import 'ffi/bindings.dart';
import 'video_frame.dart';

/// VPX codec selection.
enum VpxCodec {
  vp8(8),
  vp9(9);

  const VpxCodec(this.value);
  final int value;
}

/// Result of encoding one frame.
class EncodedFrame {
  EncodedFrame(this.data, this.keyframe);
  final Uint8List data;
  final bool keyframe;
}

/// Encodes I420 frames to VP8/VP9.
class VpxEncoder {
  VpxEncoder._(this._b, this._handle, this.width, this.height)
    : _out = calloc<Uint8>(width * height * 2),
      _kf = calloc<Int32>(),
      _outCap = width * height * 2;

  final CodecBindings _b;
  final Pointer<Void> _handle;
  final int width;
  final int height;
  final Pointer<Uint8> _out;
  final int _outCap;
  final Pointer<Int32> _kf;
  bool _closed = false;

  factory VpxEncoder({
    VpxCodec codec = VpxCodec.vp8,
    required int width,
    required int height,
    int fps = 30,
    int bitrate = 1000000,
  }) {
    final b = codecBindings();
    final h = b.vpxEncCreate(codec.value, width, height, fps, bitrate);
    if (h == nullptr) {
      throw StateError('VPX encoder unavailable (not linked?)');
    }
    return VpxEncoder._(b, h, width, height);
  }

  /// Encodes one tightly packed I420 frame.
  EncodedFrame encode(Uint8List i420) {
    _check();
    final input = calloc<Uint8>(i420.length);
    try {
      input.asTypedList(i420.length).setAll(0, i420);
      final n = _b.vpxEncode(_handle, input, i420.length, _out, _outCap, _kf);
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
    _b.vpxEncDestroy(_handle);
    calloc
      ..free(_out)
      ..free(_kf);
  }
}

/// Decodes VP8/VP9 to I420 frames.
class VpxDecoder {
  VpxDecoder._(this._b, this._handle);

  final CodecBindings _b;
  final Pointer<Void> _handle;
  bool _closed = false;

  factory VpxDecoder({VpxCodec codec = VpxCodec.vp8}) {
    final b = codecBindings();
    final h = b.vpxDecCreate(codec.value);
    if (h == nullptr) {
      throw StateError('VPX decoder unavailable (not linked?)');
    }
    return VpxDecoder._(b, h);
  }

  /// Decodes one compressed frame. Returns null when no frame is produced.
  I420Frame? decode(Uint8List data, {int maxWidth = 3840, int maxHeight = 2160}) {
    _check();
    final cap = I420Frame.sizeFor(maxWidth, maxHeight);
    final input = calloc<Uint8>(data.length);
    final out = calloc<Uint8>(cap);
    final wp = calloc<Int32>();
    final hp = calloc<Int32>();
    try {
      input.asTypedList(data.length).setAll(0, data);
      final n = _b.vpxDecode(_handle, input, data.length, out, cap, wp, hp);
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
    _b.vpxDecDestroy(_handle);
  }
}
