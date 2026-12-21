part of '../encoder.dart';

/// Rate control: port of vp9/encoder/vp9_ratectrl.c (one-pass CBR/VBR).
extension _RateCtrl on _Enc {
  static final Int32List _kfLowMotionMinq = Int32List(256);
  static final Int32List _kfHighMotionMinq = Int32List(256);
  static final Int32List _arfgfLowMotionMinq = Int32List(256);
  static final Int32List _arfgfHighMotionMinq = Int32List(256);
  static final Int32List _interMinq = Int32List(256);
  static final Int32List _rtcMinq = Int32List(256);
  static bool _minqInit = false;

  static const int _gfHigh = 2000, _gfLow = 400, _kfHigh = 4800, _kfLow = 300;

  /// vp9_convert_qindex_to_q.
  static double qindexToQ(int qindex) => vp9AcQuant(qindex, 0) / 4.0;

  static int _getMinqIndex(double maxq, double x3, double x2, double x1) {
    final minqtarget = math.min(((x3 * maxq + x2) * maxq + x1) * maxq, maxq);
    if (minqtarget <= 2.0) return 0;
    for (var i = 0; i < 256; i++) {
      if (minqtarget <= qindexToQ(i)) return i;
    }
    return 255;
  }

  /// vp9_rc_init_minq_luts.
  static void initMinqLuts() {
    if (_minqInit) return;
    _minqInit = true;
    for (var i = 0; i < 256; i++) {
      final maxq = qindexToQ(i);
      _kfLowMotionMinq[i] = _getMinqIndex(maxq, 0.000001, -0.0004, 0.150);
      _kfHighMotionMinq[i] = _getMinqIndex(maxq, 0.0000021, -0.00125, 0.45);
      _arfgfLowMotionMinq[i] = _getMinqIndex(maxq, 0.0000015, -0.0009, 0.30);
      _interMinq[i] = _getMinqIndex(maxq, 0.00000271, -0.00113, 0.70);
      _arfgfHighMotionMinq[i] = _getMinqIndex(maxq, 0.0000021, -0.00125, 0.55);
      _rtcMinq[i] = _getMinqIndex(maxq, 0.00000271, -0.00113, 0.70);
    }
  }

  /// vp9_rc_bits_per_mb.
  static int bitsPerMb(int frameType, int qindex, double correctionFactor) {
    final q = qindexToQ(qindex);
    var enumerator = frameType == keyFrame ? 2700000 : 1800000;
    enumerator += (enumerator * q).toInt() >> 12;
    return (enumerator * correctionFactor / q).toInt();
  }

  /// vp9_estimate_bits_at_q.
  static int estimateBitsAtQ(
      int frameType, int q, int mbs, double correctionFactor) {
    final bpm = bitsPerMb(frameType, q, correctionFactor);
    return _imax(_frameOverheadBits,
        ((bpm * mbs) & 0xffffffffffffffff) >> _bperMbNormbits);
  }

  /// vp9_rc_clamp_pframe_target_size.
  int _clampPframeTargetSize(int target) {
    final minFrameTarget =
        _imax(rc.minFrameBandwidth, rc.avgFrameBandwidth >> 5);
    if (target < minFrameTarget) target = minFrameTarget;
    if (refreshGoldenFrame && rc.isSrcFrameAltRef != 0) {
      target = minFrameTarget;
    }
    if (target > rc.maxFrameBandwidth) target = rc.maxFrameBandwidth;
    return target;
  }

  /// vp9_rc_clamp_iframe_target_size.
  int _clampIframeTargetSize(int target) {
    if (cfg.maxIntraBitratePct != 0) {
      final maxRate = rc.avgFrameBandwidth * cfg.maxIntraBitratePct ~/ 100;
      target = _imin(target, maxRate);
    }
    if (target > rc.maxFrameBandwidth) target = rc.maxFrameBandwidth;
    return target;
  }

  /// vp9_update_buffer_level_preencode.
  void _updateBufferLevelPreencode() {
    rc.bitsOffTarget += rc.avgFrameBandwidth;
    rc.bitsOffTarget = _imin(rc.bitsOffTarget, rc.maximumBufferSize);
    rc.bufferLevel = rc.bitsOffTarget;
  }

  /// update_buffer_level_postencode.
  void _updateBufferLevelPostencode(int encodedFrameSize) {
    rc.bitsOffTarget -= encodedFrameSize;
    rc.bitsOffTarget = _imin(rc.bitsOffTarget, rc.maximumBufferSize);
    rc.bufferLevel = rc.bitsOffTarget;
  }

  static int _defaultMinGfInterval(int width, int height, double fr) {
    const factorSafe = 3840 * 2160 * 20.0;
    final factor = width * height * fr;
    final defaultInterval =
        _clampI((fr * 0.125).round(), _minGfInterval, _maxGfInterval);
    if (factor <= factorSafe) return defaultInterval;
    return _imax(
        defaultInterval, (_minGfInterval * factor / factorSafe).round());
  }

  static int _defaultMaxGfInterval(double fr, int minGfInterval) {
    var interval = _imin(_maxGfInterval, (fr * 0.75).round());
    interval += (interval & 0x01);
    return _imax(interval, minGfInterval);
  }

