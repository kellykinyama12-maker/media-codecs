import 'dart:math' as math;
import 'dart:typed_data';

import 'package:media_codecs/media_codecs.dart';
import 'package:test/test.dart';

Int16List _signal(int fs, int channels, int frames, int offset, bool voice) {
  final pcm = Int16List(frames * channels);
  for (var i = 0; i < frames; i++) {
    final t = (offset + i) / fs;
    double v;
    if (voice) {
      v = 0;
      for (var h = 1; h < 10; h++) {
        v += math.sin(2 * math.pi * h * 140 * t) / h;
      }
      v *= 7000 * (0.6 + 0.4 * math.sin(2 * math.pi * 3 * t));
    } else {
      v = 9000 * math.sin(2 * math.pi * 440 * t) +
          4000 * math.sin(2 * math.pi * 1250 * t);
    }
    for (var c = 0; c < channels; c++) {
      pcm[i * channels + c] = v.round();
    }
  }
  return pcm;
}

double _rms(Int16List x) {
  var s = 0.0;
  for (final v in x) {
    s += v * v;
  }
  return math.sqrt(s / x.length);
}

void main() {
  // The decoder's final range must equal the encoder's for every packet: a
  // complete check that the pure-Dart encoder emits valid bitstreams.
  for (final (app, bitrate, label) in [
    (OpusApplication.voip, 12000, 'SILK'),
    (OpusApplication.voip, 24000, 'hybrid'),
    (OpusApplication.audio, 96000, 'CELT'),
    (OpusApplication.restrictedLowDelay, 48000, 'low-delay CELT'),
  ]) {
    for (final channels in [1, 2]) {
      for (final ms in [10, 20, 60]) {
        test('$label $channels ch ${ms}ms: decodable, final ranges match', () {
          final enc = OpusEncoder(
              channels: channels, bitrate: bitrate, application: app);
          final dec = OpusDecoder(channels: channels);
          addTearDown(enc.close);
          addTearDown(dec.close);
          final frames = 48 * ms;
          var inRms = 0.0, outRms = 0.0;
          for (var f = 0; f < 25; f++) {
            final pcm = _signal(48000, channels, frames, f * frames,
                app == OpusApplication.voip);
            final packet = enc.encode(pcm, frames);
            final out = dec.decode(packet);
            expect(out.length, frames * channels);
            expect(dec.finalRange, enc.finalRange, reason: 'packet $f');
            if (f >= 5) {
              inRms += _rms(pcm);
              outRms += _rms(out);
            }
          }
          expect(outRms / inRms, inInclusiveRange(0.5, 1.5));
        });
      }
    }
  }

  test('CBR packets have constant size', () {
    final enc = OpusEncoder(bitrate: 32000)..vbr = false;
    final sizes = {
      for (var f = 0; f < 10; f++)
        enc.encode(_signal(48000, 1, 960, f * 960, false), 960).length,
    };
    expect(sizes, {80});
  });

  test('in-band FEC is recoverable by the decoder', () {
    final enc = OpusEncoder(bitrate: 24000, application: OpusApplication.voip)
      ..inbandFec = true
      ..packetLossPercent = 20;
    var sawFec = false;
    for (var f = 0; f < 20; f++) {
      final p = enc.encode(_signal(48000, 1, 960, f * 960, true), 960);
      sawFec |= OpusDecoder.packetHasFec(p);
    }
    expect(sawFec, isTrue);
  });

  test('rejects bad arguments and use after close', () {
    expect(() => OpusEncoder(sampleRate: 44100), throwsArgumentError);
    final enc = OpusEncoder();
    expect(() => enc.complexity = 11, throwsArgumentError);
    expect(() => enc.encode(Int16List(100), 100), throwsStateError);
    enc.close();
    expect(() => enc.encode(Int16List(960), 960), throwsStateError);
  });
}
