part of '../encoder.dart';

/// mode_idx[ref][mode offset].
const List<int> _modeIdx = [
  _thrDc, _thrVPred, _thrHPred, _thrTm, //
  _thrNearestMv, _thrNearMv, _thrZeroMv, _thrNewMv,
  _thrNearestG, _thrNearG, _thrZeroG, _thrNewG,
  _thrNearestA, _thrNearA, _thrZeroA, _thrNewA,
];

const List<int> _intraModeList = [dcPred, vPred, hPred, tmPred];

/// ref_mode_set (RT_INTER_MODES): (ref, mode).
const List<int> _refModeSet = [
  lastFrame, zeroMv, lastFrame, nearestMv, goldenFrame, zeroMv, //
  lastFrame, nearMv, lastFrame, newMv, goldenFrame, nearestMv,
  goldenFrame, nearMv, goldenFrame, newMv, altrefFrame, zeroMv,
  altrefFrame, nearestMv, altrefFrame, nearMv, altrefFrame, newMv,
];

const List<List<int>> _posShift16x16 = [
  [9, 10, 13, 14],
  [11, 12, 15, 16],
  [17, 18, 21, 22],
  [19, 20, 23, 24],
];

/// mode_offset.
int _modeOffset(int mode) {
  if (mode >= nearestMv) return mode - nearestMv;
  switch (mode) {
    case dcPred:
      return 0;
    case vPred:
      return 1;
    case hPred:
      return 2;
    case tmPred:
      return 3;
    default:
      return -1;
  }
}

// Outputs of the model functions.
int _mRate = 0, _mDist = 0, _mVar = 0, _mSse = 0, _mEarlyTerm = 0;

final Uint32List _sse8x8 = Uint32List(64), _var8x8 = Uint32List(64);
final Int32List _sum8x8 = Int32List(64);
final Uint32List _sse16 = Uint32List(16), _var16 = Uint32List(16);
final Int32List _sum16 = Int32List(16);
final Uint32List _sse32 = Uint32List(4), _var32 = Uint32List(4);
final Int32List _sum32 = Int32List(4);

/// VP9_VAR_OFFS.
final Uint8List _varOffs = Uint8List(64)..fillRange(0, 64, 128);

/// Non-RD mode decision: vp9/encoder/vp9_pickmode.c.
extension _PickMode on _Enc {
  /// vp9_get_sby_perpixel_variance.
  int _getSbyPerpixelVariance(_Buf2d ref, int bs) {
    final v = vpxVariance(ref.buf, ref.off, ref.stride, _varOffs, 0, 0,
        4 * num4x4BlocksWideLookup[bs], 4 * num4x4BlocksHighLookup[bs]);
    final n = numPelsLog2Lookup[bs];
    return (v + (1 << (n - 1))) >> n;
  }

  /// vp9_mv_pred.
  void _mvPred(_Buf2d refY, int refFrame, int blockSize) {
    var zeroSeen = false;
    var bestIndex = 0;
    var bestSad = _intMax;
    var maxMv = 0;
    final src = x.planes[0].src;
    final numMvRefs = 2 + (blockSize < x.maxPartitionSize ? 1 : 0);
    final refMvs = x.mbmiExt.refMvs;
    final lo = refFrame * 4;
    final pr = Int32List(6)
      ..[0] = refMvs[lo]
      ..[1] = refMvs[lo + 1]
      ..[2] = refMvs[lo + 2]
      ..[3] = refMvs[lo + 3]
      ..[4] = x.predMv[2 * refFrame]
      ..[5] = x.predMv[2 * refFrame + 1];
    final nearSameNearest =
        refMvs[lo] == refMvs[lo + 2] && refMvs[lo + 1] == refMvs[lo + 3];
    final w = 4 * num4x4BlocksWideLookup[blockSize];
    final h = 4 * num4x4BlocksHighLookup[blockSize];
    for (var i = 0; i < numMvRefs; ++i) {
      final r = pr[2 * i], c = pr[2 * i + 1];
      if (r == _int16Max || c == _int16Max) continue;
      if (i == 1 && nearSameNearest) continue;
      final fpRow = (r + 3 + (r >= 0 ? 1 : 0)) >> 3;
      final fpCol = (c + 3 + (c >= 0 ? 1 : 0)) >> 3;
      maxMv = _imax(maxMv, _imax(_iabs(r), _iabs(c)) >> 3);
      if (fpRow == 0 && fpCol == 0 && zeroSeen) continue;
      zeroSeen |= fpRow == 0 && fpCol == 0;
      final thisSad = vpxSad(src.buf, src.off, src.stride, refY.buf,
          refY.off + refY.stride * fpRow + fpCol, refY.stride, w, h);
      if (thisSad < bestSad) {
        bestSad = thisSad;
        bestIndex = i;
      }
    }
    x.mvBestRefIndex[refFrame] = bestIndex;
    x.maxMvContext[refFrame] = maxMv;
    x.predMvSad[refFrame] = bestSad;
  }

  /// calculate_tx_size.
  int _calculateTxSize(int bsize, int variance, int sse, int acThr,
      int sourceVariance, bool isIntra) {
    var txSize = 0;
    final varThresh = isIntra ? acThr & 0xffffffff : 1;
    var limitTx = true;
    if (aqMode == 3 && (sourceVariance == 0 || variance < varThresh)) {
      limitTx = false;
    }
    if (cm.txMode == txModeSelect) {
      if (sse > ((variance << 2) & 0xffffffff)) {
        txSize =
            _imin(maxTxsizeLookup[bsize], txModeToBiggestTxSize[cm.txMode]);
      } else {
        txSize = tx8x8;
      }
      if (aqMode == 3 && limitTx && _crBoosted(x.mi.segmentId)) {
        txSize = tx8x8;
      } else if (txSize > tx16x16 && limitTx) {
        txSize = tx16x16;
      }
    } else {
      txSize = _imin(maxTxsizeLookup[bsize], txModeToBiggestTxSize[cm.txMode]);
    }
    return txSize;
  }

  /// ac_thr_factor.
  int _acThrFactor(int normSum) {
    if (speed >= 8 && normSum < 5) {
      return (cm.width <= 640 && cm.height <= 480) ? 4 : 2;
    }
    return 1;
  }

  /// calculate_variance.
  void _calculateVariance(int bw, int bh, int txSize, Uint32List sseI,
      Int32List sumI, Uint32List varO, Uint32List sseO, Int32List sumO) {
    final unitSize = txsizeToBsize[txSize];
    final nw = 1 << (bw - bWidthLog2Lookup[unitSize]);
    final nh = 1 << (bh - bHeightLog2Lookup[unitSize]);
    var k = 0;
    for (var i = 0; i < nh; i += 2) {
      for (var j = 0; j < nw; j += 2) {
        sseO[k] = sseI[i * nw + j] +
            sseI[i * nw + j + 1] +
            sseI[(i + 1) * nw + j] +
            sseI[(i + 1) * nw + j + 1];
        sumO[k] = sumI[i * nw + j] +
            sumI[i * nw + j + 1] +
            sumI[(i + 1) * nw + j] +
            sumI[(i + 1) * nw + j + 1];
        final kSqr = ((sumO[k] * sumO[k]) >>
                (bWidthLog2Lookup[unitSize] +
                    bHeightLog2Lookup[unitSize] +
                    6)) &
            0xffffffff;
        varO[k] = sseO[k] > kSqr ? sseO[k] - kSqr : kSqr - sseO[k];
        k++;
      }
    }
  }

