// Opus audio decoder in pure Dart (no native library): a bit-exact port of
// the libopus 1.5.2 fixed-point decoder (lib/src/opus_dart), conformance
// tested against the RFC 8251 test vectors.

import 'dart:typed_data';

import 'opus_dart/opus_decoder.dart';

/// Decodes Opus packets to interleaved PCM16.
///
/// Pure Dart: works on every Dart native platform without the
/// `mediacodecs_ffi` library. Supports SILK, CELT and hybrid packets, all
/// frame sizes (2.5 to 120 ms), packet loss concealment ([decodeLost]) and
/// in-band FEC recovery ([decodeFec]).
class OpusDecoder {
  /// Creates a decoder. [sampleRate] is the output rate (8000, 12000,
  /// 16000, 24000 or 48000); [channels] is 1 or 2.
  OpusDecoder({int sampleRate = 48000, int channels = 1})
    : _st = OpusDecoderState(sampleRate, channels),
      _pcm = Int16List(_maxFrames * channels);

  // 120 ms at 48 kHz is the largest Opus packet.
  static const int _maxFrames = 5760;

  final OpusDecoderState _st;
  final Int16List _pcm;
  bool _closed = false;

  int get sampleRate => _st.fs;
  int get channels => _st.channels;

  /// Decodes one packet; returns interleaved PCM16 (frames * [channels]).
  /// Throws [StateError] if the packet is invalid.
  Int16List decode(Uint8List packet) {
    _check();
    final frames = _st.decode(
      packet,
      0,
      packet.length,
      _pcm,
      0,
      _maxFrames * sampleRate ~/ 48000,
    );
    return _result(frames);
  }

  /// Conceals one lost packet of [frames] samples per channel (default: the
  /// duration of the last packet). [frames] must be a multiple of 2.5 ms.
  Int16List decodeLost([int? frames]) {
    _check();
    frames ??= _defaultLossFrames;
    return _result(_st.decode(null, 0, 0, _pcm, 0, frames));
  }

  /// Recovers a lost packet of [frames] samples per channel (default: the
  /// duration of the last packet) from the in-band FEC data carried by
  /// [nextPacket], the packet that followed it. Falls back to concealment
  /// when [nextPacket] has no FEC data.
  Int16List decodeFec(Uint8List nextPacket, [int? frames]) {
    _check();
    frames ??= _defaultLossFrames;
    return _result(
      _st.decode(
        nextPacket,
        0,
        nextPacket.length,
        _pcm,
        0,
        frames,
        decodeFec: true,
      ),
    );
  }

  /// Whether [packet] carries in-band FEC (LBRR) data for the packet before
  /// it.
  static bool packetHasFec(Uint8List packet) =>
      packet.isNotEmpty && opusPacketHasLbrr(packet, packet.length) > 0;

  /// Range coder state after the last decoded packet (C
  /// `OPUS_GET_FINAL_RANGE`); equals the encoder's for a correct decode.
  int get finalRange => _st.finalRange;

  /// Samples per channel of the last decoded packet.
  int get lastPacketDuration => _st.lastPacketDuration;

  /// Output gain in Q8 dB (-32768..32767), C `OPUS_SET_GAIN`.
  int get gain => _st.decodeGain;
  set gain(int q8Db) {
    if (q8Db < -32768 || q8Db > 32767) {
      throw RangeError.range(q8Db, -32768, 32767, 'gain');
    }
    _st.decodeGain = q8Db;
  }

  /// Resets the decoder state (C `OPUS_RESET_STATE`).
  void reset() {
    _check();
    _st.reset();
  }

  int get _defaultLossFrames {
    final d = _st.lastPacketDuration;
    return d > 0 ? d : sampleRate ~/ 50;
  }

  Int16List _result(int frames) {
    if (frames < 0) throw StateError('Opus decode failed ($frames)');
    return Int16List.fromList(
      Int16List.sublistView(_pcm, 0, frames * channels),
    );
  }

  void _check() {
    if (_closed) throw StateError('OpusDecoder is closed');
  }

  void close() {
    _closed = true;
  }
}
