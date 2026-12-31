part of '../encoder.dart';

/// The encoder state: VP8_COMP with its VP8_COMMON, MACROBLOCK and
/// MACROBLOCKD merged (the real-time path uses one of each).
final class _Enc {
  // ---- configuration -----------------------------------------------------
  /// ctx->oxcf: the configuration as vp8_cx_iface builds it (kbit/s, ms).
  _Oxcf ctxOxcf = _Oxcf();

  /// cpi->oxcf: as transformed by vp8_change_config.
  _Oxcf oxcf = _Oxcf();
  final _SpeedFeatures sf = _SpeedFeatures();

  // ---- VP8_COMMON ----------------------------------------------------------
  int width = 0, height = 0;
  int mbRows = 0, mbCols = 0, mbs = 0, miStride = 0;
  int version = 0;
  int noLpf = 0, filterType = 0, useBilinearMcFilter = 0, fullPixel = 0;
  int clampType = 0;
  int horizScale = 0, vertScale = 0;
  int frameType = _keyFrame, lastFrameType = _keyFrame;
  int frameFlags = 0;
  int showFrame = 1;
  int currentVideoFrame = 0;
  int baseQindex = 0;
  int y1dcDeltaQ = 0, y2dcDeltaQ = 0, y2acDeltaQ = 0;
  int uvdcDeltaQ = 0, uvacDeltaQ = 0;
  int filterLevel = 0, sharpnessLevel = 0;
  int refreshLastFrame = 1, refreshGoldenFrame = 0, refreshAltRefFrame = 0;
  int refreshEntropyProbs = 1;
  int copyBufferToGf = 0, copyBufferToArf = 0;
  int mbNoCoeffSkip = 1;
  int multiTokenPartition = 0;
  final Int32List refFrameSignBias = Int32List(4);
  final _FrameContext fc = _FrameContext();
  final _FrameContext lfc = _FrameContext();
  final _FrameContext lfcA = _FrameContext();
  final _FrameContext lfcG = _FrameContext();
  final _FrameContext lfcN = _FrameContext();
  List<_Yv12> yv12Fb = const [];
  int newFbIdx = 0, lstFbIdx = 1, gldFbIdx = 2, altFbIdx = 3;
  late _Yv12 pickLfLvlFrame;
  final List<LoopFilterLut?> lfLuts = List<LoopFilterLut?>.filled(8, null);
  final Int32List lfLvl = Int32List(64);

  // Mode info, (mbRows + 1) x (mbCols + 1) with a border row / column.
  Uint8List miMode = Uint8List(0), miUvMode = Uint8List(0);
  Uint8List miRefFrame = Uint8List(0), miIs4x4 = Uint8List(0);
  Int16List miMvRow = Int16List(0), miMvCol = Int16List(0);
  Uint8List miPartitioning = Uint8List(0), miMbSkipCoeff = Uint8List(0);
  Uint8List miNeedToClampMvs = Uint8List(0), miSegmentId = Uint8List(0);
  Int32List miBmi = Int32List(0);

  // Above / left entropy contexts (ENTROPY_CONTEXT_PLANES of 9 each).
  Int8List aboveContext = Int8List(0);
  final Int8List leftContext = Int8List(9);
  int aboveContextBase = 0;

  // ---- MACROBLOCKD -----------------------------------------------------------
  int miIdx = 0;
  bool upAvailable = false, leftAvailable = false;
  int mbToLeftEdge = 0, mbToRightEdge = 0, mbToTopEdge = 0, mbToBottomEdge = 0;
  int fullpixelMask = -1;
  final Uint8List predictor = Uint8List(384);
  final Int16List qcoeff = Int16List(400);
  final Int16List dqcoeff = Int16List(400);
  final Int32List eobs = Int32List(25);
  final Int16List dequantY1 = Int16List(16);
  final Int16List dequantY1Dc = Int16List(16);
  final Int16List dequantY2 = Int16List(16);
  final Int16List dequantUv = Int16List(16);
  int segmentationEnabled = 0;
  int updateMbSegmentationMap = 0, updateMbSegmentationData = 0;
  int mbSegmentAbsDelta = 0;
  final Uint8List mbSegmentTreeProbs = Uint8List(3)..fillRange(0, 3, 255);

