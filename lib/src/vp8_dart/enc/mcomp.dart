part of '../encoder.dart';

// Motion search: port of the parts of vp8/encoder/mcomp.c used by the
// real-time path (16x16 blocks only), plus vp8_build_component_cost_table
// from encodemv.c.

const List<int> _hexRow = [-1, 1, 2, 1, -1, -2];
const List<int> _hexCol = [-2, -2, 0, 2, 2, 0];
const List<int> _nbrRow = [0, -1, 1, 0];
const List<int> _nbrCol = [-1, 0, 0, 1];
// next_chkpts[6][3] as {row, col}.
const List<int> _nextChkRow = [
  -2, -1, 1, -1, 1, 2, 1, 2, 1, 2, 1, -1, 1, -1, -2, -1, -2, -1, //
];
const List<int> _nextChkCol = [
  0, -2, -2, -2, -2, 0, -2, 0, 2, 0, 2, 2, 2, 2, 0, 2, 0, -2, //
];

extension _Mcomp on _Enc {
  /// vp8_mv_bit_cost.
  int mvBitCost(int mvRow, int mvCol, int refRow, int refCol, int weight) {
    final r = _clampInt((mvRow - refRow) >> 1, 0, _mvVals);
    final c = _clampInt((mvCol - refCol) >> 1, 0, _mvVals);
    final rc = rdCosts;
    return ((rc[_rcMvcost0 + _mvMax + 1 + r] +
                rc[_rcMvcost1 + _mvMax + 1 + c]) *
            weight) >>
        7;
  }

  int _mvErrCost(int mvRow, int mvCol, int refRow, int refCol, int epb) {
    final r = _clampInt((mvRow - refRow) >> 1, 0, _mvVals);
    final c = _clampInt((mvCol - refCol) >> 1, 0, _mvVals);
    final rc = rdCosts;
    return ((rc[_rcMvcost0 + _mvMax + 1 + r] +
                    rc[_rcMvcost1 + _mvMax + 1 + c]) *
                epb +
            128) >>
        8;
  }

  int _mvsadErrCost(int mvRow, int mvCol, int refRow, int refCol, int spb) {
    final rc = rdCosts;
    return ((rc[_rcMvsadcost0 + _mvfpMax + 1 + (mvRow - refRow)] +
                    rc[_rcMvsadcost1 + _mvfpMax + 1 + (mvCol - refCol)]) *
                spb +
            128) >>
        8;
  }

  /// vp8_init3smotion_compensation (8 sites per step) and
  /// vp8_init_dsmotion_compensation (4 sites per step).
  void initMotionCompensation(bool threeStep, int stride) {
    var n = 0;
    void site(int row, int col) {
      ssRow[n] = row;
      ssCol[n] = col;
      ssOffset[n] = row * stride + col;
      n++;
    }

    site(0, 0);
    for (var len = _maxFirstStep; len > 0; len ~/= 2) {
      site(-len, 0);
      site(len, 0);
      site(0, -len);
      site(0, len);
      if (threeStep) {
        site(-len, -len);
        site(-len, len);
        site(len, -len);
        site(len, len);
      }
    }
    ssCount = n;
    searchesPerStep = threeStep ? 8 : 4;
  }

  /// vp8_build_component_cost_table.
  void buildComponentCostTable(Uint8List mvc, bool row, bool col) {
    final rc = rdCosts;
    for (var comp = 0; comp < 2; comp++) {
      if (!(comp == 0 ? row : col)) continue;
      final p = comp * 19;
      final base = (comp == 0 ? _rcMvcost0 : _rcMvcost1) + _mvMax + 1;
      rc[base] = _costMvComponent(0, mvc, p);
      final sign0 = _probCost[mvc[p + 1]];
      final sign1 = _probCost[255 - mvc[p + 1]];
      for (var i = 1; i <= _mvMax; ++i) {
        final cost = _costMvComponent(i, mvc, p);
        rc[base + i] = cost + sign0;
        rc[base - i] = cost + sign1;
      }
    }
  }

