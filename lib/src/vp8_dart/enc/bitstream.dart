part of '../encoder.dart';

// Bitstream writing: ports of vp8/encoder/{boolhuff, bitstream, encodemv,
// treewriter}.c and vp8/common/treecoder.c.

const List<int> _ymodeTree = [
  -_dcPred, 2, 4, 6, -_vPred, -_hPred, -_tmPred, //
  -_bPred
];
const List<int> _kfYmodeTree = [
  -_bPred, 2, 4, 6, -_dcPred, -_vPred, -_hPred, //
  -_tmPred
];
const List<int> _uvModeTree = [-_dcPred, 2, -_vPred, 4, -_hPred, -_tmPred];
const List<int> _bmodeTree = [
  -0, 2, -1, 4, -2, 6, 8, 12, -3, 10, -5, -6, -4, 14, -7, 16, -8, -9, //
];
const List<int> _subMvRefTree = [-10, 2, -11, 4, -12, -13];
const List<int> _coefTree = [
  -_dctEobToken, 2, -0, 4, -1, 6, 8, 12, -2, 10, -3, -4, 14, 16, -5, -6, //
  18, 20, -7, -8, -9, -10,
];
const List<int> _coefEncodings = [
  2, 2, 6, 3, 28, 5, 58, 6, 59, 6, 60, 6, 61, 6, 124, 7, 125, 7, 126, 7, //
  127, 7, 0, 1,
];
const List<int> _subMvRefProb = [180, 162, 25];
const List<int> _kfUvModeProb = [142, 114, 183];
const List<int> _kfYmodeProb = [145, 156, 163, 128];
const List<int> _ymodeProbDefault = [112, 86, 140, 37];
const List<int> _uvModeProbDefault = [162, 101, 204];

// vp8_extra_bits: probabilities, length and base value per token.
const List<List<int>> _extraProbs = [
  [], [], [], [], [], [159], [165, 145], [173, 148, 140], //
  [176, 155, 140, 135], [180, 157, 141, 134, 130],
  [254, 254, 243, 230, 196, 177, 153, 140, 133, 130, 129], [],
];
const List<int> _extraLen = [0, 0, 0, 0, 0, 1, 2, 3, 4, 5, 11, 0];
const List<int> _extraBase = [0, 1, 2, 3, 4, 5, 7, 11, 19, 35, 67, 0];

extension _PackTokens on Vp8BoolEncoder {
  /// vp8_pack_tokens (the sign bit uses split = (range + 1) >> 1 as libvpx).
  void packTokens(_Enc e, int from, int to, Uint8List coefProbs) {
    for (var p = from; p < to; ++p) {
      final t = e.tokToken[p];
      final ctx = e.tokCtx[p];
      var v = _coefEncodings[t * 2];
      var n = _coefEncodings[t * 2 + 1];
      var i = 0;
      if (e.tokSkipEob[p] != 0) {
        n--;
        i = 2;
      }
      do {
        final bb = (v >> --n) & 1;
        encodeBool(bb, coefProbs[ctx + (i >> 1)]);
        i = _coefTree[i + bb];
      } while (n != 0);
      if (_extraBase[t] != 0) {
        final ex = e.tokExtra[p];
        final l = _extraLen[t];
        if (l != 0) {
          final probs = _extraProbs[t];
          final v2 = ex >> 1;
          for (var k = 0; k < l; k++) {
            encodeBool((v2 >> (l - 1 - k)) & 1, probs[k]);
          }
        }
        // Sign: libvpx's inline split (range + 1) >> 1 equals
        // 1 + (((range - 1) * 128) >> 8) for every range in 128..255.
        encodeBool(ex & 1, 128);
      }
    }
  }
}

int _costBranch(int ct0, int ct1, int p) =>
    (ct0 * _probCost[p] + ct1 * _probCost[255 - p]) >> 8;

