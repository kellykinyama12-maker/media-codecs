part of '../encoder.dart';

// The frame-level encoder: ports of vp8/encoder/onyx_if.c (one-pass,
// real-time parts) and vp8/encoder/segmentation.c.

int _rescale(int val, int num, int denom) {
  final r = val * num ~/ denom;
  return r <= _intMax ? r : _intMax;
}

const List<int> _threshMultMapZnn = [
  0,
  3,
  1500,
  4,
  2000,
  7,
  1000,
  9,
  2000,
  _intMax
];
const List<int> _threshMultMapVhpred = [
  1000, 3, 1500, 4, 2000, 7, 1000, 8, 2000, 14, _intMax, _intMax, //
];
const List<int> _threshMultMapBpred = [
  2000, 1, 2500, 3, 5000, 4, 7500, 7, 2500, 8, 5000, 13, _intMax, _intMax, //
];
const List<int> _threshMultMapTm = [
  1000, 3, 1500, 4, 2000, 7, 0, 8, 1000, 9, 2000, 14, _intMax, _intMax, //
];
const List<int> _threshMultMapNew1 = [1000, 3, 2000, 7, 2000, _intMax];
const List<int> _threshMultMapNew2 = [
  1000, 3, 2000, 4, 2500, 6, 4000, 7, 2000, 9, 2500, 12, 4000, _intMax, //
];
const List<int> _threshMultMapSplit1 = [
  2500, 1, 1700, 3, 10000, 4, 25000, 5, _intMax, 7, 5000, 8, 10000, 9, //
  25000, 10, _intMax, _intMax,
];
const List<int> _threshMultMapSplit2 = [
  5000, 1, 4500, 3, 20000, 4, 50000, 5, _intMax, 7, 10000, 8, 20000, 9, //
  50000, 10, _intMax, _intMax,
];
const List<int> _modeCheckFreqMapZn2 = [0, 17, 2, 18, 4, 19, 8, _intMax];
const List<int> _modeCheckFreqMapVhbpred = [
  0,
  6,
  2,
  7,
  0,
  10,
  2,
  12,
  4,
  _intMax
];
const List<int> _modeCheckFreqMapNear2 = [
  0, 6, 2, 7, 0, 10, 2, 17, 4, 18, 8, 19, 16, _intMax, //
];
const List<int> _modeCheckFreqMapNew1 = [0, 17, 2, 18, 4, 19, 8, _intMax];
const List<int> _modeCheckFreqMapNew2 = [
  0, 6, 4, 7, 0, 10, 4, 17, 8, 18, 16, 19, 32, _intMax, //
];
const List<int> _modeCheckFreqMapSplit1 = [0, 3, 2, 4, 7, 8, 2, 9, 7, _intMax];
const List<int> _modeCheckFreqMapSplit2 = [
  0, 2, 2, 3, 4, 4, 15, 8, 4, 9, 15, _intMax, //
];

int _speedMap(int speed, List<int> map) {
  var i = 0;
  int res;
  do {
    res = map[i++];
  } while (speed >= map[i++]);
  return res;
}

extension _Onyx on _Enc {
  // ---- features -----------------------------------------------------------

  void _setDefaultLfDeltas() {
    modeRefLfDeltaEnabled = 1;
    modeRefLfDeltaUpdate = 1;
    refLfDeltas.fillRange(0, 4, 0);
    modeLfDeltas.fillRange(0, 4, 0);
    refLfDeltas[_intraFrame] = 2;
    refLfDeltas[_lastFrame] = 0;
    refLfDeltas[_goldenFrame] = -2;
    refLfDeltas[_altrefFrame] = -2;
    modeLfDeltas[0] = 4;
    modeLfDeltas[1] = oxcf.mode == _modeRealtime ? -12 : -2;
    modeLfDeltas[2] = 2;
    modeLfDeltas[3] = 4;
  }

  /// setup_features.
  void setupFeatures() {
    if (segmentationEnabled != 0) {
      updateMbSegmentationMap = 1;
      updateMbSegmentationData = 1;
    } else {
      updateMbSegmentationMap = 0;
      updateMbSegmentationData = 0;
    }
    modeRefLfDeltaEnabled = 0;
    modeRefLfDeltaUpdate = 0;
    refLfDeltas.fillRange(0, 4, 0);
    modeLfDeltas.fillRange(0, 4, 0);
    lastRefLfDeltas.fillRange(0, 4, 0);
    lastModeLfDeltas.fillRange(0, 4, 0);
    _setDefaultLfDeltas();
  }

  /// cyclic_background_refresh.
  void _cyclicBackgroundRefresh(int q, int lfAdjustment) {
    var blockCount = cyclicRefreshModeMaxMbsPerframe;
    final mbsInFrame = mbRows * mbCols;
    cyclicRefreshQ = q ~/ 2;
    if (oxcf.screenContentMode != 0) {
      final qpThresh = oxcf.screenContentMode == 2 ? 80 : 100;
      if (q >= qpThresh) {
        cyclicRefreshModeMaxMbsPerframe = mbsInFrame ~/ 10;
      } else if (framesSinceKey > 250 &&
          q < 20 &&
          skipTrueCount > (0.95 * mbsInFrame).truncate()) {
        cyclicRefreshModeMaxMbsPerframe = 0;
      } else {
        cyclicRefreshModeMaxMbsPerframe = mbsInFrame ~/ 20;
      }
      blockCount = cyclicRefreshModeMaxMbsPerframe;
    }
    segmentationMap.fillRange(0, mbsInFrame, 0);
    if (frameType != _keyFrame && blockCount > 0) {
      var i = cyclicRefreshModeIndex;
      do {
        if (cyclicRefreshMap[i] == 0) {
          segmentationMap[i] = 1;
          blockCount--;
        } else if (cyclicRefreshMap[i] < 0) {
          cyclicRefreshMap[i]++;
        }
        i++;
        if (i == mbsInFrame) i = 0;
      } while (blockCount != 0 && i != cyclicRefreshModeIndex);
      cyclicRefreshModeIndex = i;
    }
    updateMbSegmentationMap = 1;
    updateMbSegmentationData = 1;
    segmentationEnabled = 1;
    segmentFeatureData[0] = 0;
    segmentFeatureData[1] = cyclicRefreshQ - q;
    segmentFeatureData[2] = 0;
    segmentFeatureData[3] = 0;
    segmentLfData[0] = 0;
    segmentLfData[1] = lfAdjustment;
    segmentLfData[2] = 0;
    segmentLfData[3] = 0;
    mbSegmentAbsDelta = 0;
  }

