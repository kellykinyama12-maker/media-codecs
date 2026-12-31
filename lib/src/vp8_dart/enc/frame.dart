part of '../encoder.dart';

// One frame end to end: encode_frame_to_data_rate and
// vp8_get_compressed_data from vp8/encoder/onyx_if.c (one-pass, no lag),
// plus vp8e_encode's timestamp handling from vp8/vp8_cx_iface.c.

int _avg2x2(Uint8List s, int o, int p) =>
    (s[o] + s[o + 1] + s[o + p] + s[o + p + 1] + 2) >> 2;

/// vp8_compute_skin_block (curr_motion_magn = 0).
int _computeSkinBlock(Uint8List b, int y, int u, int v, int stride,
    int strideuv, bool small, int consecZeromv) {
  if (consecZeromv > 60) return 0;
  final motion = consecZeromv > 25 ? 0 : 1;
  if (!small) {
    return skinPixel(
        _avg2x2(b, y + 7 * stride + 7, stride),
        _avg2x2(b, u + 3 * strideuv + 3, strideuv),
        _avg2x2(b, v + 3 * strideuv + 3, strideuv),
        motion);
  }
  var numSkin = 0;
  for (var i = 0; i < 2; i++) {
    for (var j = 0; j < 2; j++) {
      numSkin += skinPixel(
          _avg2x2(b, y + 3 * stride + 3, stride),
          _avg2x2(b, u + strideuv + 1, strideuv),
          _avg2x2(b, v + strideuv + 1, strideuv),
          motion);
      if (numSkin >= 2) return 1;
      y += 8;
      u += 4;
      v += 4;
    }
    y += (stride << 3) - 16;
    u += (strideuv << 2) - 8;
    v += (strideuv << 2) - 8;
  }
  return 0;
}

