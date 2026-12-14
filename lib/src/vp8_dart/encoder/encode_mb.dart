// Per-macroblock intra encode pipeline.
//
// Port of `vp8/encoder/encodeintra.c::vp8_encode_intra16x16mby` +
// `vp8_encode_intra16x16mbuv`, fused into a single function that produces
// the quantized coefficients, dequantized coefficients (for tokenization
// /reconstruction), eobs, and the on-canvas reconstructed pixels for one
// macroblock.
//
// Layout (matches decoder side):
//   * qcoeff/dqcoeff: 25 * 16 = 400 entries. Blocks 0..15 = Y, 16..19 = U,
//     20..23 = V, 24 = Y2 (DC-of-DCs). All blocks are stored in raster
//     order (DC at slot 0).
//   * eobs: 25 bytes. For Y blocks (0..15) when the MB has a Y2 plane, the
//     value is the *AC-only* count (0..15) — i.e. the encoder convention,
//     identical to what `tokenizeMb` consumes. For Y2 and UV, it is the
//     ordinary last-nonzero-zigzag-index+1.
//
// Y2 handling on intra non-bPred:
//   1. fdct every Y block normally.
//   2. Collect the 16 Y-block DCs into a scratch buffer, walsh4x4.
//   3. Quantize Y2 with the y2 tables.
//   4. Inverse-walsh the *dequantized* Y2 and scatter the 16 values back
//      into each Y block's DC slot in `dqcoeff` (so reconstruction sees
//      the bitstream-derived DC, not the raw fdct DC).
//   5. Zero each Y block's qcoeff[0] so that AC-only tokenization is
//      well-defined; the Y block's `dqcoeff[0]` already holds the walsh
//      reconstruction.
//   6. Quantize Y AC and UV blocks.

import 'dart:typed_data';

import '../idct.dart';
import '../intra_pred.dart';
import 'fdct.dart';
import 'fquant.dart';

class EncodedMb {
  EncodedMb({
    required this.qcoeff,
    required this.dqcoeff,
    required this.eobs,
    required this.hasY2,
  });

  final Int16List qcoeff; // length 400
  final Int16List dqcoeff; // length 400
  final Uint8List eobs; // length 25
  final bool hasY2;

  /// True iff every block is fully zero (mb_skip_coeff = 1 in the bitstream).
  bool get skipCoeff {
    for (var i = 0; i < eobs.length; i++) {
      if (eobs[i] != 0) return false;
    }
    return true;
  }
}

