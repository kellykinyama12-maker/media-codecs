part of '../encoder.dart';

/// band_counts[TX_SIZES] (vp9_rdopt.c): coefficients per band; the trailing
/// 0 ends the band walk.
const List<List<int>> _bandCounts = [
  [1, 2, 3, 4, 3, 16 - 13, 0],
  [1, 2, 3, 4, 11, 64 - 21, 0],
  [1, 2, 3, 4, 11, 256 - 21, 0],
  [1, 2, 3, 4, 11, 1024 - 21, 0],
];

/// Token of the last [_tokenCost] call.
int _costTok = 0;

/// vp9_get_token_cost (8-bit).
int _tokenCost(int v) {
  if (v >= _cat6MinVal || v <= -_cat6MinVal) {
    _costTok = _category6Token;
    final extrabits = (v < 0 ? -v : v) - _cat6MinVal;
    return cat6LowCost[extrabits & 0xff] + cat6HighCost[extrabits >> 8];
  }
  final a = v < 0 ? -v : v;
  if (a <= 4) {
    _costTok = a;
  } else {
    var t = 5;
    while (t < 9 && a >= _catBase[t - 4]) {
      t++;
    }
    _costTok = t;
  }
  return dctCatLt10ValueCost[v + 66];
}

/// conditional_skipintra.
bool _conditionalSkipIntra(int mode, int bestIntraMode) {
  if (mode == d117Pred && bestIntraMode != vPred && bestIntraMode != d135Pred) {
    return true;
  }
  if (mode == d63Pred && bestIntraMode != vPred && bestIntraMode != d45Pred) {
    return true;
  }
  if (mode == d207Pred && bestIntraMode != hPred && bestIntraMode != d45Pred) {
    return true;
  }
  if (mode == d153Pred && bestIntraMode != hPred && bestIntraMode != d135Pred) {
    return true;
  }
  return false;
}

/// vp9_block_error (the sum of squares output is unused here).
int _blockError(Int16List coeff, Int16List dqcoeff, int off, int n) {
  var error = 0;
  for (var i = 0; i < n; i++) {
    final diff = coeff[off + i] - dqcoeff[off + i];
    error += diff * diff;
  }
  return error;
}

/// vpx_sum_squares_2d_i16.
int _sumSquares2d(Int16List src, int off, int stride, int size) {
  var ss = 0;
  for (var r = 0; r < size; r++) {
    for (var c = 0; c < size; c++) {
      final v = src[off + r * stride + c];
      ss += v * v;
    }
  }
  return ss;
}

/// `struct rdcost_block_args`.
final class _RdcostBlockArgs {
  final Uint8List tAbove = Uint8List(16);
  final Uint8List tLeft = Uint8List(16);
  int thisRate = 0;
  int thisDist = 0;
  int thisSse = 0;
  int thisRd = 0;
  int bestRd = 0;
  bool exitEarly = false;
  bool skippable = true;
  Int16List scan = scan0_0;
  Int16List nb = neighbors0_0;
}