  /// vp9_rc_init.
  void _rcInit() {
    initMinqLuts();
    if (cbr) {
      rc.avgFrameQindexKey = worstAllowedQ;
      rc.avgFrameQindexInter = worstAllowedQ;
    } else {
      rc.avgFrameQindexKey = (worstAllowedQ + bestAllowedQ) ~/ 2;
      rc.avgFrameQindexInter = (worstAllowedQ + bestAllowedQ) ~/ 2;
    }
    rc.lastQKey = bestAllowedQ;
    rc.lastQInter = worstAllowedQ;
    rc.bufferLevel = rc.startingBufferLevel;
    rc.bitsOffTarget = rc.startingBufferLevel;
    rc.rollingTargetBits = rc.avgFrameBandwidth;
    rc.rollingActualBits = rc.avgFrameBandwidth;
    rc.longRollingTargetBits = rc.avgFrameBandwidth;
    rc.longRollingActualBits = rc.avgFrameBandwidth;
    rc.totalActualBits = 0;
    rc.totalTargetBits = 0;
    rc.totalTargetVsActual = 0;
    rc.avgFrameLowMotion = 0;
    rc.countLastSceneChange = 0;
    rc.afRatioOnepassVbr = 10;
    rc.highSourceSad = 0;
    rc.resetHighSourceSad = 0;
    rc.highNumBlocksWithMotion = 0;
    rc.hybridIntraSceneChange = 0;
    rc.reEncodeMaxqSceneChange = 0;
    rc.altRefGfGroup = 0;
    rc.lastFrameIsSrcAltref = 0;
    rc.avgSourceSad.fillRange(0, 25, 0);
    rc.framesToKey = 0;
    rc.framesSinceKey = 8;
    rc.thisKeyFrameForced = 0;
    rc.nextKeyFrameForced = 0;
    rc.sourceAltRefPending = 0;
    rc.sourceAltRefActive = 0;
    rc.framesTillGfUpdateDue = 0;
    rc.constrainGfKeyFreqOnepassVbr = 1;
    rc.niAvQi = worstAllowedQ;
    rc.niTotQi = 0;
    rc.niFrames = 0;
    rc.totQ = 0.0;
    rc.avgQ = qindexToQ(worstAllowedQ);
    for (var i = 0; i < 5; ++i) {
      rc.rateCorrectionFactors[i] = 1.0;
      rc.dampedAdjustment[i] = 0;
    }
    rc.minGfInterval =
        _defaultMinGfInterval(cfg.width, cfg.height, initFramerate);
    rc.maxGfInterval = _defaultMaxGfInterval(initFramerate, rc.minGfInterval);
    rc.baselineGfInterval = (rc.minGfInterval + rc.maxGfInterval) ~/ 2;
    rc.staticSceneMaxGfInterval = _maxStaticGfGroupLength;
    rc.forceMaxQ = 0;
    rc.lastPostEncodeDroppedSceneChange = 0;
  }

  /// vp9_rc_update_framerate (+ vp9_rc_set_gf_interval_range).
  void _rcUpdateFramerate() {
    rc.avgFrameBandwidth =
        _clampI((targetBandwidth / framerate).round(), -_intMax - 1, _intMax);
    // two_pass_vbrmin_section is 0.
    rc.minFrameBandwidth = _frameOverheadBits;
    final vbrMaxBits = _imin(rc.avgFrameBandwidth * 2000 ~/ 100, _intMax);
    rc.maxFrameBandwidth =
        _imax(_imax(mbs * _maxMbRate, _maxrate1080p), vbrMaxBits);
    rc.maxGfInterval = 0;
    rc.minGfInterval = 0;
    rc.minGfInterval = _defaultMinGfInterval(cm.width, cm.height, framerate);
    rc.maxGfInterval = _defaultMaxGfInterval(framerate, rc.minGfInterval);
    rc.staticSceneMaxGfInterval = _maxStaticGfGroupLength;
    if (rc.maxGfInterval > rc.staticSceneMaxGfInterval) {
      rc.maxGfInterval = rc.staticSceneMaxGfInterval;
    }
    rc.minGfInterval = _imin(rc.minGfInterval, rc.maxGfInterval);
  }

  /// vp9_test_drop.
  bool _testDrop() {
    final dropMarkThresh = cfg.dropFrameThreshold;
    if (dropMarkThresh == 0) return false;
    if (rc.bufferLevel < 0) return true;
    final dropMark = dropMarkThresh * rc.optimalBufferLevel ~/ 100;
    if (rc.bufferLevel > dropMark && rc.decimationFactor > 0) {
      --rc.decimationFactor;
    } else if (rc.bufferLevel <= dropMark && rc.decimationFactor == 0) {
      rc.decimationFactor = 1;
    }
    if (rc.decimationFactor > 0) {
      if (rc.decimationCount > 0) {
        --rc.decimationCount;
        return true;
      } else {
        rc.decimationCount = rc.decimationFactor;
        return false;
      }
    } else {
      rc.decimationCount = 0;
      return false;
    }
  }

  /// vp9_rc_drop_frame.
  bool _rcDropFrame() {
    if (_testDrop()) {
      _rcPostencodeUpdateDropFrame();
      lastFrameDropped = 1;
      return true;
    }
    return false;
  }

  /// vp9_rc_postencode_update_drop_frame.
  void _rcPostencodeUpdateDropFrame() {
    cm.currentVideoFrame++;
    rc.framesSinceKey++;
    rc.framesToKey--;
    rc.rc2Frame = 0;
    rc.rc1Frame = 0;
    rc.lastAvgFrameBandwidth = rc.avgFrameBandwidth;
    rc.lastQInter = cm.baseQindex;
    deadlineModePreviousFrame = mode;
  }

  /// adjust_q_cbr.
  int _adjustQCbr(int q) {
    if (rc.resetHighSourceSad == 0 &&
        rc.rc1Frame * rc.rc2Frame == -1 &&
        rc.q1Frame != rc.q2Frame) {
      final qclamp = _clampI(
          q, _imin(rc.q1Frame, rc.q2Frame), _imax(rc.q1Frame, rc.q2Frame));
      if (rc.rc1Frame == -1 && q > qclamp) {
        q = (q + qclamp) >> 1;
      } else {
        q = qclamp;
      }
    }
    return _imax(_imin(q, rc.worstQuality), rc.bestQuality);
  }

  double _getRateCorrectionFactor() {
    double rcf;
    if (cm.frameIsIntraOnly) {
      rcf = rc.rateCorrectionFactors[_kfStd];
    } else if ((refreshAltRefFrame || refreshGoldenFrame) &&
        rc.isSrcFrameAltRef == 0 &&
        !cbr) {
      rcf = rc.rateCorrectionFactors[_gfArfStd];
    } else {
      rcf = rc.rateCorrectionFactors[_interNormal];
    }
    rcf *= 1.0; // rcf_mult[UNSCALED]
    return rcf < _minBpbFactor
        ? _minBpbFactor
        : (rcf > _maxBpbFactor ? _maxBpbFactor : rcf);
  }

