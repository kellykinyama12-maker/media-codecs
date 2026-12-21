part of '../encoder.dart';

// Rate control: port of vp8/encoder/ratectrl.c (one pass).

int _bitsPerMb(int frameType, int q) => _bitsPerMbTab[frameType * 128 + q];

const List<int> _priorKeyFrameWeight = [1, 2, 3, 4, 5];

/// CODING_CONTEXT: state saved before a (re)code of a frame.
final class _CodingContext {
  int framesSinceKey = 0;
  int filterLevel = 0;
  int framesTillGfUpdateDue = 0;
  int framesSinceGolden = 0;
  final Uint8List mvc = Uint8List(2 * 19);
  final Int32List mvcosts = Int32List(4096);
  final Uint8List ymodeProb = Uint8List(4);
  final Uint8List uvModeProb = Uint8List(3);
  final Int32List ymodeCount = Int32List(5);
  final Int32List uvModeCount = Int32List(4);
  int thisFramePercentIntra = 0;
}

/// (int)(x) for a C double -> int conversion (truncation).
int _dtoi(double v) => v.isFinite ? v.truncate() : 0;

/// C round() (half away from zero).
double _cround(double v) =>
    v < 0 ? -((-v) + 0.5).floorToDouble() : (v + 0.5).floorToDouble();

extension _RateCtrl on _Enc {
  void saveCodingContext() {
    final cc = codingContext;
    cc.framesSinceKey = framesSinceKey;
    cc.filterLevel = filterLevel;
    cc.framesTillGfUpdateDue = framesTillGfUpdateDue;
    cc.framesSinceGolden = framesSinceGolden;
    cc.mvc.setAll(0, fc.mvc);
    cc.mvcosts.setRange(0, 4096, rdCosts);
    cc.ymodeProb.setAll(0, fc.ymodeProb);
    cc.uvModeProb.setAll(0, fc.uvModeProb);
    cc.ymodeCount.setAll(0, ymodeCount);
    cc.uvModeCount.setAll(0, uvModeCount);
    cc.thisFramePercentIntra = thisFramePercentIntra;
  }

  /// vp8_setup_key_frame.
  void setupKeyFrame() {
    fc.coefProbs.setAll(0, _defaultCoefProbs);
    fc.mvc.setAll(0, _defaultMvContext);
    buildComponentCostTable(fc.mvc, true, true);
    lfcA.copyFrom(fc);
    lfcG.copyFrom(fc);
    lfcN.copyFrom(fc);
    filterLevel = baseQindex * 3 ~/ 8;
    framesTillGfUpdateDue =
        autoGold != 0 ? baselineGfInterval : _defaultGfInterval;
    refreshGoldenFrame = 1;
    refreshAltRefFrame = 1;
  }

  static int _estimateBitsAtQ(
      int frameKind, int q, int mbs, double correctionFactor) {
    final bpm = _dtoi(.5 + correctionFactor * _bitsPerMb(frameKind, q));
    if (mbs > (1 << 11)) {
      return _i32((bpm >> _bperMbNormbits) * mbs);
    } else {
      return _i32(bpm * mbs) >> _bperMbNormbits;
    }
  }

  void _calcIframeTargetSize() {
    int target;
    if (oxcf.fixedQ >= 0) {
      target = _estimateBitsAtQ(
          _keyFrame, 0, mbs, keyFrameRateCorrectionFactor); // key_q unused
    } else if (currentVideoFrame == 0) {
      target = oxcf.startingBufferLevel ~/ 2;
      if (target > oxcf.targetBandwidth * 3 ~/ 2) {
        target = oxcf.targetBandwidth * 3 ~/ 2;
      }
    } else {
      final q = (frameFlags & _frameflagsKey) != 0 ? avgFrameQindex : niAvQi;
      const initialBoost = 32;
      int kfBoost;
      if (oxcf.numberOfLayers == 1) {
        kfBoost =
            math.max(initialBoost, _dtoi(_cround(2 * outputFramerate - 16)));
        if (kfBoost > 2000) kfBoost = 2000;
      } else {
        kfBoost = initialBoost;
      }
      kfBoost = kfBoost * _kfBoostQadjustment[q] ~/ 100;
      if (framesSinceKey < outputFramerate / 2) {
        kfBoost = _dtoi(kfBoost * framesSinceKey / (outputFramerate / 2));
      }
      if (kfBoost < 16) kfBoost = 16;
      target = ((16 + kfBoost) * perFrameBandwidth) >> 4;
      if (target > _intMax) target = _intMax;
    }
    if (oxcf.rcMaxIntraBitratePct != 0) {
      var product = perFrameBandwidth * oxcf.rcMaxIntraBitratePct;
      product ~/= 100;
      final maxRate = math.min(_intMax, product);
      if (target > maxRate) target = maxRate;
    }
    thisFrameTarget = _i32(target);
    if (pass != 2) activeWorstQuality = worstQuality;
  }

