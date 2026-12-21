part of '../encoder.dart';

// Macroblock coding: ports of vp8/encoder/{encodemb, encodeintra, dct}.c and
// the reconstruction helpers of vp8/common/{reconinter, reconintra,
// reconintra4x4, idct_blk, invtrans}.c the encoder uses.

final Uint8List _leftCol = Uint8List(16);
final Uint8List _above4 = Uint8List(8);

extension _EncodeMb on _Enc {
  /// Offset of 4x4 block [b] in the Y (b < 16) plane of a buffer with stride
  /// [stride] (BLOCKD::offset).
  static int yBlockOffset(int b, int stride) =>
      (b >> 2) * 4 * stride + (b & 3) * 4;

  // ---- prediction -----------------------------------------------------

  /// vp8_build_intra_predictors_mby_s into [dst].
  void buildIntraPredictorsMby(Uint8List dst, int dO, int ds) {
    final b = dstBuf, s = dstYStride, y = dstYOff;
    for (var i = 0; i < 16; ++i) {
      _leftCol[i] = b[y - 1 + i * s];
    }
    predict16x16(miMode[miIdx], dst, dO, ds, b, y - s, _leftCol, 0,
        b[y - s - 1], upAvailable, leftAvailable);
  }

  /// vp8_build_intra_predictors_mbuv_s into the reconstruction.
  void buildIntraPredictorsMbuv() {
    final b = dstBuf, s = dstUvStride;
    final mode = miUvMode[miIdx];
    for (final o in [dstUOff, dstVOff]) {
      for (var i = 0; i < 8; ++i) {
        _leftCol[i] = b[o - 1 + i * s];
      }
      predict8x8(mode, b, o, s, b, o - s, _leftCol, 0, b[o - s - 1],
          upAvailable, leftAvailable);
    }
  }

  /// vp8_intra4x4_predict for block [ib] of the reconstruction into
  /// [predictor].
  void intra4x4Predict(int ib, int mode) {
    final s = dstYStride;
    final dst = dstYOff + yBlockOffset(ib, s);
    final b = dstBuf;
    for (var i = 0; i < 8; ++i) {
      _above4[i] = b[dst - s + i];
    }
    for (var i = 0; i < 4; ++i) {
      _leftCol[i] = b[dst - 1 + i * s];
    }
    predict4x4(mode, predictor, yBlockOffset(ib, 16), 16, b[dst - s - 1],
        _above4, 0, _leftCol, 0);
  }

  /// intra_prediction_down_copy.
  void intraPredictionDownCopy() {
    final b = dstBuf, s = dstYStride;
    final src = dstYOff - s + 16;
    for (var r = 4; r <= 12; r += 4) {
      final d = dstYOff - s + 16 + r * s;
      for (var i = 0; i < 4; ++i) {
        b[d + i] = b[src + i];
      }
    }
  }

  /// vp8_build_inter16x16_predictors_mb into the dst buffer.
  void buildInter16x16Predictors() {
    var mvRow = miMvRow[miIdx], mvCol = miMvCol[miIdx];
    final ps = preStride;
    var ptr = preYOff + (mvRow >> 3) * ps + (mvCol >> 3);
    if (((mvRow | mvCol) & 7) != 0) {
      _subpixPredict(ptr, ps, mvCol & 7, mvRow & 7, dstYOff, dstYStride, 16);
    } else {
      copyBlock(preBd, ptr, ps, dstBd, dstYOff, dstYStride, 16, 16);
    }
    mvRow += 1 | (mvRow >> 31);
    mvCol += 1 | (mvCol >> 31);
    mvRow = (mvRow ~/ 2) & fullpixelMask;
    mvCol = (mvCol ~/ 2) & fullpixelMask;
    if (2 * mvCol < mbToLeftEdge - (19 << 3) ||
        2 * mvCol > mbToRightEdge + (18 << 3) ||
        2 * mvRow < mbToTopEdge - (19 << 3) ||
        2 * mvRow > mbToBottomEdge + (18 << 3)) {
      return;
    }
    final uvs = ps >> 1, ds = dstUvStride;
    final offset = (mvRow >> 3) * uvs + (mvCol >> 3);
    if (((mvRow | mvCol) & 7) != 0) {
      _subpixPredict(
          preUOff + offset, uvs, mvCol & 7, mvRow & 7, dstUOff, ds, 8);
      _subpixPredict(
          preVOff + offset, uvs, mvCol & 7, mvRow & 7, dstVOff, ds, 8);
    } else {
      copyBlock(preBd, preUOff + offset, uvs, dstBd, dstUOff, ds, 8, 8);
      copyBlock(preBd, preVOff + offset, uvs, dstBd, dstVOff, ds, 8, 8);
    }
  }

