part of '../encoder.dart';

/// Cyclic refresh AQ (vp9_aq_cyclicrefresh.c), noise estimation
/// (vp9_noise_estimate.c) and skin detection (vp9_skin_detection.c,
/// vpx_dsp/skin_detection.c).
extension _Aq on _Enc {
  /// candidate_refresh_aq.
  int _candidateRefreshAq(ModeInfo mi, int rate, int dist, int bsize) {
    final mvRow = mi.mv[0], mvCol = mi.mv[1];
    if (dist > cr.threshDistSb &&
        (mvRow > cr.motionThresh ||
            mvRow < -cr.motionThresh ||
            mvCol > cr.motionThresh ||
            mvCol < -cr.motionThresh ||
            !mi.isInter)) {
      return _crSegmentIdBase;
    } else if (bsize >= block16x16 &&
        rate < cr.threshRateSb &&
        mi.isInter &&
        mvRow == 0 &&
        mvCol == 0 &&
        cr.rateBoostFac > 10) {
      return _crSegmentIdBoost2;
    } else {
      return _crSegmentIdBoost1;
    }
  }

  /// compute_deltaq.
  int _computeDeltaq(int q, double rateFactor) {
    var deltaq = _computeQdeltaByRate(cm.frameType, q, rateFactor);
    if (-deltaq > cr.maxQdeltaPerc * q ~/ 100) {
      deltaq = -cr.maxQdeltaPerc * q ~/ 100;
    }
    return deltaq;
  }

  /// vp9_cyclic_refresh_estimate_bits_at_q.
  int _cyclicRefreshEstimateBitsAtQ(double correctionFactor) {
    final num8x8bl = mbs << 2;
    final weightSegment1 = cr.actualNumSeg1Blocks / num8x8bl;
    final weightSegment2 = cr.actualNumSeg2Blocks / num8x8bl;
    return ((1.0 - weightSegment1 - weightSegment2) *
                _RateCtrl.estimateBitsAtQ(
                    cm.frameType, cm.baseQindex, mbs, correctionFactor) +
            weightSegment1 *
                _RateCtrl.estimateBitsAtQ(cm.frameType,
                    cm.baseQindex + cr.qindexDelta[1], mbs, correctionFactor) +
            weightSegment2 *
                _RateCtrl.estimateBitsAtQ(cm.frameType,
                    cm.baseQindex + cr.qindexDelta[2], mbs, correctionFactor))
        .round();
  }

  /// vp9_cyclic_refresh_rc_bits_per_mb.
  int _cyclicRefreshRcBitsPerMb(int i, double correctionFactor) {
    int deltaq;
    if (speed < 8) {
      deltaq = _computeDeltaq(i, cr.rateRatioQdelta);
    } else {
      deltaq = -(cr.maxQdeltaPerc * i) ~/ 200;
    }
    return ((1.0 - cr.weightSegment) *
                _RateCtrl.bitsPerMb(cm.frameType, i, correctionFactor) +
            cr.weightSegment *
                _RateCtrl.bitsPerMb(cm.frameType, i + deltaq, correctionFactor))
        .round();
  }

  /// vp9_cyclic_refresh_update_segment.
  void _cyclicRefreshUpdateSegment(ModeInfo mi, int miRow, int miCol, int bsize,
      int rate, int dist, int skip) {
    final bw = num8x8BlocksWideLookup[bsize];
    final bh = num8x8BlocksHighLookup[bsize];
    final xmis = _imin(cm.miCols - miCol, bw);
    final ymis = _imin(cm.miRows - miRow, bh);
    final blockIndex = miRow * cm.miCols + miCol;
    var refreshThisBlock = _candidateRefreshAq(mi, rate, dist, bsize);
    var newMapValue = cr.map[blockIndex];
    if (refreshThisBlock == 0 && bsize <= block16x16 && useSkinDetection != 0) {
      final p = x.planes;
      final isSkin = _computeSkinBlock(
          p[0].src.buf,
          p[0].src.off,
          p[1].src.buf,
          p[1].src.off,
          p[2].src.buf,
          p[2].src.off,
          p[0].src.stride,
          p[1].src.stride,
          bsize,
          0,
          0);
      if (isSkin) refreshThisBlock = 1;
    }
    if (!cbr && mi.ref0 == goldenFrame) refreshThisBlock = 0;
    if (sf.useNonrdPickMode != 0 &&
        (mi.segmentId == _crSegmentIdBoost1 ||
            mi.segmentId == _crSegmentIdBoost2)) {
      mi.segmentId = refreshThisBlock;
      if (skip != 0) mi.segmentId = _crSegmentIdBase;
    }
    if (mi.segmentId == _crSegmentIdBoost1 ||
        mi.segmentId == _crSegmentIdBoost2) {
      newMapValue = -cr.timeForRefresh;
    } else if (refreshThisBlock != 0) {
      if (cr.map[blockIndex] == 1) newMapValue = 0;
    } else {
      newMapValue = 1;
    }
    for (var y = 0; y < ymis; y++) {
      for (var xx = 0; xx < xmis; xx++) {
        final mapOffset = blockIndex + y * cm.miCols + xx;
        cr.map[mapOffset] = newMapValue;
        segmentationMap[mapOffset] = mi.segmentId;
      }
    }
  }

