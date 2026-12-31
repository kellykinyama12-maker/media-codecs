part of '../encoder.dart';

/// `MACROBLOCK` + `MACROBLOCKD` (the fields the real-time path uses).
final class _Mb {
  final List<_Plane> planes = [_Plane(0, 0), _Plane(1, 1), _Plane(1, 1)];

  /// Index of `xd->mi` in the mode-info grid; [mi] is `xd->mi[0]`.
  int miIdx = 0;
  ModeInfo mi = ModeInfo();
  ModeInfo? aboveMi, leftMi;
  _MbmiExt mbmiExt = _MbmiExt();
  _TileData tile = _TileData();
  int mbToLeftEdge = 0, mbToRightEdge = 0, mbToTopEdge = 0;
  int mbToBottomEdge = 0;
  final _MvLimits mvLimits = _MvLimits();
  int rdmult = 0, rddiv = 0, errorperbit = 0, sadperbit16 = 0, sadperbit4 = 0;
  int selectTxSize = 0;
  bool lossless = false;
  int skipRecode = 0, skipEncode = 0, skipOptimize = 0, skip = 0;
  int skipBlock = 0;
  final Uint8List skipTxfm = Uint8List(12);
  int qIndex = 0, quantFp = 0, useLp32x32fdct = 0;

  /// pred_mv[ref] as (row, col).
  final Int32List predMv = Int32List(8);
  final Int32List predMvSad = Int32List(4);
  final Int32List mvBestRefIndex = Int32List(4);
  final Int32List maxMvContext = Int32List(4);
  final Int64List predSse = Int64List(4);
  int sourceVariance = 0;
  final Int32List colorSensitivity = Int32List(2);
  int sbIsSkin = 0, skipLowSourceSad = 0, lowvarHighsumdiff = 0;
  int contentStateSb = 0, zeroTempSadSource = 0;
  int sbUseMvPart = 0, sbMvcolPart = 0, sbMvrowPart = 0, sbPickmodePart = 0;
  int arfFrameUsage = 0, lastgoldenFrameUsage = 0;
  int maxPartitionSize = block64x64, minPartitionSize = block4x4;
  int lastSbHighContent = 0;
  final Uint8List varianceLow = Uint8List(25);
  final Uint8List estPred = Uint8List(64 * 64);
  int encodeBreakout = 0;

  /// block_refs[i]: reference frame buffer and scale factors.
  final List<FrameBuffer?> blockRefBuf = [null, null];
  final List<ScaleFactors> blockRefSf = [ScaleFactors(), ScaleFactors()];

  /// cur_buf (the source frame).
  FrameBuffer? curBuf;
}

// ---------------------------------------------------------------------------
// Prediction contexts (vp9_pred_common.{h,c}, vp9_onyxc_int.h).

int _b(bool v) => v ? 1 : 0;

/// vp9_get_skip_context.
int _skipContext(_Mb xd) => (xd.aboveMi?.skip ?? 0) + (xd.leftMi?.skip ?? 0);

/// get_pred_context_switchable_interp.
int _switchableInterpContext(_Mb xd) {
  final l = xd.leftMi, a = xd.aboveMi;
  final leftType = l != null && l.isInter ? l.interpFilter : switchableFilters;
  final aboveType = a != null && a.isInter ? a.interpFilter : switchableFilters;
  if (leftType == aboveType) return leftType;
  if (leftType == switchableFilters) return aboveType;
  if (aboveType == switchableFilters) return leftType;
  return switchableFilters;
}

/// get_intra_inter_context.
int _intraInterContext(_Mb xd) {
  final a = xd.aboveMi, l = xd.leftMi;
  if (a != null && l != null) {
    final ai = !a.isInter, li = !l.isInter;
    return li && ai ? 3 : (li || ai ? 1 : 0);
  } else if (a != null || l != null) {
    return 2 * _b(!(a ?? l)!.isInter);
  }
  return 0;
}

