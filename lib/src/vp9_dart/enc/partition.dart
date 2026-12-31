part of '../encoder.dart';

const List<int> _vtLevelBase = [0, 1, 5, 21, 85];
const int _vtNodes = 341;

/// The variance tree of choose_partitioning (v64x64 down to v4x4): node
/// `_vtLevelBase[level] + local` has the Vars none, horz[2], vert[2] at
/// `node * 5 + k`.
final class _VarTree {
  final Uint32List sse = Uint32List(_vtNodes * 5);
  final Int32List sum = Int32List(_vtNodes * 5);
  final Int32List log2c = Int32List(_vtNodes * 5);
  final Int32List variance = Int32List(_vtNodes * 5);

  void clear() {
    sse.fillRange(0, sse.length, 0);
    sum.fillRange(0, sum.length, 0);
    log2c.fillRange(0, log2c.length, 0);
    variance.fillRange(0, variance.length, 0);
  }

  /// fill_variance.
  void fill(int v, int s2, int s, int c) {
    sse[v] = s2;
    sum[v] = s;
    log2c[v] = c;
  }

  /// get_variance.
  void getVariance(int v) {
    final c = log2c[v];
    final t = (sse[v] - ((((sum[v] * sum[v]) >> c)) & 0xffffffff)) & 0xffffffff;
    variance[v] = (((256 * t) & 0xffffffff) >> c).toSigned(32);
  }

  /// sum_2_variances.
  void sum2(int a, int b, int r) {
    fill(r, (sse[a] + sse[b]) & 0xffffffff, (sum[a] + sum[b]).toSigned(32),
        log2c[a] + 1);
  }

  /// fill_variance_tree for [node] at [level] (children at level + 1).
  void fillTree(int level, int local) {
    final node = _vtLevelBase[level] + local;
    final c0 = (_vtLevelBase[level + 1] + local * 4) * 5;
    final s0 = c0, s1 = c0 + 5, s2 = c0 + 10, s3 = c0 + 15;
    final pv = node * 5;
    sum2(s0, s1, pv + 1);
    sum2(s2, s3, pv + 2);
    sum2(s0, s2, pv + 3);
    sum2(s1, s3, pv + 4);
    sum2(pv + 3, pv + 4, pv);
  }
}

final _VarTree _vt = _VarTree();
final _VarTree _vt2 = _VarTree();

/// Variance-based partitioning: choose_partitioning and helpers of
/// vp9_encodeframe.c.
extension _Partition on _Enc {
  /// set_vt_partitioning.
  bool _setVtPartitioning(_VarTree vt, int level, int local, int bsize,
      int miRow, int miCol, int threshold, int bsizeMin, bool forceSplit) {
    final blockWidth = num8x8BlocksWideLookup[bsize];
    final blockHeight = num8x8BlocksHighLookup[bsize];
    final pv = (_vtLevelBase[level] + local) * 5;
    if (forceSplit) return false;
    if (bsize == bsizeMin) {
      if (cm.frameIsIntraOnly) vt.getVariance(pv);
      if (miCol + blockWidth ~/ 2 < cm.miCols &&
          miRow + blockHeight ~/ 2 < cm.miRows &&
          vt.variance[pv] < threshold) {
        _setBlockSize(miRow, miCol, bsize);
        return true;
      }
      return false;
    } else if (bsize > bsizeMin) {
      if (cm.frameIsIntraOnly) vt.getVariance(pv);
      if (cm.frameIsIntraOnly &&
          (bsize > block32x32 || vt.variance[pv] > (threshold << 4))) {
        return false;
      }
      if (miCol + blockWidth ~/ 2 < cm.miCols &&
          miRow + blockHeight ~/ 2 < cm.miRows &&
          vt.variance[pv] < threshold) {
        _setBlockSize(miRow, miCol, bsize);
        return true;
      }
      if (miRow + blockHeight ~/ 2 < cm.miRows) {
        final subsize = _subsize(bsize, partitionVert);
        vt.getVariance(pv + 3);
        vt.getVariance(pv + 4);
        if (vt.variance[pv + 3] < threshold &&
            vt.variance[pv + 4] < threshold &&
            _planeBsize(subsize, 1, 1) < blockInvalid) {
          _setBlockSize(miRow, miCol, subsize);
          _setBlockSize(miRow, miCol + blockWidth ~/ 2, subsize);
          return true;
        }
      }
      if (miCol + blockWidth ~/ 2 < cm.miCols) {
        final subsize = _subsize(bsize, partitionHorz);
        vt.getVariance(pv + 1);
        vt.getVariance(pv + 2);
        if (vt.variance[pv + 1] < threshold &&
            vt.variance[pv + 2] < threshold &&
            _planeBsize(subsize, 1, 1) < blockInvalid) {
          _setBlockSize(miRow, miCol, subsize);
          _setBlockSize(miRow + blockHeight ~/ 2, miCol, subsize);
          return true;
        }
      }
      return false;
    }
    return false;
  }