  void _calcGfParams() {
    final q = oxcf.fixedQ < 0 ? lastQ[_interFrame] : oxcf.fixedQ;
    var boost = 0;
    var gfFrameUsage = 0;
    final totMbs = recentRefFrameUsage[_intraFrame] +
        recentRefFrameUsage[_lastFrame] +
        recentRefFrameUsage[_goldenFrame] +
        recentRefFrameUsage[_altrefFrame];
    final pctGfActive = (100 * gfActiveCount) ~/ (mbRows * mbCols);
    if (totMbs != 0) {
      gfFrameUsage = (recentRefFrameUsage[_goldenFrame] +
              recentRefFrameUsage[_altrefFrame]) *
          100 ~/
          totMbs;
    }
    if (pctGfActive > gfFrameUsage) gfFrameUsage = pctGfActive;
    {
      boost = _gfBoostQadjustment[q];
      boost = boost *
          _gfIntraUsageAdjustment[
              thisFramePercentIntra < 15 ? thisFramePercentIntra : 14] ~/
          100;
      boost = boost * _gfAdjustTable[gfFrameUsage] ~/ 100;
    }
    if (sf.recodeLoop == 0) {
      if (compressorSpeed == 2) boost = boost ~/ 2;
    }
    if (boost > _kfGfBoostQlimits[q] && pass == 0) {
      boost = _kfGfBoostQlimits[q];
    } else if (boost < 110) {
      boost = 110;
    }
    lastBoost = boost;

    if (oxcf.fixedQ == -1) {
      framesTillGfUpdateDue = baselineGfInterval;
      if (lastBoost > 750) framesTillGfUpdateDue++;
      if (lastBoost > 1000) framesTillGfUpdateDue++;
      if (lastBoost > 1250) framesTillGfUpdateDue++;
      if (lastBoost >= 1500) framesTillGfUpdateDue++;
      if (_gfIntervalTable[gfFrameUsage] > framesTillGfUpdateDue) {
        framesTillGfUpdateDue = _gfIntervalTable[gfFrameUsage];
      }
      if (framesTillGfUpdateDue > maxGfInterval) {
        framesTillGfUpdateDue = maxGfInterval;
      }
    } else {
      framesTillGfUpdateDue = baselineGfInterval;
    }
    sourceAltRefPending = 0;
  }

