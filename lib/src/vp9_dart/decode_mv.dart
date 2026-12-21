// Mode info and motion vector decoding: port of libvpx 1.16.0
// vp9/decoder/vp9_decodemv.c with the helpers it uses from
// vp9/common/{vp9_mvref_common.h,vp9_pred_common.{h,c},vp9_blockd.c}.

import 'dart:typed_data';

import 'bit_reader.dart';
import 'common.dart';
import 'dsp/intrapred.dart' show dcPred;
import 'tables.g.dart';

// ---------------------------------------------------------------------------
// Prediction contexts (vp9_pred_common).

int _skipContext(TileState xd) =>
    (xd.aboveMi?.skip ?? 0) + (xd.leftMi?.skip ?? 0);

int _switchableInterpContext(TileState xd) {
  final leftType = xd.leftMi?.interpFilter ?? switchableFilters;
  final aboveType = xd.aboveMi?.interpFilter ?? switchableFilters;
  if (leftType == aboveType) return leftType;
  if (leftType == switchableFilters) return aboveType;
  if (aboveType == switchableFilters) return leftType;
  return switchableFilters;
}

int _intraInterContext(TileState xd) {
  final a = xd.aboveMi, l = xd.leftMi;
  if (a != null && l != null) {
    final ai = !a.isInter, li = !l.isInter;
    return li && ai ? 3 : (li || ai ? 1 : 0);
  } else if (a != null || l != null) {
    return 2 * (!(a ?? l)!.isInter ? 1 : 0);
  }
  return 0;
}

int _b(bool v) => v ? 1 : 0;

int _referenceModeContext(Vp9Common cm, TileState xd) {
  final a = xd.aboveMi, l = xd.leftMi;
  final fixed = cm.compFixedRef;
  if (a != null && l != null) {
    if (!a.hasSecondRef && !l.hasSecondRef) {
      return _b(a.ref0 == fixed) ^ _b(l.ref0 == fixed);
    } else if (!a.hasSecondRef) {
      return 2 + _b(a.ref0 == fixed || !a.isInter);
    } else if (!l.hasSecondRef) {
      return 2 + _b(l.ref0 == fixed || !l.isInter);
    }
    return 4;
  } else if (a != null || l != null) {
    final e = (a ?? l)!;
    return !e.hasSecondRef ? _b(e.ref0 == fixed) : 3;
  }
  return 1;
}

int _ref(ModeInfo m, int i) => i == 0 ? m.ref0 : m.ref1;

int _compRefContext(Vp9Common cm, TileState xd) {
  final a = xd.aboveMi, l = xd.leftMi;
  final fixRefIdx = cm.refFrameSignBias[cm.compFixedRef];
  final varRefIdx = fixRefIdx == 0 ? 1 : 0;
  final var0 = cm.compVarRef[0], var1 = cm.compVarRef[1];
  if (a != null && l != null) {
    final ai = !a.isInter, li = !l.isInter;
    if (ai && li) return 2;
    if (ai || li) {
      final e = ai ? l : a;
      if (!e.hasSecondRef) return 1 + 2 * _b(e.ref0 != var1);
      return 1 + 2 * _b(_ref(e, varRefIdx) != var1);
    }
    final lSg = !l.hasSecondRef, aSg = !a.hasSecondRef;
    final vrfa = aSg ? a.ref0 : _ref(a, varRefIdx);
    final vrfl = lSg ? l.ref0 : _ref(l, varRefIdx);
    if (vrfa == vrfl && var1 == vrfa) return 0;
    if (lSg && aSg) {
      if ((vrfa == cm.compFixedRef && vrfl == var0) ||
          (vrfl == cm.compFixedRef && vrfa == var0)) {
        return 4;
      }
      if (vrfa == vrfl) return 3;
      return 1;
    }
    if (lSg || aSg) {
      final vrfc = lSg ? vrfa : vrfl;
      final rfs = aSg ? vrfa : vrfl;
      if (vrfc == var1 && rfs != var1) return 1;
      if (rfs == var1 && vrfc != var1) return 2;
      return 4;
    }
    if (vrfa == vrfl) return 4;
    return 2;
  } else if (a != null || l != null) {
    final e = (a ?? l)!;
    if (!e.isInter) return 2;
    if (e.hasSecondRef) return 4 * _b(_ref(e, varRefIdx) != var1);
    return 3 * _b(e.ref0 != var1);
  }
  return 2;
}

