part of '../encoder.dart';

// MODE (oxcf->mode).
const int _modeGood = 0, _modeRealtime = 2;

/// `VP9_COMP` + `VP9EncoderConfig` + the cx_iface state: the encoder.
final class _Enc {
  _Enc(this.cfg) {
    _createCompressor();
  }

  final Vp9EncoderConfig cfg;
  final Vp9Common cm = Vp9Common();

  // ---- oxcf --------------------------------------------------------------
  int mode = _modeGood;
  int speed = 0;
  bool cbr = true;
  int targetBandwidth = 0;
  int keyFreq = 0;
  bool autoKey = true;
  int bestAllowedQ = 0, worstAllowedQ = 0;
  int aqMode = 0;
  int drop_ = 0;
  double initFramerate = 30;
  int timebaseTsNum = 0, timebaseTsDen = 1;

  // ---- rate control and friends -----------------------------------------
  final _RateControl rc = _RateControl();
  final _SpeedFeatures sf = _SpeedFeatures();
  final _CyclicRefresh cr = _CyclicRefresh();
  final _NoiseEstimate ne = _NoiseEstimate();
  final _RdOpt rd = _RdOpt();
  final Vp9Quants quants = Vp9Quants();
  double framerate = 30;
  int deadlineModePreviousFrame = _modeGood;
  int lastFrameDropped = 0;
  int frameFlags = 0;
  int refFrameFlags = 0;
  bool refreshLastFrame = true;
  bool refreshGoldenFrame = false;
  bool refreshAltRefFrame = false;
  int lstFbIdx = 0, gldFbIdx = 1, altFbIdx = 2;
  int encodeBreakout = 0;
  final Int32List segmentEncodeBreakout = Int32List(maxSegments);
  int allowCompInterInter = 0;
  int useSkinDetection = 0;
  int computeSourceSadOnepass = 0;
  int resizePending = 0;
  int maxMvMagnitude = 0;
  int mvStepParam = 0;
  int maxCopiedFrame = 0;
  int staticMbPct = 0;

  // Variance-based partition thresholds.
  final Int64List vbpThresholds = Int64List(4);
  int vbpThresholdSad = 0, vbpThresholdCopy = 0, vbpThresholdMinmax = 0;
  int vbpBsizeMin = block8x8;

  // Timestamps (ticks).
  int firstTimeStampEver = _int64Max;
  int lastTimeStampSeen = 0, lastEndTimeStampSeen = 0;
  bool ptsOffsetInitialized = false;
  int ptsOffset = 0;
  int nextPts = 0;
  int fixedKfCntr = 0;

  // ---- frame buffers ----------------------------------------------------
  /// The lookahead (current and previous source frames).
  final List<FrameBuffer> lookahead = [FrameBuffer(), FrameBuffer()];
  int lookaheadIdx = 0;
  late FrameBuffer source;
  FrameBuffer? lastSource;

  // Per-mi maps.
  Uint8List segmentationMap = Uint8List(0);
  Uint8List consecZeroMv = Uint8List(0);
  Uint8List skinMap = Uint8List(0);
  Uint8List prevPartition = Uint8List(0);
  Int8List prevSegmentId = Int8List(0);
  Uint8List prevVarianceLow = Uint8List(0);
  Uint8List copiedFrameCnt = Uint8List(0);
  Uint8List? contentStateSbFd;

  // Mode info: two pools/grids swapped after each shown frame (mip /
  // prev_mip, mi_grid_base / prev_mi_grid_base).
  int miStride = 0, miAllocSize = 0;
  List<ModeInfo> mip = const [], prevMip = const [];
  List<ModeInfo?> miGrid = const [], prevMiGrid = const [];
  int get miBase => miStride + 1;
  List<_MbmiExt> mbmiExtBase = const [];
  int mbs = 0;

  // Contexts.
  Uint8List aboveContext = Uint8List(0); // 3 planes x 2 * aligned mi cols
  Uint8List aboveSegContext = Uint8List(0);
  final Uint8List leftContext = Uint8List(3 * 16);
  final Uint8List leftSegContext = Uint8List(8);

  // Tiles.
  final List<_TileData> tileData = [];

  // ---- costs -------------------------------------------------------------
  final Int32List yModeCosts = Int32List(10 * 10 * 10);
  final Int32List mbmodeCost = Int32List(10);
  final Int32List intraUvModeCost = Int32List(2 * 10 * 10);
  final Int32List switchableInterpCosts = Int32List(4 * 3);
  final Int32List txSizeCost = Int32List(3 * 2 * 4);
  final Int32List partitionCost = Int32List(16 * 4);
  final Int32List interModeCost = Int32List(7 * 4);
  final Int32List nmvjointcost = Int32List(4);
  final List<Int32List> nmvcost = [
    Int32List(2 * _mvMax + 1),
    Int32List(2 * _mvMax + 1)
  ];
  final List<Int32List> nmvcostHp = [
    Int32List(2 * _mvMax + 1),
    Int32List(2 * _mvMax + 1)
  ];
  final Int32List nmvjointsadcost = Int32List(4);
  final Int32List nmvsadcost = Int32List(2 * _mvMax + 1);

  /// token_costs[tx][plane][ref][band][skip][ctx][token] (rd path).
  final Int32List tokenCosts = Int32List(4 * 2 * 2 * 6 * 2 * 6 * 12);

  // ---- MACROBLOCK / MACROBLOCKD -------------------------------------------
  late final _Mb x = _Mb();
  final _PcTree pcRoot = _PcTree(block64x64);

  // ---- frame state ------------------------------------------------------
  int frameToShowIdx = -1;
  final Uint8List lastFrameSegMapCopy = Uint8List(0);

  // ===================================================================
  // Creation / configuration.

