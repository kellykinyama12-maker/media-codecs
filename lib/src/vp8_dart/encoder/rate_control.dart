// Simple frame-level CBR rate controller for the VP8 encoder.
//
// Designed for video-conferencing workloads: target a fixed bitrate at a
// given framerate, with bounded buffer drift. The controller picks a
// quantizer index (`qi` in 0..127, clamped to a configurable window) for
// each frame based on:
//   * a leaky-bucket buffer tracking cumulative over/undershoot vs the
//     per-frame target byte budget, and
//   * a keyframe boost so I-frames can spend more bits without
//     destabilising the buffer.
//
// The controller is feedback-only — it does not model frame complexity
// directly, so the first few frames after a step change in content can
// over- or undershoot. For VC content (mostly small per-frame deltas)
// this converges within a few frames.

import 'dart:math' as math;

class CbrRateController {
  CbrRateController({
    required int targetBitrateBps,
    required double framerate,
    this.minQi = 4,
    this.maxQi = 63,
    this.startQi = 32,
    this.keyframeBoost = 5.0,
    this.bufferWindowSeconds = 1.0,
    this.qiStepGain = 16.0,
    this.maxQiStepPerFrame = 6,
    this.dropOvershootFullness = 0.75,
    this.maxConsecutiveDrops = 3,
  })  : assert(targetBitrateBps > 0),
        assert(framerate > 0),
        assert(minQi >= 0 && maxQi >= minQi && maxQi <= 127),
        assert(startQi >= minQi && startQi <= maxQi),
        assert(dropOvershootFullness > 0.0),
        assert(maxConsecutiveDrops >= 0),
        _targetBitrateBps = targetBitrateBps,
        _framerate = framerate {
    _currentQi = startQi;
  }

  int _targetBitrateBps;
  double _framerate;

  /// Target bitrate in bits/second. Update via [setTargetBitrate] to
  /// react to network changes mid-stream.
  int get targetBitrateBps => _targetBitrateBps;

  /// Nominal framerate in fps. Update via [setFramerate] when the
  /// actual capture/render rate changes.
  double get framerate => _framerate;

  final int minQi;
  final int maxQi;
  final int startQi;

  /// Multiplier applied to the per-frame target budget when the next
  /// frame is a keyframe. Typical VP8 keyframes are 4–8x larger than a
  /// steady-state inter frame.
  final double keyframeBoost;

  /// Length of the leaky-bucket window in seconds. Buffer drift is
  /// compared against `targetBitrateBps * bufferWindowSeconds` to
  /// derive the qi correction.
  final double bufferWindowSeconds;

  /// Maps normalised buffer fullness (`bufferBits / windowBits`) to qi
  /// units. With the default of 16.0, a buffer that has overshot by one
  /// full window worth of bits raises qi by 16 steps — enough to span
  /// most of the [minQi..maxQi] range from a startQi mid-point as
  /// fullness saturates at the ±2-window clamp inside [update].
  final double qiStepGain;

  /// Hard clamp on `|qi(n) - qi(n-1)|` between consecutive frames.
  /// Prevents oscillation on transient size spikes.
  final int maxQiStepPerFrame;

  /// Drop the next inter frame when normalised buffer fullness
  /// (`bufferBits / windowBits`) exceeds this value. Default 0.75 means
  /// a frame is dropped once the leaky bucket has overshot by 3/4 of a
  /// window — cheaper than encoding at max qi on a starved link, and
  /// the canonical VC adaptation when the network can't drain bytes
  /// fast enough. Set to a very large value to effectively disable.
  final double dropOvershootFullness;

  /// Upper bound on consecutive non-key drops, so a sudden drop in
  /// available bandwidth doesn't freeze the receiver indefinitely. The
  /// (maxConsecutiveDrops+1)’th frame is forced through even if the
  /// buffer is still overfull, letting the encoder visibly catch up.
  final int maxConsecutiveDrops;

  late int _currentQi;
  double _bufferBits = 0.0;
  int _framesEncoded = 0;
  int _totalBitsEmitted = 0;
  int _consecutiveDrops = 0;
  int _totalDropped = 0;

  int get currentQi => _currentQi;
  double get bufferBits => _bufferBits;
  int get framesEncoded => _framesEncoded;
  int get totalBitsEmitted => _totalBitsEmitted;
  int get consecutiveDrops => _consecutiveDrops;
  int get totalDropped => _totalDropped;