int _singleRefP1Context(TileState xd) {
  final a = xd.aboveMi, l = xd.leftMi;
  if (a != null && l != null) {
    final ai = !a.isInter, li = !l.isInter;
    if (ai && li) return 2;
    if (ai || li) {
      final e = ai ? l : a;
      if (!e.hasSecondRef) return 4 * _b(e.ref0 == lastFrame);
      return 1 + _b(e.ref0 == lastFrame || e.ref1 == lastFrame);
    }
    final a2 = a.hasSecondRef, l2 = l.hasSecondRef;
    final a0 = a.ref0, a1 = a.ref1, l0 = l.ref0, l1 = l.ref1;
    if (a2 && l2) {
      return 1 +
          _b(a0 == lastFrame ||
              a1 == lastFrame ||
              l0 == lastFrame ||
              l1 == lastFrame);
    } else if (a2 || l2) {
      final rfs = !a2 ? a0 : l0;
      final crf1 = a2 ? a0 : l0;
      final crf2 = a2 ? a1 : l1;
      if (rfs == lastFrame) {
        return 3 + _b(crf1 == lastFrame || crf2 == lastFrame);
      }
      return _b(crf1 == lastFrame || crf2 == lastFrame);
    }
    return 2 * _b(a0 == lastFrame) + 2 * _b(l0 == lastFrame);
  } else if (a != null || l != null) {
    final e = (a ?? l)!;
    if (!e.isInter) return 2;
    if (!e.hasSecondRef) return 4 * _b(e.ref0 == lastFrame);
    return 1 + _b(e.ref0 == lastFrame || e.ref1 == lastFrame);
  }
  return 2;
}

int _singleRefP2Context(TileState xd) {
  final a = xd.aboveMi, l = xd.leftMi;
  if (a != null && l != null) {
    final ai = !a.isInter, li = !l.isInter;
    if (ai && li) return 2;
    if (ai || li) {
      final e = ai ? l : a;
      if (!e.hasSecondRef) {
        if (e.ref0 == lastFrame) return 3;
        return 4 * _b(e.ref0 == goldenFrame);
      }
      return 1 + 2 * _b(e.ref0 == goldenFrame || e.ref1 == goldenFrame);
    }
    final a2 = a.hasSecondRef, l2 = l.hasSecondRef;
    final a0 = a.ref0, a1 = a.ref1, l0 = l.ref0, l1 = l.ref1;
    if (a2 && l2) {
      if (a0 == l0 && a1 == l1) {
        return 3 *
            _b(a0 == goldenFrame ||
                a1 == goldenFrame ||
                l0 == goldenFrame ||
                l1 == goldenFrame);
      }
      return 2;
    } else if (a2 || l2) {
      final rfs = !a2 ? a0 : l0;
      final crf1 = a2 ? a0 : l0;
      final crf2 = a2 ? a1 : l1;
      if (rfs == goldenFrame) {
        return 3 + _b(crf1 == goldenFrame || crf2 == goldenFrame);
      } else if (rfs == altrefFrame) {
        return _b(crf1 == goldenFrame || crf2 == goldenFrame);
      }
      return 1 + 2 * _b(crf1 == goldenFrame || crf2 == goldenFrame);
    }
    if (a0 == lastFrame && l0 == lastFrame) return 3;
    if (a0 == lastFrame || l0 == lastFrame) {
      final edge0 = a0 == lastFrame ? l0 : a0;
      return 4 * _b(edge0 == goldenFrame);
    }
    return 2 * _b(a0 == goldenFrame) + 2 * _b(l0 == goldenFrame);
  } else if (a != null || l != null) {
    final e = (a ?? l)!;
    if (!e.isInter || (e.ref0 == lastFrame && !e.hasSecondRef)) return 2;
    if (!e.hasSecondRef) return 4 * _b(e.ref0 == goldenFrame);
    return 3 * _b(e.ref0 == goldenFrame || e.ref1 == goldenFrame);
  }
  return 2;
}

int _txSizeContext(TileState xd, ModeInfo mi) {
  final maxTx = maxTxsizeLookup[mi.sbType];
  final a = xd.aboveMi, l = xd.leftMi;
  var aboveCtx = (a != null && a.skip == 0) ? a.txSize : maxTx;
  var leftCtx = (l != null && l.skip == 0) ? l.txSize : maxTx;
  if (l == null) leftCtx = aboveCtx;
  if (a == null) aboveCtx = leftCtx;
  return (aboveCtx + leftCtx) > maxTx ? 1 : 0;
}

// ---------------------------------------------------------------------------
// Mode reading.

int _readIntraModeY(BoolReader r, Uint8List fc, FrameCounts? counts, int g) {
  final m = r.readTree(intraModeTree, fc, fcYModeProb + g * 9);
  if (counts != null) counts.yMode[g * 10 + m]++;
  return m;
}

int _readIntraModeUv(BoolReader r, Uint8List fc, FrameCounts? counts, int y) {
  final m = r.readTree(intraModeTree, fc, fcUvModeProb + y * 9);
  if (counts != null) counts.uvMode[y * 10 + m]++;
  return m;
}

int _readInterMode(BoolReader r, Uint8List fc, FrameCounts? counts, int ctx) {
  final m = r.readTree(interModeTree, fc, fcInterModeProbs + ctx * 3);
  if (counts != null) counts.interMode[ctx * 4 + m]++;
  return nearestMv + m;
}