  /// set_encoder_config (the fields the real-time path uses).
  void _setEncoderConfig() {
    var fr = cfg.timebaseDen / cfg.timebaseNum;
    if (fr > 180) fr = 30;
    initFramerate = fr;
    // g_timebase_in_ts = timebase * TICKS_PER_SEC, reduced.
    var num = cfg.timebaseNum * _ticksPerSec, den = cfg.timebaseDen;
    final g = _gcd(num, den);
    timebaseTsNum = num ~/ g;
    timebaseTsDen = den ~/ g;
    mode = _modeGood;
    cbr = cfg.rateControl == Vp9RateControl.cbr;
    final rawTargetRate =
        (cfg.width * cfg.height * 8 * 3 * initFramerate / 1000).toInt();
    var kbps = cfg.targetBitrateKbps;
    if (rawTargetRate < kbps) kbps = rawTargetRate;
    if (kbps > 1000000) kbps = 1000000;
    targetBandwidth = 1000 * kbps;
    bestAllowedQ = _quantizerToQindex[cfg.minQuantizer];
    worstAllowedQ = _quantizerToQindex[cfg.maxQuantizer];
    autoKey = cfg.autoKeyframes && cfg.kfMinDist != cfg.kfMaxDist;
    keyFreq = cfg.kfMaxDist;
    speed = cfg.speed;
    aqMode = cfg.aqMode;
  }

  static int _gcd(int a, int b) {
    while (b != 0) {
      final t = a % b;
      a = b;
      b = t;
    }
    return a;
  }

  /// vp9_create_compressor + init_config + vp9_rc_init.
  void _createCompressor() {
    _setEncoderConfig();
    framerate = initFramerate;
    cm.profile = 0;
    cm.bitDepth = 8;
    cm.width = cfg.width;
    cm.height = cfg.height;
    cm.subsamplingX = 1;
    cm.subsamplingY = 1;
    _allocCompressorData();
    _changeConfig();
    staticMbPct = 0;
    refFrameFlags = 0;
    lstFbIdx = 0;
    gldFbIdx = 1;
    altFbIdx = 2;
    ne.init(cm.width, cm.height);
    _rcInit();
    _reallocSegmentationMaps();
    skinMap = Uint8List(cm.miRows * cm.miCols);
    consecZeroMv = Uint8List(cm.miRows * cm.miCols);
    firstTimeStampEver = _int64Max;
    // cal_nmvjointsadcost / cal_nmvsadcosts.
    nmvjointsadcost[0] = 600;
    nmvjointsadcost[1] = 300;
    nmvjointsadcost[2] = 300;
    nmvjointsadcost[3] = 300;
    final f = Float32List(1);
    for (var i = 1; i <= _mvMax; i++) {
      f[0] = math.log(8 * i) / math.ln2;
      final z = (256 * (2 * (f[0] + .6))).toInt();
      nmvsadcost[_mvMax + i] = z;
      nmvsadcost[_mvMax - i] = z;
    }
    quants.init(0, 0, 0, cfg.sharpness);
    cm.lf.updateSharpness(0);
    for (var i = 0; i < 4; i++) {
      // vp9_setup_scale_factors_for_frame for the refs happens per frame.
    }
    // The controls (each vpx_codec_control re-applies the config).
    _changeConfig();
  }

  static const List<int> _quantizerToQindex = [
    0, 4, 8, 12, 16, 20, 24, 28, 32, 36, 40, 44, 48, //
    52, 56, 60, 64, 68, 72, 76, 80, 84, 88, 92, 96, 100,
    104, 108, 112, 116, 120, 124, 128, 132, 136, 140, 144, 148, 152,
    156, 160, 164, 168, 172, 176, 180, 184, 188, 192, 196, 200, 204,
    208, 212, 216, 220, 224, 228, 232, 236, 240, 244, 249, 255,
  ];

  /// vp9_set_mb_mi.
  void _setMbMi(int width, int height) {
    cm.miCols = ((width + 7) & ~7) >> 3;
    cm.miRows = ((height + 7) & ~7) >> 3;
    miStride = cm.miCols + 8;
    mbs = ((cm.miRows + 1) >> 1) * ((cm.miCols + 1) >> 1);
  }

  /// alloc_compressor_data (vp9_alloc_context_buffers + the mi pools).
  void _allocCompressorData() {
    _setMbMi(cm.width, cm.height);
    final n = miStride * (cm.miRows + 8);
    mip = List.generate(n, (_) => ModeInfo());
    prevMip = List.generate(n, (_) => ModeInfo());
    miGrid = List<ModeInfo?>.filled(n, null);
    prevMiGrid = List<ModeInfo?>.filled(n, null);
    miAllocSize = n;
    final alignedMiCols = (cm.miCols + 7) & ~7;
    aboveContext = Uint8List(2 * alignedMiCols * 3);
    aboveSegContext = Uint8List(alignedMiCols);
    final segN = cm.miRows * cm.miCols;
    cm.segMapArray[0] = Uint8List(segN);
    cm.segMapArray[1] = Uint8List(segN);
    cm.segMapAllocSize = segN;
    cm.segMapIdx = 0;
    cm.prevSegMapIdx = 1;
    cm.lfmStride = alignedMiCols >> 3;
    cm.lfm = List.generate(
        ((cm.miRows + 7) >> 3) * cm.lfmStride, (_) => LoopFilterMask());
    mbmiExtBase = List.generate(segN, (_) => _MbmiExt());
  }

  /// realloc_segmentation_maps.
  void _reallocSegmentationMaps() {
    final n = cm.miRows * cm.miCols;
    segmentationMap = Uint8List(n);
    cr.map = Int8List(n);
    cr.lastCodedQMap = Uint8List(n)..fillRange(0, n, _maxq);
    cr.counterEncodeMaxqSceneChange = 0;
    cr.contentMode = 1;
  }