  /// model_rd_for_sb_y_large.
  void _modelRdForSbYLarge(
      int bsize, int miRow, int miCol, Int32List flagPreduvComputed) {
    final p = x.planes[0];
    final dcQuant = p.q.dequant[0], acQuant = p.q.dequant[1];
    var dcThr = (dcQuant * dcQuant) >> 6;
    var acThr = (acQuant * acQuant) >> 6;
    final bw = bWidthLog2Lookup[bsize];
    final bh = bHeightLog2Lookup[bsize];
    final num8x8 = 1 << (bw + bh - 2);
    var skipDc = false;
    // block_variance.
    var sse = 0, sum = 0, k = 0;
    final w = 4 << bw, h = 4 << bh;
    for (var i = 0; i < h; i += 8) {
      for (var j = 0; j < w; j += 8) {
        vpxGetVar(p.src.buf, p.src.off + p.src.stride * i + j, p.src.stride,
            p.dst.buf, p.dst.off + p.dst.stride * i + j, p.dst.stride, 8, 8);
        _sse8x8[k] = varSse;
        _sum8x8[k] = varSum;
        sse = (sse + varSse) & 0xffffffff;
        sum += varSum;
        final kSqr = ((varSum * varSum) >> 6) & 0xffffffff;
        _var8x8[k] = varSse > kSqr ? varSse - kSqr : kSqr - varSse;
        k++;
      }
    }
    final sumSqr = (((sum * sum) & 0xffffffff) >> (bw + bh + 4));
    final variance = sse > sumSqr ? sse - sumSqr : sumSqr - sse;
    _mVar = variance;
    _mSse = sse;
    acThr *= _acThrFactor(_iabs(sum) >> (bw + bh));
    var txSize =
        _calculateTxSize(bsize, variance, sse, acThr, x.sourceVariance, false);
    if (txSize < tx8x8) txSize = tx8x8;
    x.mi.txSize = txSize;
    {
      final num16x16 = num8x8 >> 2;
      final num32x32 = num8x8 >> 4;
      var acTest = true, dcTest = true;
      final num =
          txSize == tx8x8 ? num8x8 : (txSize == tx16x16 ? num16x16 : num32x32);
      final sseTx =
          txSize == tx8x8 ? _sse8x8 : (txSize == tx16x16 ? _sse16 : _sse32);
      final varTx =
          txSize == tx8x8 ? _var8x8 : (txSize == tx16x16 ? _var16 : _var32);
      if (txSize >= tx16x16) {
        _calculateVariance(
            bw, bh, tx8x8, _sse8x8, _sum8x8, _var16, _sse16, _sum16);
      }
      if (txSize == tx32x32) {
        _calculateVariance(
            bw, bh, tx16x16, _sse16, _sum16, _var32, _sse32, _sum32);
      }
      x.skipTxfm[0] = _skipTxfmNone;
      for (k = 0; k < num; k++) {
        if (!(varTx[k] < acThr || variance == 0)) {
          acTest = false;
          break;
        }
      }
      for (k = 0; k < num; k++) {
        if (!(((sseTx[k] - varTx[k]) & 0xffffffff) < dcThr ||
            sse == variance)) {
          dcTest = false;
          break;
        }
      }
      if (acTest) {
        x.skipTxfm[0] = _skipTxfmAcOnly;
        if (dcTest) x.skipTxfm[0] = _skipTxfmAcDc;
      } else if (dcTest) {
        skipDc = true;
      }
    }
    if (x.skipTxfm[0] == _skipTxfmAcDc) {
      _mRate = 0;
      _mDist = (sse << 4) & 0xffffffff;
      for (var i = 1; i <= 2; i++) {
        final pu = x.planes[i];
        final uvTxSize = _uvTxSize(x.mi, pu.ssX, pu.ssY);
        final unitSize = txsizeToBsize[uvTxSize];
        final uvBsize = _planeBsize(bsize, pu.ssX, pu.ssY);
        final uvBw = bWidthLog2Lookup[uvBsize];
        final uvBh = bHeightLog2Lookup[uvBsize];
        final sf = (uvBw - bWidthLog2Lookup[unitSize]) +
            (uvBh - bHeightLog2Lookup[unitSize]);
        final uvDcThr = (pu.q.dequant[0] * pu.q.dequant[0]) >> (6 - sf);
        final uvAcThr = (pu.q.dequant[1] * pu.q.dequant[1]) >> (6 - sf);
        _buildInterPredictorsSb(miRow, miCol, bsize, i, i);
        flagPreduvComputed[i - 1] = 1;
        final varUv = vpxVariance(
            pu.src.buf,
            pu.src.off,
            pu.src.stride,
            pu.dst.buf,
            pu.dst.off,
            pu.dst.stride,
            4 * num4x4BlocksWideLookup[uvBsize],
            4 * num4x4BlocksHighLookup[uvBsize]);
        final sseUv = varSse;
        if ((varUv < uvAcThr || varUv == 0) &&
            (((sseUv - varUv) & 0xffffffff) < uvDcThr || sseUv == varUv)) {
          if (i == 2) _mEarlyTerm = 1;
        } else {
          break;
        }
      }
      return;
    }
    if (!skipDc) {
      _modelRdFromVarLapndz((sse - variance) & 0xffffffff,
          numPelsLog2Lookup[bsize], dcQuant >> 3);
      _mRate = _modelRate >> 1;
      _mDist = _modelDist << 3;
    } else {
      _mRate = 0;
      _mDist = ((sse - variance) << 4) & 0xffffffff;
    }
    _modelRdFromVarLapndz(variance, numPelsLog2Lookup[bsize], acQuant >> 3);
    _mRate += _modelRate;
    _mDist += _modelDist << 4;
  }

  /// model_rd_for_sb_y.
  void _modelRdForSbY(int bsize, bool isIntra) {
    final p = x.planes[0];
    final dcThr = p.q.quantThred[0] >> 6;
    final acThr = p.q.quantThred[1] >> 6;
    final dcQuant = p.q.dequant[0], acQuant = p.q.dequant[1];
    final variance = vpxVariance(
        p.src.buf,
        p.src.off,
        p.src.stride,
        p.dst.buf,
        p.dst.off,
        p.dst.stride,
        4 * num4x4BlocksWideLookup[bsize],
        4 * num4x4BlocksHighLookup[bsize]);
    final sse = varSse;
    var skipDc = false;
    _mVar = variance;
    _mSse = sse;
    x.mi.txSize = _calculateTxSize(
        bsize, variance, sse, acThr, x.sourceVariance, isIntra);
    {
      final unitSize = txsizeToBsize[x.mi.txSize];
      final numBlkLog2 =
          (bWidthLog2Lookup[bsize] - bWidthLog2Lookup[unitSize]) +
              (bHeightLog2Lookup[bsize] - bHeightLog2Lookup[unitSize]);
      final sseTx = sse >> numBlkLog2;
      final varTx = variance >> numBlkLog2;
      x.skipTxfm[0] = _skipTxfmNone;
      if (varTx < acThr || variance == 0) {
        x.skipTxfm[0] = _skipTxfmAcOnly;
        if (((sseTx - varTx) & 0xffffffff) < dcThr || sse == variance) {
          x.skipTxfm[0] = _skipTxfmAcDc;
        }
      } else {
        if (((sseTx - varTx) & 0xffffffff) < dcThr || sse == variance) {
          skipDc = true;
        }
      }
    }
    if (x.skipTxfm[0] == _skipTxfmAcDc) {
      _mRate = 0;
      _mDist = (sse << 4) & 0xffffffff;
      return;
    }
    if (!skipDc) {
      _modelRdFromVarLapndz((sse - variance) & 0xffffffff,
          numPelsLog2Lookup[bsize], dcQuant >> 3);
      _mRate = _modelRate >> 1;
      _mDist = _modelDist << 3;
    } else {
      _mRate = 0;
      _mDist = ((sse - variance) << 4) & 0xffffffff;
    }
    _modelRdFromVarLapndz(variance, numPelsLog2Lookup[bsize], acQuant >> 3);
    _mRate += _modelRate;
    _mDist += _modelDist << 4;
  }

  /// block_yrd: updates [rdc]; returns skippable and sets [_yrdSse].
  bool _blockYrd(_RdCost rdc, int sseIn, int bsize, int txSize, bool rdComputed,
      bool isIntra) {
    final p = x.planes[0];
    final n4w = num4x4BlocksWideLookup[bsize];
    final n4h = num4x4BlocksHighLookup[bsize];
    final step = 1 << (txSize << 1);
    final blockStep = 1 << txSize;
    final maxW = n4w + (x.mbToRightEdge >= 0 ? 0 : x.mbToRightEdge >> 5);
    final maxH = n4h + (x.mbToBottomEdge >= 0 ? 0 : x.mbToBottomEdge >> 5);
    var eobCost = 0;
    final bw = 4 * n4w, bh = 4 * n4h;
    var sse = sseIn;
    if (sf.useSimpleBlockYrd != 0 &&
        cm.frameType != keyFrame &&
        bsize < block32x32) {
      if (!rdComputed) {
        _modelRdForSbY(bsize, isIntra);
        rdc.rate = _mRate;
        rdc.dist = _mDist;
      }
      _yrdSse = _intMax;
      return false;
    }
    vpxSubtractBlock(bh, bw, p.srcDiff, 0, bw, p.src.buf, p.src.off,
        p.src.stride, p.dst.buf, p.dst.off, p.dst.stride);
    var skippable = true;
    var block = 0;
    final scan = _scanTab[txSize][0];
    for (var r = 0; r < maxH; r += blockStep) {
      for (var c = 0; c < n4w; c += blockStep) {
        if (c < maxW) {
          final off = block * 16;
          final srcDiff = (r * bw + c) << 2;
          switch (txSize) {
            case tx16x16:
              vpxHadamard16x16(p.srcDiff, srcDiff, bw, p.coeff, off);
              p.eobs[block] = vp9QuantizeFp(
                  p.coeff, off, 256, p.q, p.qcoeff, off, p.dqcoeff, off, scan);
            case tx8x8:
              vpxHadamard8x8(p.srcDiff, srcDiff, bw, p.coeff, off);
              p.eobs[block] = vp9QuantizeFp(
                  p.coeff, off, 64, p.q, p.qcoeff, off, p.dqcoeff, off, scan);
            default:
              _fwdTxfm4x4(p.srcDiff, srcDiff, bw, p.coeff, off);
              p.eobs[block] = vp9QuantizeFp(
                  p.coeff, off, 16, p.q, p.qcoeff, off, p.dqcoeff, off, scan);
          }
          skippable &= p.eobs[block] == 0;
          eobCost += 1;
        }
        block += step;
      }
    }
    rdc.rate = 0;
    if (sse < _int64Max) {
      sse = (sse << 6) >> 2;
      if (skippable) {
        rdc.dist = sse;
        _yrdSse = sse;
        return true;
      }
    }
    block = 0;
    rdc.dist = 0;
    for (var r = 0; r < maxH; r += blockStep) {
      for (var c = 0; c < n4w; c += blockStep) {
        if (c < maxW) {
          final off = block * 16;
          final eob = p.eobs[block];
          if (eob == 1) {
            rdc.rate += _iabs(p.qcoeff[off]);
          } else if (eob > 1) {
            rdc.rate += vpxSatd(p.qcoeff, off, step << 4);
          }
          rdc.dist +=
              vp9BlockErrorFp(p.coeff, off, p.dqcoeff, off, step << 4) >> 2;
        }
        block += step;
      }
    }
    rdc.rate <<= 2 + _probCostShift;
    rdc.rate += eobCost << _probCostShift;
    _yrdSse = sse;
    return skippable;
  }