  /// Target bits per non-key frame at steady state.
  double get targetBitsPerFrame => targetBitrateBps / framerate;

  /// Average bitrate achieved so far (bits/second).
  double get averageBitrate {
    if (_framesEncoded == 0) return 0.0;
    final seconds = _framesEncoded / framerate;
    return _totalBitsEmitted / seconds;
  }

  /// Return true if the next non-key frame should be dropped instead of
  /// encoded. Keyframes are never dropped (recovery must be possible).
  bool shouldDrop({required bool isKey}) {
    if (isKey) return false;
    if (_consecutiveDrops >= maxConsecutiveDrops) return false;
    final windowBits = targetBitrateBps * bufferWindowSeconds;
    final fullness = _bufferBits / windowBits;
    return fullness > dropOvershootFullness;
  }

  /// Record that a frame was dropped (no bits emitted). The buffer
  /// still drains by one frame’s worth of target bits because the
  /// real-time clock advanced even though we sent nothing.
  void noteDrop() {
    _bufferBits -= targetBitsPerFrame;
    final windowBits = targetBitrateBps * bufferWindowSeconds;
    final clamp = 2.0 * windowBits;
    if (_bufferBits < -clamp) _bufferBits = -clamp;
    _consecutiveDrops += 1;
    _totalDropped += 1;
  }

  /// Pick a `qi` for the next frame. Call before encoding.
  int pickQi({required bool isKey}) {
    final windowBits = targetBitrateBps * bufferWindowSeconds;
    final fullness = _bufferBits / windowBits;
    var adj = (fullness * qiStepGain).round();
    // For keyframes, bias one step down — they always cost more than a
    // P-frame so without the bias the controller would push qi up the
    // moment a key lands and then back down for the next P-frame.
    if (isKey) adj -= 1;

    var target = (startQi + adj);
    // Slew-rate limit relative to the previous frame's qi.
    final lo = _currentQi - maxQiStepPerFrame;
    final hi = _currentQi + maxQiStepPerFrame;
    target = math.max(lo, math.min(hi, target));
    target = math.max(minQi, math.min(maxQi, target));
    _currentQi = target;
    return target;
  }

  /// Update the controller after encoding a frame.
  /// `frameBytes` is the size of the produced bitstream (in bytes).
  void update({required int frameBytes, required bool isKey}) {
    final actualBits = frameBytes * 8;
    final target =
        isKey ? targetBitsPerFrame * keyframeBoost : targetBitsPerFrame;
    _bufferBits += actualBits - target;
    // Clamp buffer to ±2 windows to keep response bounded if content
    // jumps far from the operating point.
    final windowBits = targetBitrateBps * bufferWindowSeconds;
    final clamp = 2.0 * windowBits;
    if (_bufferBits > clamp) _bufferBits = clamp;
    if (_bufferBits < -clamp) _bufferBits = -clamp;
    _framesEncoded += 1;
    _totalBitsEmitted += actualBits;
    _consecutiveDrops = 0;
  }

  /// Change the target bitrate at runtime. Useful for ABR drivers
  /// reacting to network feedback. The leaky bucket is NOT reset —
  /// existing drift propagates into the new operating point so the
  /// controller smoothly transitions. Throws if [newBps] <= 0.
  void setTargetBitrate(int newBps) {
    if (newBps <= 0) {
      throw ArgumentError('targetBitrateBps must be > 0 (got $newBps)');
    }
    _targetBitrateBps = newBps;
  }

  /// Change the nominal framerate at runtime. The leaky bucket is NOT
  /// reset. Throws if [newFps] <= 0.
  void setFramerate(double newFps) {
    if (newFps <= 0) {
      throw ArgumentError('framerate must be > 0 (got $newFps)');
    }
    _framerate = newFps;
  }

  /// Reset all in-flight controller state (leaky bucket, frame /
  /// byte / drop counters, current qi back to [startQi]). The
  /// configured bitrate / framerate / qi window are NOT touched. Pair
  /// with [Vp8Encoder.reset] when restarting a session.
  void reset() {
    _bufferBits = 0.0;
    _framesEncoded = 0;
    _totalBitsEmitted = 0;
    _consecutiveDrops = 0;
    _totalDropped = 0;
    _currentQi = startQi;
  }
}