  void _setRateCorrectionFactor(double factor) {
    factor /= 1.0;
    factor = factor < _minBpbFactor
        ? _minBpbFactor
        : (factor > _maxBpbFactor ? _maxBpbFactor : factor);
    if (cm.frameIsIntraOnly) {
      rc.rateCorrectionFactors[_kfStd] = factor;
    } else if ((refreshAltRefFrame || refreshGoldenFrame) &&
        rc.isSrcFrameAltRef == 0 &&
        !cbr) {
      rc.rateCorrectionFactors[_gfArfStd] = factor;
    } else {
      rc.rateCorrectionFactors[_interNormal] = factor;
    }
  }

  /// vp9_rc_update_rate_correction_factors.
  void _rcUpdateRateCorrectionFactors() {
    var correctionFactor = 100;
    var rateCorrectionFactor = _getRateCorrectionFactor();
    const rfLvl = 0; // twopass.gf_group.rf_level[0] (INTER_NORMAL)
    int projectedSizeBasedOnQ;
    if (rc.isSrcFrameAltRef != 0) return;
    if (aqMode == 3 && cm.seg.enabled) {
      projectedSizeBasedOnQ =
          _cyclicRefreshEstimateBitsAtQ(rateCorrectionFactor);
    } else {
      final frameType = cm.intraOnly ? keyFrame : cm.frameType;
      projectedSizeBasedOnQ =
          estimateBitsAtQ(frameType, cm.baseQindex, mbs, rateCorrectionFactor);
    }
    if (projectedSizeBasedOnQ > _frameOverheadBits) {
      correctionFactor = (100 * rc.projectedFrameSize) ~/ projectedSizeBasedOnQ;
    }
    double adjustmentLimit;
    if (rc.dampedAdjustment[rfLvl] == 0) {
      adjustmentLimit = 1.0;
      rc.dampedAdjustment[rfLvl] = 1;
    } else {
      adjustmentLimit = 0.25 +
          0.5 *
              math.min(
                  1.0, (math.log(0.01 * correctionFactor) / math.ln10).abs());
    }
    rc.q2Frame = rc.q1Frame;
    rc.q1Frame = cm.baseQindex;
    rc.rc2Frame = rc.rc1Frame;
    if (correctionFactor > 110) {
      rc.rc1Frame = -1;
    } else if (correctionFactor < 90) {
      rc.rc1Frame = 1;
    } else {
      rc.rc1Frame = 0;
    }
    if (rc.rc1Frame == -1 && rc.rc2Frame == 1 && correctionFactor > 1000) {
      rc.rc2Frame = 0;
    }
    if (correctionFactor > 102) {
      correctionFactor =
          (100 + ((correctionFactor - 100) * adjustmentLimit)).toInt();
      rateCorrectionFactor = (rateCorrectionFactor * correctionFactor) / 100;
      if (rateCorrectionFactor > _maxBpbFactor) {
        rateCorrectionFactor = _maxBpbFactor;
      }
    } else if (correctionFactor < 99) {
      correctionFactor =
          (100 - ((100 - correctionFactor) * adjustmentLimit)).toInt();
      rateCorrectionFactor = (rateCorrectionFactor * correctionFactor) / 100;
      if (rateCorrectionFactor < _minBpbFactor) {
        rateCorrectionFactor = _minBpbFactor;
      }
    }
    _setRateCorrectionFactor(rateCorrectionFactor);
  }

  /// vp9_rc_regulate_q.
  int _rcRegulateQ(
      int targetBitsPerFrame, int activeBestQuality, int activeWorstQuality) {
    var q = activeWorstQuality;
    var lastError = _intMax;
    final correctionFactor = _getRateCorrectionFactor();
    final targetBitsPerMb = (targetBitsPerFrame << _bperMbNormbits) ~/ mbs;
    var i = activeBestQuality;
    do {
      int bitsPerMbAtThisQ;
      if (aqMode == 3 && cr.applyCyclicRefresh != 0) {
        bitsPerMbAtThisQ = _cyclicRefreshRcBitsPerMb(i, correctionFactor);
      } else {
        final frameType = cm.intraOnly ? keyFrame : cm.frameType;
        bitsPerMbAtThisQ = bitsPerMb(frameType, i, correctionFactor);
      }
      final diffBits =
          _clampI(targetBitsPerMb - bitsPerMbAtThisQ, -_intMax, _intMax);
      if (bitsPerMbAtThisQ <= targetBitsPerMb) {
        if (diffBits <= lastError) {
          q = i;
        } else {
          q = i - 1;
        }
        break;
      } else {
        lastError = -diffBits;
      }
    } while (++i <= activeWorstQuality);
    if (cbr) return _adjustQCbr(q);
    return q;
  }

  static int _getActiveQuality(
      int q, int gfuBoost, int low, int high, Int32List lowM, Int32List highM) {
    if (gfuBoost > high) {
      return lowM[q];
    } else if (gfuBoost < low) {
      return highM[q];
    } else {
      final gap = high - low;
      final offset = high - gfuBoost;
      final qdiff = highM[q] - lowM[q];
      final adjustment = ((offset * qdiff) + (gap >> 1)) ~/ gap;
      return lowM[q] + adjustment;
    }
  }

  int _getKfActiveQuality(int q) => _getActiveQuality(
      q, rc.kfBoost, _kfLow, _kfHigh, _kfLowMotionMinq, _kfHighMotionMinq);

  int _getGfActiveQuality(int q) => _getActiveQuality(q, rc.gfuBoost, _gfLow,
      _gfHigh, _arfgfLowMotionMinq, _arfgfHighMotionMinq);

