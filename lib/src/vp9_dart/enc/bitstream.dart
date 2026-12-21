part of '../encoder.dart';

/// `struct vp9_token` tables built by vp9_tokens_from_tree: `[2 * s]` is the
/// value and `[2 * s + 1]` the length of symbol s.
Int32List _tokensFromTree(Int8List tree, int n) {
  final out = Int32List(2 * n);
  void tree2tok(int i, int v, int l) {
    v += v;
    ++l;
    do {
      final j = tree[i++];
      if (j <= 0) {
        out[2 * -j] = v;
        out[2 * -j + 1] = l;
      } else {
        tree2tok(j, v, l);
      }
    } while ((++v & 1) != 0);
  }

  tree2tok(0, 0, 0);
  return out;
}

final Int32List _intraModeEnc = _tokensFromTree(intraModeTree, 10);
final Int32List _interModeEnc = _tokensFromTree(interModeTree, 4);
final Int32List _partitionEnc = _tokensFromTree(partitionTree, 4);
final Int32List _switchableInterpEnc = _tokensFromTree(switchableInterpTree, 3);
final Int32List _mvJointEnc = _tokensFromTree(mvJointTree, 4);
final Int32List _mvClassEnc = _tokensFromTree(mvClassTree, 11);
final Int32List _mvFpEnc = _tokensFromTree(mvFpTree, 4);

/// vp9_coef_encodings (value, len).
const List<int> _coefEncodings = [
  2, 2, 6, 3, 28, 5, 58, 6, 59, 6, 60, 6, //
  61, 6, 124, 7, 125, 7, 126, 7, 127, 7, 0, 1,
];

/// vp9_extra_bits probabilities by token (CAT1..CAT6).
final List<Uint8List> _catProbs = [
  cat1Prob, cat2Prob, cat3Prob, cat4Prob, cat5Prob, cat6Prob, //
];

/// get_prob / get_binary_prob (vpx_dsp/prob.h).
int _getBinaryProb(int n0, int n1) {
  final den = n0 + n1;
  if (den == 0) return 128;
  final p = (n0 * 256 + (den >> 1)) ~/ den;
  return p > 255 ? 255 : (p < 1 ? 1 : p);
}

/// cost_branch256.
int _costBranch256(int c0, int c1, int p) =>
    c0 * _costZero(p) + c1 * _costOne(p);

/// vp9_tree_probs_from_distribution: branch counts `[2 * node + b]`.
void _treeProbsFromDistribution(
    Int8List tree, Int64List branchCt, List<int> counts, int cOff) {
  int convert(int i) {
    final l = tree[i] <= 0 ? counts[cOff - tree[i]] : convert(tree[i]);
    final r =
        tree[i + 1] <= 0 ? counts[cOff - tree[i + 1]] : convert(tree[i + 1]);
    branchCt[(i >> 1) * 2] = l;
    branchCt[(i >> 1) * 2 + 1] = r;
    return l + r;
  }

  convert(0);
}

const List<int> _updateBits = [
  5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 6, 6, 6, //
  6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 8, 8, 8, 8, 8, 8,
  8, 8, 8, 8, 8, 8, 8, 8, 8, 8, 8, 8, 8, 8, 8, 8, 8, 8, 8,
  8, 8, 8, 8, 8, 8, 8, 10, 10, 10, 10, 10, 10, 10, 10, 10, 10, 10, 10,
  10, 10, 10, 10, 10, 10, 10, 10, 10, 10, 10, 10, 10, 10, 10, 10, 10, 10, 10,
  10, 10, 10, 10, 10, 10, 10, 10, 10, 10, 10, 10, 10, 10, 10, 10, 10, 10, 10,
  10, 10, 10, 10, 10, 10, 10, 10, 10, 10, 10, 10, 10, 10, 10, 11, 11, 11, 11,
  11, 11, 11, 11, 11, 11, 11, 11, 11, 11, 11, 11, 11, 11, 11, 11, 11, 11, 11,
  11, 11, 11, 11, 11, 11, 11, 11, 11, 11, 11, 11, 11, 11, 11, 11, 11, 11, 11,
  11, 11, 11, 11, 11, 11, 11, 11, 11, 11, 11, 11, 11, 11, 11, 11, 11, 11, 11,
  11, 11, 11, 11, 11, 11, 11, 11, 11, 11, 11, 11, 11, 11, 11, 11, 11, 11, 11,
  11, 11, 11, 11, 11, 11, 11, 11, 11, 11, 11, 11, 11, 11, 11, 11, 11, 11, 11,
  11, 11, 11, 11, 11, 11, 11, 11, 11, 11, 11, 11, 11, 11, 11, 11, 11, 11, 11,
  11, 11, 11, 11, 11, 11, 11, 0,
];

const List<int> _mapTable = [
  20, 21, 22, 23, 24, 25, 0, 26, 27, 28, 29, 30, 31, 32, 33, //
  34, 35, 36, 37, 1, 38, 39, 40, 41, 42, 43, 44, 45, 46, 47,
  48, 49, 2, 50, 51, 52, 53, 54, 55, 56, 57, 58, 59, 60, 61,
  3, 62, 63, 64, 65, 66, 67, 68, 69, 70, 71, 72, 73, 4, 74,
  75, 76, 77, 78, 79, 80, 81, 82, 83, 84, 85, 5, 86, 87, 88,
  89, 90, 91, 92, 93, 94, 95, 96, 97, 6, 98, 99, 100, 101, 102,
  103, 104, 105, 106, 107, 108, 109, 7, 110, 111, 112, 113, 114, 115, 116,
  117, 118, 119, 120, 121, 8, 122, 123, 124, 125, 126, 127, 128, 129, 130,
  131, 132, 133, 9, 134, 135, 136, 137, 138, 139, 140, 141, 142, 143, 144,
  145, 10, 146, 147, 148, 149, 150, 151, 152, 153, 154, 155, 156, 157, 11,
  158, 159, 160, 161, 162, 163, 164, 165, 166, 167, 168, 169, 12, 170, 171,
  172, 173, 174, 175, 176, 177, 178, 179, 180, 181, 13, 182, 183, 184, 185,
  186, 187, 188, 189, 190, 191, 192, 193, 14, 194, 195, 196, 197, 198, 199,
  200, 201, 202, 203, 204, 205, 15, 206, 207, 208, 209, 210, 211, 212, 213,
  214, 215, 216, 217, 16, 218, 219, 220, 221, 222, 223, 224, 225, 226, 227,
  228, 229, 17, 230, 231, 232, 233, 234, 235, 236, 237, 238, 239, 240, 241,
  18, 242, 243, 244, 245, 246, 247, 248, 249, 250, 251, 252, 253, 19,
];

int _recenterNonneg(int v, int m) {
  if (v > (m << 1)) return v;
  if (v >= m) return (v - m) << 1;
  return ((m - v) << 1) - 1;
}

/// remap_prob.
int _remapProb(int v, int m) {
  v--;
  m--;
  int i;
  if ((m << 1) <= 255) {
    i = _recenterNonneg(v, m) - 1;
  } else {
    i = _recenterNonneg(255 - 1 - v, 255 - 1 - m) - 1;
  }
  return _mapTable[i];
}