  /// compute_skin_map.
  void _computeSkinMap() {
    final src = source;
    final sb = src.buf;
    final ys = src.yStride, uvs = src.uvStride;
    final small = width * height <= 352 * 288;
    for (var r = 0; r < mbRows; r++) {
      for (var c = 0; c < mbCols; c++) {
        final i = r * mbCols + c;
        skinMap[i] = _computeSkinBlock(
            sb,
            src.yOff + r * 16 * ys + c * 16,
            src.uOff + r * 8 * uvs + c * 8,
            src.vOff + r * 8 * uvs + c * 8,
            ys,
            uvs,
            small,
            consecZeroLast[i]);
      }
    }
    for (var r = 1; r < mbRows - 1; r++) {
      for (var c = 1; c < mbCols - 1; c++) {
        final i = r * mbCols + c;
        var numNeighbor = 0;
        for (var mi = -1; mi <= 1; mi++) {
          for (var mj = -1; mj <= 1; mj++) {
            if (skinMap[(r + mi) * mbCols + c + mj] != 0) numNeighbor++;
          }
        }
        if (skinMap[i] != 0 && numNeighbor < 2) skinMap[i] = 0;
        if (skinMap[i] == 0 && numNeighbor == 8) skinMap[i] = 1;
      }
    }
  }

  // ---- speed features ------------------------------------------------------

  /// vp8_set_speed_features.
  void setSpeedFeatures() {
    final mode = compressorSpeed;
    var spd = speed;
    final lastImprovedQuant = sf.improvedQuant;
    modeCheckFreq.fillRange(0, _maxModes, 0);
    mbsTestedSoFar = 0;
    mbsZeroLastDotSuppress = 0;
    sf.rd = 1;
    sf.searchMethod = _searchNstep;
    sf.improvedQuant = 1;
    sf.improvedDct = 1;
    sf.autoFilter = 1;
    sf.recodeLoop = 1;
    sf.quarterPixelSearch = 1;
    sf.halfPixelSearch = 1;
    sf.iterativeSubPixel = 1;
    sf.optimizeCoefficients = 1;
    sf.useFastquantForPick = 0;
    sf.noSkipBlock4x4Search = 1;
    sf.firstStep = 0;
    sf.maxStepSearchSteps = _maxMvsearchSteps;
    sf.improvedMvPred = 1;
    final tm = sf.threshMult;
    tm.fillRange(0, _maxModes, 0);
    var refFrames = 1;
    if ((refFrameFlags & _vp8Last) != 0) refFrames++;
    if ((refFrameFlags & _vp8Gold) != 0) refFrames++;
    if ((refFrameFlags & _vp8Altr) != 0) refFrames++;
    if (mode == 0) {
      spd = 0;
    } else if (mode == 2) {
      spd = spd + 7;
    } else {
      if (spd > 5) spd = 5;
      spd = spd + 1;
    }
    tm[_thrZero1] = tm[_thrNearest1] = tm[_thrNear1] = tm[_thrDc] = 0;
    final znn = _speedMap(spd, _threshMultMapZnn);
    tm[_thrZero2] = tm[_thrZero3] = tm[_thrNearest2] = tm[_thrNearest3] = znn;
    tm[_thrNear2] = tm[_thrNear3] = znn;
    tm[_thrVPred] = tm[_thrHPred] = _speedMap(spd, _threshMultMapVhpred);
    tm[_thrBPred] = _speedMap(spd, _threshMultMapBpred);
    tm[_thrTm] = _speedMap(spd, _threshMultMapTm);
    tm[_thrNew1] = _speedMap(spd, _threshMultMapNew1);
    tm[_thrNew2] = tm[_thrNew3] = _speedMap(spd, _threshMultMapNew2);
    tm[_thrSplit1] = _speedMap(spd, _threshMultMapSplit1);
    tm[_thrSplit2] = tm[_thrSplit3] = _speedMap(spd, _threshMultMapSplit2);

    if (speed <= 6 &&
        oxcf.numberOfLayers > 1 &&
        (refFrameFlags & _vp8Last) != 0 &&
        (refFrameFlags & _vp8Gold) != 0) {
      final sh = closestReferenceFrame == _goldenFrame ? 3 : 1;
      tm[_thrZero2] = tm[_thrZero2] >> sh;
      tm[_thrNearest2] = tm[_thrNearest2] >> sh;
      tm[_thrNear2] = tm[_thrNear2] >> sh;
    }

    final mc = modeCheckFreq;
    mc[_thrZero1] = mc[_thrNearest1] = mc[_thrNear1] = mc[_thrTm] = 0;
    mc[_thrDc] = 0;
    final zn2 = _speedMap(spd, _modeCheckFreqMapZn2);
    mc[_thrZero2] = mc[_thrZero3] = mc[_thrNearest2] = mc[_thrNearest3] = zn2;
    mc[_thrNear2] = mc[_thrNear3] = _speedMap(spd, _modeCheckFreqMapNear2);
    mc[_thrVPred] = mc[_thrHPred] =
        mc[_thrBPred] = _speedMap(spd, _modeCheckFreqMapVhbpred);
    var speed2 = spd;
    if (speed == 10 && mode == 2) speed2 = 9 + 7;
    mc[_thrNew1] = _speedMap(speed2, _modeCheckFreqMapNew1);
    mc[_thrNew2] = mc[_thrNew3] = _speedMap(spd, _modeCheckFreqMapNew2);
    mc[_thrSplit1] = _speedMap(spd, _modeCheckFreqMapSplit1);
    mc[_thrSplit2] = mc[_thrSplit3] = _speedMap(spd, _modeCheckFreqMapSplit2);

    spd = speed;
    if (mode == 0) {
      sf.firstStep = 0;
      sf.maxStepSearchSteps = _maxMvsearchSteps;
    } else if (mode == 1) {
      if (spd > 0) {
        sf.optimizeCoefficients = 0;
        sf.useFastquantForPick = 1;
        sf.noSkipBlock4x4Search = 0;
        sf.firstStep = 1;
      }
      if (spd > 2) {
        sf.improvedQuant = 0;
        sf.improvedDct = 0;
        sf.recodeLoop = 2;
      }
      if (spd > 3) {
        sf.autoFilter = 1;
        sf.recodeLoop = 0;
        sf.rd = 0;
      }
      if (spd > 4) sf.autoFilter = 0;
    } else if (mode == 2) {
      sf.optimizeCoefficients = 0;
      sf.recodeLoop = 0;
      sf.autoFilter = 1;
      sf.iterativeSubPixel = 1;
      sf.searchMethod = _searchNstep;
      if (spd > 0) {
        sf.improvedQuant = 0;
        sf.improvedDct = 0;
        sf.useFastquantForPick = 1;
        sf.noSkipBlock4x4Search = 0;
        sf.firstStep = 1;
      }
      if (spd > 2) sf.autoFilter = 0;
      if (spd > 3) {
        sf.rd = 0;
        sf.autoFilter = 1;
      }
      if (spd > 4) {
        sf.autoFilter = 0;
        sf.searchMethod = _searchHex;
        sf.iterativeSubPixel = 0;
      }
      if (spd > 6) {
        var sum = 0;
        final totalMbs = mbs;
        var min = 2000;
        if (oxcf.encodeBreakout > 2000) min = oxcf.encodeBreakout;
        min >>= 7;
        var i = 0;
        for (; i < min; ++i) {
          sum += errorBins[i];
        }
        final totalSkip = sum;
        sum = 0;
        for (; i < 1024; ++i) {
          sum += errorBins[i];
          if ((10 * sum) & 0xffffffff >=
              ((spd - 6) * ((totalMbs - totalSkip) & 0xffffffff)) &
                  0xffffffff) {
            break;
          }
        }
        i--;
        var thresh = i << 7;
        if (thresh < 2000) thresh = 2000;
        if (refFrames > 1) {
          tm[_thrNew1] = thresh;
          tm[_thrNearest1] = thresh >> 1;
          tm[_thrNear1] = thresh >> 1;
        }
        if (refFrames > 2) {
          tm[_thrNew2] = thresh << 1;
          tm[_thrNearest2] = thresh;
          tm[_thrNear2] = thresh;
        }
        if (refFrames > 3) {
          tm[_thrNew3] = thresh << 1;
          tm[_thrNearest3] = thresh;
          tm[_thrNear3] = thresh;
        }
        sf.improvedMvPred = 0;
      }
      if (spd > 8) sf.quarterPixelSearch = 0;
      if (version == 0) {
        filterType = 0;
        if (spd >= 14) filterType = 1;
      } else {
        filterType = 1;
      }
      if (spd >= 15) sf.halfPixelSearch = 0;
      errorBins.fillRange(0, _maxErrorBins, 0);
    }
    if (pass == 1) {
      sf.improvedQuant = 0;
      sf.optimizeCoefficients = 0;
      sf.improvedDct = 0;
    }
    if (sf.searchMethod == _searchNstep) {
      initMotionCompensation(true, yv12Fb[lstFbIdx].yStride);
    } else if (sf.searchMethod == _searchDiamond) {
      initMotionCompensation(false, yv12Fb[lstFbIdx].yStride);
    }
    quantizeRegular = sf.improvedQuant != 0;
    if (sf.improvedQuant != lastImprovedQuant) initQuantizer();
    if (sf.iterativeSubPixel == 1) {
      fractionalMvStep = 0;
    } else if (sf.quarterPixelSearch != 0) {
      fractionalMvStep = 1;
    } else if (sf.halfPixelSearch != 0) {
      fractionalMvStep = 2;
    } else {
      fractionalMvStep = 3;
    }
    if (fullPixel != 0) fractionalMvStep = 3;
  }