  /// vp9_cyclic_refresh_update_sb_postencode.
  void _cyclicRefreshUpdateSbPostencode(
      ModeInfo mi, int miRow, int miCol, int bsize) {
    final bw = num8x8BlocksWideLookup[bsize];
    final bh = num8x8BlocksHighLookup[bsize];
    final xmis = _imin(cm.miCols - miCol, bw);
    final ymis = _imin(cm.miRows - miRow, bh);
    final blockIndex = miRow * cm.miCols + miCol;
    for (var y = 0; y < ymis; y++) {
      for (var xx = 0; xx < xmis; xx++) {
        final mapOffset = blockIndex + y * cm.miCols + xx;
        if ((!mi.isInter || mi.skip == 0) &&
            mi.segmentId <= _crSegmentIdBoost2) {
          cr.lastCodedQMap[mapOffset] =
              _clampI(cm.baseQindex + cr.qindexDelta[mi.segmentId], 0, _maxq);
        } else if (mi.isInter &&
            mi.skip != 0 &&
            mi.segmentId <= _crSegmentIdBoost2) {
          cr.lastCodedQMap[mapOffset] = _imin(
              _clampI(cm.baseQindex + cr.qindexDelta[mi.segmentId], 0, _maxq),
              cr.lastCodedQMap[mapOffset]);
        }
      }
    }
  }

  /// vp9_cyclic_refresh_postencode.
  void _cyclicRefreshPostencode() {
    final segMap = segmentationMap;
    var lowContentFrame = 0;
    cr.actualNumSeg1Blocks = 0;
    cr.actualNumSeg2Blocks = 0;
    for (var r = 0; r < cm.miRows; r++) {
      for (var c = 0; c < cm.miCols; c++) {
        final mi = miGrid[miBase + r * miStride + c]!;
        final mapIndex = r * cm.miCols + c;
        final s = segMap[mapIndex];
        if (s == _crSegmentIdBoost1) {
          cr.actualNumSeg1Blocks++;
        } else if (s == _crSegmentIdBoost2) {
          cr.actualNumSeg2Blocks++;
        }
        if (mi.isInter && _iabs(mi.mv[0]) < 16 && _iabs(mi.mv[1]) < 16) {
          lowContentFrame++;
        }
      }
    }
    // Not SVC, no external refresh flags, gf_cbr_boost_pct == 0.
    var forceGfRefresh = false;
    if (resizePending != 0) {
      _cyclicRefreshSetGoldenUpdate();
      rc.framesTillGfUpdateDue = rc.baselineGfInterval;
      if (rc.framesTillGfUpdateDue > rc.framesToKey) {
        rc.framesTillGfUpdateDue = rc.framesToKey;
      }
      refreshGoldenFrame = true;
      forceGfRefresh = true;
    }
    final fractionLow = lowContentFrame / (cm.miRows * cm.miCols);
    cr.lowContentAvg = (fractionLow + 3 * cr.lowContentAvg) / 4;
    if (!forceGfRefresh &&
        refreshGoldenFrame &&
        rc.framesSinceKey > rc.framesSinceGolden + 1) {
      if (fractionLow < 0.65 || cr.lowContentAvg < 0.6) {
        refreshGoldenFrame = false;
      }
      cr.lowContentAvg = fractionLow;
    }
  }

