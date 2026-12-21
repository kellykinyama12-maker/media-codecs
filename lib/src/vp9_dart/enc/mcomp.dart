part of '../encoder.dart';

const int _maxMvsearchSteps = 11;
const int _maxFirstStep = 1 << (_maxMvsearchSteps - 1);

/// Pattern-search candidate tables (row, col) of vp9_mcomp.c.
const List<List<int>> _hexCandidates = [
  [-1, -1, 0, -1, 1, -1, 1, 0, 1, 1, 0, 1, -1, 1, -1, 0],
  [-1, -2, 1, -2, 2, 0, 1, 2, -1, 2, -2, 0],
  [-2, -4, 2, -4, 4, 0, 2, 4, -2, 4, -4, 0],
  [-4, -8, 4, -8, 8, 0, 4, 8, -4, 8, -8, 0],
  [-8, -16, 8, -16, 16, 0, 8, 16, -8, 16, -16, 0],
  [-16, -32, 16, -32, 32, 0, 16, 32, -16, 32, -32, 0],
  [-32, -64, 32, -64, 64, 0, 32, 64, -32, 64, -64, 0],
  [-64, -128, 64, -128, 128, 0, 64, 128, -64, 128, -128, 0],
  [-128, -256, 128, -256, 256, 0, 128, 256, -128, 256, -256, 0],
  [-256, -512, 256, -512, 512, 0, 256, 512, -256, 512, -512, 0],
  [-512, -1024, 512, -1024, 1024, 0, 512, 1024, -512, 1024, -1024, 0],
];

const List<List<int>> _bigdiaCandidates = [
  [0, -1, 1, 0, 0, 1, -1, 0],
  [-1, -1, 0, -2, 1, -1, 2, 0, 1, 1, 0, 2, -1, 1, -2, 0],
  [-2, -2, 0, -4, 2, -2, 4, 0, 2, 2, 0, 4, -2, 2, -4, 0],
  [-4, -4, 0, -8, 4, -4, 8, 0, 4, 4, 0, 8, -4, 4, -8, 0],
  [-8, -8, 0, -16, 8, -8, 16, 0, 8, 8, 0, 16, -8, 8, -16, 0],
  [-16, -16, 0, -32, 16, -16, 32, 0, 16, 16, 0, 32, -16, 16, -32, 0],
  [-32, -32, 0, -64, 32, -32, 64, 0, 32, 32, 0, 64, -32, 32, -64, 0],
  [-64, -64, 0, -128, 64, -64, 128, 0, 64, 64, 0, 128, -64, 64, -128, 0],
  [
    -128, -128, 0, -256, 128, -128, 256, 0, 128, 128, 0, 256, -128, 128, //
    -256, 0,
  ],
  [
    -256, -256, 0, -512, 256, -256, 512, 0, 256, 256, 0, 512, -256, 256, //
    -512, 0,
  ],
  [
    -512, -512, 0, -1024, 512, -512, 1024, 0, 512, 512, 0, 1024, -512, 512, //
    -1024, 0,
  ],
];

/// search_step_table (row, col).
const List<int> _searchStepTable = [
  0, -4, 0, 4, -4, 0, 4, 0, //
  0, -2, 0, 2, -2, 0, 2, 0,
  0, -1, 0, 1, -1, 0, 1, 0,
];

/// Motion search outputs: the MV of the last search (row, col), plus the
/// sse of the last sub-pixel search.
int _bestMvRow = 0, _bestMvCol = 0;
int _subpelSse = 0;

/// Motion search: vp9/encoder/vp9_mcomp.c (the searches the real-time path
/// uses).
extension _Mcomp on _Enc {
  /// vp9_set_mv_search_range.
  void _setMvSearchRange(_MvLimits l, int mvRow, int mvCol) {
    var colMin = (mvCol >> 3) - _maxFullPelVal + ((mvCol & 7) != 0 ? 1 : 0);
    var rowMin = (mvRow >> 3) - _maxFullPelVal + ((mvRow & 7) != 0 ? 1 : 0);
    var colMax = (mvCol >> 3) + _maxFullPelVal;
    var rowMax = (mvRow >> 3) + _maxFullPelVal;
    colMin = _imax(colMin, (_mvLow >> 3) + 1);
    rowMin = _imax(rowMin, (_mvLow >> 3) + 1);
    colMax = _imin(colMax, (_mvUpp >> 3) - 1);
    rowMax = _imin(rowMax, (_mvUpp >> 3) - 1);
    if (l.colMin < colMin) l.colMin = colMin;
    if (l.colMax > colMax) l.colMax = colMax;
    if (l.rowMin < rowMin) l.rowMin = rowMin;
    if (l.rowMax > rowMax) l.rowMax = rowMax;
  }