  static int _costMvComponent(int x, Uint8List mvc, int p) {
    int cost;
    if (x < 8) {
      cost = _probCost[mvc[p]] + _treedCost(_smallMvTree, mvc, p + 2, x, 3);
      if (x == 0) return cost;
    } else {
      cost = _probCost[255 - mvc[p]];
      for (var i = 0; i < 3; i++) {
        cost += _costBit(mvc[p + 9 + i], (x >> i) & 1);
      }
      for (var i = _mvlongWidth - 1; i > 3; i--) {
        cost += _costBit(mvc[p + 9 + i], (x >> i) & 1);
      }
      if ((x & 0xFFF0) != 0) cost += _costBit(mvc[p + 9 + 3], (x >> 3) & 1);
    }
    return cost;
  }

  // ---- sub-pixel refinement -------------------------------------------

  int _svf(int off, int xo, int yo) =>
      subPixelVariance(preBd, off, preStride, xo, yo, thismb, 0, 16, 16, 16);

  /// vp8_find_best_sub_pixel_step_iteratively. [dMvRow]/[dMvCol] hold the
  /// full-pel start and receive the result; the distortion and sse go to
  /// [subpelDistortion] / [subpelSse].
  int findBestSubPixelStepIteratively(int refRow, int refCol, int epb) {
    final rr = refRow >> 1, rc = refCol >> 1;
    var br = dMvRow * 4, bc = dMvCol * 4;
    var tr = br, tc = bc;
    var left = 0, right = 0, up = 0, down = 0, diag = 0;
    final minc =
        math.max(mvColMin * 4, (refCol >> 1) - ((1 << _mvlongWidth) - 1));
    final maxc =
        math.min(mvColMax * 4, (refCol >> 1) + ((1 << _mvlongWidth) - 1));
    final minr =
        math.max(mvRowMin * 4, (refRow >> 1) - ((1 << _mvlongWidth) - 1));
    final maxr =
        math.min(mvRowMax * 4, (refRow >> 1) + ((1 << _mvlongWidth) - 1));
    final yStride = preStride;
    final base = preYOff;
    final costs = rdCosts;
    final c0 = _rcMvcost0 + _mvMax + 1, c1 = _rcMvcost1 + _mvMax + 1;

    final y = base + dMvRow * yStride + dMvCol;
    dMvRow = _clampInt(dMvRow * 8, _shrtMin, _shrtMax);
    dMvCol = _clampInt(dMvCol * 8, _shrtMin, _shrtMax);

    var besterr = variance(thismb, 0, 16, preBuf, y, yStride, 16, 16);
    subpelSse = lastSse;
    subpelDistortion = besterr;
    besterr += _mvErrCost(dMvRow, dMvCol, refRow, refCol, epb);

    int check(int r, int c) {
      if (c >= minc && c <= maxc && r >= minr && r <= maxr) {
        final thismse = _svf(
            base + (r >> 2) * yStride + (c >> 2), (c & 3) << 1, (r & 3) << 1);
        final v = ((costs[c0 + r - rr] + costs[c1 + c - rc]) * epb + 128 >> 8) +
            thismse;
        if (v < besterr) {
          besterr = v;
          br = r;
          bc = c;
          subpelDistortion = thismse;
          subpelSse = lastSse;
        }
        return v;
      }
      return _uintMax;
    }

    for (var step = 2; step >= 1; step--) {
      for (var iters = 4; --iters > 0;) {
        left = check(tr, tc - step);
        right = check(tr, tc + step);
        up = check(tr - step, tc);
        down = check(tr + step, tc);
        final whichdir = (left < right ? 0 : 1) + (up < down ? 0 : 2);
        switch (whichdir) {
          case 0:
            diag = check(tr - step, tc - step);
          case 1:
            diag = check(tr - step, tc + step);
          case 2:
            diag = check(tr + step, tc - step);
          case 3:
            diag = check(tr + step, tc + step);
        }
        if (tr == br && tc == bc) break;
        tr = br;
        tc = bc;
      }
    }
    // ignore: unused_local_variable
    final unused = diag;

    dMvRow = _clampInt(br * 2, _shrtMin, _shrtMax);
    dMvCol = _clampInt(bc * 2, _shrtMin, _shrtMax);
    if ((dMvCol - refCol).abs() > (_maxFullPelVal << 3) ||
        (dMvRow - refRow).abs() > (_maxFullPelVal << 3)) {
      return _intMax;
    }
    return besterr;
  }

  /// vp8_find_best_sub_pixel_step (quarter = true) and
  /// vp8_find_best_half_pixel_step (quarter = false).
  static int _s16(int v) => v.toSigned(16);