  /// vp9_cyclic_refresh_set_golden_update.
  void _cyclicRefreshSetGoldenUpdate() {
    if (cr.percentRefresh > 0) {
      rc.baselineGfInterval = _imin(4 * (100 ~/ cr.percentRefresh), 40);
    } else {
      rc.baselineGfInterval = 40;
    }
    if (!cbr) rc.baselineGfInterval = 20;
    if (rc.avgFrameLowMotion < 50 &&
        rc.framesSinceKey > 40 &&
        cr.contentMode != 0) {
      rc.baselineGfInterval = 10;
    }
  }

  /// cyclic_refresh_update_map.
  void _cyclicRefreshUpdateMap() {
    final segMap = segmentationMap;
    segMap.fillRange(0, cm.miRows * cm.miCols, _crSegmentIdBase);
    final sbCols = (cm.miCols + 7) ~/ 8;
    final sbRows = (cm.miRows + 7) ~/ 8;
    final sbsInFrame = sbCols * sbRows;
    final blockCount = cr.percentRefresh * cm.miRows * cm.miCols ~/ 100;
    var i = cr.sbIndex;
    var countSel = 0, countTot = 0;
    cr.targetNumSegBlocks = 0;
    var consecZeroMvThresh = 100;
    var qindexThresh = _getQindex(_crSegmentIdBoost1, cm.baseQindex);
    if (ne.enabled != 0 && ne.level >= _kMedium && cr.contentMode != 0) {
      consecZeroMvThresh = 60;
      qindexThresh =
          _imax(_getQindex(_crSegmentIdBoost1, cm.baseQindex), cm.baseQindex);
    }
    do {
      var sumMap = 0;
      var consecZeroMvThreshBlock = consecZeroMvThresh;
      final sbRowIndex = i ~/ sbCols;
      final sbColIndex = i - sbRowIndex * sbCols;
      final miRow = sbRowIndex * 8;
      final miCol = sbColIndex * 8;
      final blIndex = miRow * cm.miCols + miCol;
      final xmis = _imin(cm.miCols - miCol, 8);
      final ymis = _imin(cm.miRows - miRow, 8);
      if (ne.enabled != 0 && ne.level >= _kMedium && (xmis <= 2 || ymis <= 2)) {
        consecZeroMvThreshBlock = 4;
      }
      for (var y = 0; y < ymis; y++) {
        for (var xx = 0; xx < xmis; xx++) {
          final blIndex2 = blIndex + y * cm.miCols + xx;
          if (cr.map[blIndex2] == 0) {
            countTot++;
            if (cr.contentMode == 0 ||
                cr.lastCodedQMap[blIndex2] > qindexThresh ||
                consecZeroMv[blIndex2] < consecZeroMvThreshBlock) {
              sumMap++;
              countSel++;
            }
          } else if (cr.map[blIndex2] < 0) {
            cr.map[blIndex2]++;
          }
        }
      }
      if (sumMap >= xmis * ymis ~/ 2) {
        // Flat/static detection is only for screen content.
        for (var y = 0; y < ymis; y++) {
          for (var xx = 0; xx < xmis; xx++) {
            segMap[blIndex + y * cm.miCols + xx] = _crSegmentIdBoost1;
          }
        }
        cr.targetNumSegBlocks += xmis * ymis;
      }
      i++;
      if (i == sbsInFrame) i = 0;
    } while (cr.targetNumSegBlocks < blockCount && i != cr.sbIndex);
    cr.sbIndex = i;
    cr.reduceRefresh = 0;
    if (countSel < (3 * countTot) >> 2) cr.reduceRefresh = 1;
  }

  /// vp9_get_qindex.
  int _getQindex(int segmentId, int baseQindex) {
    final seg = cm.seg;
    if (seg.active(segmentId, segLvlAltQ)) {
      final data = seg.data(segmentId, segLvlAltQ);
      final segQindex =
          seg.absDelta == segmentAbsData ? data : baseQindex + data;
      return _clampI(segQindex, 0, _maxq);
    }
    return baseQindex;
  }