  /// alloc_copy_partition_data.
  void _allocCopyPartitionData() {
    if (prevPartition.isEmpty) {
      prevPartition = Uint8List(miStride * cm.miRows);
    }
    final sbN = (miStride >> 3) * ((cm.miRows >> 3) + 1);
    if (prevSegmentId.isEmpty) prevSegmentId = Int8List(sbN);
    if (prevVarianceLow.isEmpty) prevVarianceLow = Uint8List(sbN * 25);
    if (copiedFrameCnt.isEmpty) copiedFrameCnt = Uint8List(sbN);
  }

  /// vp9_change_config.
  void _changeConfig() {
    quants.init(0, 0, 0, cfg.sharpness);
    rc.baselineGfInterval = (_minGfInterval + _maxGfInterval) ~/ 2;
    refreshGoldenFrame = false;
    refreshLastFrame = true;
    cm.refreshFrameContext = true;
    cm.resetFrameContext = 0;
    _resetSegmentFeatures();
    _setHighPrecisionMv(false);
    for (var i = 0; i < maxSegments; i++) {
      segmentEncodeBreakout[i] = cfg.staticThreshold;
    }
    encodeBreakout = cfg.staticThreshold;
    _setRcBufferSizes();
    _newFramerate(framerate);
    rc.worstQuality = worstAllowedQ;
    rc.bestQuality = bestAllowedQ;
    cm.interpFilter = sf.defaultInterpFilter;
    cm.renderWidth = cfg.width;
    cm.renderHeight = cfg.height;
    if (cm.currentVideoFrame == 0) _updateFrameSize();
    _checkResetRcFlag();
    _setTileLimits();
  }

  /// vp9_reset_segment_features.
  void _resetSegmentFeatures() {
    final seg = cm.seg;
    seg.enabled = false;
    seg.updateMap = false;
    seg.updateData = false;
    seg.absDelta = 0;
    seg.treeProbs.fillRange(0, 7, 255);
    seg.predProbs.fillRange(0, 3, 255);
    seg.clearAll();
  }

  void _setHighPrecisionMv(bool allow) {
    cm.allowHighPrecisionMv = allow;
  }

  /// update_frame_size.
  void _updateFrameSize() {
    _setMbMi(cm.width, cm.height);
    // vp9_init_context_buffers: setup_mi + clear last_frame_seg_map.
    for (final m in mip) {
      m.clear();
    }
    for (var i = 0; i < miStride; i++) {
      prevMip[i].clear();
    }
    for (var i = 1; i < cm.miRows + 1; ++i) {
      prevMip[i * miStride].clear();
    }
    miGrid.fillRange(0, miGrid.length, null);
    final n = cm.miRows * cm.miCols;
    cm.lastFrameSegMap.fillRange(0, n, 0);
    for (final e in mbmiExtBase) {
      e.refMvs.fillRange(0, 16, 0);
      e.modeContext.fillRange(0, 4, 0);
    }
  }

  /// set_tile_limits.
  void _setTileLimits() {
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
    cm.log2TileCols = _clampI(cfg.log2TileColumns, minLog2, maxLog2);
    cm.log2TileRows = 0;
  }

  /// vp9_new_framerate.
  void _newFramerate(double fr) {
    framerate = fr < 0.1 ? 30 : fr;
    _rcUpdateFramerate();
  }

  /// vp9_check_reset_rc_flag.
  void _checkResetRcFlag() {
    if (cm.currentVideoFrame > 1) {
      if (rc.avgFrameBandwidth ~/ 3 > (rc.lastAvgFrameBandwidth >> 1) ||
          rc.avgFrameBandwidth < (rc.lastAvgFrameBandwidth >> 1)) {
        rc.rc1Frame = 0;
        rc.rc2Frame = 0;
        rc.bitsOffTarget = rc.optimalBufferLevel;
        rc.bufferLevel = rc.optimalBufferLevel;
      }
    }
  }

  /// vp9_set_rc_buffer_sizes.
  void _setRcBufferSizes() {
    final bandwidth = targetBandwidth;
    final starting = cfg.bufferInitialSizeMs;
    final optimal = cfg.bufferOptimalSizeMs;
    final maximum = cfg.bufferSizeMs;
    rc.startingBufferLevel = starting * bandwidth ~/ 1000;
    rc.optimalBufferLevel =
        optimal == 0 ? bandwidth ~/ 8 : optimal * bandwidth ~/ 1000;
    rc.maximumBufferSize =
        maximum == 0 ? bandwidth ~/ 8 : maximum * bandwidth ~/ 1000;
    rc.bitsOffTarget = _imin(rc.bitsOffTarget, rc.maximumBufferSize);
    rc.bufferLevel = _imin(rc.bufferLevel, rc.maximumBufferSize);
  }

  /// encoder_set_config with a new bitrate.
  void setBitrate(int kbps) {
    cfg.targetBitrateKbps = kbps;
    _setEncoderConfig();
    _changeConfig();
  }

  // ===================================================================
  // Encoding.

  /// encoder_encode for one frame (deadline VPX_DL_REALTIME).
  Uint8List encode(Uint8List y, Uint8List u, Uint8List v, int yStride,
      int uvStride, int pts, int duration, bool forceKeyframe) {
    nextPts = pts + duration;
    // pick_quickcompress_mode.
    if (mode != _modeRealtime) {
      mode = _modeRealtime;
      _changeConfig();
    }
    var flags = forceKeyframe ? 1 : 0;
    if (cfg.autoKeyframes && cfg.kfMinDist == cfg.kfMaxDist) {
      if (++fixedKfCntr > cfg.kfMinDist) {
        flags = 1;
        fixedKfCntr = 1;
      }
    }
    if (!ptsOffsetInitialized) {
      ptsOffset = pts;
      ptsOffsetInitialized = true;
    }
    if (pts < ptsOffset) throw ArgumentError('pts is smaller than initial pts');
    final rel = pts - ptsOffset;
    final tsStart = rel * timebaseTsNum ~/ timebaseTsDen;
    final tsEnd = (rel + duration) * timebaseTsNum ~/ timebaseTsDen;
    _receiveRawFrame(y, u, v, yStride, uvStride);
    return _getCompressedData(tsStart, tsEnd, flags);
  }

