// WebRTC's VP8 temporal layering, as LibvpxVp8Encoder drives libvpx with
// it: DefaultTemporalLayers (modules/video_coding/codecs/vp8/
// default_temporal_layers.cc) for the per-frame reference / update flags,
// layer ids and libvpx's ts_* configuration, and SimulcastRateAllocator's
// split of the bitrate over the layers.

import 'dart:typed_data';

/// One frame of a temporal pattern: the VP8_EFLAG_* flags to encode it
/// with (VPX_EFLAG_FORCE_KF alone for a key frame) and its temporal layer.
final class Vp8LayerFrame {
  const Vp8LayerFrame(this.flags, this.layerId);

  /// VP8_EFLAG_* flags ([Vp8EncodeFlags] values).
  final int flags;
  final int layerId;
}

// BufferFlags: kNone, kReference, kUpdate, kReferenceAndUpdate.
const _n = 0, _r = 1, _u = 2, _ru = 3;

// GetDependencyInfo: [last, golden, altref, freeze entropy] per frame.
const List<List<List<int>>> _patterns = [
  [
    [_ru, _n, _n, 0],
  ],
  [
    [_ru, _n, _n, 0],
    [_r, _u, _n, 0],
    [_ru, _n, _n, 0],
    [_r, _r, _n, 1],
  ],
  [
    [_ru, _n, _n, 0],
    [_r, _n, _n, 1],
    [_r, _u, _n, 0],
    [_r, _r, _n, 1],
    [_ru, _n, _n, 0],
    [_r, _r, _n, 1],
    [_r, _ru, _n, 0],
    [_r, _r, _n, 1],
  ],
  [
    [_ru, _n, _n, 0],
    [_r, _n, _n, 1],
    [_r, _n, _u, 0],
    [_r, _n, _r, 1],
    [_r, _u, _n, 0],
    [_r, _r, _r, 1],
    [_r, _r, _ru, 0],
    [_r, _r, _r, 1],
    [_ru, _n, _n, 0],
    [_r, _r, _r, 1],
    [_r, _r, _ru, 0],
    [_r, _r, _r, 1],
    [_r, _ru, _n, 0],
    [_r, _r, _r, 1],
    [_r, _r, _ru, 0],
    [_r, _r, _r, 1],
  ],
];

// GetTemporalIds.
const List<List<int>> _temporalIds = [
  [0],
  [0, 1],
  [0, 2, 1, 2],
  [0, 3, 2, 3, 1, 3, 2, 3],
];

// SimulcastRateAllocator's kLayerRateAllocation (cumulative fractions).
final List<Float32List> _rateAlloc = [
  Float32List.fromList([1.0]),
  Float32List.fromList([0.6, 1.0]),
  Float32List.fromList([0.4, 0.6, 1.0]),
  Float32List.fromList([0.25, 0.4, 0.6, 1.0]),
];

// VP8_EFLAG_* values (vpx/vp8cx.h) and VPX_EFLAG_FORCE_KF.
const int _noRefLast = 1 << 16, _noRefGf = 1 << 17, _noRefArf = 1 << 21;
const int _noUpdLast = 1 << 18, _noUpdGf = 1 << 22, _noUpdArf = 1 << 23;
const int _noUpdEntropy = 1 << 20, _forceKf = 1;

/// WebRTC's DefaultTemporalLayers for 1..4 layers.
///
/// Per frame call [next], encode with the returned flags and layer id
/// (VP8E_SET_FRAME_FLAGS / VP8E_SET_TEMPORAL_LAYER_ID), then report the
/// outcome with [onEncoded]. Configure the encoder with [periodicity],
/// [layerIds], [rateDecimators] and [layerBitrates].
final class Vp8TemporalLayers {
  Vp8TemporalLayers(this.numLayers) {
    if (numLayers < 1 || numLayers > 4) {
      throw ArgumentError.value(numLayers, 'numLayers', 'must be 1..4');
    }
    for (final e in _pattern) {
      for (var b = 0; b < 3; b++) {
        if ((e[b] & _u) != 0) _static[b] = false;
      }
    }
  }