  void _calcPframeTargetSize() {
    var minFrameTarget = 0;
    final oldPerFrameBandwidth = perFrameBandwidth;
    if (currentLayer > 0) {
      perFrameBandwidth = layerContext[currentLayer].avgFrameSizeForLayer;
    }
    if (minFrameTarget < perFrameBandwidth ~/ 4) {
      minFrameTarget = perFrameBandwidth ~/ 4;
    }

    if (refreshAltRefFrame != 0 && oxcf.numberOfLayers == 1) {
      // One pass: nothing.
    } else {
      int adjustment;
      if (kfOverspendBits > 0) {
        adjustment = kfBitrateAdjustment <= kfOverspendBits
            ? kfBitrateAdjustment
            : kfOverspendBits;
        if (adjustment > perFrameBandwidth - minFrameTarget) {
          adjustment = perFrameBandwidth - minFrameTarget;
        }
        kfOverspendBits -= adjustment;
        thisFrameTarget = perFrameBandwidth - adjustment;
        if (thisFrameTarget < minFrameTarget) thisFrameTarget = minFrameTarget;
      } else {
        thisFrameTarget = perFrameBandwidth;
      }

      if (gfOverspendBits > 0 && thisFrameTarget > minFrameTarget) {
        adjustment = nonGfBitrateAdjustment <= gfOverspendBits
            ? nonGfBitrateAdjustment
            : gfOverspendBits;
        if (adjustment > thisFrameTarget - minFrameTarget) {
          adjustment = thisFrameTarget - minFrameTarget;
        }
        gfOverspendBits -= adjustment;
        thisFrameTarget -= adjustment;
      }

      if (lastBoost > 150 &&
          framesTillGfUpdateDue > 0 &&
          currentGfInterval >= (_minGfInterval << 1)) {
        adjustment = (lastBoost - 100) >> 5;
        if (adjustment > 10) adjustment = 10;
        adjustment = _i32(thisFrameTarget * adjustment) ~/ 100;
        if (adjustment > thisFrameTarget - minFrameTarget) {
          adjustment = thisFrameTarget - minFrameTarget;
        }
        if (framesSinceGolden == (currentGfInterval >> 1)) {
          adjustment = _i32((currentGfInterval - 1) * adjustment);
          if (adjustment > _i32(10 * thisFrameTarget) ~/ 100) {
            adjustment = _i32(10 * thisFrameTarget) ~/ 100;
          }
          thisFrameTarget += adjustment;
        } else {
          thisFrameTarget -= adjustment;
        }
      }
    }

    if (thisFrameTarget < minFrameTarget) thisFrameTarget = minFrameTarget;
    if (refreshAltRefFrame == 0) interFrameTarget = thisFrameTarget;

    if (pass == 0) {
      if (bufferedMode != 0) {
        final onePercentBits = 1 + oxcf.optimalBufferLevel ~/ 100;
        if (bufferLevel < oxcf.optimalBufferLevel ||
            bitsOffTarget < oxcf.optimalBufferLevel) {
          var percentLow = 0;
          if (oxcf.endUsage == _usageStreamFromServer &&
              bufferLevel < oxcf.optimalBufferLevel) {
            percentLow =
                _i32((oxcf.optimalBufferLevel - bufferLevel) ~/ onePercentBits);
          } else if (bitsOffTarget < 0) {
            percentLow = _i32(100 * -bitsOffTarget ~/ (totalByteCount * 8));
          }
          if (percentLow > oxcf.underShootPct) {
            percentLow = oxcf.underShootPct;
          } else if (percentLow < 0) {
            percentLow = 0;
          }
          thisFrameTarget -= _i32((thisFrameTarget * percentLow) ~/ 200);

          if (autoWorstQ != 0 && niFrames > 150) {
            int criticalBufferLevel;
            if (oxcf.endUsage == _usageStreamFromServer) {
              criticalBufferLevel =
                  bufferLevel < bitsOffTarget ? bufferLevel : bitsOffTarget;
            } else {
              criticalBufferLevel = bitsOffTarget;
            }
            if (criticalBufferLevel < oxcf.optimalBufferLevel) {
              if (criticalBufferLevel > (oxcf.optimalBufferLevel >> 2)) {
                final qadjustmentRange = worstQuality - niAvQi;
                final aboveBase =
                    criticalBufferLevel - (oxcf.optimalBufferLevel >> 2);
                activeWorstQuality = worstQuality -
                    _i32((qadjustmentRange * aboveBase) ~/
                        (oxcf.optimalBufferLevel * 3 >> 2));
              } else {
                activeWorstQuality = worstQuality;
              }
            } else {
              activeWorstQuality = niAvQi;
            }
          } else {
            activeWorstQuality = worstQuality;
          }
        } else {
          var percentHigh = 0;
          var target = thisFrameTarget;
          if (oxcf.endUsage == _usageStreamFromServer &&
              bufferLevel > oxcf.optimalBufferLevel) {
            percentHigh =
                _i32((bufferLevel - oxcf.optimalBufferLevel) ~/ onePercentBits);
          } else if (bitsOffTarget > oxcf.optimalBufferLevel) {
            if (totalByteCount > 0) {
              percentHigh = _i32((100 * bitsOffTarget) ~/ (totalByteCount * 8));
            } else {
              percentHigh = oxcf.overShootPct;
            }
          }
          if (percentHigh > oxcf.overShootPct) {
            percentHigh = oxcf.overShootPct;
          } else if (percentHigh < 0) {
            percentHigh = 0;
          }
          target += (target * percentHigh) ~/ 200;
          if (target > _intMax) target = _intMax;
          thisFrameTarget = target;
          if (autoWorstQ != 0 && niFrames > 150) {
            activeWorstQuality = niAvQi;
          } else {
            activeWorstQuality = worstQuality;
          }
        }
        activeBestQuality = bestQuality;
        if (activeWorstQuality <= activeBestQuality) {
          activeWorstQuality = activeBestQuality + 1;
        }
        if (activeWorstQuality > 127) activeWorstQuality = 127;
      } else {
        activeWorstQuality = worstQuality;
      }
      if (oxcf.endUsage == _usageConstrainedQuality &&
          activeWorstQuality < cqTargetQuality) {
        activeWorstQuality = cqTargetQuality;
      }
    }

    if (dropFramesAllowed != 0 &&
        oxcf.endUsage == _usageStreamFromServer &&
        frameType != _keyFrame) {
      if (bufferLevel < 0) {
        dropFrame = 1;
        bitsOffTarget += avPerFrameBandwidth;
        if (bitsOffTarget > oxcf.maximumBufferSize) {
          bitsOffTarget = _i32(oxcf.maximumBufferSize);
        }
        bufferLevel = bitsOffTarget;
        if (oxcf.numberOfLayers > 1) {
          for (var i = currentLayer + 1; i < oxcf.numberOfLayers; ++i) {
            final lc = layerContext[i];
            lc.bitsOffTarget += _dtoi(lc.targetBandwidth / lc.framerate);
            if (lc.bitsOffTarget > lc.maximumBufferSize) {
              lc.bitsOffTarget = lc.maximumBufferSize;
            }
            lc.bufferLevel = lc.bitsOffTarget;
          }
        }
      }
    }

    if (oxcf.errorResilientMode == 0 &&
        framesTillGfUpdateDue == 0 &&
        dropFrame == 0) {
      if (gfUpdateOnepassCbr == 0) {
        final q = oxcf.fixedQ < 0 ? lastQ[_interFrame] : oxcf.fixedQ;
        var gfFrameUsage = 0;
        final totMbs = recentRefFrameUsage[_intraFrame] +
            recentRefFrameUsage[_lastFrame] +
            recentRefFrameUsage[_goldenFrame] +
            recentRefFrameUsage[_altrefFrame];
        final pctGfActive = (100 * gfActiveCount) ~/ (mbRows * mbCols);
        if (totMbs != 0) {
          gfFrameUsage = (recentRefFrameUsage[_goldenFrame] +
                  recentRefFrameUsage[_altrefFrame]) *
              100 ~/
              totMbs;
        }
        if (pctGfActive > gfFrameUsage) gfFrameUsage = pctGfActive;
        if (autoGold != 0) {
          if (pass == 0 && (thisFramePercentIntra < 15 || gfFrameUsage >= 5)) {
            refreshGoldenFrame = 1;
          }
        }
        if (refreshGoldenFrame == 1) {
          if (autoAdjustGoldQuantizer != 0) _calcGfParams();
          if (sourceAltRefActive == 0) {
            if (oxcf.fixedQ < 0) {
              var boost = lastBoost;
              final framesInSection = framesTillGfUpdateDue + 1;
              var allocationChunks = (framesInSection * 100) + (boost - 100);
              final bitsInSection = _i32(interFrameTarget * framesInSection);
              while (boost > 1000) {
                boost ~/= 2;
                allocationChunks ~/= 2;
              }
              if ((bitsInSection >> 7) > allocationChunks) {
                thisFrameTarget =
                    _i32(boost * (bitsInSection ~/ allocationChunks));
              } else {
                thisFrameTarget =
                    _i32(boost * bitsInSection) ~/ allocationChunks;
              }
            } else {
              thisFrameTarget =
                  _i32(_estimateBitsAtQ(1, q, mbs, 1.0) * lastBoost) ~/ 100;
            }
          } else {
            thisFrameTarget = 0;
          }
          currentGfInterval = framesTillGfUpdateDue;
        }
      } else {
        gfNoboostOnepassCbr = oxcf.gfCbrBoostPct <= 100 ? 1 : 0;
        baselineGfInterval = gfIntervalOnepassCbr;
        if (zeromvCount > (mbs >> 1)) {
          refreshGoldenFrame = 1;
          thisFrameTarget =
              _i32(thisFrameTarget * (100 + oxcf.gfCbrBoostPct)) ~/ 100;
        }
        framesTillGfUpdateDue = baselineGfInterval;
        currentGfInterval = framesTillGfUpdateDue;
      }
    }

    perFrameBandwidth = oldPerFrameBandwidth;
  }

