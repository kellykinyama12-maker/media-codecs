part of '../encoder.dart';

// Constants (vp9_ratectrl.h, vp9_rd.h, vp9_encoder.h, ...).
const int _intMax = 0x7fffffff;
const int _int64Max = 0x7fffffffffffffff;
const int _uintMax = 0xffffffff;
const int _int16Max = 32767;
const int _maxq = 255;

const int _frameOverheadBits = 200;
const int _bperMbNormbits = 9;
const int _defaultKfBoost = 2000, _defaultGfBoost = 2000;
const int _minGfInterval = 4, _maxGfInterval = 16;
const int _maxStaticGfGroupLength = 250;
const double _minBpbFactor = 0.005, _maxBpbFactor = 50.0;
const int _maxMbRate = 250, _maxrate1080p = 4000000;

// RATE_FACTOR_LEVEL
const int _interNormal = 0, _gfArfStd = 3, _kfStd = 4;

const int _ticksPerSec = 10000000;
const int _encBorder = 160; // VP9_ENC_BORDER_IN_PIXELS
const int _interpExtend = 4; // VP9_INTERP_EXTEND

const int _rdThreshInitFact = 32, _rdThreshMaxFact = 64, _rdThreshInc = 1;
const int _maxModes = 30;
const int _rddivBits = 7, _rdEpbShift = 6;
const int _qidxSkipThresh = 115;
const int _mvCostWeight = 108;
const int _probCostShift = 9;

const int _crSegmentIdBase = 0, _crSegmentIdBoost1 = 1, _crSegmentIdBoost2 = 2;

// SPEED_FEATURES enums.
const int _searchPartition = 0, _fixedPartition = 1, _referencePartition = 2;
const int _varBasedPartition = 3, _mlBasedPartition = 4;
const int _nstep = 1, _fastHex = 5, _fastDiamond = 6;
const int _subpelTree = 0;
const int _eighthPel = 0, _quarterPel = 1;
const int _useFullRd = 0, _useLargestall = 1, _useTx8x8 = 2;
const int _notInUse = 0, _relaxedNeighboringMinMax = 1;
const int _strictNeighboringMinMax = 2;
const int _lpfPickFromQ = 2;
const int _noDetection = 0, _fastDetectionMaxq = 1, _reEncodeMaxq = 2;
const int _twoLoop = 0, _oneLoopReduced = 1;

const int _intraAll = 0x3ff;
const int _intraDc = 1 << dcPred;
const int _intraDcHV = (1 << dcPred) | (1 << vPred) | (1 << hPred);
const int _interAll =
    (1 << nearestMv) | (1 << nearMv) | (1 << zeroMv) | (1 << newMv);
const int _interNearestNewZero =
    (1 << nearestMv) | (1 << zeroMv) | (1 << newMv);

// THR_MODES
const int _thrNearestMv = 0, _thrNearestA = 1, _thrNearestG = 2, _thrDc = 3;
const int _thrNewMv = 4, _thrNewA = 5, _thrNewG = 6, _thrNearMv = 7;
const int _thrNearA = 8, _thrNearG = 9, _thrZeroMv = 10, _thrZeroG = 11;
const int _thrZeroA = 12, _thrCompNearestLa = 13, _thrCompNearestGa = 14;
const int _thrTm = 15, _thrCompNearLa = 16, _thrCompNewLa = 17;
const int _thrCompNearGa = 18, _thrCompNewGa = 19, _thrCompZeroLa = 20;
const int _thrCompZeroGa = 21, _thrHPred = 22, _thrVPred = 23;
const int _thrD135Pred = 24, _thrD207Pred = 25, _thrD153Pred = 26;
const int _thrD63Pred = 27, _thrD117Pred = 28, _thrD45Pred = 29;

// CONTENT_STATE_SB
const int _kLowSadLowSumdiff = 1, _kLowSadHighSumdiff = 2;
const int _kHighSadLowSumdiff = 3, _kHighSadHighSumdiff = 4;
const int _kLowVarHighSumdiff = 5, _kVeryHighSad = 6;

// NOISE_LEVEL
const int _kLowLow = 0, _kLow = 1, _kMedium = 2, _kHigh = 3;

const int _skipTxfmNone = 0, _skipTxfmAcDc = 1, _skipTxfmAcOnly = 2;

// Reference flags.
const int _lastFlag = 1, _goldFlag = 2, _altFlag = 4;

// Frame-type flags (FRAMEFLAGS_*).
const int _frameFlagsKey = 1;

// MV
const int _invalidMvComp = -32768;
const int _mvMax = (1 << 14) - 1; // MV_MAX
const int _maxFullPelVal = (1 << 10) - 1;
const int _mvLow = -(1 << 14), _mvUpp = 1 << 14;

