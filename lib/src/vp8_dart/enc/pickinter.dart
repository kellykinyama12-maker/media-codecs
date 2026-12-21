part of '../encoder.dart';

// Real-time mode decision: port of vp8/encoder/pickinter.c plus the helpers
// it uses from rdopt.c (vp8_mv_pred, vp8_cal_sad, VP8_UVSSE,
// vp8_cost_mv_ref) and vp8/common/findnearmv.c.

const List<int> _mvRefTree = [
  -_zeroMv, 2, -_nearestMv, 4, -_nearMv, 6, //
  -_newMv, -_splitMv
];

int _costBit(int prob, int bit) => _probCost[bit != 0 ? 255 - prob : prob];

int _treedCost(List<int> t, List<int> p, int pOff, int v, int n) {
  var c = 0;
  var i = 0;
  do {
    final b = (v >> --n) & 1;
    c += _costBit(p[pOff + (i >> 1)], b);
    i = t[i + b];
  } while (n != 0);
  return c;
}

void _insertSortMv(Int32List arr, int len) {
  for (var i = 1; i <= len - 1; ++i) {
    for (var j = 0; j < i; ++j) {
      if (arr[j] > arr[i]) {
        final temp = arr[i];
        for (var k = i; k > j; k--) {
          arr[k] = arr[k - 1];
        }
        arr[j] = temp;
      }
    }
  }
}

void _insertSortSad(Int32List arr, Int32List idx, int len) {
  for (var i = 1; i <= len - 1; ++i) {
    for (var j = 0; j < i; ++j) {
      if (arr[j] > arr[i]) {
        final temp = arr[i], tempi = idx[i];
        for (var k = i; k > j; k--) {
          arr[k] = arr[k - 1];
          idx[k] = idx[k - 1];
        }
        arr[j] = temp;
        idx[j] = tempi;
      }
    }
  }
}

/// Scratch for one call of vp8_pick_inter_mode.
final class _PickScratch {
  final Int32List modeMvRow = Int32List(2 * 10);
  final Int32List modeMvCol = Int32List(2 * 10);
  final Int32List bestRefRow = Int32List(2);
  final Int32List bestRefCol = Int32List(2);
  final Int32List mdcounts = Int32List(4);
  final Int32List nearSadidx = Int32List(8);
  final Int32List nearSad = Int32List(8);
  final Int32List refFrameMap = Int32List(4);
  final Int32List nearRow = Int32List(8);
  final Int32List nearCol = Int32List(8);
  final Int32List nearRef = Int32List(8);
  final Int32List mvx = Int32List(8);
  final Int32List mvy = Int32List(8);
  final Uint8List mvRefP = Uint8List(4);
}

extension _PickInter on _Enc {
  // ---- vp8/common/findnearmv.c -----------------------------------------

  int _signBiasOf(int ref) => refFrameSignBias[ref];

  void _clampMv2(Int32List rows, Int32List cols, int i) {
    if (cols[i] < mbToLeftEdge - (16 << 3)) {
      cols[i] = mbToLeftEdge - (16 << 3);
    } else if (cols[i] > mbToRightEdge + (16 << 3)) {
      cols[i] = mbToRightEdge + (16 << 3);
    }
    if (rows[i] < mbToTopEdge - (16 << 3)) {
      rows[i] = mbToTopEdge - (16 << 3);
    } else if (rows[i] > mbToBottomEdge + (16 << 3)) {
      rows[i] = mbToBottomEdge + (16 << 3);
    }
  }

  /// vp8_find_near_mvs for the MB at [miIdx] followed by vp8_clamp_mv2 of
  /// the best mv, as pack_inter_mode_mvs does; returns the best mv packed
  /// as (row << 16) | (col & 0xffff) and leaves the counts in
  /// [_PickScratch.mdcounts].
  int findNearMvsBest(_PickScratch s, int refframe) {
    _findNearMvs(s, refframe);
    _clampMv2(s.nearRow, s.nearCol, 0);
    return (s.nearRow[0] << 16) | (s.nearCol[0] & 0xffff);
  }