  // ---- allocation / configuration ------------------------------------------

  /// vp8_setup_version.
  void _setupVersion() {
    switch (version) {
      case 0:
        noLpf = 0;
        filterType = 0;
        useBilinearMcFilter = 0;
        fullPixel = 0;
      case 1:
        noLpf = 0;
        filterType = 1;
        useBilinearMcFilter = 1;
        fullPixel = 0;
      case 2:
        noLpf = 1;
        filterType = 0;
        useBilinearMcFilter = 1;
        fullPixel = 0;
      case 3:
        noLpf = 1;
        filterType = 1;
        useBilinearMcFilter = 1;
        fullPixel = 1;
      default:
        noLpf = 0;
        filterType = 0;
        useBilinearMcFilter = 0;
        fullPixel = 0;
    }
  }

  /// vp8_alloc_compressor_data (with vp8_alloc_frame_buffers).
  void _allocCompressorData() {
    final w = (width + 15) & ~15, h = (height + 15) & ~15;
    yv12Fb = List<_Yv12>.generate(4, (_) => _Yv12(w, h));
    newFbIdx = 0;
    lstFbIdx = 1;
    gldFbIdx = 2;
    altFbIdx = 3;
    mbRows = h >> 4;
    mbCols = w >> 4;
    mbs = mbRows * mbCols;
    miStride = mbCols + 1;
    final n = (mbCols + 1) * (mbRows + 1);
    miMode = Uint8List(n);
    miUvMode = Uint8List(n);
    miRefFrame = Uint8List(n);
    miIs4x4 = Uint8List(n);
    miMvRow = Int16List(n);
    miMvCol = Int16List(n);
    miPartitioning = Uint8List(n);
    miMbSkipCoeff = Uint8List(n);
    miNeedToClampMvs = Uint8List(n);
    miSegmentId = Uint8List(n);
    miBmi = Int32List(n * 16);
    aboveContext = Int8List(9 * mbCols);
    pickLfLvlFrame = _Yv12(w, h);
    final tokens = mbs * 24 * 16;
    tokCtx = Int32List(tokens);
    tokToken = Uint8List(tokens);
    tokExtra = Int16List(tokens);
    tokSkipEob = Uint8List(tokens);
    zeromvCount = 0;
    gfActiveFlags = Uint8List(mbs);
    gfActiveCount = mbs;
    final lf = (mbRows + 2) * (mbCols + 2);
    lfmvRow = Int16List(lf);
    lfmvCol = Int16List(lf);
    lfRefFrameSignBias = Uint8List(lf);
    lfRefFrame = Uint8List(lf);
    segmentationMap = Uint8List(mbs);
    cyclicRefreshModeIndex = 0;
    tplistStart = Int32List(mbRows);
    tplistStop = Int32List(mbRows);
  }