/// vp9_get_pred_context_single_ref_p1.
int _singleRefP1Context(_Mb xd) {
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

/// vp9_get_pred_context_single_ref_p2.
int _singleRefP2Context(_Mb xd) {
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

/// get_tx_size_context.
int _txSizeContext(_Mb xd) {
  final maxTx = maxTxsizeLookup[xd.mi.sbType];
  final a = xd.aboveMi, l = xd.leftMi;
  var aboveCtx = (a != null && a.skip == 0) ? a.txSize : maxTx;
  var leftCtx = (l != null && l.skip == 0) ? l.txSize : maxTx;
  if (l == null) leftCtx = aboveCtx;
  if (a == null) aboveCtx = leftCtx;
  return (aboveCtx + leftCtx) > maxTx ? 1 : 0;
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

/// cyclic_refresh_segment_id_boosted.
bool _crBoosted(int segmentId) =>
    segmentId == _crSegmentIdBoost1 || segmentId == _crSegmentIdBoost2;

// ---------------------------------------------------------------------------
// ML-based partition (vp9_partition_models.h, nn_predict).

final Float32List _f32 = Float32List(1);

/// Rounds to float32.
double _fr(double v) {
  _f32[0] = v;
  return _f32[0];
}

/// logf (correctly rounded float32 log).
double _logf(double v) => _fr(math.log(v));

final Float32List _nnWeights64L0 = Float32List.fromList(const [
  -0.249572,
  0.205532,
  -2.175608,
  1.094836,
  -2.986370,
  0.193160,
  -0.143823,
  0.378511,
  -1.997788,
  -2.166866,
  -1.930158,
  -1.202127,
  -0.611875,
  -0.506422,
  -0.432487,
  0.071205,
  0.578172,
  -0.154285,
  -0.051830,
  0.331681,
  -1.457177,
  -2.443546,
  -2.000302,
  -1.389283,
  0.372084,
  -0.464917,
  2.265235,
  2.385787,
  2.312722,
  2.127868,
  -0.403963,
  -0.177860,
  -0.436751,
  -0.560539,
  0.254903,
  0.193976,
  -0.305611,
  0.256632,
  0.309388,
  -0.437439,
  1.702640,
  -5.007069,
  -0.323450,
  0.294227,
  1.267193,
  1.056601,
  0.387181,
  -0.191215
]);
final Float32List _nnWeights64L1 = Float32List.fromList(const [
  1.635945,
  0.979557,
  0.455315,
  1.197199,
  -2.251024,
  -0.464953,
  1.378676,
  -0.111927
]);
final Float32List _nnBias64L0 = Float32List.fromList(const [
  -0.044396,
  -0.938166,
  0.000000,
  -0.916375,
  1.242299,
  0.000000,
  -0.405734,
  0.014206
]);
final Float32List _nnBias64L1 = Float32List.fromList(const [-0.37972447]);
final Float32List _nnWeights32L0 = Float32List.fromList(const [
  0.067243,
  -0.083598,
  -2.191159,
  2.726434,
  -3.324013,
  3.477977,
  0.323736,
  -0.510199,
  2.960693,
  2.937661,
  2.888476,
  2.938315,
  -0.307602,
  -0.503353,
  -0.080725,
  -0.473909,
  -0.417162,
  0.457089,
  0.665153,
  -0.273210,
  0.028279,
  0.972220,
  -0.445596,
  1.756611,
  -0.177892,
  -0.091758,
  0.436661,
  -0.521506,
  0.133786,
  0.266743,
  0.637367,
  -0.160084,
  -1.396269,
  1.020841,
  -1.112971,
  0.919496,
  -0.235883,
  0.651954,
  0.109061,
  -0.429463,
  0.740839,
  -0.962060,
  0.299519,
  -0.386298,
  1.550231,
  2.464915,
  1.311969,
  2.561612
]);
final Float32List _nnWeights32L1 = Float32List.fromList(const [
  0.939884,
  -2.420850,
  -0.410489,
  -0.186690,
  0.063287,
  -0.522011,
  0.484527,
  -0.639625
]);
final Float32List _nnBias32L0 = Float32List.fromList(const [
  0.368242,
  0.736617,
  0.000000,
  0.757287,
  0.000000,
  0.613248,
  -0.776390,
  0.928497
]);
final Float32List _nnBias32L1 = Float32List.fromList(const [-0.6455006]);
final Float32List _nnWeights16L0 = Float32List.fromList(const [
  0.742567,
  -0.580624,
  -0.244528,
  0.331661,
  -0.113949,
  -0.559295,
  -0.386061,
  0.438653,
  1.467463,
  0.211589,
  0.513972,
  1.067855,
  -0.876679,
  0.088560,
  -0.687483,
  -0.380304,
  -0.016412,
  0.146380,
  0.015318,
  0.000351,
  -2.764887,
  3.269717,
  2.752428,
  -2.236754,
  0.561539,
  -0.852050,
  -0.084667,
  0.202057,
  0.197049,
  0.364922,
  -0.463801,
  0.431790,
  1.872096,
  -0.091887,
  -0.055034,
  2.443492,
  -0.156958,
  -0.189571,
  -0.542424,
  -0.589804,
  -0.354422,
  0.401605,
  0.642021,
  -0.875117,
  2.040794,
  1.921070,
  1.792413,
  1.839727
]);
final Float32List _nnWeights16L1 = Float32List.fromList(const [
  -0.528731,
  0.375234,
  -0.088422,
  0.668629,
  0.870449,
  0.578735,
  0.546103,
  -1.957207
]);
final Float32List _nnBias16L0 = Float32List.fromList(const [
  2.901234,
  -1.940932,
  -0.198970,
  -0.406524,
  0.059422,
  -1.879207,
  -0.232340,
  2.979821
]);
final Float32List _nnBias16L1 = Float32List.fromList(const [-1.95769405]);

final Float32List _nnHidden = Float32List(8);

/// nn_predict for the 6-input, 8-hidden-node, 1-output models.
double _nnPredict(Float32List features, Float32List w0, Float32List b0,
    Float32List w1, Float32List b1) {
  var wi = 0;
  for (var node = 0; node < 8; ++node) {
    var val = 0.0;
    for (var i = 0; i < 6; ++i) {
      val = _fr(val + _fr(w0[wi + i] * features[i]));
    }
    val = _fr(val + b0[node]);
    _nnHidden[node] = val > 0.0 ? val : 0.0;
    wi += 6;
  }
  var val = 0.0;
  for (var i = 0; i < 8; ++i) {
    val = _fr(val + _fr(w1[i] * _nnHidden[i]));
  }
  return _fr(val + b1[0]);
}

/// Encoding of a frame: the non-RD superblock loop of vp9_encodeframe.c.
extension _EncodeFrame on _Enc {
  // -------------------------------------------------------------------------
  // Block setup.

  /// set_skip_context.
  void _setSkipContext(int miRow, int miCol) {
    final aligned = cm.alignedMiCols;
    for (var i = 0; i < 3; ++i) {
      final pd = x.planes[i];
      pd.aboveCtx = i * 2 * aligned + ((miCol * 2) >> pd.ssX);
      pd.leftCtx = i * 16 + (((miRow * 2) & 15) >> pd.ssY);
    }
  }

  /// set_mode_info_offsets.
  void _setModeInfoOffsets(int miRow, int miCol) {
    final idx = miBase + miRow * miStride + miCol;
    x.miIdx = idx;
    final m = mip[idx];
    miGrid[idx] = m;
    x.mi = m;
    x.mbmiExt = mbmiExtBase[miRow * cm.miCols + miCol];
  }

  /// setup_pred_plane for plane [p] of [b] at (miRow, miCol).
  static void _setupPredPlane(_Buf2d dst, FrameBuffer b, int p, int miRow,
      int miCol, int ssX, int ssY) {
    final xx = (8 * miCol) >> ssX;
    final yy = (8 * miRow) >> ssY;
    final stride = b.stride(p);
    dst.set(b.planes[p], b.planeOffset[p] + yy * stride + xx, stride);
  }

  /// vp9_setup_dst_planes.
  void _setupDstPlanes(FrameBuffer b, int miRow, int miCol) {
    for (var i = 0; i < 3; ++i) {
      final pd = x.planes[i];
      _setupPredPlane(pd.dst, b, i, miRow, miCol, pd.ssX, pd.ssY);
    }
  }

  /// vp9_setup_src_planes.
  void _setupSrcPlanes(FrameBuffer b, int miRow, int miCol) {
    x.curBuf = b;
    for (var i = 0; i < 3; ++i) {
      final p = x.planes[i];
      _setupPredPlane(p.src, b, i, miRow, miCol, p.ssX, p.ssY);
    }
  }

  /// vp9_setup_pre_planes (unscaled).
  void _setupPrePlanes(int idx, FrameBuffer b, int miRow, int miCol) {
    for (var i = 0; i < 3; ++i) {
      final pd = x.planes[i];
      _setupPredPlane(pd.pre[idx], b, i, miRow, miCol, pd.ssX, pd.ssY);
    }
  }

  /// set_mi_row_col.
  void _setMiRowCol(int miRow, int bh, int miCol, int bw) {
    x.mbToTopEdge = -((miRow * miSize) * 8);
    x.mbToBottomEdge = ((cm.miRows - bh - miRow) * miSize) * 8;
    x.mbToLeftEdge = -((miCol * miSize) * 8);
    x.mbToRightEdge = ((cm.miCols - bw - miCol) * miSize) * 8;
    x.aboveMi = miRow != 0 ? miGrid[x.miIdx - miStride] : null;
    x.leftMi = miCol > x.tile.miColStart ? miGrid[x.miIdx - 1] : null;
  }

  /// set_offsets.
  void _setOffsets(int miRow, int miCol, int bsize) {
    final miWidth = num8x8BlocksWideLookup[bsize];
    final miHeight = num8x8BlocksHighLookup[bsize];
    _setSkipContext(miRow, miCol);
    _setModeInfoOffsets(miRow, miCol);
    _setupDstPlanes(cm.curFrame, miRow, miCol);
    final l = x.mvLimits;
    l.rowMin = -(((miRow + miHeight) * miSize) + _interpExtend);
    l.colMin = -(((miCol + miWidth) * miSize) + _interpExtend);
    l.rowMax = (cm.miRows - miRow) * miSize + _interpExtend;
    l.colMax = (cm.miCols - miCol) * miSize + _interpExtend;
    _setMiRowCol(miRow, miHeight, miCol, miWidth);
    _setupSrcPlanes(source, miRow, miCol);
    x.rddiv = rd.rddiv;
    x.rdmult = rd.rdmult;
  }

  /// get_segment_id.
  int _getSegmentId(Uint8List map, int bsize, int miRow, int miCol) {
    final bw = num8x8BlocksWideLookup[bsize];
    final bh = num8x8BlocksHighLookup[bsize];
    final xmis = _imin(cm.miCols - miCol, bw);
    final ymis = _imin(cm.miRows - miRow, bh);
    var segmentId = maxSegments;
    for (var y = 0; y < ymis; ++y) {
      for (var xx = 0; xx < xmis; ++xx) {
        segmentId = _imin(segmentId, map[(miRow + y) * cm.miCols + miCol + xx]);
      }
    }
    return segmentId;
  }

  /// set_segment_index.
  void _setSegmentIndex(int miRow, int miCol, int bsize) {
    final seg = cm.seg;
    final mi = x.mi;
    final map = seg.updateMap ? segmentationMap : cm.lastFrameSegMap;
    mi.segmentId = 0;
    if (!seg.enabled) return;
    if (aqMode == 3) {
      mi.segmentId = _getSegmentId(map, bsize, miRow, miCol);
    }
    _initPlaneQuantizers();
  }

  /// vp9_init_plane_quantizers.
  void _initPlaneQuantizers() {
    final segmentId = x.mi.segmentId;
    final qindex = _getQindex(segmentId, cm.baseQindex);
    final rdmult = _computeRdMult(qindex + cm.yDcDeltaQ);
    quants.setPlane(x.planes[0].q, qindex, false);
    quants.setPlane(x.planes[1].q, qindex, true);
    quants.setPlane(x.planes[2].q, qindex, true);
    x.skipBlock = cm.seg.active(segmentId, segLvlSkip) ? 1 : 0;
    x.qIndex = qindex;
    _setErrorPerBit(rdmult);
    _initializeMeConsts(x.qIndex);
  }

  /// duplicate_mode_info_in_sb.
  void _duplicateModeInfoInSb(int miRow, int miCol, int bsize) {
    final bw = _imin(num8x8BlocksWideLookup[bsize], cm.miCols - miCol);
    final bh = _imin(num8x8BlocksHighLookup[bsize], cm.miRows - miRow);
    final src = x.mi;
    for (var j = 0; j < bh; ++j) {
      for (var i = 0; i < bw; ++i) {
        miGrid[x.miIdx + j * miStride + i] = src;
      }
    }
  }

  /// set_block_size.
  void _setBlockSize(int miRow, int miCol, int bsize) {
    if (cm.miCols > miCol && cm.miRows > miRow) {
      _setModeInfoOffsets(miRow, miCol);
      x.mi.sbType = bsize;
    }
  }

  /// set_ref_ptrs.
  void _setRefPtrs(int ref0, int ref1) {
    if (ref0 > intraFrame) {
      x.blockRefBuf[0] = _refFrameBuffer(ref0);
      x.blockRefSf[0] = cm.frameRefSf[ref0 - 1];
    }
    if (ref1 > intraFrame) {
      x.blockRefBuf[1] = _refFrameBuffer(ref1);
      x.blockRefSf[1] = cm.frameRefSf[ref1 - 1];
    }
  }

  // -------------------------------------------------------------------------
  // Partition contexts.

  /// partition_plane_context.
  int _partitionPlaneContext(int miRow, int miCol, int bsize) {
    final bsl = miWidthLog2Lookup[bsize];
    final above = (aboveSegContext[miCol] >> bsl) & 1;
    final left = (leftSegContext[miRow & 7] >> bsl) & 1;
    return (left * 2 + above) + bsl * 4;
  }

  /// update_partition_context.
  void _updatePartitionContext(int miRow, int miCol, int subsize, int bsize) {
    final bs = num8x8BlocksWideLookup[bsize];
    aboveSegContext.fillRange(
        miCol, miCol + bs, partitionContextLookup[subsize * 2]);
    final lo = miRow & 7;
    leftSegContext.fillRange(
        lo, lo + bs, partitionContextLookup[subsize * 2 + 1]);
  }

  // -------------------------------------------------------------------------
  // Frame.

  /// select_tx_mode.
  int _selectTxMode() {
    if (x.lossless) return only4x4;
    if (cm.frameType == keyFrame && sf.useNonrdPickMode != 0) return 2;
    if (sf.txSizeSearchMethod == _useLargestall) return allow32x32;
    if (sf.txSizeSearchMethod == _useFullRd ||
        sf.txSizeSearchMethod == _useTx8x8) {
      return txModeSelect;
    }
    return cm.txMode;
  }

  /// vp9_encode_frame (non-RD: frame_parameter_update == 0).
  void _encodeFrame() {
    // restore_encode_params.
    for (final t in tileData) {
      t.threshFreqFact.setAll(0, t.threshFreqFactPrev);
    }
    cm.interpFilter = sf.defaultInterpFilter;
    if (!cm.frameIsIntraOnly) allowCompInterInter = 0;
    cm.referenceMode = singleReference;
    _encodeFrameInternal();
  }

  /// encode_frame_internal.
  void _encodeFrameInternal() {
    _setModeInfoOffsets(0, 0);
    cm.counts.clear();
    coefCountsFull.fillRange(0, coefCountsFull.length, 0);
    txTotals.fillRange(0, 4, 0);
    x.lossless = cm.baseQindex == 0 &&
        cm.yDcDeltaQ == 0 &&
        cm.uvDcDeltaQ == 0 &&
        cm.uvAcDeltaQ == 0;
    cm.lossless = x.lossless;
    cm.txMode = _selectTxMode();
    _initPlaneQuantizers();
    _initializeRdConsts();
    _initializeMeConsts(cm.baseQindex);
    // init_encode_frame_mb_context.
    _setupSrcPlanes(source, 0, 0);
    aboveContext.fillRange(0, aboveContext.length, 0);
    aboveSegContext.fillRange(0, aboveSegContext.length, 0);
    cm.usePrevFrameMvs = !cm.errorResilientMode &&
        cm.width == cm.lastWidth &&
        cm.height == cm.lastHeight &&
        !cm.intraOnly &&
        cm.lastShowFrame;
    x.quantFp = sf.useQuantFp;
    x.skipTxfm.fillRange(0, 12, 0);
    if (cm.frameType != keyFrame && rc.framesSinceGolden == 0) {
      refFrameFlags &= ~_goldFlag;
    }
    for (var ref = lastFrame; ref <= altrefFrame; ++ref) {
      if ((refFrameFlags & _refFlag(ref)) != 0 &&
          !cm.frameRefSf[ref - 1].isValid) {
        refFrameFlags &= ~_refFlag(ref);
      }
    }
    _encodeTiles();
    sf.skipEncodeFrame = sf.skipEncodeSb != 0 ? _getSkipEncodeFrame() : 0;
  }

  /// get_skip_encode_frame.
  int _getSkipEncodeFrame() {
    var intraCount = 0, interCount = 0;
    for (var j = 0; j < 4; ++j) {
      intraCount += cm.counts.intraInter[j * 2];
      interCount += cm.counts.intraInter[j * 2 + 1];
    }
    return ((intraCount << 2) < interCount &&
            cm.frameType != keyFrame &&
            cm.showFrame)
        ? 1
        : 0;
  }

  /// get_tile_offset.
  int _tileOffset(int idx, int mis, int log2) {
    final sbCols = ((mis + 7) & ~7) >> 3;
    final offset = ((idx * sbCols) >> log2) << 3;
    return _imin(offset, mis);
  }

  /// vp9_init_tile_data + encode_tiles.
  void _encodeTiles() {
    final tileCols = 1 << cm.log2TileCols;
    while (tileData.length < tileCols) {
      tileData.add(_TileData());
    }
    for (var col = 0; col < tileCols; ++col) {
      final t = tileData[col];
      t.miRowStart = 0;
      t.miRowEnd = cm.miRows;
      t.miColStart = _tileOffset(col, cm.miCols, cm.log2TileCols);
      t.miColEnd = _tileOffset(col + 1, cm.miCols, cm.log2TileCols);
    }
    tokens.clear();
    for (var col = 0; col < tileCols; ++col) {
      final t = tileData[col];
      x.tile = t;
      t.tokenStart = tokens.length;
      for (var miRow = t.miRowStart; miRow < t.miRowEnd; miRow += 8) {
        _encodeNonrdSbRow(t, miRow);
      }
      t.tokenEnd = tokens.length;
    }
  }

  /// encode_nonrd_sb_row.
  void _encodeNonrdSbRow(_TileData tile, int miRow) {
    leftContext.fillRange(0, leftContext.length, 0);
    leftSegContext.fillRange(0, leftSegContext.length, 0);
    for (var miCol = tile.miColStart; miCol < tile.miColEnd; miCol += 8) {
      final seg = cm.seg;
      final dummyRdc = _RdCost();
      final gridIdx = miBase + miRow * miStride + miCol;
      var partitionSearchType = sf.partitionSearchType;
      var bsize = block64x64;
      var segSkip = false;

      if (useSkinDetection != 0) _computeSkinSb(miRow, miCol);

      x.sourceVariance = _uintMax;
      for (var i = 0; i < 4; ++i) {
        x.predMv[2 * i] = _int16Max;
        x.predMv[2 * i + 1] = _int16Max;
      }
      x.colorSensitivity[0] = 0;
      x.colorSensitivity[1] = 0;
      x.sbIsSkin = 0;
      x.skipLowSourceSad = 0;
      x.lowvarHighsumdiff = 0;
      x.contentStateSb = 0;
      x.zeroTempSadSource = 0;
      x.sbUseMvPart = 0;
      x.sbMvcolPart = 0;
      x.sbMvrowPart = 0;
      x.sbPickmodePart = 0;
      x.arfFrameUsage = 0;
      x.lastgoldenFrameUsage = 0;

      if (computeSourceSadOnepass != 0 && sf.useSourceSad != 0) {
        final shift = source.yStride * (miRow << 3) + (miCol << 3);
        final sbOffset2 = ((cm.miCols + 7) >> 3) * (miRow >> 3) + (miCol >> 3);
        final sourceSad = _avgSourceSad(shift, sbOffset2);
        if (sf.adaptPartitionSourceSad != 0 &&
            (!cbr &&
                rc.isSrcFrameAltRef == 0 &&
                sourceSad > sf.adaptPartitionThresh &&
                (refreshGoldenFrame || refreshAltRefFrame))) {
          partitionSearchType = _referencePartition;
        }
      }

      if (seg.enabled) {
        final map = seg.updateMap ? segmentationMap : cm.lastFrameSegMap;
        final segmentId = _getSegmentId(map, block64x64, miRow, miCol);
        segSkip = seg.active(segmentId, segLvlSkip);
        if (segSkip) partitionSearchType = _fixedPartition;
      }

      switch (partitionSearchType) {
        case _varBasedPartition:
          _choosePartitioning(miRow, miCol);
          _nonrdUsePartition(
              gridIdx, miRow, miCol, block64x64, true, dummyRdc, pcRoot);
        case _mlBasedPartition:
          _getEstimatedPred(miRow, miCol);
          x.maxPartitionSize = block64x64;
          x.minPartitionSize = block8x8;
          x.sbPickmodePart = 1;
          _nonrdPickPartition(
              miRow, miCol, block64x64, dummyRdc, true, _int64Max, pcRoot);
        case _fixedPartition:
          if (!segSkip) bsize = sf.alwaysThisBlockSize;
          _setFixedPartitioning(gridIdx, miRow, miCol, bsize);
          _nonrdUsePartition(
              gridIdx, miRow, miCol, block64x64, true, dummyRdc, pcRoot);
        default:
          x.sbPickmodePart = 1;
          _setOffsets(miRow, miCol, block64x64);
          if (!cbr &&
              rc.highSourceSad != 0 &&
              speed < 6 &&
              !cm.frameIsIntraOnly &&
              (refreshGoldenFrame || refreshAltRefFrame)) {
            x.maxPartitionSize =
                (cm.width <= 352 && cm.height <= 288) ? block32x32 : block64x64;
            x.minPartitionSize = block8x8;
            _nonrdPickPartition(
                miRow, miCol, block64x64, dummyRdc, true, _int64Max, pcRoot);
          } else {
            _choosePartitioning(miRow, miCol);
            if (cm.frameIsIntraOnly) {
              _nonrdUsePartition(
                  gridIdx, miRow, miCol, block64x64, true, dummyRdc, pcRoot);
            } else {
              _nonrdSelectPartition(
                  gridIdx, miRow, miCol, block64x64, true, dummyRdc, pcRoot);
            }
          }
      }
    }
  }

  /// find_partition_size.
  static int _findPartitionSize(
      int bsize, int rowsLeft, int colsLeft, Int32List bhw) {
    if (rowsLeft <= 0 || colsLeft <= 0) return _imin(bsize, block8x8);
    for (; bsize > 0; bsize -= 3) {
      bhw[0] = num8x8BlocksHighLookup[bsize];
      bhw[1] = num8x8BlocksWideLookup[bsize];
      if (bhw[0] <= rowsLeft && bhw[1] <= colsLeft) break;
    }
    return bsize;
  }

  /// set_fixed_partitioning.
  void _setFixedPartitioning(int gridIdx, int miRow, int miCol, int bsize) {
    final tile = x.tile;
    final row8x8Remaining = tile.miRowEnd - miRow;
    final col8x8Remaining = tile.miColEnd - miCol;
    final bhw = Int32List(2)
      ..[0] = num8x8BlocksHighLookup[bsize]
      ..[1] = num8x8BlocksWideLookup[bsize];
    if (col8x8Remaining >= 8 && row8x8Remaining >= 8) {
      for (var r = 0; r < 8; r += bhw[0]) {
        for (var c = 0; c < 8; c += bhw[1]) {
          final index = gridIdx + r * miStride + c;
          miGrid[index] = mip[index];
          mip[index].sbType = bsize;
        }
      }
    } else {
      // set_partial_b64x64_partition.
      var bh = bhw[0];
      for (var r = 0; r < 8; r += bh) {
        var bw = bhw[1];
        for (var c = 0; c < 8; c += bw) {
          final index = gridIdx + r * miStride + c;
          miGrid[index] = mip[index];
          final t = Int32List(2)
            ..[0] = bh
            ..[1] = bw;
          mip[index].sbType = _findPartitionSize(
              bsize, row8x8Remaining - r, col8x8Remaining - c, t);
          bh = t[0];
          bw = t[1];
        }
      }
    }
  }

  /// set_mode_info_seg_skip.
  void _setModeInfoSegSkip(
      int txMode, int interpFilter, _RdCost rdCost, int bsize) {
    final mi = x.mi;
    var filterRef = _switchableInterpContext(x);
    if (interpFilter == bilinearFilter) {
      filterRef = bilinearFilter;
    } else if (filterRef == switchableFilters) {
      filterRef = eightTap;
    }
    mi.sbType = bsize;
    mi.mode = zeroMv;
    mi.txSize = _imin(maxTxsizeLookup[bsize], txModeToBiggestTxSize[txMode]);
    mi.skip = 1;
    mi.uvMode = dcPred;
    mi.ref0 = lastFrame;
    mi.ref1 = noRefFrame;
    mi.mv[0] = 0;
    mi.mv[1] = 0;
    mi.interpFilter = filterRef;
    mi.bmiMv[0] = 0;
    mi.bmiMv[1] = 0;
    x.skip = 1;
    rdCost.init();
  }

  /// nonrd_pick_sb_modes.
  void _nonrdPickSbModes(
      int miRow, int miCol, _RdCost rdCost, int bsize, _PickModeContext ctx) {
    _setOffsets(miRow, miCol, bsize);
    _setSegmentIndex(miRow, miCol, bsize);
    x.skipRecode = 0;
    final mi = x.mi;
    mi.sbType = bsize;
    // The mode search may write the entropy contexts: save them.
    final bs = _imax(bsize, block8x8);
    final n4w = num4x4BlocksWideLookup[bs];
    final n4h = num4x4BlocksHighLookup[bs];
    final sa = _ctxSaveA, sl = _ctxSaveL;
    for (var plane = 0; plane < 3; ++plane) {
      final pd = x.planes[plane];
      final nw = n4w >> pd.ssX, nh = n4h >> pd.ssY;
      sa.setRange(n4w * plane, n4w * plane + nw, aboveContext, pd.aboveCtx);
      sl.setRange(n4h * plane, n4h * plane + nh, leftContext, pd.leftCtx);
    }
    if (aqMode == 3 && cm.seg.enabled && _crBoosted(mi.segmentId)) {
      x.rdmult = cr.rdmult;
    }
    if (cm.frameIsIntraOnly) {
      if (sf.nonrdKeyframe == 0 && bsize < block16x16) {
        _rdPickIntraModeSb(rdCost, bsize, ctx, _int64Max);
      } else {
        _pickIntraMode(rdCost, bsize, ctx);
      }
    } else if (cm.seg.active(mi.segmentId, segLvlSkip)) {
      _setModeInfoSegSkip(cm.txMode, cm.interpFilter, rdCost, bsize);
    } else if (bsize >= block8x8) {
      if (rc.hybridIntraSceneChange != 0) {
        if (sf.nonrdKeyframe == 0 && bsize <= block8x8) {
          _rdPickIntraModeSb(rdCost, bsize, ctx, _int64Max);
        } else {
          _pickInterMode(miRow, miCol, rdCost, bsize, ctx);
        }
      } else {
        _pickInterMode(miRow, miCol, rdCost, bsize, ctx);
      }
    } else {
      throw UnsupportedError('vp9_pick_inter_mode_sub8x8');
    }
    _duplicateModeInfoInSb(miRow, miCol, bsize);
    for (var plane = 0; plane < 3; ++plane) {
      final pd = x.planes[plane];
      final nw = n4w >> pd.ssX, nh = n4h >> pd.ssY;
      aboveContext.setRange(pd.aboveCtx, pd.aboveCtx + nw, sa, n4w * plane);
      leftContext.setRange(pd.leftCtx, pd.leftCtx + nh, sl, n4h * plane);
    }
    if (rdCost.rate == _intMax) rdCost.reset();
    ctx.rate = rdCost.rate;
    ctx.dist = rdCost.dist;
  }

  /// Stores the picked mode into [ctx] (`ctx->mic = *xd->mi[0]` etc.).
  void _storeCtx(_PickModeContext ctx) {
    ctx.mic.copyFrom(x.mi);
    ctx.mbmiExt.copyFrom(x.mbmiExt);
    ctx.skipTxfm0 = x.skipTxfm[0];
    ctx.skip = x.skip;
  }

  /// fill_mode_info_sb.
  void _fillModeInfoSb(int miRow, int miCol, int bsize, _PcTree pcTree) {
    final bsl = bWidthLog2Lookup[bsize], hbs = (1 << bsl) ~/ 4;
    final partition = pcTree.partitioning;
    final subsize = _subsize(bsize, partition);
    if (miRow >= cm.miRows || miCol >= cm.miCols) return;
    void put(int r, int c, _PickModeContext ctx, int bs) {
      _setModeInfoOffsets(r, c);
      x.mi.copyFrom(ctx.mic);
      x.mbmiExt.copyFrom(ctx.mbmiExt);
      _duplicateModeInfoInSb(r, c, bs);
    }

    switch (partition) {
      case partitionNone:
        put(miRow, miCol, pcTree.none, bsize);
      case partitionVert:
        put(miRow, miCol, pcTree.vertical[0], subsize);
        if (miCol + hbs < cm.miCols) {
          put(miRow, miCol + hbs, pcTree.vertical[1], subsize);
        }
      case partitionHorz:
        put(miRow, miCol, pcTree.horizontal[0], subsize);
        if (miRow + hbs < cm.miRows) {
          put(miRow + hbs, miCol, pcTree.horizontal[1], subsize);
        }
      case partitionSplit:
        final s = pcTree.split!;
        _fillModeInfoSb(miRow, miCol, subsize, s[0]);
        _fillModeInfoSb(miRow, miCol + hbs, subsize, s[1]);
        _fillModeInfoSb(miRow + hbs, miCol, subsize, s[2]);
        _fillModeInfoSb(miRow + hbs, miCol + hbs, subsize, s[3]);
    }
  }

  /// pred_pixel_ready_reset.
  void _predPixelReadyReset(_PcTree pcTree, int bsize) {
    pcTree.none.predPixelReady = 0;
    pcTree.horizontal[0].predPixelReady = 0;
    pcTree.horizontal[1].predPixelReady = 0;
    pcTree.vertical[0].predPixelReady = 0;
    pcTree.vertical[1].predPixelReady = 0;
    if (bsize > block8x8) {
      final subsize = _subsize(bsize, partitionSplit);
      for (var i = 0; i < 4; ++i) {
        _predPixelReadyReset(pcTree.split![i], subsize);
      }
    }
  }

  /// ml_predict_var_partitioning.
  int _mlPredictVarPartitioning(int bsize, int miRow, int miCol) {
    Float32List w0, b0, w1, b1;
    switch (bsize) {
      case block64x64:
        w0 = _nnWeights64L0;
        b0 = _nnBias64L0;
        w1 = _nnWeights64L1;
        b1 = _nnBias64L1;
      case block32x32:
        w0 = _nnWeights32L0;
        b0 = _nnBias32L0;
        w1 = _nnWeights32L1;
        b1 = _nnBias32L1;
      case block16x16:
        w0 = _nnWeights16L0;
        b0 = _nnBias16L0;
        w1 = _nnWeights16L1;
        b1 = _nnBias16L1;
      default:
        return -1;
    }
    final thresh = speed <= 5 ? 1.25 : 0.0;
    final features = Float32List(6);
    final dcQ = vp9DcQuant(cm.baseQindex, 0);
    features[0] = _logf(_fr(_fr((dcQ * dcQ).toDouble()) / 256.0 + 1.0));
    _setupSrcPlanes(source, miRow, miCol);
    final bs = 4 * num4x4BlocksWideLookup[bsize];
    final subsize = _subsize(bsize, partitionSplit);
    final sbOffsetRow = 8 * (miRow & 7);
    final sbOffsetCol = 8 * (miCol & 7);
    final pred = x.estPred;
    final predOff = sbOffsetRow * 64 + sbOffsetCol;
    final src = x.planes[0].src;
    final bw = 4 * num4x4BlocksWideLookup[bsize];
    final bh = 4 * num4x4BlocksHighLookup[bsize];
    final variance =
        vpxVariance(src.buf, src.off, src.stride, pred, predOff, 64, bw, bh);
    final factor = variance == 0 ? 1.0 : _fr(1.0 / _fr(variance.toDouble()));
    features[1] = _logf(_fr(variance.toDouble() + 1.0));
    final sw = 4 * num4x4BlocksWideLookup[subsize];
    final sh = 4 * num4x4BlocksHighLookup[subsize];
    for (var i = 0; i < 4; ++i) {
      final xIdx = (i & 1) * bs ~/ 2;
      final yIdx = (i >> 1) * bs ~/ 2;
      final subVar = vpxVariance(src.buf, src.off + yIdx * src.stride + xIdx,
          src.stride, pred, predOff + yIdx * 64 + xIdx, 64, sw, sh);
      features[2 + i] =
          variance == 0 ? 1.0 : _fr(factor * _fr(subVar.toDouble()));
    }
    final score = _nnPredict(features, w0, b0, w1, b1);
    if (score > thresh) return partitionSplit;
    if (score < -thresh) return partitionNone;
    return -1;
  }

  /// store_pred_mv / load_pred_mv.
  void _storePredMv(_PickModeContext ctx) => ctx.predMv.setAll(0, x.predMv);
  void _loadPredMv(_PickModeContext ctx) => x.predMv.setAll(0, ctx.predMv);

  /// nonrd_pick_partition.
  void _nonrdPickPartition(int miRow, int miCol, int bsize, _RdCost rdCost,
      bool doRecon, int bestRd, _PcTree pcTree) {
    final ms = num8x8BlocksWideLookup[bsize] ~/ 2;
    final ctx = pcTree.none;
    final thisRdc = _RdCost(), sumRdc = _RdCost(), bestRdc = _RdCost();
    var doSplit = bsize >= block8x8;
    var doRect = true;
    final forceHorzSplit = miRow + ms >= cm.miRows;
    final forceVertSplit = miCol + ms >= cm.miCols;
    var partitionNoneAllowed = !forceHorzSplit && !forceVertSplit;
    var partitionHorzAllowed = !forceVertSplit && bsize >= block8x8;
    var partitionVertAllowed = !forceHorzSplit && bsize >= block8x8;
    final useMl = sf.partitionSearchType == _mlBasedPartition;

    if (speed >= 5) doRect = false;
    sumRdc.init();
    bestRdc.reset();
    bestRdc.rdcost = bestRd;

    if (sf.autoMinMaxPartitionSize != 0) {
      partitionNoneAllowed &=
          bsize <= x.maxPartitionSize && bsize >= x.minPartitionSize;
      partitionHorzAllowed &=
          (bsize <= x.maxPartitionSize && bsize > x.minPartitionSize) ||
              forceHorzSplit;
      partitionVertAllowed &=
          (bsize <= x.maxPartitionSize && bsize > x.minPartitionSize) ||
              forceVertSplit;
      doSplit &= bsize > x.minPartitionSize;
    }
    if (sf.useSquarePartitionOnly != 0) {
      partitionHorzAllowed &= forceHorzSplit;
      partitionVertAllowed &= forceVertSplit;
    }
    if (useMl) {
      if (partitionNoneAllowed || doSplit) doRect = false;
      if (partitionNoneAllowed && doSplit) {
        final p = _mlPredictVarPartitioning(bsize, miRow, miCol);
        if (p == partitionNone) doSplit = false;
        if (p == partitionSplit) partitionNoneAllowed = false;
      }
    }
    if (!partitionNoneAllowed && !doSplit) doRect = true;

    ctx.predPixelReady =
        !(partitionVertAllowed || partitionHorzAllowed || doSplit) ? 1 : 0;

    if (partitionNoneAllowed) {
      _nonrdPickSbModes(miRow, miCol, thisRdc, bsize, ctx);
      _storeCtx(ctx);
      if (thisRdc.rate != _intMax) {
        final pl = _partitionPlaneContext(miRow, miCol, bsize);
        thisRdc.rate += partitionCost[pl * 4 + partitionNone];
        thisRdc.rdcost = _rdcost(x.rdmult, x.rddiv, thisRdc.rate, thisRdc.dist);
        if (thisRdc.rdcost < bestRdc.rdcost) {
          bestRdc.copyFrom(thisRdc);
          if (bsize >= block8x8) pcTree.partitioning = partitionNone;
          if (!useMl) {
            var distBreakoutThr = sf.partitionSearchBreakoutDist;
            var rateBreakoutThr = sf.partitionSearchBreakoutRate;
            distBreakoutThr >>=
                8 - (bWidthLog2Lookup[bsize] + bHeightLog2Lookup[bsize]);
            rateBreakoutThr *= numPelsLog2Lookup[bsize];
            if (!x.lossless &&
                thisRdc.rate < rateBreakoutThr &&
                thisRdc.dist < distBreakoutThr) {
              doSplit = false;
              doRect = false;
            }
          }
        }
      }
    }

    _storePredMv(ctx);

    if (doSplit) {
      final pl = _partitionPlaneContext(miRow, miCol, bsize);
      sumRdc.rate += partitionCost[pl * 4 + partitionSplit];
      sumRdc.rdcost = _rdcost(x.rdmult, x.rddiv, sumRdc.rate, sumRdc.dist);
      final subsize = _subsize(bsize, partitionSplit);
      for (var i = 0; i < 4 && sumRdc.rdcost < bestRdc.rdcost; ++i) {
        final xIdx = (i & 1) * ms;
        final yIdx = (i >> 1) * ms;
        if (miRow + yIdx >= cm.miRows || miCol + xIdx >= cm.miCols) continue;
        _loadPredMv(ctx);
        _nonrdPickPartition(miRow + yIdx, miCol + xIdx, subsize, thisRdc, false,
            bestRdc.rdcost - sumRdc.rdcost, pcTree.split![i]);
        if (thisRdc.rate == _intMax) {
          sumRdc.reset();
        } else {
          sumRdc.rate += thisRdc.rate;
          sumRdc.dist += thisRdc.dist;
          sumRdc.rdcost += thisRdc.rdcost;
        }
      }
      if (sumRdc.rdcost < bestRdc.rdcost) {
        bestRdc.copyFrom(sumRdc);
        pcTree.partitioning = partitionSplit;
      } else {
        if (sf.lessRectangularCheck != 0) doRect &= !partitionNoneAllowed;
      }
    }

    if (partitionHorzAllowed && doRect) {
      final subsize = _subsize(bsize, partitionHorz);
      _loadPredMv(ctx);
      pcTree.horizontal[0].predPixelReady = 1;
      _nonrdPickSbModes(miRow, miCol, sumRdc, subsize, pcTree.horizontal[0]);
      _storeCtx(pcTree.horizontal[0]);
      if (sumRdc.rdcost < bestRdc.rdcost && miRow + ms < cm.miRows) {
        _loadPredMv(ctx);
        pcTree.horizontal[1].predPixelReady = 1;
        _nonrdPickSbModes(
            miRow + ms, miCol, thisRdc, subsize, pcTree.horizontal[1]);
        _storeCtx(pcTree.horizontal[1]);
        if (thisRdc.rate == _intMax) {
          sumRdc.reset();
        } else {
          final pl = _partitionPlaneContext(miRow, miCol, bsize);
          thisRdc.rate += partitionCost[pl * 4 + partitionHorz];
          sumRdc.rate += thisRdc.rate;
          sumRdc.dist += thisRdc.dist;
          sumRdc.rdcost = _rdcost(x.rdmult, x.rddiv, sumRdc.rate, sumRdc.dist);
        }
      }
      if (sumRdc.rdcost < bestRdc.rdcost) {
        bestRdc.copyFrom(sumRdc);
        pcTree.partitioning = partitionHorz;
      } else {
        _predPixelReadyReset(pcTree, bsize);
      }
    }

    if (partitionVertAllowed && doRect) {
      final subsize = _subsize(bsize, partitionVert);
      _loadPredMv(ctx);
      pcTree.vertical[0].predPixelReady = 1;
      _nonrdPickSbModes(miRow, miCol, sumRdc, subsize, pcTree.vertical[0]);
      _storeCtx(pcTree.vertical[0]);
      if (sumRdc.rdcost < bestRdc.rdcost && miCol + ms < cm.miCols) {
        _loadPredMv(ctx);
        pcTree.vertical[1].predPixelReady = 1;
        _nonrdPickSbModes(
            miRow, miCol + ms, thisRdc, subsize, pcTree.vertical[1]);
        _storeCtx(pcTree.vertical[1]);
        if (thisRdc.rate == _intMax) {
          sumRdc.reset();
        } else {
          final pl = _partitionPlaneContext(miRow, miCol, bsize);
          sumRdc.rate += partitionCost[pl * 4 + partitionVert];
          sumRdc.rate += thisRdc.rate;
          sumRdc.dist += thisRdc.dist;
          sumRdc.rdcost = _rdcost(x.rdmult, x.rddiv, sumRdc.rate, sumRdc.dist);
        }
      }
      if (sumRdc.rdcost < bestRdc.rdcost) {
        bestRdc.copyFrom(sumRdc);
        pcTree.partitioning = partitionVert;
      } else {
        _predPixelReadyReset(pcTree, bsize);
      }
    }

    rdCost.copyFrom(bestRdc);
    if (bestRdc.rate == _intMax) {
      rdCost.reset();
      return;
    }
    _fillModeInfoSb(miRow, miCol, bsize, pcTree);
    if (bestRdc.rate < _intMax && bestRdc.dist < _int64Max && doRecon) {
      _encodeSbRt(miRow, miCol, bsize == block64x64, bsize, pcTree);
    }
  }

  /// nonrd_select_partition.
  void _nonrdSelectPartition(int gridIdx, int miRow, int miCol, int bsize,
      bool outputEnabled, _RdCost rdCost, _PcTree pcTree) {
    final bsl = bWidthLog2Lookup[bsize], hbs = (1 << bsl) ~/ 4;
    final thisRdc = _RdCost();
    final subsizeRef = sf.adaptPartitionSourceSad != 0 ? block8x8 : block16x16;
    thisRdc.reset();
    if (miRow >= cm.miRows || miCol >= cm.miCols) return;
    var subsize = bsize >= block8x8 ? miGrid[gridIdx]!.sbType : block4x4;
    final partition = partitionLookup[bsl * blockSizes + subsize];

    void addRd() {
      if (thisRdc.rate != _intMax &&
          thisRdc.dist != _int64Max &&
          rdCost.rate != _intMax &&
          rdCost.dist != _int64Max) {
        rdCost.rate += thisRdc.rate;
        rdCost.dist += thisRdc.dist;
      }
    }

    if (bsize == block32x32 && subsize == block32x32) {
      x.maxPartitionSize = block32x32;
      x.minPartitionSize = block16x16;
      _nonrdPickPartition(
          miRow, miCol, bsize, rdCost, false, _int64Max, pcTree);
    } else if (bsize == block32x32 &&
        partition != partitionNone &&
        subsize >= subsizeRef) {
      x.maxPartitionSize = block32x32;
      x.minPartitionSize = block8x8;
      _nonrdPickPartition(
          miRow, miCol, bsize, rdCost, false, _int64Max, pcTree);
    } else if (bsize == block16x16 && partition != partitionNone) {
      x.maxPartitionSize = block16x16;
      x.minPartitionSize = block8x8;
      _nonrdPickPartition(
          miRow, miCol, bsize, rdCost, false, _int64Max, pcTree);
    } else {
      switch (partition) {
        case partitionNone:
          pcTree.none.predPixelReady = 1;
          _nonrdPickSbModes(miRow, miCol, rdCost, subsize, pcTree.none);
          _storeCtx(pcTree.none);
        case partitionVert:
          pcTree.vertical[0].predPixelReady = 1;
          _nonrdPickSbModes(miRow, miCol, rdCost, subsize, pcTree.vertical[0]);
          _storeCtx(pcTree.vertical[0]);
          if (miCol + hbs < cm.miCols) {
            pcTree.vertical[1].predPixelReady = 1;
            _nonrdPickSbModes(
                miRow, miCol + hbs, thisRdc, subsize, pcTree.vertical[1]);
            _storeCtx(pcTree.vertical[1]);
            addRd();
          }
        case partitionHorz:
          pcTree.horizontal[0].predPixelReady = 1;
          _nonrdPickSbModes(
              miRow, miCol, rdCost, subsize, pcTree.horizontal[0]);
          _storeCtx(pcTree.horizontal[0]);
          if (miRow + hbs < cm.miRows) {
            pcTree.horizontal[1].predPixelReady = 1;
            _nonrdPickSbModes(
                miRow + hbs, miCol, thisRdc, subsize, pcTree.horizontal[1]);
            _storeCtx(pcTree.horizontal[1]);
            addRd();
          }
        default:
          subsize = _subsize(bsize, partitionSplit);
          final s = pcTree.split!;
          _nonrdSelectPartition(
              gridIdx, miRow, miCol, subsize, outputEnabled, rdCost, s[0]);
          _nonrdSelectPartition(gridIdx + hbs, miRow, miCol + hbs, subsize,
              outputEnabled, thisRdc, s[1]);
          addRd();
          _nonrdSelectPartition(gridIdx + hbs * miStride, miRow + hbs, miCol,
              subsize, outputEnabled, thisRdc, s[2]);
          addRd();
          _nonrdSelectPartition(gridIdx + hbs * miStride + hbs, miRow + hbs,
              miCol + hbs, subsize, outputEnabled, thisRdc, s[3]);
          addRd();
      }
    }
    if (bsize == block64x64 && outputEnabled) {
      _encodeSbRt(miRow, miCol, true, bsize, pcTree);
    }
  }

  /// nonrd_use_partition.
  void _nonrdUsePartition(int gridIdx, int miRow, int miCol, int bsize,
      bool outputEnabled, _RdCost dummyCost, _PcTree pcTree) {
    final bsl = bWidthLog2Lookup[bsize], hbs = (1 << bsl) ~/ 4;
    if (miRow >= cm.miRows || miCol >= cm.miCols) return;
    var subsize = bsize >= block8x8 ? miGrid[gridIdx]!.sbType : block4x4;
    final partition = partitionLookup[bsl * blockSizes + subsize];
    if (outputEnabled && bsize != block4x4) {
      final ctx = _partitionPlaneContext(miRow, miCol, bsize);
      cm.counts.partition[ctx * 4 + partition]++;
    }
    switch (partition) {
      case partitionNone:
        pcTree.none.predPixelReady = 1;
        _nonrdPickSbModes(miRow, miCol, dummyCost, subsize, pcTree.none);
        _storeCtx(pcTree.none);
        _encodeBRt(miRow, miCol, outputEnabled, subsize, pcTree.none);
      case partitionVert:
        pcTree.vertical[0].predPixelReady = 1;
        _nonrdPickSbModes(miRow, miCol, dummyCost, subsize, pcTree.vertical[0]);
        _storeCtx(pcTree.vertical[0]);
        _encodeBRt(miRow, miCol, outputEnabled, subsize, pcTree.vertical[0]);
        if (miCol + hbs < cm.miCols && bsize > block8x8) {
          pcTree.vertical[1].predPixelReady = 1;
          _nonrdPickSbModes(
              miRow, miCol + hbs, dummyCost, subsize, pcTree.vertical[1]);
          _storeCtx(pcTree.vertical[1]);
          _encodeBRt(
              miRow, miCol + hbs, outputEnabled, subsize, pcTree.vertical[1]);
        }
      case partitionHorz:
        pcTree.horizontal[0].predPixelReady = 1;
        _nonrdPickSbModes(
            miRow, miCol, dummyCost, subsize, pcTree.horizontal[0]);
        _storeCtx(pcTree.horizontal[0]);
        _encodeBRt(miRow, miCol, outputEnabled, subsize, pcTree.horizontal[0]);
        if (miRow + hbs < cm.miRows && bsize > block8x8) {
          pcTree.horizontal[1].predPixelReady = 1;
          _nonrdPickSbModes(
              miRow + hbs, miCol, dummyCost, subsize, pcTree.horizontal[1]);
          _storeCtx(pcTree.horizontal[1]);
          _encodeBRt(
              miRow + hbs, miCol, outputEnabled, subsize, pcTree.horizontal[1]);
        }
      default:
        subsize = _subsize(bsize, partitionSplit);
        if (bsize == block8x8) {
          final leaf = pcTree.leafSplit![0];
          _nonrdPickSbModes(miRow, miCol, dummyCost, subsize, leaf);
          _encodeBRt(miRow, miCol, outputEnabled, subsize, leaf);
        } else {
          final s = pcTree.split!;
          _nonrdUsePartition(
              gridIdx, miRow, miCol, subsize, outputEnabled, dummyCost, s[0]);
          _nonrdUsePartition(gridIdx + hbs, miRow, miCol + hbs, subsize,
              outputEnabled, dummyCost, s[1]);
          _nonrdUsePartition(gridIdx + hbs * miStride, miRow + hbs, miCol,
              subsize, outputEnabled, dummyCost, s[2]);
          _nonrdUsePartition(gridIdx + hbs * miStride + hbs, miRow + hbs,
              miCol + hbs, subsize, outputEnabled, dummyCost, s[3]);
        }
    }
    if (partition != partitionSplit || bsize == block8x8) {
      _updatePartitionContext(miRow, miCol, subsize, bsize);
    }
  }

  /// get_estimated_pred.
  void _getEstimatedPred(int miRow, int miCol) {
    _setOffsets(miRow, miCol, block64x64);
    if (!cm.frameIsIntraOnly) {
      final mi = x.mi;
      final yv12 = _refFrameBuffer(lastFrame)!;
      final yv12G = _refFrameBuffer(goldenFrame);
      final bsize = block32x32 +
          (miCol + 4 < cm.miCols ? 1 : 0) * 2 +
          (miRow + 4 < cm.miRows ? 1 : 0);
      int ySadG;
      if (speed < 8 &&
          yv12G != null &&
          !identical(yv12G, yv12) &&
          (refFrameFlags & _goldFlag) != 0) {
        _setupPrePlanes(0, yv12G, miRow, miCol);
        ySadG = _sdf(bsize, x.planes[0].src, x.planes[0].pre[0]);
      } else {
        ySadG = _uintMax;
      }
      _setupPrePlanes(0, yv12, miRow, miCol);
      mi.ref0 = lastFrame;
      mi.ref1 = noRefFrame;
      mi.sbType = block64x64;
      mi.mv[0] = 0;
      mi.mv[1] = 0;
      mi.interpFilter = bilinearFilter;
      final ySad = _intProMotionEstimation(bsize, miRow, miCol, 0, 0);
      x.sbUseMvPart = 1;
      x.sbMvcolPart = mi.mv[1];
      x.sbMvrowPart = mi.mv[0];
      final ySadThr = sf.shortCircuitLowTempVar != 0 ? (ySad * 7) >> 3 : ySad;
      if (ySadG < ySadThr) {
        _setupPrePlanes(0, yv12G!, miRow, miCol);
        mi.ref0 = goldenFrame;
        mi.mv[0] = 0;
        mi.mv[1] = 0;
      } else {
        x.predMv[2 * lastFrame] = mi.mv[0];
        x.predMv[2 * lastFrame + 1] = mi.mv[1];
      }
      _setRefPtrs(mi.ref0, mi.ref1);
      x.planes[0].dst.set(x.estPred, 0, 64);
      _buildInterPredictorsSb(miRow, miCol, block64x64, 0, 2);
    } else {
      x.estPred.fillRange(0, 64 * 64, 128);
    }
  }

  // -------------------------------------------------------------------------
  // Encoding of the picked blocks.

  /// update_state_rt.
  void _updateStateRt(_PickModeContext ctx, int miRow, int miCol, int bsize) {
    final mi = x.mi;
    final seg = cm.seg;
    final bw = num8x8BlocksWideLookup[mi.sbType];
    final bh = num8x8BlocksHighLookup[mi.sbType];
    final xMis = _imin(bw, cm.miCols - miCol);
    final yMis = _imin(bh, cm.miRows - miRow);
    mi.copyFrom(ctx.mic);
    x.mbmiExt.copyFrom(ctx.mbmiExt);
    if (seg.enabled && aqMode != 0) {
      if (aqMode == 3 && cr.contentMode != 0) {
        _cyclicRefreshUpdateSegment(
            mi, miRow, miCol, bsize, ctx.rate, ctx.dist, x.skip);
      } else {
        final map = seg.updateMap ? segmentationMap : cm.lastFrameSegMap;
        mi.segmentId = _getSegmentId(map, bsize, miRow, miCol);
      }
      _initPlaneQuantizers();
    }
    if (mi.isInter) {
      _updateMvCount();
      if (cm.interpFilter == switchable) {
        final predCtx = _switchableInterpContext(x);
        cm.counts.switchableInterp[predCtx * 3 + mi.interpFilter]++;
      }
      if (mi.sbType < block8x8) {
        mi.mv[0] = mi.bmiMv[12];
        mi.mv[1] = mi.bmiMv[13];
        mi.mv[2] = mi.bmiMv[14];
        mi.mv[3] = mi.bmiMv[15];
      }
    }
    if (cm.usePrevFrameMvs || !cm.errorResilientMode) {
      final mvs = cm.curFrame.mvs!;
      for (var h = 0; h < yMis; ++h) {
        var o = ((miRow + h) * cm.miCols + miCol) * 6;
        for (var w = 0; w < xMis; ++w) {
          mvs[o] = mi.ref0;
          mvs[o + 1] = mi.ref1;
          mvs[o + 2] = mi.mv[0];
          mvs[o + 3] = mi.mv[1];
          mvs[o + 4] = mi.mv[2];
          mvs[o + 5] = mi.mv[3];
          o += 6;
        }
      }
    }
    x.skip = ctx.skip;
    x.skipTxfm[0] = (mi.segmentId != 0 || x.lossless) ? 0 : ctx.skipTxfm0;
  }

  /// vp9_update_mv_count.
  void _updateMvCount() {
    final mi = x.mi;
    if (mi.sbType < block8x8) {
      final n4w = num4x4BlocksWideLookup[mi.sbType];
      final n4h = num4x4BlocksHighLookup[mi.sbType];
      for (var idy = 0; idy < 2; idy += n4h) {
        for (var idx = 0; idx < 2; idx += n4w) {
          final i = idy * 2 + idx;
          if (mi.bmiMode[i] == newMv) _incMvs(mi, mi.bmiMv, i * 4);
        }
      }
    } else if (mi.mode == newMv) {
      _incMvs(mi, mi.mv, 0);
    }
  }

  /// inc_mvs.
  void _incMvs(ModeInfo mi, Int32List mvs, int off) {
    for (var i = 0; i < 1 + _b(mi.hasSecondRef); ++i) {
      final ref = i == 0 ? mi.ref0 : mi.ref1;
      final rr = x.mbmiExt.refMvs[(ref * 2) * 2];
      final rc = x.mbmiExt.refMvs[(ref * 2) * 2 + 1];
      _incMv(mvs[off + 2 * i] - rr, mvs[off + 2 * i + 1] - rc);
    }
  }

  /// vp9_inc_mv.
  void _incMv(int row, int col) {
    final counts = cm.counts;
    final j = _mvJoint(row, col);
    counts.mvJoints[j]++;
    if (j == 2 || j == 3) _incMvComponent(row, 0);
    if (j == 1 || j == 3) _incMvComponent(col, FrameCounts.mvcCountSize);
  }

  /// inc_mv_component (usehp = 1).
  void _incMvComponent(int v, int cb) {
    final c = cm.counts.mvComps;
    final s = v < 0 ? 1 : 0;
    c[cb + FrameCounts.cSign + s]++;
    final z = (s != 0 ? -v : v) - 1;
    final cls = _mvClass(z);
    final o = _mvOffset;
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

  /// encode_b_rt.
  void _encodeBRt(int miRow, int miCol, bool outputEnabled, int bsize,
      _PickModeContext ctx) {
    _setOffsets(miRow, miCol, bsize);
    _updateStateRt(ctx, miRow, miCol, bsize);
    _encodeSuperblock(outputEnabled, miRow, miCol, bsize, ctx);
    _updateStats();
    tokens.addEosb();
  }

  /// encode_sb_rt.
  void _encodeSbRt(
      int miRow, int miCol, bool outputEnabled, int bsize, _PcTree pcTree) {
    final bsl = bWidthLog2Lookup[bsize], hbs = (1 << bsl) ~/ 4;
    if (miRow >= cm.miRows || miCol >= cm.miCols) return;
    int ctx, subsize;
    if (bsize >= block8x8) {
      ctx = _partitionPlaneContext(miRow, miCol, bsize);
      subsize = miGrid[miBase + miRow * miStride + miCol]!.sbType;
    } else {
      ctx = 0;
      subsize = block4x4;
    }
    final partition = partitionLookup[bsl * blockSizes + subsize];
    if (outputEnabled && bsize != block4x4) {
      cm.counts.partition[ctx * 4 + partition]++;
    }
    switch (partition) {
      case partitionNone:
        _encodeBRt(miRow, miCol, outputEnabled, subsize, pcTree.none);
      case partitionVert:
        _encodeBRt(miRow, miCol, outputEnabled, subsize, pcTree.vertical[0]);
        if (miCol + hbs < cm.miCols && bsize > block8x8) {
          _encodeBRt(
              miRow, miCol + hbs, outputEnabled, subsize, pcTree.vertical[1]);
        }
      case partitionHorz:
        _encodeBRt(miRow, miCol, outputEnabled, subsize, pcTree.horizontal[0]);
        if (miRow + hbs < cm.miRows && bsize > block8x8) {
          _encodeBRt(
              miRow + hbs, miCol, outputEnabled, subsize, pcTree.horizontal[1]);
        }
      default:
        subsize = _subsize(bsize, partitionSplit);
        final s = pcTree.split!;
        _encodeSbRt(miRow, miCol, outputEnabled, subsize, s[0]);
        _encodeSbRt(miRow, miCol + hbs, outputEnabled, subsize, s[1]);
        _encodeSbRt(miRow + hbs, miCol, outputEnabled, subsize, s[2]);
        _encodeSbRt(miRow + hbs, miCol + hbs, outputEnabled, subsize, s[3]);
    }
    if (partition != partitionSplit || bsize == block8x8) {
      _updatePartitionContext(miRow, miCol, subsize, bsize);
    }
  }

  /// update_stats.
  void _updateStats() {
    final mi = x.mi;
    final bsize = mi.sbType;
    if (cm.frameIsIntraOnly) return;
    final counts = cm.counts;
    final inter = mi.isInter;
    final segRefActive = cm.seg.active(mi.segmentId, segLvlRefFrame);
    if (!segRefActive) {
      counts.intraInter[_intraInterContext(x) * 2 + _b(inter)]++;
      if (inter) {
        final ref0 = mi.ref0;
        if (mi.hasSecondRef) {
          throw UnsupportedError('compound prediction');
        } else {
          counts.singleRef[
              (_singleRefP1Context(x) * 2 + 0) * 2 + _b(ref0 != lastFrame)]++;
          if (ref0 != lastFrame) {
            counts.singleRef[(_singleRefP2Context(x) * 2 + 1) * 2 +
                _b(ref0 != goldenFrame)]++;
          }
        }
      }
    }
    if (inter && !cm.seg.active(mi.segmentId, segLvlSkip)) {
      final modeCtx = x.mbmiExt.modeContext[mi.ref0];
      if (bsize >= block8x8) {
        counts.interMode[modeCtx * 4 + _interOffset(mi.mode)]++;
      } else {
        final n4w = num4x4BlocksWideLookup[bsize];
        final n4h = num4x4BlocksHighLookup[bsize];
        for (var idy = 0; idy < 2; idy += n4h) {
          for (var idx = 0; idx < 2; idx += n4w) {
            counts.interMode[
                modeCtx * 4 + _interOffset(mi.bmiMode[idy * 2 + idx])]++;
          }
        }
      }
    }
  }

  /// sum_intra_stats.
  void _sumIntraStats(ModeInfo mi) {
    final counts = cm.counts;
    final bsize = mi.sbType;
    if (bsize < block8x8) {
      final n4w = num4x4BlocksWideLookup[bsize];
      final n4h = num4x4BlocksHighLookup[bsize];
      for (var idy = 0; idy < 2; idy += n4h) {
        for (var idx = 0; idx < 2; idx += n4w) {
          counts.yMode[mi.bmiMode[idy * 2 + idx]]++;
        }
      }
    } else {
      counts.yMode[sizeGroupLookup[bsize] * 10 + mi.mode]++;
    }
    counts.uvMode[mi.mode * 10 + mi.uvMode]++;
  }

  /// update_zeromv_cnt.
  void _updateZeromvCnt(ModeInfo mi, int miRow, int miCol, int bsize) {
    final mvRow = mi.mv[0], mvCol = mi.mv[1];
    final bw = num8x8BlocksWideLookup[bsize];
    final bh = num8x8BlocksHighLookup[bsize];
    final xmis = _imin(cm.miCols - miCol, bw);
    final ymis = _imin(cm.miRows - miRow, bh);
    final blockIndex = miRow * cm.miCols + miCol;
    for (var y = 0; y < ymis; y++) {
      for (var xx = 0; xx < xmis; xx++) {
        final mapOffset = blockIndex + y * cm.miCols + xx;
        if (mi.ref0 == lastFrame &&
            mi.isInter &&
            mi.segmentId <= _crSegmentIdBoost2) {
          if (_iabs(mvRow) < 8 && _iabs(mvCol) < 8) {
            if (consecZeroMv[mapOffset] < 255) consecZeroMv[mapOffset]++;
          } else {
            consecZeroMv[mapOffset] = 0;
          }
        }
      }
    }
  }

  /// encode_superblock.
  void _encodeSuperblock(bool outputEnabled, int miRow, int miCol, int bsize,
      _PickModeContext ctx) {
    final mi = x.mi;
    final segSkip = cm.seg.active(mi.segmentId, segLvlSkip);
    x.skipRecode = 0; // aq_mode is 0 or 3 with allow_skip_recode == 0
    x.skipOptimize = ctx.isCoded;
    ctx.isCoded = 1;
    x.useLp32x32fdct = sf.useLp32x32fdct;
    x.skipEncode = (!outputEnabled &&
            sf.skipEncodeFrame != 0 &&
            x.qIndex < _qidxSkipThresh)
        ? 1
        : 0;
    if (x.skipEncode != 0) return;
    final bs = _imax(bsize, block8x8);
    if (!mi.isInter) {
      mi.skip = 1;
      for (var plane = 0; plane < 3; ++plane) {
        _encodeIntraBlockPlane(bs, plane, true);
      }
      if (outputEnabled) _sumIntraStats(mi);
      _tokenizeSb(!outputEnabled, segSkip, bs);
    } else {
      final isCompound = mi.hasSecondRef;
      _setRefPtrs(mi.ref0, mi.ref1);
      for (var ref = 0; ref < 1 + _b(isCompound); ++ref) {
        final cfg = _refFrameBuffer(ref == 0 ? mi.ref0 : mi.ref1)!;
        _setupPrePlanes(ref, cfg, miRow, miCol);
      }
      if (!(sf.reuseInterPredSby != 0 && ctx.predPixelReady != 0) || segSkip) {
        _buildInterPredictorsSb(miRow, miCol, bs, 0, 0);
      }
      _buildInterPredictorsSb(miRow, miCol, bs, 1, 2);
      _encodeSb(bs, miRow, miCol, outputEnabled);
      _tokenizeSb(!outputEnabled, segSkip, bs);
    }
    if (outputEnabled) {
      if (cm.txMode == txModeSelect &&
          mi.sbType >= block8x8 &&
          !(mi.isInter && mi.skip != 0)) {
        final ctxT = _txSizeContext(x);
        final maxTx = maxTxsizeLookup[bsize];
        final c = cm.counts;
        if (maxTx == tx32x32) {
          c.tx32[ctxT * 4 + mi.txSize]++;
        } else if (maxTx == tx16x16) {
          c.tx16[ctxT * 3 + mi.txSize]++;
        } else {
          c.tx8[ctxT * 2 + mi.txSize]++;
        }
      } else {
        if (mi.isInter) {
          mi.txSize =
              _imin(txModeToBiggestTxSize[cm.txMode], maxTxsizeLookup[bsize]);
        } else {
          mi.txSize = bsize >= block8x8 ? mi.txSize : tx4x4;
        }
      }
      txTotals[mi.txSize]++;
      txTotals[_uvTxSize(mi, 1, 1)]++;
      if (cm.seg.enabled && aqMode == 3 && cr.contentMode != 0) {
        _cyclicRefreshUpdateSbPostencode(mi, miRow, miCol, bsize);
      }
      _updateZeromvCnt(mi, miRow, miCol, bsize);
    }
  }
}

/// INTER_OFFSET.
int _interOffset(int mode) => mode - nearestMv;

final Uint8List _ctxSaveA = Uint8List(16 * 3);
final Uint8List _ctxSaveL = Uint8List(16 * 3);