  /// vp8_find_near_mvs: best / nearest / near in [_PickScratch.nearRow] /
  /// [_PickScratch.nearCol] 0..2, counts in [_PickScratch.mdcounts].
  void _findNearMvs(_PickScratch s, int refframe) {
    final stride = miStride;
    final here = miIdx;
    final above = here - stride, left = here - 1, aboveleft = above - 1;
    final nr = s.nearRow, nc = s.nearCol, cnt = s.mdcounts;
    nr[0] = nr[1] = nr[2] = 0;
    nc[0] = nc[1] = nc[2] = 0;
    cnt[0] = cnt[1] = cnt[2] = cnt[3] = 0;
    var mv = 0, cntx = 0;

    if (miRefFrame[above] != _intraFrame) {
      if (miMvRow[above] != 0 || miMvCol[above] != 0) {
        ++mv;
        nr[mv] = miMvRow[above];
        nc[mv] = miMvCol[above];
        if (_signBiasOf(miRefFrame[above]) != refFrameSignBias[refframe]) {
          nr[mv] = (-nr[mv]).toSigned(16);
          nc[mv] = (-nc[mv]).toSigned(16);
        }
        ++cntx;
      }
      cnt[cntx] += 2;
    }
    for (final (nb, w) in [(left, 2), (aboveleft, 1)]) {
      if (miRefFrame[nb] != _intraFrame) {
        if (miMvRow[nb] != 0 || miMvCol[nb] != 0) {
          var r = miMvRow[nb], c = miMvCol[nb];
          if (_signBiasOf(miRefFrame[nb]) != refFrameSignBias[refframe]) {
            r = (-r).toSigned(16);
            c = (-c).toSigned(16);
          }
          if (r != nr[mv] || c != nc[mv]) {
            ++mv;
            nr[mv] = r;
            nc[mv] = c;
            ++cntx;
          }
          cnt[cntx] += w;
        } else {
          cnt[0] += w;
        }
      }
    }
    if (cnt[3] != 0) {
      if (nr[mv] == nr[1] && nc[mv] == nc[1]) cnt[1] += 1;
    }
    cnt[3] = ((miMode[above] == _splitMv ? 1 : 0) +
                (miMode[left] == _splitMv ? 1 : 0)) *
            2 +
        (miMode[aboveleft] == _splitMv ? 1 : 0);
    if (cnt[2] > cnt[1]) {
      var t = cnt[1];
      cnt[1] = cnt[2];
      cnt[2] = t;
      t = nr[1];
      nr[1] = nr[2];
      nr[2] = t;
      t = nc[1];
      nc[1] = nc[2];
      nc[2] = t;
    }
    if (cnt[1] >= cnt[0]) {
      nr[0] = nr[1];
      nc[0] = nc[1];
    }
  }

  /// vp8_find_near_mvs_bias: fills NEARESTMV / NEARMV of both sign-bias
  /// sets and the best mvs; returns the sign bias of [refframe].
  int findNearMvsBias(_PickScratch s, int refframe) {
    final signBias = _signBiasOf(refframe);
    _findNearMvs(s, refframe);
    final nr = s.nearRow, nc = s.nearCol;
    final mr = s.modeMvRow, mc = s.modeMvCol;
    final sb = signBias * 10, nsb = (1 - signBias) * 10;
    mr[sb + _nearestMv] = nr[1];
    mc[sb + _nearestMv] = nc[1];
    mr[sb + _nearMv] = nr[2];
    mc[sb + _nearMv] = nc[2];
    s.bestRefRow[signBias] = nr[0];
    s.bestRefCol[signBias] = nc[0];
    // invert_and_clamp_mvs.
    for (final m in [_nearestMv, _nearMv]) {
      mr[nsb + m] = (-mr[sb + m]).toSigned(16);
      mc[nsb + m] = (-mc[sb + m]).toSigned(16);
      _clampMv2(mr, mc, nsb + m);
      _clampMv2(mr, mc, sb + m);
    }
    s.bestRefRow[1 - signBias] = (-s.bestRefRow[signBias]).toSigned(16);
    s.bestRefCol[1 - signBias] = (-s.bestRefCol[signBias]).toSigned(16);
    _clampMv2(s.bestRefRow, s.bestRefCol, 1 - signBias);
    _clampMv2(s.bestRefRow, s.bestRefCol, signBias);
    return signBias;
  }

  /// vp8_cost_mv_ref.
  int costMvRef(int m, _PickScratch s) {
    final p = s.mvRefP, cnt = s.mdcounts;
    for (var i = 0; i < 4; i++) {
      p[i] = _modeContexts[cnt[i] * 4 + i];
    }
    final e = (m - _nearestMv) * 2;
    return _treedCost(
        _mvRefTree, p, 0, _mvRefEncodings[e], _mvRefEncodings[e + 1]);
  }

  // ---- rdopt.c helpers --------------------------------------------------