/// Encode a single intra macroblock using the 16x16 Y mode and 8x8 UV mode.
/// `yMode` must be one of [dcPred], [vPred], [hPred], [tmPred]; `uvMode`
/// likewise. (B_PRED is not yet supported by this fast path.)
///
/// The function writes:
///   * reconstructed Y pixels into `dstY[dstYOff..]` at `dstYStride`.
///   * reconstructed U/V pixels into `dstU`/`dstV` at `dstUvStride`.
///   * an [EncodedMb] holding the coefficient buffers and eobs.
EncodedMb encodeIntraMb16x16({
  required int yMode,
  required int uvMode,
  // Source plane pointers.
  required Uint8List srcY,
  required int srcYOff,
  required int srcYStride,
  required Uint8List srcU,
  required int srcUOff,
  required int srcUStride,
  required Uint8List srcV,
  required int srcVOff,
  required int srcVStride,
  // Destination (reconstruction) plane pointers.
  required Uint8List dstY,
  required int dstYOff,
  required int dstYStride,
  required Uint8List dstU,
  required int dstUOff,
  required Uint8List dstV,
  required int dstVOff,
  required int dstUvStride,
  // Neighbour context (already filled with reconstructed neighbours or VP8
  // border values: 127 above, 129 left, 127 top-left).
  required Uint8List aboveY, // 16 samples
  required int aboveYOff,
  required Uint8List leftY, // 16 samples
  required int leftYOff,
  required int topLeftY,
  required Uint8List aboveU, // 8 samples
  required int aboveUOff,
  required Uint8List leftU, // 8 samples
  required int leftUOff,
  required int topLeftU,
  required Uint8List aboveV, // 8 samples
  required int aboveVOff,
  required Uint8List leftV, // 8 samples
  required int leftVOff,
  required int topLeftV,
  required bool upAvail,
  required bool leftAvail,
  required QuantizerTables qTables,
  bool useRegularQuant = false,
}) {
  final qcoeff = Int16List(25 * 16);
  final dqcoeff = Int16List(25 * 16);
  final eobs = Uint8List(25);

  // --- 1. Predict Y (16x16) into a packed predictor buffer. ---
  final predY = Uint8List(256);
  predict16x16(
    yMode,
    predY,
    0,
    16,
    aboveY,
    aboveYOff,
    leftY,
    leftYOff,
    topLeftY,
    upAvail,
    leftAvail,
  );

  // --- 2. fdct each Y 4x4 block; coeff written to qcoeff[i*16..]. ---
  //   Temporarily reuse `qcoeff` as the unquantized fdct output (it will
  //   be overwritten by the quantizer below).
  final residual = Int16List(16);
  for (var by = 0; by < 4; by++) {
    for (var bx = 0; bx < 4; bx++) {
      final blockIdx = by * 4 + bx;
      // Compute residual = src - pred for this 4x4.
      for (var r = 0; r < 4; r++) {
        for (var c = 0; c < 4; c++) {
          final s = srcY[srcYOff + (by * 4 + r) * srcYStride + (bx * 4 + c)];
          final p = predY[(by * 4 + r) * 16 + (bx * 4 + c)];
          residual[r * 4 + c] = s - p;
        }
      }
      shortFdct4x4(residual, 0, qcoeff, blockIdx * 16, 8);
    }
  }

  // --- 3. Build Y2 input from the 16 Y DCs, then walsh into Y2 coeffs. ---
  final y2In = Int16List(16);
  for (var i = 0; i < 16; i++) {
    y2In[i] = qcoeff[i * 16];
  }
  shortWalsh4x4(y2In, 0, qcoeff, 24 * 16, 8);

  // --- 4. Quantize Y2. ---
  final eobY2 = useRegularQuant
      ? quantizeBlockRegular(
          coeff: qcoeff,
          coeffOff: 24 * 16,
          qcoeff: qcoeff,
          qcoeffOff: 24 * 16,
          dqcoeff: dqcoeff,
          dqcoeffOff: 24 * 16,
          tables: qTables.y2,
        )
      : quantizeBlockFast(
          coeff: qcoeff,
          coeffOff: 24 * 16,
          qcoeff: qcoeff,
          qcoeffOff: 24 * 16,
          dqcoeff: dqcoeff,
          dqcoeffOff: 24 * 16,
          tables: qTables.y2,
        );
  eobs[24] = eobY2;

  // --- 5. Quantize Y AC for each block (we quantize all 16 coefs then
  //   overwrite the DC slot with the walsh-derived reconstruction below).
  for (var b = 0; b < 16; b++) {
    final eob = useRegularQuant
        ? quantizeBlockRegular(
            coeff: qcoeff,
            coeffOff: b * 16,
            qcoeff: qcoeff,
            qcoeffOff: b * 16,
            dqcoeff: dqcoeff,
            dqcoeffOff: b * 16,
            tables: qTables.y1,
          )
        : quantizeBlockFast(
            coeff: qcoeff,
            coeffOff: b * 16,
            qcoeff: qcoeff,
            qcoeffOff: b * 16,
            dqcoeff: dqcoeff,
            dqcoeffOff: b * 16,
            tables: qTables.y1,
          );
    // Convert eob into the AC-only count expected by the tokenizer:
    // libvpx's `vp8_fast_quantize_b_c` returns last_nz_zigzag+1 across all
    // 16 positions, but the DC position has zigzag index 0. Since we zero
    // qcoeff[b*16] just below, any eob == 1 (only DC nonzero) collapses
    // to 0; higher eobs remain unchanged. The simplest fix is to recompute
    // the eob over zigzag positions 1..15.
    qcoeff[b * 16] = 0;
    dqcoeff[b * 16] = 0;
    int newEob = 0;
    for (var i = 15; i >= 1; i--) {
      if (qcoeff[b * 16 + kZigZag1d[i]] != 0) {
        newEob = i + 1;
        break;
      }
    }
    eobs[b] = newEob;
    if (eob < 0) {} // unused-var sink
  }

  // --- 6. Distribute walsh-reconstructed DCs into each Y block's
  //   dqcoeff[0]. Matches the decoder path in recon.dart. ---
  if (eobY2 > 1) {
    final walshOut = Int16List(16);
    _inverseWalsh4x4Packed(dqcoeff, 24 * 16, walshOut, 0);
    for (var i = 0; i < 16; i++) {
      dqcoeff[i * 16] = walshOut[i];
    }
  } else {
    // DC-only fast path: replicate Y2 DC across all 16 Y DCs (with the
    // same +3 >> 3 rounding the decoder applies via inverseWalsh4x4Dc).
    final v = (dqcoeff[24 * 16] + 3) >> 3;
    for (var i = 0; i < 16; i++) {
      dqcoeff[i * 16] = v;
    }
  }

  // --- 7. Reconstruct Y plane: idct each block, add to predictor. ---
  for (var by = 0; by < 4; by++) {
    for (var bx = 0; bx < 4; bx++) {
      final blockIdx = by * 4 + bx;
      final predOff = (by * 4) * 16 + (bx * 4);
      final dstOff = dstYOff + (by * 4) * dstYStride + (bx * 4);
      if (eobs[blockIdx] >= 1) {
        idct4x4Add(
          dqcoeff,
          blockIdx * 16,
          predY,
          predOff,
          16,
          dstY,
          dstOff,
          dstYStride,
        );
      } else {
        final dc = dqcoeff[blockIdx * 16];
        if (dc != 0) {
          dcOnlyIdct4x4Add(dc, predY, predOff, 16, dstY, dstOff, dstYStride);
        } else {
          // Copy predictor.
          for (var r = 0; r < 4; r++) {
            for (var c = 0; c < 4; c++) {
              dstY[dstOff + r * dstYStride + c] = predY[predOff + r * 16 + c];
            }
          }
        }
      }
    }
  }

  // --- 8. Predict U and V (8x8 each) into packed predictor buffers. ---
  final predU = Uint8List(64);
  final predV = Uint8List(64);
  predict8x8(
    uvMode,
    predU,
    0,
    8,
    aboveU,
    aboveUOff,
    leftU,
    leftUOff,
    topLeftU,
    upAvail,
    leftAvail,
  );
  predict8x8(
    uvMode,
    predV,
    0,
    8,
    aboveV,
    aboveVOff,
    leftV,
    leftVOff,
    topLeftV,
    upAvail,
    leftAvail,
  );

  // --- 9. fdct + quantize each UV 4x4 block, then reconstruct. ---
  for (var plane = 0; plane < 2; plane++) {
    final pred = (plane == 0) ? predU : predV;
    final src = (plane == 0) ? srcU : srcV;
    final srcOff = (plane == 0) ? srcUOff : srcVOff;
    final srcStride = (plane == 0) ? srcUStride : srcVStride;
    final dst = (plane == 0) ? dstU : dstV;
    final dstOff = (plane == 0) ? dstUOff : dstVOff;
    final blockBase = 16 + plane * 4;

    for (var by = 0; by < 2; by++) {
      for (var bx = 0; bx < 2; bx++) {
        final blockIdx = blockBase + by * 2 + bx;
        for (var r = 0; r < 4; r++) {
          for (var c = 0; c < 4; c++) {
            final s = src[srcOff + (by * 4 + r) * srcStride + (bx * 4 + c)];
            final p = pred[(by * 4 + r) * 8 + (bx * 4 + c)];
            residual[r * 4 + c] = s - p;
          }
        }
        shortFdct4x4(residual, 0, qcoeff, blockIdx * 16, 8);
        final eob = useRegularQuant
            ? quantizeBlockRegular(
                coeff: qcoeff,
                coeffOff: blockIdx * 16,
                qcoeff: qcoeff,
                qcoeffOff: blockIdx * 16,
                dqcoeff: dqcoeff,
                dqcoeffOff: blockIdx * 16,
                tables: qTables.uv,
              )
            : quantizeBlockFast(
                coeff: qcoeff,
                coeffOff: blockIdx * 16,
                qcoeff: qcoeff,
                qcoeffOff: blockIdx * 16,
                dqcoeff: dqcoeff,
                dqcoeffOff: blockIdx * 16,
                tables: qTables.uv,
              );
        eobs[blockIdx] = eob;

        // Reconstruct UV block.
        final predOff = (by * 4) * 8 + (bx * 4);
        final outOff = dstOff + (by * 4) * dstUvStride + (bx * 4);
        if (eob > 1) {
          idct4x4Add(
            dqcoeff,
            blockIdx * 16,
            pred,
            predOff,
            8,
            dst,
            outOff,
            dstUvStride,
          );
        } else if (dqcoeff[blockIdx * 16] != 0) {
          dcOnlyIdct4x4Add(
            dqcoeff[blockIdx * 16],
            pred,
            predOff,
            8,
            dst,
            outOff,
            dstUvStride,
          );
        } else {
          for (var r = 0; r < 4; r++) {
            for (var c = 0; c < 4; c++) {
              dst[outOff + r * dstUvStride + c] = pred[predOff + r * 8 + c];
            }
          }
        }
      }
    }
  }

  return EncodedMb(
    qcoeff: qcoeff,
    dqcoeff: dqcoeff,
    eobs: eobs,
    hasY2: true,
  );
}