  /// xd->segment_feature_data[MB_LVL_ALT_Q] / [MB_LVL_ALT_LF].
  final Int8List segmentFeatureDataMbd = Int8List(4);
  final Int8List segmentLfDataMbd = Int8List(4);
  int modeRefLfDeltaEnabled = 0, modeRefLfDeltaUpdate = 0;
  final Int8List refLfDeltas = Int8List(4), lastRefLfDeltas = Int8List(4);
  final Int8List modeLfDeltas = Int8List(4), lastModeLfDeltas = Int8List(4);
  // dst / pre buffers for the current MB.
  Uint8List dstBuf = Uint8List(0);
  ByteData dstBd = ByteData(0);
  int dstYOff = 0, dstUOff = 0, dstVOff = 0, dstYStride = 0, dstUvStride = 0;
  Uint8List preBuf = Uint8List(0);
  ByteData preBd = ByteData(0);
  int preYOff = 0, preUOff = 0, preVOff = 0, preStride = 0, preUvStride = 0;

  // ---- MACROBLOCK --------------------------------------------------------------
  final Int16List srcDiff = Int16List(400);
  final Int16List coeff = Int16List(400);
  final Uint8List thismb = Uint8List(256);
  late final ByteData thismbBd = ByteData.sublistView(thismb);
  Uint8List srcBuf = Uint8List(0);
  int srcYOff = 0, srcUOff = 0, srcVOff = 0, srcYStride = 0, srcUvStride = 0;
  final Int32List refFrameCost = Int32List(4);
  final Int32List ssRow = Int32List(_maxMvsearchSteps * 8 + 1);
  final Int32List ssCol = Int32List(_maxMvsearchSteps * 8 + 1);
  final Int32List ssOffset = Int32List(_maxMvsearchSteps * 8 + 1);
  int ssCount = 0, searchesPerStep = 0;
  int errorperbit = 0, sadperbit16 = 0, sadperbit4 = 0;
  // find_best_sub_pixel_step state: best error, reference mv, error/bit.
  int fsBest = 0, fsRefRow = 0, fsRefCol = 0, fsEpb = 0;
  // vp8_hex_search state.
  int hsBest = 0, hsSite = 0, hsFcRow = 0, hsFcCol = 0, hsSadPerBit = 0;
  int rddiv = 0, rdmult = 0;
  int actZbinAdj = 0, lastActZbinAdj = 0;
  final Int32List rdCosts = Int32List(_rcSize);
  int mvColMin = 0, mvColMax = 0, mvRowMin = 0, mvRowMax = 0;
  int skip = 0;
  int encodeBreakout = 0;
  int qIndexMb = 0;
  int isSkin = 0;
  int skipTrueCount = 0;
  final Int32List coefCounts = Int32List(4 * 8 * 3 * 12);
  final Int32List mvCount = Int32List(2 * _mvVals);
  final Int32List ymodeCount = Int32List(5);
  final Int32List uvModeCount = Int32List(4);
  int predictionError = 0, intraError = 0;
  final Int32List countMbRefFrameUsage = Int32List(4);
  final Int32List rdThreshMult = Int32List(_maxModes);
  final Int32List rdThreshes = Int32List(_maxModes);
  int mbsTestedSoFar = 0;
  final Int32List modeTestHitCounts = Int32List(_maxModes);
  int zbinModeBoostEnabled = 0, zbinModeBoost = 0, lastZbinModeBoost = 0;
  int lastZbinOverQuant = 0, zbinOverQuant = 0;
  final Int32List errorBins = Int32List(_maxErrorBins);
  int mbsZeroLastDotSuppress = 0, zeroLastDotSuppress = 0;
  bool quantizeRegular = true;
  final _QuantTables qY1 = _QuantTables();
  final _QuantTables qY2 = _QuantTables();
  final _QuantTables qUv = _QuantTables();
  int zbinExtraY = 0, zbinExtraUv = 0, zbinExtraY2 = 0;