/// Intra RD mode search for small key-frame blocks (vp9_rdopt.c), used by
/// the hybrid key-frame search at speeds 5..7.
extension _RdOptIntra on _Enc {
  /// cost_coeffs (use_fast_coef_costing == 0).
  int _costCoeffs(
      int plane, int block, int txSize, int pt, Int16List scan, Int16List nb) {
    final p = x.planes[plane];
    final type = plane == 0 ? 0 : 1;
    final eob = p.eobs[block];
    final qcoeff = p.qcoeff;
    final qOff = block * 16;
    final ref = x.mi.isInter ? 1 : 0;
    // token_costs[tx][type][ref] -> [band][skip][ctx][token].
    final base = ((txSize * 2 + type) * 2 + ref) * 6 * 2 * 6 * 12;
    const bandStride = 2 * 6 * 12, skipStride = 6 * 12;
    final tc = tokenCosts;
    final cache = _tokenCache;
    if (eob == 0) return tc[base + pt * 12 + _eobToken];
    final bandCount = _bandCounts[txSize];
    var bc = 1;
    var bandLeft = bandCount[bc++];
    var cost = _tokenCost(qcoeff[qOff]);
    var tok = _costTok;
    cost += tc[base + pt * 12 + tok];
    cache[0] = ptEnergyClass[tok];
    var band = 1;
    var tokCost = base + band * bandStride + (tok == 0 ? skipStride : 0);
    var c = 1;
    for (; c < eob; c++) {
      final rc = scan[c];
      cost += _tokenCost(qcoeff[qOff + rc]);
      tok = _costTok;
      pt = (1 + cache[nb[2 * c]] + cache[nb[2 * c + 1]]) >> 1;
      cost += tc[tokCost + pt * 12 + tok];
      cache[rc] = ptEnergyClass[tok];
      if (--bandLeft == 0) {
        bandLeft = bandCount[bc++];
        band++;
      }
      tokCost = base + band * bandStride + (tok == 0 ? skipStride : 0);
    }
    if (bandLeft != 0) {
      pt = (1 + cache[nb[2 * c]] + cache[nb[2 * c + 1]]) >> 1;
      cost += tc[base + band * bandStride + pt * 12 + _eobToken];
    }
    return cost;
  }

  /// pixel_sse: the SSE of the visible 4x4s of a transform block.
  int _pixelSse(int plane, Uint8List src, int so, int ss, Uint8List dst,
      int doff, int ds, int blkRow, int blkCol, int planeBsize, int txBsize) {
    final pd = x.planes[plane];
    final p4w = num4x4BlocksWideLookup[planeBsize];
    final p4h = num4x4BlocksHighLookup[planeBsize];
    final t4w = num4x4BlocksWideLookup[txBsize];
    final t4h = num4x4BlocksHighLookup[txBsize];
    final toRight = p4w + (x.mbToRightEdge >> (5 + pd.ssX)) - blkCol;
    final toBottom = p4h + (x.mbToBottomEdge >> (5 + pd.ssY)) - blkRow;
    if (txBsize == block4x4 || (toRight >= t4w && toBottom >= t4h)) {
      vpxVariance(src, so, ss, dst, doff, ds, 4 * t4w, 4 * t4h);
      return varSse;
    }
    var sse = 0;
    final maxR = _imin(toBottom, t4h), maxC = _imin(toRight, t4w);
    for (var r = 0; r < maxR; ++r) {
      for (var c = 0; c < maxC; ++c) {
        vpxVariance(src, so + r * ss * 4 + c * 4, ss, dst,
            doff + r * ds * 4 + c * 4, ds, 4, 4);
        sse = (sse + varSse) & 0xffffffff;
      }
    }
    return sse;
  }

