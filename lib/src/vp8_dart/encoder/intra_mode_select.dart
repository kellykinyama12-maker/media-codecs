// VP8 keyframe intra-mode selection (16x16 luma + 8x8 chroma).
//
// Phase 12: for each MB the keyframe encoder used to default to DC_PRED for
// both luma and chroma. That choice is correct but produces a coarse
// reconstruction, which in turn starves the inter encoder's motion search of
// usable reference texture. This file adds a SAD-based picker that tries the
// four DC/V/H/TM predictors and returns the lowest-SAD mode (with a small
// fixed bias toward DC because it is cheaper to signal in the keyframe
// y-mode tree).

import 'dart:typed_data';

import '../intra_pred.dart';

const _yModeBias = <int>[
  0, // dcPred
  64, // vPred
  64, // hPred
  96, // tmPred
];

const _uvModeBias = <int>[
  0, // dcPred
  32, // vPred
  32, // hPred
  48, // tmPred
];

int _sadNxN(
  Uint8List src,
  int srcOff,
  int srcStride,
  Uint8List pred,
  int n,
) {
  var sad = 0;
  for (var r = 0; r < n; r++) {
    final sRow = srcOff + r * srcStride;
    final pRow = r * n;
    for (var c = 0; c < n; c++) {
      final d = src[sRow + c] - pred[pRow + c];
      sad += d < 0 ? -d : d;
    }
  }
  return sad;
}

int _pickBestMode({
  required Uint8List src,
  required int srcOff,
  required int srcStride,
  required Uint8List above,
  required Uint8List left,
  required int topLeft,
  required bool upAvail,
  required bool leftAvail,
  required int bs,
  required List<int> bias,
  List<int>? rdRateBias,
}) {
  // P71: when an RD rate bias is supplied, it fully replaces the
  // hand-tuned legacy bias array. Must have length 4 (one per mode).
  final effectiveBias = rdRateBias ?? bias;
  final pred = Uint8List(bs * bs);
  var bestMode = dcPred;
  var bestScore = 1 << 30;
  for (final mode in const [dcPred, vPred, hPred, tmPred]) {
    if (mode == vPred && !upAvail) continue;
    if (mode == hPred && !leftAvail) continue;
    if (mode == tmPred && !(upAvail && leftAvail)) continue;
    if (bs == 16) {
      predict16x16(
          mode, pred, 0, bs, above, 0, left, 0, topLeft, upAvail, leftAvail);
    } else {
      predict8x8(
          mode, pred, 0, bs, above, 0, left, 0, topLeft, upAvail, leftAvail);
    }
    final score =
        _sadNxN(src, srcOff, srcStride, pred, bs) + effectiveBias[mode];
    if (score < bestScore) {
      bestScore = score;
      bestMode = mode;
    }
  }
  return bestMode;
}

/// Pick the 16x16 luma intra mode with the lowest SAD (plus a small bias
/// favoring DC) for the given MB source against the supplied neighbor
/// samples. Considers DC/V/H/TM only (no B_PRED).
int pickBestY16x16Mode({
  required Uint8List srcY,
  required int srcYOff,
  required int srcYStride,
  required Uint8List aboveY,
  required Uint8List leftY,
  required int topLeftY,
  required bool upAvail,
  required bool leftAvail,
  List<int>? rdRateBias,
}) =>
    _pickBestMode(
      src: srcY,
      srcOff: srcYOff,
      srcStride: srcYStride,
      above: aboveY,
      left: leftY,
      topLeft: topLeftY,
      upAvail: upAvail,
      leftAvail: leftAvail,
      bs: 16,
      bias: _yModeBias,
      rdRateBias: rdRateBias,
    );

/// Pick a single UV intra mode by summing U and V SAD across both 8x8
/// planes (VP8 codes one uv mode per MB shared by U and V).
int pickBestUv8x8Mode({
  required Uint8List srcU,
  required int srcUOff,
  required Uint8List srcV,
  required int srcVOff,
  required int srcUvStride,
  required Uint8List aboveU,
  required Uint8List leftU,
  required int topLeftU,
  required Uint8List aboveV,
  required Uint8List leftV,
  required int topLeftV,
  required bool upAvail,
  required bool leftAvail,
  List<int>? rdRateBias,
}) {
  final effectiveBias = rdRateBias ?? _uvModeBias;
  final pred = Uint8List(64);
  var bestMode = dcPred;
  var bestScore = 1 << 30;
  for (final mode in const [dcPred, vPred, hPred, tmPred]) {
    if (mode == vPred && !upAvail) continue;
    if (mode == hPred && !leftAvail) continue;
    if (mode == tmPred && !(upAvail && leftAvail)) continue;
    predict8x8(
        mode, pred, 0, 8, aboveU, 0, leftU, 0, topLeftU, upAvail, leftAvail);
    var s = _sadNxN(srcU, srcUOff, srcUvStride, pred, 8);
    predict8x8(
        mode, pred, 0, 8, aboveV, 0, leftV, 0, topLeftV, upAvail, leftAvail);
    s += _sadNxN(srcV, srcVOff, srcUvStride, pred, 8);
    s += effectiveBias[mode];
    if (s < bestScore) {
      bestScore = s;
      bestMode = mode;
    }
  }
  return bestMode;
}