  /// vp8_new_framerate.
  void newFramerate(double fr) {
    if (fr < .1) fr = 30.0;
    framerate = fr;
    outputFramerate = fr;
    final pfb = _cround(oxcf.targetBandwidth / outputFramerate);
    perFrameBandwidth = pfb > _intMax ? _intMax : pfb.toInt();
    avPerFrameBandwidth = perFrameBandwidth;
    final vbrMinBits = avPerFrameBandwidth * oxcf.twoPassVbrminSection ~/ 100;
    minFrameBandwidth = vbrMinBits > _intMax ? _intMax : vbrMinBits;
    maxGfInterval = (outputFramerate / 2.0).truncate() + 2;
    if (maxGfInterval < 12) maxGfInterval = 12;
    staticSceneMaxGfInterval = keyFrameFrequency >> 1;
    if (oxcf.playAlternate != 0 && oxcf.lagInFrames != 0) {
      if (maxGfInterval > oxcf.lagInFrames - 1) {
        maxGfInterval = oxcf.lagInFrames - 1;
      }
      if (staticSceneMaxGfInterval > oxcf.lagInFrames - 1) {
        staticSceneMaxGfInterval = oxcf.lagInFrames - 1;
      }
    }
    if (maxGfInterval > staticSceneMaxGfInterval) {
      maxGfInterval = staticSceneMaxGfInterval;
    }
  }

  void saveLayerContext() {
    final lc = layerContext[currentLayer];
    lc.targetBandwidth = targetBandwidth;
    lc.startingBufferLevel = oxcf.startingBufferLevel;
    lc.optimalBufferLevel = oxcf.optimalBufferLevel;
    lc.maximumBufferSize = oxcf.maximumBufferSize;
    lc.startingBufferLevelInMs = oxcf.startingBufferLevelInMs;
    lc.optimalBufferLevelInMs = oxcf.optimalBufferLevelInMs;
    lc.maximumBufferSizeInMs = oxcf.maximumBufferSizeInMs;
    lc.bufferLevel = bufferLevel;
    lc.bitsOffTarget = bitsOffTarget;
    lc.totalActualBits = totalActualBits;
    lc.worstQuality = worstQuality;
    lc.activeWorstQuality = activeWorstQuality;
    lc.bestQuality = bestQuality;
    lc.activeBestQuality = activeBestQuality;
    lc.niAvQi = niAvQi;
    lc.niTotQi = niTotQi;
    lc.niFrames = niFrames;
    lc.avgFrameQindex = avgFrameQindex;
    lc.rateCorrectionFactor = rateCorrectionFactor;
    lc.keyFrameRateCorrectionFactor = keyFrameRateCorrectionFactor;
    lc.gfRateCorrectionFactor = gfRateCorrectionFactor;
    lc.zbinOverQuant = zbinOverQuant;
    lc.interFrameTarget = interFrameTarget;
    lc.totalByteCount = totalByteCount;
    lc.filterLevel = filterLevel;
    lc.framesSinceLastDropOvershoot = framesSinceLastDropOvershoot;
    lc.forceMaxqp = forceMaxqp;
    lc.lastFramePercentIntra = lastFramePercentIntra;
    lc.lastQ[0] = lastQ[0];
    lc.lastQ[1] = lastQ[1];
    lc.countMbRefFrameUsage.setAll(0, countMbRefFrameUsage);
  }

  void restoreLayerContext(int layer) {
    final lc = layerContext[layer];
    currentLayer = layer;
    targetBandwidth = lc.targetBandwidth;
    oxcf.targetBandwidth = lc.targetBandwidth;
    oxcf.startingBufferLevel = lc.startingBufferLevel;
    oxcf.optimalBufferLevel = lc.optimalBufferLevel;
    oxcf.maximumBufferSize = lc.maximumBufferSize;
    oxcf.startingBufferLevelInMs = lc.startingBufferLevelInMs;
    oxcf.optimalBufferLevelInMs = lc.optimalBufferLevelInMs;
    oxcf.maximumBufferSizeInMs = lc.maximumBufferSizeInMs;
    bufferLevel = lc.bufferLevel;
    bitsOffTarget = lc.bitsOffTarget;
    totalActualBits = lc.totalActualBits;
    activeWorstQuality = lc.activeWorstQuality;
    activeBestQuality = lc.activeBestQuality;
    niAvQi = lc.niAvQi;
    niTotQi = lc.niTotQi;
    niFrames = lc.niFrames;
    avgFrameQindex = lc.avgFrameQindex;
    rateCorrectionFactor = lc.rateCorrectionFactor;
    keyFrameRateCorrectionFactor = lc.keyFrameRateCorrectionFactor;
    gfRateCorrectionFactor = lc.gfRateCorrectionFactor;
    zbinOverQuant = lc.zbinOverQuant;
    interFrameTarget = lc.interFrameTarget;
    totalByteCount = lc.totalByteCount;
    filterLevel = lc.filterLevel;
    framesSinceLastDropOvershoot = lc.framesSinceLastDropOvershoot;
    forceMaxqp = lc.forceMaxqp;
    lastFramePercentIntra = lc.lastFramePercentIntra;
    lastQ[0] = lc.lastQ[0];
    lastQ[1] = lc.lastQ[1];
    countMbRefFrameUsage.setAll(0, lc.countMbRefFrameUsage);
  }

