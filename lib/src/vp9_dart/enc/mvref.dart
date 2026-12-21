part of '../encoder.dart';

/// MV_BORDER (16 pels in 1/8 units) and LEFT_TOP_MARGIN /
/// RIGHT_BOTTOM_MARGIN of vp9_mvref_common.h.
const int _mvBorder = 16 << 3;
const int _refMvMargin = (_encBorder - _interpExtend) << 3;

/// Motion vector reference search: vp9/common/vp9_mvref_common.c and
/// mv_refs_rt (vp9_pickmode.c).
extension _MvRef on _Enc {
  /// is_inside for candidate [i] of [bsize].
  bool _mvRefInside(int bsize, int i, int miRow, int miCol) {
    final r = mvRefBlocks[(bsize * 8 + i) * 2];
    final c = mvRefBlocks[(bsize * 8 + i) * 2 + 1];
    return !(miRow + r < 0 ||
        miCol + c < x.tile.miColStart ||
        miRow + r >= cm.miRows ||
        miCol + c >= x.tile.miColEnd);
  }

  ModeInfo _mvRefCand(int bsize, int i) {
    final r = mvRefBlocks[(bsize * 8 + i) * 2];
    final c = mvRefBlocks[(bsize * 8 + i) * 2 + 1];
    return miGrid[x.miIdx + r * miStride + c]!;
  }

  /// find_mv_refs_idx with block == -1 (vp9_find_mv_refs) when [rt] is
  /// false, or mv_refs_rt when [rt] is true (returns const_motion). The
  /// candidates go to `mbmi_ext->ref_mvs[refFrame]`.
  int _findMvRefs(int refFrame, int miRow, int miCol, {bool rt = false}) {
    final mi = x.mi;
    final bsize = mi.sbType;
    final signBias = cm.refFrameSignBias;
    final list = x.mbmiExt.refMvs;
    final lo = refFrame * 4;
    var refmvCount = 0;
    var differentRefFound = false;
    var contextCounter = 0;
    var constMotion = 0;
    final prevMvs = (!rt && cm.usePrevFrameMvs) ? cm.prevFrame!.mvs : null;
    final prevOff = (miRow * cm.miCols + miCol) * 6;
    list.fillRange(lo, lo + 4, 0);

    // ADD_MV_REF_LIST: true when done.
    bool add(int row, int col) {
      if (refmvCount != 0) {
        if (row != list[lo] || col != list[lo + 1]) {
          list[lo + 2] = row;
          list[lo + 3] = col;
          return true;
        }
        return false;
      }
      list[lo] = row;
      list[lo + 1] = col;
      refmvCount++;
      return false;
    }

    bool addScaled(ModeInfo c, int which) {
      final r = which == 0 ? c.ref0 : c.ref1;
      var row = c.mv[2 * which], col = c.mv[2 * which + 1];
      if (signBias[r] != signBias[refFrame]) {
        row = (-row).toSigned(16);
        col = (-col).toSigned(16);
      }
      return add(row, col);
    }

    search:
    {
      var i = 0;
      for (; i < 2; ++i) {
        if (_mvRefInside(bsize, i, miRow, miCol)) {
          final c = _mvRefCand(bsize, i);
          contextCounter += mode2Counter[c.mode];
          differentRefFound = true;
          if (c.ref0 == refFrame) {
            if (add(c.mv[0], c.mv[1])) break search;
          } else if (!rt && c.ref1 == refFrame) {
            if (add(c.mv[2], c.mv[3])) break search;
          }
        }
      }
      if (rt) constMotion = 1;
      for (; i < 8 && (!rt || refmvCount == 0); ++i) {
        if (_mvRefInside(bsize, i, miRow, miCol)) {
          final c = _mvRefCand(bsize, i);
          differentRefFound = true;
          if (c.ref0 == refFrame) {
            if (add(c.mv[0], c.mv[1])) break search;
          } else if (!rt && c.ref1 == refFrame) {
            if (add(c.mv[2], c.mv[3])) break search;
          }
        }
      }
      if (prevMvs != null) {
        if (prevMvs[prevOff] == refFrame) {
          if (add(prevMvs[prevOff + 2], prevMvs[prevOff + 3])) break search;
        } else if (prevMvs[prevOff + 1] == refFrame) {
          if (add(prevMvs[prevOff + 4], prevMvs[prevOff + 5])) break search;
        }
      }
      if (differentRefFound && (!rt || refmvCount == 0)) {
        for (i = 0; i < 8; ++i) {
          if (_mvRefInside(bsize, i, miRow, miCol)) {
            final c = _mvRefCand(bsize, i);
            if (c.isInter) {
              if (c.ref0 != refFrame) {
                if (addScaled(c, 0)) break search;
              }
              if (c.hasSecondRef &&
                  c.ref1 != refFrame &&
                  (c.mv[2] != c.mv[0] || c.mv[3] != c.mv[1])) {
                if (addScaled(c, 1)) break search;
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
            row = (-row).toSigned(16);
            col = (-col).toSigned(16);
          }
          if (add(row, col)) break search;
        }
        if (r1 > intraFrame &&
            r1 != refFrame &&
            (prevMvs[prevOff + 4] != prevMvs[prevOff + 2] ||
                prevMvs[prevOff + 5] != prevMvs[prevOff + 3])) {
          var row = prevMvs[prevOff + 4], col = prevMvs[prevOff + 5];
          if (signBias[r1] != signBias[refFrame]) {
            row = (-row).toSigned(16);
            col = (-col).toSigned(16);
          }
          if (add(row, col)) break search;
        }
      }
    }

    // Done:
    x.mbmiExt.modeContext[refFrame] = counterToContext[contextCounter];
    for (var k = 0; k < 2; ++k) {
      list[lo + 2 * k] = _clampI(list[lo + 2 * k], x.mbToTopEdge - _mvBorder,
          x.mbToBottomEdge + _mvBorder);
      list[lo + 2 * k + 1] = _clampI(list[lo + 2 * k + 1],
          x.mbToLeftEdge - _mvBorder, x.mbToRightEdge + _mvBorder);
    }
    return constMotion;
  }

  /// vp9_find_best_ref_mvs on `ref_mvs[refFrame]`; nearest / near go to
  /// [out] at [nearestOff] and [nearOff] (row, col).
  void _findBestRefMvs(
      int refFrame, Int32List out, int nearestOff, int nearOff) {
    final list = x.mbmiExt.refMvs;
    final lo = refFrame * 4;
    for (var k = 0; k < 2; ++k) {
      var row = list[lo + 2 * k], col = list[lo + 2 * k + 1];
      final useHp =
          cm.allowHighPrecisionMv && _iabs(row) < 64 && _iabs(col) < 64;
      if (!useHp) {
        if ((row & 1) != 0) row += row > 0 ? -1 : 1;
        if ((col & 1) != 0) col += col > 0 ? -1 : 1;
      }
      row = _clampI(
          row, x.mbToTopEdge - _refMvMargin, x.mbToBottomEdge + _refMvMargin);
      col = _clampI(
          col, x.mbToLeftEdge - _refMvMargin, x.mbToRightEdge + _refMvMargin);
      list[lo + 2 * k] = row;
      list[lo + 2 * k + 1] = col;
    }
    out[nearestOff] = list[lo];
    out[nearestOff + 1] = list[lo + 1];
    out[nearOff] = list[lo + 2];
    out[nearOff + 1] = list[lo + 3];
  }
}