  /// block_rd_txfm (intra blocks, transform-domain distortion, no recon).
  void _blockRdTxfm(_RdcostBlockArgs args, int plane, int block, int blkRow,
      int blkCol, int planeBsize, int txSize) {
    if (args.exitEarly) return;
    final p = x.planes[plane];
    final coeffCtx = _combineCtx(args.tAbove[blkCol], args.tLeft[blkRow]);
    _encodeBlockIntra(plane, block, blkRow, blkCol, planeBsize, txSize);
    // x->block_tx_domain is never set on the non-RD path: pixel-domain
    // distortion, the SSE from the residual.
    final txBsize = txsizeToBsize[txSize];
    final pd = x.planes[plane];
    final diffStride = 4 * num4x4BlocksWideLookup[planeBsize];
    final diff = 4 * (blkRow * diffStride + blkCol);
    final p4w = num4x4BlocksWideLookup[planeBsize];
    final p4h = num4x4BlocksHighLookup[planeBsize];
    final t4w = num4x4BlocksWideLookup[txBsize];
    final t4h = num4x4BlocksHighLookup[txBsize];
    final toRight = p4w + (x.mbToRightEdge >> (5 + pd.ssX)) - blkCol;
    final toBottom = p4h + (x.mbToBottomEdge >> (5 + pd.ssY)) - blkRow;
    var sse = 0;
    if (txBsize == block4x4 || (toRight >= t4w && toBottom >= t4h)) {
      sse = _sumSquares2d(p.srcDiff, diff, diffStride, t4w << 2);
    } else {
      final maxR = _imin(toBottom, t4h), maxC = _imin(toRight, t4w);
      for (var r = 0; r < maxR; ++r) {
        for (var c = 0; c < maxC; ++c) {
          sse += _sumSquares2d(
              p.srcDiff, diff + r * diffStride * 4 + c * 4, diffStride, 4);
        }
      }
    }
    sse *= 16;
    final ss = p.src.stride, ds = p.dst.stride;
    final tmp = _pixelSse(
        plane,
        p.src.buf,
        p.src.off + 4 * (blkRow * ss + blkCol),
        ss,
        p.dst.buf,
        p.dst.off + 4 * (blkRow * ds + blkCol),
        ds,
        blkRow,
        blkCol,
        planeBsize,
        txBsize);
    final dist = tmp * 16;
    var rd = _rdcost(x.rdmult, x.rddiv, 0, dist);
    if (args.thisRd + rd > args.bestRd) {
      args.exitEarly = true;
      return;
    }
    final rate =
        _costCoeffs(plane, block, txSize, coeffCtx, args.scan, args.nb);
    final nz = p.eobs[block] > 0 ? 1 : 0;
    args.tAbove[blkCol] = nz;
    args.tLeft[blkRow] = nz;
    final rd1 = _rdcost(x.rdmult, x.rddiv, rate, dist);
    final rd2 = _rdcost(x.rdmult, x.rddiv, 0, sse);
    rd = rd1 < rd2 ? rd1 : rd2;
    args.thisRate += rate;
    args.thisDist += dist;
    args.thisSse += sse;
    args.thisRd += rd;
    if (args.thisRd > args.bestRd) {
      args.exitEarly = true;
      return;
    }
    if (p.eobs[block] != 0) args.skippable = false;
  }

  /// vp9_get_entropy_contexts.
  void _getEntropyContexts(
      int bsize, int txSize, int plane, Uint8List tAbove, Uint8List tLeft) {
    final pd = x.planes[plane];
    final planeBsize = _planeBsize(bsize, pd.ssX, pd.ssY);
    final n4w = num4x4BlocksWideLookup[planeBsize];
    final n4h = num4x4BlocksHighLookup[planeBsize];
    final n = 1 << txSize;
    for (var i = 0; i < n4w; i += n) {
      var v = 0;
      for (var k = 0; k < n; k++) {
        v |= aboveContext[pd.aboveCtx + i + k];
      }
      tAbove[i] = v != 0 ? 1 : 0;
    }
    for (var i = 0; i < n4h; i += n) {
      var v = 0;
      for (var k = 0; k < n; k++) {
        v |= leftContext[pd.leftCtx + i + k];
      }
      tLeft[i] = v != 0 ? 1 : 0;
    }
  }

  /// txfm_rd_in_plane (recon == NULL). Returns the rate (or [_intMax]);
  /// distortion, sse and skippable in [_trDist], [_trSse], [_trSkip].
  int _txfmRdInPlane(int refBestRd, int plane, int bsize, int txSize) {
    final args = _RdcostBlockArgs()
      ..bestRd = refBestRd
      ..skippable = true;
    if (plane == 0) x.mi.txSize = txSize;
    _getEntropyContexts(bsize, txSize, plane, args.tAbove, args.tLeft);
    final mi = x.mi;
    if (mi.isInter || plane != 0 || x.lossless) {
      args.scan = _scanTab[txSize][0];
      args.nb = _nbTab[txSize][0];
    } else {
      final t = intraModeToTxTypeLookup[mi.yMode(0)];
      args.scan = _scanTab[txSize][t];
      args.nb = _nbTab[txSize][t];
    }
    _foreachTransformedBlockInPlane(
        bsize,
        plane,
        (pl, block, row, col, planeBsize, tx) =>
            _blockRdTxfm(args, pl, block, row, col, planeBsize, tx));
    if (args.exitEarly) {
      _trDist = _int64Max;
      _trSse = _int64Max;
      _trSkip = false;
      return _intMax;
    }
    _trDist = args.thisDist;
    _trSse = args.thisSse;
    _trSkip = args.skippable;
    return args.thisRate;
  }

