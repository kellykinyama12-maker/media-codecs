part of '../encoder.dart';

// Frame / macroblock-row coding: ports of vp8/encoder/encodeframe.c
// (single-threaded path), vp8/common/{setupintrarecon, extend}.c,
// vpx_scale's border extension and vp8/encoder/segmentation.c.

extension _EncodeFrame on _Enc {
  // ---- frame buffer helpers -------------------------------------------------

  /// vp8_setup_intra_recon.
  void _setupIntraRecon(_Yv12 f) {
    final b = f.buf;
    b.fillRange(
        f.yOff - 1 - f.yStride, f.yOff - 1 - f.yStride + f.yWidth + 5, 127);
    for (var i = 0; i < f.yHeight; ++i) {
      b[f.yOff + f.yStride * i - 1] = 129;
    }
    for (final o in [f.uOff, f.vOff]) {
      b.fillRange(o - 1 - f.uvStride, o - 1 - f.uvStride + f.uvWidth + 5, 127);
      for (var i = 0; i < f.uvHeight; ++i) {
        b[o + f.uvStride * i - 1] = 129;
      }
    }
  }

  /// vp8_extend_mb_row: extends the last MB of a row to the right for the
  /// next row's intra prediction.
  void _extendMbRow(_Yv12 f, int y, int u, int v) {
    final b = f.buf;
    for (var k = 0; k < 2; k++) {
      final yp = y + f.yStride * (14 + k);
      final up = u + f.uvStride * (6 + k);
      final vp = v + f.uvStride * (6 + k);
      for (var i = 0; i < 4; ++i) {
        b[yp + i] = b[yp - 1];
        b[up + i] = b[up - 1];
        b[vp + i] = b[vp - 1];
      }
    }
  }

  static void _extendPlane(Uint8List b, int src, int stride, int width,
      int height, int et, int el, int eb, int er) {
    for (var i = 0; i < height; ++i) {
      final row = src + i * stride;
      b.fillRange(row - el, row, b[row]);
      b.fillRange(row + width, row + width + er, b[row + width - 1]);
    }
    final linesize = el + er + width;
    final top = src - el;
    final bot = src + stride * (height - 1) - el;
    for (var i = 0; i < et; ++i) {
      final d = src + stride * (-et + i) - el;
      b.setRange(d, d + linesize, b, top);
    }
    for (var i = 0; i < eb; ++i) {
      final d = src + stride * (height + i) - el;
      b.setRange(d, d + linesize, b, bot);
    }
  }

  /// vp8_yv12_extend_frame_borders (crop size == aligned size here).
  void extendFrameBorders(_Yv12 f) {
    final ub = f.border ~/ 2;
    _extendPlane(f.buf, f.yOff, f.yStride, f.yWidth, f.yHeight, f.border,
        f.border, f.border, f.border);
    _extendPlane(
        f.buf, f.uOff, f.uvStride, f.uvWidth, f.uvHeight, ub, ub, ub, ub);
    _extendPlane(
        f.buf, f.vOff, f.uvStride, f.uvWidth, f.uvHeight, ub, ub, ub, ub);
  }

  /// vp8_copy_and_extend_frame of an I420 image into [source].
  void copyAndExtendSource(
      Uint8List y, Uint8List u, Uint8List v, int ys, int uvs, int w, int h) {
    final d = source;
    final cw = (w + 1) >> 1, ch = (h + 1) >> 1;
    void plane(Uint8List s, int ss, int dOff, int dStride, int pw, int ph,
        int border, int aw, int ah) {
      final b = d.buf;
      for (var r = 0; r < ph; r++) {
        b.setRange(dOff + r * dStride, dOff + r * dStride + pw, s, r * ss);
      }
      _extendPlane(b, dOff, dStride, pw, ph, border, border, border + ah - ph,
          border + aw - pw);
    }

    plane(y, ys, d.yOff, d.yStride, w, h, d.border, d.yWidth, d.yHeight);
    plane(u, uvs, d.uOff, d.uvStride, cw, ch, d.border >> 1, d.uvWidth,
        d.uvHeight);
    plane(v, uvs, d.vOff, d.uvStride, cw, ch, d.border >> 1, d.uvWidth,
        d.uvHeight);
  }

  // ---- encodeframe.c ---------------------------------------------------------