  /// Sub-pixel prediction of an [n]x[n] block from the pre buffer into the
  /// dst buffer.
  void _subpixPredict(int so, int ss, int xo, int yo, int dO, int ds, int n) {
    if (useBilinearMcFilter != 0) {
      if (n == 16) {
        bilinearPredict16x16(preBuf, so, ss, xo, yo, dstBuf, dO, ds);
      } else {
        bilinearPredict8x8(preBuf, so, ss, xo, yo, dstBuf, dO, ds);
      }
    } else {
      sixtapPredict(preBd, so, ss, xo, yo, dstBd, dO, ds, n, n);
    }
  }
  // ---- transform / quantize -------------------------------------------

  void _buildDcBlock() {
    for (var i = 0; i < 16; ++i) {
      srcDiff[384 + i] = coeff[i * 16];
    }
  }

  void transformIntraMby() {
    for (var i = 0; i < 16; i += 2) {
      shortFdct8x4(srcDiff, (i >> 2) * 64 + (i & 3) * 4, coeff, i * 16, 32);
    }
    _buildDcBlock();
    shortWalsh4x4(srcDiff, 384, coeff, 384, 8);
  }

  void transformMbuv() {
    for (var i = 16; i < 24; i += 2) {
      shortFdct8x4(srcDiff, _uvDiffOffset(i), coeff, i * 16, 16);
    }
  }

  static int _uvDiffOffset(int b) {
    final k = b < 20 ? b - 16 : b - 20;
    return (b < 20 ? 256 : 320) + (k >> 1) * 32 + (k & 1) * 4;
  }

  void _transformMb() {
    for (var i = 0; i < 16; i += 2) {
      shortFdct8x4(srcDiff, (i >> 2) * 64 + (i & 3) * 4, coeff, i * 16, 32);
    }
    final split = miMode[miIdx] == _splitMv;
    if (!split) _buildDcBlock();
    transformMbuv();
    if (!split) shortWalsh4x4(srcDiff, 384, coeff, 384, 8);
  }

  void _subtractMbuv(Uint8List pred, int pu, int pv, int ps) {
    subtractBlock(
        8, 8, srcDiff, 256, 8, srcBuf, srcUOff, srcUvStride, pred, pu, ps);
    subtractBlock(
        8, 8, srcDiff, 320, 8, srcBuf, srcVOff, srcUvStride, pred, pv, ps);
  }

  /// vp8_encode_intra16x16mby.
  void encodeIntra16x16mby() {
    buildIntraPredictorsMby(dstBuf, dstYOff, dstYStride);
    subtractBlock(
        16, 16, srcDiff, 0, 16, thismb, 0, 16, dstBuf, dstYOff, dstYStride);
    transformIntraMby();
    quantizeMby();
  }

  /// vp8_encode_intra16x16mbuv.
  void encodeIntra16x16mbuv() {
    buildIntraPredictorsMbuv();
    _subtractMbuv(dstBuf, dstUOff, dstVOff, dstUvStride);
    transformMbuv();
    quantizeMbuv();
  }