/// vp8_tree_probs_from_distribution for an alphabet of [n] tokens.
void _treeProbsFromDistribution(
    int n,
    List<int> enc,
    List<int> tree,
    Uint8List probs,
    int po,
    Int32List branchCt,
    int bo,
    Int32List events,
    int eo) {
  final treeLen = n - 1;
  for (var t = 0; t < treeLen; ++t) {
    branchCt[bo + t * 2] = 0;
    branchCt[bo + t * 2 + 1] = 0;
  }
  for (var t = 0; t < n; ++t) {
    var l = enc[t * 2 + 1];
    final e = enc[t * 2];
    final ct = events[eo + t];
    var i = 0;
    do {
      final b = (e >> --l) & 1;
      final j = i >> 1;
      branchCt[bo + j * 2 + b] = (branchCt[bo + j * 2 + b] + ct) & 0xffffffff;
      i = tree[i + b];
    } while (i > 0);
  }
  for (var t = 0; t < treeLen; ++t) {
    final c0 = branchCt[bo + t * 2] & 0xffffffff;
    final tot = (c0 + (branchCt[bo + t * 2 + 1] & 0xffffffff)) & 0xffffffff;
    if (tot != 0) {
      final p = ((c0 * 256 + (tot >> 1)) & 0xffffffff) ~/ tot;
      probs[po + t] = p < 256 ? (p != 0 ? p : 1) : 255;
    } else {
      probs[po + t] = 128;
    }
  }
}

extension _Bitstream on _Enc {
  // ---- mode probability updates ----------------------------------------

  void _updateMode(Vp8BoolEncoder w, int n, List<int> enc, List<int> tree,
      Uint8List pcur, Int32List counts) {
    final pnew = Uint8List(n - 1);
    final bct = Int32List(2 * (n - 1));
    _treeProbsFromDistribution(n, enc, tree, pnew, 0, bct, 0, counts, 0);
    var newB = 0, oldB = 0;
    for (var i = 0; i < n - 1; i++) {
      newB += _costBranch(bct[i * 2], bct[i * 2 + 1], pnew[i]);
      oldB += _costBranch(bct[i * 2], bct[i * 2 + 1], pcur[i]);
    }
    if (newB + ((n - 1) << 8) < oldB) {
      w.writeBit(1);
      for (var j = 0; j < n - 1; j++) {
        final p = pnew[j];
        pcur[j] = p != 0 ? p : 1;
        w.encodeValue(pcur[j], 8);
      }
    } else {
      w.writeBit(0);
    }
  }

  // ---- motion vectors ----------------------------------------------------

  static void _encodeMvComponent(
      Vp8BoolEncoder w, int v, Uint8List mvc, int p) {
    final x = v < 0 ? -v : v;
    if (x < 8) {
      w.encodeBool(0, mvc[p]);
      w.treedWrite(_smallMvTree, mvc, p + 2, x, 3);
      if (x == 0) return;
    } else {
      w.encodeBool(1, mvc[p]);
      for (var i = 0; i < 3; i++) {
        w.encodeBool((x >> i) & 1, mvc[p + 9 + i]);
      }
      for (var i = _mvlongWidth - 1; i > 3; i--) {
        w.encodeBool((x >> i) & 1, mvc[p + 9 + i]);
      }
      if ((x & 0xFFF0) != 0) w.encodeBool((x >> 3) & 1, mvc[p + 9 + 3]);
    }
    w.encodeBool(v < 0 ? 1 : 0, mvc[p + 1]);
  }

  void _writeMv(Vp8BoolEncoder w, int row, int col, int refRow, int refCol) {
    final er = (row - refRow).toSigned(16), ec = (col - refCol).toSigned(16);
    _encodeMvComponent(w, er >> 1, fc.mvc, 0);
    _encodeMvComponent(w, ec >> 1, fc.mvc, 19);
  }

  static void _calcProb(Uint8List p, int i, int ct0, int ct1) {
    final tot = (ct0 + ct1) & 0xffffffff;
    if (tot != 0) {
      final x = ((((ct0 * 255) & 0xffffffff) ~/ tot) & ~1) & 0xff;
      p[i] = x != 0 ? x : 1;
    }
  }

