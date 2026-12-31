part of '../encoder.dart';

// Loop filter level selection and frame filtering: ports of
// vp8/encoder/picklpf.c and vp8/common/vp8_loopfilter.c (frame-level
// drivers; the edge filters are the decoder's, verified against libvpx).

const int _partialFrameFraction = 8;
const List<int> _modeLfLut = [1, 1, 1, 1, 0, 2, 2, 1, 2, 3];

extension _PickLpf on _Enc {
  /// Per-sharpness filter limits (vp8_loop_filter_update_sharpness), cached.
  LoopFilterLut _lfLutFor(int sharpness) =>
      lfLuts[sharpness] ??= LoopFilterLut.forSharpness(sharpness);

  /// vp8_loop_filter_frame_init: fills [lfLvl] ([seg][ref][mode]).
  void _loopFilterFrameInit(int defaultFiltLvl) {
    for (var seg = 0; seg < 4; ++seg) {
      var lvlSeg = defaultFiltLvl;
      if (segmentationEnabled != 0) {
        if (mbSegmentAbsDelta == 1) {
          lvlSeg = segmentLfDataMbd[seg];
        } else {
          lvlSeg += segmentLfDataMbd[seg];
        }
        lvlSeg = lvlSeg > 0 ? (lvlSeg > 63 ? 63 : lvlSeg) : 0;
      }
      final b = seg * 16;
      if (modeRefLfDeltaEnabled == 0) {
        for (var i = 0; i < 16; i++) {
          lfLvl[b + i] = lvlSeg;
        }
        continue;
      }
      var lvlRef = lvlSeg + refLfDeltas[_intraFrame];
      var lvlMode = lvlRef + modeLfDeltas[0];
      lfLvl[b] = lvlMode > 0 ? (lvlMode > 63 ? 63 : lvlMode) : 0;
      lfLvl[b + 1] = lvlRef > 0 ? (lvlRef > 63 ? 63 : lvlRef) : 0;
      for (var ref = 1; ref < 4; ++ref) {
        lvlRef = lvlSeg + refLfDeltas[ref];
        for (var mode = 1; mode < 4; ++mode) {
          lvlMode = lvlRef + modeLfDeltas[mode];
          lfLvl[b + ref * 4 + mode] =
              lvlMode > 0 ? (lvlMode > 63 ? 63 : lvlMode) : 0;
        }
      }
    }
  }

  /// Filters one MB at [y] (and [u] / [v] when [withUv]).
  void _filterMb(LoopFilterLut lut, Uint8List buf, int y, int u, int v, int ys,
      int uvs, int m, bool left, bool top, bool withUv, int ft) {
    final mode = miMode[m];
    final skipLf = mode != _bPred && mode != _splitMv && miMbSkipCoeff[m] != 0;
    final level =
        lfLvl[miSegmentId[m] * 16 + miRefFrame[m] * 4 + _modeLfLut[mode]];
    if (level == 0) return;
    if (filterType == 0) {
      final lfi = lut.infoFor(ft, level);
      final ub = withUv ? buf : null;
      if (left) loopFilterMbv(buf, y, ys, ub, u, ub, v, uvs, lfi);
      if (!skipLf) loopFilterBv(buf, y, ys, ub, u, ub, v, uvs, lfi);
      if (top) loopFilterMbh(buf, y, ys, ub, u, ub, v, uvs, lfi);
      if (!skipLf) loopFilterBh(buf, y, ys, ub, u, ub, v, uvs, lfi);
    } else {
      final mblim = lut.mblim[level], blim = lut.blim[level];
      if (left) loopFilterSimpleVerticalEdge(buf, y, ys, mblim);
      if (!skipLf) loopFilterBvs(buf, y, ys, blim);
      if (top) loopFilterSimpleHorizontalEdge(buf, y, ys, mblim);
      if (!skipLf) loopFilterBhs(buf, y, ys, blim);
    }
  }

  /// vp8_loop_filter_frame on the new frame buffer.
  void loopFilterFrame(_Yv12 post, int ft) {
    _loopFilterFrameInit(filterLevel);
    final lut = _lfLutFor(sharpnessLevel);
    final b = post.buf;
    for (var r = 0; r < mbRows; r++) {
      for (var c = 0; c < mbCols; c++) {
        final m = (r + 1) * miStride + c + 1;
        _filterMb(
            lut,
            b,
            post.yOff + r * 16 * post.yStride + c * 16,
            post.uOff + r * 8 * post.uvStride + c * 8,
            post.vOff + r * 8 * post.uvStride + c * 8,
            post.yStride,
            post.uvStride,
            m,
            c > 0,
            r > 0,
            true,
            ft);
      }
    }
  }