  /// vp8_encode_intra4x4block (prediction mode in [miBmi]).
  void encodeIntra4x4block(int ib, int mode) {
    final ds = dstYStride;
    final dst = dstYOff + yBlockOffset(ib, ds);
    intra4x4Predict(ib, mode);
    final po = yBlockOffset(ib, 16);
    subtractBlock(4, 4, srcDiff, po, 16, thismb, po, 16, predictor, po, 16);
    shortFdct4x4(srcDiff, po, coeff, ib * 16, 32);
    quantizeB(ib);
    if (eobs[ib] > 1) {
      idct4x4Add(dqcoeff, ib * 16, predictor, po, 16, dstBuf, dst, ds);
    } else {
      dcOnlyIdct4x4Add(dqcoeff[ib * 16], predictor, po, 16, dstBuf, dst, ds);
    }
  }

  /// vp8_encode_intra4x4mby.
  void encodeIntra4x4mby() {
    intraPredictionDownCopy();
    final bmi = miIdx * 16;
    for (var i = 0; i < 16; ++i) {
      encodeIntra4x4block(i, miBmi[bmi + i]);
    }
  }

  /// vp8_encode_inter16x16.
  void encodeInter16x16() {
    buildInter16x16Predictors();
    subtractBlock(
        16, 16, srcDiff, 0, 16, thismb, 0, 16, dstBuf, dstYOff, dstYStride);
    _subtractMbuv(dstBuf, dstUOff, dstVOff, dstUvStride);
    _transformMb();
    final mode = miMode[miIdx];
    final has2nd = mode != _bPred && mode != _splitMv;
    for (var i = 0; i < 24; ++i) {
      quantizeB(i);
    }
    if (has2nd) quantizeB(24);
  }

  // ---- reconstruction -------------------------------------------------

  void _dequantIdctAddBlock(int q, Int16List dq, int dst, int stride) {
    final qc = qcoeff;
    for (var i = 0; i < 16; ++i) {
      qc[q + i] = dq[i] * qc[q + i];
    }
    idct4x4Add(qc, q, dstBuf, dst, stride, dstBuf, dst, stride);
    for (var i = 0; i < 16; ++i) {
      qc[q + i] = 0;
    }
  }

  void _dcOnlyAdd(int q, Int16List dq, int dst, int stride) {
    final qc = qcoeff;
    dcOnlyIdct4x4Add(
        (qc[q] * dq[0]).toSigned(16), dstBuf, dst, stride, dstBuf, dst, stride);
    qc[q] = 0;
    qc[q + 1] = 0;
  }

  /// vp8_inverse_transform_mby.
  void inverseTransformMby() {
    var dqc = dequantY1;
    if (miMode[miIdx] != _splitMv) {
      if (eobs[24] > 1) {
        inverseWalsh4x4(dqcoeff, 384, qcoeff, 0);
      } else {
        inverseWalsh4x4Dc(dqcoeff[384], qcoeff, 0);
      }
      for (var js = 0; js < 16; ++js) {
        if (eobs[js] == 0 && qcoeff[js * 16] != 0) eobs[js]++;
      }
      dqc = dequantY1Dc;
    }
    final s = dstYStride;
    for (var b = 0; b < 16; ++b) {
      final dst = dstYOff + yBlockOffset(b, s);
      if (eobs[b] > 1) {
        _dequantIdctAddBlock(b * 16, dqc, dst, s);
      } else {
        _dcOnlyAdd(b * 16, dqc, dst, s);
      }
    }
  }

  /// vp8_dequant_idct_add_uv_block.
  void dequantIdctAddUvBlock() {
    final s = dstUvStride;
    for (var b = 16; b < 24; ++b) {
      final k = b < 20 ? b - 16 : b - 20;
      final dst = (b < 20 ? dstUOff : dstVOff) + (k >> 1) * 4 * s + (k & 1) * 4;
      if (eobs[b] > 1) {
        _dequantIdctAddBlock(b * 16, dequantUv, dst, s);
      } else {
        _dcOnlyAdd(b * 16, dequantUv, dst, s);
      }
    }
  }
}