int _readSelectedTxSize(
    Vp9Common cm, TileState xd, ModeInfo mi, int maxTx, BoolReader r) {
  final ctx = _txSizeContext(xd, mi);
  final fc = cm.fc;
  final p = maxTx == 1
      ? fcTxP8x8 + ctx
      : maxTx == 2
          ? fcTxP16x16 + ctx * 2
          : fcTxP32x32 + ctx * 3;
  var txSize = r.read(fc[p]);
  if (txSize != 0 && maxTx >= 2) {
    txSize += r.read(fc[p + 1]);
    if (txSize != 1 && maxTx >= 3) txSize += r.read(fc[p + 2]);
  }
  final counts = xd.counts;
  if (counts != null) {
    switch (maxTx) {
      case 1:
        counts.tx8[ctx * 2 + txSize]++;
      case 2:
        counts.tx16[ctx * 3 + txSize]++;
      default:
        counts.tx32[ctx * 4 + txSize]++;
    }
  }
  return txSize;
}

int _readTxSize(
    Vp9Common cm, TileState xd, ModeInfo mi, bool allowSelect, BoolReader r) {
  final bsize = mi.sbType;
  final maxTx = maxTxsizeLookup[bsize];
  if (allowSelect && cm.txMode == txModeSelect && bsize >= block8x8) {
    return _readSelectedTxSize(cm, xd, mi, maxTx, r);
  }
  final b = txModeToBiggestTxSize[cm.txMode];
  return maxTx < b ? maxTx : b;
}

int _decGetSegmentId(Vp9Common cm, Uint8List ids, int off, int xMis, int yMis) {
  var segmentId = 1 << 30;
  for (var y = 0; y < yMis; y++) {
    for (var x = 0; x < xMis; x++) {
      final s = ids[off + y * cm.miCols + x];
      if (s < segmentId) segmentId = s;
    }
  }
  return segmentId;
}

void _setSegmentId(Vp9Common cm, int off, int xMis, int yMis, int id) {
  final map = cm.currentFrameSegMap;
  for (var y = 0; y < yMis; y++) {
    map.fillRange(off + y * cm.miCols, off + y * cm.miCols + xMis, id);
  }
}

void _copySegmentId(Vp9Common cm, int off, int xMis, int yMis) {
  final last = cm.lastFrameSegMap, cur = cm.currentFrameSegMap;
  for (var y = 0; y < yMis; y++) {
    final o = off + y * cm.miCols;
    cur.setRange(o, o + xMis, last, o);
  }
}

int _readIntraSegmentId(
    Vp9Common cm, int off, int xMis, int yMis, BoolReader r) {
  final seg = cm.seg;
  if (!seg.enabled) return 0;
  if (!seg.updateMap) {
    _copySegmentId(cm, off, xMis, yMis);
    return 0;
  }
  final id = r.readTree(segmentTree, seg.treeProbs);
  _setSegmentId(cm, off, xMis, yMis, id);
  return id;
}

int _readInterSegmentId(Vp9Common cm, TileState xd, ModeInfo mi, int miRow,
    int miCol, BoolReader r, int xMis, int yMis) {
  final seg = cm.seg;
  if (!seg.enabled) return 0;
  final off = miRow * cm.miCols + miCol;
  final predicted = _decGetSegmentId(cm, cm.lastFrameSegMap, off, xMis, yMis);
  if (!seg.updateMap) {
    _copySegmentId(cm, off, xMis, yMis);
    return predicted;
  }
  int id;
  if (seg.temporalUpdate) {
    final ctx =
        (xd.aboveMi?.segIdPredicted ?? 0) + (xd.leftMi?.segIdPredicted ?? 0);
    mi.segIdPredicted = r.read(seg.predProbs[ctx]);
    id = mi.segIdPredicted != 0
        ? predicted
        : r.readTree(segmentTree, seg.treeProbs);
  } else {
    id = r.readTree(segmentTree, seg.treeProbs);
  }
  _setSegmentId(cm, off, xMis, yMis, id);
  return id;
}

int _readSkip(Vp9Common cm, TileState xd, int segmentId, BoolReader r) {
  if (cm.seg.active(segmentId, segLvlSkip)) return 1;
  final ctx = _skipContext(xd);
  final skip = r.read(cm.fc[fcSkipProbs + ctx]);
  xd.counts?.skip[ctx * 2 + skip]++;
  return skip;
}

/// vp9_left_block_mode / vp9_above_block_mode.
int _leftBlockMode(ModeInfo cur, ModeInfo? left, int b) {
  if (b == 0 || b == 2) {
    if (left == null || left.isInter) return dcPred;
    return left.yMode(b + 1);
  }
  return cur.bmiMode[b - 1];
}

int _aboveBlockMode(ModeInfo cur, ModeInfo? above, int b) {
  if (b == 0 || b == 1) {
    if (above == null || above.isInter) return dcPred;
    return above.yMode(b + 2);
  }
  return cur.bmiMode[b - 2];
}

int _readKfMode(BoolReader r, TileState xd, ModeInfo mi, int block) {
  final a = _aboveBlockMode(mi, xd.aboveMi, block);
  final l = _leftBlockMode(mi, xd.leftMi, block);
  return r.readTree(intraModeTree, kfYModeProb, (a * 10 + l) * 9);
}