  void _sumIntraStats() {
    ymodeCount[miMode[miIdx]]++;
    uvModeCount[miUvMode[miIdx]]++;
  }

  /// vp8cx_encode_intra_macroblock; returns the rate.
  int _encodeIntraMacroblock() {
    final rate = pickIntraMode();
    if (miMode[miIdx] == _bPred) {
      encodeIntra4x4mby();
    } else {
      encodeIntra16x16mby();
    }
    encodeIntra16x16mbuv();
    _sumIntraStats();
    tokenizeMb();
    if (miMode[miIdx] != _bPred) inverseTransformMby();
    dequantIdctAddUvBlock();
    return rate;
  }

  /// vp8cx_encode_inter_macroblock; returns the rate.
  int _encodeInterMacroblock(
      int reconYoffset, int reconUvoffset, int mbRow, int mbCol) {
    final mi = miIdx;
    skip = 0;
    if (segmentationEnabled != 0) {
      encodeBreakout = segmentEncodeBreakout[miSegmentId[mi]];
    } else {
      encodeBreakout = oxcf.encodeBreakout;
    }
    pickInterMode(reconYoffset, reconUvoffset, mbRow, mbCol);
    final rate = pickRate;
    predictionError += pickDistortion;
    intraError += pickIntra;

    if (segmentationEnabled != 0) {
      if (currentLayer == 0 && cyclicRefreshModeEnabled != 0) {
        if (miSegmentId[mi] == 1 &&
            (miRefFrame[mi] != _lastFrame || miMode[mi] != _zeroMv)) {
          miSegmentId[mi] = 0;
          mbInitQuantizer(true);
        }
      }
    }
    zbinModeBoost = 0;
    if (zbinModeBoostEnabled != 0) {
      if (miRefFrame[mi] != _intraFrame) {
        if (miMode[mi] == _zeroMv) {
          if (miRefFrame[mi] != _lastFrame && oxcf.numberOfLayers == 1) {
            zbinModeBoost = _gfZeromvZbinBoost;
          } else {
            zbinModeBoost = _lfZeromvZbinBoost;
          }
        } else if (miMode[mi] == _splitMv) {
          zbinModeBoost = 0;
        } else {
          zbinModeBoost = _mvZbinBoost;
        }
      }
    }
    if (sf.improvedQuant != 0) updateZbinExtra();

    countMbRefFrameUsage[miRefFrame[mi]]++;

    if (miRefFrame[mi] == _intraFrame) {
      encodeIntra16x16mbuv();
      if (miMode[mi] == _bPred) {
        encodeIntra4x4mby();
      } else {
        encodeIntra16x16mby();
      }
      _sumIntraStats();
    } else {
      final fb = yv12Fb[refFbIdx(miRefFrame[mi])];
      preBuf = fb.buf;
      preBd = fb.bd;
      preYOff = fb.yOff + reconYoffset;
      preUOff = fb.uOff + reconUvoffset;
      preVOff = fb.vOff + reconUvoffset;
      if (skip == 0) {
        encodeInter16x16();
      } else {
        buildInter16x16Predictors();
      }
    }

    if (skip == 0) {
      tokenizeMb();
      if (miMode[mi] != _bPred) inverseTransformMby();
      dequantIdctAddUvBlock();
    } else {
      miMbSkipCoeff[mi] = 1;
      if (mbNoCoeffSkip != 0) {
        skipTrueCount++;
        fixContexts();
      } else {
        stuffMb();
      }
    }
    return rate;
  }