  /// vp8_mv_pred into ([mvpRow], [mvpCol]); returns sr.
  int mvPred(_PickScratch s, int refframe) {
    final here = miIdx, stride = miStride;
    final above = here - stride, left = here - 1, aboveleft = above - 1;
    final nr = s.nearRow, nc = s.nearCol, nref = s.nearRef;
    var vcnt = 0;
    var find = false;
    var sr = 0;
    var mvR = 0, mvC = 0;

    void addNear(int ref, int row, int col, int signBias) {
      nr[vcnt] = row;
      nc[vcnt] = col;
      if (signBias != refFrameSignBias[refframe]) {
        nr[vcnt] = (-row).toSigned(16);
        nc[vcnt] = (-col).toSigned(16);
      }
      nref[vcnt] = ref;
    }

    if (miRefFrame[here] != _intraFrame) {
      for (var i = 0; i < 8; i++) {
        nr[i] = nc[i] = nref[i] = 0;
      }
      for (final nb in [above, left, aboveleft]) {
        if (miRefFrame[nb] != _intraFrame) {
          addNear(miRefFrame[nb], miMvRow[nb], miMvCol[nb],
              refFrameSignBias[miRefFrame[nb]]);
        }
        vcnt++;
      }
      if (lastFrameType != _keyFrame) {
        final mbOffset = (-mbToTopEdge ~/ 128 + 1) * (stride + 1) +
            (-mbToLeftEdge ~/ 128 + 1);
        for (final o in [
          mbOffset,
          mbOffset - stride - 1,
          mbOffset - 1,
          mbOffset + 1,
          mbOffset + stride + 1,
        ]) {
          if (lfRefFrame[o] != _intraFrame) {
            addNear(
                lfRefFrame[o], lfmvRow[o], lfmvCol[o], lfRefFrameSignBias[o]);
          }
          vcnt++;
        }
      }
      for (var i = 0; i < vcnt; ++i) {
        final k = s.nearSadidx[i];
        if (nref[k] != _intraFrame) {
          if (miRefFrame[here] == nref[k]) {
            mvR = nr[k];
            mvC = nc[k];
            find = true;
            sr = i < 3 ? 3 : 2;
            break;
          }
        }
      }
      if (!find) {
        for (var i = 0; i < vcnt; ++i) {
          s.mvx[i] = nr[i];
          s.mvy[i] = nc[i];
        }
        _insertSortMv(s.mvx, vcnt);
        _insertSortMv(s.mvy, vcnt);
        mvR = s.mvx[vcnt ~/ 2];
        mvC = s.mvy[vcnt ~/ 2];
        sr = 0;
      }
    }
    _clampRow[0] = mvR;
    _clampCol[0] = mvC;
    _clampMv2(_clampRow, _clampCol, 0);
    mvpRow = _clampRow[0];
    mvpCol = _clampCol[0];
    return sr;
  }

  /// vp8_cal_sad.
  void calSad(_PickScratch s, int reconYoffset) {
    final ns = s.nearSad;
    ns.fillRange(0, 8, 0);
    final dy = dstYOff, ds = dstYStride, db = dstBuf;
    int sad(Uint8List b, int o, int st) => sad16x16(thismb, 0, 16, b, o, st);
    if (mbToTopEdge == 0 && mbToLeftEdge == 0) {
      ns[0] = ns[1] = ns[2] = _intMax;
    } else if (mbToTopEdge == 0) {
      ns[0] = ns[2] = _intMax;
      ns[1] = sad(db, dy - 16, ds);
    } else if (mbToLeftEdge == 0) {
      ns[1] = ns[2] = _intMax;
      ns[0] = sad(db, dy - ds * 16, ds);
    } else {
      ns[0] = sad(db, dy - ds * 16, ds);
      ns[1] = sad(db, dy - 16, ds);
      ns[2] = sad(db, dy - ds * 16 - 16, ds);
    }
    if (lastFrameType != _keyFrame) {
      final fb = yv12Fb[lstFbIdx];
      final pb = fb.buf, ps = fb.yStride, py = fb.yOff + reconYoffset;
      if (mbToTopEdge == 0) ns[4] = _intMax;
      if (mbToLeftEdge == 0) ns[5] = _intMax;
      if (mbToRightEdge == 0) ns[6] = _intMax;
      if (mbToBottomEdge == 0) ns[7] = _intMax;
      if (ns[4] != _intMax) ns[4] = sad(pb, py - ps * 16, ps);
      if (ns[5] != _intMax) ns[5] = sad(pb, py - 16, ps);
      ns[3] = sad(pb, py, ps);
      if (ns[6] != _intMax) ns[6] = sad(pb, py + 16, ps);
      if (ns[7] != _intMax) ns[7] = sad(pb, py + ps * 16, ps);
      _insertSortSad(ns, s.nearSadidx, 8);
    } else {
      _insertSortSad(ns, s.nearSadidx, 3);
    }
  }

  /// VP8_UVSSE.
  int uvSse() {
    int mvRow = miMvRow[miIdx], mvCol = miMvCol[miIdx];
    final ps = preUvStride;
    mvRow += mvRow < 0 ? -1 : 1;
    mvCol += mvCol < 0 ? -1 : 1;
    mvRow = mvRow ~/ 2;
    mvCol = mvCol ~/ 2;
    final offset = (mvRow >> 3) * ps + (mvCol >> 3);
    final uo = preUOff + offset, vo = preVOff + offset;
    int sse2, sse1;
    if (((mvRow | mvCol) & 7) != 0) {
      subPixelVariance(preBd, uo, ps, mvCol & 7, mvRow & 7, srcBuf, srcUOff,
          srcUvStride, 8, 8);
      sse2 = lastSse;
      subPixelVariance(preBd, vo, ps, mvCol & 7, mvRow & 7, srcBuf, srcVOff,
          srcUvStride, 8, 8);
      sse1 = lastSse;
    } else {
      variance(preBuf, uo, ps, srcBuf, srcUOff, srcUvStride, 8, 8);
      sse2 = lastSse;
      variance(preBuf, vo, ps, srcBuf, srcVOff, srcUvStride, 8, 8);
      sse1 = lastSse;
    }
    return (sse2 + sse1) & 0xffffffff;
  }

  // ---- pickinter.c ------------------------------------------------------

  static int _cornerGrad(Uint8List s, int o, int stride, int offsetx,
      int offsety, int sgnx, int sgny) {
    final y1 = s[o + offsetx * stride + offsety];
    final y2 = s[o + offsetx * stride + offsety + sgny];
    final y3 = s[o + (offsetx + sgnx) * stride + offsety];
    final y4 = s[o + (offsetx + sgnx) * stride + offsety + sgny];
    return math.max(
        math.max((y1 - y2).abs(), (y1 - y3).abs()), (y1 - y4).abs());
  }