  /// vp9_set_subpel_mv_search_range.
  void _setSubpelMvSearchRange(
      _MvLimits out, _MvLimits umv, int refRow, int refCol) {
    out.colMin = _imax(umv.colMin * 8, refCol - _maxFullPelVal * 8);
    out.colMax = _imin(umv.colMax * 8, refCol + _maxFullPelVal * 8);
    out.rowMin = _imax(umv.rowMin * 8, refRow - _maxFullPelVal * 8);
    out.rowMax = _imin(umv.rowMax * 8, refRow + _maxFullPelVal * 8);
    out.colMin = _imax(_mvLow + 1, out.colMin);
    out.colMax = _imin(_mvUpp - 1, out.colMax);
    out.rowMin = _imax(_mvLow + 1, out.rowMin);
    out.rowMax = _imin(_mvUpp - 1, out.rowMax);
  }

  /// mv_cost with x->mvcost.
  int _mvCost(int dRow, int dCol) {
    final t = cm.allowHighPrecisionMv ? nmvcostHp : nmvcost;
    return nmvjointcost[_mvJoint(dRow, dCol)] +
        t[0][_mvMax + dRow] +
        t[1][_mvMax + dCol];
  }

  /// vp9_mv_bit_cost.
  int _mvBitCost(int row, int col, int refRow, int refCol, int weight) =>
      (_mvCost(row - refRow, col - refCol) * weight + 64) >> 7;

  /// mv_err_cost.
  int _mvErrCost(int row, int col, int refRow, int refCol, int errorPerBit) {
    const shift = _rddivBits + _probCostShift - _rdEpbShift + 4;
    return (_mvCost(row - refRow, col - refCol) * errorPerBit +
            (1 << (shift - 1))) >>
        shift;
  }

  /// mvsad_err_cost.
  int _mvsadErrCost(int row, int col, int refRow, int refCol, int sadPerBit) {
    final dRow = row - refRow, dCol = col - refCol;
    final c = nmvjointsadcost[_mvJoint(dRow, dCol)] +
        nmvsadcost[_mvMax + dRow] +
        nmvsadcost[_mvMax + dCol];
    return (((c * sadPerBit) & 0xffffffff) + 256) >> 9;
  }

  /// fn_ptr[bsize].sdf between `x.planes[0].src` and a pre buffer offset.
  int _sad(int bsize, int preOff) {
    final s = x.planes[0].src, p = x.planes[0].pre[0];
    return vpxSad(s.buf, s.off, s.stride, p.buf, preOff, p.stride,
        4 * num4x4BlocksWideLookup[bsize], 4 * num4x4BlocksHighLookup[bsize]);
  }

  /// sdf for arbitrary buffers.
  int _sdf(int bsize, _Buf2d a, _Buf2d b) => vpxSad(
      a.buf,
      a.off,
      a.stride,
      b.buf,
      b.off,
      b.stride,
      4 * num4x4BlocksWideLookup[bsize],
      4 * num4x4BlocksHighLookup[bsize]);

  /// fn_ptr[bsize].vf of src vs pre at full-pel (row, col).
  int _varAt(int bsize, int row, int col) {
    final s = x.planes[0].src, p = x.planes[0].pre[0];
    return vpxVariance(
        s.buf,
        s.off,
        s.stride,
        p.buf,
        p.off + row * p.stride + col,
        p.stride,
        4 * num4x4BlocksWideLookup[bsize],
        4 * num4x4BlocksHighLookup[bsize]);
  }

  bool _checkBounds(int row, int col, int range) {
    final l = x.mvLimits;
    return (row - range) >= l.rowMin &&
        (row + range) <= l.rowMax &&
        (col - range) >= l.colMin &&
        (col + range) <= l.colMax;
  }

  bool _isMvIn(int row, int col) {
    final l = x.mvLimits;
    return col >= l.colMin &&
        col <= l.colMax &&
        row >= l.rowMin &&
        row <= l.rowMax;
  }