  /// model_rd_for_sb_uv; [varY] / [sseY] in [_mVar] / [_mSse] are updated.
  void _modelRdForSbUv(
      int planeBsize, _RdCost rdc, int startPlane, int stopPlane) {
    var totVar = _mVar, totSse = _mSse;
    rdc.rate = 0;
    rdc.dist = 0;
    for (var i = startPlane; i <= stopPlane; ++i) {
      final p = x.planes[i];
      final dcQuant = p.q.dequant[0], acQuant = p.q.dequant[1];
      final bs = planeBsize;
      if (x.colorSensitivity[i - 1] == 0) continue;
      final variance = vpxVariance(
          p.src.buf,
          p.src.off,
          p.src.stride,
          p.dst.buf,
          p.dst.off,
          p.dst.stride,
          4 * num4x4BlocksWideLookup[bs],
          4 * num4x4BlocksHighLookup[bs]);
      final sse = varSse;
      totVar = (totVar + variance) & 0xffffffff;
      totSse = (totSse + sse) & 0xffffffff;
      _modelRdFromVarLapndz(
          sse - variance, numPelsLog2Lookup[bs], dcQuant >> 3);
      rdc.rate += _modelRate >> 1;
      rdc.dist += _modelDist << 3;
      _modelRdFromVarLapndz(variance, numPelsLog2Lookup[bs], acQuant >> 3);
      rdc.rate += _modelRate;
      rdc.dist += _modelDist << 4;
    }
    _mVar = totVar;
    _mSse = totSse;
  }

  /// encode_breakout_test.
  void _encodeBreakoutTest(
      int bsize,
      int miRow,
      int miCol,
      int refFrame,
      int thisMode,
      int varY,
      int sseY,
      List<List<_Buf2d>> yv12Mb,
      _RdCost rdc,
      Int32List flagPreduvComputed) {
    final mi = x.mi;
    final uvSize = _planeBsize(bsize, 1, 1);
    final variance = varY, sse = sseY;
    int threshAc, threshDc;
    var motionLow = true;
    if (mi.mv[0] > 64 || mi.mv[0] < -64 || mi.mv[1] > 64 || mi.mv[1] < -64) {
      motionLow = false;
    }
    if (x.encodeBreakout > 0 && motionLow) {
      const maxThresh = 36000;
      final minThresh = _imin(x.encodeBreakout << 4, maxThresh);
      final dq = x.planes[0].q.dequant;
      threshAc = (dq[1] * dq[1]) >> 3;
      threshAc = _clampI(threshAc, minThresh, maxThresh);
      threshAc >>= 8 - (bWidthLog2Lookup[bsize] + bHeightLog2Lookup[bsize]);
      threshDc = (dq[0] * dq[0]) >> 6;
    } else {
      threshAc = 0;
      threshDc = 0;
    }
    if (variance <= threshAc && ((sse - variance) & 0xffffffff) <= threshDc) {
      var threshAcUv = threshAc, threshDcUv = threshDc;
      if (x.sbIsSkin != 0) {
        threshAcUv = 0;
        threshDcUv = 0;
      }
      if (flagPreduvComputed[0] == 0 || flagPreduvComputed[1] == 0) {
        x.planes[1].pre[0].copyFrom(yv12Mb[refFrame][1]);
        x.planes[2].pre[0].copyFrom(yv12Mb[refFrame][2]);
        _buildInterPredictorsSb(miRow, miCol, bsize, 1, 2);
      }
      final w = 4 * num4x4BlocksWideLookup[uvSize];
      final h = 4 * num4x4BlocksHighLookup[uvSize];
      final pu = x.planes[1];
      final varU = vpxVariance(pu.src.buf, pu.src.off, pu.src.stride,
          pu.dst.buf, pu.dst.off, pu.dst.stride, w, h);
      final sseU = varSse;
      if (((varU << 2) & 0xffffffff) <= threshAcUv &&
          ((sseU - varU) & 0xffffffff) <= threshDcUv) {
        final pv = x.planes[2];
        final varV = vpxVariance(pv.src.buf, pv.src.off, pv.src.stride,
            pv.dst.buf, pv.dst.off, pv.dst.stride, w, h);
        final sseV = varSse;
        if (((varV << 2) & 0xffffffff) <= threshAcUv &&
            ((sseV - varV) & 0xffffffff) <= threshDcUv) {
          x.skip = 1;
          rdc.rate = interModeCost[
              x.mbmiExt.modeContext[refFrame] * 4 + _interOffset(thisMode)];
          rdc.dist = (sse << 4) & 0xffffffff;
        }
      }
    }
  }

  /// estimate_block_intra.
  void _estimateBlockIntra(
      int plane, int block, int row, int col, int planeBsize, int txSize) {
    final p = x.planes[plane];
    final bsizeTx = txsizeToBsize[txSize];
    final srcBase = p.src.off, dstBase = p.dst.off;
    final srcStride = p.src.stride, dstStride = p.dst.stride;
    final thisRdc = _RdCost();
    p.src.off = srcBase + 4 * (row * srcStride + col);
    p.dst.off = dstBase + 4 * (row * dstStride + col);
    if (x.skipEncode != 0) {
      _predictIntraBlock(
          bWidthLog2Lookup[planeBsize],
          txSize,
          _eiMode,
          p.src.buf,
          p.src.off,
          srcStride,
          p.dst.buf,
          p.dst.off,
          dstStride,
          col,
          row,
          plane);
    } else {
      _predictIntraBlock(
          bWidthLog2Lookup[planeBsize],
          txSize,
          _eiMode,
          p.dst.buf,
          p.dst.off,
          dstStride,
          p.dst.buf,
          p.dst.off,
          dstStride,
          col,
          row,
          plane);
    }
    if (plane == 0) {
      final s = _blockYrd(
          thisRdc, _int64Max, bsizeTx, _imin(txSize, tx16x16), false, true);
      // block_yrd overwrites *skippable: only the last transform block counts.
      _eiSkippable = s;
    } else {
      _mVar = 0;
      _mSse = 0;
      _modelRdForSbUv(bsizeTx, thisRdc, plane, plane);
    }
    p.src.off = srcBase;
    p.dst.off = dstBase;
    _eiRdc.rate += thisRdc.rate;
    _eiRdc.dist += thisRdc.dist;
  }

  /// vp9_pick_intra_mode.
  void _pickIntraMode(_RdCost rdCost, int bsize, _PickModeContext ctx) {
    final mi = x.mi;
    final thisRdc = _RdCost(), bestRdc = _RdCost();
    final intraTxSize =
        _imin(maxTxsizeLookup[bsize], txModeToBiggestTxSize[cm.txMode]);
    final a = _aboveBlockMode(mi, x.aboveMi, 0);
    final l = _leftBlockMode(mi, x.leftMi, 0);
    final bmodeCosts = (a * 10 + l) * 10;
    bestRdc.reset();
    thisRdc.reset();
    mi.ref0 = intraFrame;
    mi.interpFilter = switchableFilters;
    mi.mv[0] = _invalidMvComp;
    mi.mv[1] = _invalidMvComp;
    mi.uvMode = dcPred;
    x.skipTxfm.fillRange(0, 12, 0);
    for (var thisMode = dcPred; thisMode <= hPred; ++thisMode) {
      thisRdc.dist = 0;
      thisRdc.rate = 0;
      _eiMode = thisMode;
      _eiSkippable = true;
      _eiRdc = thisRdc;
      mi.txSize = intraTxSize;
      _foreachTransformedBlockInPlane(bsize, 0, _estimateBlockIntra);
      final skipProb = cm.fc[fcSkipProbs + _skipContext(x)];
      if (_eiSkippable) {
        x.skipTxfm[0] = _skipTxfmAcDc;
        thisRdc.rate = _costBit(skipProb, 1);
      } else {
        x.skipTxfm[0] = _skipTxfmNone;
        thisRdc.rate += _costBit(skipProb, 0);
      }
      thisRdc.rate += yModeCosts[bmodeCosts + thisMode];
      thisRdc.rdcost = _rdcost(x.rdmult, x.rddiv, thisRdc.rate, thisRdc.dist);
      if (thisRdc.rdcost < bestRdc.rdcost) {
        bestRdc.copyFrom(thisRdc);
        mi.mode = thisMode;
      }
    }
    rdCost.copyFrom(bestRdc);
  }