  /// vp9_cyclic_refresh_update_parameters.
  void _cyclicRefreshUpdateParameters() {
    final num8x8bl = mbs << 2;
    const threshLowMotion = 20;
    final qpThresh = _imin(20, rc.bestQuality << 1);
    final qpMaxThresh = 117 * _maxq >> 7;
    cr.applyCyclicRefresh = 1;
    if (cm.frameIsIntraOnly ||
        (cfg.minQuantizer == 0 && cfg.maxQuantizer == 0) || // lossless
        rc.avgFrameQindexInter < qpThresh ||
        (cr.contentMode != 0 &&
            rc.avgFrameLowMotion < threshLowMotion &&
            rc.framesSinceKey > 40) ||
        (rc.avgFrameQindexInter > qpMaxThresh && rc.framesSinceKey > 20)) {
      cr.applyCyclicRefresh = 0;
      return;
    }
    cr.percentRefresh = 10;
    if (cr.reduceRefresh != 0) cr.percentRefresh = 5;
    cr.maxQdeltaPerc = 60;
    cr.timeForRefresh = 0;
    cr.motionThresh = 32;
    cr.rateBoostFac = 15;
    if (cr.percentRefresh > 0 &&
        rc.framesSinceKey < 4 * (100 ~/ cr.percentRefresh)) {
      cr.rateRatioQdelta = 3.0;
    } else {
      cr.rateRatioQdelta = 2.0;
      if (cr.contentMode != 0 && ne.enabled != 0 && ne.level >= _kMedium) {
        cr.rateRatioQdelta = 1.7;
        cr.rateBoostFac = 13;
      }
    }
    if (cm.width * cm.height <= 352 * 288) {
      if (rc.avgFrameBandwidth < 3000) {
        cr.motionThresh = 64;
        cr.rateBoostFac = 13;
      } else {
        cr.maxQdeltaPerc = 70;
        cr.rateRatioQdelta = math.max(cr.rateRatioQdelta, 2.5);
      }
    }
    if (!cbr) {
      cr.percentRefresh = 10;
      cr.rateRatioQdelta = 1.5;
      cr.rateBoostFac = 10;
      if (refreshGoldenFrame) {
        cr.percentRefresh = 0;
        cr.rateRatioQdelta = 1.0;
      }
    }
    final targetRefresh = cr.percentRefresh * cm.miRows * cm.miCols ~/ 100;
    final weightSegmentTarget = targetRefresh / num8x8bl;
    var weightSegment =
        ((targetRefresh + cr.actualNumSeg1Blocks + cr.actualNumSeg2Blocks) >>
                1) /
            num8x8bl;
    if (weightSegmentTarget < 7 * weightSegment / 8) {
      weightSegment = weightSegmentTarget;
    }
    cr.weightSegment = weightSegment;
    if (cr.contentMode == 0) {
      cr.actualNumSeg1Blocks = cr.percentRefresh * cm.miRows * cm.miCols ~/ 100;
      cr.actualNumSeg2Blocks = 0;
      cr.weightSegment = cr.actualNumSeg1Blocks / num8x8bl;
    }
  }

