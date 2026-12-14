// Opus audio encoder in pure Dart (no native library): a bit-exact port of
// the libopus 1.5.2 fixed-point encoder (lib/src/opus_dart), cross-checked
// packet-for-packet against libopus.

import 'dart:typed_data';

import 'opus_dart/celt/celt_encoder.dart' show opusBitrateMax;
import 'opus_dart/opus_encoder.dart';

/// Opus coding application, matching libopus `OPUS_APPLICATION_*`.
enum OpusApplication {
  /// Speech (VoIP): favours SILK and applies a speech high-pass filter.
  voip(opusApplicationVoip),

  /// General audio and music.
  audio(opusApplicationAudio),

  /// Lowest latency: CELT only, no look-ahead delay compensation.
  restrictedLowDelay(opusApplicationRestrictedLowdelay);

  const OpusApplication(this.value);
  final int value;
}

/// Encodes interleaved PCM16 audio to Opus packets.
///
/// Pure Dart: works on every Dart native platform without the
/// `mediacodecs_ffi` library. Output is bit-identical to libopus 1.5.2
/// (fixed-point build) for the same input and settings.
class OpusEncoder {
  /// Creates an encoder. [sampleRate] is the input rate (8000, 12000,
  /// 16000, 24000 or 48000); [channels] is 1 or 2; [bitrate] is in bits per
  /// second (0 or less selects 64 kbit/s).
  OpusEncoder({
    int sampleRate = 48000,
    int channels = 1,
    int bitrate = 64000,
    OpusApplication application = OpusApplication.audio,
  }) : _st = OpusEncoderState(sampleRate, channels, application.value) {
    this.bitrate = bitrate > 0 ? bitrate : 64000;
  }

  // 1275 bytes per frame; multi-frame packets add a few header bytes.
  static const int _maxPacket = 4000;

  final OpusEncoderState _st;
  final Uint8List _out = Uint8List(_maxPacket);
  bool _closed = false;

  int get sampleRate => _st.fs;
  int get channels => _st.channels;

  /// Target bitrate in bits per second (500 to 300000 per channel).
  int get bitrate => _st.userBitrateBps;
  set bitrate(int value) => _st.setBitrate(value);

  /// Uses as many bits as the output allows.
  void setMaxBitrate() => _st.setBitrate(opusBitrateMax);

  /// Encoder complexity, 0 (fastest) to 10 (best; default 9).
  int get complexity => _st.complexity;
  set complexity(int value) => _st.complexity = value;

  /// Variable bitrate (default true). When false, packets have constant size.
  bool get vbr => _st.useVbr;
  set vbr(bool value) => _st.vbr = value;

  /// Constrained VBR (default true): limits bitrate fluctuation.
  bool get constrainedVbr => _st.vbrConstraint;
  set constrainedVbr(bool value) => _st.vbrConstraint = value;

  /// Adds SILK in-band forward error correction (decoded with
  /// `OpusDecoder.decodeFec`) when [packetLossPercent] is non-zero.
  bool get inbandFec => _st.fecConfig != 0;
  set inbandFec(bool value) => _st.inbandFec = value ? 1 : 0;

  /// Expected packet loss, 0 to 100 (default 0).
  int get packetLossPercent => _st.silkMode.packetLossPercentage;
  set packetLossPercent(int value) => _st.packetLossPerc = value;

  /// Discontinuous transmission: sends 1-byte packets during silence.
  bool get dtx => _st.useDtx;
  set dtx(bool value) => _st.useDtx = value;

  /// Samples per channel of encoder look-ahead (decoder output delay).
  int get lookahead => _st.lookahead;

  /// Range coder state after the last packet (libopus
  /// `OPUS_GET_FINAL_RANGE`), for verifying against a decoder.
  int get finalRange => _st.rangeFinal;

  /// Encodes [frames] samples-per-channel of interleaved PCM16 into one
  /// packet. [frames] must be 2.5, 5, 10, 20, 40, 60, 80, 100 or 120 ms.
  Uint8List encode(Int16List pcm, int frames) {
    _check();
    if (pcm.length < frames * channels) {
      throw ArgumentError('pcm has fewer than $frames frames');
    }
    final n = _st.encode(pcm, 0, frames, _out, 0, _maxPacket);
    if (n < 0) throw StateError('Opus encode failed ($n)');
    return Uint8List.fromList(Uint8List.sublistView(_out, 0, n));
  }

  /// Resets the encoder state (libopus `OPUS_RESET_STATE`), keeping the
  /// settings.
  void reset() {
    _check();
    _st.reset();
  }

  void _check() {
    if (_closed) throw StateError('OpusEncoder is closed');
  }

  /// Releases the encoder. Pure Dart: only marks it closed.
  void close() => _closed = true;
}