/// Encode a single intra macroblock using per-4x4 B_PRED for luma and the
/// supplied 8x8 [uvMode] for chroma. No Y2 plane is produced (B_PRED is the
/// only intra mode without a DC-of-DCs walsh block; the per-block DC lives
/// in `qcoeff[b*16+0]`).
///
/// [bModes] is 16 entries (raster order, one per 4x4 block) drawn from
/// `bDcPred..bHuPred`. Each block is predicted from the in-place
/// reconstructed neighbours: blocks earlier in the MB write their pixels
/// into [dstY] before later blocks read them, mirroring the decoder.
EncodedMb encodeIntraMbBpred({
  required List<int> bModes,
  required int uvMode,
  // Source plane pointers.
  required Uint8List srcY,
  required int srcYOff,
  required int srcYStride,
  required Uint8List srcU,
  required int srcUOff,
  required int srcUStride,
  required Uint8List srcV,
  required int srcVOff,
  required int srcVStride,
  // Destination (reconstruction) plane pointers.
  required Uint8List dstY,
  required int dstYOff,
  required int dstYStride,
  required Uint8List dstU,
  required int dstUOff,
  required Uint8List dstV,
  required int dstVOff,
  required int dstUvStride,
  // Same-MB-or-outside neighbour samples (the decoder reads these too).
  required Uint8List aboveU, // 8 samples
  required int aboveUOff,
  required Uint8List leftU, // 8 samples
  required int leftUOff,
  required int topLeftU,
  required Uint8List aboveV, // 8 samples
  required int aboveVOff,
  required Uint8List leftV, // 8 samples
  required int leftVOff,
  required int topLeftV,
  // For B_PRED Y, the above-right 4 samples used by blocks at column 3.
  required Uint8List aboveRightY, // 4 samples
  required bool upAvail,
  required bool leftAvail,
  required QuantizerTables qTables,
  bool useRegularQuant = false,
}) {
  if (bModes.length != 16) {
    throw ArgumentError('bModes must have 16 entries, got ${bModes.length}');
  }
  final qcoeff = Int16List(25 * 16);
  final dqcoeff = Int16List(25 * 16);
  final eobs = Uint8List(25);

  const int borderAbove = 127;
  const int borderLeft = 129;
  const int borderCorner = 127;

  final residual = Int16List(16);
  final pred4 = Uint8List(16);
  final above8 = Uint8List(8);
  final left4 = Uint8List(4);

  // --- Y per-4x4 loop. Mirrors decoder _reconstructLumaBpred neighbour
  //   gathering, but reads from dstY (which holds prior blocks' recon as
  //   we write them) and writes recon back to dstY.
  for (var b = 0; b < 16; b++) {
    final br = b >> 2;
    final bc = b & 3;
    final blockOff = dstYOff + br * 4 * dstYStride + bc * 4;

    // above[0..7]
    if (br > 0) {
      final aboveBase = blockOff - dstYStride;
      for (var i = 0; i < 4; i++) {
        above8[i] = dstY[aboveBase + i];
      }
      if (bc < 3) {
        for (var i = 0; i < 4; i++) {
          above8[4 + i] = dstY[aboveBase + 4 + i];
        }
      } else {
        for (var i = 0; i < 4; i++) {
          above8[4 + i] = aboveRightY[i];
        }
      }
    } else {
      if (upAvail) {
        final aboveBase = dstYOff - dstYStride + bc * 4;
        for (var i = 0; i < 4; i++) {
          above8[i] = dstY[aboveBase + i];
        }
        if (bc < 3) {
          for (var i = 0; i < 4; i++) {
            above8[4 + i] = dstY[aboveBase + 4 + i];
          }
        } else {
          for (var i = 0; i < 4; i++) {
            above8[4 + i] = aboveRightY[i];
          }
        }
      } else {
        for (var i = 0; i < 8; i++) {
          above8[i] = borderAbove;
        }
      }
    }

    // left[0..3]
    if (bc > 0) {
      for (var r = 0; r < 4; r++) {
        left4[r] = dstY[blockOff + r * dstYStride - 1];
      }
    } else {
      if (leftAvail) {
        for (var r = 0; r < 4; r++) {
          left4[r] = dstY[blockOff + r * dstYStride - 1];
        }
      } else {
        for (var r = 0; r < 4; r++) {
          left4[r] = borderLeft;
        }
      }
    }

    // topLeft
    int topLeft;
    if (br > 0 && bc > 0) {
      topLeft = dstY[blockOff - dstYStride - 1];
    } else if (br == 0 && bc > 0) {
      if (upAvail) {
        topLeft = dstY[dstYOff - dstYStride + bc * 4 - 1];
      } else {
        topLeft = borderAbove;
      }
    } else if (br > 0 && bc == 0) {
      if (leftAvail) {
        topLeft = dstY[blockOff - dstYStride - 1];
      } else {
        topLeft = borderLeft;
      }
    } else {
      if (upAvail && leftAvail) {
        topLeft = dstY[dstYOff - dstYStride - 1];
      } else if (upAvail) {
        topLeft = borderLeft;
      } else if (leftAvail) {
        topLeft = borderAbove;
      } else {
        topLeft = borderCorner;
      }
    }

    // Predict into pred4 (4x4, stride 4).
    predict4x4(bModes[b], pred4, 0, 4, topLeft, above8, 0, left4, 0);

    // residual = src - pred
    final srcBase = srcYOff + br * 4 * srcYStride + bc * 4;
    for (var r = 0; r < 4; r++) {
      for (var c = 0; c < 4; c++) {
        residual[r * 4 + c] =
            srcY[srcBase + r * srcYStride + c] - pred4[r * 4 + c];
      }
    }

    // FDCT 4x4 in-place into qcoeff[b*16..].
    shortFdct4x4(residual, 0, qcoeff, b * 16, 8);

    // Quantize.
    final eob = useRegularQuant
        ? quantizeBlockRegular(
            coeff: qcoeff,
            coeffOff: b * 16,
            qcoeff: qcoeff,
            qcoeffOff: b * 16,
            dqcoeff: dqcoeff,
            dqcoeffOff: b * 16,
            tables: qTables.y1,
          )
        : quantizeBlockFast(
            coeff: qcoeff,
            coeffOff: b * 16,
            qcoeff: qcoeff,
            qcoeffOff: b * 16,
            dqcoeff: dqcoeff,
            dqcoeffOff: b * 16,
            tables: qTables.y1,
          );
    eobs[b] = eob;

    // Reconstruct this 4x4: idct-add residual onto predictor and write to
    // dstY so subsequent blocks see the reconstructed neighbours.
    if (eob > 1) {
      idct4x4Add(dqcoeff, b * 16, pred4, 0, 4, dstY, blockOff, dstYStride);
    } else if (dqcoeff[b * 16] != 0) {
      dcOnlyIdct4x4Add(
          dqcoeff[b * 16], pred4, 0, 4, dstY, blockOff, dstYStride);
    } else {
      for (var r = 0; r < 4; r++) {
        for (var c = 0; c < 4; c++) {
          dstY[blockOff + r * dstYStride + c] = pred4[r * 4 + c];
        }
      }
    }
  }

  // --- UV: identical to the 16x16 path's UV section (8x8 predict + per-4x4
  //   fdct/quant/idct-add). UV is independent of the luma mode.
  final predU = Uint8List(64);
  final predV = Uint8List(64);
  predict8x8(uvMode, predU, 0, 8, aboveU, aboveUOff, leftU, leftUOff, topLeftU,
      upAvail, leftAvail);
  predict8x8(uvMode, predV, 0, 8, aboveV, aboveVOff, leftV, leftVOff, topLeftV,
      upAvail, leftAvail);

  for (var plane = 0; plane < 2; plane++) {
    final pred = (plane == 0) ? predU : predV;
    final src = (plane == 0) ? srcU : srcV;
    final srcOff = (plane == 0) ? srcUOff : srcVOff;
    final srcStride = (plane == 0) ? srcUStride : srcVStride;
    final dst = (plane == 0) ? dstU : dstV;
    final dstOff = (plane == 0) ? dstUOff : dstVOff;
    final blockBase = 16 + plane * 4;

    for (var by = 0; by < 2; by++) {
      for (var bx = 0; bx < 2; bx++) {
        final blockIdx = blockBase + by * 2 + bx;
        for (var r = 0; r < 4; r++) {
          for (var c = 0; c < 4; c++) {
            residual[r * 4 + c] =
                src[srcOff + (by * 4 + r) * srcStride + (bx * 4 + c)] -
                    pred[(by * 4 + r) * 8 + (bx * 4 + c)];
          }
        }
        shortFdct4x4(residual, 0, qcoeff, blockIdx * 16, 8);
        final eob = useRegularQuant
            ? quantizeBlockRegular(
                coeff: qcoeff,
                coeffOff: blockIdx * 16,
                qcoeff: qcoeff,
                qcoeffOff: blockIdx * 16,
                dqcoeff: dqcoeff,
                dqcoeffOff: blockIdx * 16,
                tables: qTables.uv,
              )
            : quantizeBlockFast(
                coeff: qcoeff,
                coeffOff: blockIdx * 16,
                qcoeff: qcoeff,
                qcoeffOff: blockIdx * 16,
                dqcoeff: dqcoeff,
                dqcoeffOff: blockIdx * 16,
                tables: qTables.uv,
              );
        eobs[blockIdx] = eob;
        final predOff = (by * 4) * 8 + (bx * 4);
        final outOff = dstOff + (by * 4) * dstUvStride + (bx * 4);
        if (eob > 1) {
          idct4x4Add(dqcoeff, blockIdx * 16, pred, predOff, 8, dst, outOff,
              dstUvStride);
        } else if (dqcoeff[blockIdx * 16] != 0) {
          dcOnlyIdct4x4Add(dqcoeff[blockIdx * 16], pred, predOff, 8, dst,
              outOff, dstUvStride);
        } else {
          for (var r = 0; r < 4; r++) {
            for (var c = 0; c < 4; c++) {
              dst[outOff + r * dstUvStride + c] = pred[predOff + r * 8 + c];
            }
          }
        }
      }
    }
  }

  return EncodedMb(
    qcoeff: qcoeff,
    dqcoeff: dqcoeff,
    eobs: eobs,
    hasY2: false,
  );
}