  void _initTemporalLayerContext(
      _Oxcf o, int layer, double prevLayerFramerate) {
    final lc = layerContext[layer];
    lc.framerate = outputFramerate / oxcf.rateDecimator[layer];
    lc.targetBandwidth = oxcf.targetBitrate[layer] > _intMax ~/ 1000
        ? _intMax
        : oxcf.targetBitrate[layer] * 1000;
    lc.startingBufferLevelInMs = o.startingBufferLevel;
    lc.optimalBufferLevelInMs = o.optimalBufferLevel;
    lc.maximumBufferSizeInMs = o.maximumBufferSize;
    lc.startingBufferLevel =
        _rescale(_i32(o.startingBufferLevel), lc.targetBandwidth, 1000);
    lc.optimalBufferLevel = o.optimalBufferLevel == 0
        ? lc.targetBandwidth ~/ 8
        : _rescale(_i32(o.optimalBufferLevel), lc.targetBandwidth, 1000);
    lc.maximumBufferSize = o.maximumBufferSize == 0
        ? lc.targetBandwidth ~/ 8
        : _rescale(_i32(o.maximumBufferSize), lc.targetBandwidth, 1000);
    if (layer > 0) {
      lc.avgFrameSizeForLayer = _cround(
              (oxcf.targetBitrate[layer] - oxcf.targetBitrate[layer - 1]) *
                  1000 /
                  (lc.framerate - prevLayerFramerate))
          .toInt();
    }
    lc.activeWorstQuality = oxcf.worstAllowedQ;
    lc.activeBestQuality = oxcf.bestAllowedQ;
    lc.avgFrameQindex = oxcf.worstAllowedQ;
    lc.bufferLevel = lc.startingBufferLevel;
    lc.bitsOffTarget = lc.startingBufferLevel;
    lc.totalActualBits = 0;
    lc.niAvQi = 0;
    lc.niTotQi = 0;
    lc.niFrames = 0;
    lc.rateCorrectionFactor = 1.0;
    lc.keyFrameRateCorrectionFactor = 1.0;
    lc.gfRateCorrectionFactor = 1.0;
    lc.interFrameTarget = 0;
  }

  void _resetTemporalLayerChange(_Oxcf o, int prevNumLayers) {
    var prevLayerFramerate = 0.0;
    final currNumLayers = oxcf.numberOfLayers;
    if (prevNumLayers == 1) {
      currentLayer = 0;
      saveLayerContext();
    }
    for (var i = 0; i < currNumLayers; ++i) {
      final lc = layerContext[i];
      if (i >= prevNumLayers) {
        _initTemporalLayerContext(o, i, prevLayerFramerate);
      }
      lc.bufferLevel = oxcf.startingBufferLevelInMs * oxcf.targetBitrate[i];
      lc.bitsOffTarget = lc.bufferLevel;
      if (currNumLayers == 1) {
        lc.targetBandwidth = oxcf.targetBandwidth;
        lc.bufferLevel =
            oxcf.startingBufferLevelInMs * lc.targetBandwidth ~/ 1000;
        lc.bitsOffTarget = lc.bufferLevel;
        restoreLayerContext(0);
      }
      prevLayerFramerate = outputFramerate / oxcf.rateDecimator[i];
    }
  }

  /// vp8_update_layer_contexts.
  void updateLayerContexts() {
    final o = oxcf;
    if (o.numberOfLayers > 1) {
      var prevLayerFramerate = 0.0;
      for (var i = 0; i < o.numberOfLayers && i < _maxLayers; ++i) {
        final lc = layerContext[i];
        lc.framerate = refFramerate / o.rateDecimator[i];
        lc.targetBandwidth = o.targetBitrate[i] > _intMax ~/ 1000
            ? _intMax
            : o.targetBitrate[i] * 1000;
        lc.startingBufferLevel =
            _rescale(_i32(o.startingBufferLevelInMs), lc.targetBandwidth, 1000);
        lc.optimalBufferLevel = o.optimalBufferLevel == 0
            ? lc.targetBandwidth ~/ 8
            : _rescale(
                _i32(o.optimalBufferLevelInMs), lc.targetBandwidth, 1000);
        lc.maximumBufferSize = o.maximumBufferSize == 0
            ? lc.targetBandwidth ~/ 8
            : _rescale(_i32(o.maximumBufferSizeInMs), lc.targetBandwidth, 1000);
        if (i > 0) {
          lc.avgFrameSizeForLayer = _cround(
                  (o.targetBitrate[i] - o.targetBitrate[i - 1]) *
                      1000 /
                      (lc.framerate - prevLayerFramerate))
              .toInt();
        }
        prevLayerFramerate = lc.framerate;
      }
    }
  }

  /// vp8_change_config.
  void changeConfig(_Oxcf src) {
    if (version != src.version) {
      version = src.version;
      _setupVersion();
    }
    final lastW = oxcf.width, lastH = oxcf.height;
    final prevNumberOfLayers = oxcf.numberOfLayers;
    oxcf = src.copy();
    final o = oxcf;
    switch (o.mode) {
      case _modeRealtime:
        pass = 0;
        compressorSpeed = 2;
        if (o.cpuUsed < -16) o.cpuUsed = -16;
        if (o.cpuUsed > 16) o.cpuUsed = 16;
      case 1:
        pass = 0;
        compressorSpeed = 1;
        if (o.cpuUsed < -5) o.cpuUsed = -5;
        if (o.cpuUsed > 5) o.cpuUsed = 5;
      default:
        pass = 0;
        compressorSpeed = 0;
    }
    if (pass == 0) autoWorstQ = 1;
    o.worstAllowedQ = _qTrans[src.worstAllowedQ];
    o.bestAllowedQ = _qTrans[src.bestAllowedQ];
    o.cqLevel = _qTrans[o.cqLevel];
    extRefreshFrameFlagsPending = 0;
    baselineGfInterval = o.altFreq != 0 ? o.altFreq : _defaultGfInterval;
    if (o.errorResilientMode == 0 &&
        o.endUsage == _usageStreamFromServer &&
        o.mode == _modeRealtime) {
      baselineGfInterval = gfIntervalOnepassCbr;
    }
    if (o.tokenPartitions >= 0 && o.tokenPartitions <= 3) {
      multiTokenPartition = o.tokenPartitions;
    }
    setupFeatures();
    for (var i = 0; i < 4; ++i) {
      segmentEncodeBreakout[i] = o.encodeBreakout;
    }
    if (o.endUsage == _usageLocalFilePlayback) {
      o.startingBufferLevel = 60000;
      o.optimalBufferLevel = 60000;
      o.maximumBufferSize = 240000;
      o.startingBufferLevelInMs = 60000;
      o.optimalBufferLevelInMs = 60000;
      o.maximumBufferSizeInMs = 240000;
    }
    final rawTargetRate = o.width * o.height * 8 * 3 * framerate / 1000.0;
    if (o.targetBandwidth > rawTargetRate) {
      o.targetBandwidth = rawTargetRate.toInt() & 0xffffffff;
    }
    o.targetBandwidth = (o.targetBandwidth * 1000) & 0xffffffff;
    o.startingBufferLevel =
        _rescale(_i32(o.startingBufferLevel), o.targetBandwidth, 1000);
    o.optimalBufferLevel = o.optimalBufferLevel == 0
        ? o.targetBandwidth ~/ 8
        : _rescale(_i32(o.optimalBufferLevel), o.targetBandwidth, 1000);
    o.maximumBufferSize = o.maximumBufferSize == 0
        ? o.targetBandwidth ~/ 8
        : _rescale(_i32(o.maximumBufferSize), o.targetBandwidth, 1000);
    if (bitsOffTarget > o.maximumBufferSize) {
      bitsOffTarget = o.maximumBufferSize;
      bufferLevel = bitsOffTarget;
    }
    newFramerate(framerate);
    worstQuality = o.worstAllowedQ;
    bestQuality = o.bestAllowedQ;
    if (activeWorstQuality > o.worstAllowedQ) {
      activeWorstQuality = o.worstAllowedQ;
    } else if (activeWorstQuality < o.bestAllowedQ) {
      activeWorstQuality = o.bestAllowedQ;
    }
    if (activeBestQuality < o.bestAllowedQ) {
      activeBestQuality = o.bestAllowedQ;
    } else if (activeBestQuality > o.worstAllowedQ) {
      activeBestQuality = o.worstAllowedQ;
    }
    bufferedMode = o.optimalBufferLevel > 0 ? 1 : 0;
    cqTargetQuality = o.cqLevel;
    dropFramesAllowed = (o.allowDf != 0 && bufferedMode != 0) ? 1 : 0;
    targetBandwidth = o.targetBandwidth;
    if (o.numberOfLayers != prevNumberOfLayers) {
      if (temporalLayerId > 0) temporalLayerId = 0;
      temporalPatternCounter = 0;
      _resetTemporalLayerChange(src, prevNumberOfLayers);
    }
    if (initialWidth == 0) {
      initialWidth = o.width;
      initialHeight = o.height;
    }
    width = o.width;
    height = o.height;
    if (o.sharpness > 7) o.sharpness = 7;
    sharpnessLevel = o.sharpness;
    if (lastW != o.width || lastH != o.height) forceNextFrameIntra = 1;
    if (yv12Fb.isEmpty ||
        ((width + 15) & ~15) != yv12Fb[lstFbIdx].yWidth ||
        ((height + 15) & ~15) != yv12Fb[lstFbIdx].yHeight) {
      source = _Yv12((width + 15) & ~15, (height + 15) & ~15);
      _allocCompressorData();
    }
    speed = o.cpuUsed;
    if (o.lagInFrames == 0) o.allowLag = 0;
    isSrcFrameAltRef = 0;
  }