  /// vp9_receive_raw_frame + vp9_lookahead_push: copies the source into the
  /// next lookahead buffer with extended borders (vp9_copy_and_extend_frame).
  void _receiveRawFrame(
      Uint8List y, Uint8List u, Uint8List v, int yStride, int uvStride) {
    lookaheadIdx ^= 1;
    final b = lookahead[lookaheadIdx];
    b.realloc(cm.width, cm.height, 1, 1, border: _encBorder);
    // The input image's y_width is the width rounded up to the chroma
    // alignment (vpx_img_wrap).
    final imgYWidth = (cm.width + 1) & ~1;
    final imgYHeight = (cm.height + 1) & ~1;
    final imgUvWidth = (1 + imgYWidth) >> 1;
    final imgUvHeight = (1 + imgYHeight) >> 1;
    final erY = _imax(imgYWidth + 16, (imgYWidth + 63) & ~63) - cm.width;
    final ebY = _imax(imgYHeight + 16, (imgYHeight + 63) & ~63) - cm.height;
    final uvWss = imgUvWidth != imgYWidth ? 1 : 0;
    final uvHss = imgUvHeight != imgYHeight ? 1 : 0;
    _copyAndExtendPlane(y, 0, yStride, b.planes[0], b.planeOffset[0], b.yStride,
        cm.width, cm.height, 16, 16, ebY, erY);
    _copyAndExtendPlane(
        u,
        0,
        uvStride,
        b.planes[1],
        b.planeOffset[1],
        b.uvStride,
        b.uvCropWidth,
        b.uvCropHeight,
        16 >> uvHss,
        16 >> uvWss,
        ebY >> uvHss,
        erY >> uvWss);
    _copyAndExtendPlane(
        v,
        0,
        uvStride,
        b.planes[2],
        b.planeOffset[2],
        b.uvStride,
        b.uvCropWidth,
        b.uvCropHeight,
        16 >> uvHss,
        16 >> uvWss,
        ebY >> uvHss,
        erY >> uvWss);
  }

  /// copy_and_extend_plane (vp9_extend.c).
  static void _copyAndExtendPlane(Uint8List src, int so, int sp, Uint8List dst,
      int dOff, int dp, int w, int h, int et, int el, int eb, int er) {
    var s = so, d = dOff;
    for (var i = 0; i < h; i++) {
      dst.fillRange(d - el, d, src[s]);
      dst.setRange(d, d + w, src, s);
      dst.fillRange(d + w, d + w + er, src[s + w - 1]);
      s += sp;
      d += dp;
    }
    final lineSize = el + er + w;
    final top = dOff - el, bottom = dOff + dp * (h - 1) - el;
    for (var i = 1; i <= et; i++) {
      dst.setRange(top - i * dp, top - i * dp + lineSize, dst, top);
    }
    for (var i = 1; i <= eb; i++) {
      dst.setRange(bottom + i * dp, bottom + i * dp + lineSize, dst, bottom);
    }
  }

  /// vpx_extend_frame_borders / extend_frame (yv12extend.c).
  static void _extendFrameBorders(FrameBuffer b, int extSize) {
    final cW = b.uvCropWidth, cH = b.uvCropHeight;
    final ssX = b.uvWidth < b.yWidth ? 1 : 0;
    final ssY = b.uvHeight < b.yHeight ? 1 : 0;
    final cEt = extSize >> ssY, cEl = extSize >> ssX;
    final cEb = cEt + b.uvHeight - b.uvCropHeight;
    final cEr = cEl + b.uvWidth - b.uvCropWidth;
    _extendPlane(
        b.planes[0],
        b.planeOffset[0],
        b.yStride,
        b.yCropWidth,
        b.yCropHeight,
        extSize,
        extSize,
        extSize + b.yHeight - b.yCropHeight,
        extSize + b.yWidth - b.yCropWidth);
    _extendPlane(
        b.planes[1], b.planeOffset[1], b.uvStride, cW, cH, cEt, cEl, cEb, cEr);
    _extendPlane(
        b.planes[2], b.planeOffset[2], b.uvStride, cW, cH, cEt, cEl, cEb, cEr);
  }

  static void _extendPlane(Uint8List p, int o, int stride, int w, int h, int et,
      int el, int eb, int er) {
    var row = o;
    for (var i = 0; i < h; i++) {
      p.fillRange(row - el, row, p[row]);
      p.fillRange(row + w, row + w + er, p[row + w - 1]);
      row += stride;
    }
    final lineSize = el + er + w;
    final top = o - el, bottom = o + stride * (h - 1) - el;
    for (var i = 1; i <= et; i++) {
      p.setRange(top - i * stride, top - i * stride + lineSize, p, top);
    }
    for (var i = 1; i <= eb; i++) {
      p.setRange(
          bottom + i * stride, bottom + i * stride + lineSize, p, bottom);
    }
  }

  /// get_free_fb.
  int _getFreeFb() {
    for (var i = 0; i < frameBuffers; i++) {
      if (cm.frameBufs[i].refCount == 0) {
        cm.frameBufs[i].refCount = 1;
        return i;
      }
    }
    throw StateError('no free frame buffer');
  }