  /// get_force_skip_low_temp_var.
  int _getForceSkipLowTempVar(Uint8List vl, int miRow, int miCol, int bsize) {
    final i = (miRow & 7) >> 1;
    final j = (miCol & 7) >> 1;
    var f = 0;
    if (bsize == block64x64) {
      f = vl[0];
    } else if (bsize == block64x32) {
      if ((miCol & 7) == 0 && (miRow & 7) == 0) {
        f = vl[1];
      } else if ((miCol & 7) == 0 && (miRow & 7) != 0) {
        f = vl[2];
      }
    } else if (bsize == block32x64) {
      if ((miCol & 7) == 0 && (miRow & 7) == 0) {
        f = vl[3];
      } else if ((miCol & 7) != 0 && (miRow & 7) == 0) {
        f = vl[4];
      }
    } else if (bsize == block32x32) {
      if ((miCol & 7) == 0 && (miRow & 7) == 0) {
        f = vl[5];
      } else if ((miCol & 7) != 0 && (miRow & 7) == 0) {
        f = vl[6];
      } else if ((miCol & 7) == 0 && (miRow & 7) != 0) {
        f = vl[7];
      } else if ((miCol & 7) != 0 && (miRow & 7) != 0) {
        f = vl[8];
      }
    } else if (bsize == block16x16) {
      f = vl[_posShift16x16[i][j]];
    } else if (bsize == block32x16) {
      final j2 = ((miCol + 2) & 7) >> 1;
      f = (vl[_posShift16x16[i][j]] != 0 && vl[_posShift16x16[i][j2]] != 0)
          ? 1
          : 0;
    } else if (bsize == block16x32) {
      final i2 = ((miRow + 2) & 7) >> 1;
      f = (vl[_posShift16x16[i][j]] != 0 && vl[_posShift16x16[i2][j]] != 0)
          ? 1
          : 0;
    }
    return f;
  }

  /// combined_motion_search; the MV goes to frame_mv at [fmOff] and the
  /// rate to [_rateMv].
  bool _combinedMotionSearch(int bsize, int miRow, int miCol, Int32List fm,
      int fmOff, int bestRdSofar) {
    final mi = x.mi;
    final stepParam = sf.fullpelSearchStepParam;
    final sadpb = x.sadperbit16;
    final ref = mi.ref0;
    final refRow = x.mbmiExt.refMvs[ref * 4];
    final refCol = x.mbmiExt.refMvs[ref * 4 + 1];
    final tmpMvLimits = _MvLimits()..copyFrom(x.mvLimits);
    _setMvSearchRange(x.mvLimits, refRow, refCol);
    if (speed > 5 && x.lowvarHighsumdiff != 0) {
      x.mvLimits.colMin = _imax(x.mvLimits.colMin, -10);
      x.mvLimits.rowMin = _imax(x.mvLimits.rowMin, -10);
      x.mvLimits.colMax = _imin(x.mvLimits.colMax, 10);
      x.mvLimits.rowMax = _imin(x.mvLimits.rowMax, 10);
    }
    int mvpRow, mvpCol;
    if (x.mvBestRefIndex[ref] < 2) {
      final k = x.mvBestRefIndex[ref];
      mvpRow = x.mbmiExt.refMvs[ref * 4 + 2 * k];
      mvpCol = x.mbmiExt.refMvs[ref * 4 + 2 * k + 1];
    } else {
      mvpRow = x.predMv[2 * ref];
      mvpCol = x.predMv[2 * ref + 1];
    }
    mvpCol = (mvpCol.toSigned(16)) >> 3;
    mvpRow = (mvpRow.toSigned(16)) >> 3;
    int tmpRow, tmpCol;
    if (x.sbUseMvPart != 0) {
      tmpRow = x.sbMvrowPart >> 3;
      tmpCol = x.sbMvcolPart >> 3;
    } else {
      _fullPixelSearch(bsize, mvpRow, mvpCol, stepParam, sf.searchMethod, sadpb,
          refRow, refCol);
      tmpRow = _bestMvRow;
      tmpCol = _bestMvCol;
    }
    x.mvLimits.copyFrom(tmpMvLimits);
    _rateMv = _mvBitCost(tmpRow * 8, tmpCol * 8, refRow, refCol, _mvCostWeight);
    final rateMode =
        interModeCost[x.mbmiExt.modeContext[ref] * 4 + _interOffset(newMv)];
    final rv =
        !(_rdcost(x.rdmult, x.rddiv, _rateMv + rateMode, 0) > bestRdSofar);
    fm[fmOff] = tmpRow;
    fm[fmOff + 1] = tmpCol;
    if (rv) {
      var subpelForceStop = sf.subpelForceStop;
      if (sf.enableAdaptiveSubpelForceStop != 0) {
        final mvThresh = sf.adaptMvThresh;
        if (_iabs(tmpRow) >= mvThresh || _iabs(tmpCol) >= mvThresh) {
          subpelForceStop = sf.adaptForceStopAbove;
        } else {
          subpelForceStop = sf.adaptForceStopBelow;
        }
      }
      _findBestSubPixelTree(
          bsize,
          tmpRow,
          tmpCol,
          refRow,
          refCol,
          cm.allowHighPrecisionMv,
          x.errorperbit,
          subpelForceStop,
          sf.subpelSearchLevel);
      x.predSse[ref] = _subpelSse;
      fm[fmOff] = _bestMvRow;
      fm[fmOff + 1] = _bestMvCol;
      _rateMv =
          _mvBitCost(_bestMvRow, _bestMvCol, refRow, refCol, _mvCostWeight);
    }
    return rv;
  }

  /// search_new_mv: returns true to skip the mode (-1).
  bool _searchNewMv(
      Int32List fm,
      int refFrame,
      bool gfTemporalRef,
      int bsize,
      int miRow,
      int miCol,
      int bestPredSad,
      int bestSseSofar,
      _RdCost bestRdc) {
    final mi = x.mi;
    final fo = ((newMv * 4) + refFrame) * 2;
    if (refFrame > lastFrame && gfTemporalRef && cbr) {
      if (bsize < block16x16) return true;
      final refRow = x.mbmiExt.refMvs[refFrame * 4];
      final refCol = x.mbmiExt.refMvs[refFrame * 4 + 1];
      final tmpSad =
          _intProMotionEstimation(bsize, miRow, miCol, refRow, refCol);
      if (tmpSad > x.predMvSad[lastFrame]) return true;
      if (tmpSad + (numPelsLog2Lookup[bsize] << 4) > bestPredSad) return true;
      fm[fo] = mi.mv[0];
      fm[fo + 1] = mi.mv[1];
      _rateMv = _mvBitCost(fm[fo], fm[fo + 1], refRow, refCol, _mvCostWeight);
      fm[fo] = fm[fo] >> 3;
      fm[fo + 1] = fm[fo + 1] >> 3;
      _findBestSubPixelTree(
          bsize,
          fm[fo],
          fm[fo + 1],
          refRow,
          refCol,
          cm.allowHighPrecisionMv,
          x.errorperbit,
          sf.subpelForceStop,
          sf.subpelSearchLevel);
      x.predSse[refFrame] = _subpelSse;
      fm[fo] = _bestMvRow;
      fm[fo + 1] = _bestMvCol;
    } else if (!_combinedMotionSearch(
        bsize, miRow, miCol, fm, fo, bestRdc.rdcost)) {
      return true;
    }
    return false;
  }

  /// vp9_NEWMV_diff_bias.
  void _newmvDiffBias(int thisMode, _RdCost rdc, int bsize, int mvRow,
      int mvCol, bool isLastFrame, bool lowvarHighsumdiff, bool isSkin) {
    if (thisMode == newMv) {
      int alRow, alCol;
      var aboveValid = false, leftValid = false;
      var aboveRow = 0, aboveCol = 0, leftRow = 0, leftCol = 0;
      final a = x.aboveMi, l = x.leftMi;
      if (a != null) {
        aboveValid = !(a.mv[0] == _invalidMvComp && a.mv[1] == _invalidMvComp);
        aboveRow = a.mv[0];
        aboveCol = a.mv[1];
      }
      if (l != null) {
        leftValid = !(l.mv[0] == _invalidMvComp && l.mv[1] == _invalidMvComp);
        leftRow = l.mv[0];
        leftCol = l.mv[1];
      }
      if (aboveValid && leftValid) {
        alRow = (aboveRow + leftRow + 1) >> 1;
        alCol = (aboveCol + leftCol + 1) >> 1;
      } else if (aboveValid) {
        alRow = aboveRow;
        alCol = aboveCol;
      } else if (leftValid) {
        alRow = leftRow;
        alCol = leftCol;
      } else {
        alRow = 0;
        alCol = 0;
      }
      final rowDiff = alRow - mvRow;
      final colDiff = alCol - mvCol;
      if (rowDiff > 48 || rowDiff < -48 || colDiff > 48 || colDiff < -48) {
        if (bsize > block32x32) {
          rdc.rdcost = rdc.rdcost << 1;
        } else {
          rdc.rdcost = 3 * rdc.rdcost >> 1;
        }
      }
    }
    if (ne.enabled != 0 &&
        ne.level >= _kMedium &&
        bsize >= block32x32 &&
        isLastFrame &&
        mvRow < 8 &&
        mvRow > -8 &&
        mvCol < 8 &&
        mvCol > -8) {
      rdc.rdcost = 7 * (rdc.rdcost >> 3);
    } else if (lowvarHighsumdiff &&
        !isSkin &&
        bsize >= block16x16 &&
        isLastFrame &&
        mvRow < 16 &&
        mvRow > -16 &&
        mvCol < 16 &&
        mvCol > -16) {
      rdc.rdcost = 7 * (rdc.rdcost >> 3);
    }
  }