int _probDiffUpdateCost(int newp, int oldp) =>
    _updateBits[_remapProb(newp, oldp)] << _probCostShift;

const int _diffUpdateProb = 252;
const int _mvUpdateProb = 252;
const int _minDelpBits = 5;

/// Writing of the bitstream: vp9/encoder/vp9_bitstream.c, vp9_subexp.c,
/// vp9_segmentation.c (map coding) and vp9_encodemv.c (MV coding).
extension _Bitstream on _Enc {
  // -------------------------------------------------------------------------
  // vp9_subexp.c.

  void _encodeUniform(Vp9BoolWriter w, int v) {
    const l = 8;
    const m = (1 << l) - 191;
    if (v < m) {
      w.writeLiteral(v, l - 1);
    } else {
      w.writeLiteral(m + ((v - m) >> 1), l - 1);
      w.writeLiteral((v - m) & 1, 1);
    }
  }

  bool _writeBitGte(Vp9BoolWriter w, int word, int test) {
    w.writeLiteral(word >= test ? 1 : 0, 1);
    return word >= test;
  }

  void _encodeTermSubexp(Vp9BoolWriter w, int word) {
    if (!_writeBitGte(w, word, 16)) {
      w.writeLiteral(word, 4);
    } else if (!_writeBitGte(w, word, 32)) {
      w.writeLiteral(word - 16, 4);
    } else if (!_writeBitGte(w, word, 64)) {
      w.writeLiteral(word - 32, 5);
    } else {
      _encodeUniform(w, word - 64);
    }
  }

  /// vp9_write_prob_diff_update.
  void _writeProbDiffUpdate(Vp9BoolWriter w, int newp, int oldp) {
    _encodeTermSubexp(w, _remapProb(newp, oldp));
  }

  /// vp9_prob_diff_update_savings_search: returns savings; best in
  /// [_bestNewp].
  int _probDiffUpdateSavingsSearch(
      int c0, int c1, int oldp, int bestp, int upd) {
    final oldB = _costBranch256(c0, c1, oldp);
    var bestsavings = 0;
    var bestnewp = oldp;
    final step = bestp > oldp ? -1 : 1;
    final updCost = _costOne(upd) - _costZero(upd);
    if (oldB > updCost + (_minDelpBits << _probCostShift)) {
      for (var newp = bestp; newp != oldp; newp = (newp + step) & 0xff) {
        final newB = _costBranch256(c0, c1, newp);
        final updateB = _probDiffUpdateCost(newp, oldp) + updCost;
        final savings = oldB - newB - updateB;
        if (savings > bestsavings) {
          bestsavings = savings;
          bestnewp = newp;
        }
      }
    }
    _bestNewp = bestnewp;
    return bestsavings;
  }

  /// vp9_prob_diff_update_savings_search_model ([ct] holds the 11 node
  /// branch counts at [ctOff]).
  int _probDiffUpdateSavingsSearchModel(
      Int64List ct, int ctOff, int oldp, int bestp, int upd, int stepsize) {
    final stepSign = bestp > oldp ? -1 : 1;
    final step = stepsize * stepSign;
    final updCost = _costOne(upd) - _costZero(upd);
    final oldList = (oldp - 1) * 8;
    var oldB = _costBranch256(ct[ctOff + 4], ct[ctOff + 5], oldp);
    for (var i = 3; i < 11; ++i) {
      oldB += _costBranch256(ct[ctOff + 2 * i], ct[ctOff + 2 * i + 1],
          pareto8Full[oldList + i - 3]);
    }
    var bestsavings = 0;
    var bestnewp = oldp;
    if (oldB > updCost + (_minDelpBits << _probCostShift)) {
      for (var newp = bestp; (newp - oldp) * stepSign < 0; newp += step) {
        if (newp < 1 || newp > 255) continue;
        final nl = (newp - 1) * 8;
        var newB = _costBranch256(ct[ctOff + 4], ct[ctOff + 5], newp);
        for (var i = 3; i < 11; ++i) {
          newB += _costBranch256(ct[ctOff + 2 * i], ct[ctOff + 2 * i + 1],
              pareto8Full[nl + i - 3]);
        }
        final updateB = _probDiffUpdateCost(newp, oldp) + updCost;
        final savings = oldB - newB - updateB;
        if (savings > bestsavings) {
          bestsavings = savings;
          bestnewp = newp;
        }
      }
    }
    _bestNewp = bestnewp;
    return bestsavings;
  }

  /// vp9_cond_prob_diff_update on `probs[off]`.
  void _condProbDiffUpdate(
      Vp9BoolWriter w, Uint8List probs, int off, int c0, int c1) {
    const upd = _diffUpdateProb;
    final newp = _getBinaryProb(c0, c1);
    final savings = _probDiffUpdateSavingsSearch(c0, c1, probs[off], newp, upd);
    if (savings > 0) {
      w.write(1, upd);
      _writeProbDiffUpdate(w, _bestNewp, probs[off]);
      probs[off] = _bestNewp;
    } else {
      w.write(0, upd);
    }
  }

  /// prob_diff_update.
  void _probDiffUpdate(Int8List tree, Uint8List probs, int off,
      List<int> counts, int cOff, int n, Vp9BoolWriter w) {
    final branchCt = Int64List(64);
    _treeProbsFromDistribution(tree, branchCt, counts, cOff);
    for (var i = 0; i < n - 1; ++i) {
      _condProbDiffUpdate(
          w, probs, off + i, branchCt[2 * i], branchCt[2 * i + 1]);
    }
  }

  // -------------------------------------------------------------------------
  // MV coding (vp9_encodemv.c).

  /// update_mv.
  void _updateMv(Vp9BoolWriter w, int c0, int c1, Uint8List probs, int off) {
    final newP = _getBinaryProb(c0, c1) | 1;
    final update =
        _costBranch256(c0, c1, probs[off]) + _costZero(_mvUpdateProb) >
            _costBranch256(c0, c1, newP) +
                _costOne(_mvUpdateProb) +
                (7 << _probCostShift);
    w.write(update ? 1 : 0, _mvUpdateProb);
    if (update) {
      probs[off] = newP;
      w.writeLiteral(newP >> 1, 7);
    }
  }

  /// write_mv_update.
  void _writeMvUpdate(Int8List tree, Uint8List probs, int off, List<int> counts,
      int cOff, int n, Vp9BoolWriter w) {
    final branchCt = Int64List(64);
    _treeProbsFromDistribution(tree, branchCt, counts, cOff);
    for (var i = 0; i < n - 1; ++i) {
      _updateMv(w, branchCt[2 * i], branchCt[2 * i + 1], probs, off + i);
    }
  }