  /// One candidate of vp8_find_best_sub_pixel_step (the best so far is in
  /// [fsBest]).
  int _tryMv(int row, int col, int off, int xo, int yo) {
    final thismse = _svf(off, xo, yo);
    final v = thismse + _mvErrCost(row, col, fsRefRow, fsRefCol, fsEpb);
    if (v < fsBest) {
      dMvRow = row;
      dMvCol = col;
      fsBest = v;
      subpelDistortion = thismse;
      subpelSse = lastSse;
    }
    return v;
  }

  int findBestSubPixelStep(int refRow, int refCol, int epb, bool quarter) {
    final yStride = preStride;
    var y = preYOff + dMvRow * yStride + dMvCol;
    dMvRow = _clampInt(dMvRow * 8, _shrtMin, _shrtMax).toSigned(16);
    dMvCol = _clampInt(dMvCol * 8, _shrtMin, _shrtMax).toSigned(16);
    var startRow = dMvRow, startCol = dMvCol;

    final bestmse = variance(thismb, 0, 16, preBuf, y, yStride, 16, 16);
    subpelSse = lastSse;
    subpelDistortion = bestmse;
    fsBest = bestmse + _mvErrCost(dMvRow, dMvCol, refRow, refCol, epb);
    fsRefRow = refRow;
    fsRefCol = refCol;
    fsEpb = epb;

    // Half pel.
    var thisRow = startRow;
    var thisCol = _s16((startCol - 8) | 4);
    final left = _tryMv(thisRow, thisCol, y - 1, 4, 0);
    thisCol = _s16(thisCol + 8);
    final right = _tryMv(thisRow, thisCol, y, 4, 0);
    thisCol = startCol;
    thisRow = _s16((startRow - 8) | 4);
    final up = _tryMv(thisRow, thisCol, y - yStride, 0, 4);
    thisRow = _s16(thisRow + 8);
    final down = _tryMv(thisRow, thisCol, y, 0, 4);
    var whichdir = (left < right ? 0 : 1) + (up < down ? 0 : 2);
    thisRow = startRow;
    thisCol = startCol;
    switch (whichdir) {
      case 0:
        thisCol = _s16((thisCol - 8) | 4);
        thisRow = _s16((thisRow - 8) | 4);
        _tryMv(thisRow, thisCol, y - 1 - yStride, 4, 4);
      case 1:
        thisCol = _s16(thisCol + 4);
        thisRow = _s16((thisRow - 8) | 4);
        _tryMv(thisRow, thisCol, y - yStride, 4, 4);
      case 2:
        thisCol = _s16((thisCol - 8) | 4);
        thisRow = _s16(thisRow + 4);
        _tryMv(thisRow, thisCol, y - 1, 4, 4);
      default:
        thisCol = _s16(thisCol + 4);
        thisRow = _s16(thisRow + 4);
        _tryMv(thisRow, thisCol, y, 4, 4);
    }
    if (!quarter) return fsBest;

    // Quarter pel.
    if (dMvRow < startRow) y -= yStride;
    if (dMvCol < startCol) y--;
    startRow = dMvRow;
    startCol = dMvCol;

    int l, r, u, d;
    thisRow = startRow;
    if ((startCol & 7) != 0) {
      thisCol = _s16(startCol - 2);
      l = _tryMv(thisRow, thisCol, y, thisCol & 7, thisRow & 7);
    } else {
      thisCol = _s16((startCol - 8) | 6);
      l = _tryMv(thisRow, thisCol, y - 1, 6, thisRow & 7);
    }
    thisCol = _s16(thisCol + 4);
    r = _tryMv(thisRow, thisCol, y, thisCol & 7, thisRow & 7);

    thisCol = startCol;
    if ((startRow & 7) != 0) {
      thisRow = _s16(startRow - 2);
      u = _tryMv(thisRow, thisCol, y, thisCol & 7, thisRow & 7);
    } else {
      thisRow = _s16((startRow - 8) | 6);
      u = _tryMv(thisRow, thisCol, y - yStride, thisCol & 7, 6);
    }
    thisRow = _s16(thisRow + 4);
    d = _tryMv(thisRow, thisCol, y, thisCol & 7, thisRow & 7);

    whichdir = (l < r ? 0 : 1) + (u < d ? 0 : 2);
    thisRow = startRow;
    thisCol = startCol;
    switch (whichdir) {
      case 0:
        if ((startRow & 7) != 0) {
          thisRow = _s16(thisRow - 2);
          if ((startCol & 7) != 0) {
            thisCol = _s16(thisCol - 2);
            _tryMv(thisRow, thisCol, y, thisCol & 7, thisRow & 7);
          } else {
            thisCol = _s16((startCol - 8) | 6);
            _tryMv(thisRow, thisCol, y - 1, 6, thisRow & 7);
          }
        } else {
          thisRow = _s16((startRow - 8) | 6);
          if ((startCol & 7) != 0) {
            thisCol = _s16(thisCol - 2);
            _tryMv(thisRow, thisCol, y - yStride, thisCol & 7, 6);
          } else {
            thisCol = _s16((startCol - 8) | 6);
            _tryMv(thisRow, thisCol, y - yStride - 1, 6, 6);
          }
        }
      case 1:
        thisCol = _s16(thisCol + 2);
        if ((startRow & 7) != 0) {
          thisRow = _s16(thisRow - 2);
          _tryMv(thisRow, thisCol, y, thisCol & 7, thisRow & 7);
        } else {
          thisRow = _s16((startRow - 8) | 6);
          _tryMv(thisRow, thisCol, y - yStride, thisCol & 7, 6);
        }
      case 2:
        thisRow = _s16(thisRow + 2);
        if ((startCol & 7) != 0) {
          thisCol = _s16(thisCol - 2);
          _tryMv(thisRow, thisCol, y, thisCol & 7, thisRow & 7);
        } else {
          thisCol = _s16((startCol - 8) | 6);
          _tryMv(thisRow, thisCol, y - 1, 6, thisRow & 7);
        }
      case 3:
        thisCol = _s16(thisCol + 2);
        thisRow = _s16(thisRow + 2);
        _tryMv(thisRow, thisCol, y, thisCol & 7, thisRow & 7);
    }
    return fsBest;
  }