  bool _checkDotArtifactCandidate(Uint8List target, int to, int stride,
      Uint8List lastRef, int lo, int mbRow, int mbCol, int channel) {
    const threshold1 = 6, threshold2 = 3;
    final maxNum = mbs ~/ 10;
    final index = mbRow * mbCols + mbCol;
    var numFrames = 30;
    final shift = channel > 0 ? 7 : 15;
    if (oxcf.numberOfLayers > 1) numFrames = 20;
    zeroLastDotSuppress = 0;
    if (currentLayer == 0 &&
        consecZeroLastMvbias[index] > numFrames &&
        mbsZeroLastDotSuppress < maxNum &&
        oxcf.screenContentMode == 0) {
      zeroLastDotSuppress = 1;
      for (final (ox, oy, sx, sy) in [
        (0, 0, 1, 1),
        (0, shift, 1, -1),
        (shift, 0, -1, 1),
        (shift, shift, -1, -1),
      ]) {
        final gradLast = _cornerGrad(lastRef, lo, stride, ox, oy, sx, sy);
        final gradSource = _cornerGrad(target, to, stride, ox, oy, sx, sy);
        if (gradLast >= threshold1 && gradSource <= threshold2) {
          mbsZeroLastDotSuppress++;
          return true;
        }
      }
      return false;
    }
    return false;
  }

  /// vp8_get_inter_mbpred_error; the sse goes to [lastSse].
  int _getInterMbpredError(int mvRow, int mvCol) {
    final xo = mvCol & 7, yo = mvRow & 7;
    final inWhat = preYOff + (mvRow >> 3) * preStride + (mvCol >> 3);
    if ((xo | yo) != 0) {
      return subPixelVariance(
          preBd, inWhat, preStride, xo, yo, thismb, 0, 16, 16, 16);
    }
    return variance(thismb, 0, 16, preBuf, inWhat, preStride, 16, 16);
  }

  int _getPredictionError(int ib) {
    final o = _EncodeMb.yBlockOffset(ib, 16);
    var d = 0;
    for (var r = 0; r < 4; ++r) {
      for (var c = 0; c < 4; ++c) {
        final diff = thismb[o + r * 16 + c] - predictor[o + r * 16 + c];
        d += diff * diff;
      }
    }
    return d;
  }

  /// pick_intra4x4mby_modes: returns the rd error; the rate goes to
  /// [pickRate] and [pickBestDist] is the breakout distortion in / the
  /// distortion out.
  int _pickIntra4x4mbyModes() {
    final mic = miIdx;
    var cost = rdCosts[_rcMbmodeCost + frameType * 10 + _bPred];
    var distortion = 0;
    intraPredictionDownCopy();
    var bmodeCosts = _rcInterBmodeCosts;
    var i = 0;
    for (; i < 16; ++i) {
      if (frameType == _keyFrame) {
        final a = _aboveBlockMode(mic, i);
        final l = _leftBlockMode(mic, i);
        bmodeCosts = _rcBmodeCosts + a * 100 + l * 10;
      }
      var bestRd = _intMax;
      var bestMode = 0, bestRate = 0, bestDist = 0;
      for (var mode = _bDcPred; mode <= _bHePred; ++mode) {
        final rate = rdCosts[bmodeCosts + mode];
        intra4x4Predict(i, mode);
        final dist = _getPredictionError(i);
        final thisRd = _rdcost(rdmult, rddiv, rate, dist);
        if (thisRd < bestRd) {
          bestRate = rate;
          bestDist = dist;
          bestRd = thisRd;
          bestMode = mode;
        }
      }
      encodeIntra4x4block(i, bestMode);
      cost += bestRate;
      distortion += bestDist;
      miBmi[mic * 16 + i] = bestMode;
      if (distortion > pickBestDist) break;
    }
    pickRate = cost;
    if (i == 16) {
      pickBestDist = distortion;
      return _rdcost(rdmult, rddiv, cost, distortion);
    }
    pickBestDist = _intMax;
    return _intMax;
  }

  int _leftBlockMode(int mi, int b) {
    if ((b & 3) == 0) {
      final m = mi - 1;
      switch (miMode[m]) {
        case _bPred:
          return miBmi[m * 16 + b + 3];
        case _dcPred:
          return _bDcPred;
        case _vPred:
          return _bVePred;
        case _hPred:
          return _bHePred;
        case _tmPred:
          return _bTmPred;
        default:
          return _bDcPred;
      }
    }
    return miBmi[mi * 16 + b - 1];
  }

  int _aboveBlockMode(int mi, int b) {
    if ((b >> 2) == 0) {
      final m = mi - miStride;
      switch (miMode[m]) {
        case _bPred:
          return miBmi[m * 16 + b + 12];
        case _dcPred:
          return _bDcPred;
        case _vPred:
          return _bVePred;
        case _hPred:
          return _bHePred;
        case _tmPred:
          return _bTmPred;
        default:
          return _bDcPred;
      }
    }
    return miBmi[mi * 16 + b - 4];
  }