  /// vp9_write_nmv_probs.
  void _writeNmvProbs(bool usehp, Vp9BoolWriter w) {
    final fc = cm.fc;
    final c = cm.counts;
    _writeMvUpdate(mvJointTree, fc, fcMvJoints, c.mvJoints, 0, 4, w);
    for (var i = 0; i < 2; ++i) {
      final b = fcMvComps + i * mvCompSize;
      final cb = i * FrameCounts.mvcCountSize;
      final mc = c.mvComps;
      _updateMv(w, mc[cb + FrameCounts.cSign], mc[cb + FrameCounts.cSign + 1],
          fc, b + mvcSign);
      _writeMvUpdate(mvClassTree, fc, b + mvcClasses, mc,
          cb + FrameCounts.cClasses, 11, w);
      _writeMvUpdate(
          mvClass0Tree, fc, b + mvcClass0, mc, cb + FrameCounts.cClass0, 2, w);
      for (var j = 0; j < 10; ++j) {
        _updateMv(w, mc[cb + FrameCounts.cBits + 2 * j],
            mc[cb + FrameCounts.cBits + 2 * j + 1], fc, b + mvcBits + j);
      }
    }
    for (var i = 0; i < 2; ++i) {
      final b = fcMvComps + i * mvCompSize;
      final cb = i * FrameCounts.mvcCountSize;
      for (var j = 0; j < 2; ++j) {
        _writeMvUpdate(mvFpTree, fc, b + mvcClass0Fp + j * 3, c.mvComps,
            cb + FrameCounts.cClass0Fp + j * 4, 4, w);
      }
      _writeMvUpdate(
          mvFpTree, fc, b + mvcFp, c.mvComps, cb + FrameCounts.cFp, 4, w);
    }
    if (usehp) {
      for (var i = 0; i < 2; ++i) {
        final b = fcMvComps + i * mvCompSize;
        final cb = i * FrameCounts.mvcCountSize;
        final mc = c.mvComps;
        _updateMv(w, mc[cb + FrameCounts.cClass0Hp],
            mc[cb + FrameCounts.cClass0Hp + 1], fc, b + mvcClass0Hp);
        _updateMv(w, mc[cb + FrameCounts.cHp], mc[cb + FrameCounts.cHp + 1], fc,
            b + mvcHp);
      }
    }
  }

  /// encode_mv_component.
  void _encodeMvComponent(Vp9BoolWriter w, int comp, int b, bool usehp) {
    final fc = cm.fc;
    final sign = comp < 0 ? 1 : 0;
    final mag = sign != 0 ? -comp : comp;
    final mvClass = _mvClass(mag - 1);
    final offset = _mvOffset;
    final d = offset >> 3;
    final fr = (offset >> 1) & 3;
    final hp = offset & 1;
    w.write(sign, fc[b + mvcSign]);
    w.writeTree(mvClassTree, fc, b + mvcClasses, _mvClassEnc[2 * mvClass],
        _mvClassEnc[2 * mvClass + 1]);
    if (mvClass == 0) {
      w.write(d, fc[b + mvcClass0]);
    } else {
      final n = mvClass;
      for (var i = 0; i < n; ++i) {
        w.write((d >> i) & 1, fc[b + mvcBits + i]);
      }
    }
    w.writeTree(
        mvFpTree,
        fc,
        mvClass == 0 ? b + mvcClass0Fp + d * 3 : b + mvcFp,
        _mvFpEnc[2 * fr],
        _mvFpEnc[2 * fr + 1]);
    if (usehp) {
      w.write(hp, fc[mvClass == 0 ? b + mvcClass0Hp : b + mvcHp]);
    }
  }

  /// vp9_encode_mv.
  void _encodeMv(Vp9BoolWriter w, int mvRow, int mvCol, int refRow, int refCol,
      bool usehp) {
    final dRow = mvRow - refRow, dCol = mvCol - refCol;
    final j = _mvJoint(dRow, dCol);
    usehp = usehp && _iabs(refRow) < 64 && _iabs(refCol) < 64;
    w.writeTree(mvJointTree, cm.fc, fcMvJoints, _mvJointEnc[2 * j],
        _mvJointEnc[2 * j + 1]);
    if (j == 2 || j == 3) {
      _encodeMvComponent(w, dRow, fcMvComps, usehp);
    }
    if (j == 1 || j == 3) {
      _encodeMvComponent(w, dCol, fcMvComps + mvCompSize, usehp);
    }
  }

  // -------------------------------------------------------------------------
  // Modes and tokens.

  void _writeIntraMode(Vp9BoolWriter w, int mode, Uint8List probs, int off) {
    w.writeTree(intraModeTree, probs, off, _intraModeEnc[2 * mode],
        _intraModeEnc[2 * mode + 1]);
  }

  /// write_selected_tx_size.
  void _writeSelectedTxSize(Vp9BoolWriter w) {
    final mi = x.mi;
    final txSize = mi.txSize;
    final maxTxSize = maxTxsizeLookup[mi.sbType];
    final ctx = _txSizeContext(x);
    final fc = cm.fc;
    int p;
    if (maxTxSize == tx8x8) {
      p = fcTxP8x8 + ctx;
    } else if (maxTxSize == tx16x16) {
      p = fcTxP16x16 + ctx * 2;
    } else {
      p = fcTxP32x32 + ctx * 3;
    }
    w.write(txSize != tx4x4 ? 1 : 0, fc[p]);
    if (txSize != tx4x4 && maxTxSize >= tx16x16) {
      w.write(txSize != tx8x8 ? 1 : 0, fc[p + 1]);
      if (txSize != tx8x8 && maxTxSize >= tx32x32) {
        w.write(txSize != tx16x16 ? 1 : 0, fc[p + 2]);
      }
    }
  }

  /// write_skip.
  int _writeSkip(Vp9BoolWriter w, int segmentId, ModeInfo mi) {
    if (cm.seg.active(segmentId, segLvlSkip)) return 1;
    w.write(mi.skip, cm.fc[fcSkipProbs + _skipContext(x)]);
    return mi.skip;
  }

  /// write_segment_id.
  void _writeSegmentId(Vp9BoolWriter w, int segmentId) {
    final seg = cm.seg;
    if (seg.enabled && seg.updateMap) {
      w.writeTree(segmentTree, seg.treeProbs, 0, segmentId, 3);
    }
  }

