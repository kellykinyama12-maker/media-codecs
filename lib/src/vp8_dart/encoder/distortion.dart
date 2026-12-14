// P67 (foundational): distortion (SSE) helpers and the Lagrangian
// rate-distortion combining macro. Companion to mv_cost.dart (P60),
// rd_consts.dart (P61), mode_rate.dart (P64), inter_mode_rate.dart
// (P65/P66). No wiring yet.
//
// Mirrors libvpx vp8/encoder/rdopt.h:
//   #define RDCOST(RM,DM,R,D) ( ((128 + (R) * (RM)) >> 8) + (D) * (DM) )
// where R is in 1/256-bit units (vp8_prob_cost convention) and DM is
// usually 1. This file fixes DM=1 since dart_vp8 does not use the
// distortion multiplier path.

import 'dart:typed_data';

/// Sum of squared errors over a `w x h` block. `src`/`ref` are byte
/// planes; rows are at `srcOff + r*srcStride` and `refOff + r*refStride`.
int sse({
  required Uint8List src,
  required int srcOff,
  required int srcStride,
  required Uint8List ref,
  required int refOff,
  required int refStride,
  required int w,
  required int h,
}) {
  var s = 0;
  for (var r = 0; r < h; r++) {
    final sRow = srcOff + r * srcStride;
    final rRow = refOff + r * refStride;
    for (var c = 0; c < w; c++) {
      final d = src[sRow + c] - ref[rRow + c];
      s += d * d;
    }
  }
  return s;
}

/// 16x16 SSE, inlined for the common MB-luma case.
int sse16x16({
  required Uint8List src,
  required int srcOff,
  required int srcStride,
  required Uint8List ref,
  required int refOff,
  required int refStride,
}) {
  var s = 0;
  for (var r = 0; r < 16; r++) {
    final sRow = srcOff + r * srcStride;
    final rRow = refOff + r * refStride;
    for (var c = 0; c < 16; c++) {
      final d = src[sRow + c] - ref[rRow + c];
      s += d * d;
    }
  }
  return s;
}

/// 8x8 SSE, for the U/V MB-chroma case.
int sse8x8({
  required Uint8List src,
  required int srcOff,
  required int srcStride,
  required Uint8List ref,
  required int refOff,
  required int refStride,
}) {
  var s = 0;
  for (var r = 0; r < 8; r++) {
    final sRow = srcOff + r * srcStride;
    final rRow = refOff + r * refStride;
    for (var c = 0; c < 8; c++) {
      final d = src[sRow + c] - ref[rRow + c];
      s += d * d;
    }
  }
  return s;
}

/// Lagrangian RD cost: `distortion + ((128 + rate * rdMult) >> 8)`.
///
/// `rate` is in 1/256-bit units (vp8_prob_cost convention). `rdMult`
/// is the per-frame multiplier from [RdConsts.rdMult]. `distortion`
/// is typically SSE in pixel-squared units.
int rdCost({required int distortion, required int rate, required int rdMult}) {
  return distortion + ((128 + rate * rdMult) >> 8);
}