  /// scale_part_thresh_sumdiff.
  int _scalePartThreshSumdiff(int thresholdBase, int contentState) {
    final w = cm.width, h = cm.height;
    final lowSum = contentState == _kLowSadLowSumdiff ||
        contentState == _kHighSadLowSumdiff ||
        contentState == _kLowVarHighSumdiff;
    if (speed >= 8) {
      if (w <= 640 && h <= 480) return (5 * thresholdBase) >> 2;
      if (lowSum) return (5 * thresholdBase) >> 2;
    } else if (speed == 7) {
      if (lowSum) return (5 * thresholdBase) >> 2;
    }
    return thresholdBase;
  }

  /// set_vbp_thresholds.
  void _setVbpThresholds(Int64List thresholds, int q, int contentState) {
    final isKeyFrame = cm.frameIsIntraOnly;
    final mult = isKeyFrame ? 20 : sf.variancePartThreshMult;
    var thresholdBase = mult * quants.yDequant[q * 8 + 1];
    if (isKeyFrame) {
      thresholds[0] = thresholdBase;
      thresholds[1] = thresholdBase >> 2;
      thresholds[2] = thresholdBase >> 2;
      thresholds[3] = thresholdBase << 2;
    } else {
      if (ne.enabled != 0 && cm.width >= 640 && cm.height >= 480) {
        final noiseLevel = ne.extractLevel();
        if (noiseLevel == _kHigh) {
          thresholdBase = 3 * thresholdBase;
        } else if (noiseLevel == _kMedium) {
          thresholdBase = thresholdBase << 1;
        } else if (noiseLevel < _kLow) {
          thresholdBase = (7 * thresholdBase) >> 3;
        }
      }
      thresholdBase = _scalePartThreshSumdiff(thresholdBase, contentState);
      thresholds[0] = thresholdBase;
      thresholds[2] = thresholdBase << speed;
      if (cm.width >= 1280 && cm.height >= 720 && speed < 7) {
        thresholds[2] = thresholds[2] << 1;
      }
      if (cm.width <= 352 && cm.height <= 288) {
        thresholds[0] = thresholdBase >> 3;
        thresholds[1] = thresholdBase >> 1;
        thresholds[2] = thresholdBase << 3;
        if (rc.avgFrameQindexInter > 220) {
          thresholds[2] = thresholds[2] << 2;
        } else if (rc.avgFrameQindexInter > 200) {
          thresholds[2] = thresholds[2] << 1;
        }
      } else if (cm.width < 1280 && cm.height < 720) {
        thresholds[1] = (5 * thresholdBase) >> 2;
      } else if (cm.width < 1920 && cm.height < 1080) {
        thresholds[1] = thresholdBase << 1;
      } else {
        thresholds[1] = (5 * thresholdBase) >> 1;
      }
      if (sf.disable16x16partNonkey != 0) thresholds[2] = _int64Max;
    }
  }

  /// vp9_set_variance_partition_thresholds.
  void _setVariancePartitionThresholds(int q, int contentState) {
    final isKeyFrame = cm.frameIsIntraOnly;
    if (sf.partitionSearchType != _varBasedPartition &&
        sf.partitionSearchType != _referencePartition) {
      return;
    }
    _setVbpThresholds(vbpThresholds, q, contentState);
    final dq = quants.yDequant[q * 8 + 1];
    if (isKeyFrame) {
      vbpThresholdSad = 0;
      vbpThresholdCopy = 0;
      vbpBsizeMin = block8x8;
    } else {
      if (cm.width <= 352 && cm.height <= 288) {
        vbpThresholdSad = 10;
      } else {
        vbpThresholdSad = (dq << 1) > 1000 ? (dq << 1) : 1000;
      }
      vbpBsizeMin = block16x16;
      if (cm.width <= 352 && cm.height <= 288) {
        vbpThresholdCopy = 4000;
      } else if (cm.width <= 640 && cm.height <= 360) {
        vbpThresholdCopy = 8000;
      } else {
        vbpThresholdCopy = (dq << 3) > 8000 ? (dq << 3) : 8000;
      }
      if (rc.highSourceSad != 0) {
        vbpThresholdSad = 0;
        vbpThresholdCopy = 0;
      }
    }
    vbpThresholdMinmax = 15 + (q >> 3);
  }