  /// pack_inter_mode_mvs.
  void _packInterModeMvs(Vp9BoolWriter w, _MbmiExt mbmiExt) {
    final fc = cm.fc;
    final seg = cm.seg;
    final mi = x.mi;
    final mode = mi.mode;
    final segmentId = mi.segmentId;
    final bsize = mi.sbType;
    final isInter = mi.isInter;
    if (seg.updateMap) {
      if (seg.temporalUpdate) {
        final predFlag = mi.segIdPredicted;
        final ctx =
            (x.aboveMi?.segIdPredicted ?? 0) + (x.leftMi?.segIdPredicted ?? 0);
        w.write(predFlag, seg.predProbs[ctx]);
        if (predFlag == 0) _writeSegmentId(w, segmentId);
      } else {
        _writeSegmentId(w, segmentId);
      }
    }
    final skip = _writeSkip(w, segmentId, mi);
    if (!seg.active(segmentId, segLvlRefFrame)) {
      w.write(isInter ? 1 : 0, fc[fcIntraInterProb + _intraInterContext(x)]);
    }
    if (bsize >= block8x8 &&
        cm.txMode == txModeSelect &&
        !(isInter && skip != 0)) {
      _writeSelectedTxSize(w);
    }
    if (!isInter) {
      if (bsize >= block8x8) {
        _writeIntraMode(w, mode, fc, fcYModeProb + sizeGroupLookup[bsize] * 9);
      } else {
        final n4w = num4x4BlocksWideLookup[bsize];
        final n4h = num4x4BlocksHighLookup[bsize];
        for (var idy = 0; idy < 2; idy += n4h) {
          for (var idx = 0; idx < 2; idx += n4w) {
            _writeIntraMode(w, mi.bmiMode[idy * 2 + idx], fc, fcYModeProb);
          }
        }
      }
      _writeIntraMode(w, mi.uvMode, fc, fcUvModeProb + mode * 9);
    } else {
      final modeCtx = mbmiExt.modeContext[mi.ref0];
      final interProbs = fcInterModeProbs + modeCtx * 3;
      // write_ref_frames.
      if (!seg.active(segmentId, segLvlRefFrame)) {
        if (cm.referenceMode == referenceModeSelect) {
          throw UnsupportedError('reference mode select');
        }
        final bit0 = mi.ref0 != lastFrame ? 1 : 0;
        w.write(bit0, fc[fcSingleRefProb + _singleRefP1Context(x) * 2]);
        if (bit0 != 0) {
          w.write(mi.ref0 != goldenFrame ? 1 : 0,
              fc[fcSingleRefProb + _singleRefP2Context(x) * 2 + 1]);
        }
      }
      if (!seg.active(segmentId, segLvlSkip)) {
        if (bsize >= block8x8) {
          final s = _interOffset(mode);
          w.writeTree(interModeTree, fc, interProbs, _interModeEnc[2 * s],
              _interModeEnc[2 * s + 1]);
        }
      }
      if (cm.interpFilter == switchable) {
        final ctx = _switchableInterpContext(x);
        final f = mi.interpFilter;
        w.writeTree(switchableInterpTree, fc, fcSwitchableInterpProb + ctx * 2,
            _switchableInterpEnc[2 * f], _switchableInterpEnc[2 * f + 1]);
      }
      if (bsize < block8x8) {
        throw UnsupportedError('sub8x8 inter blocks');
      } else if (mode == newMv) {
        final r = mi.ref0 * 4;
        _encodeMv(w, mi.mv[0], mi.mv[1], mbmiExt.refMvs[r],
            mbmiExt.refMvs[r + 1], cm.allowHighPrecisionMv);
      }
    }
  }

  /// write_mb_modes_kf.
  void _writeMbModesKf(Vp9BoolWriter w) {
    final seg = cm.seg;
    final mi = x.mi;
    final bsize = mi.sbType;
    if (seg.updateMap) _writeSegmentId(w, mi.segmentId);
    _writeSkip(w, mi.segmentId, mi);
    if (bsize >= block8x8 && cm.txMode == txModeSelect) {
      _writeSelectedTxSize(w);
    }
    if (bsize >= block8x8) {
      final a = _aboveBlockMode(mi, x.aboveMi, 0);
      final l = _leftBlockMode(mi, x.leftMi, 0);
      _writeIntraMode(w, mi.mode, kfYModeProb, (a * 10 + l) * 9);
    } else {
      final n4w = num4x4BlocksWideLookup[bsize];
      final n4h = num4x4BlocksHighLookup[bsize];
      for (var idy = 0; idy < 2; idy += n4h) {
        for (var idx = 0; idx < 2; idx += n4w) {
          final block = idy * 2 + idx;
          final a = _aboveBlockMode(mi, x.aboveMi, block);
          final l = _leftBlockMode(mi, x.leftMi, block);
          _writeIntraMode(w, mi.bmiMode[block], kfYModeProb, (a * 10 + l) * 9);
        }
      }
    }
    _writeIntraMode(w, mi.uvMode, kfUvModeProb, mi.mode * 9);
  }

  /// pack_mb_tokens: writes tokens from [_tokPos] up to and including the
  /// next EOSB.
  void _packMbTokens(Vp9BoolWriter w) {
    final fc = cm.fc;
    final t = tokens;
    var p = _tokPos;
    while (p < t.length && t.token(p) != _eosbToken) {
      final ctx = t.ctx(p);
      if (t.token(p) == _eobToken) {
        w.write(0, fc[ctx]);
        p++;
        continue;
      }
      w.write(1, fc[ctx]);
      var zeroDone = false;
      while (t.token(p) == _zeroToken) {
        w.write(0, fc[t.ctx(p) + 1]);
        ++p;
        if (p == t.length || t.token(p) == _eosbToken) {
          zeroDone = true;
          break;
        }
      }
      if (zeroDone) break;
      final tok = t.token(p);
      final c = t.ctx(p);
      w.write(1, fc[c + 1]);
      if (tok == _oneToken) {
        w.write(0, fc[c + 2]);
        w.writeBit(t.extra(p) & 1);
      } else {
        final e = t.extra(p);
        w.write(1, fc[c + 2]);
        w.writeTree(coefConTree, pareto8Full, (fc[c + 2] - 1) * 8,
            _coefEncodings[2 * tok], _coefEncodings[2 * tok + 1] - 3);
        if (tok >= 5) {
          final pb = _catProbs[tok - 5];
          var v = e >> 1;
          var n = pb.length;
          var k = 0;
          do {
            final bb = (v >> --n) & 1;
            w.write(bb, pb[k++]);
          } while (n != 0);
        }
        w.writeBit(e & 1);
      }
      p++;
    }
    if (p < t.length && t.token(p) == _eosbToken) p++;
    _tokPos = p;
  }

  /// write_modes_b.
  void _writeModesB(Vp9BoolWriter w, int miRow, int miCol) {
    final mbmiExt = mbmiExtBase[miRow * cm.miCols + miCol];
    x.miIdx = miBase + miRow * miStride + miCol;
    x.mi = miGrid[x.miIdx]!;
    final m = x.mi;
    _setMiRowCol(miRow, num8x8BlocksHighLookup[m.sbType], miCol,
        num8x8BlocksWideLookup[m.sbType]);
    if (cm.frameIsIntraOnly) {
      _writeMbModesKf(w);
    } else {
      _packInterModeMvs(w, mbmiExt);
    }
    _packMbTokens(w);
  }

  /// write_partition.
  void _writePartition(
      Vp9BoolWriter w, int hbs, int miRow, int miCol, int p, int bsize) {
    final ctx = _partitionPlaneContext(miRow, miCol, bsize);
    final probs = cm.frameIsIntraOnly ? kfPartitionProbs : cm.fc;
    final off = cm.frameIsIntraOnly ? ctx * 3 : fcPartitionProb + ctx * 3;
    final hasRows = (miRow + hbs) < cm.miRows;
    final hasCols = (miCol + hbs) < cm.miCols;
    if (hasRows && hasCols) {
      w.writeTree(partitionTree, probs, off, _partitionEnc[2 * p],
          _partitionEnc[2 * p + 1]);
    } else if (!hasRows && hasCols) {
      w.write(p == partitionSplit ? 1 : 0, probs[off + 1]);
    } else if (hasRows && !hasCols) {
      w.write(p == partitionSplit ? 1 : 0, probs[off + 2]);
    }
  }