  /// vp8_create_compressor (with init_config and vp8_create_common).
  void create(_Oxcf o) {
    // vp8_create_common.
    fc.ymodeProb.setAll(0, _ymodeProbDefault);
    fc.uvModeProb.setAll(0, _uvModeProbDefault);
    fc.subMvRefProb.setAll(0, _subMvRefProb);
    fc.bmodeProb.setAll(0, _bmodeProbDefault);
    mbNoCoeffSkip = 1;
    noLpf = 0;
    filterType = 0;
    useBilinearMcFilter = 0;
    fullPixel = 0;
    multiTokenPartition = 0;
    clampType = 0;
    refFrameSignBias.fillRange(0, 4, 0);
    copyBufferToGf = 0;
    copyBufferToArf = 0;

    // init_config.
    oxcf = o.copy();
    autoGold = 1;
    autoAdjustGoldQuantizer = 1;
    version = o.version;
    _setupVersion();
    framerate = o.timebaseNum > 0 ? o.timebaseDen / o.timebaseNum : 30;
    if (framerate > 180) framerate = 30;
    refFramerate = framerate;
    refFrameFlags = _vp8Altr | _vp8Gold | _vp8Last;
    refreshGoldenFrame = 0;
    refreshLastFrame = 1;
    refreshEntropyProbs = 1;
    changeConfig(o);
    activeWorstQuality = oxcf.worstAllowedQ;
    activeBestQuality = oxcf.bestAllowedQ;
    avgFrameQindex = oxcf.worstAllowedQ;
    bufferLevel = oxcf.startingBufferLevel;
    bitsOffTarget = oxcf.startingBufferLevel;
    rollingTargetBits = avPerFrameBandwidth;
    rollingActualBits = avPerFrameBandwidth;
    longRollingTargetBits = avPerFrameBandwidth;
    longRollingActualBits = avPerFrameBandwidth;
    totalActualBits = 0;
    if (oxcf.numberOfLayers > 1) {
      var prevLayerFramerate = 0.0;
      for (var i = 0; i < oxcf.numberOfLayers; ++i) {
        _initTemporalLayerContext(o, i, prevLayerFramerate);
        prevLayerFramerate = outputFramerate / oxcf.rateDecimator[i];
      }
    }

    // Rest of vp8_create_compressor.
    for (var i = 0; i < 128; i++) {
      baseSkipFalseProb[i] = _baseSkipFalseProb[i];
    }
    currentVideoFrame = 0;
    temporalPatternCounter = 0;
    temporalLayerId = -1;
    kfOverspendBits = 0;
    kfBitrateAdjustment = 0;
    framesTillGfUpdateDue = 0;
    gfOverspendBits = 0;
    nonGfBitrateAdjustment = 0;
    probLastCoded = 128;
    probGfCoded = 128;
    probIntraCoded = 63;
    recentRefFrameUsage.fillRange(0, 4, 1);
    refFrameSignBias[_altrefFrame] = 1;
    baselineGfInterval = _defaultGfInterval;
    goldIsLast = 0;
    altIsLast = 0;
    goldIsAlt = 0;
    cyclicRefreshModeEnabled = (oxcf.errorResilientMode != 0 ||
            (oxcf.endUsage == _usageStreamFromServer && oxcf.mode <= 2))
        ? 1
        : 0;
    cyclicRefreshModeMaxMbsPerframe = (mbRows * mbCols) ~/ 7;
    if (oxcf.numberOfLayers == 1) {
      cyclicRefreshModeMaxMbsPerframe = (mbRows * mbCols) ~/ 20;
    } else if (oxcf.numberOfLayers == 2) {
      cyclicRefreshModeMaxMbsPerframe = (mbRows * mbCols) ~/ 10;
    }
    cyclicRefreshModeIndex = 0;
    cyclicRefreshQ = 32;
    gfUpdateOnepassCbr = 0;
    gfNoboostOnepassCbr = 0;
    if (oxcf.errorResilientMode == 0 &&
        oxcf.endUsage == _usageStreamFromServer &&
        oxcf.mode <= 2) {
      gfUpdateOnepassCbr = 1;
      gfNoboostOnepassCbr = 1;
      gfIntervalOnepassCbr = cyclicRefreshModeMaxMbsPerframe > 0
          ? (2 * (mbRows * mbCols) ~/ cyclicRefreshModeMaxMbsPerframe)
          : 10;
      gfIntervalOnepassCbr = _clampInt(gfIntervalOnepassCbr, 6, 40);
      baselineGfInterval = gfIntervalOnepassCbr;
    }
    cyclicRefreshMap = Int8List(mbs);
    skinMap = Uint8List(mbs);
    consecZeroLast = Uint8List(mbs);
    consecZeroLastMvbias = Uint8List(mbs);
    framesSinceKey = 8;
    keyFrameFrequency = oxcf.keyFreq;
    thisKeyFrameForced = 0;
    nextKeyFrameForced = 0;
    sourceAltRefPending = 0;
    sourceAltRefActive = 0;
    refreshAltRefFrame = 0;
    forceMaxqp = 0;
    framesSinceLastDropOvershoot = 0;
    rtAlwaysUpdateCorrectionFactor = 0;
    rtDropRecodeOnOvershoot = 1;
    firstTimeStampEver = 0x7FFFFFFF;
    framesTillGfUpdateDue = 0;
    keyFrameCount = 1;
    niAvQi = oxcf.worstAllowedQ;
    niTotQi = 0;
    niFrames = 0;
    totalByteCount = 0;
    dropFrame = 0;
    rateCorrectionFactor = 1.0;
    keyFrameRateCorrectionFactor = 1.0;
    gfRateCorrectionFactor = 1.0;
    for (var i = 0; i < _keyFrameContext; ++i) {
      priorKeyFrameDistance[i] = outputFramerate.truncate();
    }
    if (compressorSpeed == 2) {
      avgEncodeTime = 0;
      avgPickModeTime = 0;
    }
    setSpeedFeatures();
    rdThreshMult.fillRange(0, _maxModes, 128);
    errorBins[0] = mbs;
    initQuantizer();
    calMvsadcosts();
  }