  /// vp8_skip_fractional_mv_step.
  int skipFractionalMvStep() {
    dMvRow = _clampInt(dMvRow * 8, _shrtMin, _shrtMax);
    dMvCol = _clampInt(dMvCol * 8, _shrtMin, _shrtMax);
    return 0;
  }

  /// Dispatches cpi->find_fractional_mv_step.
  int findFractionalMvStep(int refRow, int refCol, int epb) {
    switch (fractionalMvStep) {
      case 0:
        return findBestSubPixelStepIteratively(refRow, refCol, epb);
      case 1:
        return findBestSubPixelStep(refRow, refCol, epb, true);
      case 2:
        return findBestSubPixelStep(refRow, refCol, epb, false);
      default:
        return skipFractionalMvStep();
    }
  }

  // ---- full-pel searches -----------------------------------------------

  int _sdf(int off) => sad16x16(thismb, 0, 16, preBuf, off, preStride);

  /// One candidate of vp8_hex_search (the best so far in [hsBest] /
  /// [hsSite]); [check] tests the position against the mv limits first.
  void _hexConsider(int row, int col, int i, bool check) {
    if (check &&
        (col < mvColMin ||
            col > mvColMax ||
            row < mvRowMin ||
            row > mvRowMax)) {
      return;
    }
    var thissad = _sdf(preYOff + row * preStride + col);
    if (thissad < hsBest) {
      thissad += _mvsadErrCost(row, col, hsFcRow, hsFcCol, hsSadPerBit);
      if (thissad < hsBest) {
        hsBest = thissad;
        hsSite = i;
      }
    }
  }

  bool _hexAllIn(int br, int bc, int range) =>
      br - range >= mvRowMin &&
      br + range <= mvRowMax &&
      bc - range >= mvColMin &&
      bc + range <= mvColMax;