  /// vp9_pattern_search / vp9_pattern_search_sad without a cost list
  /// (do_init_search == 0, use_mvcost == 1). The result goes to
  /// [_bestMvRow] / [_bestMvCol].
  int _patternSearch(int bsize, int refRow, int refCol, int searchParam,
      int sadPerBit, int centerRow, int centerCol, List<List<int>> cands) {
    const searchParamToSteps = [10, 9, 8, 7, 6, 5, 4, 3, 2, 1, 0];
    final p = x.planes[0].pre[0];
    final l = x.mvLimits;
    final fRow = centerRow >> 3, fCol = centerCol >> 3;
    var bestInitS = searchParamToSteps[searchParam];
    refCol = _clampI(refCol, l.colMin, l.colMax);
    refRow = _clampI(refRow, l.rowMin, l.rowMax);
    var br = refRow, bc = refCol;
    var bestsad = _sad(bsize, p.off + br * p.stride + bc) +
        _mvsadErrCost(br, bc, fRow, fCol, sadPerBit);
    var k = -1;
    if (bestInitS != -1) {
      var bestSite = -1;
      var s = bestInitS;
      do {
        // do_init_search == 0: the first scale searches all candidates.
        final cs = cands[s];
        final n = cs.length >> 1;
        if (true) {
          bestSite = -1;
          final inB = _checkBounds(br, bc, 1 << s);
          for (var i = 0; i < n; i++) {
            final r = br + cs[2 * i], c = bc + cs[2 * i + 1];
            if (!inB && !_isMvIn(r, c)) continue;
            var thissad = _sad(bsize, p.off + r * p.stride + c);
            if (thissad < bestsad) {
              thissad += _mvsadErrCost(r, c, fRow, fCol, sadPerBit);
              if (thissad < bestsad) {
                bestsad = thissad;
                bestSite = i;
              }
            }
          }
          if (bestSite == -1) {
            continue;
          } else {
            br += cs[2 * bestSite];
            bc += cs[2 * bestSite + 1];
            k = bestSite;
          }
        }
        do {
          final next = [k == 0 ? n - 1 : k - 1, k, k == n - 1 ? 0 : k + 1];
          bestSite = -1;
          final inB = _checkBounds(br, bc, 1 << s);
          for (var i = 0; i < 3; i++) {
            final r = br + cs[2 * next[i]], c = bc + cs[2 * next[i] + 1];
            if (!inB && !_isMvIn(r, c)) continue;
            var thissad = _sad(bsize, p.off + r * p.stride + c);
            if (thissad < bestsad) {
              thissad += _mvsadErrCost(r, c, fRow, fCol, sadPerBit);
              if (thissad < bestsad) {
                bestsad = thissad;
                bestSite = i;
              }
            }
          }
          if (bestSite != -1) {
            k = next[bestSite];
            br += cs[2 * k];
            bc += cs[2 * k + 1];
          }
        } while (bestSite != -1);
      } while (s-- > 0);
    }
    _bestMvRow = br;
    _bestMvCol = bc;
    return bestsad;
  }

  /// vp9_get_mvpred_var (use_mvcost = 1).
  int _getMvpredVar(int bsize, int row, int col, int centerRow, int centerCol) {
    return _varAt(bsize, row, col) +
        _mvErrCost(row * 8, col * 8, centerRow, centerCol, x.errorperbit);
  }

  /// vp9_diamond_search_sad_c with vp9_init3smotion_compensation sites.
  /// Returns bestsad; the MV goes to [_bestMvRow] / [_bestMvCol] and the
  /// num00 count to [_num00].
  int _diamondSearchSad(int bsize, int refRow, int refCol, int startMvSad,
      int searchParam, int sadPerBit, int centerRow, int centerCol) {
    final p = x.planes[0].pre[0];
    final l = x.mvLimits;
    final fRow = centerRow >> 3, fCol = centerCol >> 3;
    var bestsad = startMvSad;
    var bestSite = -1, lastSite = -1;
    _num00 = 0;
    var bestRow = refRow, bestCol = refCol;
    final totSteps = _maxMvsearchSteps - searchParam;
    var i = 0;
    final siteBase = searchParam * 8;
    final sites = _ss3Sites;
    for (var step = 0; step < totSteps; step++) {
      final sb = siteBase + step * 8;
      final allIn = (bestRow + sites[2 * sb]) > l.rowMin &&
          (bestRow + sites[2 * (sb + 1)]) < l.rowMax &&
          (bestCol + sites[2 * (sb + 2) + 1]) > l.colMin &&
          (bestCol + sites[2 * (sb + 3) + 1]) < l.colMax;
      for (var j = 0; j < 8; j++, i++) {
        final r = bestRow + sites[2 * (sb + j)];
        final c = bestCol + sites[2 * (sb + j) + 1];
        if (!allIn && !_isMvIn(r, c)) continue;
        var thissad = _sad(bsize, p.off + r * p.stride + c);
        if (thissad < bestsad) {
          thissad += _mvsadErrCost(r, c, fRow, fCol, sadPerBit);
          if (thissad < bestsad) {
            bestsad = thissad;
            bestSite = sb + j;
          }
        }
      }
      if (bestSite != lastSite) {
        bestRow += sites[2 * bestSite];
        bestCol += sites[2 * bestSite + 1];
        lastSite = bestSite;
      } else if (bestRow == refRow && bestCol == refCol) {
        _num00++;
      }
    }
    _bestMvRow = bestRow;
    _bestMvCol = bestCol;
    return bestsad;
  }