int _clampI(int v, int lo, int hi) => v < lo ? lo : (v > hi ? hi : v);

int _imin(int a, int b) => a < b ? a : b;
int _imax(int a, int b) => a > b ? a : b;
int _iabs(int a) => a < 0 ? -a : a;

/// RDCOST(RM, DM, R, D) = ROUND_POWER_OF_TWO(R * RM, 9) + (D << DM).
int _rdcost(int rm, int dm, int r, int d) => ((r * rm + 256) >> 9) + (d << dm);

/// rd_less_than_thresh.
bool _rdLessThanThresh(int bestRd, int thresh, int threshFact) =>
    bestRd < ((thresh * threshFact) >> 5) || thresh == _intMax;

/// ref_frame_to_flag.
int _refFlag(int ref) => 1 << (ref - 1);

/// get_plane_block_size.
int _planeBsize(int bsize, int ssX, int ssY) =>
    ssSizeLookup[bsize * 4 + ssX * 2 + ssY];

/// get_subsize.
int _subsize(int bsize, int partition) =>
    subsizeLookup[partition * blockSizes + bsize];

/// `RD_COST`.
final class _RdCost {
  int rate = 0, dist = 0, rdcost = 0;

  void reset() {
    rate = _intMax;
    dist = _int64Max;
    rdcost = _int64Max;
  }

  void init() {
    rate = 0;
    dist = 0;
    rdcost = 0;
  }

  void copyFrom(_RdCost o) {
    rate = o.rate;
    dist = o.dist;
    rdcost = o.rdcost;
  }
}

/// `MB_MODE_INFO_EXT`.
final class _MbmiExt {
  /// ref_mvs[ref][i] as (row, col) at `(ref * 2 + i) * 2`.
  final Int32List refMvs = Int32List(16);
  final Uint8List modeContext = Uint8List(4);

  void copyFrom(_MbmiExt o) {
    refMvs.setAll(0, o.refMvs);
    modeContext.setAll(0, o.modeContext);
  }
}

/// `PICK_MODE_CONTEXT` (the fields the non-RD path uses).
final class _PickModeContext {
  final ModeInfo mic = ModeInfo();
  final _MbmiExt mbmiExt = _MbmiExt();
  int skip = 0;
  int skipTxfm0 = 0;
  int predPixelReady = 0;
  int isCoded = 0;
  int rate = 0;
  int dist = 0;

  /// pred_mv[ref] as (row, col).
  final Int32List predMv = Int32List(8);
}

/// `PC_TREE`.
final class _PcTree {
  _PcTree(int bsize) {
    if (bsize > block8x8) {
      final sub = _subsize(bsize, partitionSplit);
      split = List.generate(4, (_) => _PcTree(sub));
    } else {
      leafSplit = List.generate(4, (_) => _PickModeContext());
    }
  }

  int partitioning = partitionNone;
  final _PickModeContext none = _PickModeContext();
  final List<_PickModeContext> horizontal =
      List.generate(2, (_) => _PickModeContext());
  final List<_PickModeContext> vertical =
      List.generate(2, (_) => _PickModeContext());
  List<_PcTree>? split;
  List<_PickModeContext>? leafSplit;
}

/// `struct buf_2d`.
final class _Buf2d {
  Uint8List buf = Uint8List(0);
  int off = 0;
  int stride = 0;

  void set(Uint8List b, int o, int s) {
    buf = b;
    off = o;
    stride = s;
  }

  void copyFrom(_Buf2d o) {
    buf = o.buf;
    off = o.off;
    stride = o.stride;
  }
}

/// `MvLimits`.
final class _MvLimits {
  int colMin = 0, colMax = 0, rowMin = 0, rowMax = 0;

  void copyFrom(_MvLimits o) {
    colMin = o.colMin;
    colMax = o.colMax;
    rowMin = o.rowMin;
    rowMax = o.rowMax;
  }
}

/// `struct macroblock_plane` + `struct macroblockd_plane`.
final class _Plane {
  _Plane(this.ssX, this.ssY);

  final int ssX, ssY;
  final Int16List srcDiff = Int16List(64 * 64);
  final Int16List coeff = Int16List(64 * 64);
  final Int16List qcoeff = Int16List(64 * 64);
  final Int16List dqcoeff = Int16List(64 * 64);
  final Uint16List eobs = Uint16List(256);
  final _Buf2d src = _Buf2d();
  final PlaneQuant q = PlaneQuant();

  final _Buf2d dst = _Buf2d();
  final List<_Buf2d> pre = [_Buf2d(), _Buf2d()];

  /// Offsets into `aboveContext` / `leftContext` (set_skip_context).
  int aboveCtx = 0, leftCtx = 0;
}