void _readIntraFrameModeInfo(Vp9Common cm, TileState xd, ModeInfo mi, int miRow,
    int miCol, BoolReader r, int xMis, int yMis) {
  final off = miRow * cm.miCols + miCol;
  mi.segmentId = _readIntraSegmentId(cm, off, xMis, yMis, r);
  mi.skip = _readSkip(cm, xd, mi.segmentId, r);
  mi.txSize = _readTxSize(cm, xd, mi, true, r);
  mi.ref0 = intraFrame;
  mi.ref1 = noRefFrame;
  final bm = mi.bmiMode;
  switch (mi.sbType) {
    case block4x4:
      for (var i = 0; i < 4; ++i) {
        bm[i] = _readKfMode(r, xd, mi, i);
      }
      mi.mode = bm[3];
    case block4x8:
      bm[0] = bm[2] = _readKfMode(r, xd, mi, 0);
      bm[1] = bm[3] = mi.mode = _readKfMode(r, xd, mi, 1);
    case block8x4:
      bm[0] = bm[1] = _readKfMode(r, xd, mi, 0);
      bm[2] = bm[3] = mi.mode = _readKfMode(r, xd, mi, 2);
    default:
      mi.mode = _readKfMode(r, xd, mi, 0);
  }
  mi.uvMode = r.readTree(intraModeTree, kfUvModeProb, mi.mode * 9);
}

// ---------------------------------------------------------------------------
// Motion vectors.

int _readMvComponent(BoolReader r, Uint8List fc, int comp, bool usehp) {
  final b = fcMvComps + comp * mvCompSize;
  final sign = r.read(fc[b + mvcSign]);
  final mvClass = r.readTree(mvClassTree, fc, b + mvcClasses);
  final class0 = mvClass == 0;
  int mag, d;
  if (class0) {
    d = r.read(fc[b + mvcClass0]);
    mag = 0;
  } else {
    final n = mvClass; // mv_class + CLASS0_BITS - 1
    d = 0;
    for (var i = 0; i < n; ++i) {
      d |= r.read(fc[b + mvcBits + i]) << i;
    }
    mag = 2 << (mvClass + 2);
  }
  final fr =
      r.readTree(mvFpTree, fc, class0 ? b + mvcClass0Fp + d * 3 : b + mvcFp);
  final hp = usehp ? r.read(fc[class0 ? b + mvcClass0Hp : b + mvcHp]) : 1;
  mag += ((d << 3) | (fr << 1) | hp) + 1;
  return sign != 0 ? -mag : mag;
}

bool _useMvHp(int row, int col) => row.abs() < 64 && col.abs() < 64;

void _incMvComponent(int v, Uint32List c, int cb) {
  final s = v < 0 ? 1 : 0;
  c[cb + FrameCounts.cSign + s]++;
  final z = (s != 0 ? -v : v) - 1;
  final int cls;
  if (z >= 2 * 4096) {
    cls = 10;
  } else {
    final q = z >> 3;
    cls = q == 0 ? 0 : q.bitLength - 1;
  }
  final o = z - (cls != 0 ? 2 << (cls + 2) : 0);
  c[cb + FrameCounts.cClasses + cls]++;
  final d = o >> 3, f = (o >> 1) & 3, e = o & 1;
  if (cls == 0) {
    c[cb + FrameCounts.cClass0 + d]++;
    c[cb + FrameCounts.cClass0Fp + d * 4 + f]++;
    c[cb + FrameCounts.cClass0Hp + e]++;
  } else {
    final nb = cls;
    for (var i = 0; i < nb; ++i) {
      c[cb + FrameCounts.cBits + i * 2 + ((d >> i) & 1)]++;
    }
    c[cb + FrameCounts.cFp + f]++;
    c[cb + FrameCounts.cHp + e]++;
  }
}

/// read_mv: returns false if the result is out of range (is_mv_valid).
bool _readMv(BoolReader r, Int32List mv, int mvOff, int refRow, int refCol,
    Uint8List fc, FrameCounts? counts, bool allowHp) {
  final joint = r.readTree(mvJointTree, fc, fcMvJoints);
  final useHp = allowHp && _useMvHp(refRow, refCol);
  var dr = 0, dc = 0;
  if (joint == 2 || joint == 3) dr = _readMvComponent(r, fc, 0, useHp);
  if (joint == 1 || joint == 3) dc = _readMvComponent(r, fc, 1, useHp);
  if (counts != null) {
    final j = dr == 0 ? (dc == 0 ? 0 : 1) : (dc == 0 ? 2 : 3);
    counts.mvJoints[j]++;
    if (j == 2 || j == 3) _incMvComponent(dr, counts.mvComps, 0);
    if (j == 1 || j == 3) {
      _incMvComponent(dc, counts.mvComps, FrameCounts.mvcCountSize);
    }
  }
  final row = (refRow + dr).toSigned(16), col = (refCol + dc).toSigned(16);
  mv[mvOff] = row;
  mv[mvOff + 1] = col;
  return row > -(1 << 14) &&
      row < (1 << 14) - 1 &&
      col > -(1 << 14) &&
      col < (1 << 14) - 1;
}

/// Candidate list for dec_find_mv_refs: two (row, col) pairs.
final Int32List _mvList = Int32List(4);
final Int32List _tmpMvs = Int32List(4);