  bool _updateMvProb(Vp8BoolEncoder w, int ct0, int ct1, Uint8List cur, int ci,
      int newP, int updateP) {
    final curB = _costBranch(ct0, ct1, cur[ci]);
    final newB = _costBranch(ct0, ct1, newP);
    final cost =
        7 - 1 + ((_probCost[255 - updateP] - _probCost[updateP] + 128) >> 8);
    if (curB - newB > cost) {
      cur[ci] = newP;
      w.encodeBool(1, updateP);
      w.encodeValue(newP >> 1, 7);
      return true;
    }
    w.encodeBool(0, updateP);
    return false;
  }

  bool _writeComponentProbs(Vp8BoolEncoder w, int comp) {
    final mvc = fc.mvc;
    final p = comp * 19;
    final pnew = Uint8List(19);
    for (var i = 0; i < 19; i++) {
      pnew[i] = _defaultMvContext[p + i];
    }
    final ev = mvCount;
    final eo = comp * _mvVals;
    var isShort0 = 0, isShort1 = 0, sign0 = 0, sign1 = 0;
    final bitCt = Int32List(_mvlongWidth * 2);
    final shortCt = Int32List(8);
    final shortBct = Int32List(7 * 2);
    {
      final c = ev[eo + _mvMax];
      isShort0 += c;
      shortCt[0] += c;
    }
    for (var j = 1; j <= _mvMax; ++j) {
      final c1 = ev[eo + _mvMax + j];
      final c2 = ev[eo + _mvMax - j];
      final c = c1 + c2;
      sign0 += c1;
      sign1 += c2;
      if (j < 8) {
        isShort0 += c;
        shortCt[j] += c;
      } else {
        isShort1 += c;
        for (var k = _mvlongWidth - 1; k >= 0; --k) {
          bitCt[k * 2 + ((j >> k) & 1)] += c;
        }
      }
    }
    _calcProb(pnew, 0, isShort0, isShort1);
    _calcProb(pnew, 1, sign0, sign1);
    {
      final tmp = Uint8List(7);
      _treeProbsFromDistribution(
          8, _smallMvEncodings, _smallMvTree, tmp, 0, shortBct, 0, shortCt, 0);
      for (var j = 0; j < 7; j++) {
        _calcProb(pnew, 2 + j, shortBct[j * 2], shortBct[j * 2 + 1]);
      }
    }
    for (var j = 0; j < _mvlongWidth; j++) {
      _calcProb(pnew, 9 + j, bitCt[j * 2], bitCt[j * 2 + 1]);
    }
    var updated = false;
    var u = p;
    updated |= _updateMvProb(
        w, isShort0, isShort1, mvc, p, pnew[0], _mvUpdateProbs[u++]);
    updated |= _updateMvProb(
        w, sign0, sign1, mvc, p + 1, pnew[1], _mvUpdateProbs[u++]);
    for (var j = 0; j < 7; j++) {
      updated |= _updateMvProb(w, shortBct[j * 2], shortBct[j * 2 + 1], mvc,
          p + 2 + j, pnew[2 + j], _mvUpdateProbs[u++]);
    }
    for (var j = 0; j < _mvlongWidth; j++) {
      updated |= _updateMvProb(w, bitCt[j * 2], bitCt[j * 2 + 1], mvc,
          p + 9 + j, pnew[9 + j], _mvUpdateProbs[u++]);
    }
    return updated;
  }

  /// vp8_write_mvprobs.
  void _writeMvprobs(Vp8BoolEncoder w) {
    final f0 = _writeComponentProbs(w, 0);
    final f1 = _writeComponentProbs(w, 1);
    if (f0 || f1) buildComponentCostTable(fc.mvc, f0, f1);
  }

  // ---- reference frame probabilities -------------------------------------