  // ---- reference control -------------------------------------------------------

  /// set_reference_and_update (vp8_cx_iface) for the VP8_EFLAG_* [flags].
  void setReferenceAndUpdate(int flags) {
    if ((flags & (_eflagNoRefLast | _eflagNoRefGf | _eflagNoRefArf)) != 0) {
      var ref = 7;
      if ((flags & _eflagNoRefLast) != 0) ref ^= _vp8Last;
      if ((flags & _eflagNoRefGf) != 0) ref ^= _vp8Gold;
      if ((flags & _eflagNoRefArf) != 0) ref ^= _vp8Altr;
      refFrameFlags = ref;
    }
    if ((flags &
            (_eflagNoUpdLast |
                _eflagNoUpdGf |
                _eflagNoUpdArf |
                _eflagForceGf |
                _eflagForceArf)) !=
        0) {
      var upd = 7;
      if ((flags & _eflagNoUpdLast) != 0) upd ^= _vp8Last;
      if ((flags & _eflagNoUpdGf) != 0) upd ^= _vp8Gold;
      if ((flags & _eflagNoUpdArf) != 0) upd ^= _vp8Altr;
      refreshGoldenFrame = (upd & _vp8Gold) != 0 ? 1 : 0;
      refreshAltRefFrame = (upd & _vp8Altr) != 0 ? 1 : 0;
      refreshLastFrame = (upd & _vp8Last) != 0 ? 1 : 0;
      extRefreshFrameFlagsPending = 1;
    }
    if ((flags & _eflagNoUpdEntropy) != 0) refreshEntropyProbs = 0;
  }

  // ---- frame statistics ------------------------------------------------------

  void _updateGoldenFrameStats() {
    if (refreshGoldenFrame != 0) {
      if (autoGold == 0) framesTillGfUpdateDue = _defaultGfInterval;
      if (pass != 2 && framesTillGfUpdateDue > 0) {
        currentGfInterval = framesTillGfUpdateDue;
        if (frameType != _keyFrame && sourceAltRefActive == 0) {
          gfOverspendBits += projectedFrameSize - interFrameTarget;
        }
        nonGfBitrateAdjustment = gfOverspendBits ~/ framesTillGfUpdateDue;
      }
      gfActiveFlags.fillRange(0, mbRows * mbCols, 1);
      gfActiveCount = mbRows * mbCols;
      refreshGoldenFrame = 0;
      framesSinceGolden = 0;
      recentRefFrameUsage.fillRange(0, 4, 1);
      if (sourceAltRefPending == 0) sourceAltRefActive = 0;
      if (framesTillGfUpdateDue > 0) framesTillGfUpdateDue--;
    } else if (refreshAltRefFrame == 0) {
      if (framesTillGfUpdateDue > 0) framesTillGfUpdateDue--;
      framesSinceGolden++;
      if (framesSinceGolden > 1) {
        for (var i = 0; i < 4; i++) {
          recentRefFrameUsage[i] += countMbRefFrameUsage[i];
        }
      }
    }
  }

  void _updateRdRefFrameProbs() {
    final rfct = countMbRefFrameUsage;
    final rfIntra = rfct[_intraFrame];
    final rfInter = rfct[_lastFrame] + rfct[_goldenFrame] + rfct[_altrefFrame];
    if (frameType == _keyFrame) {
      probIntraCoded = 255;
      probLastCoded = 128;
      probGfCoded = 128;
    } else if (rfIntra + rfInter == 0) {
      probIntraCoded = 63;
      probLastCoded = 128;
      probGfCoded = 128;
    }
    if (oxcf.numberOfLayers == 1) {
      if (refreshAltRefFrame != 0) {
        probIntraCoded += 40;
        if (probIntraCoded > 255) probIntraCoded = 255;
        probLastCoded = 200;
        probGfCoded = 1;
      } else if (framesSinceGolden == 0) {
        probLastCoded = 214;
      } else if (framesSinceGolden == 1) {
        probLastCoded = 192;
        probGfCoded = 220;
      } else if (sourceAltRefActive != 0) {
        probGfCoded -= 20;
        if (probGfCoded < 10) probGfCoded = 10;
      }
      if (sourceAltRefActive == 0) probGfCoded = 255;
    }
  }