  void updateRateCorrectionFactors(int dampVar) {
    final q = baseQindex;
    var correctionFactor = 100;
    double rateCorrectionFactor;
    double adjustmentLimit;
    var projectedSizeBasedOnQ = 0;

    if (frameType == _keyFrame) {
      rateCorrectionFactor = keyFrameRateCorrectionFactor;
    } else if (oxcf.numberOfLayers == 1 &&
        gfNoboostOnepassCbr == 0 &&
        (refreshAltRefFrame != 0 || refreshGoldenFrame != 0)) {
      rateCorrectionFactor = gfRateCorrectionFactor;
    } else {
      rateCorrectionFactor = this.rateCorrectionFactor;
    }

    projectedSizeBasedOnQ = _dtoi(
        ((.5 + rateCorrectionFactor * _bitsPerMb(frameType, q)) * mbs) /
            (1 << _bperMbNormbits));

    if (zbinOverQuant > 0) {
      var z = zbinOverQuant;
      var factor = 0.99;
      const factorAdjustment = 0.01 / 256.0;
      while (z > 0) {
        z--;
        projectedSizeBasedOnQ = _dtoi(factor * projectedSizeBasedOnQ);
        factor += factorAdjustment;
        if (factor >= 0.999) factor = 0.999;
      }
    }

    if (projectedSizeBasedOnQ > 0) {
      correctionFactor =
          _i32((100 * projectedFrameSize) ~/ projectedSizeBasedOnQ);
    }

    switch (dampVar) {
      case 0:
        adjustmentLimit = 0.75;
      case 1:
        adjustmentLimit = 0.375;
      default:
        adjustmentLimit = 0.25;
    }

    if (correctionFactor > 102) {
      correctionFactor =
          _dtoi(100.5 + ((correctionFactor - 100) * adjustmentLimit));
      rateCorrectionFactor = (rateCorrectionFactor * correctionFactor) / 100;
      if (rateCorrectionFactor > _maxBpbFactor) {
        rateCorrectionFactor = _maxBpbFactor;
      }
    } else if (correctionFactor < 99) {
      correctionFactor =
          _dtoi(100.5 - ((100 - correctionFactor) * adjustmentLimit));
      rateCorrectionFactor = (rateCorrectionFactor * correctionFactor) / 100;
      if (rateCorrectionFactor < _minBpbFactor) {
        rateCorrectionFactor = _minBpbFactor;
      }
    }

    if (frameType == _keyFrame) {
      keyFrameRateCorrectionFactor = rateCorrectionFactor;
    } else if (oxcf.numberOfLayers == 1 &&
        gfNoboostOnepassCbr == 0 &&
        (refreshAltRefFrame != 0 || refreshGoldenFrame != 0)) {
      gfRateCorrectionFactor = rateCorrectionFactor;
    } else {
      this.rateCorrectionFactor = rateCorrectionFactor;
    }
  }