  /// pick_intra_mbuv_mode.
  void _pickIntraMbuvMode() {
    final b = dstBuf, s = dstUvStride;
    final ua = dstUOff - s, va = dstVOff - s;
    final utl = b[ua - 1], vtl = b[va - 1];
    int expectedUdc, expectedVdc;
    final ul = _uLeft, vl = _vLeft;
    for (var i = 0; i < 8; ++i) {
      ul[i] = b[dstUOff + i * s - 1];
      vl[i] = b[dstVOff + i * s - 1];
    }
    if (upAvailable == false && leftAvailable == false) {
      expectedUdc = 128;
      expectedVdc = 128;
    } else {
      var shift = 2, ua2 = 0, va2 = 0;
      if (upAvailable) {
        for (var i = 0; i < 8; ++i) {
          ua2 += b[ua + i];
          va2 += b[va + i];
        }
        shift++;
      }
      if (leftAvailable) {
        for (var i = 0; i < 8; ++i) {
          ua2 += ul[i];
          va2 += vl[i];
        }
        shift++;
      }
      expectedUdc = (ua2 + (1 << (shift - 1))) >> shift;
      expectedVdc = (va2 + (1 << (shift - 1))) >> shift;
    }
    var e0 = 0, e1 = 0, e2 = 0, e3 = 0;
    final sb = srcBuf, ss = srcUvStride;
    for (var i = 0; i < 8; ++i) {
      final us = srcUOff + i * ss, vs = srcVOff + i * ss;
      for (var j = 0; j < 8; ++j) {
        var predu = ul[i] + b[ua + j] - utl;
        var predv = vl[i] + b[va + j] - vtl;
        final up = sb[us + j], vp = sb[vs + j];
        if (predu < 0) predu = 0;
        if (predu > 255) predu = 255;
        if (predv < 0) predv = 0;
        if (predv > 255) predv = 255;
        var d = up - expectedUdc;
        e0 += d * d;
        d = vp - expectedVdc;
        e0 += d * d;
        d = up - b[ua + j];
        e1 += d * d;
        d = vp - b[va + j];
        e1 += d * d;
        d = up - ul[i];
        e2 += d * d;
        d = vp - vl[i];
        e2 += d * d;
        d = up - predu;
        e3 += d * d;
        d = vp - predv;
        e3 += d * d;
      }
    }
    var bestError = _intMax, bestMode = 0;
    final errs = [e0, e1, e2, e3];
    for (var i = _dcPred; i <= _tmPred; ++i) {
      if (bestError > errs[i]) {
        bestError = errs[i];
        bestMode = i;
      }
    }
    miUvMode[miIdx] = bestMode;
  }

  void _checkForEncodeBreakout(int sse) {
    var threshold = (dequantY1[1] * dequantY1[1]) >> 4;
    if (threshold < encodeBreakout) threshold = encodeBreakout;
    if (sse < threshold) {
      final sse2 = uvSse();
      skip = (sse2 * 2 < encodeBreakout) ? 1 : 0;
    }
  }