  /// calc_active_worst_quality_one_pass_vbr.
  int _calcActiveWorstQualityOnePassVbr() {
    final currFrame = cm.currentVideoFrame;
    int activeWorstQuality;
    if (cm.frameType == keyFrame) {
      activeWorstQuality = currFrame == 0 ? rc.worstQuality : rc.lastQKey << 1;
    } else {
      if (rc.isSrcFrameAltRef == 0 &&
          (refreshGoldenFrame || refreshAltRefFrame)) {
        activeWorstQuality =
            currFrame == 1 ? rc.lastQKey * 5 >> 2 : rc.lastQInter * 100 ~/ 100;
      } else {
        activeWorstQuality = currFrame == 1
            ? rc.lastQKey << 1
            : rc.avgFrameQindexInter * 150 ~/ 100;
      }
    }
    return _imin(activeWorstQuality, rc.worstQuality);
  }

  /// calc_active_worst_quality_one_pass_cbr.
  int _calcActiveWorstQualityOnePassCbr() {
    final criticalLevel = rc.optimalBufferLevel >> 3;
    var adjustment = 0;
    const numFramesWeightKey = 5;
    if (cm.frameIsIntraOnly ||
        rc.resetHighSourceSad != 0 ||
        rc.forceMaxQ != 0) {
      return rc.worstQuality;
    }
    final ambientQp = cm.currentVideoFrame < numFramesWeightKey
        ? _imin(rc.avgFrameQindexInter, rc.avgFrameQindexKey)
        : rc.avgFrameQindexInter;
    var activeWorstQuality = _imin(rc.worstQuality, (ambientQp * 5) >> 2);
    if (rc.bufferLevel > rc.optimalBufferLevel) {
      final maxAdjustmentDown = activeWorstQuality ~/ 3;
      if (maxAdjustmentDown != 0) {
        final buffLvlStep =
            (rc.maximumBufferSize - rc.optimalBufferLevel) ~/ maxAdjustmentDown;
        if (buffLvlStep != 0) {
          adjustment = (rc.bufferLevel - rc.optimalBufferLevel) ~/ buffLvlStep;
        }
        activeWorstQuality -= adjustment;
      }
    } else if (rc.bufferLevel > criticalLevel) {
      if (criticalLevel != 0) {
        final buffLvlStep = rc.optimalBufferLevel - criticalLevel;
        if (buffLvlStep != 0) {
          adjustment = (rc.worstQuality - ambientQp) *
              (rc.optimalBufferLevel - rc.bufferLevel) ~/
              buffLvlStep;
        }
        activeWorstQuality = ambientQp + adjustment;
      }
    } else {
      activeWorstQuality = rc.worstQuality;
    }
    return activeWorstQuality;
  }

  /// vp9_compute_qdelta.
  int _computeQdelta(double qstart, double qtarget) {
    var startIndex = rc.worstQuality;
    var targetIndex = rc.worstQuality;
    for (var i = rc.bestQuality; i < rc.worstQuality; ++i) {
      startIndex = i;
      if (qindexToQ(i) >= qstart) break;
    }
    for (var i = rc.bestQuality; i < rc.worstQuality; ++i) {
      targetIndex = i;
      if (qindexToQ(i) >= qtarget) break;
    }
    return targetIndex - startIndex;
  }

  /// vp9_compute_qdelta_by_rate.
  int _computeQdeltaByRate(int frameType, int qindex, double rateTargetRatio) {
    var targetIndex = rc.worstQuality;
    final baseBitsPerMb = bitsPerMb(frameType, qindex, 1.0);
    final targetBitsPerMb = (rateTargetRatio * baseBitsPerMb).toInt();
    for (var i = rc.bestQuality; i < rc.worstQuality; ++i) {
      if (bitsPerMb(frameType, i, 1.0) <= targetBitsPerMb) {
        targetIndex = i;
        break;
      }
    }
    return targetIndex - qindex;
  }

  /// rc_pick_q_and_bounds_one_pass_cbr. Returns q; bounds in [_qBounds].
  int _rcPickQAndBoundsOnePassCbr() {
    int activeBestQuality;
    var activeWorstQuality = _calcActiveWorstQualityOnePassCbr();
    int q;
    if (cm.frameIsIntraOnly) {
      activeBestQuality = rc.bestQuality;
      if (rc.thisKeyFrameForced != 0) {
        final qindex = rc.lastBoostedQindex;
        final lastBoostedQ = qindexToQ(qindex);
        final deltaQindex = _computeQdelta(lastBoostedQ, lastBoostedQ * 0.75);
        activeBestQuality = _imax(qindex + deltaQindex, rc.bestQuality);
      } else if (cm.currentVideoFrame > 0) {
        var qAdjFactor = 1.0;
        activeBestQuality = _getKfActiveQuality(rc.avgFrameQindexKey);
        if (cm.width * cm.height <= 352 * 288) qAdjFactor -= 0.25;
        final qVal = qindexToQ(activeBestQuality);
        activeBestQuality += _computeQdelta(qVal, qVal * qAdjFactor);
      }
    } else {
      if (cm.currentVideoFrame > 1) {
        if (rc.avgFrameQindexInter < activeWorstQuality) {
          activeBestQuality = _rtcMinq[rc.avgFrameQindexInter];
        } else {
          activeBestQuality = _rtcMinq[activeWorstQuality];
        }
      } else {
        if (rc.avgFrameQindexKey < activeWorstQuality) {
          activeBestQuality = _rtcMinq[rc.avgFrameQindexKey];
        } else {
          activeBestQuality = _rtcMinq[activeWorstQuality];
        }
      }
    }
    activeBestQuality =
        _clampI(activeBestQuality, rc.bestQuality, rc.worstQuality);
    activeWorstQuality =
        _clampI(activeWorstQuality, activeBestQuality, rc.worstQuality);
    _qTop = activeWorstQuality;
    _qBottom = activeBestQuality;
    if (cm.frameIsIntraOnly && rc.thisKeyFrameForced != 0) {
      q = rc.lastBoostedQindex;
    } else {
      q = _rcRegulateQ(
          rc.thisFrameTarget, activeBestQuality, activeWorstQuality);
      if (q > _qTop) {
        if (rc.thisFrameTarget >= rc.maxFrameBandwidth) {
          _qTop = q;
        } else {
          q = _qTop;
        }
      }
    }
    return q;
  }