  /// search_filter_ref.
  void _searchFilterRef(
      _RdCost thisRdc,
      int miRow,
      int miCol,
      List<_Buf2d> tmp,
      Int32List tmpInUse,
      int bsize,
      bool reuseInterPred,
      bool forceSmoothFilter,
      Int32List flagPreduvComputed,
      bool useModelYrdLarge) {
    final mi = x.mi;
    final pd = x.planes[0];
    final bw = num4x4BlocksWideLookup[bsize] << 2;
    final pfRate = Int64List(3), pfDist = Int64List(3), currRate = Int64List(3);
    final pfVar = Int64List(3), pfSse = Int64List(3);
    final pfTxSize = Int32List(3);
    var bestCost = _int64Max;
    var bestFilter = switchable;
    var currentPred = _thisModePred;
    var skipTxfm = _skipTxfmNone;
    var bestEarlyTerm = 0;
    final bestFlag = Int32List(2);
    final filterStart = forceSmoothFilter ? eightTapSmooth : eightTap;
    const filterEnd = eightTapSmooth;
    for (var filter = filterStart; filter <= filterEnd; ++filter) {
      mi.interpFilter = filter;
      _buildInterPredictorsSb(miRow, miCol, bsize, 0, 0);
      if (useModelYrdLarge) {
        _modelRdForSbYLarge(bsize, miRow, miCol, flagPreduvComputed);
      } else {
        _modelRdForSbY(bsize, false);
      }
      pfRate[filter] = _mRate;
      pfDist[filter] = _mDist;
      pfVar[filter] = _mVar;
      pfSse[filter] = _mSse;
      currRate[filter] = pfRate[filter];
      pfRate[filter] += switchableInterpCosts[
          _switchableInterpContext(x) * 3 + mi.interpFilter];
      final cost = _rdcost(x.rdmult, x.rddiv, pfRate[filter], pfDist[filter]);
      pfTxSize[filter] = mi.txSize;
      if (cost < bestCost) {
        bestFilter = filter;
        bestCost = cost;
        skipTxfm = x.skipTxfm[0];
        bestEarlyTerm = _mEarlyTerm;
        bestFlag[0] = flagPreduvComputed[0];
        bestFlag[1] = flagPreduvComputed[1];
        if (reuseInterPred) {
          if (_thisModePred != currentPred) {
            if (_thisModePred >= 0) tmpInUse[_thisModePred] = 0;
            _thisModePred = currentPred;
          }
          if (filter != filterEnd) {
            currentPred = _getPredBuffer(tmpInUse);
            pd.dst.copyFrom(tmp[currentPred]);
          }
        }
      }
    }
    if (reuseInterPred && _thisModePred != currentPred) {
      if (currentPred >= 0) tmpInUse[currentPred] = 0;
    }
    mi.interpFilter = bestFilter;
    mi.txSize = pfTxSize[bestFilter];
    thisRdc.rate = currRate[bestFilter];
    thisRdc.dist = pfDist[bestFilter];
    _mVar = pfVar[bestFilter];
    _mSse = pfSse[bestFilter];
    x.skipTxfm[0] = skipTxfm;
    _mEarlyTerm = bestEarlyTerm;
    flagPreduvComputed[0] = bestFlag[0];
    flagPreduvComputed[1] = bestFlag[1];
    if (reuseInterPred) {
      pd.dst.copyFrom(tmp[_thisModePred]);
    } else if (bestFilter < filterEnd) {
      mi.interpFilter = bestFilter;
      _buildInterPredictorsSb(miRow, miCol, bsize, 0, 0);
    }
    if (bw < 0) throw StateError('unreachable');
  }

  /// get_pred_buffer.
  int _getPredBuffer(Int32List inUse) {
    for (var i = 0; i < 3; i++) {
      if (inUse[i] == 0) {
        inUse[i] = 1;
        return i;
      }
    }
    return -1;
  }