  /// super_block_yrd (recon == NULL): choose_largest_tx_size or
  /// choose_tx_size_from_rd. Returns the rate; see [_txfmRdInPlane].
  int _superBlockYrd(int bs, int refBestRd) {
    final mi = x.mi;
    final maxTxSize = maxTxsizeLookup[bs];
    if (sf.txSizeSearchMethod == _useLargestall || x.lossless) {
      mi.txSize = _imin(maxTxSize, txModeToBiggestTxSize[cm.txMode]);
      return _txfmRdInPlane(refBestRd, 0, bs, mi.txSize);
    }
    // choose_tx_size_from_rd (tx_size_search_breakout = 1, depth = 2).
    final skipProb = cm.fc[fcSkipProbs + _skipContext(x)];
    final r0 = Int32List(4), r1 = Int32List(4), s = List.filled(4, false);
    final d = List.filled(4, 0), sse = List.filled(4, 0);
    final rd1 = List.filled(4, _int64Max);
    var bestRd = refBestRd;
    var bestTx = maxTxSize;
    final txSizeCtx = _txSizeContext(x);
    final s0 = _costBit(skipProb, 0), s1 = _costBit(skipProb, 1);
    int startTx, endTx;
    if (cm.txMode == txModeSelect) {
      startTx = maxTxSize;
      endTx = _imax(startTx - 2, 0);
      if (bs > block32x32) endTx = _imin(endTx + 1, startTx);
    } else {
      final chosen = _imin(maxTxSize, txModeToBiggestTxSize[cm.txMode]);
      startTx = chosen;
      endTx = chosen;
    }
    final isInter = mi.isInter;
    for (var n = startTx; n >= endTx; n--) {
      final rTxSize = txSizeCost[((maxTxSize - 1) * 2 + txSizeCtx) * 4 + n];
      r0[n] = _txfmRdInPlane(bestRd, 0, bs, n);
      d[n] = _trDist;
      s[n] = _trSkip;
      sse[n] = _trSse;
      r1[n] = r0[n];
      if (r0[n] < _intMax) r1[n] += rTxSize;
      int rdA, rdB;
      if (d[n] == _int64Max || r0[n] == _intMax) {
        rdA = rdB = _int64Max;
      } else if (s[n]) {
        if (isInter) {
          rdA = rdB = _rdcost(x.rdmult, x.rddiv, s1, sse[n]);
          r1[n] -= rTxSize;
        } else {
          rdA = _rdcost(x.rdmult, x.rddiv, s1, sse[n]);
          rdB = _rdcost(x.rdmult, x.rddiv, s1 + rTxSize, sse[n]);
        }
      } else {
        rdA = _rdcost(x.rdmult, x.rddiv, r0[n] + s0, d[n]);
        rdB = _rdcost(x.rdmult, x.rddiv, r1[n] + s0, d[n]);
      }
      if (isInter && !x.lossless && !s[n] && sse[n] != _int64Max) {
        final t = _rdcost(x.rdmult, x.rddiv, s1, sse[n]);
        if (t < rdA) rdA = t;
        if (t < rdB) rdB = t;
      }
      rd1[n] = rdB;
      if (rdB == _int64Max || (n < maxTxSize && rdB > rd1[n + 1]) || s[n]) {
        break;
      }
      if (rdB < bestRd) {
        bestTx = n;
        bestRd = rdB;
      }
    }
    mi.txSize = bestTx;
    _trDist = d[bestTx];
    _trSkip = s[bestTx];
    _trSse = sse[bestTx];
    return cm.txMode == txModeSelect ? r1[bestTx] : r0[bestTx];
  }