/// `TileInfo` + `TileDataEnc` (the parts the non-RD path uses).
final class _TileData {
  int miRowStart = 0, miRowEnd = 0, miColStart = 0, miColEnd = 0;

  /// thresh_freq_fact[BLOCK_SIZES][MAX_MODES].
  final Int32List threshFreqFact = Int32List(blockSizes * _maxModes)
    ..fillRange(0, blockSizes * _maxModes, _rdThreshInitFact);
  final Int32List threshFreqFactPrev = Int32List(blockSizes * _maxModes)
    ..fillRange(0, blockSizes * _maxModes, _rdThreshInitFact);

  /// The tile's tokens in `_Enc.tokens`.
  int tokenStart = 0, tokenEnd = 0;
}

/// `SPEED_FEATURES` (fields read by the real-time path).
final class _SpeedFeatures {
  int frameParameterUpdate = 1;
  int searchMethod = _nstep;
  int subpelSearchMethod = _subpelTree;
  int subpelSearchLevel = 2;
  int subpelForceStop = _eighthPel;
  int reduceFirstStepSize = 0;
  int autoMvStepSize = 0;
  int fullpelSearchStepParam = 6;
  int enableAdaptiveSubpelForceStop = 0;
  int adaptMvThresh = 0, adaptForceStopBelow = 0, adaptForceStopAbove = 0;
  int useAccurateSubpelSearch = 0;
  int optimizeCoefficients = 0;
  int coeffProbAppxStep = 1;
  int txSizeSearchMethod = _useFullRd;
  int useLp32x32fdct = 0;
  int useQuantFp = 0;
  int partitionSearchType = _searchPartition;
  int useSquarePartitionOnly = 0;
  int lessRectangularCheck = 0;
  int autoMinMaxPartitionSize = _notInUse;
  int defaultMaxPartitionSize = block64x64;
  int defaultMinPartitionSize = block4x4;
  int lastPartitioningRedoFrequency = 4;
  int disableSplitMask = 0;
  int modeSearchSkipFlags = 0;
  int forceFrameBoost = 0;
  int maxDeltaQindex = 0;
  int adaptiveRdThresh = 1;
  int adaptiveRdThreshRowMt = 0;
  final Int32List intraYModeMask = Int32List(4);
  final Int32List intraUvModeMask = Int32List(4);
  final Int32List intraYModeBsizeMask = Int32List(blockSizes);
  final Int32List interModeMask = Int32List(blockSizes);
  int useRdBreakout = 0;
  int skipEncodeSb = 0;
  int skipEncodeFrame = 0;
  int useUvIntraRdEstimate = 0;
  int allowSkipRecode = 0;
  int lpfPick = 0;
  int useFastCoefUpdates = _twoLoop;
  int useFastCoefCosting = 0;
  int useNonrdPickMode = 0;
  int maxIntraBsize = block64x64;
  int reuseInterPredSby = 0;
  int alwaysThisBlockSize = block16x16;
  int encodeBreakoutThresh = 0;
  int defaultInterpFilter = switchable;
  int simpleModelRdFromVar = 0;
  int shortCircuitFlatBlocks = 0;
  int shortCircuitLowTempVar = 0;
  int limitNewmvEarlyExit = 0;
  int biasGolden = 0;
  int baseMvAggressive = 0;
  int partitionSearchBreakoutDist = 1 << 19;
  int partitionSearchBreakoutRate = 80;
  int useSourceSad = 0;
  int useSimpleBlockYrd = 0;
  int adaptPartitionSourceSad = 0;
  int adaptPartitionThresh = 0;
  int useAltrefOnepass = 0;
  int useCompoundNonrdPickmode = 0;
  int nonrdKeyframe = 0;
  int overshootDetectionCbrRt = _noDetection;
  int disable16x16partNonkey = 0;
  int disableGoldenRef = 0;
  int nonrdUseMlPartition = 0;
  int variancePartThreshMult = 1;
  int cbPredFilterSearch = 0;
  int forceSmoothInterpol = 0;
  int rtIntraDcOnlyLowContent = 0;
  int copyPartitionFlag = 0;
  int referenceMasking = 0;
  int recodeLoop = 0;
}