  /// vp9_refining_search_sad; the MV is updated in [_bestMvRow] /
  /// [_bestMvCol].
  int _refiningSearchSad(int bsize, int refRow, int refCol, int errorPerBit,
      int searchRange, int centerRow, int centerCol) {
    const neighbors = [-1, 0, 0, -1, 0, 1, 1, 0];
    final p = x.planes[0].pre[0];
    final l = x.mvLimits;
    final fRow = centerRow >> 3, fCol = centerCol >> 3;
    var bestSad = _sad(bsize, p.off + refRow * p.stride + refCol) +
        _mvsadErrCost(refRow, refCol, fRow, fCol, errorPerBit);
    for (var i = 0; i < searchRange; i++) {
      var bestSite = -1;
      final allIn = (refRow - 1) > l.rowMin &&
          (refRow + 1) < l.rowMax &&
          (refCol - 1) > l.colMin &&
          (refCol + 1) < l.colMax;
      for (var j = 0; j < 4; ++j) {
        final r = refRow + neighbors[2 * j], c = refCol + neighbors[2 * j + 1];
        if (!allIn && !_isMvIn(r, c)) continue;
        var sad = _sad(bsize, p.off + r * p.stride + c);
        if (sad < bestSad) {
          sad += _mvsadErrCost(r, c, fRow, fCol, errorPerBit);
          if (sad < bestSad) {
            bestSad = sad;
            bestSite = j;
          }
        }
      }
      if (bestSite == -1) break;
      refRow += neighbors[2 * bestSite];
      refCol += neighbors[2 * bestSite + 1];
    }
    _bestMvRow = refRow;
    _bestMvCol = refCol;
    return bestSad;
  }

  /// full_pixel_diamond (no downsampled SAD, no cost list).
  int _fullPixelDiamond(int bsize, int mvpRow, int mvpCol, int stepParam,
      int sadpb, int furtherSteps, bool doRefine, int refRow, int refCol) {
    final l = x.mvLimits;
    final p = x.planes[0].pre[0];
    final s = x.planes[0].src;
    mvpCol = _clampI(mvpCol, l.colMin, l.colMax);
    mvpRow = _clampI(mvpRow, l.rowMin, l.rowMax);
    final bw = 4 * num4x4BlocksWideLookup[bsize];
    final bh = 4 * num4x4BlocksHighLookup[bsize];
    final predOff = p.off + mvpRow * p.stride + mvpCol;
    // sdsf: SAD over every other row, doubled.
    final even = 2 *
        vpxSad(s.buf, s.off, 2 * s.stride, p.buf, predOff, 2 * p.stride, bw,
            bh ~/ 2);
    final odd = 2 *
        vpxSad(s.buf, s.off + s.stride, 2 * s.stride, p.buf, predOff + p.stride,
            2 * p.stride, bw, bh ~/ 2);
    var startMvSad = (even + odd) >> 1;
    startMvSad +=
        _mvsadErrCost(mvpRow, mvpCol, refRow >> 3, refCol >> 3, sadpb);

    var bestsme = _diamondSearchSad(
        bsize, mvpRow, mvpCol, startMvSad, stepParam, sadpb, refRow, refCol);
    var n = _num00;
    var num00 = 0;
    if (bestsme < _intMax) {
      bestsme = _getMvpredVar(bsize, _bestMvRow, _bestMvCol, refRow, refCol);
    }
    var dstRow = _bestMvRow, dstCol = _bestMvCol;
    if (n > furtherSteps) doRefine = false;
    while (n < furtherSteps) {
      ++n;
      if (num00 != 0) {
        num00--;
      } else {
        var thissme = _diamondSearchSad(bsize, mvpRow, mvpCol, startMvSad,
            stepParam + n, sadpb, refRow, refCol);
        num00 = _num00;
        if (thissme < _intMax) {
          thissme =
              _getMvpredVar(bsize, _bestMvRow, _bestMvCol, refRow, refCol);
        }
        if (num00 > furtherSteps - n) doRefine = false;
        if (thissme < bestsme) {
          bestsme = thissme;
          dstRow = _bestMvRow;
          dstCol = _bestMvCol;
        }
      }
    }
    if (doRefine) {
      var thissme =
          _refiningSearchSad(bsize, dstRow, dstCol, sadpb, 8, refRow, refCol);
      if (thissme < _intMax) {
        thissme = _getMvpredVar(bsize, _bestMvRow, _bestMvCol, refRow, refCol);
      }
      if (thissme < bestsme) {
        bestsme = thissme;
        dstRow = _bestMvRow;
        dstCol = _bestMvCol;
      }
    }
    _bestMvRow = dstRow;
    _bestMvCol = dstCol;
    return bestsme;
  }