  /// write_modes_sb.
  void _writeModesSb(Vp9BoolWriter w, int miRow, int miCol, int bsize) {
    final bsl = bWidthLog2Lookup[bsize];
    final bs = (1 << bsl) ~/ 4;
    if (miRow >= cm.miRows || miCol >= cm.miCols) return;
    final m = miGrid[miBase + miRow * miStride + miCol]!;
    final partition = partitionLookup[bsl * blockSizes + m.sbType];
    _writePartition(w, bs, miRow, miCol, partition, bsize);
    final subsize = _subsize(bsize, partition);
    if (subsize < block8x8) {
      _writeModesB(w, miRow, miCol);
    } else {
      switch (partition) {
        case partitionNone:
          _writeModesB(w, miRow, miCol);
        case partitionHorz:
          _writeModesB(w, miRow, miCol);
          if (miRow + bs < cm.miRows) _writeModesB(w, miRow + bs, miCol);
        case partitionVert:
          _writeModesB(w, miRow, miCol);
          if (miCol + bs < cm.miCols) _writeModesB(w, miRow, miCol + bs);
        default:
          _writeModesSb(w, miRow, miCol, subsize);
          _writeModesSb(w, miRow, miCol + bs, subsize);
          _writeModesSb(w, miRow + bs, miCol, subsize);
          _writeModesSb(w, miRow + bs, miCol + bs, subsize);
      }
    }
    if (bsize >= block8x8 &&
        (bsize == block8x8 || partition != partitionSplit)) {
      _updatePartitionContext(miRow, miCol, subsize, bsize);
    }
  }

  // -------------------------------------------------------------------------
  // Coefficient probability updates.

  /// update_coef_probs.
  void _updateCoefProbs(Vp9BoolWriter w) {
    final maxTxSize = txModeToBiggestTxSize[cm.txMode];
    for (var txSize = tx4x4; txSize <= maxTxSize; ++txSize) {
      if (txTotals[txSize] <= 20 ||
          (txSize >= tx16x16 && sf.txSizeSearchMethod == _useTx8x8)) {
        w.writeBit(0);
      } else {
        _updateCoefProbsCommon(w, txSize);
      }
    }
  }

  /// build_tree_distribution + update_coef_probs_common.
  void _updateCoefProbsCommon(Vp9BoolWriter bc, int txSize) {
    // [plane][ref][band][ctx] x 11 nodes x 2.
    final branch = Int64List(2 * 2 * 6 * 6 * 22);
    final newProbs = Uint8List(2 * 2 * 6 * 6 * 3);
    final counts = coefCountsFull;
    final eobBranch = cm.counts.eobBranch;
    for (var i = 0; i < 2; ++i) {
      for (var j = 0; j < 2; ++j) {
        for (var k = 0; k < 6; ++k) {
          for (var l = 0; l < (k == 0 ? 3 : 6); ++l) {
            final idx = ((i * 2 + j) * 6 + k) * 6 + l;
            final full = (txSize * 2 * 2 * 6 * 6 + idx);
            _treeProbsFromDistribution(
                _coefTree,
                Int64List.sublistView(branch, idx * 22, idx * 22 + 22),
                counts,
                full * 12);
            branch[idx * 22 + 1] = eobBranch[full] - branch[idx * 22];
            for (var m = 0; m < 3; ++m) {
              newProbs[idx * 3 + m] = _getBinaryProb(
                  branch[idx * 22 + 2 * m], branch[idx * 22 + 2 * m + 1]);
            }
          }
        }
      }
    }
    final fc = cm.fc;
    const upd = _diffUpdateProb;
    final stepsize = sf.coeffProbAppxStep;

    int search(int idx, int t, int oldp) {
      final newp = newProbs[idx * 3 + t];
      if (t == 2) {
        return _probDiffUpdateSavingsSearchModel(
            branch, idx * 22, oldp, newp, upd, stepsize);
      }
      return _probDiffUpdateSavingsSearch(branch[idx * 22 + 2 * t],
          branch[idx * 22 + 2 * t + 1], oldp, newp, upd);
    }

    if (sf.useFastCoefUpdates == _twoLoop) {
      var savings = 0;
      final update = [0, 0];
      for (var i = 0; i < 2; ++i) {
        for (var j = 0; j < 2; ++j) {
          for (var k = 0; k < 6; ++k) {
            for (var l = 0; l < (k == 0 ? 3 : 6); ++l) {
              final idx = ((i * 2 + j) * 6 + k) * 6 + l;
              final po = fcCoefProbs + (txSize * 2 * 2 * 6 * 6 + idx) * 3;
              for (var t = 0; t < 3; ++t) {
                final oldp = fc[po + t];
                final s = search(idx, t, oldp);
                var u = 0;
                if (s > 0 && _bestNewp != oldp) u = 1;
                if (u != 0) {
                  savings += s - _costZero(upd);
                } else {
                  savings -= _costZero(upd);
                }
                update[u]++;
              }
            }
          }
        }
      }
      if (update[1] == 0 || savings < 0) {
        bc.writeBit(0);
        return;
      }
      bc.writeBit(1);
      for (var i = 0; i < 2; ++i) {
        for (var j = 0; j < 2; ++j) {
          for (var k = 0; k < 6; ++k) {
            for (var l = 0; l < (k == 0 ? 3 : 6); ++l) {
              final idx = ((i * 2 + j) * 6 + k) * 6 + l;
              final po = fcCoefProbs + (txSize * 2 * 2 * 6 * 6 + idx) * 3;
              for (var t = 0; t < 3; ++t) {
                final oldp = fc[po + t];
                final s = search(idx, t, oldp);
                var u = 0;
                if (s > 0 && _bestNewp != oldp) u = 1;
                bc.write(u, upd);
                if (u != 0) {
                  _writeProbDiffUpdate(bc, _bestNewp, oldp);
                  fc[po + t] = _bestNewp;
                }
              }
            }
          }
        }
      }
      return;
    }
    var updates = 0;
    var noupdatesBeforeFirst = 0;
    for (var i = 0; i < 2; ++i) {
      for (var j = 0; j < 2; ++j) {
        for (var k = 0; k < 6; ++k) {
          for (var l = 0; l < (k == 0 ? 3 : 6); ++l) {
            final idx = ((i * 2 + j) * 6 + k) * 6 + l;
            final po = fcCoefProbs + (txSize * 2 * 2 * 6 * 6 + idx) * 3;
            for (var t = 0; t < 3; ++t) {
              final oldp = fc[po + t];
              final s = search(idx, t, oldp);
              var u = 0;
              if (s > 0 && _bestNewp != oldp) u = 1;
              updates += u;
              if (u == 0 && updates == 0) {
                noupdatesBeforeFirst++;
                continue;
              }
              if (u == 1 && updates == 1) {
                bc.writeBit(1);
                for (var v = 0; v < noupdatesBeforeFirst; ++v) {
                  bc.write(0, upd);
                }
              }
              bc.write(u, upd);
              if (u != 0) {
                _writeProbDiffUpdate(bc, _bestNewp, oldp);
                fc[po + t] = _bestNewp;
              }
            }
          }
        }
      }
    }
    if (updates == 0) bc.writeBit(0);
  }