  /// rc_pick_q_and_bounds_one_pass_vbr.
  int _rcPickQAndBoundsOnePassVbr() {
    int activeBestQuality;
    var activeWorstQuality = _calcActiveWorstQualityOnePassVbr();
    int q;
    if (cm.frameIsIntraOnly) {
      if (rc.thisKeyFrameForced != 0) {
        final qindex = rc.lastBoostedQindex;
        final lastBoostedQ = qindexToQ(qindex);
        final deltaQindex = _computeQdelta(lastBoostedQ, lastBoostedQ * 0.75);
        activeBestQuality = _imax(qindex + deltaQindex, rc.bestQuality);
      } else {
        var qAdjFactor = 1.0;
        activeBestQuality = _getKfActiveQuality(rc.avgFrameQindexKey);
        if (cm.width * cm.height <= 352 * 288) qAdjFactor -= 0.25;
        final qVal = qindexToQ(activeBestQuality);
        activeBestQuality += _computeQdelta(qVal, qVal * qAdjFactor);
      }
    } else if (rc.isSrcFrameAltRef == 0 &&
        (refreshGoldenFrame || refreshAltRefFrame)) {
      if (rc.framesSinceKey > 1) {
        q = rc.avgFrameQindexInter < activeWorstQuality
            ? rc.avgFrameQindexInter
            : activeWorstQuality;
      } else {
        q = rc.avgFrameQindexKey;
      }
      activeBestQuality = _getGfActiveQuality(q);
    } else {
      if (cm.currentVideoFrame > 1) {
        q = _imin(rc.avgFrameQindexInter, activeWorstQuality);
        activeBestQuality = _interMinq[q];
      } else {
        activeBestQuality = _interMinq[rc.avgFrameQindexKey];
      }
    }
    activeBestQuality =
        _clampI(activeBestQuality, rc.bestQuality, rc.worstQuality);
    activeWorstQuality =
        _clampI(activeWorstQuality, activeBestQuality, rc.worstQuality);
    _qTop = activeWorstQuality;
    _qBottom = activeBestQuality;
    {
      var qdelta = 0;
      if (cm.frameType == keyFrame &&
          rc.thisKeyFrameForced == 0 &&
          cm.currentVideoFrame != 0) {
        qdelta = _computeQdeltaByRate(cm.frameType, activeWorstQuality, 2.0);
      } else if (rc.isSrcFrameAltRef == 0 &&
          (refreshGoldenFrame || refreshAltRefFrame)) {
        qdelta = _computeQdeltaByRate(cm.frameType, activeWorstQuality, 1.75);
      }
      if (rc.highSourceSad != 0 && sf.useAltrefOnepass != 0) qdelta = 0;
      _qTop = activeWorstQuality + qdelta;
      _qTop = _qTop > _qBottom ? _qTop : _qBottom;
    }
    if (cm.frameType == keyFrame && rc.thisKeyFrameForced != 0) {
      q = rc.lastBoostedQindex;
    } else {
      q = _rcRegulateQ(
          rc.thisFrameTarget, activeBestQuality, activeWorstQuality);
      const qpThresh = 32;
      final bitrateErr = (framerate *
              (rc.bufferLevel - rc.startingBufferLevel - rc.avgFrameBandwidth) /
              (cm.currentVideoFrame + 1))
          .toInt();
      if (bitrateErr ~/ 1000 < -10 &&
          qpThresh < rc.worstQuality &&
          (q < qpThresh || _qTop < qpThresh)) {
        q = qpThresh;
        _qTop = _imax(_qTop, q);
      }
      if (q > _qTop) {
        if (rc.thisFrameTarget >= rc.maxFrameBandwidth) {
          _qTop = q;
        } else {
          q = _qTop;
        }
      }
    }
    return q;
  }

  /// vp9_rc_pick_q_and_bounds.
  int _rcPickQAndBounds() {
    var q = cbr ? _rcPickQAndBoundsOnePassCbr() : _rcPickQAndBoundsOnePassVbr();
    if (sf.useNonrdPickMode != 0) {
      if (sf.forceFrameBoost == 1) q -= sf.maxDeltaQindex;
      if (q < _qBottom) {
        _qBottom = q;
      } else if (q > _qTop) {
        _qTop = q;
      }
    }
    return q;
  }

  /// vp9_rc_set_frame_target.
  void _rcSetFrameTarget(int target) {
    rc.thisFrameTarget = target;
    final sb64TargetRate =
        (rc.thisFrameTarget * 64 * 64) ~/ (cm.width * cm.height);
    rc.sb64TargetRate = _imin(sb64TargetRate, _intMax);
  }

  void _updateGoldenFrameStats() {
    if (refreshGoldenFrame) {
      rc.framesSinceGolden = 0;
      if (rc.sourceAltRefPending == 0) rc.sourceAltRefActive = 0;
      if (rc.framesTillGfUpdateDue > 0) rc.framesTillGfUpdateDue--;
    } else if (!refreshAltRefFrame) {
      if (rc.framesTillGfUpdateDue > 0) rc.framesTillGfUpdateDue--;
      rc.framesSinceGolden++;
    }
  }

  /// vp9_compute_frame_low_motion.
  void _computeFrameLowMotion() {
    var cntZeromv = 0;
    for (var r = 0; r < cm.miRows; r++) {
      for (var c = 0; c < cm.miCols; c++) {
        final mi = miGrid[miBase + r * miStride + c]!;
        if (mi.ref0 == lastFrame &&
            _iabs(mi.mv[0]) < 16 &&
            _iabs(mi.mv[1]) < 16) {
          cntZeromv++;
        }
      }
    }
    cntZeromv = 100 * cntZeromv ~/ (cm.miRows * cm.miCols);
    rc.avgFrameLowMotion = (3 * rc.avgFrameLowMotion + cntZeromv) >> 2;
  }