  /// compute_minmax_8x8.
  int _computeMinmax8x8(Uint8List s, int so, int sp, Uint8List d, int dOff,
      int dp, int x16, int y16, int pixelsWide, int pixelsHigh) {
    var mmMax = 0, mmMin = 255;
    for (var k = 0; k < 4; k++) {
      final x8 = x16 + ((k & 1) << 3);
      final y8 = y16 + ((k >> 1) << 3);
      if (x8 < pixelsWide && y8 < pixelsHigh) {
        vpxMinmax8x8(s, so + y8 * sp + x8, sp, d, dOff + y8 * dp + x8, dp);
        final diff = minmaxMax - minmaxMin;
        if (diff > mmMax) mmMax = diff;
        if (diff < mmMin) mmMin = diff;
      }
    }
    return mmMax - mmMin;
  }

  /// fill_variance_4x4avg into the v4x4 children of v8x8 node L3[local8].
  void _fillVariance4x4avg(
      _VarTree vt,
      Uint8List s,
      int so,
      int sp,
      Uint8List d,
      int dOff,
      int dp,
      int x8,
      int y8,
      int local8,
      int pixelsWide,
      int pixelsHigh,
      bool isKeyFrame) {
    for (var k = 0; k < 4; k++) {
      final x4 = x8 + ((k & 1) << 2);
      final y4 = y8 + ((k >> 1) << 2);
      var sse = 0, sum = 0;
      if (x4 < pixelsWide && y4 < pixelsHigh) {
        final sAvg = vpxAvg4x4(s, so + y4 * sp + x4, sp);
        var dAvg = 128;
        if (!isKeyFrame) dAvg = vpxAvg4x4(d, dOff + y4 * dp + x4, dp);
        sum = sAvg - dAvg;
        sse = sum * sum;
      }
      vt.fill((_vtLevelBase[4] + local8 * 4 + k) * 5, sse, sum, 0);
    }
  }

  /// fill_variance_8x8avg into the v8x8 children of v16x16 node L2[local16].
  void _fillVariance8x8avg(
      Uint8List s,
      int so,
      int sp,
      Uint8List d,
      int dOff,
      int dp,
      int x16,
      int y16,
      int local16,
      int pixelsWide,
      int pixelsHigh,
      bool isKeyFrame) {
    for (var k = 0; k < 4; k++) {
      final x8 = x16 + ((k & 1) << 3);
      final y8 = y16 + ((k >> 1) << 3);
      var sse = 0, sum = 0;
      if (x8 < pixelsWide && y8 < pixelsHigh) {
        final sAvg = vpxAvg8x8(s, so + y8 * sp + x8, sp);
        var dAvg = 128;
        if (!isKeyFrame) dAvg = vpxAvg8x8(d, dOff + y8 * dp + x8, dp);
        sum = sAvg - dAvg;
        sse = sum * sum;
      }
      _vt.fill((_vtLevelBase[3] + local16 * 4 + k) * 5, sse, sum, 0);
    }
  }

  /// skin_sb_split.
  int _skinSbSplit(bool lowRes, int miRow, int miCol, List<bool> forceSplit) {
    if (!lowRes &&
        (miCol >= 8 &&
            miCol + 8 < cm.miCols &&
            miRow >= 8 &&
            miRow + 8 < cm.miRows)) {
      var num16x16Skin = 0, num16x16Nonskin = 0;
      final blockIndex = miRow * cm.miCols + miCol;
      final xmis = _imin(cm.miCols - miCol, 8);
      final ymis = _imin(cm.miRows - miRow, 8);
      outer:
      for (var i = 0; i < ymis; i += 2) {
        for (var j = 0; j < xmis; j += 2) {
          final isSkin = skinMap[blockIndex + i * cm.miCols + j];
          num16x16Skin += isSkin;
          num16x16Nonskin += 1 - isSkin;
          if (num16x16Nonskin > 3) break outer;
        }
      }
      if (num16x16Skin > 12) {
        forceSplit[0] = true;
        return 1;
      }
    }
    return 0;
  }