  /// vp8_calc_ref_frame_costs.
  static void calcRefFrameCosts(
      Int32List cost, int probIntra, int probLast, int probGarf) {
    cost[_intraFrame] = _probCost[probIntra];
    cost[_lastFrame] = _probCost[255 - probIntra] + _probCost[probLast];
    cost[_goldenFrame] = _probCost[255 - probIntra] +
        _probCost[255 - probLast] +
        _probCost[probGarf];
    cost[_altrefFrame] = _probCost[255 - probIntra] +
        _probCost[255 - probLast] +
        _probCost[255 - probGarf];
  }

  /// vp8_convert_rfct_to_prob.
  void convertRfctToProb() {
    final rfct = countMbRefFrameUsage;
    final rfIntra = rfct[_intraFrame];
    final rfInter = rfct[_lastFrame] + rfct[_goldenFrame] + rfct[_altrefFrame];
    probIntraCoded = rfIntra * 255 ~/ (rfIntra + rfInter);
    if (probIntraCoded == 0) probIntraCoded = 1;
    probLastCoded = rfInter != 0 ? (rfct[_lastFrame] * 255) ~/ rfInter : 128;
    if (probLastCoded == 0) probLastCoded = 1;
    final ga = rfct[_goldenFrame] + rfct[_altrefFrame];
    probGfCoded = ga != 0 ? (rfct[_goldenFrame] * 255) ~/ ga : 128;
    if (probGfCoded == 0) probGfCoded = 1;
  }

  // ---- coefficient probability updates -----------------------------------

  static int _probUpdateSavings(int ct0, int ct1, int oldp, int newp, int upd) {
    final oldB = _costBranch(ct0, ct1, oldp);
    final newB = _costBranch(ct0, ct1, newp);
    final updateB = 8 + ((_probCost[255 - upd] - _probCost[upd]) >> 8);
    return oldB - newB - updateB;
  }

  int _independentCoefContextSavings() {
    var savings = 0;
    final sum = Int32List(12);
    final prevSavings = Int32List(11);
    for (var i = 0; i < 4; i++) {
      for (var j = 0; j < 8; j++) {
        sum.fillRange(0, 12, 0);
        prevSavings.fillRange(0, 11, 0);
        final List<int> probs =
            frameType == _keyFrame ? _defaultCoefCounts : coefCounts;
        final base = (i * 8 + j) * 3 * 12;
        for (var t = 0; t < 12; ++t) {
          for (var k = 0; k < 3; ++k) {
            final tmp = sum[t] & 0xffffffff;
            var v = (tmp + probs[base + k * 12 + t]) & 0xffffffff;
            if (v < tmp) v = _uintMax;
            sum[t] = v;
          }
        }
        for (var k = 0; k < 3; k++) {
          final ctx = ((i * 8 + j) * 3 + k);
          _treeProbsFromDistribution(12, _coefEncodings, _coefTree,
              frameCoefProbs, ctx * 11, frameBranchCt, ctx * 22, sum, 0);
          for (var t = 0; t < 11; t++) {
            final ct0 = frameBranchCt[ctx * 22 + t * 2] & 0xffffffff;
            final ct1 = frameBranchCt[ctx * 22 + t * 2 + 1] & 0xffffffff;
            final newp = frameCoefProbs[ctx * 11 + t];
            final oldp = fc.coefProbs[ctx * 11 + t];
            final upd = _coefUpdateProbs[ctx * 11 + t];
            final s = _probUpdateSavings(ct0, ct1, oldp, newp, upd);
            if (frameType != _keyFrame || newp != oldp) prevSavings[t] += s;
          }
        }
        for (var k = 0; k < 11; k++) {
          if (prevSavings[k] > 0 || frameType == _keyFrame) {
            savings += prevSavings[k];
          }
        }
      }
    }
    return savings;
  }

  int _defaultCoefContextSavings() {
    var savings = 0;
    for (var ctx = 0; ctx < 4 * 8 * 3; ctx++) {
      _treeProbsFromDistribution(12, _coefEncodings, _coefTree, frameCoefProbs,
          ctx * 11, frameBranchCt, ctx * 22, coefCounts, ctx * 12);
      for (var t = 0; t < 11; t++) {
        final ct0 = frameBranchCt[ctx * 22 + t * 2] & 0xffffffff;
        final ct1 = frameBranchCt[ctx * 22 + t * 2 + 1] & 0xffffffff;
        final s = _probUpdateSavings(ct0, ct1, fc.coefProbs[ctx * 11 + t],
            frameCoefProbs[ctx * 11 + t], _coefUpdateProbs[ctx * 11 + t]);
        if (s > 0) savings += s;
      }
    }
    return savings;
  }