  /// vp9_rc_postencode_update.
  void _rcPostencodeUpdate(int bytesUsed) {
    final qindex = cm.baseQindex;
    rc.projectedFrameSize = bytesUsed << 3;
    _rcUpdateRateCorrectionFactors();
    if (cm.frameIsIntraOnly) {
      rc.lastQKey = qindex;
      rc.avgFrameQindexKey = (3 * rc.avgFrameQindexKey + qindex + 2) >> 2;
    } else {
      if (rc.isSrcFrameAltRef == 0 &&
          !(refreshGoldenFrame || refreshAltRefFrame)) {
        rc.lastQInter = qindex;
        rc.avgFrameQindexInter = (3 * rc.avgFrameQindexInter + qindex + 2) >> 2;
        rc.niFrames++;
        rc.totQ += qindexToQ(qindex);
        rc.avgQ = rc.totQ / rc.niFrames;
        rc.niTotQi += qindex;
        rc.niAvQi = rc.niTotQi ~/ rc.niFrames;
      }
    }
    if (qindex < rc.lastBoostedQindex ||
        cm.frameType == keyFrame ||
        (rc.constrainedGfGroup == 0 &&
            (refreshAltRefFrame ||
                (refreshGoldenFrame && rc.isSrcFrameAltRef == 0)))) {
      rc.lastBoostedQindex = qindex;
    }
    if (cm.frameIsIntraOnly) rc.lastKfQindex = qindex;
    _updateBufferLevelPostencode(rc.projectedFrameSize);
    if (!cm.frameIsIntraOnly) {
      rc.rollingTargetBits =
          (rc.rollingTargetBits * 3 + rc.thisFrameTarget + 2) >> 2;
      rc.rollingActualBits =
          (rc.rollingActualBits * 3 + rc.projectedFrameSize + 2) >> 2;
      rc.longRollingTargetBits =
          (rc.longRollingTargetBits * 31 + rc.thisFrameTarget + 16) >> 5;
      rc.longRollingActualBits =
          (rc.longRollingActualBits * 31 + rc.projectedFrameSize + 16) >> 5;
    }
    rc.totalActualBits += rc.projectedFrameSize;
    rc.totalTargetBits += cm.showFrame ? rc.avgFrameBandwidth : 0;
    rc.totalTargetVsActual = rc.totalActualBits - rc.totalTargetBits;
    _updateGoldenFrameStats();
    if (cm.frameIsIntraOnly) rc.framesSinceKey = 0;
    if (cm.showFrame) {
      rc.framesSinceKey++;
      rc.framesToKey--;
    }
    rc.lastFrameIsSrcAltref = rc.isSrcFrameAltRef;
    if (!cm.frameIsIntraOnly) rc.resetHighSourceSad = 0;
    rc.lastAvgFrameBandwidth = rc.avgFrameBandwidth;
    deadlineModePreviousFrame = mode;
  }

  /// vp9_calc_pframe_target_size_one_pass_cbr.
  int _calcPframeTargetSizeOnePassCbr() {
    final diff = rc.optimalBufferLevel - rc.bufferLevel;
    final onePctBits = 1 + rc.optimalBufferLevel ~/ 100;
    final minFrameTarget = _imax(rc.avgFrameBandwidth >> 4, _frameOverheadBits);
    var target = rc.avgFrameBandwidth;
    if (diff > 0) {
      final pctLow = _imin(diff ~/ onePctBits, cfg.undershootPct);
      target -= (target * pctLow) ~/ 200;
    } else if (diff < 0) {
      final pctHigh = _imin(-diff ~/ onePctBits, cfg.overshootPct);
      target += (target * pctHigh) ~/ 200;
    }
    if (target > _intMax) target = _intMax;
    return _imax(minFrameTarget, target);
  }

  /// vp9_calc_iframe_target_size_one_pass_cbr.
  int _calcIframeTargetSizeOnePassCbr() {
    int target;
    if (cm.currentVideoFrame == 0) {
      target = rc.startingBufferLevel ~/ 2;
    } else {
      var kfBoost = 32;
      final fr = framerate;
      kfBoost = _imax(kfBoost, (2 * fr - 16).round());
      if (rc.framesSinceKey < fr / 2) {
        kfBoost = (kfBoost * rc.framesSinceKey / (fr / 2)).round();
      }
      target = ((16 + kfBoost) * rc.avgFrameBandwidth) >> 4;
    }
    target = _imin(_intMax, target);
    return _clampIframeTargetSize(target);
  }

  /// vp9_rc_get_one_pass_cbr_params.
  void _rcGetOnePassCbrParams() {
    int target;
    if (cm.currentVideoFrame == 0 ||
        (frameFlags & _frameFlagsKey) != 0 ||
        (autoKey && rc.framesToKey == 0) ||
        mode != deadlineModePreviousFrame) {
      cm.frameType = keyFrame;
      rc.framesToKey = keyFreq;
      rc.kfBoost = _defaultKfBoost;
      rc.sourceAltRefActive = 0;
    } else {
      cm.frameType = interFrame;
    }
    if (rc.framesTillGfUpdateDue == 0) {
      if (aqMode == 3) {
        _cyclicRefreshSetGoldenUpdate();
      } else {
        rc.baselineGfInterval = (rc.minGfInterval + rc.maxGfInterval) ~/ 2;
      }
      rc.framesTillGfUpdateDue = rc.baselineGfInterval;
      if (rc.framesTillGfUpdateDue > rc.framesToKey) {
        rc.framesTillGfUpdateDue = rc.framesToKey;
      }
      refreshGoldenFrame = true;
      rc.gfuBoost = _defaultGfBoost;
    }
    if (aqMode == 3) _cyclicRefreshUpdateParameters();
    if (cm.frameIsIntraOnly) {
      target = _calcIframeTargetSizeOnePassCbr();
    } else {
      target = _calcPframeTargetSizeOnePassCbr();
    }
    _rcSetFrameTarget(target);
    if (cm.showFrame) _updateBufferLevelPreencode();
    resizePending = 0;
  }