  /// rd_pick_intra4x4block.
  int _rdPickIntra4x4Block(int row, int col, Int32List bmodeCosts, int bmodeOff,
      int aOff, int lOff, int bsize, int rdThresh) {
    final mi = x.mi;
    var bestRd = rdThresh;
    final p = x.planes[0];
    final srcStride = p.src.stride, dstStride = p.dst.stride;
    final srcBuf = p.src.buf, dstBuf = p.dst.buf;
    final srcInit = p.src.off + row * 4 * srcStride + col * 4;
    // libvpx offsets the destination with the source stride.
    final dstInit = p.dst.off + row * 4 * srcStride + col * 4;
    final n4w = num4x4BlocksWideLookup[bsize];
    final n4h = num4x4BlocksHighLookup[bsize];
    final ta = Uint8List(2), tl = Uint8List(2);
    final tempa = Uint8List(2), templ = Uint8List(2);
    final bestDst = Uint8List(8 * 8);
    for (var i = 0; i < n4w; i++) {
      ta[i] = aboveContext[aOff + i];
    }
    for (var i = 0; i < n4h; i++) {
      tl[i] = leftContext[lOff + i];
    }
    mi.txSize = tx4x4;
    for (var mode = dcPred; mode <= tmPred; ++mode) {
      var ratey = 0;
      var distortion = 0;
      var rate = bmodeCosts[bmodeOff + mode];
      if (sf.intraYModeMask[tx4x4] & (1 << mode) == 0) continue;
      if (sf.modeSearchSkipFlags & 16 != 0) {
        if (_conditionalSkipIntra(mode, _bestMode4x4)) continue;
      }
      tempa.setAll(0, ta);
      templ.setAll(0, tl);
      var skipped = false;
      for (var idy = 0; idy < n4h && !skipped; ++idy) {
        for (var idx = 0; idx < n4w; ++idx) {
          final block = (row + idy) * 2 + (col + idx);
          final src = srcInit + idx * 4 + idy * 4 * srcStride;
          final dst = dstInit + idx * 4 + idy * 4 * dstStride;
          // vp9_raster_block_offset_int16(BLOCK_8X8, block, src_diff).
          final srcDiff = 4 * ((block >> 1) * 8 + (block & 1));
          final off = block * 16;
          mi.bmiMode[block] = mode;
          if (x.skipEncode != 0) {
            _predictIntraBlock(1, tx4x4, mode, srcBuf, src, srcStride, dstBuf,
                dst, dstStride, col + idx, row + idy, 0);
          } else {
            _predictIntraBlock(1, tx4x4, mode, dstBuf, dst, dstStride, dstBuf,
                dst, dstStride, col + idx, row + idy, 0);
          }
          vpxSubtractBlock(4, 4, p.srcDiff, srcDiff, 8, srcBuf, src, srcStride,
              dstBuf, dst, dstStride);
          final coeffCtx = _combineCtx(tempa[idx], templ[idy]);
          if (x.lossless) {
            vp9Fwht4x4(p.srcDiff, srcDiff, 8, p.coeff, off);
            p.eobs[block] = vpxQuantizeB(p.coeff, off, 16, p.q, p.qcoeff, off,
                p.dqcoeff, off, _scanTab[tx4x4][0]);
            ratey += _costCoeffs(0, block, tx4x4, coeffCtx, _scanTab[tx4x4][0],
                _nbTab[tx4x4][0]);
            tempa[idx] = templ[idy] = p.eobs[block] > 0 ? 1 : 0;
            if (_rdcost(x.rdmult, x.rddiv, ratey, distortion) >= bestRd) {
              skipped = true;
              break;
            }
            vp9Iwht4x4Add(
                p.dqcoeff, off, dstBuf, dst, dstStride, p.eobs[block]);
          } else {
            final txType = intraModeToTxTypeLookup[mi.yMode(block)];
            final scan = _scanTab[tx4x4][txType], nb = _nbTab[tx4x4][txType];
            vp9Fht4x4(p.srcDiff, srcDiff, 8, p.coeff, off, txType);
            p.eobs[block] = vpxQuantizeB(
                p.coeff, off, 16, p.q, p.qcoeff, off, p.dqcoeff, off, scan);
            ratey += _costCoeffs(0, block, tx4x4, coeffCtx, scan, nb);
            tempa[idx] = templ[idy] = p.eobs[block] > 0 ? 1 : 0;
            distortion += _blockError(p.coeff, p.dqcoeff, off, 16) >> 2;
            if (_rdcost(x.rdmult, x.rddiv, ratey, distortion) >= bestRd) {
              skipped = true;
              break;
            }
            if (txType == 0) {
              _invTxfm4x4Add(
                  p.dqcoeff, off, dstBuf, dst, dstStride, p.eobs[block]);
            } else {
              vp9Iht4x4Add(p.dqcoeff, off, dstBuf, dst, dstStride,
                  p.eobs[block], txType);
            }
          }
        }
      }
      if (skipped) continue;
      rate += ratey;
      final thisRd = _rdcost(x.rdmult, x.rddiv, rate, distortion);
      if (thisRd < bestRd) {
        _r4Rate = rate;
        _r4RateY = ratey;
        _r4Dist = distortion;
        bestRd = thisRd;
        _bestMode4x4 = mode;
        for (var i = 0; i < n4w; i++) {
          aboveContext[aOff + i] = tempa[i];
        }
        for (var i = 0; i < n4h; i++) {
          leftContext[lOff + i] = templ[i];
        }
        for (var idy = 0; idy < n4h * 4; ++idy) {
          final o = dstInit + idy * dstStride;
          bestDst.setRange(idy * 8, idy * 8 + n4w * 4, dstBuf, o);
        }
      }
    }
    if (bestRd >= rdThresh || x.skipEncode != 0) return bestRd;
    for (var idy = 0; idy < n4h * 4; ++idy) {
      final o = dstInit + idy * dstStride;
      dstBuf.setRange(o, o + n4w * 4, bestDst, idy * 8);
    }
    return bestRd;
  }

