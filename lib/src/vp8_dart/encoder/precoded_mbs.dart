// Inter macroblocks coded ahead of [encodeInterFrame], e.g. on worker
// isolates. Coding an inter MB (prediction, transform, quantisation and
// reconstruction) depends only on its reference, MV, source and quantiser,
// not on neighbouring MBs, so it can run in parallel once modes are
// decided. [encodeInterFrame] takes a precoded MB only when its reference
// and MV match what it is about to code, and codes the rest itself.

import 'dart:typed_data';

import '../ref_frame.dart';
import 'encode_mb.dart' show EncodedMb;

final Int16List _noDq = Int16List(0);

/// An inter frame after mode decision, before coding (see
/// [Vp8Encoder.encodeFrameAsync]).
final class InterFramePlan {
  InterFramePlan({
    required this.ref,
    required this.qi,
    required this.srcY,
    required this.srcYStride,
    required this.srcU,
    required this.srcV,
    required this.srcUvStride,
    required this.plan,
  });

  /// The LAST reference.
  final RefFrame ref;

  /// Frame quantizer index (no segmentation).
  final int qi;

  final Uint8List srcY, srcU, srcV;
  final int srcYStride, srcUvStride;

  /// Per MB: reference frame (LAST, or 0 for MBs to code in sequence), MV
  /// row, MV col (1/8 pel). Same layout as [PrecodedMbs.plan].
  final Int32List plan;
}

final class PrecodedMbs {
  PrecodedMbs({
    required this.plan,
    required this.reconY,
    required this.reconU,
    required this.reconV,
    required this.qcoeff,
    required this.eobs,
  });

  /// Per MB: reference frame (0 = not precoded), MV row, MV col (1/8 pel).
  final Int32List plan;

  /// Reconstruction in [encodeInterFrame]'s layout (strides mbCols * 16 and
  /// mbCols * 8); only precoded MBs' blocks are meaningful.
  final Uint8List reconY, reconU, reconV;

  /// 400 coefficients and 25 EOBs per MB.
  final Int16List qcoeff;
  final Uint8List eobs;

  /// If MB [mbIndex] was precoded with reference [refFrame] and MV
  /// ([mvRow], [mvCol]), copies its reconstruction into the destination
  /// planes and returns its coefficients; otherwise null.
  EncodedMb? take(
    int mbIndex,
    int refFrame,
    int mvRow,
    int mvCol,
    Uint8List dstY,
    Uint8List dstU,
    Uint8List dstV,
    int yOff,
    int uvOff,
    int yStride,
    int uvStride,
  ) {
    final p = 3 * mbIndex;
    if (plan[p] != refFrame || plan[p + 1] != mvRow || plan[p + 2] != mvCol) {
      return null;
    }
    for (var r = 0; r < 16; r++) {
      final o = yOff + r * yStride;
      dstY.setRange(o, o + 16, reconY, o);
    }
    for (var r = 0; r < 8; r++) {
      final o = uvOff + r * uvStride;
      dstU.setRange(o, o + 8, reconU, o);
      dstV.setRange(o, o + 8, reconV, o);
    }
    return EncodedMb(
      qcoeff: Int16List.sublistView(qcoeff, 400 * mbIndex, 400 * mbIndex + 400),
      dqcoeff: _noDq,
      eobs: Uint8List.sublistView(eobs, 25 * mbIndex, 25 * mbIndex + 25),
      hasY2: true,
    );
  }
}