  /// vp9_cyclic_refresh_setup.
  void _cyclicRefreshSetup() {
    final seg = cm.seg;
    final sceneChangeDetected = rc.highSourceSad != 0;
    if (cm.currentVideoFrame == 0) cr.lowContentAvg = 0.0;
    if (cr.applyCyclicRefresh == 0 || sceneChangeDetected) {
      segmentationMap.fillRange(0, cm.miRows * cm.miCols, 0);
      seg.enabled = false; // vp9_disable_segmentation
      seg.updateMap = false;
      seg.updateData = false;
      if (cm.frameType == keyFrame || sceneChangeDetected) {
        cr.lastCodedQMap.fillRange(0, cm.miRows * cm.miCols, _maxq);
        cr.sbIndex = 0;
        cr.reduceRefresh = 0;
        cr.counterEncodeMaxqSceneChange = 0;
      }
      return;
    }
    final q = _RateCtrl.qindexToQ(cm.baseQindex);
    cr.counterEncodeMaxqSceneChange++;
    cr.threshRateSb = (rc.sb64TargetRate << 8) << 2;
    cr.threshDistSb = (q * q).toInt() << 2;
    seg.enabled = true; // vp9_enable_segmentation
    seg.updateMap = true;
    seg.updateData = true;
    seg.clearAll();
    seg.absDelta = segmentDeltaData;
    // Disable SEG_LVL_ALT_Q for segment 0; enable for 1 and 2.
    seg.featureMask[_crSegmentIdBase] &= ~(1 << segLvlAltQ);
    seg.featureMask[_crSegmentIdBoost1] |= 1 << segLvlAltQ;
    seg.featureMask[_crSegmentIdBoost2] |= 1 << segLvlAltQ;
    var qindexDelta = _computeDeltaq(cm.baseQindex, cr.rateRatioQdelta);
    cr.qindexDelta[1] = qindexDelta;
    final qindex2 =
        _clampI(cm.baseQindex + cm.yDcDeltaQ + qindexDelta, 0, _maxq);
    cr.rdmult = _computeRdMult(qindex2);
    seg.featureData[_crSegmentIdBoost1 * 4 + segLvlAltQ] = qindexDelta;
    qindexDelta = _computeDeltaq(cm.baseQindex,
        math.min(4.0, 0.1 * cr.rateBoostFac * cr.rateRatioQdelta));
    cr.qindexDelta[2] = qindexDelta;
    seg.featureData[_crSegmentIdBoost2 * 4 + segLvlAltQ] = qindexDelta;
    _cyclicRefreshUpdateMap();
  }

  /// vp9_update_noise_estimate.
  void _updateNoiseEstimate() {
    final lowRes = cm.width <= 352 && cm.height <= 288;
    const framePeriod = 8;
    const threshConsecZeromv = 6;
    final frameCounter = cm.currentVideoFrame;
    final last = lastSource;
    ne.enabled = (cbr &&
            aqMode == 3 &&
            speed >= 5 &&
            resizePending == 0 &&
            cm.width * cm.height >= 640 * 360)
        ? 1
        : 0;
    if (ne.enabled == 0 ||
        frameCounter % framePeriod != 0 ||
        last == null ||
        (ne.lastW != cm.width || ne.lastH != cm.height)) {
      if (last != null) {
        ne.lastW = cm.width;
        ne.lastH = cm.height;
      }
      return;
    } else if (frameCounter > 60 &&
        _numEncodedTopLayer > 1 &&
        rc.framesSinceKey > 1 &&
        rc.avgFrameLowMotion < (lowRes ? 60 : 40)) {
      ne.level = _kLowLow;
      ne.count = 0;
      ne.numFramesEstimate = 10;
      return;
    }
    const binSize = 100;
    const maxBins = 20;
    final hist = Int32List(maxBins);
    final histAvg = Int32List(maxBins);
    var maxBin = 0, maxBinCount = 0;
    final src = source;
    final sy = src.planes[0], su = src.planes[1], sv = src.planes[2];
    final ly = last.planes[0];
    final ys = src.yStride, uvs = src.uvStride, lys = last.yStride;
    var numLowMotion = 0;
    var frameLowMotion = true;
    for (var r = 0; r < cm.miRows; r++) {
      for (var c = 0; c < cm.miCols; c++) {
        if (consecZeroMv[r * cm.miCols + c] > threshConsecZeromv) {
          numLowMotion++;
        }
      }
    }
    if (numLowMotion < ((3 * cm.miRows * cm.miCols) >> 3)) {
      frameLowMotion = false;
    }
    for (var r = 0; r < cm.miRows; r++) {
      for (var c = 0; c < cm.miCols; c++) {
        if (r % 4 == 0 &&
            c % 4 == 0 &&
            r < cm.miRows - 1 &&
            c < cm.miCols - 1) {
          final bl = r * cm.miCols + c;
          final bl1 = bl + 1, bl2 = bl + cm.miCols, bl3 = bl2 + 1;
          final consecZeromv = _imin(
              consecZeroMv[bl],
              _imin(consecZeroMv[bl1],
                  _imin(consecZeroMv[bl2], consecZeroMv[bl3])));
          if (frameLowMotion &&
              consecZeromv > threshConsecZeromv &&
              rc.highSourceSad == 0) {
            var isSkin = false;
            final yo = src.planeOffset[0] + r * 8 * ys + c * 8;
            final uvo = src.planeOffset[1] + r * 4 * uvs + c * 4;
            if (useSkinDetection != 0) {
              isSkin = _computeSkinBlock(sy, yo, su, uvo, sv, uvo, ys, uvs,
                  block16x16, consecZeromv, 0);
            }
            if (!isSkin) {
              final lo = last.planeOffset[0] + r * 8 * lys + c * 8;
              final variance = vpxVariance(sy, yo, ys, ly, lo, lys, 16, 16);
              final histIndex = variance ~/ binSize;
              if (histIndex < maxBins) {
                hist[histIndex]++;
              } else if (histIndex < 3 * (maxBins >> 1)) {
                hist[maxBins - 1]++;
              }
            }
          }
        }
      }
    }
    ne.lastW = cm.width;
    ne.lastH = cm.height;
    if (hist[0] > 10 && (hist[maxBins - 1] > hist[0] >> 2)) {
      hist[0] = 0;
      hist[1] >>= 2;
      hist[2] >>= 2;
      hist[3] >>= 2;
      hist[4] >>= 1;
      hist[5] >>= 1;
      hist[6] = 3 * hist[6] >> 1;
      hist[maxBins - 1] >>= 1;
    }
    for (var b = 0; b < maxBins; b++) {
      if (b == 0) {
        histAvg[b] = (hist[0] + hist[1] + hist[2]) ~/ 3;
      } else if (b == maxBins - 1) {
        histAvg[b] = hist[maxBins - 1] >> 2;
      } else if (b == maxBins - 2) {
        histAvg[b] = (hist[b - 1] + 2 * hist[b] + (hist[b + 1] >> 1) + 2) >> 2;
      } else {
        histAvg[b] = (hist[b - 1] + 2 * hist[b] + hist[b + 1] + 2) >> 2;
      }
      if (histAvg[b] > maxBinCount) {
        maxBinCount = histAvg[b];
        maxBin = b;
      }
    }
    ne.value = (3 * ne.value + maxBin * 40) >> 2;
    if (ne.level < _kMedium && ne.value > ne.adaptThresh) {
      ne.count = ne.numFramesEstimate;
    } else {
      ne.count++;
    }
    if (ne.count == ne.numFramesEstimate) {
      ne.numFramesEstimate = 30;
      ne.count = 0;
      ne.level = ne.extractLevel();
    }
  }