  /// vp8_loop_filter_frame_yonly.
  void _loopFilterFrameYonly(_Yv12 post, int level) {
    _loopFilterFrameInit(level);
    final lut = _lfLutFor(sharpnessLevel);
    for (var r = 0; r < mbRows; r++) {
      for (var c = 0; c < mbCols; c++) {
        final m = (r + 1) * miStride + c + 1;
        _filterMb(lut, post.buf, post.yOff + r * 16 * post.yStride + c * 16, 0,
            0, post.yStride, 0, m, c > 0, r > 0, false, frameType);
      }
    }
  }

  /// vp8_loop_filter_partial_frame.
  void _loopFilterPartialFrame(_Yv12 post, int level) {
    final mbColsP = post.yWidth >> 4;
    final mbRowsP = post.yHeight >> 4;
    _loopFilterFrameInit(level);
    var lines = mbRowsP ~/ _partialFrameFraction;
    lines = lines != 0 ? lines << 4 : 16;
    final lut = _lfLutFor(sharpnessLevel);
    final r0 = post.yHeight >> 5;
    for (var r = 0; r < (lines >> 4); r++) {
      for (var c = 0; c < mbColsP; c++) {
        final m = (r0 + r + 1) * miStride + c + 1;
        _filterMb(
            lut,
            post.buf,
            post.yOff + (r0 + r) * 16 * post.yStride + c * 16,
            0,
            0,
            post.yStride,
            0,
            m,
            c > 0,
            true,
            false,
            frameType);
      }
    }
  }

  void _copyPartialFrame(_Yv12 src, _Yv12 dst) {
    final yheight = src.yHeight, ystride = src.yStride;
    var lines = (yheight >> 4) ~/ _partialFrameFraction;
    lines = lines != 0 ? lines << 4 : 16;
    lines += 4;
    final yoffset = ystride * (((yheight >> 5) * 16) - 4);
    var s = src.yOff + yoffset, d = dst.yOff + yoffset;
    for (var i = yoffset; i < 0; i += ystride, --lines) {
      dst.buf.setRange(d, d + ystride, src.buf, src.yOff);
      d += ystride;
      s += ystride;
    }
    dst.buf.setRange(d, d + ystride * lines, src.buf, s);
  }

  int _calcPartialSslErr(_Yv12 source, _Yv12 dest) {
    var total = 0;
    var lines = (source.yHeight >> 4) ~/ _partialFrameFraction;
    lines = lines != 0 ? lines << 4 : 16;
    var s = source.yOff + source.yStride * ((dest.yHeight >> 5) * 16);
    var d = dest.yOff + dest.yStride * ((dest.yHeight >> 5) * 16);
    for (var i = 0; i < lines; i += 16) {
      for (var j = 0; j < source.yWidth; j += 16) {
        total = _i32(total +
            mse16x16(source.buf, s + j, source.yStride, dest.buf, d + j,
                dest.yStride));
      }
      s += 16 * source.yStride;
      d += 16 * dest.yStride;
    }
    return total;
  }

  /// vp8_calc_ss_err.
  int calcSsErr(_Yv12 source, _Yv12 dest) {
    var total = 0;
    var s = source.yOff, d = dest.yOff;
    for (var i = 0; i < source.yHeight; i += 16) {
      for (var j = 0; j < source.yWidth; j += 16) {
        total = _i32(total +
            mse16x16(source.buf, s + j, source.yStride, dest.buf, d + j,
                dest.yStride));
      }
      s += 16 * source.yStride;
      d += 16 * dest.yStride;
    }
    return total;
  }

  int _minFilterLevel(int baseQ) {
    if (sourceAltRefActive != 0 &&
        refreshGoldenFrame != 0 &&
        refreshAltRefFrame == 0) {
      return 0;
    }
    if (baseQ <= 6) return 0;
    if (baseQ <= 16) return 1;
    return baseQ ~/ 8;
  }

  static const int _maxFilterLevel = 63;

  /// vp8cx_pick_filter_level_fast.
  void pickFilterLevelFast(_Yv12 sd, _Yv12 saved) {
    final minL = _minFilterLevel(baseQindex);
    const maxL = _maxFilterLevel;
    final work = pickLfLvlFrame;
    sharpnessLevel = frameType == _keyFrame ? 0 : oxcf.sharpness;
    if (filterLevel < minL) {
      filterLevel = minL;
    } else if (filterLevel > maxL) {
      filterLevel = maxL;
    }
    var filtVal = filterLevel;
    var bestFiltVal = filtVal;
    _copyPartialFrame(saved, work);
    _loopFilterPartialFrame(work, filtVal);
    var bestErr = _calcPartialSslErr(sd, work);
    filtVal -= 1 + (filtVal > 10 ? 1 : 0);
    while (filtVal >= minL) {
      _copyPartialFrame(saved, work);
      _loopFilterPartialFrame(work, filtVal);
      final filtErr = _calcPartialSslErr(sd, work);
      if (filtErr < bestErr) {
        bestErr = filtErr;
        bestFiltVal = filtVal;
      } else {
        break;
      }
      filtVal -= 1 + (filtVal > 10 ? 1 : 0);
    }
    filtVal = filterLevel + 1 + (filtVal > 10 ? 1 : 0);
    if (bestFiltVal == filterLevel) {
      bestErr -= bestErr >> 10;
      while (filtVal < maxL) {
        _copyPartialFrame(saved, work);
        _loopFilterPartialFrame(work, filtVal);
        final filtErr = _calcPartialSslErr(sd, work);
        if (filtErr < bestErr) {
          bestErr = filtErr - (filtErr >> 10);
          bestFiltVal = filtVal;
        } else {
          break;
        }
        filtVal += 1 + (filtVal > 10 ? 1 : 0);
      }
    }
    filterLevel = bestFiltVal;
    if (filterLevel < minL) filterLevel = minL;
    if (filterLevel > maxL) filterLevel = maxL;
  }