  /// rd_pick_intra_sub_8x8_y_mode. Rates and distortion in [_r4Rate],
  /// [_r4RateY] and [_r4Dist].
  int _rdPickIntraSub8x8YMode(int bestRd) {
    final mic = x.mi;
    final bsize = mic.sbType;
    final n4w = num4x4BlocksWideLookup[bsize];
    final n4h = num4x4BlocksHighLookup[bsize];
    var cost = 0, totalDistortion = 0, totRateY = 0, totalRd = 0;
    final pd = x.planes[0];
    for (var idy = 0; idy < 2; idy += n4h) {
      for (var idx = 0; idx < 2; idx += n4w) {
        _bestMode4x4 = dcPred;
        _r4Rate = _intMax;
        _r4RateY = _intMax;
        _r4Dist = _int64Max;
        final i = idy * 2 + idx;
        Int32List costs = mbmodeCost;
        var costOff = 0;
        if (cm.frameType == keyFrame) {
          final a = _aboveBlockMode(mic, x.aboveMi, i);
          final l = _leftBlockMode(mic, x.leftMi, i);
          costs = yModeCosts;
          costOff = (a * 10 + l) * 10;
        }
        final thisRd = _rdPickIntra4x4Block(idy, idx, costs, costOff,
            pd.aboveCtx + idx, pd.leftCtx + idy, bsize, bestRd - totalRd);
        if (thisRd >= bestRd - totalRd) return _int64Max;
        totalRd += thisRd;
        cost += _r4Rate;
        totalDistortion += _r4Dist;
        totRateY += _r4RateY;
        mic.bmiMode[i] = _bestMode4x4;
        for (var j = 1; j < n4h; ++j) {
          mic.bmiMode[i + j * 2] = _bestMode4x4;
        }
        for (var j = 1; j < n4w; ++j) {
          mic.bmiMode[i + j] = _bestMode4x4;
        }
        if (totalRd >= bestRd) return _int64Max;
      }
    }
    _r4Rate = cost;
    _r4RateY = totRateY;
    _r4Dist = totalDistortion;
    mic.mode = mic.bmiMode[3];
    return _rdcost(x.rdmult, x.rddiv, cost, totalDistortion);
  }