  static const List<List<int>> _skinMean = [
    [7463, 9614], [6400, 10240], [7040, 10240], [8320, 9280], [6800, 9614], //
  ];
  static const List<int> _skinInvCov = [4107, 1663, 1663, 2157];
  static const List<int> _skinThreshold = [
    1570636, 1400000, 800000, 800000, 800000, 800000, //
  ];

  static int _skinColorDifference(int cb, int cr, int idx) {
    final cbQ6 = cb << 6, crQ6 = cr << 6;
    final m = _skinMean[idx];
    final cbDiffQ12 = (cbQ6 - m[0]) * (cbQ6 - m[0]);
    final cbcrDiffQ12 = (cbQ6 - m[0]) * (crQ6 - m[1]);
    final crDiffQ12 = (crQ6 - m[1]) * (crQ6 - m[1]);
    final cbDiffQ2 = (cbDiffQ12 + (1 << 9)) >> 10;
    final cbcrDiffQ2 = (cbcrDiffQ12 + (1 << 9)) >> 10;
    final crDiffQ2 = (crDiffQ12 + (1 << 9)) >> 10;
    return _skinInvCov[0] * cbDiffQ2 +
        _skinInvCov[1] * cbcrDiffQ2 +
        _skinInvCov[2] * cbcrDiffQ2 +
        _skinInvCov[3] * crDiffQ2;
  }

  /// vpx_skin_pixel (MODEL_MODE 1).
  static bool _skinPixel(int y, int cb, int cr, int motion) {
    if (y < 40 || y > 220) return false;
    if (cb == 128 && cr == 128) return false;
    if (cb > 150 && cr < 110) return false;
    for (var i = 0; i < 5; ++i) {
      final d = _skinColorDifference(cb, cr, i);
      if (d < _skinThreshold[i + 1]) {
        if (y < 60 && d > 3 * (_skinThreshold[i + 1] >> 2)) {
          return false;
        } else if (motion == 0 && d > (_skinThreshold[i + 1] >> 1)) {
          return false;
        } else {
          return true;
        }
      }
      if (d > (_skinThreshold[i + 1] << 3)) return false;
    }
    return false;
  }