  final int numLayers;
  List<List<int>> get _pattern => _patterns[numLayers - 1];
  List<int> get _ids => _temporalIds[numLayers - 1];

  int _patternIdx = -1;
  final List<int> _sinceRefresh = [0, 0, 0];
  final List<bool> _static = [true, true, true];

  // The frame between [next] and [onEncoded] and its updated buffers.
  int _pendingUpdates = 0;
  bool _pending = false;

  /// `ts_periodicity`, `ts_layer_id` and `ts_rate_decimator`.
  int get periodicity => _ids.length;
  List<int> get layerIds => List<int>.of(_ids);
  List<int> get rateDecimators =>
      [for (var i = 0; i < numLayers; i++) 1 << (numLayers - i - 1)];

  /// The cumulative per-layer bitrates in kbit/s (`ts_target_bitrate`) for
  /// a total of [kbps].
  List<int> layerBitrates(int kbps) {
    final t = Float32List(1);
    return [
      for (final f in _rateAlloc[numLayers - 1])
        // uint32(float(kbps * f) + 0.5)
        ((t..[0] = kbps * f)[0] + 0.5).floor(),
    ];
  }

  /// The flags and layer of the next frame (NextFrameConfig). With
  /// [keyframe] (a key frame request) the frame is encoded as a key frame,
  /// as is the first frame.
  Vp8LayerFrame next({bool keyframe = false}) {
    final first = _patternIdx < 0;
    _patternIdx = (_patternIdx + 1) % _pattern.length;
    final e = _pattern[_patternIdx];
    final layer = _ids[_patternIdx % _ids.length];
    final use = [e[0], e[1], e[2]];
    if (first) {
      // Vp8FrameConfig::GetIntraFrameConfig.
      use.fillRange(0, 3, _u);
    } else {
      for (var b = 1; b < 3; b++) {
        if ((use[b] & _r) != 0 &&
            !_static[b] &&
            _sinceRefresh[b] >= _patternIdx) {
          use[b] &= ~_r;
        }
      }
      for (var b = 0; b < 3; b++) {
        _sinceRefresh[b]++;
      }
    }
    _pending = true;
    _pendingUpdates = 0;
    for (var b = 0; b < 3; b++) {
      if ((use[b] & _u) != 0) _pendingUpdates |= 1 << b;
    }
    // An intra frame config references nothing.
    final intra = !use.any((u) => (u & _r) != 0);
    if (keyframe || intra) return Vp8LayerFrame(_forceKf, layer);
    var flags = 0;
    if ((use[0] & _r) == 0) flags |= _noRefLast;
    if ((use[0] & _u) == 0) flags |= _noUpdLast;
    if ((use[1] & _r) == 0) flags |= _noRefGf;
    if ((use[1] & _u) == 0) flags |= _noUpdGf;
    if ((use[2] & _r) == 0) flags |= _noRefArf;
    if ((use[2] & _u) == 0) flags |= _noUpdArf;
    if (e[3] != 0) flags |= _noUpdEntropy;
    return Vp8LayerFrame(flags, layer);
  }

  /// Reports the outcome of the frame returned by [next] (OnEncodeDone /
  /// OnFrameDropped): [dropped] frames refresh nothing; a [keyframe]
  /// refreshes every buffer and restarts the pattern.
  void onEncoded({required bool dropped, required bool keyframe}) {
    if (!_pending) return;
    _pending = false;
    if (dropped) return;
    var updates = _pendingUpdates;
    if (keyframe && numLayers > 1) {
      _patternIdx = 0;
      for (var b = 0; b < 3; b++) {
        if (_static[b]) {
          _sinceRefresh[b] = 0;
        } else {
          updates |= 1 << b;
        }
      }
    }
    for (var b = 0; b < 3; b++) {
      if ((updates & (1 << b)) != 0) _sinceRefresh[b] = 0;
    }
  }
}