  /// vp9_pick_inter_mode.
  void _pickInterMode(
      int miRow, int miCol, _RdCost rdCost, int bsize, _PickModeContext ctx) {
    final mi = x.mi;
    final pd = x.planes[0];
    final seg = cm.seg;
    var bestMode = zeroMv;
    var bestRefFrame = lastFrame;
    var bestTxSize = txSizes;
    var bestIntraTxSize = txSizes;
    var bestPredFilter = eightTap;
    var bestModeSkipTxfm = _skipTxfmNone;
    var bestSecondRefFrame = noRefFrame;
    var bestPred = -1;
    final frameMv = Int32List(14 * 4 * 2);
    final modeChecked = Uint8List(14 * 4);
    final yv12Mb = List.generate(4, (_) => List.generate(3, (_) => _Buf2d()));
    final thisRdc = _RdCost(), bestRdc = _RdCost();
    var varY = _uintMax, sseY = _uintMax;
    final intraCostPenalty =
        _intraCostPenalty(bsize, cm.baseQindex, cm.yDcDeltaQ);
    var interModeThresh = _rdcost(x.rdmult, x.rddiv, intraCostPenalty, 0);
    final rdThreshBase = (mi.segmentId * blockSizes + bsize) * _maxModes;
    final rdThreshes = rd.threshes;
    final tile = x.tile;
    final freqBase = bsize * _maxModes;
    final freqFact = tile.threshFreqFact;
    var predFilterSearch = cm.interpFilter == switchable;
    final constMotion = Int32List(4);
    final bh = num4x4BlocksHighLookup[bsize] << 2;
    final bw = num4x4BlocksWideLookup[bsize] << 2;
    final origDst = _Buf2d()..copyFrom(pd.dst);
    _thisModePred = -1;
    final pixelsInBlock = bh * bw;
    final reuseInterPred = sf.reuseInterPredSby != 0 && ctx.predPixelReady != 0;
    var refFrameSkipMask = 0;
    var bestPredSad = _intMax;
    var bestEarlyTerm = 0;
    final refFrameCost = Int32List(4);
    var useGoldenNonzeromv = true;
    var forceSkipLowTempVar = 0;
    final skipRefFindPred = Int32List(4);
    var sseZeromvNormalized = _uintMax;
    var bestSseSofar = _uintMax;
    var gfTemporalRef = false;
    var largeBlock = false;
    var useModelYrdLarge = false;
    var threshSkipGolden = 500;
    final forceSmoothFilter = sf.forceSmoothInterpol != 0;
    final sceneChangeDetected = rc.highSourceSad != 0;

    x.encodeBreakout =
        seg.enabled ? segmentEncodeBreakout[mi.segmentId] : encodeBreakout;
    x.sourceVariance = _uintMax;
    if (sf.defaultInterpFilter == bilinearFilter) {
      bestPredFilter = bilinearFilter;
    }
    {
      final sfLast = cm.frameRefSf[0], sfGolden = cm.frameRefSf[1];
      gfTemporalRef = true;
      if (sfLast.xScaleFp != sfGolden.xScaleFp ||
          sfLast.yScaleFp != sfGolden.yScaleFp) {
        gfTemporalRef = false;
      }
    }
    // init_ref_frame_cost.
    {
      final intraInterP = cm.fc[fcIntraInterProb + _intraInterContext(x)];
      final p1 = cm.fc[fcSingleRefProb + _singleRefP1Context(x) * 2];
      final p2 = cm.fc[fcSingleRefProb + _singleRefP2Context(x) * 2 + 1];
      refFrameCost[intraFrame] = _costBit(intraInterP, 0);
      refFrameCost[lastFrame] = refFrameCost[goldenFrame] =
          refFrameCost[altrefFrame] = _costBit(intraInterP, 1);
      refFrameCost[lastFrame] += _costBit(p1, 0);
      refFrameCost[goldenFrame] += _costBit(p1, 1);
      refFrameCost[altrefFrame] += _costBit(p1, 1);
      refFrameCost[goldenFrame] += _costBit(p2, 0);
      refFrameCost[altrefFrame] += _costBit(p2, 1);
    }

    final tmp = List.generate(4, (_) => _Buf2d());
    final tmpInUse = Int32List(4);
    if (reuseInterPred) {
      for (var i = 0; i < 3; i++) {
        tmp[i].set(_predBuf, pixelsInBlock * i, bw);
      }
      tmp[3].copyFrom(pd.dst);
    }

    x.skipEncode =
        (sf.skipEncodeFrame != 0 && x.qIndex < _qidxSkipThresh) ? 1 : 0;
    x.skip = 0;

    if (sf.cbPredFilterSearch != 0) {
      final bsl = miWidthLog2Lookup[bsize];
      predFilterSearch = cm.interpFilter == switchable
          ? ((((miRow + miCol) >> bsl) + (cm.currentVideoFrame & 1)) & 1) != 0
          : false;
    }
    var filterRef = cm.interpFilter;
    if (sf.defaultInterpFilter != bilinearFilter) {
      if (x.aboveMi != null && x.aboveMi!.isInter) {
        filterRef = x.aboveMi!.interpFilter;
      } else if (x.leftMi != null && x.leftMi!.isInter) {
        filterRef = x.leftMi!.interpFilter;
      }
    }

    bestRdc.reset();
    rdCost.reset();
    mi.sbType = bsize;
    mi.ref0 = noRefFrame;
    mi.ref1 = noRefFrame;
    mi.txSize = _imin(maxTxsizeLookup[bsize], txModeToBiggestTxSize[cm.txMode]);

    if (sf.shortCircuitFlatBlocks != 0 || sf.limitNewmvEarlyExit != 0) {
      x.sourceVariance = _getSbyPerpixelVariance(x.planes[0].src, bsize);
    }

    var usableRefFrame = goldenFrame;
    if (rc.framesSinceGolden == 0 &&
        gfTemporalRef &&
        rc.altRefGfGroup == 0 &&
        rc.lastFrameIsSrcAltref == 0) {
      usableRefFrame = lastFrame;
    }

    if (sf.shortCircuitLowTempVar != 0) {
      forceSkipLowTempVar =
          _getForceSkipLowTempVar(x.varianceLow, miRow, miCol, bsize);
      if ((sf.shortCircuitLowTempVar == 1 || sf.shortCircuitLowTempVar == 3) &&
          forceSkipLowTempVar != 0) {
        usableRefFrame = lastFrame;
      }
    }
    if (sf.disableGoldenRef != 0 &&
        (x.contentStateSb != _kVeryHighSad || rc.avgFrameLowMotion < 60)) {
      usableRefFrame = lastFrame;
    }
    if (!((refFrameFlags & _goldFlag) != 0 && forceSkipLowTempVar == 0)) {
      useGoldenNonzeromv = false;
    }
    if (speed >= 8 &&
        ((rc.framesSinceGolden + 1) < x.lastSbHighContent ||
            x.lastSbHighContent > 40 ||
            rc.framesSinceGolden > 120)) {
      usableRefFrame = lastFrame;
    }
    if (seg.active(mi.segmentId, segLvlRefFrame) &&
        seg.data(mi.segmentId, segLvlRefFrame) == goldenFrame) {
      usableRefFrame = goldenFrame;
      skipRefFindPred[goldenFrame] = 0;
      threshSkipGolden = 0;
    }

    for (var refFrame = lastFrame; refFrame <= usableRefFrame; ++refFrame) {
      skipRefFindPred[refFrame] =
          (refFrameFlags & _refFlag(refFrame)) == 0 ? 1 : 0;
      if (skipRefFindPred[refFrame] == 0) {
        // find_predictors.
        final yv12 = _refFrameBuffer(refFrame);
        x.predMvSad[refFrame] = _intMax;
        final nf = ((newMv * 4) + refFrame) * 2;
        frameMv[nf] = _invalidMvComp;
        frameMv[nf + 1] = _invalidMvComp;
        final zf = ((zeroMv * 4) + refFrame) * 2;
        frameMv[zf] = 0;
        frameMv[zf + 1] = 0;
        if ((refFrameFlags & _refFlag(refFrame)) != 0 && yv12 != null) {
          for (var i = 0; i < 3; i++) {
            final pl = x.planes[i];
            _EncodeFrame._setupPredPlane(
                yv12Mb[refFrame][i], yv12, i, miRow, miCol, pl.ssX, pl.ssY);
          }
          if (cm.usePrevFrameMvs) {
            _findMvRefs(refFrame, miRow, miCol);
          } else {
            constMotion[refFrame] =
                _findMvRefs(refFrame, miRow, miCol, rt: true);
          }
          _findBestRefMvs(refFrame, frameMv, ((nearestMv * 4) + refFrame) * 2,
              ((nearMv * 4) + refFrame) * 2);
          if (!cm.frameRefSf[refFrame - 1].isScaled &&
              bsize >= block8x8 &&
              !(forceSkipLowTempVar != 0 && refFrame == goldenFrame)) {
            _mvPred(yv12Mb[refFrame][0], refFrame, bsize);
          }
        } else {
          refFrameSkipMask |= 1 << refFrame;
        }
      }
    }

    if (speed <= 7 || bsize < block32x32) x.sbUseMvPart = 0;

    largeBlock = (x.contentStateSb == _kVeryHighSad ||
            (x.sbIsSkin != 0 && rc.avgFrameLowMotion > 70) ||
            speed < 7)
        ? bsize > block32x32
        : bsize >= block32x32;
    useModelYrdLarge =
        cbr && largeBlock && !_crBoosted(mi.segmentId) && cm.baseQindex != 0;

    for (var idx = 0; idx < 12; ++idx) {
      _rateMv = 0;
      var rateMv = 0;
      var thisEarlyTerm = 0;
      var rdComputed = false;
      final flagPreduvComputed = Int32List(2);
      final thisMode = _refModeSet[2 * idx + 1];
      final refFrame = _refModeSet[2 * idx];
      const secondRefFrame = noRefFrame;
      final fo = ((thisMode * 4) + refFrame) * 2;

      if (refFrame > usableRefFrame) continue;
      if (skipRefFindPred[refFrame] != 0) continue;
      if (seg.active(mi.segmentId, segLvlRefFrame) &&
          seg.data(mi.segmentId, segLvlRefFrame) != refFrame) {
        continue;
      }
      if (refFrame == goldenFrame &&
          cbr &&
          sseZeromvNormalized < threshSkipGolden) {
        continue;
      }
      if ((refFrameFlags & _refFlag(refFrame)) == 0) continue;
      if ((sf.interModeMask[bsize] & (1 << thisMode)) == 0) continue;
      if (constMotion[refFrame] != 0 && thisMode == nearMv) continue;
      final fmNonZero = frameMv[fo] != 0 || frameMv[fo + 1] != 0;
      if (forceSkipLowTempVar != 0 && refFrame == goldenFrame && fmNonZero) {
        continue;
      }
      if (x.contentStateSb != _kVeryHighSad &&
          (sf.shortCircuitLowTempVar >= 2 ||
              (sf.shortCircuitLowTempVar == 1 && bsize == block64x64)) &&
          forceSkipLowTempVar != 0 &&
          refFrame == lastFrame &&
          thisMode == newMv) {
        continue;
      }
      if (!seg.active(mi.segmentId, segLvlRefFrame)) {
        if (sf.referenceMasking != 0 &&
            !(!fmNonZero && refFrame == lastFrame)) {
          if (usableRefFrame < altrefFrame) {
            if (forceSkipLowTempVar == 0 && usableRefFrame > lastFrame) {
              final i = refFrame == lastFrame ? goldenFrame : lastFrame;
              if ((refFrameFlags & _refFlag(i)) != 0) {
                if (x.predMvSad[refFrame] > (x.predMvSad[i] << 1)) {
                  refFrameSkipMask |= 1 << refFrame;
                }
              }
            }
          } else if (!(!fmNonZero && refFrame == altrefFrame)) {
            final ref1 = refFrame == goldenFrame ? lastFrame : goldenFrame;
            final ref2 = refFrame == altrefFrame ? lastFrame : altrefFrame;
            if (((refFrameFlags & _refFlag(ref1)) != 0 &&
                    x.predMvSad[refFrame] > (x.predMvSad[ref1] << 1)) ||
                ((refFrameFlags & _refFlag(ref2)) != 0 &&
                    x.predMvSad[refFrame] > (x.predMvSad[ref2] << 1))) {
              refFrameSkipMask |= 1 << refFrame;
            }
          }
        }
        if ((refFrameSkipMask & (1 << refFrame)) != 0) continue;
      }

      for (var i = 0; i < 3; i++) {
        x.planes[i].pre[0].copyFrom(yv12Mb[refFrame][i]);
      }
      mi.ref0 = refFrame;
      mi.ref1 = secondRefFrame;
      _setRefPtrs(refFrame, secondRefFrame);

      final modeIndex = _modeIdx[refFrame * 4 + _interOffset(thisMode)];
      var modeRdThresh = bestModeSkipTxfm != 0
          ? (rdThreshes[rdThreshBase + modeIndex] << 1).toSigned(32)
          : rdThreshes[rdThreshBase + modeIndex];
      if (sf.biasGolden != 0 &&
          refFrame == goldenFrame &&
          rc.framesSinceGolden > 4) {
        modeRdThresh = (modeRdThresh << 3).toSigned(32);
      }
      if (_rdLessThanThresh(
          bestRdc.rdcost, modeRdThresh, freqFact[freqBase + modeIndex])) {
        if (fmNonZero) continue;
      }

      if (thisMode == newMv) {
        if (_searchNewMv(frameMv, refFrame, gfTemporalRef, bsize, miRow, miCol,
            bestPredSad, bestSseSofar, bestRdc)) {
          continue;
        }
        rateMv = _rateMv;
      }

      final curMvRow = frameMv[fo], curMvCol = frameMv[fo + 1];
      var skipThisMv = false;
      for (var interMvMode = nearestMv; interMvMode <= newMv; interMvMode++) {
        if (interMvMode == thisMode) continue;
        final io = ((interMvMode * 4) + refFrame) * 2;
        if (modeChecked[interMvMode * 4 + refFrame] != 0 &&
            curMvRow == frameMv[io] &&
            curMvCol == frameMv[io + 1] &&
            frameMv[io] == 0 &&
            frameMv[io + 1] == 0) {
          skipThisMv = true;
          break;
        }
      }
      if (skipThisMv) continue;

      final nlo = ((newMv * 4) + lastFrame) * 2;
      if (useGoldenNonzeromv &&
          thisMode == newMv &&
          refFrame == lastFrame &&
          !(frameMv[nlo] == _invalidMvComp &&
              frameMv[nlo + 1] == _invalidMvComp)) {
        final pre = x.planes[0].pre[0];
        bestPredSad = vpxSad(
            x.planes[0].src.buf,
            x.planes[0].src.off,
            x.planes[0].src.stride,
            pre.buf,
            pre.off +
                (frameMv[nlo] >> 3) * pre.stride +
                (frameMv[nlo + 1] >> 3),
            pre.stride,
            bw,
            bh);
        x.predMvSad[lastFrame] = bestPredSad;
      }

      final no = ((nearestMv * 4) + refFrame) * 2;
      if (thisMode != nearestMv &&
          curMvRow == frameMv[no] &&
          curMvCol == frameMv[no + 1]) {
        continue;
      }

      mi.mode = thisMode;
      mi.mv[0] = curMvRow;
      mi.mv[1] = curMvCol;
      mi.mv[2] = 0;
      mi.mv[3] = 0;

      if (reuseInterPred) {
        if (_thisModePred < 0) {
          _thisModePred = 3;
        } else {
          _thisModePred = _getPredBuffer(tmpInUse);
          pd.dst.copyFrom(tmp[_thisModePred]);
        }
      }

      _mEarlyTerm = 0;
      if ((thisMode == newMv || filterRef == switchable) &&
          predFilterSearch &&
          (refFrame == lastFrame || (refFrame == goldenFrame && !cbr)) &&
          ((mi.mv[0] | mi.mv[1]) & 7) != 0) {
        rdComputed = true;
        _searchFilterRef(
            thisRdc,
            miRow,
            miCol,
            tmp,
            tmpInUse,
            bsize,
            reuseInterPred,
            forceSmoothFilter,
            flagPreduvComputed,
            useModelYrdLarge);
        thisEarlyTerm = _mEarlyTerm;
        varY = _mVar;
        sseY = _mSse;
      } else {
        mi.interpFilter = filterRef == switchable ? eightTap : filterRef;
        _buildInterPredictorsSb(miRow, miCol, bsize, 0, 0);
        if (useModelYrdLarge) {
          rdComputed = true;
          _modelRdForSbYLarge(bsize, miRow, miCol, flagPreduvComputed);
        } else {
          rdComputed = true;
          _modelRdForSbY(bsize, false);
        }
        thisRdc.rate = _mRate;
        thisRdc.dist = _mDist;
        thisEarlyTerm = _mEarlyTerm;
        varY = _mVar;
        sseY = _mSse;
        if (refFrame == lastFrame && !fmNonZero) {
          sseZeromvNormalized =
              sseY >> (bWidthLog2Lookup[bsize] + bHeightLog2Lookup[bsize]);
        }
        if (sseY < bestSseSofar) bestSseSofar = sseY;
      }

      final skipProb = cm.fc[fcSkipProbs + _skipContext(x)];
      if (thisEarlyTerm == 0) {
        final isSkippable = _blockYrd(
            thisRdc, sseY, bsize, _imin(mi.txSize, tx16x16), rdComputed, false);
        final thisSse = _yrdSse;
        x.skipTxfm[0] = isSkippable ? 1 : 0;
        if (isSkippable) {
          thisRdc.rate = _costBit(skipProb, 1);
        } else {
          if (_rdcost(x.rdmult, x.rddiv, thisRdc.rate, thisRdc.dist) <
              _rdcost(x.rdmult, x.rddiv, 0, thisSse)) {
            thisRdc.rate += _costBit(skipProb, 0);
          } else {
            thisRdc.rate = _costBit(skipProb, 1);
            thisRdc.dist = thisSse;
            x.skipTxfm[0] = _skipTxfmAcDc;
          }
        }
        if (cm.interpFilter == switchable) {
          if (((mi.mv[0] | mi.mv[1]) & 7) != 0) {
            thisRdc.rate += switchableInterpCosts[
                _switchableInterpContext(x) * 3 + mi.interpFilter];
          }
        }
      } else {
        if (cm.interpFilter == switchable) {
          if (((mi.mv[0] | mi.mv[1]) & 7) != 0) {
            thisRdc.rate += switchableInterpCosts[
                _switchableInterpContext(x) * 3 + mi.interpFilter];
          }
        }
        thisRdc.rate += _costBit(skipProb, 1);
      }

      if (thisEarlyTerm == 0 &&
          (x.colorSensitivity[0] != 0 || x.colorSensitivity[1] != 0)) {
        final rdcUv = _RdCost();
        final uvBsize = _planeBsize(bsize, 1, 1);
        if (x.colorSensitivity[0] != 0 && flagPreduvComputed[0] == 0) {
          _buildInterPredictorsSb(miRow, miCol, bsize, 1, 1);
          flagPreduvComputed[0] = 1;
        }
        if (x.colorSensitivity[1] != 0 && flagPreduvComputed[1] == 0) {
          _buildInterPredictorsSb(miRow, miCol, bsize, 2, 2);
          flagPreduvComputed[1] = 1;
        }
        _mVar = varY;
        _mSse = sseY;
        _modelRdForSbUv(uvBsize, rdcUv, 1, 2);
        varY = _mVar;
        sseY = _mSse;
        thisRdc.rate += rdcUv.rate;
        thisRdc.dist += rdcUv.dist;
      }

      thisRdc.rate += rateMv;
      thisRdc.rate += interModeCost[
          x.mbmiExt.modeContext[refFrame] * 4 + _interOffset(thisMode)];
      thisRdc.rate += refFrameCost[refFrame];
      thisRdc.rdcost = _rdcost(x.rdmult, x.rddiv, thisRdc.rate, thisRdc.dist);

      if (cbr && speed >= 5) {
        _newmvDiffBias(thisMode, thisRdc, bsize, frameMv[fo], frameMv[fo + 1],
            refFrame == lastFrame, x.lowvarHighsumdiff != 0, x.sbIsSkin != 0);
      }

      // svc->high_num_blocks_with_motion mirrors rc's flag without SVC.
      if (encodeBreakoutAllowed &&
          !x.lossless &&
          !sceneChangeDetected &&
          rc.highNumBlocksWithMotion == 0) {
        _encodeBreakoutTest(bsize, miRow, miCol, refFrame, thisMode, varY, sseY,
            yv12Mb, thisRdc, flagPreduvComputed);
        if (x.skip != 0) {
          thisRdc.rate += rateMv;
          thisRdc.rdcost =
              _rdcost(x.rdmult, x.rddiv, thisRdc.rate, thisRdc.dist);
        }
      }

      modeChecked[thisMode * 4 + refFrame] = 1;

      if (thisRdc.rdcost < bestRdc.rdcost || x.skip != 0) {
        bestRdc.copyFrom(thisRdc);
        bestEarlyTerm = thisEarlyTerm;
        bestMode = thisMode;
        bestPredFilter = mi.interpFilter;
        bestTxSize = mi.txSize;
        bestRefFrame = refFrame;
        bestModeSkipTxfm = x.skipTxfm[0];
        bestSecondRefFrame = secondRefFrame;
        if (reuseInterPred) {
          if (bestPred >= 0) tmpInUse[bestPred] = 0;
          bestPred = _thisModePred;
        }
      } else {
        if (reuseInterPred && _thisModePred >= 0) {
          tmpInUse[_thisModePred] = 0;
        }
      }

      // force_test_gf_zeromv is only set with SVC.
      if (x.skip != 0) break;
      if (bestEarlyTerm != 0 && idx > 0 && !sceneChangeDetected) {
        x.skip = 1;
        break;
      }
    }

    mi.mode = bestMode;
    mi.interpFilter = bestPredFilter;
    mi.txSize = bestTxSize;
    mi.ref0 = bestRefFrame;
    final bo = ((bestMode * 4) + bestRefFrame) * 2;
    mi.mv[0] = frameMv[bo];
    mi.mv[1] = frameMv[bo + 1];
    mi.bmiMv[0] = mi.mv[0];
    mi.bmiMv[1] = mi.mv[1];
    x.skipTxfm[0] = bestModeSkipTxfm;
    mi.ref1 = bestSecondRefFrame;

    var performIntraPred = true;
    if (seg.active(mi.segmentId, segLvlRefFrame) &&
        seg.data(mi.segmentId, segLvlRefFrame) > 0) {
      performIntraPred = false;
    }

    if (bestRdc.rdcost == _int64Max ||
        (sceneChangeDetected && performIntraPred) ||
        ((forceSkipLowTempVar == 0 ||
                bsize < block32x32 ||
                x.contentStateSb == _kVeryHighSad) &&
            performIntraPred &&
            x.skip == 0 &&
            bestRdc.rdcost > interModeThresh &&
            bsize <= sf.maxIntraBsize &&
            x.skipLowSourceSad == 0 &&
            x.lowvarHighsumdiff == 0)) {
      final intraTxSize =
          _imin(maxTxsizeLookup[bsize], txModeToBiggestTxSize[cm.txMode]);
      if (reuseInterPred && bestPred >= 0) {
        if (bestPred == 3) {
          _thisModePred = _getPredBuffer(tmpInUse);
          final b = tmp[3], t = tmp[_thisModePred];
          vpxConvolveCopy(b.buf, b.off, b.stride, t.buf, t.off, t.stride,
              vp9FilterKernels[0], 0, 16, 0, 16, bw, bh);
          bestPred = _thisModePred;
        }
      }
      pd.dst.copyFrom(origDst);
      var thisSseIntra = _int64Max;
      for (var i = 0; i < 4; ++i) {
        final thisMode = _intraModeList[i];
        final modeIndex = _modeIdx[_modeOffset(thisMode)];
        final modeRdThresh = rdThreshes[rdThreshBase + modeIndex];
        if (sf.shortCircuitFlatBlocks != 0 &&
            x.sourceVariance == 0 &&
            ((x.zeroTempSadSource != 0 && thisMode != dcPred) || i > 2)) {
          continue;
        }
        if (((1 << thisMode) & sf.intraYModeBsizeMask[bsize]) == 0) continue;
        if (sf.rtIntraDcOnlyLowContent != 0 &&
            thisMode != dcPred &&
            x.contentStateSb != _kVeryHighSad) {
          continue;
        }
        if (_rdLessThanThresh(
            bestRdc.rdcost, modeRdThresh, freqFact[freqBase + modeIndex])) {
          continue;
        }
        mi.mode = thisMode;
        mi.ref0 = intraFrame;
        thisRdc.dist = 0;
        thisRdc.rate = 0;
        mi.txSize = intraTxSize;
        _computeIntraYprediction(thisMode, bsize);
        _modelRdForSbY(bsize, true);
        thisRdc.rate = _mRate;
        thisRdc.dist = _mDist;
        varY = _mVar;
        sseY = _mSse;
        final skippable = _blockYrd(thisRdc, thisSseIntra, bsize,
            _imin(mi.txSize, tx16x16), true, true);
        thisSseIntra = _yrdSse;
        final skipProb = cm.fc[fcSkipProbs + _skipContext(x)];
        if (skippable) {
          x.skipTxfm[0] = _skipTxfmAcDc;
          thisRdc.rate = _costBit(skipProb, 1);
        } else {
          x.skipTxfm[0] = _skipTxfmNone;
          thisRdc.rate += _costBit(skipProb, 0);
        }
        thisRdc.rate += mbmodeCost[thisMode];
        thisRdc.rate += refFrameCost[intraFrame];
        thisRdc.rate += intraCostPenalty;
        thisRdc.rdcost = _rdcost(x.rdmult, x.rddiv, thisRdc.rate, thisRdc.dist);
        if (thisRdc.rdcost < bestRdc.rdcost) {
          bestRdc.copyFrom(thisRdc);
          bestMode = thisMode;
          bestIntraTxSize = mi.txSize;
          bestRefFrame = intraFrame;
          bestSecondRefFrame = noRefFrame;
          mi.uvMode = thisMode;
          mi.mv[0] = _invalidMvComp;
          mi.mv[1] = _invalidMvComp;
          mi.mv[2] = _invalidMvComp;
          mi.mv[3] = _invalidMvComp;
          bestModeSkipTxfm = x.skipTxfm[0];
        }
      }
      if (bestRefFrame != intraFrame) {
        mi.txSize = bestTxSize;
      } else {
        mi.txSize = bestIntraTxSize;
      }
    }

    pd.dst.copyFrom(origDst);
    mi.mode = bestMode;
    mi.ref0 = bestRefFrame;
    mi.ref1 = bestSecondRefFrame;
    x.skipTxfm[0] = bestModeSkipTxfm;
    if (!mi.isInter) mi.interpFilter = switchableFilters;

    if (reuseInterPred && bestPred >= 0) {
      if (bestPred != 3 && mi.mode >= nearestMv) {
        final b = tmp[bestPred];
        vpxConvolveCopy(b.buf, b.off, b.stride, pd.dst.buf, pd.dst.off,
            pd.dst.stride, vp9FilterKernels[0], 0, 16, 0, 16, bw, bh);
      }
    }

    if (bestRefFrame == altrefFrame || bestSecondRefFrame == altrefFrame) {
      x.arfFrameUsage++;
    } else if (bestRefFrame != intraFrame) {
      x.lastgoldenFrameUsage++;
    }

    if (sf.adaptiveRdThresh != 0) {
      final bestModeIdx = _modeIdx[bestRefFrame * 4 + _modeOffset(mi.mode)];
      if (bestRefFrame == intraFrame) {
        for (var i = 0; i < 4; i++) {
          _updateThreshFreqFact(
              freqFact, freqBase, intraFrame, bestModeIdx, _intraModeList[i]);
        }
      } else {
        for (var refFrame = lastFrame; refFrame <= goldenFrame; ++refFrame) {
          if (bestRefFrame != refFrame) continue;
          for (var thisMode = nearestMv; thisMode <= newMv; ++thisMode) {
            _updateThreshFreqFact(
                freqFact, freqBase, refFrame, bestModeIdx, thisMode);
          }
        }
      }
    }
    rdCost.copyFrom(bestRdc);
  }