  /// vp8_estimate_entropy_savings.
  int estimateEntropySavings() {
    var savings = 0;
    final rfct = countMbRefFrameUsage;
    final rfIntra = rfct[_intraFrame];
    final rfInter = rfct[_lastFrame] + rfct[_goldenFrame] + rfct[_altrefFrame];
    if (frameType != _keyFrame) {
      var newIntra = rfIntra * 255 ~/ (rfIntra + rfInter);
      if (newIntra == 0) newIntra = 1;
      final newLast = rfInter != 0 ? (rfct[_lastFrame] * 255) ~/ rfInter : 128;
      final ga = rfct[_goldenFrame] + rfct[_altrefFrame];
      final newGarf = ga != 0 ? (rfct[_goldenFrame] * 255) ~/ ga : 128;
      final cost = Int32List(4);
      calcRefFrameCosts(cost, newIntra, newLast, newGarf);
      final newtotal = rfct[0] * cost[0] +
          rfct[1] * cost[1] +
          rfct[2] * cost[2] +
          rfct[3] * cost[3];
      calcRefFrameCosts(cost, probIntraCoded, probLastCoded, probGfCoded);
      final oldtotal = rfct[0] * cost[0] +
          rfct[1] * cost[1] +
          rfct[2] * cost[2] +
          rfct[3] * cost[3];
      savings += _i32(oldtotal - newtotal) ~/ 256;
    }
    if ((oxcf.errorResilientMode & 2) != 0) {
      savings += _independentCoefContextSavings();
    } else {
      savings += _defaultCoefContextSavings();
    }
    return savings;
  }

  /// vp8_update_coef_probs.
  void _updateCoefProbs(Vp8BoolEncoder w) {
    final er = (oxcf.errorResilientMode & 2) != 0;
    final prevSavings = Int32List(11);
    for (var ij = 0; ij < 4 * 8; ij++) {
      prevSavings.fillRange(0, 11, 0);
      if (er) {
        for (var k = 0; k < 3; ++k) {
          final ctx = ij * 3 + k;
          for (var t = 0; t < 11; ++t) {
            prevSavings[t] += _probUpdateSavings(
                frameBranchCt[ctx * 22 + t * 2] & 0xffffffff,
                frameBranchCt[ctx * 22 + t * 2 + 1] & 0xffffffff,
                fc.coefProbs[ctx * 11 + t],
                frameCoefProbs[ctx * 11 + t],
                _coefUpdateProbs[ctx * 11 + t]);
          }
        }
      }
      for (var k = 0; k < 3; ++k) {
        final ctx = ij * 3 + k;
        for (var t = 0; t < 11; ++t) {
          final newp = frameCoefProbs[ctx * 11 + t];
          final oldp = fc.coefProbs[ctx * 11 + t];
          final upd = _coefUpdateProbs[ctx * 11 + t];
          var s = prevSavings[t];
          var u = 0;
          if (!er) {
            s = _probUpdateSavings(
                frameBranchCt[ctx * 22 + t * 2] & 0xffffffff,
                frameBranchCt[ctx * 22 + t * 2 + 1] & 0xffffffff,
                oldp,
                newp,
                upd);
          }
          if (s > 0) u = 1;
          if (er && frameType == _keyFrame && newp != oldp) u = 1;
          w.encodeBool(u, upd);
          if (u != 0) {
            fc.coefProbs[ctx * 11 + t] = newp;
            w.encodeValue(newp, 8);
          }
        }
      }
    }
  }

  // ---- modes -------------------------------------------------------------