extension _Frame on _Enc {
  /// encode_frame_to_data_rate; returns the packet, or null when the frame
  /// is dropped.
  Uint8List? _encodeFrameToDataRate() {
    var activeWorstQchanged = false;
    if (forceNextFrameIntra != 0) {
      frameType = _keyFrame;
      forceNextFrameIntra = 0;
    }
    {
      final pfb = _cround(targetBandwidth / outputFramerate);
      perFrameBandwidth = pfb > _intMax ? _intMax : pfb.toInt();
    }
    copyBufferToGf = 0;
    copyBufferToArf = 0;
    zbinOverQuant = 0;
    zbinModeBoost = 0;
    zbinModeBoostEnabled = 1;
    refFrameSignBias[_altrefFrame] = sourceAltRefActive != 0 ? 1 : 0;

    if (currentVideoFrame == 0 ||
        (frameFlags & _frameflagsKey) != 0 ||
        (oxcf.autoKey != 0 && framesSinceKey % keyFrameFrequency == 0)) {
      frameType = _keyFrame;
    }

    closestReferenceFrame = _lastFrame;
    if (frameType != _keyFrame) {
      var closestRef = _intraFrame;
      if ((refFrameFlags & _vp8Last) != 0) {
        closestRef = _lastFrame;
      } else if ((refFrameFlags & _vp8Gold) != 0) {
        closestRef = _goldenFrame;
      } else if ((refFrameFlags & _vp8Altr) != 0) {
        closestRef = _altrefFrame;
      }
      for (var i = 1; i <= 3; ++i) {
        final flag = i == 3 ? 4 : i;
        if ((refFrameFlags & flag) != 0) {
          if (((currentVideoFrame - currentRefFrames[i]) & 0xffffffff) <
              ((currentVideoFrame - currentRefFrames[closestRef]) &
                  0xffffffff)) {
            closestRef = i;
          }
        }
      }
      closestReferenceFrame = closestRef;
    }

    if (frameType == _keyFrame) {
      setupFeatures();
      sourceAltRefActive = 0;
      rdThreshMult.fillRange(0, _maxModes, 128);
      consecZeroLast.fillRange(0, consecZeroLast.length, 0);
      consecZeroLastMvbias.fillRange(0, consecZeroLastMvbias.length, 0);
    }

    _updateRdRefFrameProbs();

    if (_checkDropBuffer()) return null;

    if (!pickFrameSize()) {
      currentVideoFrame++;
      framesSinceKey++;
      extRefreshFrameFlagsPending = 0;
      temporalPatternCounter++;
      return null;
    }

    if (oxcf.endUsage == _usageStreamFromServer &&
        bufferLevel >= oxcf.optimalBufferLevel &&
        bufferedMode != 0) {
      var adjustment = activeWorstQuality ~/ 4;
      if (adjustment != 0) {
        if (bufferLevel < oxcf.maximumBufferSize) {
          final buffLvlStep = _i32(
              (oxcf.maximumBufferSize - oxcf.optimalBufferLevel) ~/ adjustment);
          if (buffLvlStep != 0) {
            adjustment =
                _i32((bufferLevel - oxcf.optimalBufferLevel) ~/ buffLvlStep);
          } else {
            adjustment = 0;
          }
        }
        activeWorstQuality -= adjustment;
        if (activeWorstQuality < activeBestQuality) {
          activeWorstQuality = activeBestQuality;
        }
      }
    }

    if (niFrames > 150) {
      var q = activeWorstQuality;
      if (frameType == _keyFrame) {
        activeBestQuality = _kfHighMotionMinq[q];
      } else if (oxcf.numberOfLayers == 1 &&
          (refreshGoldenFrame != 0 || refreshAltRefFrame != 0)) {
        if (framesSinceKey > 1 && avgFrameQindex < activeWorstQuality) {
          q = avgFrameQindex;
        }
        if (oxcf.endUsage == _usageConstrainedQuality && q < cqTargetQuality) {
          q = cqTargetQuality;
        }
        activeBestQuality = _gfHighMotionMinq[q];
      } else {
        activeBestQuality = _interMinq[q];
        if (oxcf.endUsage == _usageConstrainedQuality &&
            activeBestQuality < cqTargetQuality) {
          activeBestQuality = rollingActualBits < minFrameBandwidth
              ? oxcf.cqLevel
              : cqTargetQuality;
        }
      }
      if (oxcf.endUsage == _usageStreamFromServer) {
        if (bufferLevel >= oxcf.maximumBufferSize) {
          activeBestQuality = bestQuality;
        } else if (bufferLevel > oxcf.optimalBufferLevel) {
          final fraction = _i32(
              ((bufferLevel - oxcf.optimalBufferLevel) * 128) ~/
                  (oxcf.maximumBufferSize - oxcf.optimalBufferLevel));
          final minQadjustment =
              ((activeBestQuality - bestQuality) * fraction) ~/ 128;
          activeBestQuality -= minQadjustment;
        }
      }
    } else if (oxcf.endUsage == _usageConstrainedQuality) {
      if (frameType == _keyFrame ||
          refreshGoldenFrame != 0 ||
          refreshAltRefFrame != 0) {
        activeBestQuality = bestQuality;
      } else if (activeBestQuality < cqTargetQuality) {
        activeBestQuality = cqTargetQuality;
      }
    }
    if (activeWorstQuality > worstQuality) activeWorstQuality = worstQuality;
    if (activeBestQuality < bestQuality) activeBestQuality = bestQuality;
    if (activeWorstQuality < activeBestQuality) {
      activeWorstQuality = activeBestQuality;
    }

    var q = regulateQ(thisFrameTarget);

    _computeSkinMap();

    if (cyclicRefreshModeEnabled != 0) {
      final disableCrGf =
          oxcf.screenContentMode == 2 && refreshGoldenFrame != 0;
      if (currentLayer == 0 && forceMaxqp == 0 && !disableCrGf) {
        _cyclicBackgroundRefresh(q, 0);
      } else {
        segmentationEnabled = 0;
      }
    }

    final (_, overShootLimit0) = computeFrameSizeBounds();
    var frameOverShootLimit = overShootLimit0;

    saveCodingContext();

    // The (single-iteration in real time) recode loop.
    setQuantizer(q);
    if (mbNoCoeffSkip != 0) {
      probSkipFalse = baseSkipFalseProb[q];
      if (frameType != _keyFrame) {
        if (refreshAltRefFrame != 0) {
          if (lastSkipFalseProbs[2] != 0) probSkipFalse = lastSkipFalseProbs[2];
        } else if (refreshGoldenFrame != 0) {
          if (lastSkipFalseProbs[1] != 0) probSkipFalse = lastSkipFalseProbs[1];
        } else {
          if (lastSkipFalseProbs[0] != 0) probSkipFalse = lastSkipFalseProbs[0];
        }
        if (probSkipFalse < 5) probSkipFalse = 5;
        if (probSkipFalse > 250) probSkipFalse = 250;
        if (oxcf.numberOfLayers == 1 && isSrcFrameAltRef != 0) {
          probSkipFalse = 1;
        }
      }
    }
    if (frameType == _keyFrame) setupKeyFrame();

    encodeFrame();

    if (pass == 0 &&
        oxcf.endUsage == _usageStreamFromServer &&
        rtDropRecodeOnOvershoot == 1) {
      if (dropEncodedFrameOvershoot(q)) return null;
      if (frameType != _keyFrame) {
        lastPredErrMb = _i32(predictionError ~/ mbs);
      }
    }
    projectedFrameSize -= estimateEntropySavings();
    if (projectedFrameSize < 0) projectedFrameSize = 0;

    if (frameOverShootLimit == 0) frameOverShootLimit = 1;
    if (rtAlwaysUpdateCorrectionFactor == 0 &&
        q == activeWorstQuality &&
        activeWorstQuality < worstQuality &&
        projectedFrameSize > frameOverShootLimit) {
      var overSizePercent = _i32(
          ((projectedFrameSize - frameOverShootLimit) * 100) ~/
              frameOverShootLimit);
      while (activeWorstQuality < worstQuality && overSizePercent > 0) {
        activeWorstQuality++;
        overSizePercent = (overSizePercent * 0.96).truncate();
      }
      activeWorstQchanged = true;
    } else {
      activeWorstQchanged = false;
    }

    // Save this frame's mvs for the next frame's mv prediction.
    if (showFrame != 0 && frameType != _keyFrame) {
      final ls = miStride + 1;
      for (var r = 0; r < mbRows + 1; ++r) {
        for (var c = 0; c < mbCols + 1; ++c) {
          final m = r * miStride + c;
          final o = c + r * ls;
          if (miRefFrame[m] != _intraFrame) {
            lfmvRow[o] = miMvRow[m];
            lfmvCol[o] = miMvCol[m];
          }
          lfRefFrameSignBias[o] = refFrameSignBias[miRefFrame[m]];
          lfRefFrame[o] = miRefFrame[m];
        }
      }
    }
    zeromvCount = 0;
    if (frameType != _keyFrame) {
      for (var r = 0; r < mbRows; ++r) {
        for (var c = 0; c < mbCols; ++c) {
          final m = (r + 1) * miStride + c + 1;
          if (miMode[m] == _zeroMv && miRefFrame[m] == _lastFrame) {
            zeromvCount++;
          }
        }
      }
    }
    if (oxcf.numberOfLayers == 1) _updateGfUsageMaps();
    if (frameType == _keyFrame) refreshLastFrame = 1;
    if (oxcf.errorResilientMode == 0 &&
        refreshGoldenFrame != 0 &&
        extRefreshFrameFlagsPending == 0) {
      copyBufferToArf = 2;
    } else {
      copyBufferToArf = 0;
    }

    loopfilterFrame();
    _updateReferenceFrames();
    if (oxcf.errorResilientMode != 0) refreshEntropyProbs = 0;

    final packet = packBitstream();
    lastFrameType = frameType;
    totalByteCount += packet.length;
    projectedFrameSize = packet.length << 3;
    if (oxcf.numberOfLayers > 1) {
      for (var i = currentLayer + 1; i < oxcf.numberOfLayers; ++i) {
        layerContext[i].totalByteCount += packet.length;
      }
    }
    if (!activeWorstQchanged) updateRateCorrectionFactors(2);
    lastQ[frameType] = baseQindex;
    if (frameType == _keyFrame) adjustKeyFrameContext();
    if (frameType != _keyFrame) {
      avgFrameQindex = (2 + 3 * avgFrameQindex + baseQindex) >> 2;
    }
    if (frameType != _keyFrame &&
        (oxcf.numberOfLayers > 1 ||
            (refreshGoldenFrame == 0 && refreshAltRefFrame == 0))) {
      niFrames++;
      if (niFrames > 150) {
        niTotQi += q;
        niAvQi = niTotQi ~/ niFrames;
      } else {
        niTotQi += q;
        niAvQi = ((niTotQi ~/ niFrames) + worstQuality + 1) ~/ 2;
      }
      if (q > niAvQi) niAvQi = q - 1;
    }
    if (showFrame == 0) {
      bitsOffTarget -= projectedFrameSize;
    } else {
      bitsOffTarget += avPerFrameBandwidth - projectedFrameSize;
    }
    if (bitsOffTarget > oxcf.maximumBufferSize) {
      bitsOffTarget = oxcf.maximumBufferSize;
    }
    if (oxcf.screenContentMode != 0 &&
        bitsOffTarget < -oxcf.maximumBufferSize) {
      bitsOffTarget = -oxcf.maximumBufferSize;
    }
    rollingTargetBits = (rollingTargetBits * 3 + thisFrameTarget + 2) >> 2;
    rollingActualBits = (rollingActualBits * 3 + projectedFrameSize + 2) >> 2;
    longRollingTargetBits =
        (longRollingTargetBits * 31 + thisFrameTarget + 16) >> 5;
    longRollingActualBits =
        (longRollingActualBits * 31 + projectedFrameSize + 16) >> 5;
    totalActualBits += projectedFrameSize;
    bufferLevel = bitsOffTarget;
    if (oxcf.numberOfLayers > 1) {
      for (var i = currentLayer + 1; i < oxcf.numberOfLayers; ++i) {
        final lc = layerContext[i];
        final bitsOff =
            _cround(lc.targetBandwidth / lc.framerate - projectedFrameSize)
                .toInt();
        lc.bitsOffTarget += bitsOff;
        if (lc.bitsOffTarget > lc.maximumBufferSize) {
          lc.bitsOffTarget = lc.maximumBufferSize;
        }
        lc.totalActualBits += projectedFrameSize;
        lc.totalTargetVsActual += bitsOff;
        lc.bufferLevel = lc.bitsOffTarget;
      }
    }
    if (frameType != _keyFrame) {
      if (refreshAltRefFrame != 0) {
        lastSkipFalseProbs[2] = probSkipFalse;
        lastSkipProbsQ[2] = baseQindex;
      } else if (refreshGoldenFrame != 0) {
        lastSkipFalseProbs[1] = probSkipFalse;
        lastSkipProbsQ[1] = baseQindex;
      } else {
        lastSkipFalseProbs[0] = probSkipFalse;
        lastSkipProbsQ[0] = baseQindex;
        baseSkipFalseProb[baseQindex] = probSkipFalse;
      }
    }
    extRefreshFrameFlagsPending = 0;
    frameFlags = refreshGoldenFrame == 1
        ? frameFlags | _frameflagsGolden
        : frameFlags & ~_frameflagsGolden;
    frameFlags = refreshAltRefFrame == 1
        ? frameFlags | _frameflagsAltref
        : frameFlags & ~_frameflagsAltref;
    if ((refreshLastFrame & refreshGoldenFrame) != 0) {
      goldIsLast = 1;
    } else if ((refreshLastFrame ^ refreshGoldenFrame) != 0) {
      goldIsLast = 0;
    }
    if ((refreshLastFrame & refreshAltRefFrame) != 0) {
      altIsLast = 1;
    } else if ((refreshLastFrame ^ refreshAltRefFrame) != 0) {
      altIsLast = 0;
    }
    if ((refreshAltRefFrame & refreshGoldenFrame) != 0) {
      goldIsAlt = 1;
    } else if ((refreshAltRefFrame ^ refreshGoldenFrame) != 0) {
      goldIsAlt = 0;
    }
    refFrameFlags = _vp8Altr | _vp8Gold | _vp8Last;
    if (goldIsLast != 0) refFrameFlags &= ~_vp8Gold;
    if (altIsLast != 0) refFrameFlags &= ~_vp8Altr;
    if (goldIsAlt != 0) refFrameFlags &= ~_vp8Altr;
    if (oxcf.errorResilientMode == 0) _updateGoldenFrameStats();
    if (frameType == _keyFrame) {
      frameType = _interFrame;
      lastFramePercentIntra = 100;
    } else {
      lastFramePercentIntra = thisFramePercentIntra;
    }
    updateMbSegmentationMap = 0;
    updateMbSegmentationData = 0;
    modeRefLfDeltaUpdate = 0;
    if (showFrame != 0) {
      currentVideoFrame++;
      framesSinceKey++;
      temporalPatternCounter++;
    }
    return packet;
  }