const int _mvBorder = 16 << 3;

int _clamp(int v, int lo, int hi) => v < lo ? lo : (v > hi ? hi : v);

/// dec_find_mv_refs: fills [list] (2 candidates as row, col) and returns
/// refmv_count.
int _decFindMvRefs(Vp9Common cm, TileState xd, int mode, int refFrame,
    int bsize, Int32List list, int miRow, int miCol, int block) {
  final signBias = cm.refFrameSignBias;
  var refmvCount = 0;
  var differentRefFound = false;
  final prevMvs = cm.usePrevFrameMvs ? cm.prevFrame!.mvs : null;
  final prevOff = (miRow * cm.miCols + miCol) * 6;
  final tile = xd.tile;
  final earlyBreak = mode != nearMv;
  final grid = cm.miGrid;
  final stride = cm.miCols;
  final base = xd.miOffset;
  list[0] = list[1] = list[2] = list[3] = 0;

  // ADD_MV_REF_LIST_EB; returns true when the search is done.
  bool add(int row, int col) {
    if (refmvCount != 0) {
      if (row != list[0] || col != list[1]) {
        list[2] = row;
        list[3] = col;
        refmvCount++;
        return true;
      }
      return false;
    }
    list[0] = row;
    list[1] = col;
    refmvCount++;
    return earlyBreak;
  }

  bool inside(int i) {
    final r = mvRefBlocks[(bsize * 8 + i) * 2];
    final c = mvRefBlocks[(bsize * 8 + i) * 2 + 1];
    return !(miRow + r < 0 ||
        miCol + c < tile.miColStart ||
        miRow + r >= cm.miRows ||
        miCol + c >= tile.miColEnd);
  }

  ModeInfo cand(int i) {
    final r = mvRefBlocks[(bsize * 8 + i) * 2];
    final c = mvRefBlocks[(bsize * 8 + i) * 2 + 1];
    return grid[base + r * stride + c]!;
  }

  bool done = false;
  var i = 0;
  search:
  {
    if (block >= 0) {
      for (i = 0; i < 2; ++i) {
        if (inside(i)) {
          final c = cand(i);
          final searchCol = mvRefBlocks[(bsize * 8 + i) * 2 + 1];
          differentRefFound = true;
          int which = -1;
          if (c.ref0 == refFrame) {
            which = 0;
          } else if (c.ref1 == refFrame) {
            which = 1;
          }
          if (which >= 0) {
            int row, col;
            if (c.sbType < block8x8) {
              final sub =
                  idxNColumnToSubblock[block * 2 + (searchCol == 0 ? 1 : 0)];
              row = c.bmiMv[sub * 4 + which * 2];
              col = c.bmiMv[sub * 4 + which * 2 + 1];
            } else {
              row = c.mv[which * 2];
              col = c.mv[which * 2 + 1];
            }
            if (add(row, col)) {
              done = true;
              break search;
            }
          }
        }
      }
    }
    for (; i < 8; ++i) {
      if (inside(i)) {
        final c = cand(i);
        differentRefFound = true;
        if (c.ref0 == refFrame) {
          if (add(c.mv[0], c.mv[1])) {
            done = true;
            break search;
          }
        } else if (c.ref1 == refFrame) {
          if (add(c.mv[2], c.mv[3])) {
            done = true;
            break search;
          }
        }
      }
    }
    if (prevMvs != null) {
      if (prevMvs[prevOff] == refFrame) {
        if (add(prevMvs[prevOff + 2], prevMvs[prevOff + 3])) {
          done = true;
          break search;
        }
      } else if (prevMvs[prevOff + 1] == refFrame) {
        if (add(prevMvs[prevOff + 4], prevMvs[prevOff + 5])) {
          done = true;
          break search;
        }
      }
    }
    if (differentRefFound) {
      for (i = 0; i < 8; ++i) {
        if (inside(i)) {
          final c = cand(i);
          if (c.isInter) {
            if (c.ref0 != refFrame) {
              var row = c.mv[0], col = c.mv[1];
              if (signBias[c.ref0] != signBias[refFrame]) {
                row = -row;
                col = -col;
              }
              if (add(row, col)) {
                done = true;
                break search;
              }
            }
            if (c.hasSecondRef &&
                c.ref1 != refFrame &&
                (c.mv[2] != c.mv[0] || c.mv[3] != c.mv[1])) {
              var row = c.mv[2], col = c.mv[3];
              if (signBias[c.ref1] != signBias[refFrame]) {
                row = -row;
                col = -col;
              }
              if (add(row, col)) {
                done = true;
                break search;
              }
            }
          }
        }
      }
    }
    if (prevMvs != null) {
      final r0 = prevMvs[prevOff], r1 = prevMvs[prevOff + 1];
      if (r0 != refFrame && r0 > intraFrame) {
        var row = prevMvs[prevOff + 2], col = prevMvs[prevOff + 3];
        if (signBias[r0] != signBias[refFrame]) {
          row = -row;
          col = -col;
        }
        if (add(row, col)) {
          done = true;
          break search;
        }
      }
      if (r1 > intraFrame &&
          r1 != refFrame &&
          (prevMvs[prevOff + 4] != prevMvs[prevOff + 2] ||
              prevMvs[prevOff + 5] != prevMvs[prevOff + 3])) {
        var row = prevMvs[prevOff + 4], col = prevMvs[prevOff + 5];
        if (signBias[r1] != signBias[refFrame]) {
          row = -row;
          col = -col;
        }
        if (add(row, col)) {
          done = true;
          break search;
        }
      }
    }
  }
  if (!done) refmvCount = mode == nearMv ? 2 : 1;

  // Done: clamp_mv_ref.
  for (var k = 0; k < refmvCount; ++k) {
    list[2 * k] = _clamp(list[2 * k].toSigned(16), xd.mbToTopEdge - _mvBorder,
        xd.mbToBottomEdge + _mvBorder);
    list[2 * k + 1] = _clamp(list[2 * k + 1].toSigned(16),
        xd.mbToLeftEdge - _mvBorder, xd.mbToRightEdge + _mvBorder);
  }
  return refmvCount;
}