  /// vp9_full_pixel_search (rd = 0, no cost list). The MV goes to
  /// [_bestMvRow] / [_bestMvCol].
  int _fullPixelSearch(int bsize, int mvpRow, int mvpCol, int stepParam,
      int method, int errorPerBit, int refRow, int refCol) {
    switch (method) {
      case _fastDiamond:
        return _patternSearch(
            bsize,
            mvpRow,
            mvpCol,
            _imax(_maxMvsearchSteps - 2, stepParam),
            errorPerBit,
            refRow,
            refCol,
            _bigdiaCandidates);
      case _fastHex:
        return _patternSearch(
            bsize,
            mvpRow,
            mvpCol,
            _imax(_maxMvsearchSteps - 2, stepParam),
            errorPerBit,
            refRow,
            refCol,
            _hexCandidates);
      case _nstep:
        return _fullPixelDiamond(bsize, mvpRow, mvpCol, stepParam, errorPerBit,
            _maxMvsearchSteps - 1 - stepParam, true, refRow, refCol);
      default:
        throw UnsupportedError('search method $method');
    }
  }

  /// fn_ptr[bsize].svf at a 1/8-pel position (row, col).
  int _svf(int bsize, int r, int c) {
    final s = x.planes[0].src, p = x.planes[0].pre[0];
    final v = vpxSubPixelVariance(
        p.buf,
        p.off + (r >> 3) * p.stride + (c >> 3),
        p.stride,
        c & 7,
        r & 7,
        s.buf,
        s.off,
        s.stride,
        4 * num4x4BlocksWideLookup[bsize],
        4 * num4x4BlocksHighLookup[bsize]);
    return v;
  }

