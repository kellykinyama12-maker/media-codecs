// Per-macroblock inter encode pipeline (non-SPLITMV 16x16 reference modes).
//
// Mirrors `encodeIntraMb16x16` but uses motion-compensated prediction from
// a bordered [RefFrame] instead of intra prediction. The transform / Y2 /
// quantizer / reconstruct stages are identical.
//
// Reference: `vp8/encoder/encodeframe.c::encode_mb_row` +
// `vp8_encode_inter16x16` in libvpx. We collapse them into a single call
// per MB. SPLITMV is not implemented; all 16 luma sub-MVs are `mv` and the
// chroma MV is derived by the canonical (sum±4)/8 rule.

import 'dart:typed_data';

import '../idct.dart';
import '../mv.dart';
import '../recon.dart';
import '../ref_frame.dart';
import 'encode_mb.dart' show EncodedMb;
import 'fdct.dart';
import 'fquant.dart';

/// Encode a single non-SPLITMV inter macroblock against [ref].
///
///  * [mv] is in 1/8-pel luma units.
///  * Y reconstruction is written into `dstY[dstYOff..]` at `dstYStride`.
///  * U/V reconstruction is written into `dstU`/`dstV` at `dstUvStride`.
///  * `mbCol`/`mbRow` give this MB's coordinates in the destination frame;
///    they are needed for the reference-plane border clamp inside
///    [interPredictY16x16] / [interPredictUv8x8].
///  * `useBilinear` selects between 6-tap (false) and bilinear (true)
///    subpel filters — match what the bitstream version flag implies.
///  * `useFullPixel` enables version=3 chroma-MV `& ~7` masking.
EncodedMb encodeInterMb16x16({
  required Mv mv,
  required RefFrame ref,
  required Uint8List srcY,
  required int srcYOff,
  required int srcYStride,
  required Uint8List srcU,
  required int srcUOff,
  required int srcUStride,
  required Uint8List srcV,
  required int srcVOff,
  required int srcVStride,
  required Uint8List dstY,
  required int dstYOff,
  required int dstYStride,
  required Uint8List dstU,
  required int dstUOff,
  required Uint8List dstV,
  required int dstVOff,
  required int dstUvStride,
  required int mbCol,
  required int mbRow,
  required QuantizerTables qTables,
  bool useBilinear = false,
  bool useFullPixel = false,
  bool useRegularQuant = false,
}) {
  final qcoeff = Int16List(25 * 16);
  final dqcoeff = Int16List(25 * 16);
  final eobs = Uint8List(25);

  // --- 1. Predict Y (16x16) into a packed predictor buffer. ---
  final predY = _predY;
  interPredictY16x16(
    ref: ref,
    mv: mv,
    yPlane: predY,
    yMbOff: 0,
    yStride: 16,
    mbCol: mbCol,
    mbRow: mbRow,
    useBilinear: useBilinear,
  );

  // --- 2. fdct each Y 4x4 block; coeffs into qcoeff[i*16..]. ---
  // The residual is formed once for the whole MB; the fdct reads each 4x4
  // block from it with a 16-sample (32-byte) pitch.
  final residual = _residual;
  for (var r = 0; r < 16; r++) {
    final sRow = srcYOff + r * srcYStride;
    final o = r * 16;
    for (var c = 0; c < 16; c++) {
      residual[o + c] = srcY[sRow + c] - predY[o + c];
    }
  }
  for (var b = 0; b < 16; b++) {
    shortFdct4x4(residual, (b >> 2) * 64 + (b & 3) * 4, qcoeff, b * 16, 32);
  }

  // --- 3. Build Y2 input from 16 Y DCs; walsh into Y2 slot. ---
  final y2In = _y2In;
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

  // --- 5. Quantize Y AC for each block, then zero the DC slot. ---
  for (var b = 0; b < 16; b++) {
    final _ = useRegularQuant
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
  }

  // --- 6. Distribute walsh-reconstructed DCs into each Y block dqcoeff[0].
  if (eobY2 > 1) {
    final walshOut = _walshOut;
    _inverseWalsh4x4Packed(dqcoeff, 24 * 16, walshOut, 0);
    for (var i = 0; i < 16; i++) {
      dqcoeff[i * 16] = walshOut[i];
    }
  } else {
    final v = (dqcoeff[24 * 16] + 3) >> 3;
    for (var i = 0; i < 16; i++) {
      dqcoeff[i * 16] = v;
    }
  }

  // --- 7. Reconstruct Y: copy predictor, then idct-add residual. ---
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
          for (var r = 0; r < 4; r++) {
            for (var c = 0; c < 4; c++) {
              dstY[dstOff + r * dstYStride + c] = predY[predOff + r * 16 + c];
            }
          }
        }
      }
    }
  }

  // --- 8. Chroma MV derivation (4 identical luma sub-MVs). ---
  int chromaMvRow = chromaMvFromLumaSum(4 * mv.row);
  int chromaMvCol = chromaMvFromLumaSum(4 * mv.col);
  if (useFullPixel) {
    chromaMvRow &= ~7;
    chromaMvCol &= ~7;
  }

  // --- 9. Predict UV (8x8 each) into packed predictor buffers. ---
  final predU = _predU;
  final predV = _predV;
  interPredictUv8x8(
    refPlane: ref.u,
    refOrigin: ref.uvOrigin,
    refStride: ref.uvStride,
    chromaMvRow: chromaMvRow,
    chromaMvCol: chromaMvCol,
    dstPlane: predU,
    dstOff: 0,
    dstStride: 8,
    mbCol: mbCol,
    mbRow: mbRow,
    useBilinear: useBilinear,
  );
  interPredictUv8x8(
    refPlane: ref.v,
    refOrigin: ref.uvOrigin,
    refStride: ref.uvStride,
    chromaMvRow: chromaMvRow,
    chromaMvCol: chromaMvCol,
    dstPlane: predV,
    dstOff: 0,
    dstStride: 8,
    mbCol: mbCol,
    mbRow: mbRow,
    useBilinear: useBilinear,
  );

  // --- 10. fdct + quantize UV blocks; reconstruct. ---
  for (var plane = 0; plane < 2; plane++) {
    final pred = (plane == 0) ? predU : predV;
    final src = (plane == 0) ? srcU : srcV;
    final srcOff = (plane == 0) ? srcUOff : srcVOff;
    final srcStride = (plane == 0) ? srcUStride : srcVStride;
    final dst = (plane == 0) ? dstU : dstV;
    final dstOff = (plane == 0) ? dstUOff : dstVOff;
    final blockBase = 16 + plane * 4;

    for (var r = 0; r < 8; r++) {
      final sRow = srcOff + r * srcStride;
      final o = r * 8;
      for (var c = 0; c < 8; c++) {
        residual[o + c] = src[sRow + c] - pred[o + c];
      }
    }
    for (var by = 0; by < 2; by++) {
      for (var bx = 0; bx < 2; bx++) {
        final blockIdx = blockBase + by * 2 + bx;
        shortFdct4x4(residual, by * 32 + bx * 4, qcoeff, blockIdx * 16, 16);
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
    hasY2: true,
  );
}

/// Packed-output variant of `inverseWalsh4x4` (same body as
/// `_inverseWalsh4x4Packed` in `encode_mb.dart`; duplicated here to keep
/// the inter and intra encode pipelines independent).
void _inverseWalsh4x4Packed(
    Int16List input, int inputOff, Int16List out, int outOff) {
  final tmp = _walshTmp;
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

// Per-call scratch (the encoder is single-threaded and not reentrant here).
final Uint8List _predY = Uint8List(256);
final Uint8List _predU = Uint8List(64);
final Uint8List _predV = Uint8List(64);
final Int16List _residual = Int16List(256);
final Int16List _y2In = Int16List(16);
final Int16List _walshOut = Int16List(16);
final Int32List _walshTmp = Int32List(16);