  /// vp9_calc_pframe_target_size_one_pass_vbr.
  int _calcPframeTargetSizeOnePassVbr() {
    final afRatio = rc.afRatioOnepassVbr;
    final target =
        (rc.isSrcFrameAltRef == 0 && (refreshGoldenFrame || refreshAltRefFrame))
            ? (rc.avgFrameBandwidth * rc.baselineGfInterval * afRatio) ~/
                (rc.baselineGfInterval + afRatio - 1)
            : (rc.avgFrameBandwidth * rc.baselineGfInterval) ~/
                (rc.baselineGfInterval + afRatio - 1);
    return _clampPframeTargetSize(_imin(target, _intMax));
  }

  /// vp9_calc_iframe_target_size_one_pass_vbr.
  int _calcIframeTargetSizeOnePassVbr() {
    const kfRatio = 25;
    var target = rc.avgFrameBandwidth;
    if (target > _intMax ~/ kfRatio) {
      target = _intMax;
    } else {
      target = rc.avgFrameBandwidth * kfRatio;
    }
    return _clampIframeTargetSize(target);
  }

  /// adjust_gfint_frame_constraint.
  void _adjustGfintFrameConstraint(int frameConstraint) {
    rc.constrainedGfGroup = 0;
    if ((frameConstraint <= 7 * rc.baselineGfInterval >> 2) &&
        (frameConstraint > rc.baselineGfInterval)) {
      rc.baselineGfInterval = frameConstraint >> 1;
      if (rc.baselineGfInterval < 5) rc.baselineGfInterval = frameConstraint;
      rc.constrainedGfGroup = 1;
    } else {
      if (rc.baselineGfInterval > frameConstraint) {
        rc.baselineGfInterval = frameConstraint;
        rc.constrainedGfGroup = 1;
      }
    }
  }

  /// vp9_set_gf_update_one_pass_vbr.
  void _setGfUpdateOnePassVbr() {
    if (rc.framesTillGfUpdateDue == 0) {
      var rateErr = 1.0;
      rc.gfuBoost = _defaultGfBoost;
      if (aqMode == 3) {
        _cyclicRefreshSetGoldenUpdate();
      } else {
        rc.baselineGfInterval =
            _imin(20, _imax(10, (rc.minGfInterval + rc.maxGfInterval) ~/ 2));
      }
      rc.afRatioOnepassVbr = 10;
      if (rc.rollingTargetBits > 0) {
        rateErr = rc.rollingActualBits / rc.rollingTargetBits;
      }
      if (cm.currentVideoFrame > 30) {
        if (rc.avgFrameQindexInter > (7 * rc.worstQuality) >> 3 &&
            rateErr > 3.5) {
          rc.baselineGfInterval = _imin(15, (3 * rc.baselineGfInterval) >> 1);
        } else if (rc.avgFrameLowMotion > 0 && rc.avgFrameLowMotion < 20) {
          rc.baselineGfInterval = _imax(6, rc.baselineGfInterval >> 1);
        }
        if (rc.avgFrameLowMotion > 0) {
          rc.gfuBoost = _imax(
              500,
              _defaultGfBoost *
                  (rc.avgFrameLowMotion << 1) ~/
                  (rc.avgFrameLowMotion + 100));
        } else if (rc.avgFrameLowMotion == 0 && rateErr > 1.0) {
          rc.gfuBoost = _defaultGfBoost >> 1;
        }
        rc.afRatioOnepassVbr = _imin(15, _imax(5, 3 * rc.gfuBoost ~/ 400));
      }
      if (rc.constrainGfKeyFreqOnepassVbr != 0) {
        _adjustGfintFrameConstraint(rc.framesToKey);
      }
      rc.framesTillGfUpdateDue = rc.baselineGfInterval;
      refreshGoldenFrame = true;
      rc.sourceAltRefPending = 0;
      rc.altRefGfGroup = 0;
    }
  }

  /// vp9_rc_get_one_pass_vbr_params.
  void _rcGetOnePassVbrParams() {
    int target;
    if (!refreshAltRefFrame &&
        (cm.currentVideoFrame == 0 ||
            (frameFlags & _frameFlagsKey) != 0 ||
            rc.framesToKey == 0 ||
            mode != deadlineModePreviousFrame)) {
      cm.frameType = keyFrame;
      rc.thisKeyFrameForced =
          cm.currentVideoFrame != 0 && rc.framesToKey == 0 ? 1 : 0;
      rc.framesToKey = keyFreq;
      rc.kfBoost = _defaultKfBoost;
      rc.sourceAltRefActive = 0;
    } else {
      cm.frameType = interFrame;
    }
    _setGfUpdateOnePassVbr();
    if (cm.frameType == keyFrame) {
      target = _calcIframeTargetSizeOnePassVbr();
    } else {
      target = _calcPframeTargetSizeOnePassVbr();
    }
    _rcSetFrameTarget(target);
    if (cm.showFrame) _updateBufferLevelPreencode();
    if (aqMode == 3) _cyclicRefreshUpdateParameters();
  }