  /// set_low_temp_var_flag.
  void _setLowTempVarFlag(
      Int64List thresholds, int refFramePartition, int miCol, int miRow) {
    final mvThr = cm.width > 640 ? 8 : 4;
    final mi = x.mi;
    final vt = _vt;
    if (refFramePartition == lastFrame &&
        (sf.shortCircuitLowTempVar == 1 ||
            (mi.mv[1] < mvThr &&
                mi.mv[1] > -mvThr &&
                mi.mv[0] < mvThr &&
                mi.mv[0] > -mvThr))) {
      if (mi.sbType == block64x64) {
        if (vt.variance[0] < (thresholds[0] >> 1)) x.varianceLow[0] = 1;
      } else if (mi.sbType == block64x32) {
        for (var i = 0; i < 2; i++) {
          if (vt.variance[1 + i] < (thresholds[0] >> 2)) {
            x.varianceLow[i + 1] = 1;
          }
        }
      } else if (mi.sbType == block32x64) {
        for (var i = 0; i < 2; i++) {
          if (vt.variance[3 + i] < (thresholds[0] >> 2)) {
            x.varianceLow[i + 3] = 1;
          }
        }
      } else {
        const idx = [0, 0, 0, 4, 4, 0, 4, 4];
        for (var i = 0; i < 4; i++) {
          final r = miRow + idx[2 * i], c = miCol + idx[2 * i + 1];
          if (cm.miCols <= c || cm.miRows <= r) continue;
          final thisMi = miGrid[miBase + r * miStride + c]!;
          if (thisMi.sbType == block32x32) {
            final threshold32x32 = (sf.shortCircuitLowTempVar == 1 ||
                    sf.shortCircuitLowTempVar == 3)
                ? ((5 * thresholds[1]) >> 3)
                : (thresholds[1] >> 1);
            if (vt.variance[(_vtLevelBase[1] + i) * 5] < threshold32x32) {
              x.varianceLow[i + 5] = 1;
            }
          } else if (sf.shortCircuitLowTempVar >= 2) {
            if (thisMi.sbType == block16x16 ||
                thisMi.sbType == block32x16 ||
                thisMi.sbType == block16x32) {
              for (var j = 0; j < 4; j++) {
                if (vt.variance[(_vtLevelBase[2] + i * 4 + j) * 5] <
                    (thresholds[2] >> 8)) {
                  x.varianceLow[(i << 2) + j + 9] = 1;
                }
              }
            }
          }
        }
      }
    }
  }

  /// copy_partitioning_helper.
  void _copyPartitioningHelper(int bsize, int miRow, int miCol) {
    final startPos = miRow * miStride + miCol;
    final bsl = bWidthLog2Lookup[bsize];
    final bs = (1 << bsl) >> 2;
    if (miRow >= cm.miRows || miCol >= cm.miCols) return;
    final partition =
        partitionLookup[bsl * blockSizes + prevPartition[startPos]];
    final subsize = _subsize(bsize, partition);
    if (subsize < block8x8) {
      _setBlockSize(miRow, miCol, bsize);
    } else {
      switch (partition) {
        case partitionNone:
          _setBlockSize(miRow, miCol, bsize);
        case partitionHorz:
          _setBlockSize(miRow, miCol, subsize);
          _setBlockSize(miRow + bs, miCol, subsize);
        case partitionVert:
          _setBlockSize(miRow, miCol, subsize);
          _setBlockSize(miRow, miCol + bs, subsize);
        default:
          _copyPartitioningHelper(subsize, miRow, miCol);
          _copyPartitioningHelper(subsize, miRow + bs, miCol);
          _copyPartitioningHelper(subsize, miRow, miCol + bs);
          _copyPartitioningHelper(subsize, miRow + bs, miCol + bs);
      }
    }
  }

  /// copy_partitioning.
  bool _copyPartitioning(int miRow, int miCol, int segmentId, int sbOffset) {
    if (rc.framesSinceKey > 1 &&
        resizePending == 0 &&
        segmentId == _crSegmentIdBase &&
        prevSegmentId[sbOffset] == _crSegmentIdBase &&
        copiedFrameCnt[sbOffset] < maxCopiedFrame) {
      if (prevPartition.isNotEmpty) {
        _copyPartitioningHelper(block64x64, miRow, miCol);
        copiedFrameCnt[sbOffset] += 1;
        x.varianceLow.setRange(0, 25, prevVarianceLow, sbOffset * 25);
        return true;
      }
    }
    return false;
  }

