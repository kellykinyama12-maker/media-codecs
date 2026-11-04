// High-level H.264 (openh264) video encoder/decoder over the native shim.

import 'dart:ffi';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';

import 'ffi/bindings.dart';
import 'video_frame.dart';

/// Encodes I420 frames to Annex-B H.264.
class H264Encoder {
  H264Encoder._(this._b, this._handle, this.width, this.height)
    : _out = calloc<Uint8>(width * height * 2),
      _outCap = width * height * 2;

  final CodecBindings _b;
  final Pointer<Void> _handle;
  final int width;
  final int height;
  final Pointer<Uint8> _out;
  final int _outCap;
  bool _closed = false;

  factory H264Encoder({
    required int width,
    required int height,
    int fps = 30,
    int bitrate = 2000000,
  }) {
    final b = codecBindings();
    final h = b.h264EncCreate(width, height, fps, bitrate);
    if (h == nullptr) {
      throw StateError('H.264 encoder unavailable (not linked?)');
    }
    return H264Encoder._(b, h, width, height);
  }

  /// Encodes one tightly packed I420 frame; may return empty while buffering.
  Uint8List encode(Uint8List i420) {
    _check();
    final input = calloc<Uint8>(i420.length);
    try {
      input.asTypedList(i420.length).setAll(0, i420);
      final n = _b.h264Encode(_handle, input, i420.length, _out, _outCap);
      if (n < 0) throw StateError('H.264 encode failed');
      return Uint8List.fromList(_out.asTypedList(n));
    } finally {
      calloc.free(input);
    }
  }

  void _check() {
    if (_closed) throw StateError('H264Encoder is closed');
  }

  void close() {
    if (_closed) return;
    _closed = true;
    _b.h264EncDestroy(_handle);
    calloc.free(_out);
  }
}

/// Decodes Annex-B H.264 to I420 frames.
class H264Decoder {
  H264Decoder._(this._b, this._handle);

  final CodecBindings _b;
  final Pointer<Void> _handle;
  bool _closed = false;

  factory H264Decoder() {
    final b = codecBindings();
    final h = b.h264DecCreate();
    if (h == nullptr) {
      throw StateError('H.264 decoder unavailable (not linked?)');
    }
    return H264Decoder._(b, h);
  }

  /// Decodes H.264 bytes. Returns null when no frame is produced yet.
  I420Frame? decode(Uint8List data, {int maxWidth = 3840, int maxHeight = 2160}) {
    _check();
    final cap = I420Frame.sizeFor(maxWidth, maxHeight);
    final input = calloc<Uint8>(data.length);
    final out = calloc<Uint8>(cap);
    final wp = calloc<Int32>();
    final hp = calloc<Int32>();
    try {
      input.asTypedList(data.length).setAll(0, data);
      final n = _b.h264Decode(_handle, input, data.length, out, cap, wp, hp);
      if (n < 0) throw StateError('H.264 decode failed');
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
    if (_closed) throw StateError('H264Decoder is closed');
  }

  void close() {
    if (_closed) return;
    _closed = true;
    _b.h264DecDestroy(_handle);
  }
}