  /// ref_cnt_fb.
  void _refCntFb(Int32List map, int idx, int newIdx) {
    final old = map[idx];
    if (old >= 0 && cm.frameBufs[old].refCount > 0) {
      cm.frameBufs[old].refCount--;
    }
    map[idx] = newIdx;
    cm.frameBufs[newIdx].refCount++;
  }

  int _refFrameBufIdx(int ref) {
    final mapIdx = ref == lastFrame
        ? lstFbIdx
        : (ref == goldenFrame ? gldFbIdx : altFbIdx);
    return cm.refFrameMap[mapIdx];
  }

  /// get_ref_frame_buffer.
  FrameBuffer? _refFrameBuffer(int ref) {
    final i = _refFrameBufIdx(ref);
    return i >= 0 ? cm.frameBufs[i] : null;
  }

  /// adjust_frame_rate.
  void _adjustFrameRate(int tsStart, int tsEnd) {
    int thisDuration;
    var step = 0;
    if (tsStart == firstTimeStampEver) {
      thisDuration = tsEnd - tsStart;
      step = 1;
    } else {
      final lastDuration = lastEndTimeStampSeen - lastTimeStampSeen;
      thisDuration = tsEnd - lastEndTimeStampSeen;
      if (lastDuration != 0) {
        step = ((thisDuration - lastDuration) * 10 ~/ lastDuration);
      }
    }
    if (thisDuration != 0) {
      if (step != 0) {
        _newFramerate(10000000.0 / thisDuration);
      } else {
        final interval =
            math.min((tsEnd - firstTimeStampEver).toDouble(), 10000000.0);
        var avgDuration = 10000000.0 / framerate;
        avgDuration *= (interval - avgDuration + thisDuration);
        avgDuration /= interval;
        _newFramerate(10000000.0 / avgDuration);
      }
    }
    lastTimeStampSeen = tsStart;
    lastEndTimeStampSeen = tsEnd;
  }

  /// vp9_get_compressed_data (one-pass, no lag).
  Uint8List _getCompressedData(int tsStart, int tsEnd, int flags) {
    _setHighPrecisionMv(true); // ALTREF_HIGH_PRECISION_MV
    cm.resetFrameContext = 0;
    cm.refreshFrameContext = true;
    refreshLastFrame = true;
    refreshGoldenFrame = false;
    refreshAltRefFrame = false;

    lastSource = cm.currentVideoFrame > 0 ? lookahead[lookaheadIdx ^ 1] : null;
    source = lookahead[lookaheadIdx];
    cm.showFrame = true;
    cm.intraOnly = false;
    rc.isSrcFrameAltRef = 0;

    frameFlags = (flags & 1) != 0 ? _frameFlagsKey : 0;
    if (tsStart < firstTimeStampEver) {
      firstTimeStampEver = tsStart;
      lastEndTimeStampSeen = tsStart;
    }
    _adjustFrameRate(tsStart, tsEnd);

    if (cm.newFbIdx >= 0) cm.frameBufs[cm.newFbIdx].refCount--;
    cm.newFbIdx = _getFreeFb();

    final out = _pass0Encode();

    if (cm.refreshFrameContext) {
      cm.frameContextsData[cm.frameContextIdx].setAll(0, cm.fc);
    }
    return out;
  }

  /// Pass0Encode.
  Uint8List _pass0Encode() {
    if (cbr) {
      _rcGetOnePassCbrParams();
    } else {
      _rcGetOnePassVbrParams();
    }
    return _encodeFrameToDataRate();
  }

  /// encode_frame_to_data_rate.
  Uint8List _encodeFrameToDataRate() {
    // set_ref_sign_bias: all references precede the frame.
    cm.refFrameSignBias.fillRange(0, 4, 0);
    if (cm.currentVideoFrame == 0) deadlineModePreviousFrame = mode;
    cm.lf.modeRefDeltaUpdate = false;

    if (cm.frameIsIntraOnly) {
      _resetSegmentFeatures();
      if (cm.seg.enabled) {
        cm.seg.updateMap = true;
        cm.seg.updateData = true;
      }
      rc.sourceAltRefActive = 0;
      cm.errorResilientMode = false;
      cm.frameParallelDecodingMode = cfg.frameParallelDecoding;
    }

    // save_encode_params.
    for (final t in tileData) {
      t.threshFreqFactPrev.setAll(0, t.threshFreqFact);
    }
    if (!_encodeWithoutRecodeLoop()) {
      return Uint8List(0);
    }

    if (cm.frameType == keyFrame) refreshLastFrame = true;
    frameToShowIdx = cm.newFbIdx;

    _loopfilterFrame();

    final data = _packBitstream();

    lastFrameDropped = 0;
    _numEncodedTopLayer++;
    if (cm.seg.updateMap) _updateReferenceSegmentationMap();
    _updateReferenceFrames();

    // full_to_model_counts + adaptation.
    _fullToModelCounts();
    if (!cm.errorResilientMode && !cm.frameParallelDecodingMode) {
      final pre = cm.frameContextsData[cm.frameContextIdx];
      if (!cm.frameIsIntraOnly) {
        adaptModeProbs(cm.fc, pre, cm.counts, cm.interpFilter, cm.txMode);
        adaptMvProbs(cm.fc, pre, cm.counts, cm.allowHighPrecisionMv);
      }
      adaptCoefProbs(cm.fc, pre, cm.counts, cm.frameIsIntraOnly,
          cm.lastFrameType == keyFrame);
    }

    refFrameFlags = _getRefFrameFlags();
    cm.lastFrameType = cm.frameType;
    _rcPostencodeUpdate(data.length);

    if (!cm.frameIsIntraOnly) _computeFrameLowMotion();

    cm.seg.updateMap = false;
    cm.seg.updateData = false;
    cm.lf.modeRefDeltaUpdate = false;
    cm.lastWidth = cm.width;
    cm.lastHeight = cm.height;
    cm.lastShowFrame = cm.showFrame;
    cm.prevFrame = cm.frameBufs[cm.newFbIdx];
    if (cm.showFrame) _swapMiAndPrevMi();
    cm.currentVideoFrame++;
    return data;
  }

