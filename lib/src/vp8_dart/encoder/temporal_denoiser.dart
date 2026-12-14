// Temporal denoiser for the VP8 encoder, tuned for video-conferencing
// content (talking head + webcam sensor noise).
//
// Webcam-class cameras inject ~1-3 LSB of per-pixel random noise on every
// frame. That noise is uncorrelated frame-to-frame so it is forced through
// the residual coder on every MB, costing bits without contributing
// perceptual information. The denoiser pulls each near-static MB's source
// samples toward the previous frame's reconstruction, which has already
// been quantised (low-pass-filtered). The result feeds both motion search
// and the residual encode; the decoder is unchanged.
//
// Per-MB decision: if SAD(src, prev_recon at ZEROMV) <= [motionThreshold],
// blend `out = (3*src + prev) >> 2` (a 25%-strength IIR toward the
// reference). Otherwise the MB passes through unchanged so real motion
// and scene-content edges are preserved.
//
// Only luma is denoised. Chroma is typically smoothed by the ISP upstream
// and the residual cost of UV noise is negligible compared with Y.

import 'dart:typed_data';

import '../ref_frame.dart';
import 'motion_search.dart';

class TemporalDenoiser {
  TemporalDenoiser({
    this.motionThreshold = 256,
  }) : assert(motionThreshold >= 0);

  /// Per-16x16-MB zero-MV SAD ceiling below which the MB is treated as
  /// near-static and gets blended toward the reference. The default of
  /// 256 corresponds to about 1 LSB of average per-pixel difference.
  final int motionThreshold;

  /// Per-MB statistic from the most recent [denoiseY] call.
  /// `mbCount` is the total number of MBs; `denoisedMbCount` is how many
  /// were blended (the rest were copied verbatim).
  int _denoisedMbCount = 0;
  int _totalMbCount = 0;
  int get lastDenoisedMbCount => _denoisedMbCount;
  int get lastTotalMbCount => _totalMbCount;

  /// Build a denoised Y plane the same size / stride as [srcY].
  ///
  /// `srcY` must be tightly packed at `srcYStride` over `height` rows.
  /// `prevRef` is the previous frame's bordered reconstruction (the
  /// encoder's `_prevLast`).
  Uint8List denoiseY({
    required int width,
    required int height,
    required Uint8List srcY,
    required int srcYStride,
    required RefFrame prevRef,
  }) {
    final out = Uint8List(srcY.length);
    // Copy the whole source first so any non-MB-aligned border rows /
    // columns (the visible region is always MB-aligned here) and any
    // tail bytes are preserved exactly.
    out.setRange(0, srcY.length, srcY);

    final mbCols = width >> 4;
    final mbRows = height >> 4;
    _totalMbCount = mbCols * mbRows;
    var blended = 0;

    final refStride = prevRef.yStride;
    final refOrigin = prevRef.yOrigin;
    final refY = prevRef.y;

    for (var mbRow = 0; mbRow < mbRows; mbRow++) {
      for (var mbCol = 0; mbCol < mbCols; mbCol++) {
        final sad = sad16x16At(
          srcY: srcY,
          srcYStride: srcYStride,
          ref: prevRef,
          mbRow: mbRow,
          mbCol: mbCol,
        );
        if (sad > motionThreshold) continue;

        // Blend this MB: out = (3*src + prev) >> 2.
        final srcOff = mbRow * 16 * srcYStride + mbCol * 16;
        final refOff = refOrigin + mbRow * 16 * refStride + mbCol * 16;
        for (var r = 0; r < 16; r++) {
          final sRow = srcOff + r * srcYStride;
          final rRow = refOff + r * refStride;
          for (var c = 0; c < 16; c++) {
            final s = srcY[sRow + c];
            final p = refY[rRow + c];
            out[sRow + c] = ((s * 3 + p + 2) >> 2) & 0xff;
          }
        }
        blended += 1;
      }
    }
    _denoisedMbCount = blended;
    return out;
  }
}