/// lower_mv_precision on list entry [k].
void _lowerMvPrecision(Int32List l, int k, bool allowHp) {
  final useHp = allowHp && _useMvHp(l[2 * k], l[2 * k + 1]);
  if (!useHp) {
    var row = l[2 * k], col = l[2 * k + 1];
    if ((row & 1) != 0) row += row > 0 ? -1 : 1;
    if ((col & 1) != 0) col += col > 0 ? -1 : 1;
    l[2 * k] = row;
    l[2 * k + 1] = col;
  }
}

int _modeContext(Vp9Common cm, TileState xd, int bsize, int miRow, int miCol) {
  var counter = 0;
  final tile = xd.tile;
  for (var i = 0; i < 2; ++i) {
    final r = mvRefBlocks[(bsize * 8 + i) * 2];
    final c = mvRefBlocks[(bsize * 8 + i) * 2 + 1];
    if (!(miRow + r < 0 ||
        miCol + c < tile.miColStart ||
        miRow + r >= cm.miRows ||
        miCol + c >= tile.miColEnd)) {
      counter += mode2Counter[cm.miGrid[xd.miOffset + r * cm.miCols + c]!.mode];
    }
  }
  return counterToContext[counter];
}

/// best_sub8x8 for (ref) as (row, col) pairs; [1] starts as invalid_mv.
final Int32List _bestSub8x8 = Int32List(4);
final Int32List _bestRefMvs = Int32List(4);

void _appendSub8x8MvsForIdx(Vp9Common cm, TileState xd, ModeInfo mi, int bMode,
    int block, int ref, int miRow, int miCol) {
  final bmi = mi.bmiMv;
  final best = _bestSub8x8;
  final list = _mvList;
  final refFrame = ref == 0 ? mi.ref0 : mi.ref1;
  int g(int b) => bmi[b * 4 + ref * 2];
  int gc(int b) => bmi[b * 4 + ref * 2 + 1];
  void set(int row, int col) {
    best[ref * 2] = row;
    best[ref * 2 + 1] = col;
  }

  switch (block) {
    case 0:
      final n = _decFindMvRefs(
          cm, xd, bMode, refFrame, mi.sbType, list, miRow, miCol, block);
      set(list[2 * (n - 1)], list[2 * (n - 1) + 1]);
    case 1:
    case 2:
      if (bMode == nearestMv) {
        set(g(0), gc(0));
      } else {
        _decFindMvRefs(
            cm, xd, bMode, refFrame, mi.sbType, list, miRow, miCol, block);
        set(0, 0);
        for (var n = 0; n < 2; ++n) {
          if (g(0) != list[2 * n] || gc(0) != list[2 * n + 1]) {
            set(list[2 * n], list[2 * n + 1]);
            break;
          }
        }
      }
    case 3:
      if (bMode == nearestMv) {
        set(g(2), gc(2));
      } else {
        set(0, 0);
        if (g(2) != g(1) || gc(2) != gc(1)) {
          set(g(1), gc(1));
          break;
        }
        if (g(2) != g(0) || gc(2) != gc(0)) {
          set(g(0), gc(0));
          break;
        }
        _decFindMvRefs(
            cm, xd, bMode, refFrame, mi.sbType, list, miRow, miCol, block);
        for (var n = 0; n < 2; ++n) {
          if (g(2) != list[2 * n] || gc(2) != list[2 * n + 1]) {
            set(list[2 * n], list[2 * n + 1]);
            break;
          }
        }
      }
  }
}

/// assign_mv into `dst[dstOff..]` (row, col per ref).
bool _assignMv(Vp9Common cm, TileState xd, int mode, Int32List dst, int dstOff,
    Int32List refMv, Int32List nearNearest, bool isCompound, BoolReader r) {
  switch (mode) {
    case newMv:
      var ok = true;
      for (var i = 0; i < 1 + (isCompound ? 1 : 0); ++i) {
        final valid = _readMv(r, dst, dstOff + 2 * i, refMv[2 * i],
            refMv[2 * i + 1], cm.fc, xd.counts, cm.allowHighPrecisionMv);
        ok = ok && valid;
      }
      return ok;
    case nearMv:
    case nearestMv:
      for (var k = 0; k < 4; k++) {
        dst[dstOff + k] = nearNearest[k];
      }
      return true;
    case zeroMv:
      for (var k = 0; k < 4; k++) {
        dst[dstOff + k] = 0;
      }
      return true;
    default:
      return false;
  }
}