/// Per-4x4 B_PRED mode pick + total SAD across the 16 Y blocks.
///
/// Walks all 16 sub-blocks in raster order. For each, it gathers the
/// above/left neighbour samples FROM THE SOURCE PLANE (an approximation —
/// the real decoder will see reconstructed neighbours, which diverge from
/// source at higher qi). Picks the lowest-SAD sub-mode from the 10
/// `bDcPred..bHuPred` candidates with a small fixed bias favouring
/// `bDcPred` (it is cheapest to signal in the tree).
///
/// The returned `totalSad` plus an external rate term can be compared
/// against the best 16x16 mode's SAD to decide whether B_PRED is worth
/// the extra mode bits.
///
/// [aboveYExternal] is the 16 samples above the MB (the row above the
/// top of the MB, from source). [leftYExternal] is the 16 samples to the
/// left. [topLeftY] is the corner. These may be border (127/129/127) when
/// off the frame edge — that matches the decoder.
({List<int> bModes, int totalSad}) pickBestY4x4Modes({
  required Uint8List srcY,
  required int srcYOff,
  required int srcYStride,
  required Uint8List aboveYExternal, // 16 samples
  required Uint8List leftYExternal, // 16 samples
  required int topLeftY,
  required Uint8List aboveRightY, // 4 samples (col 16..19 of row above MB)
  required bool upAvail,
  required bool leftAvail,
}) {
  const int b4x4Bias = 4; // small bias favouring bDcPred
  final bModes = List<int>.filled(16, bDcPred);
  var totalSad = 0;

  // Scratch buffers reused per block.
  final above8 = Uint8List(8);
  final left4 = Uint8List(4);
  final pred4 = Uint8List(16);

  // We mirror the decoder's per-block neighbour gathering but read from
  // the source plane (and the external aboveY/leftY pre-built from
  // source for the top row / left column of the MB).
  for (var b = 0; b < 16; b++) {
    final br = b >> 2;
    final bc = b & 3;

    // above[0..7]
    if (br > 0) {
      // Within MB: row (br*4 - 1) of source.
      final aboveBase = srcYOff + (br * 4 - 1) * srcYStride + bc * 4;
      for (var i = 0; i < 4; i++) {
        above8[i] = srcY[aboveBase + i];
      }
      if (bc < 3) {
        for (var i = 0; i < 4; i++) {
          above8[4 + i] = srcY[aboveBase + 4 + i];
        }
      } else {
        // Above-right is the same row, columns 16..19 of the MB --
        // outside the MB, so fall back to aboveRightY (which the caller
        // provides for the row above the MB). This is an approximation:
        // the *real* decoder reads above-MB row regardless of br; for
        // br>0 there is no in-frame source for the diagonal so libvpx
        // also falls back to the above-MB above-right. Close enough.
        for (var i = 0; i < 4; i++) {
          above8[4 + i] = aboveRightY[i];
        }
      }
    } else {
      // Top row of MB: use aboveYExternal.
      for (var i = 0; i < 4; i++) {
        above8[i] = aboveYExternal[bc * 4 + i];
      }
      if (bc < 3) {
        for (var i = 0; i < 4; i++) {
          above8[4 + i] = aboveYExternal[bc * 4 + 4 + i];
        }
      } else {
        for (var i = 0; i < 4; i++) {
          above8[4 + i] = aboveRightY[i];
        }
      }
    }

    // left[0..3]
    if (bc > 0) {
      final leftBase = srcYOff + br * 4 * srcYStride + bc * 4 - 1;
      for (var r = 0; r < 4; r++) {
        left4[r] = srcY[leftBase + r * srcYStride];
      }
    } else {
      for (var r = 0; r < 4; r++) {
        left4[r] = leftYExternal[br * 4 + r];
      }
    }

    // topLeft
    int tl;
    if (br > 0 && bc > 0) {
      tl = srcY[srcYOff + (br * 4 - 1) * srcYStride + bc * 4 - 1];
    } else if (br == 0 && bc > 0) {
      tl = aboveYExternal[bc * 4 - 1];
    } else if (br > 0 && bc == 0) {
      tl = leftYExternal[br * 4 - 1];
    } else {
      tl = topLeftY;
    }

    final srcBase = srcYOff + br * 4 * srcYStride + bc * 4;
    var bestMode = bDcPred;
    var bestScore = 1 << 30;
    for (final mode in const [
      bDcPred,
      bTmPred,
      bVePred,
      bHePred,
      bLdPred,
      bRdPred,
      bVrPred,
      bVlPred,
      bHdPred,
      bHuPred,
    ]) {
      // Skip modes whose neighbour samples are off-frame; the decoder
      // uses border values, but the picker is happier ignoring them.
      // Top-row blocks with no upAvail still have aboveYExternal=127,
      // which is a valid context, so we let those run.
      predict4x4(mode, pred4, 0, 4, tl, above8, 0, left4, 0);
      var sad = 0;
      for (var r = 0; r < 4; r++) {
        for (var c = 0; c < 4; c++) {
          final d = srcY[srcBase + r * srcYStride + c] - pred4[r * 4 + c];
          sad += d < 0 ? -d : d;
        }
      }
      if (mode != bDcPred) sad += b4x4Bias;
      if (sad < bestScore) {
        bestScore = sad;
        bestMode = mode;
      }
    }
    bModes[b] = bestMode;
    totalSad += bestScore;
  }

  // Suppress unused-parameter warning when upAvail/leftAvail are not
  // consulted directly (above gathering uses external arrays that already
  // encode border fills for missing neighbours).
  if (!upAvail && !leftAvail) {
    // no-op
  }
  return (bModes: bModes, totalSad: totalSad);
}