  /// vp9_compute_skin_block.
  static bool _computeSkinBlock(
      Uint8List y,
      int yo,
      Uint8List u,
      int uo,
      Uint8List v,
      int vo,
      int stride,
      int strideUv,
      int bsize,
      int consecZeromv,
      int currMotionMagn) {
    if (consecZeromv > 60 && currMotionMagn == 0) return false;
    var motion = 1;
    final yWidthShift = (4 << bWidthLog2Lookup[bsize]) >> 1;
    final yHeightShift = (4 << bHeightLog2Lookup[bsize]) >> 1;
    final uvWidthShift = yWidthShift >> 1;
    final uvHeightShift = yHeightShift >> 1;
    final ysource = y[yo + yHeightShift * stride + yWidthShift];
    final usource = u[uo + uvHeightShift * strideUv + uvWidthShift];
    final vsource = v[vo + uvHeightShift * strideUv + uvWidthShift];
    if (consecZeromv > 25 && currMotionMagn == 0) motion = 0;
    return _skinPixel(ysource, usource, vsource, motion);
  }

  /// vp9_compute_skin_sb (BLOCK_16X16).
  void _computeSkinSb(int miRow, int miCol) {
    const bsize = block16x16;
    final src = source;
    final sy = src.planes[0], su = src.planes[1], sv = src.planes[2];
    final ys = src.yStride, uvs = src.uvStride;
    const yBsize = 16, uvBsize = 8, shy = 4, shuv = 3, fac = 2;
    var yo = src.planeOffset[0] + ys * (miRow << 3) + (miCol << 3);
    var uvo = src.planeOffset[1] + uvs * (miRow << 2) + (miCol << 2);
    final miRowLimit = _imin(miRow + 8, cm.miRows - 2);
    final miColLimit = _imin(miCol + 8, cm.miCols - 2);
    for (var i = miRow; i < miRowLimit; i += fac) {
      var numBl = 0;
      for (var j = miCol; j < miColLimit; j += fac) {
        final bl = i * cm.miCols + j;
        if (i == 0 || j == 0) continue;
        final consecZeromv = _imin(
            consecZeroMv[bl],
            _imin(
                consecZeroMv[bl + 1],
                _imin(consecZeroMv[bl + cm.miCols],
                    consecZeroMv[bl + cm.miCols + 1])));
        skinMap[bl] = _computeSkinBlock(
                sy, yo, su, uvo, sv, uvo, ys, uvs, bsize, consecZeromv, 0)
            ? 1
            : 0;
        numBl++;
        yo += yBsize;
        uvo += uvBsize;
      }
      yo += (ys << shy) - (numBl << shy);
      uvo += (uvs << shuv) - (numBl << shuv);
    }
    for (var i = miRow; i < miRowLimit; i += fac) {
      for (var j = miCol; j < miColLimit; j += fac) {
        final bl = i * cm.miCols + j;
        var numNeighbor = 0;
        var nonSkinThreshold = 8;
        if ((i == miRow && (j == miCol || j == miColLimit - fac)) ||
            (i == miRowLimit - fac && (j == miCol || j == miColLimit - fac))) {
          continue;
        }
        if (i == miRow ||
            i == miRowLimit - fac ||
            j == miCol ||
            j == miColLimit - fac) {
          nonSkinThreshold = 5;
        }
        for (var mi = -fac; mi <= fac; mi += fac) {
          for (var mj = -fac; mj <= fac; mj += fac) {
            if (i + mi >= miRow &&
                i + mi < miRowLimit &&
                j + mj >= miCol &&
                j + mj < miColLimit) {
              if (skinMap[(i + mi) * cm.miCols + j + mj] != 0) numNeighbor++;
            }
          }
        }
        if (skinMap[bl] != 0 && numNeighbor < 2) skinMap[bl] = 0;
        if (skinMap[bl] == 0 && numNeighbor == nonSkinThreshold) {
          skinMap[bl] = 1;
        }
      }
    }
  }
}