  /// vp8_pick_inter_mode. Sets [pickRate], [pickDistortion] and
  /// [pickIntra].
  void pickInterMode(
      int reconYoffset, int reconUvoffset, int mbRow, int mbCol) {
    final s = _pick;
    final mi = miIdx;
    var bestRd = _intMax;
    var rdAdjustment = 100;
    var bestIntraRd = _intMax;
    var bestModeIndex = 0;
    var sse = _uintMax, bestRdSse = _uintMax;
    final sfImprovedMvPred = sf.improvedMvPred;
    var saddone = false;
    var sr = 0;
    var signBias = 0;
    var dotArtifactCandidate = false;
    // best_mbmode.
    var bMode = 0, bUvMode = 0, bRef = 0, bIs4x4 = 0, bMvRow = 0, bMvCol = 0;
    var bPart = 0, bSkip = 0, bClamp = 0, bSeg = 0;
    var rate2 = 0, distortion2 = 0;

    for (var i = 0; i < 8; i++) {
      s.nearSadidx[i] = i;
    }
    final ylOff = yv12Fb[lstFbIdx];
    if ((refFrameFlags & _vp8Last) != 0) {
      final lastY = ylOff.yOff + reconYoffset;
      dotArtifactCandidate = _checkDotArtifactCandidate(
          srcBuf, srcYOff, srcYStride, ylOff.buf, lastY, mbRow, mbCol, 0);
      if (!dotArtifactCandidate) {
        dotArtifactCandidate = _checkDotArtifactCandidate(
            srcBuf,
            srcUOff,
            srcUvStride,
            ylOff.buf,
            ylOff.uOff + reconUvoffset,
            mbRow,
            mbCol,
            1);
        if (!dotArtifactCandidate) {
          dotArtifactCandidate = _checkDotArtifactCandidate(
              srcBuf,
              srcVOff,
              srcUvStride,
              ylOff.buf,
              ylOff.vOff + reconUvoffset,
              mbRow,
              mbCol,
              2);
        }
      }
    }

    isSkin = 0;
    if (oxcf.screenContentMode == 0) {
      isSkin = skinMap[mbRow * mbCols + mbCol];
    }

    var modeMvBase = signBias * 10;
    var bestRefRow = 0, bestRefCol = 0;
    s.modeMvRow.fillRange(0, 20, 0);
    s.modeMvCol.fillRange(0, 20, 0);
    s.bestRefRow.fillRange(0, 2, 0);
    s.bestRefCol.fillRange(0, 2, 0);

    // get_reference_search_order.
    final map = s.refFrameMap;
    {
      var i = 0;
      map[i++] = _intraFrame;
      if ((refFrameFlags & _vp8Last) != 0) map[i++] = _lastFrame;
      if ((refFrameFlags & _vp8Gold) != 0) map[i++] = _goldenFrame;
      if ((refFrameFlags & _vp8Altr) != 0) map[i++] = _altrefFrame;
      for (; i < 4; ++i) {
        map[i] = -1;
      }
    }
    if (map[1] > 0) {
      signBias = findNearMvsBias(s, map[1]);
      modeMvBase = signBias * 10;
      bestRefRow = s.bestRefRow[signBias];
      bestRefCol = s.bestRefCol[signBias];
    }

    mbsTestedSoFar++;
    pickIntra = _intMax;
    skip = 0;
    miRefFrame[mi] = _intraFrame;

    if (speed < 12) {
      // calculate_zeromv_rd_adjustment.
      if (lfZeromvPct > 40) {
        var localMotionCheck = 0;
        for (final nb in [mi - 1, mi - 1 - miStride, mi - miStride]) {
          if (miRefFrame[nb] != _intraFrame &&
              miMvRow[nb].abs() < 8 &&
              miMvCol[nb].abs() < 8) {
            localMotionCheck++;
          }
        }
        if (((mbToTopEdge == 0 || mbToLeftEdge == 0) && localMotionCheck > 0) ||
            localMotionCheck > 2) {
          rdAdjustment = 80;
        } else if (localMotionCheck > 0) {
          rdAdjustment = 90;
        }
      }
    }
    if (dotArtifactCandidate) rdAdjustment = 150;

    for (var modeIndex = 0; modeIndex < _maxModes; ++modeIndex) {
      var thisRd = _intMax;
      final thisRefFrame = map[_refFrameOrder[modeIndex]];
      if (bestRd <= rdThreshes[modeIndex]) continue;
      if (thisRefFrame < 0) continue;
      miRefFrame[mi] = thisRefFrame;
      if (thisRefFrame != _intraFrame) {
        final fb = yv12Fb[refFbIdx(thisRefFrame)];
        preBuf = fb.buf;
        preBd = fb.bd;
        preYOff = fb.yOff + reconYoffset;
        preUOff = fb.uOff + reconUvoffset;
        preVOff = fb.vOff + reconUvoffset;
        if (signBias != refFrameSignBias[thisRefFrame]) {
          signBias = refFrameSignBias[thisRefFrame];
          modeMvBase = signBias * 10;
          bestRefRow = s.bestRefRow[signBias];
          bestRefCol = s.bestRefCol[signBias];
        }
      }
      if (modeTestHitCounts[modeIndex] != 0 && modeCheckFreq[modeIndex] > 1) {
        if (mbsTestedSoFar <=
            modeCheckFreq[modeIndex] * modeTestHitCounts[modeIndex]) {
          rdThreshMult[modeIndex] += 4;
          if (rdThreshMult[modeIndex] > _maxThreshmult) {
            rdThreshMult[modeIndex] = _maxThreshmult;
          }
          rdThreshes[modeIndex] = _i32(
              (rdBaselineThresh[modeIndex] >> 7) * rdThreshMult[modeIndex]);
          continue;
        }
      }
      modeTestHitCounts[modeIndex]++;
      rate2 = 0;
      distortion2 = 0;
      final thisMode = _modeOrder[modeIndex];
      miMode[mi] = thisMode;
      miUvMode[mi] = _dcPred;
      rate2 += refFrameCost[thisRefFrame];

      var evaluate = false;
      switch (thisMode) {
        case _bPred:
          distortion2 = _i32(bestRdSse);
          pickBestDist = distortion2;
          _pickIntra4x4mbyModes();
          distortion2 = pickBestDist;
          if (distortion2 == _intMax) {
            thisRd = _intMax;
          } else {
            rate2 += pickRate;
            distortion2 = variance(thismb, 0, 16, predictor, 0, 16, 16, 16);
            sse = lastSse;
            thisRd = _rdcost(rdmult, rddiv, rate2, distortion2);
            if (thisRd < bestIntraRd) {
              bestIntraRd = thisRd;
              pickIntra = distortion2;
            }
          }
        case _splitMv:
          break;
        case _dcPred:
        case _vPred:
        case _hPred:
        case _tmPred:
          buildIntraPredictorsMby(predictor, 0, 16);
          distortion2 = variance(thismb, 0, 16, predictor, 0, 16, 16, 16);
          sse = lastSse;
          rate2 += rdCosts[_rcMbmodeCost + frameType * 10 + thisMode];
          thisRd = _rdcost(rdmult, rddiv, rate2, distortion2);
          if (thisRd < bestIntraRd) {
            bestIntraRd = thisRd;
            pickIntra = distortion2;
          }
        case _newMv:
          {
            final sadpb = sadperbit16;
            final colMin = ((bestRefCol + 7) >> 3) - _maxFullPelVal;
            final rowMin = ((bestRefRow + 7) >> 3) - _maxFullPelVal;
            final colMax = (bestRefCol >> 3) + _maxFullPelVal;
            final rowMax = (bestRefRow >> 3) + _maxFullPelVal;
            final tmpColMin = mvColMin, tmpColMax = mvColMax;
            final tmpRowMin = mvRowMin, tmpRowMax = mvRowMax;
            final speedAdjust = speed > 5 ? (speed >= 8 ? 3 : 2) : 1;
            var stepParam = sf.firstStep + speedAdjust;
            int mvpFullRow, mvpFullCol;
            if (sfImprovedMvPred != 0) {
              if (!saddone) {
                calSad(s, reconYoffset);
                saddone = true;
              }
              sr = mvPred(s, miRefFrame[mi]);
              sr += speedAdjust;
              if (sr > stepParam) stepParam = sr;
              mvpFullCol = mvpCol >> 3;
              mvpFullRow = mvpRow >> 3;
            } else {
              mvpFullCol = bestRefCol >> 3;
              mvpFullRow = bestRefRow >> 3;
            }
            if (mvColMin < colMin) mvColMin = colMin;
            if (mvColMax > colMax) mvColMax = colMax;
            if (mvRowMin < rowMin) mvRowMin = rowMin;
            if (mvRowMax > rowMax) mvRowMax = rowMax;
            final furtherSteps =
                speed >= 8 ? 0 : (sf.maxStepSearchSteps - 1 - stepParam);
            int bestsme;
            if (sf.searchMethod == _searchHex) {
              bestsme = hexSearch(
                  mvpFullRow, mvpFullCol, sadpb, bestRefRow, bestRefCol);
              s.modeMvRow[modeMvBase + _newMv] = dMvRow;
              s.modeMvCol[modeMvBase + _newMv] = dMvCol;
            } else {
              bestsme = diamondSearchSad(mvpFullRow, mvpFullCol, stepParam,
                  sadpb, bestRefRow, bestRefCol);
              s.modeMvRow[modeMvBase + _newMv] = dMvRow;
              s.modeMvCol[modeMvBase + _newMv] = dMvCol;
              var n = num00;
              var n00 = 0;
              while (n < furtherSteps) {
                n++;
                if (n00 != 0) {
                  n00--;
                } else {
                  final thissme = diamondSearchSad(mvpFullRow, mvpFullCol,
                      stepParam + n, sadpb, bestRefRow, bestRefCol);
                  n00 = num00;
                  if (thissme < bestsme) {
                    bestsme = thissme;
                    s.modeMvRow[modeMvBase + _newMv] = dMvRow;
                    s.modeMvCol[modeMvBase + _newMv] = dMvCol;
                  } else {
                    dMvRow = s.modeMvRow[modeMvBase + _newMv];
                    dMvCol = s.modeMvCol[modeMvBase + _newMv];
                  }
                }
              }
            }
            mvColMin = tmpColMin;
            mvColMax = tmpColMax;
            mvRowMin = tmpRowMin;
            mvRowMax = tmpRowMax;
            if (bestsme < _intMax) {
              findFractionalMvStep(bestRefRow, bestRefCol, errorperbit);
              distortion2 = subpelDistortion;
              sse = subpelSse;
            }
            s.modeMvRow[modeMvBase + _newMv] = dMvRow;
            s.modeMvCol[modeMvBase + _newMv] = dMvCol;
            _clampMv2(s.modeMvRow, s.modeMvCol, modeMvBase + thisMode);
            rate2 += mvBitCost(s.modeMvRow[modeMvBase + _newMv],
                s.modeMvCol[modeMvBase + _newMv], bestRefRow, bestRefCol, 128);
          }
          evaluate = true;
        case _nearestMv:
        case _nearMv:
          evaluate = true;
        case _zeroMv:
          evaluate = true;
      }
      if (evaluate) {
        final k = modeMvBase + thisMode;
        final mr = s.modeMvRow[k], mc = s.modeMvCol[k];
        if ((thisMode == _newMv ||
                thisMode == _nearestMv ||
                thisMode == _nearMv) &&
            mr == 0 &&
            mc == 0) {
          continue;
        }
        if ((mr >> 3) < mvRowMin ||
            (mr >> 3) > mvRowMax ||
            (mc >> 3) < mvColMin ||
            (mc >> 3) > mvColMax) {
          continue;
        }
        rate2 += costMvRef(thisMode, s);
        miMvRow[mi] = mr;
        miMvCol[mi] = mc;
        // evaluate_inter_mode.
        if (thisMode != _newMv || sf.halfPixelSearch == 0 || fullPixel == 1) {
          distortion2 = _getInterMbpredError(mr, mc);
          sse = lastSse;
        }
        thisRd = _rdcost(rdmult, rddiv, rate2, distortion2);
        if (oxcf.screenContentMode == 0 &&
            thisMode == _zeroMv &&
            miRefFrame[mi] == _lastFrame &&
            closestReferenceFrame == _lastFrame) {
          var adj = rdAdjustment;
          if (isSkin != 0) adj = 100;
          thisRd = _i32(thisRd * adj ~/ 100);
        }
        _checkForEncodeBreakout(sse);
      }

      if (thisRd < bestRd || skip != 0) {
        bestModeIndex = modeIndex;
        pickRate = rate2;
        pickDistortion = distortion2;
        bestRdSse = sse;
        bestRd = thisRd;
        bMode = miMode[mi];
        bUvMode = miUvMode[mi];
        bRef = miRefFrame[mi];
        bIs4x4 = miIs4x4[mi];
        bMvRow = miMvRow[mi];
        bMvCol = miMvCol[mi];
        bPart = miPartitioning[mi];
        bSkip = miMbSkipCoeff[mi];
        bClamp = miNeedToClampMvs[mi];
        bSeg = miSegmentId[mi];
        rdThreshMult[modeIndex] = rdThreshMult[modeIndex] >= _minThreshmult + 2
            ? rdThreshMult[modeIndex] - 2
            : _minThreshmult;
        rdThreshes[modeIndex] =
            _i32((rdBaselineThresh[modeIndex] >> 7) * rdThreshMult[modeIndex]);
      } else {
        rdThreshMult[modeIndex] += 4;
        if (rdThreshMult[modeIndex] > _maxThreshmult) {
          rdThreshMult[modeIndex] = _maxThreshmult;
        }
        rdThreshes[modeIndex] =
            _i32((rdBaselineThresh[modeIndex] >> 7) * rdThreshMult[modeIndex]);
      }
      if (skip != 0) break;
    }

    if (rdBaselineThresh[bestModeIndex] > 0 &&
        rdBaselineThresh[bestModeIndex] < (_intMax >> 2)) {
      final bestAdjustment = rdThreshMult[bestModeIndex] >> 3;
      rdThreshMult[bestModeIndex] =
          rdThreshMult[bestModeIndex] >= _minThreshmult + bestAdjustment
              ? rdThreshMult[bestModeIndex] - bestAdjustment
              : _minThreshmult;
      rdThreshes[bestModeIndex] = _i32(
          (rdBaselineThresh[bestModeIndex] >> 7) * rdThreshMult[bestModeIndex]);
    }
    {
      var thisRdbin = pickDistortion >> 7;
      if (thisRdbin >= 1024) thisRdbin = 1023;
      errorBins[thisRdbin]++;
    }

    if (skip == 0) {
      miMode[mi] = bMode;
      miUvMode[mi] = bUvMode;
      miRefFrame[mi] = bRef;
      miIs4x4[mi] = bIs4x4;
      miMvRow[mi] = bMvRow;
      miMvCol[mi] = bMvCol;
      miPartitioning[mi] = bPart;
      miMbSkipCoeff[mi] = bSkip;
      miNeedToClampMvs[mi] = bClamp;
      miSegmentId[mi] = bSeg;
    }
    if (bMode <= _bPred) _pickIntraMbuvMode();
    if (signBias != refFrameSignBias[miRefFrame[mi]]) {
      bestRefRow = s.bestRefRow[1 - signBias];
      bestRefCol = s.bestRefCol[1 - signBias];
    }
    // update_mvcount.
    if (miMode[mi] == _newMv) {
      final rowIdx = _mvMax + ((miMvRow[mi] - bestRefRow) >> 1);
      final colIdx = _mvMax + ((miMvCol[mi] - bestRefCol) >> 1);
      if (rowIdx >= 0 && rowIdx < _mvVals && colIdx >= 0 && colIdx < _mvVals) {
        mvCount[rowIdx]++;
        mvCount[_mvVals + colIdx]++;
      }
    }
  }