  void _writeMbFeatures(Vp8BoolEncoder w, int seg) {
    if (segmentationEnabled != 0 && updateMbSegmentationMap != 0) {
      final p = mbSegmentTreeProbs;
      switch (seg) {
        case 1:
          w.encodeBool(0, p[0]);
          w.encodeBool(1, p[1]);
        case 2:
          w.encodeBool(1, p[0]);
          w.encodeBool(0, p[2]);
        case 3:
          w.encodeBool(1, p[0]);
          w.encodeBool(1, p[2]);
        default:
          w.encodeBool(0, p[0]);
          w.encodeBool(0, p[1]);
      }
    }
  }

  int _probSkipFalseForFrame() {
    final total = mbRows * mbCols;
    var p = (total - skipTrueCount) * 256 ~/ total;
    if (p <= 1) p = 1;
    if (p > 255) p = 255;
    return p;
  }

  void _writeKfmodes(Vp8BoolEncoder w) {
    var probSkipFalse = 0;
    if (mbNoCoeffSkip != 0) {
      probSkipFalse = _probSkipFalseForFrame();
      this.probSkipFalse = probSkipFalse;
      w.encodeValue(probSkipFalse, 8);
    }
    for (var r = 0; r < mbRows; r++) {
      for (var c = 0; c < mbCols; c++) {
        final m = (r + 1) * miStride + c + 1;
        final ym = miMode[m];
        if (updateMbSegmentationMap != 0) _writeMbFeatures(w, miSegmentId[m]);
        if (mbNoCoeffSkip != 0) w.encodeBool(miMbSkipCoeff[m], probSkipFalse);
        final e = ym * 2;
        w.treedWrite(_kfYmodeTree, _kfYmodeProb, 0, _kfYmodeEncodings[e],
            _kfYmodeEncodings[e + 1]);
        if (ym == _bPred) {
          for (var i = 0; i < 16; i++) {
            final a = _aboveBlockMode(m, i);
            final l = _leftBlockMode(m, i);
            final bm = miBmi[m * 16 + i];
            w.treedWrite(_bmodeTree, _kfBmodeProb, (a * 10 + l) * 9,
                _bmodeEncodings[bm * 2], _bmodeEncodings[bm * 2 + 1]);
          }
        }
        final uv = miUvMode[m];
        w.treedWrite(_uvModeTree, _kfUvModeProb, 0, _uvModeEncodings[uv * 2],
            _uvModeEncodings[uv * 2 + 1]);
      }
    }
  }