  static int _limitQCbrInter(int lastQ, int currentQ) {
    const limitDown = 12;
    if (lastQ - currentQ > limitDown) return lastQ - limitDown;
    return currentQ;
  }

  /// vp8_regulate_q.
  int regulateQ(int targetBitsPerFrame) {
    var q = activeWorstQuality;
    if (forceMaxqp == 1) {
      activeWorstQuality = worstQuality;
      return worstQuality;
    }
    zbinOverQuant = 0;
    if (oxcf.fixedQ >= 0) {
      q = oxcf.fixedQ;
    } else {
      var lastError = _intMax;
      int targetBitsPerMb;
      int bitsPerMbAtThisQ;
      double correctionFactor;
      if (frameType == _keyFrame) {
        correctionFactor = keyFrameRateCorrectionFactor;
      } else if (oxcf.numberOfLayers == 1 &&
          gfNoboostOnepassCbr == 0 &&
          (refreshAltRefFrame != 0 || refreshGoldenFrame != 0)) {
        correctionFactor = gfRateCorrectionFactor;
      } else {
        correctionFactor = rateCorrectionFactor;
      }
      if (targetBitsPerFrame > (_intMax >> _bperMbNormbits)) {
        final temp = targetBitsPerFrame ~/ mbs;
        if (temp > (_intMax >> _bperMbNormbits)) {
          targetBitsPerMb = _intMax;
        } else {
          targetBitsPerMb = temp << _bperMbNormbits;
        }
      } else {
        targetBitsPerMb = (targetBitsPerFrame << _bperMbNormbits) ~/ mbs;
      }

      var i = activeBestQuality;
      do {
        bitsPerMbAtThisQ =
            _dtoi(.5 + correctionFactor * _bitsPerMb(frameType, i));
        if (bitsPerMbAtThisQ <= targetBitsPerMb) {
          if ((targetBitsPerMb - bitsPerMbAtThisQ) <= lastError) {
            q = i;
          } else {
            q = i - 1;
          }
          break;
        } else {
          lastError = bitsPerMbAtThisQ - targetBitsPerMb;
        }
      } while (++i <= activeWorstQuality);

      if (q >= _maxq) {
        int zbinOqmax;
        var factor = 0.99;
        const factorAdjustment = 0.01 / 256.0;
        if (frameType == _keyFrame) {
          zbinOqmax = 0;
        } else if (oxcf.numberOfLayers == 1 &&
            gfNoboostOnepassCbr == 0 &&
            (refreshAltRefFrame != 0 ||
                (refreshGoldenFrame != 0 && sourceAltRefActive == 0))) {
          zbinOqmax = 16;
        } else {
          zbinOqmax = _zbinOqMax;
        }
        while (zbinOverQuant < zbinOqmax) {
          zbinOverQuant++;
          if (zbinOverQuant > zbinOqmax) zbinOverQuant = zbinOqmax;
          bitsPerMbAtThisQ = _dtoi(factor * bitsPerMbAtThisQ);
          factor += factorAdjustment;
          if (factor >= 0.999) factor = 0.999;
          if (bitsPerMbAtThisQ <= targetBitsPerMb) break;
        }
      }
    }
    if (frameType != _keyFrame &&
        pass == 0 &&
        oxcf.endUsage == _usageStreamFromServer &&
        oxcf.screenContentMode != 0) {
      q = _limitQCbrInter(lastQ[1], q);
    }
    return q;
  }