  // -------------------------------------------------------------------------
  // Headers.

  /// encode_txfm_probs.
  void _encodeTxfmProbs(Vp9BoolWriter w) {
    final c = cm.counts;
    final fc = cm.fc;
    w.writeLiteral(_imin(cm.txMode, allow32x32), 2);
    if (cm.txMode >= allow32x32) w.writeBit(cm.txMode == txModeSelect ? 1 : 0);
    if (cm.txMode == txModeSelect) {
      for (var i = 0; i < 2; i++) {
        _condProbDiffUpdate(
            w, fc, fcTxP8x8 + i, c.tx8[i * 2], c.tx8[i * 2 + 1]);
      }
      for (var i = 0; i < 2; i++) {
        final t = c.tx16, o = i * 3;
        _condProbDiffUpdate(
            w, fc, fcTxP16x16 + i * 2, t[o], t[o + 1] + t[o + 2]);
        _condProbDiffUpdate(w, fc, fcTxP16x16 + i * 2 + 1, t[o + 1], t[o + 2]);
      }
      for (var i = 0; i < 2; i++) {
        final t = c.tx32, o = i * 4;
        _condProbDiffUpdate(
            w, fc, fcTxP32x32 + i * 3, t[o], t[o + 1] + t[o + 2] + t[o + 3]);
        _condProbDiffUpdate(
            w, fc, fcTxP32x32 + i * 3 + 1, t[o + 1], t[o + 2] + t[o + 3]);
        _condProbDiffUpdate(w, fc, fcTxP32x32 + i * 3 + 2, t[o + 2], t[o + 3]);
      }
    }
  }

  /// vp9_choose_segmap_coding_method.
  void _chooseSegmapCodingMethod() {
    final seg = cm.seg;
    var tPredCost = _intMax;
    final temporalPredictorCount = Int32List(3 * 2);
    final noPredSegcounts = Int32List(8);
    final tUnpredSegCounts = Int32List(8);
    final noPredTree = Uint8List(7), tPredTree = Uint8List(7);
    final tNopredProb = Uint8List(3);
    seg.treeProbs.fillRange(0, 7, 255);
    seg.predProbs.fillRange(0, 3, 255);

    void countSegs(int gridIdx, int bw, int bh, int miRow, int miCol) {
      if (miRow >= cm.miRows || miCol >= cm.miCols) return;
      x.miIdx = gridIdx;
      x.mi = miGrid[gridIdx]!;
      final segmentId = x.mi.segmentId;
      _setMiRowCol(miRow, bh, miCol, bw);
      noPredSegcounts[segmentId]++;
      if (cm.frameType != keyFrame) {
        final bsize = x.mi.sbType;
        final predSegmentId =
            _getSegmentId(cm.lastFrameSegMap, bsize, miRow, miCol);
        final predFlag = predSegmentId == segmentId ? 1 : 0;
        final predContext =
            (x.aboveMi?.segIdPredicted ?? 0) + (x.leftMi?.segIdPredicted ?? 0);
        x.mi.segIdPredicted = predFlag;
        temporalPredictorCount[predContext * 2 + predFlag]++;
        if (predFlag == 0) tUnpredSegCounts[segmentId]++;
      }
    }

    void countSegsSb(int gridIdx, int miRow, int miCol, int bsize) {
      final bs = num8x8BlocksWideLookup[bsize], hbs = bs ~/ 2;
      if (miRow >= cm.miRows || miCol >= cm.miCols) return;
      final m = miGrid[gridIdx]!;
      final bw = num8x8BlocksWideLookup[m.sbType];
      final bh = num8x8BlocksHighLookup[m.sbType];
      if (bw == bs && bh == bs) {
        countSegs(gridIdx, bs, bs, miRow, miCol);
      } else if (bw == bs && bh < bs) {
        countSegs(gridIdx, bs, hbs, miRow, miCol);
        countSegs(gridIdx + hbs * miStride, bs, hbs, miRow + hbs, miCol);
      } else if (bw < bs && bh == bs) {
        countSegs(gridIdx, hbs, bs, miRow, miCol);
        countSegs(gridIdx + hbs, hbs, bs, miRow, miCol + hbs);
      } else {
        final subsize = _subsize(bsize, partitionSplit);
        for (var n = 0; n < 4; n++) {
          final dc = hbs * (n & 1), dr = hbs * (n >> 1);
          countSegsSb(
              gridIdx + dr * miStride + dc, miRow + dr, miCol + dc, subsize);
        }
      }
    }

    for (var tc = 0; tc < (1 << cm.log2TileCols); tc++) {
      final t = tileData[tc];
      x.tile = t;
      for (var miRow = 0; miRow < cm.miRows; miRow += 8) {
        for (var miCol = t.miColStart; miCol < t.miColEnd; miCol += 8) {
          countSegsSb(
              miBase + miRow * miStride + miCol, miRow, miCol, block64x64);
        }
      }
    }

    _calcSegtreeProbs(noPredSegcounts, noPredTree);
    final noPredCost = _costSegmap(noPredSegcounts, noPredTree);
    if (!cm.frameIsIntraOnly) {
      _calcSegtreeProbs(tUnpredSegCounts, tPredTree);
      tPredCost = _costSegmap(tUnpredSegCounts, tPredTree);
      for (var i = 0; i < 3; i++) {
        final count0 = temporalPredictorCount[i * 2];
        final count1 = temporalPredictorCount[i * 2 + 1];
        tNopredProb[i] = _getBinaryProb(count0, count1);
        tPredCost += count0 * _costZero(tNopredProb[i]) +
            count1 * _costOne(tNopredProb[i]);
      }
    }
    if (tPredCost < noPredCost) {
      seg.temporalUpdate = true;
      seg.treeProbs.setAll(0, tPredTree);
      seg.predProbs.setAll(0, tNopredProb);
    } else {
      seg.temporalUpdate = false;
      seg.treeProbs.setAll(0, noPredTree);
    }
  }

  void _calcSegtreeProbs(Int32List s, Uint8List p) {
    final c01 = s[0] + s[1], c23 = s[2] + s[3];
    final c45 = s[4] + s[5], c67 = s[6] + s[7];
    p[0] = _getBinaryProb(c01 + c23, c45 + c67);
    p[1] = _getBinaryProb(c01, c23);
    p[2] = _getBinaryProb(c45, c67);
    p[3] = _getBinaryProb(s[0], s[1]);
    p[4] = _getBinaryProb(s[2], s[3]);
    p[5] = _getBinaryProb(s[4], s[5]);
    p[6] = _getBinaryProb(s[6], s[7]);
  }