  /// vp8_pick_intra_mode; returns the rate.
  int pickIntraMode() {
    var error16x16 = _intMax;
    var bestRate = 0, bestMode = _dcPred, bestSse = 0;
    final mi = miIdx;
    miRefFrame[mi] = _intraFrame;
    _pickIntraMbuvMode();
    for (var mode = _dcPred; mode <= _tmPred; ++mode) {
      miMode[mi] = mode;
      buildIntraPredictorsMby(predictor, 0, 16);
      final distortion = variance(thismb, 0, 16, predictor, 0, 16, 16, 16);
      final sse = lastSse;
      final rate = rdCosts[_rcMbmodeCost + frameType * 10 + mode];
      final thisRd = _rdcost(rdmult, rddiv, rate, distortion);
      if (error16x16 > thisRd) {
        error16x16 = thisRd;
        bestMode = mode;
        bestSse = _i32(sse);
        bestRate = rate;
      }
    }
    miMode[mi] = bestMode;
    pickBestDist = bestSse;
    final error4x4 = _pickIntra4x4mbyModes();
    if (error4x4 < error16x16) {
      miMode[mi] = _bPred;
      bestRate = pickRate;
    }
    return bestRate;
  }
}

final Int32List _clampRow = Int32List(1), _clampCol = Int32List(1);
final Uint8List _uLeft = Uint8List(8), _vLeft = Uint8List(8);