  /// vp9_swap_mi_and_prev_mi.
  void _swapMiAndPrevMi() {
    final t = prevMip;
    prevMip = mip;
    mip = t;
    final g = prevMiGrid;
    prevMiGrid = miGrid;
    miGrid = g;
  }

  /// get_ref_frame_flags.
  int _getRefFrameFlags() {
    final map = cm.refFrameMap;
    final goldIsLast = map[gldFbIdx] == map[lstFbIdx];
    final altIsLast = map[altFbIdx] == map[lstFbIdx];
    final goldIsAlt = map[gldFbIdx] == map[altFbIdx];
    var flags = _altFlag | _goldFlag | _lastFlag;
    if (goldIsLast) flags &= ~_goldFlag;
    if (rc.framesTillGfUpdateDue == _intMax) flags &= ~_goldFlag;
    if (altIsLast) flags &= ~_altFlag;
    if (goldIsAlt) flags &= ~_altFlag;
    return flags;
  }

  /// update_reference_segmentation_map.
  void _updateReferenceSegmentationMap() {
    final map = cm.lastFrameSegMap;
    for (var r = 0; r < cm.miRows; r++) {
      for (var c = 0; c < cm.miCols; c++) {
        map[r * cm.miCols + c] = miGrid[miBase + r * miStride + c]!.segmentId;
      }
    }
  }

  /// update_ref_frames (one-pass, no ARF).
  void _updateReferenceFrames() {
    final map = cm.refFrameMap;
    if (cm.frameType == keyFrame) {
      _refCntFb(map, gldFbIdx, cm.newFbIdx);
      _refCntFb(map, altFbIdx, cm.newFbIdx);
    } else {
      if (refreshAltRefFrame) _refCntFb(map, altFbIdx, cm.newFbIdx);
      if (refreshGoldenFrame) _refCntFb(map, gldFbIdx, cm.newFbIdx);
    }
    if (refreshLastFrame) _refCntFb(map, lstFbIdx, cm.newFbIdx);
  }

  /// full_to_model_counts: the coefficient counts of the frame (kept as
  /// unconstrained counts by the tokenizer) folded into cm->counts.
  void _fullToModelCounts() {
    final c = cm.counts.coef;
    final full = coefCountsFull;
    for (var i = 0; i < c.length ~/ 4; i++) {
      final f = i * 12;
      c[i * 4] = full[f]; // ZERO_TOKEN
      c[i * 4 + 1] = full[f + 1]; // ONE_TOKEN
      var more = 0;
      for (var t = 2; t < 11; t++) {
        more += full[f + t];
      }
      c[i * 4 + 2] = more; // TWO_TOKEN and above
      c[i * 4 + 3] = full[f + 11]; // EOB_MODEL_TOKEN
    }
  }

  /// rd_counts.coef_counts[tx][plane][ref][band][ctx][UNCONSTRAINED_NODES+1].
  final Uint32List coefCountsFull = Uint32List(4 * 2 * 2 * 6 * 6 * 12);

  /// top_index / bottom_index of the last vp9_rc_pick_q_and_bounds.
  int _qTop = 0, _qBottom = 0;

  /// svc.num_encoded_top_layer.
  int _numEncodedTopLayer = 0;

  /// counts->tx.tx_totals.
  final Uint32List txTotals = Uint32List(4);

  /// The tokens of the frame (cpi->tile_tok).
  final _TokenList tokens = _TokenList();

  /// lf->last_ref_deltas / last_mode_deltas.
  final Int32List lastRefDeltas = Int32List(4);
  final Int32List lastModeDeltas = Int32List(2);

  /// cpi->allow_encode_breakout (ENCODE_BREAKOUT_ENABLED).
  int allowEncodeBreakout = 1;

  /// encode_without_recode_loop. Returns false when the frame is dropped.
  bool _encodeWithoutRecodeLoop() {
    computeSourceSadOnepass = 1;
    _setFrameSize();
    if (lastSource == null) computeSourceSadOnepass = 0;
    if (cm.frameIsIntraOnly) {
      consecZeroMv.fillRange(0, cm.miRows * cm.miCols, 0);
    }
    rc.highSourceSad = 0;
    rc.hybridIntraSceneChange = 0;
    rc.reEncodeMaxqSceneChange = 0;
    if (cm.showFrame && (!cbr || speed >= 5)) _sceneDetectionOnepass();
    _updateNoiseEstimate();
    final noDropSceneChange = rc.highSourceSad != 0;
    if (cbr && !cm.frameIsIntraOnly && !noDropSceneChange) {
      if (_rcDropFrame()) return false;
    }
    // set_size_independent_vars.
    _setSpeedFeaturesFramesizeIndependent();
    _setRdSpeedThresholds();
    cm.interpFilter = sf.defaultInterpFilter;
    // set_size_dependent_vars.
    _setSpeedFeaturesFramesizeDependent();
    var q = _rcPickQAndBounds();
    if (cbr && rc.forceMaxQ != 0) {
      q = rc.worstQuality;
      rc.forceMaxQ = 0;
    }
    if (!cm.frameIsIntraOnly) _setHighPrecisionMv(q < 200);
    if (sf.copyPartitionFlag != 0) _allocCopyPartitionData();
    if (speed >= 5 && cbr && aqMode == 3) useSkinDetection = 1;
    _setQuantizer(q);
    _setVariancePartitionThresholds(q, 0);
    _setupFrame();
    if (sf.overshootDetectionCbrRt == _fastDetectionMaxq &&
        rc.highSourceSad != 0) {
      final nq = _encodedframeOvershoot(-1, q);
      if (nq >= 0) {
        q = nq;
        _setQuantizer(q);
        _setVariancePartitionThresholds(q, 0);
      }
    }
    if (aqMode == 3) _cyclicRefreshSetup();
    _encodeFrame();
    if (sf.overshootDetectionCbrRt == _reEncodeMaxq && rc.highSourceSad != 0) {
      _saveCodingContext();
      final frameSize = _packBitstream().length << 3;
      _restoreCodingContext();
      final nq = _encodedframeOvershoot(frameSize, q);
      if (nq >= 0) {
        q = nq;
        _setQuantizer(q);
        _setVariancePartitionThresholds(q, 0);
        if (aqMode == 3) {
          segmentationMap.fillRange(0, cm.miRows * cm.miCols, 0);
          cr.lastCodedQMap.fillRange(0, cm.miRows * cm.miCols, _maxq);
          cr.sbIndex = 0;
          cm.seg.enabled = false;
          cm.seg.updateMap = false;
          cm.seg.updateData = false;
        }
        _encodeFrame();
      }
    }
    if (aqMode == 3 &&
        cm.seg.enabled &&
        !cm.frameIsIntraOnly &&
        cr.contentMode != 0) {
      _cyclicRefreshPostencode();
    }
    return true;
  }