  int _costSegmap(Int32List s, Uint8List p) {
    final c01 = s[0] + s[1], c23 = s[2] + s[3];
    final c45 = s[4] + s[5], c67 = s[6] + s[7];
    final c0123 = c01 + c23, c4567 = c45 + c67;
    var cost = c0123 * _costZero(p[0]) + c4567 * _costOne(p[0]);
    if (c0123 > 0) {
      cost += c01 * _costZero(p[1]) + c23 * _costOne(p[1]);
      if (c01 > 0) cost += s[0] * _costZero(p[3]) + s[1] * _costOne(p[3]);
      if (c23 > 0) cost += s[2] * _costZero(p[4]) + s[3] * _costOne(p[4]);
    }
    if (c4567 > 0) {
      cost += c45 * _costZero(p[2]) + c67 * _costOne(p[2]);
      if (c45 > 0) cost += s[4] * _costZero(p[5]) + s[5] * _costOne(p[5]);
      if (c67 > 0) cost += s[6] * _costZero(p[6]) + s[7] * _costOne(p[6]);
    }
    return cost.toSigned(32);
  }

  /// encode_segmentation.
  void _encodeSegmentation(Vp9BitWriter wb) {
    final seg = cm.seg;
    wb.writeBit(seg.enabled ? 1 : 0);
    if (!seg.enabled) return;
    wb.writeBit(seg.updateMap ? 1 : 0);
    if (seg.updateMap) {
      _chooseSegmapCodingMethod();
      for (var i = 0; i < 7; i++) {
        final prob = seg.treeProbs[i];
        final update = prob != 255;
        wb.writeBit(update ? 1 : 0);
        if (update) wb.writeLiteral(prob, 8);
      }
      wb.writeBit(seg.temporalUpdate ? 1 : 0);
      if (seg.temporalUpdate) {
        for (var i = 0; i < 3; i++) {
          final prob = seg.predProbs[i];
          final update = prob != 255;
          wb.writeBit(update ? 1 : 0);
          if (update) wb.writeLiteral(prob, 8);
        }
      }
    }
    wb.writeBit(seg.updateData ? 1 : 0);
    if (seg.updateData) {
      wb.writeBit(seg.absDelta);
      for (var i = 0; i < maxSegments; i++) {
        for (var j = 0; j < 4; j++) {
          final active = seg.active(i, j);
          wb.writeBit(active ? 1 : 0);
          if (active) {
            final data = seg.data(i, j);
            final dataMax = segFeatureDataMax[j];
            final bits = dataMax == 0 ? 0 : dataMax.bitLength;
            if (segFeatureDataSigned[j] != 0) {
              wb.writeLiteral(_iabs(data), bits);
              wb.writeBit(data < 0 ? 1 : 0);
            } else {
              wb.writeLiteral(data, bits);
            }
          }
        }
      }
    }
  }

  /// encode_loopfilter.
  void _encodeLoopfilter(Vp9BitWriter wb) {
    final lf = cm.lf;
    wb.writeLiteral(lf.filterLevel, 6);
    wb.writeLiteral(lf.sharpnessLevel, 3);
    wb.writeBit(lf.modeRefDeltaEnabled ? 1 : 0);
    if (lf.modeRefDeltaEnabled) {
      wb.writeBit(lf.modeRefDeltaUpdate ? 1 : 0);
      if (lf.modeRefDeltaUpdate) {
        for (var i = 0; i < 4; i++) {
          final delta = lf.refDeltas[i];
          final changed = delta != lastRefDeltas[i];
          wb.writeBit(changed ? 1 : 0);
          if (changed) {
            lastRefDeltas[i] = delta;
            wb.writeLiteral(_iabs(delta) & 0x3f, 6);
            wb.writeBit(delta < 0 ? 1 : 0);
          }
        }
        for (var i = 0; i < 2; i++) {
          final delta = lf.modeDeltas[i];
          final changed = delta != lastModeDeltas[i];
          wb.writeBit(changed ? 1 : 0);
          if (changed) {
            lastModeDeltas[i] = delta;
            wb.writeLiteral(_iabs(delta) & 0x3f, 6);
            wb.writeBit(delta < 0 ? 1 : 0);
          }
        }
      }
    }
  }

  void _writeDeltaQ(Vp9BitWriter wb, int deltaQ) {
    if (deltaQ != 0) {
      wb.writeBit(1);
      wb.writeLiteral(_iabs(deltaQ), 4);
      wb.writeBit(deltaQ < 0 ? 1 : 0);
    } else {
      wb.writeBit(0);
    }
  }

  /// fix_interp_filter.
  void _fixInterpFilter() {
    if (cm.interpFilter == switchable) {
      final count = Int32List(3);
      var c = 0;
      for (var i = 0; i < 3; ++i) {
        for (var j = 0; j < 4; ++j) {
          count[i] += cm.counts.switchableInterp[j * 3 + i];
        }
        if (count[i] > 0) c++;
      }
      if (c == 1) {
        for (var i = 0; i < 3; ++i) {
          if (count[i] != 0) {
            cm.interpFilter = i;
            break;
          }
        }
      }
    }
  }

  /// vp9_get_refresh_mask.
  int _getRefreshMask() =>
      ((refreshLastFrame ? 1 : 0) << lstFbIdx) |
      ((refreshGoldenFrame ? 1 : 0) << gldFbIdx) |
      ((refreshAltRefFrame ? 1 : 0) << altFbIdx);