  // Search / mode decision results.
  int dMvRow = 0, dMvCol = 0;
  int subpelDistortion = 0, subpelSse = 0, num00 = 0;
  int fractionalMvStep = 0;
  int mvpRow = 0, mvpCol = 0;
  int pickRate = 0, pickDistortion = 0, pickIntra = 0, pickBestDist = 0;
  final _PickScratch _pick = _PickScratch();

  // Tokens.
  Int32List tokCtx = Int32List(0);
  Uint8List tokToken = Uint8List(0);
  Int16List tokExtra = Int16List(0);
  Uint8List tokSkipEob = Uint8List(0);
  int tokCount = 0;
  Int32List tplistStart = Int32List(0), tplistStop = Int32List(0);
  final Vp8BoolEncoder bc0 = Vp8BoolEncoder();
  final List<Vp8BoolEncoder> bcPart =
      List<Vp8BoolEncoder>.generate(8, (_) => Vp8BoolEncoder());

  // ---- VP8_COMP ------------------------------------------------------------------
  late _Yv12 source;
  final _CodingContext codingContext = _CodingContext();
  int framesSinceKey = 0;
  int keyFrameFrequency = 0;
  int thisKeyFrameForced = 0, nextKeyFrameForced = 0;
  final Int32List modeCheckFreq = Int32List(_maxModes);
  final Int32List rdBaselineThresh = Int32List(_maxModes);
  int rdmultFrame = 0, rddivFrame = 0;
  int thisFrameTarget = 0, projectedFrameSize = 0;
  final Int32List lastQ = Int32List(2);
  double rateCorrectionFactor = 1.0;
  double keyFrameRateCorrectionFactor = 1.0;
  double gfRateCorrectionFactor = 1.0;
  int framesSinceGolden = 0, framesTillGfUpdateDue = 0;
  int currentGfInterval = 0;
  int gfOverspendBits = 0, nonGfBitrateAdjustment = 0;
  int kfOverspendBits = 0, kfBitrateAdjustment = 0;
  int maxGfInterval = 0, baselineGfInterval = _defaultGfInterval;
  int staticSceneMaxGfInterval = 0;
  int keyFrameCount = 1;
  final Int32List priorKeyFrameDistance = Int32List(_keyFrameContext);
  int perFrameBandwidth = 0, avPerFrameBandwidth = 0, minFrameBandwidth = 0;
  int interFrameTarget = 0;
  double outputFramerate = 0;
  int lastTimeStampSeen = 0, lastEndTimeStampSeen = 0;
  int firstTimeStampEver = 0x7FFFFFFF;
  int niAvQi = 0, niTotQi = 0, niFrames = 0, avgFrameQindex = 0;
  int totalByteCount = 0;
  int bufferedMode = 0;
  double framerate = 0, refFramerate = 0;
  int bufferLevel = 0, bitsOffTarget = 0;
  int rollingTargetBits = 0, rollingActualBits = 0;
  int longRollingTargetBits = 0, longRollingActualBits = 0;
  int totalActualBits = 0;
  int worstQuality = 0, activeWorstQuality = 0;
  int bestQuality = 0, activeBestQuality = 0;
  int cqTargetQuality = 0;
  int dropFramesAllowed = 0, dropFrame = 0;
  final Uint8List frameCoefProbs = Uint8List(4 * 8 * 3 * 11);
  final Int32List frameBranchCt = Int32List(4 * 8 * 3 * 11 * 2);
  int gfuBoost = 0, kfBoost = 0, lastBoost = 0;
  int targetBandwidth = 0;
  int decimationFactor = 0, decimationCount = 0;
  int avgEncodeTime = 0, avgPickModeTime = 0;
  int speed = 0, compressorSpeed = 0;
  int autoGold = 1, autoAdjustGoldQuantizer = 1, autoWorstQ = 0;
  int pass = 0;
  int probIntraCoded = 63, probLastCoded = 128, probGfCoded = 128;
  int probSkipFalse = 0;
  final Int32List lastSkipFalseProbs = Int32List(3);
  final Int32List lastSkipProbsQ = Int32List(3);
  final Int32List recentRefFrameUsage = Int32List(4);
  int thisFramePercentIntra = 0, lastFramePercentIntra = 0;
  int refFrameFlags = _vp8Altr | _vp8Gold | _vp8Last;
  int zeromvCount = 0, lfZeromvPct = 0;
  Uint8List skinMap = Uint8List(0);
  Uint8List segmentationMap = Uint8List(0);