  /// vp8_get_compressed_data for a frame in [source] with time stamps in
  /// 1/10,000,000 s; returns the packet or null when dropped.
  Uint8List? getCompressedData(int tsStart, int tsEnd, int flags) {
    final sw = Stopwatch()..start();
    showFrame = 1;
    if (tsStart < firstTimeStampEver) {
      firstTimeStampEver = tsStart;
      lastEndTimeStampSeen = tsStart;
    }
    {
      int thisDuration;
      var step = 0;
      if (tsStart == firstTimeStampEver) {
        thisDuration = tsEnd - tsStart;
        step = 1;
      } else {
        thisDuration = tsEnd - lastEndTimeStampSeen;
        final lastDuration = lastEndTimeStampSeen - lastTimeStampSeen;
        if (lastDuration != 0) {
          step = _i32((thisDuration - lastDuration) * 10 ~/ lastDuration);
        }
      }
      if (thisDuration != 0) {
        if (step != 0) {
          refFramerate = 10000000.0 / thisDuration;
        } else {
          var interval = (tsEnd - firstTimeStampEver).toDouble();
          if (interval > 10000000.0) interval = 10000000;
          var avgDuration = 10000000.0 / refFramerate;
          avgDuration *= interval - avgDuration + thisDuration;
          avgDuration /= interval;
          refFramerate = 10000000.0 / avgDuration;
        }
        if (refFramerate < .1) refFramerate = 30.0;
        if (oxcf.numberOfLayers > 1) {
          for (var i = 0; i < oxcf.numberOfLayers && i < _maxLayers; ++i) {
            layerContext[i].framerate = refFramerate / oxcf.rateDecimator[i];
          }
        } else {
          newFramerate(refFramerate);
        }
      }
      lastTimeStampSeen = tsStart;
      lastEndTimeStampSeen = tsEnd;
    }
    if (oxcf.numberOfLayers > 1) {
      updateLayerContexts();
      final layer = temporalLayerId >= 0
          ? temporalLayerId
          : oxcf.layerId[temporalPatternCounter % oxcf.periodicity];
      restoreLayerContext(layer);
      newFramerate(layerContext[layer].framerate);
    }
    lfZeromvPct = (zeromvCount * 100) ~/ mbs;
    frameType = _interFrame;
    frameFlags = flags;
    for (var i = 0; i < 4; ++i) {
      if (yv12Fb[i].flags == 0) {
        newFbIdx = i;
        break;
      }
    }
    final packet = _encodeFrameToDataRate();
    if (compressorSpeed == 2) {
      final duration = sw.elapsedMicroseconds;
      final duration2 = duration ~/ 2;
      if (frameType != _keyFrame) {
        avgEncodeTime =
            avgEncodeTime == 0 ? duration : (7 * avgEncodeTime + duration) >> 3;
      }
      if (duration2 != 0) {
        avgPickModeTime = avgPickModeTime == 0
            ? duration2
            : (7 * avgPickModeTime + duration2) >> 3;
      }
    }
    if (refreshEntropyProbs == 0) fc.copyFrom(lfc);
    if (refreshAltRefFrame != 0) lfcA.copyFrom(fc);
    if (refreshGoldenFrame != 0) lfcG.copyFrom(fc);
    if (refreshLastFrame != 0) lfcN.copyFrom(fc);
    if (packet != null && packet.isNotEmpty) {
      droppable = _frameIsReference() ? 0 : 1;
      refreshEntropyProbs = 1;
      refreshAltRefFrame = 0;
      refreshGoldenFrame = 0;
      refreshLastFrame = 1;
      frameType = _interFrame;
    }
    if (oxcf.numberOfLayers > 1) saveLayerContext();
    return packet;
  }

  bool _frameIsReference() =>
      frameType == _keyFrame ||
      refreshLastFrame != 0 ||
      refreshGoldenFrame != 0 ||
      refreshAltRefFrame != 0 ||
      copyBufferToGf != 0 ||
      copyBufferToArf != 0 ||
      refreshEntropyProbs != 0 ||
      modeRefLfDeltaUpdate != 0 ||
      updateMbSegmentationMap != 0 ||
      updateMbSegmentationData != 0;
}