  /// encode_mb_row.
  int _encodeMbRow(int mbRow, Int32List segmentCounts, int totalrate) {
    final dst = yv12Fb[newFbIdx];
    final ys = dst.yStride, uvs = dst.uvStride;
    var reconYoffset = mbRow * ys * 16;
    var reconUvoffset = mbRow * uvs * 8;
    final mapIndex = mbRow * mbCols;
    upAvailable = mbRow != 0;
    tplistStart[mbRow] = tokCount;
    mbToTopEdge = -((mbRow * 16) << 3);
    mbToBottomEdge = ((mbRows - 1 - mbRow) * 16) << 3;
    mvRowMin = -((mbRow * 16) + (_border - 16));
    mvRowMax = ((mbRows - 1 - mbRow) * 16) + (_border - 16);
    final src = source;
    for (var mbCol = 0; mbCol < mbCols; ++mbCol) {
      miIdx = (mbRow + 1) * miStride + mbCol + 1;
      aboveContextBase = mbCol * 9;
      mbToLeftEdge = -((mbCol * 16) << 3);
      mbToRightEdge = ((mbCols - 1 - mbCol) * 16) << 3;
      mvColMin = -((mbCol * 16) + (_border - 16));
      mvColMax = ((mbCols - 1 - mbCol) * 16) + (_border - 16);
      dstYOff = dst.yOff + reconYoffset;
      dstUOff = dst.uOff + reconUvoffset;
      dstVOff = dst.vOff + reconUvoffset;
      leftAvailable = mbCol != 0;
      rddiv = rddivFrame;
      rdmult = rdmultFrame;
      srcYOff = src.yOff + mbRow * 16 * src.yStride + mbCol * 16;
      srcUOff = src.uOff + mbRow * 8 * src.uvStride + mbCol * 8;
      srcVOff = src.vOff + mbRow * 8 * src.uvStride + mbCol * 8;
      copyBlock(src.bd, srcYOff, srcYStride, thismbBd, 0, 16, 16, 16);
      if (segmentationEnabled != 0) {
        final s = segmentationMap[mapIndex + mbCol];
        miSegmentId[miIdx] = s <= 3 ? s : 0;
        mbInitQuantizer(true);
      } else {
        miSegmentId[miIdx] = 0;
      }
      int rate;
      if (frameType == _keyFrame) {
        rate = _encodeIntraMacroblock();
      } else {
        rate =
            _encodeInterMacroblock(reconYoffset, reconUvoffset, mbRow, mbCol);
        final k = mapIndex + mbCol;
        if (currentLayer == 0) {
          if (miMode[miIdx] == _zeroMv && miRefFrame[miIdx] == _lastFrame) {
            if (consecZeroLast[k] < 255) consecZeroLast[k]++;
            if (consecZeroLastMvbias[k] < 255) consecZeroLastMvbias[k]++;
          } else {
            consecZeroLast[k] = 0;
            consecZeroLastMvbias[k] = 0;
          }
          if (zeroLastDotSuppress != 0) consecZeroLastMvbias[k] = 0;
        }
        if (currentLayer == 0 &&
            cyclicRefreshModeEnabled != 0 &&
            segmentationEnabled != 0) {
          segmentationMap[k] = miSegmentId[miIdx];
          if (miSegmentId[miIdx] != 0) {
            cyclicRefreshMap[k] = -1;
          } else if (miMode[miIdx] == _zeroMv &&
              miRefFrame[miIdx] == _lastFrame) {
            if (cyclicRefreshMap[k] == 1) cyclicRefreshMap[k] = 0;
          } else {
            cyclicRefreshMap[k] = 1;
          }
        }
      }
      totalrate = (_intMax - totalrate > rate) ? totalrate + rate : _intMax;
      tplistStop[mbRow] = tokCount;
      reconYoffset += 16;
      reconUvoffset += 8;
      segmentCounts[miSegmentId[miIdx]]++;
    }
    _extendMbRow(dst, dstYOff + 16, dstUOff + 8, dstVOff + 8);
    return totalrate;
  }

  /// init_encode_frame_mb_context.
  void _initEncodeFrameMbContext() {
    actZbinAdj = 0;
    miIdx = miStride + 1;
    if (frameType == _keyFrame) {
      fc.ymodeProb.setAll(0, _ymodeProbDefault);
      fc.uvModeProb.setAll(0, _uvModeProbDefault);
      fc.subMvRefProb.setAll(0, _subMvRefProb);
    }
    final src = source;
    srcBuf = src.buf;
    srcYStride = src.yStride;
    srcUvStride = src.uvStride;
    final dst = yv12Fb[newFbIdx];
    dstBuf = dst.buf;
    dstBd = dst.bd;
    dstYStride = dst.yStride;
    dstUvStride = dst.uvStride;
    final pre = yv12Fb[lstFbIdx];
    preBuf = pre.buf;
    preBd = pre.bd;
    preStride = pre.yStride;
    preUvStride = pre.uvStride;
    _setupIntraRecon(dst);
    miMode[miIdx] = _dcPred;
    miUvMode[miIdx] = _dcPred;
    aboveContext.fillRange(0, aboveContext.length, 0);
    if (refFrameFlags == _vp8Last) {
      _Bitstream.calcRefFrameCosts(refFrameCost, probIntraCoded, 255, 128);
    } else if (oxcf.numberOfLayers > 1 && refFrameFlags == _vp8Gold) {
      _Bitstream.calcRefFrameCosts(refFrameCost, probIntraCoded, 1, 255);
    } else if (oxcf.numberOfLayers > 1 && refFrameFlags == _vp8Altr) {
      _Bitstream.calcRefFrameCosts(refFrameCost, probIntraCoded, 1, 1);
    } else {
      _Bitstream.calcRefFrameCosts(
          refFrameCost, probIntraCoded, probLastCoded, probGfCoded);
    }
    fullpixelMask = fullPixel != 0 ? ~7 : ~0;
    coefCounts.fillRange(0, coefCounts.length, 0);
    ymodeCount.fillRange(0, 5, 0);
    uvModeCount.fillRange(0, 4, 0);
    predictionError = 0;
    intraError = 0;
    countMbRefFrameUsage.fillRange(0, 4, 0);
  }