  int _estimateKeyframeFrequency() {
    var avKeyFrameFrequency = 0;
    if (keyFrameCount == 1) {
      final keyFreq = oxcf.keyFreq > 0 ? oxcf.keyFreq : 1;
      avKeyFrameFrequency = 1 + outputFramerate.truncate() * 2;
      if (oxcf.autoKey != 0 && avKeyFrameFrequency > keyFreq) {
        avKeyFrameFrequency = keyFreq;
      }
      priorKeyFrameDistance[_keyFrameContext - 1] = avKeyFrameFrequency;
    } else {
      var totalWeight = 0;
      final lastKfInterval = framesSinceKey > 0 ? framesSinceKey : 1;
      for (var i = 0; i < _keyFrameContext; ++i) {
        if (i < _keyFrameContext - 1) {
          priorKeyFrameDistance[i] = priorKeyFrameDistance[i + 1];
        } else {
          priorKeyFrameDistance[i] = lastKfInterval;
        }
        avKeyFrameFrequency +=
            _priorKeyFrameWeight[i] * priorKeyFrameDistance[i];
        totalWeight += _priorKeyFrameWeight[i];
      }
      // Unsigned division in C.
      avKeyFrameFrequency = (avKeyFrameFrequency & 0xffffffff) ~/ totalWeight;
    }
    if (avKeyFrameFrequency == 0) avKeyFrameFrequency = 1;
    return avKeyFrameFrequency;
  }

  /// vp8_adjust_key_frame_context.
  void adjustKeyFrameContext() {
    if (pass != 2 && projectedFrameSize > perFrameBandwidth) {
      final overspend = projectedFrameSize - perFrameBandwidth;
      if (oxcf.numberOfLayers > 1) {
        kfOverspendBits += overspend;
      } else {
        kfOverspendBits += overspend * 7 ~/ 8;
        gfOverspendBits += overspend * 1 ~/ 8;
      }
      kfBitrateAdjustment = kfOverspendBits ~/ _estimateKeyframeFrequency();
    }
    framesSinceKey = 0;
    keyFrameCount++;
  }