  /// vp9_find_best_sub_pixel_tree (use_accurate_subpel_search == 0, no
  /// second prediction). [bestRow] / [bestCol] are full-pel on entry; the
  /// result (1/8 pel) goes to [_bestMvRow] / [_bestMvCol].
  int _findBestSubPixelTree(
      int bsize,
      int bestRow,
      int bestCol,
      int refRow,
      int refCol,
      bool allowHp,
      int errorPerBit,
      int forcedStop,
      int itersPerStep) {
    final p = x.planes[0].pre[0];
    final s = x.planes[0].src;
    var besterr = _uintMax;
    var br = bestRow * 8, bc = bestCol * 8;
    var hstep = 4;
    var round = 3 - forcedStop;
    final costArray = Int64List(5);
    final lim = _MvLimits();
    _setSubpelMvSearchRange(lim, x.mvLimits, refRow, refCol);
    final minc = lim.colMin, maxc = lim.colMax;
    final minr = lim.rowMin, maxr = lim.rowMax;
    if (!(allowHp && _iabs(refRow) < 64 && _iabs(refCol) < 64)) {
      if (round == 3) round = 2;
    }
    // setup_center_error.
    {
      final v = vpxVariance(
          p.buf,
          p.off + bestRow * p.stride + bestCol,
          p.stride,
          s.buf,
          s.off,
          s.stride,
          4 * num4x4BlocksWideLookup[bsize],
          4 * num4x4BlocksHighLookup[bsize]);
      _subpelSse = varSse;
      besterr =
          (v + _mvErrCost(br, bc, refRow, refCol, errorPerBit)) & 0xffffffff;
    }
    var tr = br, tc = bc;
    var kr = 0, kc = 0;
    var st = 0;
    var bestIdx = -1;

    // CHECK_BETTER.
    int checkBetter(int r, int c) {
      if (c >= minc && c <= maxc && r >= minr && r <= maxr) {
        final thismse = _svf(bsize, r, c);
        final sse = varSse;
        final v = (_mvErrCost(r, c, refRow, refCol, errorPerBit) + thismse) &
            0xffffffff;
        if (v < besterr) {
          besterr = v;
          br = r;
          bc = c;
          _subpelSse = sse;
        }
        return v;
      }
      return _intMax;
    }

    for (var iter = 0; iter < round; ++iter) {
      for (var idx = 0; idx < 4; ++idx) {
        tr = br + _searchStepTable[st + 2 * idx];
        tc = bc + _searchStepTable[st + 2 * idx + 1];
        if (tc >= minc && tc <= maxc && tr >= minr && tr <= maxr) {
          final thismse = _svf(bsize, tr, tc);
          final sse = varSse;
          costArray[idx] =
              (thismse + _mvErrCost(tr, tc, refRow, refCol, errorPerBit)) &
                  0xffffffff;
          if (costArray[idx] < besterr) {
            bestIdx = idx;
            besterr = costArray[idx];
            _subpelSse = sse;
          }
        } else {
          costArray[idx] = _uintMax;
        }
      }
      kc = costArray[0] <= costArray[1] ? -hstep : hstep;
      kr = costArray[2] <= costArray[3] ? -hstep : hstep;
      tc = bc + kc;
      tr = br + kr;
      if (tc >= minc && tc <= maxc && tr >= minr && tr <= maxr) {
        final thismse = _svf(bsize, tr, tc);
        final sse = varSse;
        costArray[4] =
            (thismse + _mvErrCost(tr, tc, refRow, refCol, errorPerBit)) &
                0xffffffff;
        if (costArray[4] < besterr) {
          bestIdx = 4;
          besterr = costArray[4];
          _subpelSse = sse;
        }
      } else {
        costArray[4] = _uintMax;
      }
      if (bestIdx < 4 && bestIdx >= 0) {
        br += _searchStepTable[st + 2 * bestIdx];
        bc += _searchStepTable[st + 2 * bestIdx + 1];
      } else if (bestIdx == 4) {
        br = tr;
        bc = tc;
      }
      if (itersPerStep > 0 && bestIdx != -1) {
        final br0 = br, bc0 = bc;
        if (tr == br && tc != bc) {
          kc = bc - tc;
          if (itersPerStep == 1) checkBetter(br0, bc0 + kc);
        } else if (tr != br && tc == bc) {
          kr = br - tr;
          if (itersPerStep == 1) checkBetter(br0 + kr, bc0);
        }
        if (itersPerStep > 1) {
          checkBetter(br0 + kr, bc0);
          checkBetter(br0, bc0 + kc);
          if (br0 != br || bc0 != bc) checkBetter(br0 + kr, bc0 + kc);
        }
      }
      st += 8;
      hstep >>= 1;
      bestIdx = -1;
    }
    _bestMvRow = br;
    _bestMvCol = bc;
    return besterr;
  }

  /// vector_match.
  int _vectorMatch(Int16List ref, Int16List src, int bwl) {
    var bestSad = _intMax;
    var offset = 0;
    final bw = 4 << bwl;
    for (var d = 0; d <= bw; d += 16) {
      final thisSad = vpxVectorVar(ref, d, src, 0, bwl);
      if (thisSad < bestSad) {
        bestSad = thisSad;
        offset = d;
      }
    }
    var center = offset;
    for (final step in const [8, 4, 2, 1]) {
      for (var d = -step; d <= step; d += 2 * step) {
        final thisPos = offset + d;
        if (thisPos < 0 || thisPos > bw) continue;
        final thisSad = vpxVectorVar(ref, thisPos, src, 0, bwl);
        if (thisSad < bestSad) {
          bestSad = thisSad;
          center = thisPos;
        }
      }
      offset = center;
    }
    return center - (bw >> 1);
  }