  /// vp9_scene_detection_onepass (lag 0).
  void _sceneDetectionOnepass() {
    final last = lastSource;
    if (last == null) return;
    final src = source;
    rc.highSourceSad = 0;
    rc.highNumBlocksWithMotion = 0;
    if (src.yWidth != last.yWidth || src.yHeight != last.yHeight) return;
    final numMiCols = cm.miCols, numMiRows = cm.miRows;
    var numZeroTempSad = 0;
    const minThreshInit = 20000;
    var minThresh = minThreshInit;
    var thresh = 8.0;
    var threshKey = 140000;
    if (speed <= 5) threshKey = 240000;
    minThresh = 65000; // content != SCREEN
    if (!cbr) thresh = 2.1;
    final f32 = Float32List(1);
    f32[0] = thresh;
    final threshF = f32[0];
    var sceneCutForceKeyFrame = 0;
    {
      var avgSad = 0;
      var numSamples = 0;
      final sbCols = (numMiCols + 7) ~/ 8;
      final sbRows = (numMiRows + 7) ~/ 8;
      var so = src.planeOffset[0], lo = last.planeOffset[0];
      final ss = src.yStride, ls = last.yStride;
      final sp = src.planes[0], lp = last.planes[0];
      for (var r = 0; r < sbRows; ++r) {
        for (var c = 0; c < sbCols; ++c) {
          if ((r > 0 && c > 0) &&
              (r < sbRows - 1 && c < sbCols - 1) &&
              ((r % 2 == 0 && c % 2 == 0) || (r % 2 != 0 && c % 2 != 0))) {
            final tmpSad = vpxSad(sp, so, ss, lp, lo, ls, 64, 64);
            avgSad += tmpSad;
            numSamples++;
            if (tmpSad == 0) numZeroTempSad++;
          }
          so += 64;
          lo += 64;
        }
        so += (ss << 6) - (sbCols << 6);
        lo += (ls << 6) - (sbCols << 6);
      }
      if (numSamples > 0) avgSad = avgSad ~/ numSamples;
      // (unsigned int)(avg_source_sad[0] * thresh) in float.
      f32[0] = rc.avgSourceSad[0].toDouble();
      f32[0] = f32[0] * threshF;
      final threshVal = f32[0].toInt() & 0xffffffff;
      if (avgSad > _imax(minThresh, threshVal) &&
          rc.framesSinceKey > 1 + 1 &&
          numZeroTempSad < 3 * (numSamples >> 2)) {
        rc.highSourceSad = 1;
      } else {
        rc.highSourceSad = 0;
      }
      if (rc.highSourceSad != 0 && avgSad > threshKey) {
        sceneCutForceKeyFrame = 1;
      }
      if (avgSad > 0 || cbr) {
        rc.avgSourceSad[0] = (3 * rc.avgSourceSad[0] + avgSad) >> 2;
      }
      if (numZeroTempSad < (3 * numSamples >> 2)) {
        rc.highNumBlocksWithMotion = 1;
      }
    }
    if (cbr) {
      if (rc.highSourceSad != 0 &&
          rc.lastQInter == rc.bestQuality &&
          rc.avgFrameQindexInter < (rc.bestQuality << 1) &&
          rc.rateCorrectionFactors[_interNormal] == _minBpbFactor) {
        rc.rateCorrectionFactors[_interNormal] = 0.5;
        rc.avgFrameQindexInter = rc.worstQuality;
        rc.bufferLevel = rc.optimalBufferLevel;
        rc.bitsOffTarget = rc.optimalBufferLevel;
        rc.resetHighSourceSad = 1;
      }
      if (cm.frameType != keyFrame && rc.resetHighSourceSad != 0) {
        rc.thisFrameTarget = rc.avgFrameBandwidth;
      }
    }
    if (!cbr &&
        cm.frameType != keyFrame &&
        rc.highSourceSad != 0 &&
        rc.framesToKey > 3 &&
        rc.countLastSceneChange > 4) {
      refreshGoldenFrame = true;
      if (sceneCutForceKeyFrame != 0) cm.frameType = keyFrame;
      rc.sourceAltRefPending = 0;
      rc.gfuBoost = _defaultGfBoost >> 1;
      rc.baselineGfInterval = _imin(20, _imax(10, rc.baselineGfInterval));
      _adjustGfintFrameConstraint(rc.framesToKey);
      rc.framesTillGfUpdateDue = rc.baselineGfInterval;
      _rcSetFrameTarget(_calcPframeTargetSizeOnePassVbr());
      rc.countLastSceneChange = 0;
    } else {
      rc.countLastSceneChange++;
    }
  }

  /// vp9_encodedframe_overshoot. Returns the new q or -1.
  int _encodedframeOvershoot(int frameSize, int q) {
    var threshQp = 7 * (rc.worstQuality >> 3);
    final threshRate = rc.avgFrameBandwidth << 3;
    threshQp = 3 * (rc.worstQuality >> 2);
    if ((sf.overshootDetectionCbrRt == _fastDetectionMaxq ||
            frameSize > threshRate) &&
        cm.baseQindex < threshQp) {
      var rateCorrectionFactor = rc.rateCorrectionFactors[_interNormal];
      final targetSize = rc.avgFrameBandwidth;
      const sadThr = 64 * 64 * 32;
      if (rc.bufferLevel > (3 * rc.optimalBufferLevel) >> 2 &&
          rc.avgSourceSad[0] < sadThr) {
        q = (q + rc.worstQuality) >> 1;
      } else {
        q = rc.worstQuality;
      }
      cr.counterEncodeMaxqSceneChange = 0;
      rc.reEncodeMaxqSceneChange = 1;
      if (sf.overshootDetectionCbrRt == _reEncodeMaxq &&
          frameSize > (threshRate << 1)) {
        var sumIntraUsage = 0;
        for (var r = 0; r < cm.miRows; r++) {
          for (var c = 0; c < cm.miCols; c++) {
            if (miGrid[miBase + r * miStride + c]!.ref0 == intraFrame) {
              sumIntraUsage++;
            }
          }
        }
        sumIntraUsage = 100 * sumIntraUsage ~/ (cm.miRows * cm.miCols);
        if (sumIntraUsage > 60) rc.hybridIntraSceneChange = 1;
      }
      rc.avgFrameQindexInter = q;
      rc.bufferLevel = rc.optimalBufferLevel;
      rc.bitsOffTarget = rc.optimalBufferLevel;
      rc.rc1Frame = 0;
      rc.rc2Frame = 0;
      final targetBitsPerMb = (targetSize << _bperMbNormbits) ~/ mbs;
      final q2 = qindexToQ(q);
      var enumerator = 1800000;
      enumerator += (enumerator * q2).toInt() >> 12;
      final newCorrectionFactor = targetBitsPerMb * q2 / enumerator;
      if (newCorrectionFactor > rateCorrectionFactor) {
        rateCorrectionFactor =
            math.min(2.0 * rateCorrectionFactor, newCorrectionFactor);
        if (rateCorrectionFactor > _maxBpbFactor) {
          rateCorrectionFactor = _maxBpbFactor;
        }
        rc.rateCorrectionFactors[_interNormal] = rateCorrectionFactor;
      }
      return q;
    }
    return -1;
  }
}