  /// rd_pick_intra_sby_mode. Results in [_sbRate], [_sbRateTok], [_sbDist],
  /// [_sbSkip].
  int _rdPickIntraSbyMode(int bsize, int bestRd) {
    final mic = x.mi;
    var modeSelected = dcPred;
    var bestTx = tx4x4;
    final a = _aboveBlockMode(mic, x.aboveMi, 0);
    final l = _leftBlockMode(mic, x.leftMi, 0);
    final bmodeCosts = (a * 10 + l) * 10;
    x.skipTxfm.fillRange(0, 12, _skipTxfmNone);
    for (var mode = dcPred; mode <= tmPred; mode++) {
      if (sf.useNonrdPickMode != 0) {
        if (_conditionalSkipIntra(mode, modeSelected)) continue;
        if (_sbSkip) break;
      }
      mic.mode = mode;
      final thisRateTokenonly = _superBlockYrd(bsize, bestRd);
      if (thisRateTokenonly == _intMax) continue;
      final thisRate = thisRateTokenonly + yModeCosts[bmodeCosts + mode];
      final thisRd = _rdcost(x.rdmult, x.rddiv, thisRate, _trDist);
      if (thisRd < bestRd) {
        modeSelected = mode;
        bestRd = thisRd;
        bestTx = mic.txSize;
        _sbRate = thisRate;
        _sbRateTok = thisRateTokenonly;
        _sbDist = _trDist;
        _sbSkip = _trSkip;
      }
    }
    mic.mode = modeSelected;
    mic.txSize = bestTx;
    return bestRd;
  }

  /// super_block_uvrd (intra). Returns false if the cost is invalid.
  bool _superBlockUvrd(int bsize, int refBestRd) {
    var isCostValid = refBestRd >= 0;
    var rate = 0, distortion = 0;
    var skippable = true;
    final uvTxSize = _planeTxSize(1);
    for (var plane = 1; plane < 3; ++plane) {
      final pnrate = _txfmRdInPlane(refBestRd, plane, bsize, uvTxSize);
      if (pnrate == _intMax) {
        isCostValid = false;
        break;
      }
      rate += pnrate;
      distortion += _trDist;
      skippable &= _trSkip;
    }
    if (!isCostValid) {
      _uvRate = _intMax;
      _uvDist = _int64Max;
      _uvSkip = false;
      return false;
    }
    _uvRate = rate;
    _uvDist = distortion;
    _uvSkip = skippable;
    return true;
  }