void _readRefFrames(
    Vp9Common cm, TileState xd, BoolReader r, ModeInfo mi, int segmentId) {
  final fc = cm.fc;
  final counts = xd.counts;
  if (cm.seg.active(segmentId, segLvlRefFrame)) {
    mi.ref0 = cm.seg.data(segmentId, segLvlRefFrame);
    mi.ref1 = noRefFrame;
    return;
  }
  var mode = cm.referenceMode;
  if (mode == referenceModeSelect) {
    final ctx = _referenceModeContext(cm, xd);
    mode = r.read(fc[fcCompInterProb + ctx]);
    counts?.compInter[ctx * 2 + mode]++;
  }
  if (mode == compoundReference) {
    final idx = cm.refFrameSignBias[cm.compFixedRef];
    final ctx = _compRefContext(cm, xd);
    final bit = r.read(fc[fcCompRefProb + ctx]);
    counts?.compRef[ctx * 2 + bit]++;
    if (idx == 0) {
      mi.ref0 = cm.compFixedRef;
      mi.ref1 = cm.compVarRef[bit];
    } else {
      mi.ref1 = cm.compFixedRef;
      mi.ref0 = cm.compVarRef[bit];
    }
  } else {
    final ctx0 = _singleRefP1Context(xd);
    final bit0 = r.read(fc[fcSingleRefProb + ctx0 * 2]);
    counts?.singleRef[(ctx0 * 2 + 0) * 2 + bit0]++;
    if (bit0 != 0) {
      final ctx1 = _singleRefP2Context(xd);
      final bit1 = r.read(fc[fcSingleRefProb + ctx1 * 2 + 1]);
      counts?.singleRef[(ctx1 * 2 + 1) * 2 + bit1]++;
      mi.ref0 = bit1 != 0 ? altrefFrame : goldenFrame;
    } else {
      mi.ref0 = lastFrame;
    }
    mi.ref1 = noRefFrame;
  }
}

void _readIntraBlockModeInfo(
    Vp9Common cm, TileState xd, ModeInfo mi, BoolReader r) {
  final fc = cm.fc;
  final counts = xd.counts;
  final bm = mi.bmiMode;
  switch (mi.sbType) {
    case block4x4:
      for (var i = 0; i < 4; ++i) {
        bm[i] = _readIntraModeY(r, fc, counts, 0);
      }
      mi.mode = bm[3];
    case block4x8:
      bm[0] = bm[2] = _readIntraModeY(r, fc, counts, 0);
      bm[1] = bm[3] = mi.mode = _readIntraModeY(r, fc, counts, 0);
    case block8x4:
      bm[0] = bm[1] = _readIntraModeY(r, fc, counts, 0);
      bm[2] = bm[3] = mi.mode = _readIntraModeY(r, fc, counts, 0);
    default:
      mi.mode = _readIntraModeY(r, fc, counts, sizeGroupLookup[mi.sbType]);
  }
  mi.uvMode = _readIntraModeUv(r, fc, counts, mi.mode);
  mi.interpFilter = switchableFilters;
  mi.ref0 = intraFrame;
  mi.ref1 = noRefFrame;
}

