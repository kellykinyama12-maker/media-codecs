// High-level G.722 wideband audio encoder/decoder over the native shim.

import 'dart:ffi';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';

import 'ffi/bindings.dart';

/// Encodes 16 kHz interleaved PCM16 audio to G.722 at 64/56/48 kbps.
class G722Encoder {
  G722Encoder._(this._b, this._handle) : _out = calloc<Uint8>(_maxBytes);

  // Enough for any reasonable frame; two input samples make one output byte.
  static const int _maxBytes = 8192;

  final CodecBindings _b;
  final Pointer<Void> _handle;
  final Pointer<Uint8> _out;
  bool _closed = false;

  /// Creates an encoder. [sampleRate] must be 16000; [bitrate] is 64000
  /// (default), 56000 or 48000.
  factory G722Encoder({int sampleRate = 16000, int bitrate = 64000}) {
    final b = codecBindings();
    final h = b.g722EncCreate(sampleRate, bitrate);
    if (h == nullptr) {
      throw StateError('G.722 encoder unavailable (bad sample rate?)');
    }
    return G722Encoder._(b, h);
  }

  /// Encodes [pcm] (an even number of 16 kHz PCM16 samples) into G.722 bytes.
  Uint8List encode(Int16List pcm) {
    _check();
    if (pcm.length.isOdd) {
      throw ArgumentError('G.722 requires an even number of samples');
    }
    if (pcm.length ~/ 2 > _maxBytes) {
      throw ArgumentError('frame too large (${pcm.length} samples)');
    }
    final input = calloc<Int16>(pcm.length);
    try {
      input.asTypedList(pcm.length).setAll(0, pcm);
      final n = _b.g722Encode(_handle, input, pcm.length, _out, _maxBytes);
      if (n < 0) throw StateError('G.722 encode failed');
      return Uint8List.fromList(_out.asTypedList(n));
    } finally {
      calloc.free(input);
    }
  }

  void _check() {
    if (_closed) throw StateError('G722Encoder is closed');
  }

  void close() {
    if (_closed) return;
    _closed = true;
    _b.g722EncDestroy(_handle);
    calloc.free(_out);
  }
}

/// Decodes G.722 bytes to 16 kHz interleaved PCM16.
class G722Decoder {
  G722Decoder._(this._b, this._handle) : _pcm = calloc<Int16>(_maxSamples);

  static const int _maxSamples = 16384;

  final CodecBindings _b;
  final Pointer<Void> _handle;
  final Pointer<Int16> _pcm;
  bool _closed = false;

  factory G722Decoder({int sampleRate = 16000, int bitrate = 64000}) {
    final b = codecBindings();
    final h = b.g722DecCreate(sampleRate, bitrate);
    if (h == nullptr) {
      throw StateError('G.722 decoder unavailable (bad sample rate?)');
    }
    return G722Decoder._(b, h);
  }

  /// Decodes [data] G.722 bytes; returns 2 * `data.length` PCM16 samples.
  Int16List decode(Uint8List data) {
    _check();
    if (data.length * 2 > _maxSamples) {
      throw ArgumentError('frame too large (${data.length} bytes)');
    }
    final buf = calloc<Uint8>(data.length);
    try {
      buf.asTypedList(data.length).setAll(0, data);
      final n = _b.g722Decode(_handle, buf, data.length, _pcm, _maxSamples);
      if (n < 0) throw StateError('G.722 decode failed');
      return Int16List.fromList(_pcm.asTypedList(n));
    } finally {
      calloc.free(buf);
    }
  }

  void _check() {
    if (_closed) throw StateError('G722Decoder is closed');
  }

  void close() {
    if (_closed) return;
    _closed = true;
    _b.g722DecDestroy(_handle);
    calloc.free(_pcm);
  }
}