  /// write_uncompressed_header.
  void _writeUncompressedHeader(Vp9BitWriter wb) {
    wb.writeLiteral(2, 2); // VP9_FRAME_MARKER
    wb.writeLiteral(0, 2); // profile 0
    wb.writeBit(0); // show_existing_frame
    wb.writeBit(cm.frameType);
    wb.writeBit(cm.showFrame ? 1 : 0);
    wb.writeBit(cm.errorResilientMode ? 1 : 0);
    if (cm.frameType == keyFrame) {
      wb.writeLiteral(0x49, 8);
      wb.writeLiteral(0x83, 8);
      wb.writeLiteral(0x42, 8);
      wb.writeLiteral(cm.colorSpace, 3);
      wb.writeBit(cm.colorRange);
      wb.writeLiteral(cm.width - 1, 16);
      wb.writeLiteral(cm.height - 1, 16);
      _writeRenderSize(wb);
    } else {
      if (!cm.showFrame) wb.writeBit(cm.intraOnly ? 1 : 0);
      if (!cm.errorResilientMode) wb.writeLiteral(cm.resetFrameContext, 2);
      wb.writeLiteral(_getRefreshMask(), refFrames);
      for (var ref = lastFrame; ref <= altrefFrame; ++ref) {
        final idx = ref == lastFrame
            ? lstFbIdx
            : (ref == goldenFrame ? gldFbIdx : altFbIdx);
        wb.writeLiteral(idx, 3);
        wb.writeBit(cm.refFrameSignBias[ref]);
      }
      // write_frame_size_with_refs.
      var found = false;
      for (var ref = lastFrame; ref <= altrefFrame; ++ref) {
        final cfg = _refFrameBuffer(ref);
        if (cfg != null) {
          found = cm.width == cfg.yCropWidth && cm.height == cfg.yCropHeight;
        }
        wb.writeBit(found ? 1 : 0);
        if (found) break;
      }
      if (!found) {
        wb.writeLiteral(cm.width - 1, 16);
        wb.writeLiteral(cm.height - 1, 16);
      }
      _writeRenderSize(wb);
      wb.writeBit(cm.allowHighPrecisionMv ? 1 : 0);
      _fixInterpFilter();
      wb.writeBit(cm.interpFilter == switchable ? 1 : 0);
      if (cm.interpFilter != switchable) {
        const filterToLiteral = [1, 0, 2, 3];
        wb.writeLiteral(filterToLiteral[cm.interpFilter], 2);
      }
    }
    if (!cm.errorResilientMode) {
      wb.writeBit(cm.refreshFrameContext ? 1 : 0);
      wb.writeBit(cm.frameParallelDecodingMode ? 1 : 0);
    }
    wb.writeLiteral(cm.frameContextIdx, 2);
    _encodeLoopfilter(wb);
    wb.writeLiteral(cm.baseQindex, 8);
    _writeDeltaQ(wb, cm.yDcDeltaQ);
    _writeDeltaQ(wb, cm.uvDcDeltaQ);
    _writeDeltaQ(wb, cm.uvAcDeltaQ);
    _encodeSegmentation(wb);
    // write_tile_info.
    var minLog2 = 0;
    final sb64Cols = (cm.miCols + 7) >> 3;
    while ((64 << minLog2) < sb64Cols) {
      ++minLog2;
    }
    var maxLog2 = 1;
    while ((sb64Cols >> maxLog2) >= 4) {
      ++maxLog2;
    }
    maxLog2--;
    var ones = cm.log2TileCols - minLog2;
    while (ones-- > 0) {
      wb.writeBit(1);
    }
    if (cm.log2TileCols < maxLog2) wb.writeBit(0);
    wb.writeBit(cm.log2TileRows != 0 ? 1 : 0);
    if (cm.log2TileRows != 0) wb.writeBit(cm.log2TileRows != 1 ? 1 : 0);
  }

  void _writeRenderSize(Vp9BitWriter wb) {
    final scaling = cm.width != cm.renderWidth || cm.height != cm.renderHeight;
    wb.writeBit(scaling ? 1 : 0);
    if (scaling) {
      wb.writeLiteral(cm.renderWidth - 1, 16);
      wb.writeLiteral(cm.renderHeight - 1, 16);
    }
  }

  /// write_compressed_header.
  Uint8List _writeCompressedHeader() {
    final w = Vp9BoolWriter()..start();
    final fc = cm.fc;
    final counts = cm.counts;
    if (x.lossless) {
      cm.txMode = only4x4;
    } else {
      _encodeTxfmProbs(w);
    }
    _updateCoefProbs(w);
    for (var k = 0; k < 3; ++k) {
      _condProbDiffUpdate(
          w, fc, fcSkipProbs + k, counts.skip[k * 2], counts.skip[k * 2 + 1]);
    }
    if (!cm.frameIsIntraOnly) {
      for (var i = 0; i < 7; ++i) {
        _probDiffUpdate(interModeTree, fc, fcInterModeProbs + i * 3,
            counts.interMode, i * 4, 4, w);
      }
      if (cm.interpFilter == switchable) {
        for (var j = 0; j < 4; ++j) {
          _probDiffUpdate(
              switchableInterpTree,
              fc,
              fcSwitchableInterpProb + j * 2,
              counts.switchableInterp,
              j * 3,
              3,
              w);
        }
      }
      for (var i = 0; i < 4; i++) {
        _condProbDiffUpdate(w, fc, fcIntraInterProb + i,
            counts.intraInter[i * 2], counts.intraInter[i * 2 + 1]);
      }
      if (allowCompInterInter != 0) {
        throw UnsupportedError('compound prediction');
      }
      if (cm.referenceMode != compoundReference) {
        for (var i = 0; i < 5; i++) {
          _condProbDiffUpdate(w, fc, fcSingleRefProb + i * 2,
              counts.singleRef[i * 4], counts.singleRef[i * 4 + 1]);
          _condProbDiffUpdate(w, fc, fcSingleRefProb + i * 2 + 1,
              counts.singleRef[i * 4 + 2], counts.singleRef[i * 4 + 3]);
        }
      }
      for (var i = 0; i < 4; ++i) {
        _probDiffUpdate(intraModeTree, fc, fcYModeProb + i * 9, counts.yMode,
            i * 10, 10, w);
      }
      for (var i = 0; i < 16; ++i) {
        _probDiffUpdate(partitionTree, fc, fcPartitionProb + i * 3,
            counts.partition, i * 4, 4, w);
      }
      _writeNmvProbs(cm.allowHighPrecisionMv, w);
    }
    w.stop();
    return Uint8List.fromList(w.takeBytes());
  }

  /// encode_tiles.
  Uint8List _encodeTilesBitstream() {
    final tileCols = 1 << cm.log2TileCols;
    final out = BytesBuilder(copy: false);
    aboveSegContext.fillRange(0, aboveSegContext.length, 0);
    for (var tc = 0; tc < tileCols; tc++) {
      final t = tileData[tc];
      x.tile = t;
      final w = Vp9BoolWriter()..start();
      _tokPos = t.tokenStart;
      for (var miRow = t.miRowStart; miRow < t.miRowEnd; miRow += 8) {
        leftSegContext.fillRange(0, 8, 0);
        for (var miCol = t.miColStart; miCol < t.miColEnd; miCol += 8) {
          _writeModesSb(w, miRow, miCol, block64x64);
        }
      }
      w.stop();
      final bytes = w.takeBytes();
      if (tc < tileCols - 1) {
        final n = bytes.length;
        out.add(
            [(n >> 24) & 0xff, (n >> 16) & 0xff, (n >> 8) & 0xff, n & 0xff]);
      }
      out.add(Uint8List.fromList(bytes));
    }
    return out.takeBytes();
  }

  /// vp9_pack_bitstream.
  Uint8List _packBitstream() {
    final wb = Vp9BitWriter();
    _writeUncompressedHeader(wb);
    final saved = wb.bitOffset;
    wb.writeLiteral(0, 16);
    final uncompressedHdrSize = wb.bytesWritten;
    final compressed = _writeCompressedHeader();
    final end = wb.bitOffset;
    wb.bitOffset = saved;
    wb.writeLiteral(compressed.length, 16);
    wb.bitOffset = end;
    final tiles = _encodeTilesBitstream();
    final out =
        Uint8List(uncompressedHdrSize + compressed.length + tiles.length);
    out.setRange(0, uncompressedHdrSize, wb.buffer);
    out.setRange(uncompressedHdrSize, uncompressedHdrSize + compressed.length,
        compressed);
    out.setRange(uncompressedHdrSize + compressed.length, out.length, tiles);
    return out;
  }
}

int _bestNewp = 0;
int _tokPos = 0;