  /// vp9_set_quantizer.
  void _setQuantizer(int q) {
    cm.baseQindex = q;
    cm.yDcDeltaQ = 0;
    cm.uvDcDeltaQ = 0;
    cm.uvAcDeltaQ = 0;
  }

  /// set_frame_size (no resizing).
  void _setFrameSize() {
    final fb = cm.frameBufs[cm.newFbIdx];
    if (fb.mvs == null || fb.mvMiRows < cm.miRows || fb.mvMiCols < cm.miCols) {
      fb.mvs = Int32List(cm.miRows * cm.miCols * 6);
      fb.mvMiRows = cm.miRows;
      fb.mvMiCols = cm.miCols;
    }
    fb.realloc(cm.width, cm.height, 1, 1, border: _encBorder);
    for (var ref = lastFrame; ref <= altrefFrame; ++ref) {
      final idx = _refFrameBufIdx(ref);
      cm.frameRefIdx[ref - 1] = idx;
      if (idx >= 0) {
        final b = cm.frameBufs[idx];
        cm.frameRefSf[ref - 1]
            .setup(b.yCropWidth, b.yCropHeight, cm.width, cm.height);
      }
    }
  }

  /// setup_frame.
  void _setupFrame() {
    if (cm.frameIsIntraOnly || cm.errorResilientMode) {
      _setupPastIndependence();
    } else {
      cm.frameContextIdx = refreshAltRefFrame ? 1 : 0;
    }
    if (cm.frameType == keyFrame) {
      refreshGoldenFrame = true;
      refreshAltRefFrame = true;
    } else {
      cm.fc.setAll(0, cm.frameContextsData[cm.frameContextIdx]);
    }
  }

  /// vp9_setup_past_independence.
  void _setupPastIndependence() {
    final lf = cm.lf;
    cm.seg.clearAll();
    cm.seg.absDelta = segmentDeltaData;
    final n = cm.miRows * cm.miCols;
    cm.lastFrameSegMap.fillRange(0, n, 0);
    cm.currentFrameSegMap.fillRange(0, n, 0);
    lastRefDeltas.fillRange(0, 4, 0);
    lastModeDeltas.fillRange(0, 2, 0);
    lf.modeRefDeltaEnabled = true;
    lf.modeRefDeltaUpdate = true;
    lf.refDeltas[0] = 1;
    lf.refDeltas[1] = 0;
    lf.refDeltas[2] = -1;
    lf.refDeltas[3] = -1;
    lf.modeDeltas[0] = 0;
    lf.modeDeltas[1] = 0;
    lf.lastSharpnessLevel = -1;
    cm.fc.setAll(0, defaultFrameContext);
    if (cm.frameType == keyFrame ||
        cm.errorResilientMode ||
        cm.resetFrameContext == 3) {
      for (var i = 0; i < frameContexts; ++i) {
        cm.frameContextsData[i].setAll(0, cm.fc);
      }
    } else if (cm.resetFrameContext == 2) {
      cm.frameContextsData[cm.frameContextIdx].setAll(0, cm.fc);
    }
    if (cm.frameIsIntraOnly) {
      for (var i = 0; i < miStride * (cm.miRows + 1); i++) {
        prevMip[i].clear();
      }
    }
    cm.refFrameSignBias.fillRange(0, 4, 0);
    cm.frameContextIdx = 0;
  }

  // save_coding_context / restore_coding_context (the state packing changes).
  final Uint8List _ccFc = Uint8List(frameContextSize);
  final Uint8List _ccSegPredProbs = Uint8List(3);
  Uint8List _ccLastFrameSegMap = Uint8List(0);
  final Int32List _ccLastRefDeltas = Int32List(4);
  final Int32List _ccLastModeDeltas = Int32List(2);

  void _saveCodingContext() {
    _ccSegPredProbs.setAll(0, cm.seg.predProbs);
    _ccLastFrameSegMap = Uint8List.fromList(cm.lastFrameSegMap);
    _ccLastRefDeltas.setAll(0, lastRefDeltas);
    _ccLastModeDeltas.setAll(0, lastModeDeltas);
    _ccFc.setAll(0, cm.fc);
  }

  void _restoreCodingContext() {
    cm.seg.predProbs.setAll(0, _ccSegPredProbs);
    cm.lastFrameSegMap.setAll(0, _ccLastFrameSegMap);
    lastRefDeltas.setAll(0, _ccLastRefDeltas);
    lastModeDeltas.setAll(0, _ccLastModeDeltas);
    cm.fc.setAll(0, _ccFc);
  }