/// Packed-output variant of [inverseWalsh4x4] that writes the 16 DC values
/// contiguously starting at `outOff` (instead of scattering them at stride
/// 16). Used here so we can re-distribute them ourselves after.
void _inverseWalsh4x4Packed(
  Int16List input,
  int inputOff,
  Int16List out,
  int outOff,
) {
  // 16 contiguous slots; we run the scalar form of vp8_short_inv_walsh4x4
  // directly here to avoid touching the scatter destination.
  final tmp = Int32List(16);
  // Pass 1: columns.
  for (var i = 0; i < 4; i++) {
    final a1 = input[inputOff + i + 0] + input[inputOff + i + 12];
    final b1 = input[inputOff + i + 4] + input[inputOff + i + 8];
    final c1 = input[inputOff + i + 4] - input[inputOff + i + 8];
    final d1 = input[inputOff + i + 0] - input[inputOff + i + 12];
    tmp[i + 0] = a1 + b1;
    tmp[i + 4] = c1 + d1;
    tmp[i + 8] = a1 - b1;
    tmp[i + 12] = d1 - c1;
  }
  // Pass 2: rows.
  for (var i = 0; i < 4; i++) {
    final row = i * 4;
    final a1 = tmp[row + 0] + tmp[row + 3];
    final b1 = tmp[row + 1] + tmp[row + 2];
    final c1 = tmp[row + 1] - tmp[row + 2];
    final d1 = tmp[row + 0] - tmp[row + 3];
    final a2 = a1 + b1;
    final b2 = c1 + d1;
    final c2 = a1 - b1;
    final d2 = d1 - c1;
    out[outOff + row + 0] = (a2 + 3) >> 3;
    out[outOff + row + 1] = (b2 + 3) >> 3;
    out[outOff + row + 2] = (c2 + 3) >> 3;
    out[outOff + row + 3] = (d2 + 3) >> 3;
  }
}
