// Comfort Noise (RFC 3389), pure Dart.
//
// WebRTC/SIP silence-suppression payload: the encoder reduces a PCM frame to a
// single noise-level byte (-dBov); the decoder synthesises noise at that level.
// Needs no native library, so it works on every platform.

import 'dart:math' as math;
import 'dart:typed_data';

const double _fullScale = 32768.0;

/// Analyses a PCM frame and emits an RFC 3389 Comfort Noise payload.
class ComfortNoiseEncoder {
  /// Returns a 1-byte payload: the noise level in -dBov (0..127).
  Uint8List encode(Int16List pcm) {
    if (pcm.isEmpty) return Uint8List.fromList([127]);
    var sumSq = 0.0;
    for (final s in pcm) {
      sumSq += s * s.toDouble();
    }
    final rms = math.sqrt(sumSq / pcm.length);
    final int level;
    if (rms <= 0) {
      level = 127; // digital silence -> lowest level (largest -dBov)
    } else {
      final dbov = 20 * (math.log(rms / _fullScale) / math.ln10);
      level = (-dbov).round().clamp(0, 127);
    }
    return Uint8List.fromList([level]);
  }

  void close() {}
}

/// Synthesises comfort noise from an RFC 3389 payload.
class ComfortNoiseDecoder {
  /// [random] can be supplied for deterministic output (e.g. in tests).
  ComfortNoiseDecoder({math.Random? random}) : _rng = random ?? math.Random();

  final math.Random _rng;
  int _lastLevel = 127;

  /// Generates [frames] samples of noise. An empty [payload] reuses the last
  /// level (RFC 3389 lets the level persist until the next CN update).
  Int16List decode(Uint8List payload, int frames) {
    if (payload.isNotEmpty) _lastLevel = payload[0] & 0x7F;
    final rms = _fullScale * math.pow(10, -_lastLevel / 20).toDouble();
    final amp = rms * math.sqrt(3); // uniform noise of this RMS
    final out = Int16List(frames);
    for (var i = 0; i < frames; i++) {
      out[i] = ((_rng.nextDouble() * 2 - 1) * amp).round().clamp(-32768, 32767);
    }
    return out;
  }

  void close() {}
}