  void _packInterModeMvs(Vp8BoolEncoder w) {
    convertRfctToProb();
    var probSkipFalse = 0;
    if (mbNoCoeffSkip != 0) {
      probSkipFalse = _probSkipFalseForFrame();
      this.probSkipFalse = probSkipFalse;
      w.encodeValue(probSkipFalse, 8);
    }
    w.encodeValue(probIntraCoded, 8);
    w.encodeValue(probLastCoded, 8);
    w.encodeValue(probGfCoded, 8);
    _updateMode(w, 5, _ymodeEncodings, _ymodeTree, fc.ymodeProb, ymodeCount);
    _updateMode(
        w, 4, _uvModeEncodings, _uvModeTree, fc.uvModeProb, uvModeCount);
    _writeMvprobs(w);

    final s = _pick;
    for (var r = 0; r < mbRows; r++) {
      for (var c = 0; c < mbCols; c++) {
        final m = (r + 1) * miStride + c + 1;
        final rf = miRefFrame[m];
        final mode = miMode[m];
        mbToLeftEdge = -((c * 16) << 3);
        mbToRightEdge = ((mbCols - 1 - c) * 16) << 3;
        mbToTopEdge = -((r * 16) << 3);
        mbToBottomEdge = ((mbRows - 1 - r) * 16) << 3;
        if (updateMbSegmentationMap != 0) _writeMbFeatures(w, miSegmentId[m]);
        if (mbNoCoeffSkip != 0) w.encodeBool(miMbSkipCoeff[m], probSkipFalse);
        if (rf == _intraFrame) {
          w.encodeBool(0, probIntraCoded);
          w.treedWrite(_ymodeTree, fc.ymodeProb, 0, _ymodeEncodings[mode * 2],
              _ymodeEncodings[mode * 2 + 1]);
          if (mode == _bPred) {
            for (var j = 0; j < 16; j++) {
              final bm = miBmi[m * 16 + j];
              w.treedWrite(_bmodeTree, fc.bmodeProb, 0, _bmodeEncodings[bm * 2],
                  _bmodeEncodings[bm * 2 + 1]);
            }
          }
          final uv = miUvMode[m];
          w.treedWrite(_uvModeTree, fc.uvModeProb, 0, _uvModeEncodings[uv * 2],
              _uvModeEncodings[uv * 2 + 1]);
        } else {
          w.encodeBool(1, probIntraCoded);
          if (rf == _lastFrame) {
            w.encodeBool(0, probLastCoded);
          } else {
            w.encodeBool(1, probLastCoded);
            w.encodeBool(rf == _goldenFrame ? 0 : 1, probGfCoded);
          }
          final saved = miIdx;
          miIdx = m;
          final best = findNearMvsBest(s, rf);
          miIdx = saved;
          final bestRow = best >> 16, bestCol = (best & 0xffff).toSigned(16);
          final p = s.mvRefP, cnt = s.mdcounts;
          for (var i = 0; i < 4; i++) {
            p[i] = _modeContexts[cnt[i] * 4 + i];
          }
          final e = (mode - _nearestMv) * 2;
          w.treedWrite(
              _mvRefTree, p, 0, _mvRefEncodings[e], _mvRefEncodings[e + 1]);
          if (mode == _newMv) {
            _writeMv(w, miMvRow[m], miMvCol[m], bestRow, bestCol);
          }
        }
      }
    }
  }

  // ---- frame ---------------------------------------------------------------

  static void _putDeltaQ(Vp8BoolEncoder w, int deltaQ) {
    if (deltaQ != 0) {
      w.writeBit(1);
      w.encodeValue(deltaQ.abs(), 4);
      w.writeBit(deltaQ < 0 ? 1 : 0);
    } else {
      w.writeBit(0);
    }
  }