  /// vp8_hex_search: start ([startRow], [startCol]) full pel, centre mv in
  /// 1/8 pel; the result goes to [dMvRow] / [dMvCol].
  int hexSearch(
      int startRow, int startCol, int sadPerBit, int centerRow, int centerCol) {
    final fcRow = centerRow >> 3, fcCol = centerCol >> 3;
    hsFcRow = fcRow;
    hsFcCol = fcCol;
    hsSadPerBit = sadPerBit;
    var br = _clampInt(startRow, mvRowMin, mvRowMax);
    var bc = _clampInt(startCol, mvColMin, mvColMax);
    hsBest = _sdf(preYOff + br * preStride + bc) +
        _mvsadErrCost(br, bc, fcRow, fcCol, sadPerBit);
    const hexRange = 127, diaRange = 8;
    hsSite = -1;
    var k = -1;

    var a = !_hexAllIn(br, bc, 2);
    for (var i = 0; i < 6; ++i) {
      _hexConsider(br + _hexRow[i], bc + _hexCol[i], i, a);
    }
    if (hsSite != -1) {
      br += _hexRow[hsSite];
      bc += _hexCol[hsSite];
      k = hsSite;
      for (var j = 1; j < hexRange; ++j) {
        hsSite = -1;
        a = !_hexAllIn(br, bc, 2);
        for (var i = 0; i < 3; ++i) {
          _hexConsider(
              br + _nextChkRow[k * 3 + i], bc + _nextChkCol[k * 3 + i], i, a);
        }
        if (hsSite == -1) break;
        br += _nextChkRow[k * 3 + hsSite];
        bc += _nextChkCol[k * 3 + hsSite];
        k += 5 + hsSite;
        if (k >= 12) {
          k -= 12;
        } else if (k >= 6) {
          k -= 6;
        }
      }
    }
    for (var j = 0; j < diaRange; ++j) {
      hsSite = -1;
      a = !_hexAllIn(br, bc, 1);
      for (var i = 0; i < 4; ++i) {
        _hexConsider(br + _nbrRow[i], bc + _nbrCol[i], i, a);
      }
      if (hsSite == -1) break;
      br += _nbrRow[hsSite];
      bc += _nbrCol[hsSite];
    }
    dMvRow = br;
    dMvCol = bc;
    return hsBest;
  }

  /// vp8_diamond_search_sad_c; the number of zero-motion steps goes to
  /// [num00].
  int diamondSearchSad(int startRow, int startCol, int searchParam,
      int sadPerBit, int centerRow, int centerCol) {
    final fcRow = centerRow >> 3, fcCol = centerCol >> 3;
    final refRow = _clampInt(startRow, mvRowMin, mvRowMax);
    final refCol = _clampInt(startCol, mvColMin, mvColMax);
    num00 = 0;
    var bestRow = refRow, bestCol = refCol;
    final stride = preStride;
    final inWhat = preYOff + refRow * stride + refCol;
    var bestAddress = inWhat;
    var bestsad =
        _sdf(inWhat) + _mvsadErrCost(bestRow, bestCol, fcRow, fcCol, sadPerBit);
    final ss = searchParam * searchesPerStep;
    final totSteps = (ssCount ~/ searchesPerStep) - searchParam;
    var i = 1;
    var bestSite = 0, lastSite = 0;
    for (var step = 0; step < totSteps; ++step) {
      for (var j = 0; j < searchesPerStep; ++j) {
        final r = bestRow + ssRow[ss + i];
        final c = bestCol + ssCol[ss + i];
        if (c > mvColMin && c < mvColMax && r > mvRowMin && r < mvRowMax) {
          var thissad = _sdf(ssOffset[ss + i] + bestAddress);
          if (thissad < bestsad) {
            thissad += _mvsadErrCost(r, c, fcRow, fcCol, sadPerBit);
            if (thissad < bestsad) {
              bestsad = thissad;
              bestSite = i;
            }
          }
        }
        i++;
      }
      if (bestSite != lastSite) {
        bestRow += ssRow[ss + bestSite];
        bestCol += ssCol[ss + bestSite];
        bestAddress += ssOffset[ss + bestSite];
        lastSite = bestSite;
      } else if (bestAddress == inWhat) {
        num00++;
      }
    }
    dMvRow = bestRow;
    dMvCol = bestCol;
    final r8 = _clampInt(bestRow * 8, _shrtMin, _shrtMax);
    final c8 = _clampInt(bestCol * 8, _shrtMin, _shrtMax);
    return variance(thismb, 0, 16, preBuf, bestAddress, stride, 16, 16) +
        _mvErrCost(r8, c8, centerRow, centerCol, errorperbit);
  }
}