  /// vp8_encode_frame.
  void encodeFrame() {
    final segmentCounts = Int32List(4);
    var totalrate = 0;
    if (compressorSpeed == 2) {
      if (oxcf.cpuUsed < 0) {
        speed = -oxcf.cpuUsed;
      } else {
        autoSelectSpeed();
      }
    }
    skipTrueCount = 0;
    tokCount = 0;
    miIdx = miStride + 1;
    mvCount.fillRange(0, mvCount.length, 0);
    frameInitQuantizer();
    initializeRdConsts(_vp8DcQuant(baseQindex, y1dcDeltaQ));
    initializeMeConsts(baseQindex);
    _initEncodeFrameMbContext();
    for (var mbRow = 0; mbRow < mbRows; ++mbRow) {
      leftContext.fillRange(0, 9, 0);
      totalrate = _encodeMbRow(mbRow, segmentCounts, totalrate);
    }
    if (segmentationEnabled != 0 && updateMbSegmentationMap != 0) {
      final p = mbSegmentTreeProbs;
      p.fillRange(0, 3, 255);
      var tot = segmentCounts[0] +
          segmentCounts[1] +
          segmentCounts[2] +
          segmentCounts[3];
      if (tot != 0) {
        p[0] = ((segmentCounts[0] + segmentCounts[1]) * 255) ~/ tot;
        tot = segmentCounts[0] + segmentCounts[1];
        if (tot > 0) p[1] = (segmentCounts[0] * 255) ~/ tot;
        tot = segmentCounts[2] + segmentCounts[3];
        if (tot > 0) p[2] = (segmentCounts[2] * 255) ~/ tot;
        for (var i = 0; i < 3; ++i) {
          if (p[i] == 0) p[i] = 1;
        }
      }
    }
    projectedFrameSize = totalrate >> 8;
    if (frameType == _keyFrame) {
      thisFramePercentIntra = 100;
    } else {
      final totModes = countMbRefFrameUsage[0] +
          countMbRefFrameUsage[1] +
          countMbRefFrameUsage[2] +
          countMbRefFrameUsage[3];
      if (totModes != 0) {
        thisFramePercentIntra = countMbRefFrameUsage[0] * 100 ~/ totModes;
      }
    }
    if (frameType != _keyFrame &&
        (oxcf.numberOfLayers > 1 ||
            (refreshAltRefFrame == 0 && refreshGoldenFrame == 0))) {
      convertRfctToProb();
    }
  }

  /// vp8_update_gf_usage_maps.
  void _updateGfUsageMaps() {
    if (frameType == _keyFrame || refreshGoldenFrame != 0) {
      gfActiveFlags.fillRange(0, mbRows * mbCols, 1);
      gfActiveCount = mbRows * mbCols;
    } else {
      var k = 0;
      for (var r = 0; r < mbRows; r++) {
        for (var c = 0; c < mbCols; c++, k++) {
          final m = (r + 1) * miStride + c + 1;
          final ref = miRefFrame[m];
          if (ref == _goldenFrame || ref == _altrefFrame) {
            if (gfActiveFlags[k] == 0) {
              gfActiveFlags[k] = 1;
              gfActiveCount++;
            }
          } else if (miMode[m] != _zeroMv && gfActiveFlags[k] != 0) {
            gfActiveFlags[k] = 0;
            gfActiveCount--;
          }
        }
      }
    }
  }
}