  /// vp8_pack_bitstream.
  Uint8List packBitstream() {
    final w = bc0;
    final out = BytesBuilder(copy: false);
    final header = Uint8List(frameType == _keyFrame ? 10 : 3);
    if (frameType == _keyFrame) {
      header[3] = 0x9D;
      header[4] = 0x01;
      header[5] = 0x2a;
      var v = (horizScale << 14) | width;
      header[6] = v & 0xff;
      header[7] = v >> 8;
      v = (vertScale << 14) | height;
      header[8] = v & 0xff;
      header[9] = v >> 8;
    }
    w.start();
    if (frameType == _keyFrame) {
      w.writeBit(0);
      w.writeBit(clampType);
    }
    w.writeBit(segmentationEnabled);
    if (segmentationEnabled != 0) {
      w.writeBit(updateMbSegmentationMap);
      w.writeBit(updateMbSegmentationData);
      if (updateMbSegmentationData != 0) {
        w.writeBit(mbSegmentAbsDelta);
        for (var i = 0; i < 2; ++i) {
          for (var j = 0; j < 4; ++j) {
            var data = i == 0 ? segmentFeatureDataMbd[j] : segmentLfDataMbd[j];
            if (data != 0) {
              w.writeBit(1);
              if (data < 0) {
                data = -data;
                w.encodeValue(data, i == 0 ? 7 : 6);
                w.writeBit(1);
              } else {
                w.encodeValue(data, i == 0 ? 7 : 6);
                w.writeBit(0);
              }
            } else {
              w.writeBit(0);
            }
          }
        }
      }
      if (updateMbSegmentationMap != 0) {
        for (var i = 0; i < 3; ++i) {
          final data = mbSegmentTreeProbs[i];
          if (data != 255) {
            w.writeBit(1);
            w.encodeValue(data, 8);
          } else {
            w.writeBit(0);
          }
        }
      }
    }
    w.writeBit(filterType);
    w.encodeValue(filterLevel, 6);
    w.encodeValue(sharpnessLevel, 3);
    w.writeBit(modeRefLfDeltaEnabled);
    if (modeRefLfDeltaEnabled != 0) {
      final sendUpdate =
          modeRefLfDeltaUpdate != 0 || oxcf.errorResilientMode != 0;
      w.writeBit(sendUpdate ? 1 : 0);
      if (sendUpdate) {
        for (final (deltas, last) in [
          (refLfDeltas, lastRefLfDeltas),
          (modeLfDeltas, lastModeLfDeltas),
        ]) {
          for (var i = 0; i < 4; ++i) {
            var data = deltas[i];
            if (deltas[i] != last[i] || oxcf.errorResilientMode != 0) {
              last[i] = deltas[i];
              w.writeBit(1);
              if (data > 0) {
                w.encodeValue(data & 0x3F, 6);
                w.writeBit(0);
              } else {
                data = -data;
                w.encodeValue(data & 0x3F, 6);
                w.writeBit(1);
              }
            } else {
              w.writeBit(0);
            }
          }
        }
      }
    }
    w.encodeValue(multiTokenPartition, 2);
    w.encodeValue(baseQindex, 7);
    _putDeltaQ(w, y1dcDeltaQ);
    _putDeltaQ(w, y2dcDeltaQ);
    _putDeltaQ(w, y2acDeltaQ);
    _putDeltaQ(w, uvdcDeltaQ);
    _putDeltaQ(w, uvacDeltaQ);
    if (frameType != _keyFrame) {
      w.writeBit(refreshGoldenFrame);
      w.writeBit(refreshAltRefFrame);
      if (refreshGoldenFrame == 0) w.encodeValue(copyBufferToGf, 2);
      if (refreshAltRefFrame == 0) w.encodeValue(copyBufferToArf, 2);
      w.writeBit(refFrameSignBias[_goldenFrame]);
      w.writeBit(refFrameSignBias[_altrefFrame]);
    }
    if ((oxcf.errorResilientMode & 2) != 0) {
      refreshEntropyProbs = frameType == _keyFrame ? 1 : 0;
    }
    w.writeBit(refreshEntropyProbs);
    if (frameType != _keyFrame) w.writeBit(refreshLastFrame);
    if (refreshEntropyProbs == 0) lfc.copyFrom(fc);
    _updateCoefProbs(w);
    w.writeBit(mbNoCoeffSkip);
    if (frameType == _keyFrame) {
      _writeKfmodes(w);
    } else {
      _packInterModeMvs(w);
    }
    w.stop();

    final firstPartition = w.pos;
    final v = (firstPartition << 5) | (1 << 4) | (version << 1) | frameType;
    header[0] = v & 0xff;
    header[1] = (v >> 8) & 0xff;
    header[2] = (v >> 16) & 0xff;
    out.add(header);
    out.add(Uint8List.sublistView(w.buffer, 0, w.pos));

    final numPart = 1 << multiTokenPartition;
    final parts = <Uint8List>[];
    for (var i = 0; i < numPart; ++i) {
      final pw = bcPart[i];
      pw.start();
      for (var r = i; r < mbRows; r += numPart) {
        pw.packTokens(this, tplistStart[r], tplistStop[r], fc.coefProbs);
      }
      pw.stop();
      parts.add(Uint8List.sublistView(pw.buffer, 0, pw.pos));
    }
    if (numPart > 1) {
      final sizes = Uint8List(3 * (numPart - 1));
      for (var i = 0; i < numPart - 1; ++i) {
        final sz = parts[i].length;
        sizes[i * 3] = sz & 0xff;
        sizes[i * 3 + 1] = (sz >> 8) & 0xff;
        sizes[i * 3 + 2] = (sz >> 16) & 0xff;
      }
      out.add(sizes);
    }
    for (final p in parts) {
      out.add(p);
    }
    return out.takeBytes();
  }
}
