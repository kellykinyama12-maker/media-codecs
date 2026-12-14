// Encoder-side loop-filter pass.
//
// Applies the in-loop deblocking filter to the encoder's reconstruction
// planes so they match what the decoder will produce. The encoder writes
// `refresh_entropy_probs=1`, segmentation disabled, mode/ref LF deltas
// disabled, so the per-MB filter level is just `filterLevel` from the
// frame header (or 0, which is a no-op handled by the caller).

import 'dart:typed_data';

import '../loop_filter.dart';
import '../mode_info.dart';

void applyEncoderLoopFilter({
  required Uint8List y,
  required int yStride,
  required Uint8List u,
  required Uint8List v,
  required int uvStride,
  required int mbRows,
  required int mbCols,
  required List<ModeInfo> mi,
  required int filterLevel,
  required int sharpness,
  required int filterType, // 0 = normal, 1 = simple
  required bool isKeyFrame,
}) {
  if (filterLevel == 0) return;
  final lut = LoopFilterLut.forSharpness(sharpness);
  final frameType = isKeyFrame ? frameKey : frameInter;
  final simple = filterType != 0;
  final info = lut.infoFor(frameType, filterLevel);

  for (var r = 0; r < mbRows; r++) {
    for (var c = 0; c < mbCols; c++) {
      final mb = mi[r * mbCols + c];
      final yOff = r * 16 * yStride + c * 16;
      final uvOff = r * 8 * uvStride + c * 8;
      final filterInner = mb.is4x4 || !mb.skipCoeff;

      if (simple) {
        if (c > 0) {
          loopFilterSimpleVerticalEdge(y, yOff, yStride, info.mblim);
        }
        if (filterInner) {
          loopFilterBvs(y, yOff, yStride, info.blim);
        }
        if (r > 0) {
          loopFilterSimpleHorizontalEdge(y, yOff, yStride, info.mblim);
        }
        if (filterInner) {
          loopFilterBhs(y, yOff, yStride, info.blim);
        }
      } else {
        if (c > 0) {
          loopFilterMbv(y, yOff, yStride, u, uvOff, v, uvOff, uvStride, info);
        }
        if (filterInner) {
          loopFilterBv(y, yOff, yStride, u, uvOff, v, uvOff, uvStride, info);
        }
        if (r > 0) {
          loopFilterMbh(y, yOff, yStride, u, uvOff, v, uvOff, uvStride, info);
        }
        if (filterInner) {
          loopFilterBh(y, yOff, yStride, u, uvOff, v, uvOff, uvStride, info);
        }
      }
    }
  }
}