  /// loopfilter_frame (+ vp9_pick_filter_level with LPF_PICK_FROM_Q).
  void _loopfilterFrame() {
    final lf = cm.lf;
    final frame = cm.frameBufs[cm.newFbIdx];
    final isReferenceFrame = cm.frameType == keyFrame ||
        refreshLastFrame ||
        refreshGoldenFrame ||
        refreshAltRefFrame;
    if (x.lossless) {
      lf.filterLevel = 0;
    } else {
      lf.sharpnessLevel = 0;
      final q = vp9AcQuant(cm.baseQindex, 0);
      var filtGuess = (q * 20723 + 1015158 + (1 << 17)) >> 18;
      if (cbr &&
          aqMode == 3 &&
          cm.seg.enabled &&
          (cm.baseQindex < 200 || cm.width * cm.height > 320 * 240) &&
          cm.frameType != keyFrame) {
        filtGuess = 5 * filtGuess >> 3;
      }
      if (cm.frameType == keyFrame) filtGuess -= 4;
      lf.filterLevel = _clampI(filtGuess, 0, maxLoopFilter);
    }
    if (lf.filterLevel > 0 && isReferenceFrame) {
      loopFilterFrameInit(cm, lf.filterLevel);
      _buildMaskFrame();
      loopFilterFrame(cm, frame);
    }
    // vpx_extend_frame_inner_borders (VP9INNERBORDERINPIXELS = 96).
    _extendFrameBorders(frame, 96);
  }

  /// vp9_build_mask_frame: the masks of every block (as vp9_setup_mask).
  void _buildMaskFrame() {
    for (final m in cm.lfm) {
      m.clear();
    }
    for (var r = 0; r < cm.miRows; r++) {
      for (var c = 0; c < cm.miCols; c++) {
        final i = miBase + r * miStride + c;
        final mi = miGrid[i]!;
        if (!identical(mi, mip[i])) continue;
        buildMask(cm, mi, r, c, num8x8BlocksWideLookup[mi.sbType],
            num8x8BlocksHighLookup[mi.sbType]);
      }
    }
  }

  // ===================================================================
  // Debug accessors (the layouts of the test shim's exports).

  Uint8List debugRecon() {
    final b = cm.frameBufs[cm.newFbIdx];
    final out = <int>[];
    for (var p = 0; p < 3; p++) {
      final w = b.cropWidth(p), h = b.cropHeight(p), s = b.stride(p);
      for (var r = 0; r < h; r++) {
        final o = b.planeOffset[p] + r * s;
        out.addAll(b.planes[p].sublist(o, o + w));
      }
    }
    return Uint8List.fromList(out);
  }

  Int32List debugModeInfo() {
    final out = Int32List(cm.miRows * cm.miCols * 16);
    var n = 0;
    for (var r = 0; r < cm.miRows; r++) {
      for (var c = 0; c < cm.miCols; c++) {
        final mi = prevMiGrid[miBase + r * miStride + c]!;
        out[n++] = mi.sbType;
        out[n++] = mi.mode;
        out[n++] = mi.uvMode;
        out[n++] = mi.txSize;
        out[n++] = mi.skip;
        out[n++] = mi.segmentId;
        out[n++] = mi.ref0;
        out[n++] = mi.ref1;
        out[n++] = mi.interpFilter;
        out[n++] = mi.mv[0];
        out[n++] = mi.mv[1];
        out[n++] = mi.mv[2];
        out[n++] = mi.mv[3];
        for (var k = 1; k < 4; k++) {
          out[n++] = mi.sbType < block8x8 ? mi.bmiMode[k] : -1;
        }
      }
    }
    return out;
  }

  List<int> debugInfo() => [
        cm.frameType, cm.baseQindex, cm.lf.filterLevel, cm.txMode, //
        cm.interpFilter, cm.seg.enabled ? 1 : 0, rc.thisFrameTarget,
        rc.projectedFrameSize, rc.bufferLevel.toSigned(32),
        rc.bitsOffTarget.toSigned(32), rc.avgFrameQindexKey,
        rc.avgFrameQindexInter, rc.framesToKey, rc.framesSinceKey,
        rc.avgFrameBandwidth, rc.lastQKey, rc.lastQInter,
        (rc.rateCorrectionFactors[_interNormal] * 1e6).toInt(),
        (rc.rateCorrectionFactors[_kfStd] * 1e6).toInt(), rc.worstQuality,
        rc.bestQuality, sf.partitionSearchType, cr.percentRefresh, cr.sbIndex,
        cr.rdmult, cr.qindexDelta[1], cr.qindexDelta[2],
        cm.allowHighPrecisionMv ? 1 : 0, cm.referenceMode,
        cm.currentVideoFrame - 1, rc.highSourceSad,
        rc.avgSourceSad[0].toSigned(32), refreshGoldenFrame ? 1 : 0,
        rc.framesTillGfUpdateDue, rc.baselineGfInterval, rc.rc1Frame,
        rc.rc2Frame, rc.q1Frame, rc.q2Frame, (framerate * 1000).toInt(),
        rc.thisKeyFrameForced, rc.optimalBufferLevel.toSigned(32),
        rc.maximumBufferSize.toSigned(32), cr.actualNumSeg1Blocks,
        cr.actualNumSeg2Blocks, cm.refreshFrameContext ? 1 : 0,
        cm.frameContextIdx, cr.applyCyclicRefresh, rc.sb64TargetRate,
        rd.rdmult, sf.useNonrdPickMode, lastFrameDropped,
        cm.frameParallelDecodingMode ? 1 : 0,
      ];
}