  /// cpi->segment_feature_data[MB_LVL_ALT_Q] / [MB_LVL_ALT_LF].
  final Int8List segmentFeatureData = Int8List(4);
  final Int8List segmentLfData = Int8List(4);
  final Int32List segmentEncodeBreakout = Int32List(4);
  int cyclicRefreshModeEnabled = 0;
  int cyclicRefreshModeMaxMbsPerframe = 0;
  int cyclicRefreshModeIndex = 0;
  int cyclicRefreshQ = 32;
  Int8List cyclicRefreshMap = Int8List(0);
  Uint8List consecZeroLast = Uint8List(0);
  Uint8List consecZeroLastMvbias = Uint8List(0);
  int temporalPatternCounter = 0;
  int temporalLayerId = -1;
  int forceMaxqp = 0;
  int framesSinceLastDropOvershoot = 0;
  int lastPredErrMb = 0;
  int gfUpdateOnepassCbr = 0, gfIntervalOnepassCbr = 0;
  int gfNoboostOnepassCbr = 0;
  final Int32List baseSkipFalseProb = Int32List(128);
  int sourceAltRefPending = 0, sourceAltRefActive = 0;
  int isSrcFrameAltRef = 0;
  int goldIsLast = 0, altIsLast = 0, goldIsAlt = 0;
  Uint8List gfActiveFlags = Uint8List(0);
  int gfActiveCount = 0;
  Int16List lfmvRow = Int16List(0), lfmvCol = Int16List(0);
  Uint8List lfRefFrameSignBias = Uint8List(0), lfRefFrame = Uint8List(0);
  int forceNextFrameIntra = 0;
  int droppable = 0;
  int initialWidth = 0, initialHeight = 0;
  int currentLayer = 0;
  final List<_LayerContext> layerContext =
      List<_LayerContext>.generate(_maxLayers, (_) => _LayerContext());
  final Int32List currentRefFrames = Int32List(4);
  int closestReferenceFrame = _lastFrame;
  int extRefreshFrameFlagsPending = 0;
  int rtAlwaysUpdateCorrectionFactor = 0;
  int rtDropRecodeOnOvershoot = 1;
  final Int32List mbActivityMap = Int32List(0);

  // ---- vp8_cx_iface ----------------------------------------------------------------
  int ptsOffset = 0;
  bool ptsOffsetInitialized = false;
  int timestampRatioNum = 1, timestampRatioDen = 1;
  int fixedKfCntr = 0;
  int kfMode = 1; // VPX_KF_AUTO
  int kfMinDist = 0;
  int controlFrameFlags = 0;
  int nextPts = 0;

  /// The ref buffer index of reference frame [ref] (LAST/GOLDEN/ALTREF).
  int refFbIdx(int ref) => ref == _lastFrame
      ? lstFbIdx
      : (ref == _goldenFrame ? gldFbIdx : altFbIdx);
}