void _readInterBlockModeInfo(Vp9Common cm, TileState xd, ModeInfo mi, int miRow,
    int miCol, BoolReader r) {
  final bsize = mi.sbType;
  final allowHp = cm.allowHighPrecisionMv;
  final bestRefMvs = _bestRefMvs..fillRange(0, 4, 0);
  _readRefFrames(cm, xd, r, mi, mi.segmentId);
  final isCompound = mi.hasSecondRef;
  final interModeCtx = _modeContext(cm, xd, bsize, miRow, miCol);

  if (cm.seg.active(mi.segmentId, segLvlSkip)) {
    mi.mode = zeroMv;
    if (bsize < block8x8) {
      vp9Error('Invalid usage of segment feature on small blocks');
    }
  } else if (bsize >= block8x8) {
    mi.mode = _readInterMode(r, cm.fc, xd.counts, interModeCtx);
  }

  if (cm.interpFilter == switchable) {
    final ctx = _switchableInterpContext(xd);
    final t = r.readTree(
        switchableInterpTree, cm.fc, fcSwitchableInterpProb + ctx * 2);
    xd.counts?.switchableInterp[ctx * 3 + t]++;
    mi.interpFilter = t;
  } else {
    mi.interpFilter = cm.interpFilter;
  }

  final nRefs = isCompound ? 2 : 1;
  if (bsize < block8x8) {
    final num4x4W = 1 << xd.bmodeBlocksWl;
    final num4x4H = 1 << xd.bmodeBlocksHl;
    var bMode = 0;
    var gotMvRefsForNew = false;
    final best = _bestSub8x8;
    best[2] = -32768;
    best[3] = -32768;
    final bmi = mi.bmiMv;
    for (var idy = 0; idy < 2; idy += num4x4H) {
      for (var idx = 0; idx < 2; idx += num4x4W) {
        final j = idy * 2 + idx;
        bMode = _readInterMode(r, cm.fc, xd.counts, interModeCtx);
        if (bMode == nearestMv || bMode == nearMv) {
          for (var ref = 0; ref < nRefs; ++ref) {
            _appendSub8x8MvsForIdx(cm, xd, mi, bMode, j, ref, miRow, miCol);
          }
        } else if (bMode == newMv && !gotMvRefsForNew) {
          for (var ref = 0; ref < nRefs; ++ref) {
            final frame = ref == 0 ? mi.ref0 : mi.ref1;
            _decFindMvRefs(
                cm, xd, newMv, frame, bsize, _tmpMvs, miRow, miCol, -1);
            _lowerMvPrecision(_tmpMvs, 0, allowHp);
            bestRefMvs[2 * ref] = _tmpMvs[0];
            bestRefMvs[2 * ref + 1] = _tmpMvs[1];
            gotMvRefsForNew = true;
          }
        }
        if (!_assignMv(
            cm, xd, bMode, bmi, j * 4, bestRefMvs, best, isCompound, r)) {
          vp9Error('Invalid motion vector');
        }
        if (num4x4H == 2) {
          bmi.setRange((j + 2) * 4, (j + 3) * 4, bmi, j * 4);
          mi.bmiMode[j + 2] = mi.bmiMode[j];
        }
        if (num4x4W == 2) {
          bmi.setRange((j + 1) * 4, (j + 2) * 4, bmi, j * 4);
          mi.bmiMode[j + 1] = mi.bmiMode[j];
        }
      }
    }
    mi.mode = bMode;
    mi.mv.setRange(0, 4, bmi, 12);
  } else {
    if (mi.mode != zeroMv) {
      for (var ref = 0; ref < nRefs; ++ref) {
        final frame = ref == 0 ? mi.ref0 : mi.ref1;
        final n = _decFindMvRefs(
            cm, xd, mi.mode, frame, bsize, _tmpMvs, miRow, miCol, -1);
        _lowerMvPrecision(_tmpMvs, n - 1, allowHp);
        bestRefMvs[2 * ref] = _tmpMvs[2 * (n - 1)];
        bestRefMvs[2 * ref + 1] = _tmpMvs[2 * (n - 1) + 1];
      }
    }
    if (!_assignMv(
        cm, xd, mi.mode, mi.mv, 0, bestRefMvs, bestRefMvs, isCompound, r)) {
      vp9Error('Invalid motion vector');
    }
  }
}

void _readInterFrameModeInfo(Vp9Common cm, TileState xd, ModeInfo mi, int miRow,
    int miCol, BoolReader r, int xMis, int yMis) {
  mi.segmentId = _readInterSegmentId(cm, xd, mi, miRow, miCol, r, xMis, yMis);
  mi.skip = _readSkip(cm, xd, mi.segmentId, r);
  final int interBlock;
  if (cm.seg.active(mi.segmentId, segLvlRefFrame)) {
    interBlock =
        cm.seg.data(mi.segmentId, segLvlRefFrame) != intraFrame ? 1 : 0;
  } else {
    final ctx = _intraInterContext(xd);
    interBlock = r.read(cm.fc[fcIntraInterProb + ctx]);
    xd.counts?.intraInter[ctx * 2 + interBlock]++;
  }
  mi.txSize = _readTxSize(cm, xd, mi, mi.skip == 0 || interBlock == 0, r);
  if (interBlock != 0) {
    _readInterBlockModeInfo(cm, xd, mi, miRow, miCol, r);
  } else {
    _readIntraBlockModeInfo(cm, xd, mi, r);
  }
}

/// vp9_read_mode_info.
void readModeInfo(Vp9Common cm, TileState xd, ModeInfo mi, int miRow, int miCol,
    int xMis, int yMis) {
  final r = xd.reader;
  if (cm.frameIsIntraOnly) {
    _readIntraFrameModeInfo(cm, xd, mi, miRow, miCol, r, xMis, yMis);
  } else {
    _readInterFrameModeInfo(cm, xd, mi, miRow, miCol, r, xMis, yMis);
    final mvs = cm.curFrame.mvs!;
    var o = (miRow * cm.miCols + miCol) * 6;
    final r0 = mi.ref0, r1 = mi.ref1;
    final m = mi.mv;
    for (var h = 0; h < yMis; ++h) {
      var p = o;
      for (var w = 0; w < xMis; ++w) {
        mvs[p] = r0;
        mvs[p + 1] = r1;
        mvs[p + 2] = m[0];
        mvs[p + 3] = m[1];
        mvs[p + 4] = m[2];
        mvs[p + 5] = m[3];
        p += 6;
      }
      o += cm.miCols * 6;
    }
  }
}
