// High-level Opus audio encoder/decoder over the native shim.

import 'dart:ffi';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';

import 'ffi/bindings.dart';

/// Encodes interleaved PCM16 audio to Opus packets.
class OpusEncoder {
  OpusEncoder._(this._b, this._handle, this.channels)
    : _out = calloc<Uint8>(_maxPacket);

  static const int _maxPacket = 4000;

  final CodecBindings _b;
  final Pointer<Void> _handle;
  final int channels;
  final Pointer<Uint8> _out;
  bool _closed = false;

  /// Creates an encoder. [sampleRate] is typically 48000; [channels] 1 or 2.
  factory OpusEncoder({
    int sampleRate = 48000,
    int channels = 1,
    int bitrate = 64000,
  }) {
    final b = codecBindings();
    final h = b.opusEncCreate(sampleRate, channels, bitrate);
    if (h == nullptr) {
      throw StateError('Opus encoder unavailable (not linked?)');
    }
    return OpusEncoder._(b, h, channels);
  }

  /// Encodes [frames] samples-per-channel of interleaved PCM16 into one packet.
  Uint8List encode(Int16List pcm, int frames) {
    _check();
    final input = calloc<Int16>(pcm.length);
    try {
      input.asTypedList(pcm.length).setAll(0, pcm);
      final n = _b.opusEncode(_handle, input, frames, _out, _maxPacket);
      if (n < 0) throw StateError('Opus encode failed');
      return Uint8List.fromList(_out.asTypedList(n));
    } finally {
      calloc.free(input);
    }
  }

  void _check() {
    if (_closed) throw StateError('OpusEncoder is closed');
  }

  void close() {
    if (_closed) return;
    _closed = true;
    _b.opusEncDestroy(_handle);
    calloc.free(_out);
  }
}

/// Decodes Opus packets to interleaved PCM16.
class OpusDecoder {
  OpusDecoder._(this._b, this._handle, this.channels)
    : _pcm = calloc<Int16>(_maxFrames * channels);

  // 120 ms at 48 kHz is the largest Opus frame.
  static const int _maxFrames = 5760;

  final CodecBindings _b;
  final Pointer<Void> _handle;
  final int channels;
  final Pointer<Int16> _pcm;
  bool _closed = false;

  factory OpusDecoder({int sampleRate = 48000, int channels = 1}) {
    final b = codecBindings();
    final h = b.opusDecCreate(sampleRate, channels);
    if (h == nullptr) {
      throw StateError('Opus decoder unavailable (not linked?)');
    }
    return OpusDecoder._(b, h, channels);
  }

  /// Decodes one packet; returns interleaved PCM16 ([frames] * channels).
  Int16List decode(Uint8List packet) {
    _check();
    final data = calloc<Uint8>(packet.length);
    try {
      data.asTypedList(packet.length).setAll(0, packet);
      final frames =
          _b.opusDecode(_handle, data, packet.length, _pcm, _maxFrames);
      if (frames < 0) throw StateError('Opus decode failed');
      return Int16List.fromList(_pcm.asTypedList(frames * channels));
    } finally {
      calloc.free(data);
    }
  }

  void _check() {
    if (_closed) throw StateError('OpusDecoder is closed');
  }

  void close() {
    if (_closed) return;
    _closed = true;
    _b.opusDecDestroy(_handle);
    calloc.free(_pcm);
  }
}