  /// rd_pick_intra_sbuv_mode. Results in [_sbuvRate], [_sbuvRateTok],
  /// [_sbuvDist], [_sbuvSkip].
  void _rdPickIntraSbuvMode(int bsize, int maxTxSize) {
    final mi = x.mi;
    var modeSelected = dcPred;
    var bestRd = _int64Max;
    x.skipTxfm.fillRange(0, 12, _skipTxfmNone);
    for (var mode = dcPred; mode <= tmPred; ++mode) {
      if (sf.intraUvModeMask[maxTxSize] & (1 << mode) == 0) continue;
      mi.uvMode = mode;
      if (!_superBlockUvrd(bsize, bestRd)) continue;
      final thisRate =
          _uvRate + intraUvModeCost[(cm.frameType * 10 + mi.mode) * 10 + mode];
      final thisRd = _rdcost(x.rdmult, x.rddiv, thisRate, _uvDist);
      if (thisRd < bestRd) {
        modeSelected = mode;
        bestRd = thisRd;
        _sbuvRate = thisRate;
        _sbuvRateTok = _uvRate;
        _sbuvDist = _uvDist;
        _sbuvSkip = _uvSkip;
        // x->select_tx_size is always set on this path: no swap_block_ptr.
      }
    }
    mi.uvMode = modeSelected;
  }

  /// vp9_rd_pick_intra_mode_sb.
  void _rdPickIntraModeSb(
      _RdCost rdCost, int bsize, _PickModeContext ctx, int bestRd) {
    final mi = x.mi;
    var rateY = 0, rateUv = 0, rateYTokenonly = 0, rateUvTokenonly = 0;
    var ySkip = false, uvSkip = false;
    var distY = 0, distUv = 0;
    x.skipEncode = 0;
    ctx.skip = 0;
    mi.ref0 = intraFrame;
    mi.ref1 = noRefFrame;
    mi.interpFilter = switchableFilters;
    if (bsize >= block8x8) {
      _sbRate = 0;
      _sbRateTok = 0;
      _sbDist = 0;
      _sbSkip = false;
      if (_rdPickIntraSbyMode(bsize, bestRd) >= bestRd) {
        rdCost.rate = _intMax;
        return;
      }
      rateY = _sbRate;
      rateYTokenonly = _sbRateTok;
      distY = _sbDist;
      ySkip = _sbSkip;
    } else {
      if (_rdPickIntraSub8x8YMode(bestRd) >= bestRd) {
        rdCost.rate = _intMax;
        return;
      }
      rateY = _r4Rate;
      rateYTokenonly = _r4RateY;
      distY = _r4Dist;
    }
    final pd = x.planes[1];
    final maxUvTxSize =
        uvTxsizeLookup[((bsize * 4 + mi.txSize) * 2 + pd.ssX) * 2 + pd.ssY];
    _sbuvRate = 0;
    _sbuvRateTok = 0;
    _sbuvDist = 0;
    _sbuvSkip = false;
    _rdPickIntraSbuvMode(_imax(block8x8, bsize), maxUvTxSize);
    rateUv = _sbuvRate;
    rateUvTokenonly = _sbuvRateTok;
    distUv = _sbuvDist;
    uvSkip = _sbuvSkip;
    final skipProb = cm.fc[fcSkipProbs + _skipContext(x)];
    if (ySkip && uvSkip) {
      rdCost.rate = rateY +
          rateUv -
          rateYTokenonly -
          rateUvTokenonly +
          _costBit(skipProb, 1);
    } else {
      rdCost.rate = rateY + rateUv + _costBit(skipProb, 0);
    }
    rdCost.dist = distY + distUv;
    ctx.mic.copyFrom(mi);
    ctx.mbmiExt.copyFrom(x.mbmiExt);
    rdCost.rdcost = _rdcost(x.rdmult, x.rddiv, rdCost.rate, rdCost.dist);
  }
}

int _combineCtx(int a, int l) => (a != 0 ? 1 : 0) + (l != 0 ? 1 : 0);

// Out-parameters of the RD intra search.
int _trDist = 0, _trSse = 0;
bool _trSkip = false;
int _r4Rate = 0, _r4RateY = 0, _r4Dist = 0, _bestMode4x4 = 0;
int _sbRate = 0, _sbRateTok = 0, _sbDist = 0;
bool _sbSkip = false;
int _uvRate = 0, _uvDist = 0;
bool _uvSkip = false;
int _sbuvRate = 0, _sbuvRateTok = 0, _sbuvDist = 0;
bool _sbuvSkip = false;
