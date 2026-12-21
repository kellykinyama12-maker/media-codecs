part of '../encoder.dart';

/// Speed features: port of vp9/encoder/vp9_speed_features.c (real-time).
extension _Speed on _Enc {
  /// vp9_set_speed_features_framesize_independent (REALTIME).
  void _setSpeedFeaturesFramesizeIndependent() {
    final s = sf;
    final isKeyframe = cm.frameType == keyFrame;
    final framesSinceKey = isKeyframe ? 0 : rc.framesSinceKey;
    // Best quality defaults.
    s.frameParameterUpdate = 1;
    s.searchMethod = _nstep;
    s.recodeLoop = 3; // ALLOW_RECODE_FIRST
    s.subpelSearchMethod = _subpelTree;
    s.subpelSearchLevel = 2;
    s.subpelForceStop = _eighthPel;
    s.optimizeCoefficients = 1;
    s.reduceFirstStepSize = 0;
    s.coeffProbAppxStep = 1;
    s.autoMvStepSize = 0;
    s.fullpelSearchStepParam = 6;
    s.txSizeSearchMethod = _useFullRd;
    s.useLp32x32fdct = 0;
    s.cbPredFilterSearch = 0;
    s.useQuantFp = 0;
    s.referenceMasking = 0;
    s.partitionSearchType = _searchPartition;
    s.lessRectangularCheck = 0;
    s.useSquarePartitionOnly = 0;
    s.autoMinMaxPartitionSize = _notInUse;
    s.defaultMaxPartitionSize = block64x64;
    s.defaultMinPartitionSize = block4x4;
    s.lastPartitioningRedoFrequency = 4;
    s.disableSplitMask = 0;
    s.modeSearchSkipFlags = 0;
    s.forceFrameBoost = 0;
    s.maxDeltaQindex = 0;
    for (var i = 0; i < 4; i++) {
      s.intraYModeMask[i] = _intraAll;
      s.intraUvModeMask[i] = _intraAll;
    }
    s.useRdBreakout = 0;
    s.skipEncodeSb = 0;
    s.useUvIntraRdEstimate = 0;
    s.allowSkipRecode = 0;
    s.lpfPick = 0;
    s.useFastCoefUpdates = _twoLoop;
    s.useFastCoefCosting = 0;
    s.useNonrdPickMode = 0;
    for (var i = 0; i < blockSizes; ++i) {
      s.interModeMask[i] = _interAll;
    }
    s.maxIntraBsize = block64x64;
    s.reuseInterPredSby = 0;
    s.alwaysThisBlockSize = block16x16;
    s.encodeBreakoutThresh = 0;
    s.defaultInterpFilter = switchable;
    s.simpleModelRdFromVar = 0;
    s.shortCircuitFlatBlocks = 0;
    s.shortCircuitLowTempVar = 0;
    s.limitNewmvEarlyExit = 0;
    s.biasGolden = 0;
    s.baseMvAggressive = 0;
    s.useAccurateSubpelSearch = 2; // USE_8_TAPS
    s.adaptiveRdThresh = 1;

    // set_rt_speed_feature_framesize_independent
    s.adaptiveRdThresh = 1;
    s.adaptiveRdThreshRowMt = 0;
    s.useFastCoefCosting = 1;
    s.copyPartitionFlag = 0;
    s.useSourceSad = 0;
    s.useSimpleBlockYrd = 0;
    s.adaptPartitionSourceSad = 0;
    s.useAltrefOnepass = 0;
    s.useCompoundNonrdPickmode = 0;
    s.nonrdKeyframe = 0;
    s.overshootDetectionCbrRt = _noDetection;
    s.disable16x16partNonkey = 0;
    s.disableGoldenRef = 0;
    s.useAccurateSubpelSearch = 0; // USE_2_TAPS
    s.nonrdUseMlPartition = 0;
    s.variancePartThreshMult = 1;
    s.cbPredFilterSearch = 0;
    s.forceSmoothInterpol = 0;
    s.rtIntraDcOnlyLowContent = 0;
    s.enableAdaptiveSubpelForceStop = 0;

    // speed >= 1
    s.useSquarePartitionOnly = cm.frameIsIntraOnly ? 0 : 1;
    s.lessRectangularCheck = 1;
    s.txSizeSearchMethod = cm.frameIsIntraOnly ? _useFullRd : _useLargestall;
    s.useRdBreakout = 1;
    s.autoMvStepSize = 1;
    s.adaptiveRdThresh = 2;
    s.intraYModeMask[3] = _intraDcHV;
    s.intraUvModeMask[3] = _intraDcHV;
    s.intraUvModeMask[2] = _intraDcHV;
    // speed >= 2
    s.modeSearchSkipFlags = isKeyframe ? 0 : (16 | 8 | 2 | 32);
    s.referenceMasking = 1;
    s.autoMinMaxPartitionSize = _relaxedNeighboringMinMax;
    s.lastPartitioningRedoFrequency = 3;
    s.useLp32x32fdct = 1;
    s.intraYModeMask[2] = _intraDcHV;
    // speed >= 3
    s.useSquarePartitionOnly = 1;
    s.useUvIntraRdEstimate = 1;
    s.skipEncodeSb = 1;
    s.subpelSearchLevel = 0;
    s.adaptiveRdThresh = 4;
    s.allowSkipRecode = 0;
    s.optimizeCoefficients = 0;
    s.lpfPick = _lpfPickFromQ;
    // speed >= 4
    s.subpelForceStop = _quarterPel;
    for (var i = 0; i < 4; i++) {
      s.intraYModeMask[i] = _intraDcHV;
      s.intraUvModeMask[i] = _intraDc;
    }
    s.intraYModeMask[3] = _intraDc;
    s.frameParameterUpdate = 0;
    s.searchMethod = _fastHex;
    s.allowSkipRecode = 0;
    s.maxIntraBsize = block32x32;
    s.useFastCoefCosting = 0;
    s.useQuantFp = isKeyframe ? 0 : 1;
    s.interModeMask[block32x32] = _interNearestNewZero;
    s.interModeMask[block32x64] = _interNearestNewZero;
    s.interModeMask[block64x32] = _interNearestNewZero;
    s.interModeMask[block64x64] = _interNearestNewZero;
    s.adaptiveRdThresh = 2;
    s.useFastCoefUpdates = isKeyframe ? _twoLoop : _oneLoopReduced;
    s.modeSearchSkipFlags = 16; // FLAG_SKIP_INTRA_DIRMISMATCH
    s.txSizeSearchMethod = isKeyframe ? _useLargestall : _useTx8x8;
    s.partitionSearchType = _varBasedPartition;
    // speed >= 5
    s.useAltrefOnepass = 0;
    s.useQuantFp = isKeyframe ? 0 : 1;
    s.autoMinMaxPartitionSize =
        isKeyframe ? _relaxedNeighboringMinMax : _strictNeighboringMinMax;
    s.defaultMaxPartitionSize = block32x32;
    s.defaultMinPartitionSize = block8x8;
    s.forceFrameBoost = (isKeyframe ||
            (framesSinceKey % (s.lastPartitioningRedoFrequency << 1) == 1))
        ? 1
        : 0;
    s.maxDeltaQindex = isKeyframe ? 20 : 15;
    s.partitionSearchType = _referencePartition;
    s.useNonrdPickMode = 1;
    s.allowSkipRecode = 0;
    s.adaptiveRdThresh = 2;
    s.reuseInterPredSby = 1;
    s.coeffProbAppxStep = 4;
    s.useFastCoefUpdates = isKeyframe ? _twoLoop : _oneLoopReduced;
    s.modeSearchSkipFlags = 16;
    s.txSizeSearchMethod = isKeyframe ? _useLargestall : _useTx8x8;
    s.simpleModelRdFromVar = 1;
    if (!cbr) s.searchMethod = _nstep;
    if (!isKeyframe) {
      for (var i = 0; i < blockSizes; ++i) {
        s.intraYModeBsizeMask[i] = i > block16x16 ? _intraDc : _intraDcHV;
      }
    }
    if (cbr) {
      s.limitNewmvEarlyExit = 1;
      s.biasGolden = 1;
    }
    if (cm.frameType != keyFrame && cbr && rc.disableOvershootMaxqCbr == 0) {
      if (cm.width * cm.height <= 352 * 288) {
        s.overshootDetectionCbrRt = _reEncodeMaxq;
      } else {
        s.overshootDetectionCbrRt = _fastDetectionMaxq;
      }
    }
    if (cm.width * cm.height > 1280 * 720) s.cbPredFilterSearch = 2;
    s.useSourceSad = 1;

    if (speed >= 6) {
      s.partitionSearchType = _varBasedPartition;
      s.searchMethod = _nstep;
      s.reduceFirstStepSize = 1;
      s.skipEncodeSb = 0;
      if (s.useSourceSad != 0) {
        s.adaptPartitionSourceSad = 1;
        s.adaptPartitionThresh =
            (cm.width * cm.height <= 640 * 360) ? 40000 : 60000;
        contentStateSbFd ??=
            Uint8List((miStride >> 3) * ((cm.miRows >> 3) + 1));
      }
      if (cbr) s.shortCircuitLowTempVar = 1;
      if (cm.frameType != keyFrame && cbr && rc.disableOvershootMaxqCbr == 0) {
        s.overshootDetectionCbrRt = _fastDetectionMaxq;
      }
    }
    if (speed >= 7) {
      s.adaptPartitionSourceSad = 0;
      s.adaptiveRdThresh = 3;
      s.searchMethod = _fastDiamond;
      s.fullpelSearchStepParam = 10;
      maxCopiedFrame = 0;
      if (lastFrameDropped == 0) {
        s.copyPartitionFlag = 1;
        maxCopiedFrame = 2;
      }
      if (cm.width * cm.height > 640 * 480) s.cbPredFilterSearch = 2;
    }
    if (speed >= 8) {
      s.adaptiveRdThresh = 4;
      s.skipEncodeSb = 1;
      s.nonrdKeyframe = 1;
      maxCopiedFrame = 4;
      if (!cm.frameIsIntraOnly && cm.width * cm.height <= 352 * 288) {
        s.nonrdUseMlPartition = 1;
      }
      s.rtIntraDcOnlyLowContent = 1;
      if (cbr) {
        s.shortCircuitLowTempVar = 3;
        if (ne.enabled != 0 && cm.width >= 1280 && cm.height >= 720) {
          final noiseLevel = ne.extractLevel();
          if (noiseLevel >= _kMedium) s.shortCircuitLowTempVar = 2;
        }
        if (cm.width * cm.height > 352 * 288) {
          s.adaptiveRdThresh = 1;
        } else {
          s.adaptiveRdThresh = 2;
        }
      }
      s.limitNewmvEarlyExit = 0;
      s.useSimpleBlockYrd = 1;
      if (cm.width * cm.height > 352 * 288) s.cbPredFilterSearch = 2;
    }
    if (cm.frameType != keyFrame &&
        cm.width * cm.height <= 320 * 240 &&
        s.partitionSearchType == _varBasedPartition &&
        rc.avgFrameQindexInter > 208 &&
        cm.currentVideoFrame > 8) {
      s.disable16x16partNonkey = 1;
    }
    if (s.nonrdUseMlPartition != 0) s.partitionSearchType = _mlBasedPartition;
    if (mode != deadlineModePreviousFrame) s.nonrdKeyframe = 1;

    // Back in vp9_set_speed_features_framesize_independent.
    s.recodeLoop = 0; // DISALLOW_RECODE (pass 0)
    s.optimizeCoefficients = 0;
    x.minPartitionSize = s.defaultMinPartitionSize;
    x.maxPartitionSize = s.defaultMaxPartitionSize;
    s.maxDeltaQindex = 0; // frame_periodic_boost == 0
  }

  /// vp9_set_speed_features_framesize_dependent (REALTIME).
  void _setSpeedFeaturesFramesizeDependent() {
    final s = sf;
    s.partitionSearchBreakoutDist = 1 << 19;
    s.partitionSearchBreakoutRate = 80;
    if (math.min(cm.width, cm.height) >= 720) {
      s.disableSplitMask = cm.showFrame ? 0x3f : 0x1f;
    } else {
      s.disableSplitMask = 0x1e; // LAST_AND_INTRA_SPLIT_ONLY
    }
    s.partitionSearchBreakoutRate = 200;
    if (math.min(cm.width, cm.height) >= 720) {
      s.partitionSearchBreakoutDist = 1 << 25;
    } else {
      s.partitionSearchBreakoutDist = 1 << 23;
    }
    if (speed >= 7) {
      s.encodeBreakoutThresh =
          (math.min(cm.width, cm.height) >= 720) ? 800 : 300;
    }
    if (encodeBreakout != 0 && s.encodeBreakoutThresh > encodeBreakout) {
      encodeBreakout = s.encodeBreakoutThresh;
    }
  }
}