  void _copyY(_Yv12 src, _Yv12 dst) {
    for (var r = 0; r < src.yHeight; r++) {
      final s = src.yOff + r * src.yStride, d = dst.yOff + r * dst.yStride;
      dst.buf.setRange(d, d + src.yWidth, src.buf, s);
    }
  }

  /// vp8cx_pick_filter_level.
  void pickFilterLevel(_Yv12 sd, _Yv12 saved) {
    final minL = _minFilterLevel(baseQindex);
    const maxL = _maxFilterLevel;
    final ssErr = Int32List(_maxFilterLevel + 1);
    final work = pickLfLvlFrame;
    sharpnessLevel = frameType == _keyFrame ? 0 : oxcf.sharpness;
    var filtMid = filterLevel;
    if (filtMid < minL) {
      filtMid = minL;
    } else if (filtMid > maxL) {
      filtMid = maxL;
    }
    var filterStep = filtMid < 16 ? 4 : filtMid ~/ 4;
    _copyY(saved, work);
    _loopFilterFrameYonly(work, filtMid);
    var bestErr = calcSsErr(sd, work);
    ssErr[filtMid] = bestErr;
    var filtBest = filtMid;
    var filtDirection = 0;
    while (filterStep > 0) {
      // Bias is scaled by section_intra_rating (0 in one pass) / 20.
      const bias = 0;
      final filtHigh =
          (filtMid + filterStep) > maxL ? maxL : (filtMid + filterStep);
      final filtLow =
          (filtMid - filterStep) < minL ? minL : (filtMid - filterStep);
      if (filtDirection <= 0 && filtLow != filtMid) {
        int filtErr;
        if (ssErr[filtLow] == 0) {
          _copyY(saved, work);
          _loopFilterFrameYonly(work, filtLow);
          filtErr = calcSsErr(sd, work);
          ssErr[filtLow] = filtErr;
        } else {
          filtErr = ssErr[filtLow];
        }
        if (filtErr - bias < bestErr) {
          if (filtErr < bestErr) bestErr = filtErr;
          filtBest = filtLow;
        }
      }
      if (filtDirection >= 0 && filtHigh != filtMid) {
        int filtErr;
        if (ssErr[filtHigh] == 0) {
          _copyY(saved, work);
          _loopFilterFrameYonly(work, filtHigh);
          filtErr = calcSsErr(sd, work);
          ssErr[filtHigh] = filtErr;
        } else {
          filtErr = ssErr[filtHigh];
        }
        if (filtErr < bestErr - bias) {
          bestErr = filtErr;
          filtBest = filtHigh;
        }
      }
      if (filtBest == filtMid) {
        filterStep = filterStep ~/ 2;
        filtDirection = 0;
      } else {
        filtDirection = filtBest < filtMid ? -1 : 1;
        filtMid = filtBest;
      }
    }
    filterLevel = filtBest;
  }

  /// vp8_loopfilter_frame (encoder side): picks the level and filters the
  /// new frame, then extends its borders.
  void loopfilterFrame() {
    final updateAnyRefBuffers = refreshLastFrame != 0 ||
        refreshGoldenFrame != 0 ||
        refreshAltRefFrame != 0;
    final show = yv12Fb[newFbIdx];
    if (noLpf != 0) {
      filterLevel = 0;
    } else {
      if (sf.autoFilter == 0) {
        pickFilterLevelFast(source, show);
      } else {
        pickFilterLevel(source, show);
      }
      if (filterLevel > 0) {
        // vp8cx_set_alt_lf_level.
        for (var i = 0; i < 4; i++) {
          segmentLfDataMbd[i] = segmentLfData[i];
        }
      }
    }
    if (filterLevel > 0 && updateAnyRefBuffers) {
      loopFilterFrame(show, frameType);
    }
    extendFrameBorders(show);
  }
}