/// `RATE_CONTROL` (one-pass fields).
final class _RateControl {
  int avgFrameBandwidth = 0;
  int minFrameBandwidth = 0;
  int maxFrameBandwidth = 0;
  int thisFrameTarget = 0;
  int projectedFrameSize = 0;
  int sb64TargetRate = 0;
  int lastQKey = 0, lastQInter = 0;
  int lastBoostedQindex = 0;
  int lastKfQindex = 0;
  int gfuBoost = 0;
  int kfBoost = 0;
  final Float64List rateCorrectionFactors = Float64List(5);
  final Int32List dampedAdjustment = Int32List(5);
  int framesSinceGolden = 0;
  int framesTillGfUpdateDue = 0;
  int minGfInterval = 0, maxGfInterval = 0;
  int staticSceneMaxGfInterval = 0;
  int baselineGfInterval = 0;
  int constrainedGfGroup = 0;
  int framesToKey = 0;
  int framesSinceKey = 0;
  int thisKeyFrameForced = 0;
  int nextKeyFrameForced = 0;
  int sourceAltRefPending = 0;
  int sourceAltRefActive = 0;
  int isSrcFrameAltRef = 0;
  int avgFrameQindexKey = 0, avgFrameQindexInter = 0;
  double avgQ = 0, totQ = 0;
  int niAvQi = 0, niTotQi = 0, niFrames = 0;
  int bufferLevel = 0;
  int bitsOffTarget = 0;
  int decimationFactor = 0, decimationCount = 0;
  int rollingTargetBits = 0, rollingActualBits = 0;
  int longRollingTargetBits = 0, longRollingActualBits = 0;
  int totalActualBits = 0, totalTargetBits = 0, totalTargetVsActual = 0;
  int worstQuality = 0, bestQuality = 0;
  int startingBufferLevel = 0, optimalBufferLevel = 0, maximumBufferSize = 0;
  int q1Frame = 0, q2Frame = 0;
  int rc1Frame = 0, rc2Frame = 0;
  int forceMaxQ = 0;
  int lastAvgFrameBandwidth = 0;
  final Int64List avgSourceSad = Int64List(25);
  int highSourceSad = 0;
  int resetHighSourceSad = 0;
  int highNumBlocksWithMotion = 0;
  int hybridIntraSceneChange = 0;
  int reEncodeMaxqSceneChange = 0;
  int countLastSceneChange = 0;
  int afRatioOnepassVbr = 10;
  int altRefGfGroup = 0;
  int lastFrameIsSrcAltref = 0;
  int avgFrameLowMotion = 0;
  int constrainGfKeyFreqOnepassVbr = 1;
  int lastPostEncodeDroppedSceneChange = 0;
  int disableOvershootMaxqCbr = 0;
}

/// `CYCLIC_REFRESH`.
final class _CyclicRefresh {
  int percentRefresh = 0;
  int maxQdeltaPerc = 0;
  int sbIndex = 0;
  int timeForRefresh = 0;
  int targetNumSegBlocks = 0;
  int actualNumSeg1Blocks = 0;
  int actualNumSeg2Blocks = 0;
  Int8List map = Int8List(0);
  Uint8List lastCodedQMap = Uint8List(0);
  int threshRateSb = 0;
  int threshDistSb = 0;
  int motionThresh = 0;
  double rateRatioQdelta = 0;
  int rateBoostFac = 0;
  double lowContentAvg = 0;
  final Int32List qindexDelta = Int32List(3);
  int reduceRefresh = 0;
  double weightSegment = 0;
  int applyCyclicRefresh = 0;
  int counterEncodeMaxqSceneChange = 0;
  int skipFlatStaticBlocks = 0;
  int contentMode = 1;
  int rdmult = 0;
}

/// `NOISE_ESTIMATE`.
final class _NoiseEstimate {
  int enabled = 0;
  int level = _kLowLow;
  int value = 0;
  int thresh = 90;
  int adaptThresh = 0;
  int count = 0;
  int lastW = 0, lastH = 0;
  int numFramesEstimate = 15;

  /// vp9_noise_estimate_init.
  void init(int width, int height) {
    enabled = 0;
    level = (width * height < 1280 * 720) ? _kLowLow : _kLow;
    value = 0;
    count = 0;
    thresh = 90;
    lastW = 0;
    lastH = 0;
    if (width * height >= 1920 * 1080) {
      thresh = 200;
    } else if (width * height >= 1280 * 720) {
      thresh = 140;
    } else if (width * height >= 640 * 360) {
      thresh = 115;
    }
    numFramesEstimate = 15;
    adaptThresh = (3 * thresh) >> 1;
  }

  /// vp9_noise_estimate_extract_level.
  int extractLevel() {
    if (value > (thresh << 1)) return _kHigh;
    if (value > thresh) return _kMedium;
    if (value > (thresh >> 1)) return _kLow;
    return _kLowLow;
  }
}

/// `RD_OPT`.
final class _RdOpt {
  final Int32List threshMult = Int32List(_maxModes);

  /// threshes[segment][bsize][mode].
  final Int32List threshes = Int32List(maxSegments * blockSizes * _maxModes);

  /// prediction_type_threshes[ref][mode], filter_threshes[ref][ctx].
  final Int64List predictionTypeThreshes = Int64List(4 * 3);
  final Int64List filterThreshes = Int64List(4 * 4);
  int rdmult = 0;
  int rddiv = 0;
}