  /// update_thresh_freq_fact.
  void _updateThreshFreqFact(
      Int32List ff, int base, int refFrame, int bestModeIdx, int mode) {
    final thrModeIdx = _modeIdx[refFrame * 4 + _modeOffset(mode)];
    final i = base + thrModeIdx;
    if (thrModeIdx == bestModeIdx) {
      ff[i] -= ff[i] >> 4;
    } else if (sf.limitNewmvEarlyExit != 0 &&
        mode == newMv &&
        refFrame == lastFrame &&
        x.sourceVariance < 5) {
      ff[i] = _imin(ff[i] + _rdThreshInc, 32);
    } else {
      ff[i] =
          _imin(ff[i] + _rdThreshInc, sf.adaptiveRdThresh * _rdThreshMaxFact);
    }
  }

  /// compute_intra_yprediction.
  void _computeIntraYprediction(int mode, int bsize) {
    final pd = x.planes[0];
    final srcBase = pd.src.off, dstBase = pd.dst.off;
    final srcStride = pd.src.stride, dstStride = pd.dst.stride;
    final txSize = maxTxsizeLookup[bsize];
    final n4w = num4x4BlocksWideLookup[bsize];
    final n4h = num4x4BlocksHighLookup[bsize];
    final maxW = n4w + (x.mbToRightEdge >= 0 ? 0 : x.mbToRightEdge >> 5);
    final maxH = n4h + (x.mbToBottomEdge >= 0 ? 0 : x.mbToBottomEdge >> 5);
    for (var row = 0; row < maxH; row += 1 << txSize) {
      for (var col = 0; col < maxW; col += 1 << txSize) {
        pd.src.off = srcBase + 4 * (row * srcStride + col);
        pd.dst.off = dstBase + 4 * (row * dstStride + col);
        if (x.skipEncode != 0) {
          _predictIntraBlock(
              bWidthLog2Lookup[bsize],
              txSize,
              mode,
              pd.src.buf,
              pd.src.off,
              srcStride,
              pd.dst.buf,
              pd.dst.off,
              dstStride,
              col,
              row,
              0);
        } else {
          _predictIntraBlock(
              bWidthLog2Lookup[bsize],
              txSize,
              mode,
              pd.dst.buf,
              pd.dst.off,
              dstStride,
              pd.dst.buf,
              pd.dst.off,
              dstStride,
              col,
              row,
              0);
        }
      }
    }
    pd.src.off = srcBase;
    pd.dst.off = dstBase;
  }

  /// cpi->allow_encode_breakout.
  bool get encodeBreakoutAllowed => allowEncodeBreakout != 0;
}

// State of the pick functions.
int _yrdSse = 0;
int _rateMv = 0;
int _thisModePred = -1;
int _eiMode = 0;
bool _eiSkippable = true;
_RdCost _eiRdc = _RdCost();
final Uint8List _predBuf = Uint8List(3 * 64 * 64);