  /// update_prev_partition_helper.
  void _updatePrevPartitionHelper(int bsize, int miRow, int miCol) {
    final startPos = miRow * miStride + miCol;
    final bsl = bWidthLog2Lookup[bsize];
    final bs = (1 << bsl) >> 2;
    if (miRow >= cm.miRows || miCol >= cm.miCols) return;
    final mi = miGrid[miBase + startPos]!;
    final partition = partitionLookup[bsl * blockSizes + mi.sbType];
    final subsize = _subsize(bsize, partition);
    if (subsize < block8x8) {
      prevPartition[startPos] = bsize;
    } else {
      switch (partition) {
        case partitionNone:
          prevPartition[startPos] = bsize;
        case partitionHorz:
          prevPartition[startPos] = subsize;
          if (miRow + bs < cm.miRows) {
            prevPartition[startPos + bs * miStride] = subsize;
          }
        case partitionVert:
          prevPartition[startPos] = subsize;
          if (miCol + bs < cm.miCols) prevPartition[startPos + bs] = subsize;
        default:
          _updatePrevPartitionHelper(subsize, miRow, miCol);
          _updatePrevPartitionHelper(subsize, miRow + bs, miCol);
          _updatePrevPartitionHelper(subsize, miRow, miCol + bs);
          _updatePrevPartitionHelper(subsize, miRow + bs, miCol + bs);
      }
    }
  }

  /// update_prev_partition.
  void _updatePrevPartition(int segmentId, int miRow, int miCol, int sbOffset) {
    _updatePrevPartitionHelper(block64x64, miRow, miCol);
    prevSegmentId[sbOffset] = segmentId;
    prevVarianceLow.setRange(sbOffset * 25, sbOffset * 25 + 25, x.varianceLow);
    copiedFrameCnt[sbOffset] = 0;
  }

  /// chroma_check.
  void _chromaCheck(int bsize, int ySad, bool isKeyFrame) {
    if (isKeyFrame) return;
    const shift = 2;
    for (var i = 1; i <= 2; ++i) {
      var uvSad = _uintMax;
      final p = x.planes[i];
      final bs = _planeBsize(bsize, p.ssX, p.ssY);
      if (bs != blockInvalid) uvSad = _sdf(bs, p.src, p.dst);
      x.colorSensitivity[i - 1] = uvSad > (ySad >> shift) ? 1 : 0;
    }
  }

  /// avg_source_sad.
  int _avgSourceSad(int shift, int sbOffset) {
    final src = source.planes[0], last = lastSource!.planes[0];
    final so = source.planeOffset[0] + shift;
    final lo = lastSource!.planeOffset[0] + shift;
    final ss = source.yStride, ls = lastSource!.yStride;
    const thr = 10000, thr2 = 12000;
    final tmpSad = vpxSad(src, so, ss, last, lo, ls, 64, 64);
    final tmpVariance = vpxVariance(src, so, ss, last, lo, ls, 64, 64);
    final tmpSse = varSse;
    final d = (tmpSse - tmpVariance) & 0xffffffff;
    if (tmpSad < thr) {
      x.contentStateSb = d < 25 ? _kLowSadLowSumdiff : _kLowSadHighSumdiff;
    } else {
      x.contentStateSb = d < 25 ? _kHighSadLowSumdiff : _kHighSadHighSumdiff;
    }
    if (cbr && tmpVariance < (tmpSse >> 3) && d > 10000) {
      x.contentStateSb = _kLowVarHighSumdiff;
    } else if (tmpSad > (thr << 1)) {
      x.contentStateSb = _kVeryHighSad;
    }
    final fd = contentStateSbFd;
    if (fd != null) {
      if (tmpSad < thr2) {
        if (fd[sbOffset] < 255) fd[sbOffset]++;
      } else {
        fd[sbOffset] = 0;
      }
    }
    if (tmpSad == 0) x.zeroTempSadSource = 1;
    return tmpSad;
  }