  /// vp9_int_pro_motion_estimation: the MV goes to `xd->mi[0]->mv[0]`.
  int _intProMotionEstimation(
      int bsize, int miRow, int miCol, int refMvRow, int refMvCol) {
    final mi = x.mi;
    final hbuf = Int16List(128), vbuf = Int16List(128);
    final srcHbuf = Int16List(64), srcVbuf = Int16List(64);
    final bw = 4 << bWidthLog2Lookup[bsize];
    final bh = 4 << bHeightLog2Lookup[bsize];
    final searchWidth = bw << 1;
    final searchHeight = bh << 1;
    final src = x.planes[0].src;
    final pre = x.planes[0].pre[0];
    final srcStride = src.stride, refStride = pre.stride;
    final normFactor = 3 + (bw >> 5);
    var refBuf = pre.off - (bw >> 1);
    for (var idx = 0; idx < searchWidth; idx += 16) {
      vpxIntProRow(hbuf, idx, pre.buf, refBuf, refStride, bh);
      refBuf += 16;
    }
    refBuf = pre.off - (bh >> 1) * refStride;
    for (var idx = 0; idx < searchHeight; ++idx) {
      vbuf[idx] = vpxIntProCol(pre.buf, refBuf, bw) >> normFactor;
      refBuf += refStride;
    }
    for (var idx = 0; idx < bw; idx += 16) {
      vpxIntProRow(srcHbuf, idx, src.buf, src.off + idx, srcStride, bh);
    }
    var srcBuf = src.off;
    for (var idx = 0; idx < bh; ++idx) {
      srcVbuf[idx] = vpxIntProCol(src.buf, srcBuf, bw) >> normFactor;
      srcBuf += srcStride;
    }
    var mvCol = _vectorMatch(hbuf, srcHbuf, bWidthLog2Lookup[bsize]);
    var mvRow = _vectorMatch(vbuf, srcVbuf, bHeightLog2Lookup[bsize]);
    var thisRow = mvRow, thisCol = mvCol;
    final w = 4 * num4x4BlocksWideLookup[bsize];
    final h = 4 * num4x4BlocksHighLookup[bsize];
    int sadAt(int r, int c) => vpxSad(src.buf, src.off, srcStride, pre.buf,
        pre.off + r * refStride + c, refStride, w, h);
    var bestSad = sadAt(thisRow, thisCol);
    final thisSad = [
      sadAt(thisRow - 1, thisCol),
      sadAt(thisRow, thisCol - 1),
      sadAt(thisRow, thisCol + 1),
      sadAt(thisRow + 1, thisCol),
    ];
    const searchPos = [-1, 0, 0, -1, 0, 1, 1, 0];
    for (var idx = 0; idx < 4; ++idx) {
      if (thisSad[idx] < bestSad) {
        bestSad = thisSad[idx];
        mvRow = searchPos[2 * idx] + thisRow;
        mvCol = searchPos[2 * idx + 1] + thisCol;
      }
    }
    if (thisSad[0] < thisSad[3]) {
      thisRow -= 1;
    } else {
      thisRow += 1;
    }
    if (thisSad[1] < thisSad[2]) {
      thisCol -= 1;
    } else {
      thisCol += 1;
    }
    final tmpSad = sadAt(thisRow, thisCol);
    if (bestSad > tmpSad) {
      mvRow = thisRow;
      mvCol = thisCol;
      bestSad = tmpSad;
    }
    mvRow *= 8;
    mvCol *= 8;
    final lim = _MvLimits();
    _setSubpelMvSearchRange(lim, x.mvLimits, refMvRow, refMvCol);
    mi.mv[1] = _clampI(mvCol, lim.colMin, lim.colMax);
    mi.mv[0] = _clampI(mvRow, lim.rowMin, lim.rowMax);
    return bestSad;
  }
}

/// num00 of the last [_Mcomp._diamondSearchSad].
int _num00 = 0;

/// vp9_init3smotion_compensation search sites (row, col), 8 per step.
final Int32List _ss3Sites = () {
  final out = Int32List(2 * 8 * _maxMvsearchSteps);
  var n = 0;
  for (var len = _maxFirstStep; len > 0; len ~/= 2) {
    final s = [
      -len, 0, len, 0, 0, -len, 0, len, //
      -len, -len, -len, len, len, -len, len, len,
    ];
    for (var i = 0; i < 16; i++) {
      out[n++] = s[i];
    }
  }
  return out;
}();