  void _updateReferenceFrames() {
    final fb = yv12Fb;
    if (frameType == _keyFrame) {
      fb[newFbIdx].flags |= _vp8Gold | _vp8Altr;
      fb[gldFbIdx].flags &= ~_vp8Gold;
      fb[altFbIdx].flags &= ~_vp8Altr;
      altFbIdx = gldFbIdx = newFbIdx;
      currentRefFrames[_goldenFrame] = currentVideoFrame;
      currentRefFrames[_altrefFrame] = currentVideoFrame;
    } else {
      if (refreshAltRefFrame != 0) {
        fb[newFbIdx].flags |= _vp8Altr;
        fb[altFbIdx].flags &= ~_vp8Altr;
        altFbIdx = newFbIdx;
        currentRefFrames[_altrefFrame] = currentVideoFrame;
      } else if (copyBufferToArf != 0) {
        if (copyBufferToArf == 1) {
          if (altFbIdx != lstFbIdx) {
            fb[lstFbIdx].flags |= _vp8Altr;
            fb[altFbIdx].flags &= ~_vp8Altr;
            altFbIdx = lstFbIdx;
            currentRefFrames[_altrefFrame] = currentRefFrames[_lastFrame];
          }
        } else {
          if (altFbIdx != gldFbIdx) {
            fb[gldFbIdx].flags |= _vp8Altr;
            fb[altFbIdx].flags &= ~_vp8Altr;
            altFbIdx = gldFbIdx;
            currentRefFrames[_altrefFrame] = currentRefFrames[_goldenFrame];
          }
        }
      }
      if (refreshGoldenFrame != 0) {
        fb[newFbIdx].flags |= _vp8Gold;
        fb[gldFbIdx].flags &= ~_vp8Gold;
        gldFbIdx = newFbIdx;
        currentRefFrames[_goldenFrame] = currentVideoFrame;
      } else if (copyBufferToGf != 0) {
        if (copyBufferToGf == 1) {
          if (gldFbIdx != lstFbIdx) {
            fb[lstFbIdx].flags |= _vp8Gold;
            fb[gldFbIdx].flags &= ~_vp8Gold;
            gldFbIdx = lstFbIdx;
            currentRefFrames[_goldenFrame] = currentRefFrames[_lastFrame];
          }
        } else {
          if (altFbIdx != gldFbIdx) {
            fb[altFbIdx].flags |= _vp8Gold;
            fb[gldFbIdx].flags &= ~_vp8Gold;
            gldFbIdx = altFbIdx;
            currentRefFrames[_goldenFrame] = currentRefFrames[_altrefFrame];
          }
        }
      }
    }
    if (refreshLastFrame != 0) {
      fb[newFbIdx].flags |= _vp8Last;
      fb[lstFbIdx].flags &= ~_vp8Last;
      lstFbIdx = newFbIdx;
      currentRefFrames[_lastFrame] = currentVideoFrame;
    }
  }

  /// vp8_check_drop_buffer: true when the frame is dropped.
  bool _checkDropBuffer() {
    final dropMark =
        (oxcf.dropFramesWaterMark * oxcf.optimalBufferLevel ~/ 100);
    final dropMark75 = dropMark * 2 ~/ 3;
    final dropMark50 = dropMark ~/ 4;
    final dropMark25 = dropMark ~/ 8;
    if (dropFramesAllowed != 0) {
      if (bufferLevel > dropMark && decimationFactor > 0) decimationFactor--;
      if (bufferLevel > dropMark75 && decimationFactor > 0) {
        decimationFactor = 1;
      } else if (bufferLevel < dropMark25 &&
          (decimationFactor == 2 || decimationFactor == 3)) {
        decimationFactor = 3;
      } else if (bufferLevel < dropMark50 &&
          (decimationFactor == 1 || decimationFactor == 2)) {
        decimationFactor = 2;
      } else if (bufferLevel < dropMark75 &&
          (decimationFactor == 0 || decimationFactor == 1)) {
        decimationFactor = 1;
      }
    }
    if (decimationFactor > 0 && dropFramesAllowed != 0) {
      switch (decimationFactor) {
        case 1:
          perFrameBandwidth = perFrameBandwidth * 3 ~/ 2;
        case 2:
          perFrameBandwidth = perFrameBandwidth * 5 ~/ 4;
        case 3:
          perFrameBandwidth = perFrameBandwidth * 5 ~/ 4;
      }
      if (frameType == _keyFrame) {
        decimationCount = decimationFactor;
      } else if (decimationCount > 0) {
        decimationCount--;
        bitsOffTarget += avPerFrameBandwidth;
        if (bitsOffTarget > oxcf.maximumBufferSize) {
          bitsOffTarget = oxcf.maximumBufferSize;
        }
        currentVideoFrame++;
        framesSinceKey++;
        extRefreshFrameFlagsPending = 0;
        temporalPatternCounter++;
        bufferLevel = bitsOffTarget;
        if (oxcf.numberOfLayers > 1) {
          for (var i = currentLayer + 1; i < oxcf.numberOfLayers; ++i) {
            final lc = layerContext[i];
            lc.bitsOffTarget += (lc.targetBandwidth / lc.framerate).truncate();
            if (lc.bitsOffTarget > lc.maximumBufferSize) {
              lc.bitsOffTarget = lc.maximumBufferSize;
            }
            lc.bufferLevel = lc.bitsOffTarget;
          }
        }
        return true;
      } else {
        decimationCount = decimationFactor;
      }
    } else {
      decimationCount = 0;
    }
    return false;
  }
}

// VP8_EFLAG_* (vpx/vp8cx.h) and VPX_EFLAG_FORCE_KF.
const int _eflagForceKf = 1 << 0;
const int _eflagNoRefLast = 1 << 16;
const int _eflagNoRefGf = 1 << 17;
const int _eflagNoUpdLast = 1 << 18;
const int _eflagForceGf = 1 << 19;
const int _eflagNoUpdEntropy = 1 << 20;
const int _eflagNoRefArf = 1 << 21;
const int _eflagNoUpdGf = 1 << 22;
const int _eflagNoUpdArf = 1 << 23;
const int _eflagForceArf = 1 << 24;