  /// choose_partitioning.
  void _choosePartitioning(int miRow, int miCol) {
    final forceSplit = List<bool>.filled(21, false);
    var avg32x32 = 0;
    var maxVar32x32 = 0;
    var minVar32x32 = _intMax;
    final avg16x16 = Int32List(4);
    final maxvar16x16 = Int32List(4);
    final minvar16x16 = Int32List(4);
    var noiseLevel = _kLow;
    var contentState = 0;
    var computeMinmaxVariance = true;
    var ySad = _uintMax;
    var bsize = block64x64;
    var refFramePartition = lastFrame;
    var pixelsWide = 64, pixelsHigh = 64;
    final thresholds = Int64List(4)..setAll(0, vbpThresholds);
    final sceneChangeDetected = rc.highSourceSad != 0;
    final force64Split = sceneChangeDetected;
    var isKeyFrame = cm.frameIsIntraOnly;
    if (!isKeyFrame && !cm.frameRefSf[0].isValid) isKeyFrame = true;
    final use4x4Partition = cm.frameIsIntraOnly && sf.nonrdKeyframe == 0;
    final lowRes = cm.width <= 352 && cm.height <= 288;
    final variance4x4downsample = Int32List(16);
    final sbOffset = (miStride >> 3) * (miRow >> 3) + (miCol >> 3);
    final vt = _vt;

    _setOffsets(miRow, miCol, block64x64);
    _setSegmentIndex(miRow, miCol, block64x64);
    final segmentId = x.mi.segmentId;

    if (speed >= 8) computeMinmaxVariance = false;
    x.varianceLow.fillRange(0, 25, 0);

    if (sf.useSourceSad != 0 && !isKeyFrame) {
      final sbOffset2 = ((cm.miCols + 7) >> 3) * (miRow >> 3) + (miCol >> 3);
      contentState = x.contentStateSb;
      x.skipLowSourceSad = (contentState == _kLowSadLowSumdiff ||
              contentState == _kLowSadHighSumdiff)
          ? 1
          : 0;
      x.lowvarHighsumdiff = contentState == _kLowVarHighSumdiff ? 1 : 0;
      if (contentStateSbFd != null) {
        x.lastSbHighContent = contentStateSbFd![sbOffset2];
      }
      if (x.skipLowSourceSad != 0 &&
          sf.copyPartitionFlag != 0 &&
          !force64Split &&
          _copyPartitioning(miRow, miCol, segmentId, sbOffset)) {
        x.sbUseMvPart = 1;
        return;
      }
    }

    if (aqMode == 3 && cm.seg.enabled && _crBoosted(segmentId)) {
      final q = _getQindex(segmentId, cm.baseQindex);
      _setVbpThresholds(thresholds, q, contentState);
    } else {
      _setVbpThresholds(thresholds, cm.baseQindex, contentState);
    }

    final threshold4x4avg = speed < 8 ? thresholds[1] << 1 : _int64Max;
    if (x.mbToRightEdge < 0) pixelsWide += x.mbToRightEdge >> 3;
    if (x.mbToBottomEdge < 0) pixelsHigh += x.mbToBottomEdge >> 3;

    final src = x.planes[0].src;
    final s = src.buf, so = src.off, sp = src.stride;
    Uint8List d;
    int dOff, dp;
    forceSplit[0] = force64Split;

    if (!isKeyFrame) {
      final mi = x.mi;
      final yv12 = _refFrameBuffer(lastFrame)!;
      final yv12G = _refFrameBuffer(goldenFrame);
      bsize = block32x32 +
          (miCol + 4 < cm.miCols ? 1 : 0) * 2 +
          (miRow + 4 < cm.miRows ? 1 : 0);
      int ySadG;
      if (speed < 8 &&
          yv12G != null &&
          !identical(yv12G, yv12) &&
          (refFrameFlags & _goldFlag) != 0) {
        _setupPrePlanes(0, yv12G, miRow, miCol);
        ySadG = _sdf(bsize, x.planes[0].src, x.planes[0].pre[0]);
      } else {
        ySadG = _uintMax;
      }
      _setupPrePlanes(0, yv12, miRow, miCol);
      mi.ref0 = lastFrame;
      mi.ref1 = noRefFrame;
      mi.sbType = block64x64;
      mi.mv[0] = 0;
      mi.mv[1] = 0;
      mi.interpFilter = bilinearFilter;
      if (speed >= 8 && !lowRes && x.contentStateSb != _kVeryHighSad) {
        ySad = _sdf(bsize, x.planes[0].src, x.planes[0].pre[0]);
      } else {
        ySad = _intProMotionEstimation(bsize, miRow, miCol, 0, 0);
        x.sbUseMvPart = 1;
        x.sbMvcolPart = mi.mv[1];
        x.sbMvrowPart = mi.mv[0];
      }
      final ySadLast = ySad;
      final ySadThr = sf.shortCircuitLowTempVar != 0 ? (ySad * 7) >> 3 : ySad;
      if (ySadG < ySadThr) {
        _setupPrePlanes(0, yv12G!, miRow, miCol);
        mi.ref0 = goldenFrame;
        mi.mv[0] = 0;
        mi.mv[1] = 0;
        ySad = ySadG;
        refFramePartition = goldenFrame;
      } else {
        x.predMv[2 * lastFrame] = mi.mv[0];
        x.predMv[2 * lastFrame + 1] = mi.mv[1];
        refFramePartition = lastFrame;
      }
      _setRefPtrs(mi.ref0, mi.ref1);
      _buildInterPredictorsSb(miRow, miCol, block64x64, 0, 2);
      if (useSkinDetection != 0) {
        x.sbIsSkin = _skinSbSplit(lowRes, miRow, miCol, forceSplit);
      }
      final dst = x.planes[0].dst;
      d = dst.buf;
      dOff = dst.off;
      dp = dst.stride;
      if (segmentId == _crSegmentIdBase && ySad < vbpThresholdSad) {
        if (miCol + 4 < cm.miCols && miRow + 4 < cm.miRows) {
          _setBlockSize(miRow, miCol, block64x64);
          x.varianceLow[0] = 1;
          _chromaCheck(bsize, ySad, isKeyFrame);
          if (sf.copyPartitionFlag != 0) {
            _updatePrevPartition(segmentId, miRow, miCol, sbOffset);
          }
          return;
        }
      }
      if (sf.copyPartitionFlag != 0 &&
          ySadLast < vbpThresholdCopy &&
          _copyPartitioning(miRow, miCol, segmentId, sbOffset)) {
        _chromaCheck(bsize, ySad, isKeyFrame);
        return;
      }
    } else {
      d = _varOffs;
      dOff = 0;
      dp = 0;
    }

    final useVt2 = lowRes && threshold4x4avg < _int64Max;
    if (useVt2) _vt2.clear();

    for (var i = 0; i < 4; i++) {
      final x32 = (i & 1) << 5;
      final y32 = (i >> 1) << 5;
      final i2 = i << 2;
      forceSplit[i + 1] = false;
      avg16x16[i] = 0;
      maxvar16x16[i] = 0;
      minvar16x16[i] = _intMax;
      for (var j = 0; j < 4; j++) {
        final x16 = x32 + ((j & 1) << 4);
        final y16 = y32 + ((j >> 1) << 4);
        final splitIndex = 5 + i2 + j;
        final local16 = i2 + j;
        final pv16 = (_vtLevelBase[2] + local16) * 5;
        forceSplit[splitIndex] = false;
        variance4x4downsample[i2 + j] = 0;
        if (!isKeyFrame) {
          _fillVariance8x8avg(s, so, sp, d, dOff, dp, x16, y16, local16,
              pixelsWide, pixelsHigh, isKeyFrame);
          vt.fillTree(2, local16);
          vt.getVariance(pv16);
          final v = vt.variance[pv16];
          avg16x16[i] += v;
          if (v < minvar16x16[i]) minvar16x16[i] = v;
          if (v > maxvar16x16[i]) maxvar16x16[i] = v;
          if (v > thresholds[2]) {
            forceSplit[splitIndex] = true;
            forceSplit[i + 1] = true;
            forceSplit[0] = true;
          } else if (computeMinmaxVariance &&
              v > thresholds[1] &&
              !_crBoosted(segmentId)) {
            final minmax = _computeMinmax8x8(
                s, so, sp, d, dOff, dp, x16, y16, pixelsWide, pixelsHigh);
            var threshMinmax = vbpThresholdMinmax;
            if (x.contentStateSb == _kVeryHighSad) {
              threshMinmax = threshMinmax << 1;
            }
            if (minmax > threshMinmax) {
              forceSplit[splitIndex] = true;
              forceSplit[i + 1] = true;
              forceSplit[0] = true;
            }
          }
        }
        if (isKeyFrame || (lowRes && vt.variance[pv16] > threshold4x4avg)) {
          forceSplit[splitIndex] = false;
          variance4x4downsample[i2 + j] = 1;
          final t = isKeyFrame ? vt : _vt2;
          for (var k = 0; k < 4; k++) {
            final x8 = x16 + ((k & 1) << 3);
            final y8 = y16 + ((k >> 1) << 3);
            _fillVariance4x4avg(t, s, so, sp, d, dOff, dp, x8, y8,
                local16 * 4 + k, pixelsWide, pixelsHigh, isKeyFrame);
          }
        }
      }
    }
    if (ne.enabled != 0) noiseLevel = ne.extractLevel();
    avg32x32 = 0;
    for (var i = 0; i < 4; i++) {
      final i2 = i << 2;
      for (var j = 0; j < 4; j++) {
        if (variance4x4downsample[i2 + j] == 1) {
          final t = !isKeyFrame ? _vt2 : vt;
          final local16 = i2 + j;
          for (var m = 0; m < 4; m++) {
            t.fillTree(3, local16 * 4 + m);
          }
          t.fillTree(2, local16);
          final pv16 = (_vtLevelBase[2] + local16) * 5;
          t.getVariance(pv16);
          if (t.variance[pv16] > thresholds[2]) {
            forceSplit[5 + i2 + j] = true;
            forceSplit[i + 1] = true;
            forceSplit[0] = true;
          }
        }
      }
      vt.fillTree(1, i);
      if (!forceSplit[i + 1]) {
        final pv32 = (_vtLevelBase[1] + i) * 5;
        vt.getVariance(pv32);
        final var32x32 = vt.variance[pv32];
        maxVar32x32 = _imax(var32x32, maxVar32x32);
        minVar32x32 = _imin(var32x32, minVar32x32);
        if (var32x32 > thresholds[1] ||
            (!isKeyFrame &&
                var32x32 > (thresholds[1] >> 1) &&
                var32x32 > (avg16x16[i] >> 1))) {
          forceSplit[i + 1] = true;
          forceSplit[0] = true;
        } else if (!isKeyFrame &&
            noiseLevel < _kLow &&
            cm.height <= 360 &&
            (maxvar16x16[i] - minvar16x16[i]) > (thresholds[1] >> 1) &&
            maxvar16x16[i] > thresholds[1]) {
          forceSplit[i + 1] = true;
          forceSplit[0] = true;
        }
        avg32x32 += var32x32;
      }
    }
    if (!forceSplit[0]) {
      vt.fillTree(0, 0);
      vt.getVariance(0);
      if (!isKeyFrame &&
          noiseLevel >= _kMedium &&
          vt.variance[0] > (9 * avg32x32) >> 5) {
        forceSplit[0] = true;
      } else if (!isKeyFrame &&
          noiseLevel < _kMedium &&
          (maxVar32x32 - minVar32x32) > 3 * (thresholds[0] >> 3) &&
          maxVar32x32 > thresholds[0] >> 1) {
        forceSplit[0] = true;
      }
    }

    if (miCol + 8 > cm.miCols ||
        miRow + 8 > cm.miRows ||
        !_setVtPartitioning(vt, 0, 0, block64x64, miRow, miCol, thresholds[0],
            block16x16, forceSplit[0])) {
      for (var i = 0; i < 4; ++i) {
        final x32 = (i & 1) << 2;
        final y32 = (i >> 1) << 2;
        final i2 = i << 2;
        if (!_setVtPartitioning(vt, 1, i, block32x32, miRow + y32, miCol + x32,
            thresholds[1], block16x16, forceSplit[i + 1])) {
          for (var j = 0; j < 4; ++j) {
            final x16 = (j & 1) << 1;
            final y16 = (j >> 1) << 1;
            final t =
                (!isKeyFrame && variance4x4downsample[i2 + j] == 1) ? _vt2 : vt;
            final local16 = i2 + j;
            if (!_setVtPartitioning(
                t,
                2,
                local16,
                block16x16,
                miRow + y32 + y16,
                miCol + x32 + x16,
                thresholds[2],
                vbpBsizeMin,
                forceSplit[5 + i2 + j])) {
              for (var k = 0; k < 4; ++k) {
                final x8 = k & 1;
                final y8 = k >> 1;
                if (use4x4Partition) {
                  if (!_setVtPartitioning(
                      t,
                      3,
                      local16 * 4 + k,
                      block8x8,
                      miRow + y32 + y16 + y8,
                      miCol + x32 + x16 + x8,
                      thresholds[3],
                      block8x8,
                      false)) {
                    _setBlockSize(miRow + y32 + y16 + y8,
                        miCol + x32 + x16 + x8, block4x4);
                  }
                } else {
                  _setBlockSize(
                      miRow + y32 + y16 + y8, miCol + x32 + x16 + x8, block8x8);
                }
              }
            }
          }
        }
      }
    }

    if (!cm.frameIsIntraOnly && sf.copyPartitionFlag != 0) {
      _updatePrevPartition(segmentId, miRow, miCol, sbOffset);
    }
    if (sf.shortCircuitLowTempVar != 0) {
      _setLowTempVarFlag(thresholds, refFramePartition, miCol, miRow);
    }
    _chromaCheck(bsize, ySad, isKeyFrame);
  }
}