  /// vp8_compute_frame_size_bounds: returns (under, over).
  (int, int) computeFrameSizeBounds() {
    if (oxcf.fixedQ >= 0) return (0, _intMax);
    final t = thisFrameTarget;
    int over, under;
    if (frameType == _keyFrame) {
      over = t * 9 ~/ 8;
      under = t * 7 ~/ 8;
    } else if (oxcf.numberOfLayers > 1 ||
        refreshAltRefFrame != 0 ||
        refreshGoldenFrame != 0) {
      over = t * 9 ~/ 8;
      under = t * 7 ~/ 8;
    } else if (oxcf.endUsage == _usageStreamFromServer) {
      if (bufferLevel >=
          ((oxcf.optimalBufferLevel + oxcf.maximumBufferSize) >> 1)) {
        over = t * 12 ~/ 8;
        under = t * 6 ~/ 8;
      } else if (bufferLevel <= (oxcf.optimalBufferLevel >> 1)) {
        over = t * 10 ~/ 8;
        under = t * 4 ~/ 8;
      } else {
        over = t * 11 ~/ 8;
        under = t * 5 ~/ 8;
      }
    } else if (oxcf.endUsage == _usageConstrainedQuality) {
      over = t * 11 ~/ 8;
      under = t * 2 ~/ 8;
    } else {
      over = t * 11 ~/ 8;
      under = t * 5 ~/ 8;
    }
    over += 200;
    under -= 200;
    if (under < 0) under = 0;
    if (under > _intMax) under = _intMax;
    if (over > _intMax) over = _intMax;
    return (under, over);
  }

  /// vp8_pick_frame_size: false means drop the frame.
  bool pickFrameSize() {
    if (frameType == _keyFrame) {
      _calcIframeTargetSize();
    } else {
      _calcPframeTargetSize();
      if (dropFrame != 0) {
        dropFrame = 0;
        return false;
      }
    }
    return true;
  }

  /// vp8_drop_encodedframe_overshoot.
  bool dropEncodedFrameOvershoot(int q) {
    if (frameType != _keyFrame &&
        (oxcf.screenContentMode == 2 ||
            (dropFramesAllowed != 0 &&
                (rateCorrectionFactor < (8.0 * _minBpbFactor) &&
                    framesSinceLastDropOvershoot > framerate.truncate())))) {
      final threshQp = 3 * worstQuality >> 2;
      var threshRate = 2 * (avPerFrameBandwidth >> 3);
      const threshPredErrMb = 200 << 4;
      final predErrMb = _i32(predictionError ~/ mbs);
      if (dropFramesAllowed != 0 && predErrMb > (threshPredErrMb << 4)) {
        threshRate = threshRate >> 3;
      }
      if (q < threshQp &&
          projectedFrameSize > threshRate &&
          predErrMb > threshPredErrMb &&
          predErrMb > 2 * lastPredErrMb) {
        int targetBitsPerMb;
        final targetSize = avPerFrameBandwidth;
        forceMaxqp = 1;
        bufferLevel = oxcf.optimalBufferLevel;
        bitsOffTarget = oxcf.optimalBufferLevel;
        if (targetSize > (_intMax >> _bperMbNormbits)) {
          final temp = targetSize ~/ mbs;
          if (temp > (_intMax >> _bperMbNormbits)) {
            targetBitsPerMb = _intMax;
          } else {
            targetBitsPerMb = temp << _bperMbNormbits;
          }
        } else {
          targetBitsPerMb = (targetSize << _bperMbNormbits) ~/ mbs;
        }
        final newCorrectionFactor =
            targetBitsPerMb / _bitsPerMbTab[128 + worstQuality];
        if (newCorrectionFactor > rateCorrectionFactor) {
          rateCorrectionFactor =
              math.min(2.0 * rateCorrectionFactor, newCorrectionFactor);
        }
        if (rateCorrectionFactor > _maxBpbFactor) {
          rateCorrectionFactor = _maxBpbFactor;
        }
        currentVideoFrame++;
        framesSinceKey++;
        temporalPatternCounter++;
        framesSinceLastDropOvershoot = 0;
        if (oxcf.numberOfLayers > 1) {
          for (var i = 0; i < oxcf.numberOfLayers; ++i) {
            final lc = layerContext[i];
            lc.forceMaxqp = 1;
            lc.framesSinceLastDropOvershoot = 0;
            lc.rateCorrectionFactor = rateCorrectionFactor;
          }
        }
        return true;
      }
      forceMaxqp = 0;
      framesSinceLastDropOvershoot++;
      return false;
    }
    forceMaxqp = 0;
    framesSinceLastDropOvershoot++;
    return false;
  }
}
