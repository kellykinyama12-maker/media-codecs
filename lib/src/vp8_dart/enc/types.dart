part of '../encoder.dart';

// Constants, frame buffers and small state structs of the encoder.

const int _keyFrame = 0, _interFrame = 1;

// MB_PREDICTION_MODE.
const int _dcPred = 0, _vPred = 1, _hPred = 2, _tmPred = 3, _bPred = 4;
const int _nearestMv = 5, _nearMv = 6, _zeroMv = 7, _newMv = 8;
const int _splitMv = 9;

// B_PREDICTION_MODE.
const int _bDcPred = 0, _bTmPred = 1, _bVePred = 2, _bHePred = 3;

// MV_REFERENCE_FRAME.
const int _intraFrame = 0, _lastFrame = 1, _goldenFrame = 2, _altrefFrame = 3;

// vpx_ref_frame_type_t flags.
const int _vp8Last = 1, _vp8Gold = 2, _vp8Altr = 4;

// FRAMETYPE_FLAGS.
const int _frameflagsKey = 1, _frameflagsGolden = 2, _frameflagsAltref = 4;

// END_USAGE.
const int _usageLocalFilePlayback = 0, _usageStreamFromServer = 1;
const int _usageConstrainedQuality = 2;

// MODE.
const int _modeRealtime = 0, _modeBestQuality = 2;

// THR_MODES and the mode / reference order of vp8_pick_inter_mode.
const int _maxModes = 20;
const int _thrZero1 = 0, _thrDc = 1, _thrNearest1 = 2, _thrNear1 = 3;
const int _thrZero2 = 4, _thrNearest2 = 5, _thrZero3 = 6, _thrNearest3 = 7;
const int _thrNear2 = 8, _thrNear3 = 9, _thrVPred = 10, _thrHPred = 11;
const int _thrTm = 12, _thrNew1 = 13, _thrNew2 = 14, _thrNew3 = 15;
const int _thrSplit1 = 16, _thrSplit2 = 17, _thrSplit3 = 18, _thrBPred = 19;

const List<int> _modeOrder = [
  _zeroMv, _dcPred, _nearestMv, _nearMv, _zeroMv, _nearestMv, _zeroMv, //
  _nearestMv, _nearMv, _nearMv, _vPred, _hPred, _tmPred, _newMv, _newMv,
  _newMv, _splitMv, _splitMv, _splitMv, _bPred,
];
const List<int> _refFrameOrder = [
  1, 0, 1, 1, 2, 2, 3, 3, 2, 3, 0, 0, 0, 1, 2, 3, 1, 2, 3, 0, //
];

// SEARCH_METHODS.
const int _searchDiamond = 0, _searchNstep = 1, _searchHex = 2;

const int _maxq = 127, _qindexRange = 128;
const int _minThreshmult = 32, _maxThreshmult = 512;
const int _gfZeromvZbinBoost = 12, _lfZeromvZbinBoost = 6, _mvZbinBoost = 4;
const int _zbinOqMax = 192;
const int _defaultGfInterval = 7, _minGfInterval = 4;
const int _keyFrameContext = 5;
const int _border = 32; // VP8BORDERINPIXELS
const int _maxMvsearchSteps = 8;
const int _maxFullPelVal = (1 << _maxMvsearchSteps) - 1;
const int _maxFirstStep = 1 << (_maxMvsearchSteps - 1);
const int _mvMax = 1023, _mvVals = 2 * _mvMax + 1;
const int _mvfpMax = 255;
const int _mvlongWidth = 10;
const int _maxErrorBins = 1024;
const int _intMax = 0x7fffffff;
const int _uintMax = 0xffffffff;
const int _shrtMin = -32768, _shrtMax = 32767;
const int _maxLayers = 5;
const int _maxPeriodicity = 16;
const int _bperMbNormbits = 9;
const double _minBpbFactor = 0.01, _maxBpbFactor = 50;

// Offsets into the flat rd_costs struct (VP8_COMP::rd_costs); libvpx's mv
// cost lookups can index past one array into the next, so they share one
// buffer laid out as in C.
const int _rcMvcost0 = 0, _rcMvcost1 = 2048; // centre at +mv_max+1
const int _rcMvsadcost0 = 4096, _rcMvsadcost1 = 4608; // centre +mvfp_max+1
const int _rcMbmodeCost = 5120; // [2][10]
const int _rcIntraUvModeCost = 5140; // [2][10]
const int _rcBmodeCosts = 5160; // [10][10][10]
const int _rcInterBmodeCosts = 6160; // [14]
const int _rcTokenCosts = 6174; // [4][8][3][12]
const int _rcSize = 7326;

int _clampInt(int v, int lo, int hi) => v < lo ? lo : (v > hi ? hi : v);

/// Wraps to a C int.
int _i32(int v) => (v & 0xffffffff).toSigned(32);

/// RDCOST(RM, DM, R, D) in C int arithmetic.
int _rdcost(int rm, int dm, int r, int d) =>
    _i32(((128 + r * rm) >> 8) + dm * d);

/// The configuration libvpx's vp8_cx_iface builds (VP8_CONFIG).
final class _Oxcf {
  int version = 0;
  int width = 0, height = 0;
  int timebaseNum = 1, timebaseDen = 30;
  int targetBandwidth = 0;
  int noiseSensitivity = 0;
  int sharpness = 0;
  int cpuUsed = 0;
  int rcMaxIntraBitratePct = 0;
  int gfCbrBoostPct = 0;
  int screenContentMode = 0;
  int mode = _modeBestQuality;
  int autoKey = 0;
  int keyFreq = 0;
  int allowLag = 0;
  int lagInFrames = 0;
  int endUsage = 0;
  int underShootPct = 0, overShootPct = 0;
  int startingBufferLevel = 0, optimalBufferLevel = 0, maximumBufferSize = 0;
  int startingBufferLevelInMs = 0, optimalBufferLevelInMs = 0;
  int maximumBufferSizeInMs = 0;
  int fixedQ = -1;
  int worstAllowedQ = 0, bestAllowedQ = 0, cqLevel = 0;
  int allowSpatialResampling = 0;
  int allowDf = 0, dropFramesWaterMark = 0;
  int twoPassVbrminSection = 0;
  int playAlternate = 0;
  int altFreq = 0;
  int multiThreaded = 0;
  int tokenPartitions = 0;
  int encodeBreakout = 0;
  int errorResilientMode = 0;
  int arnrMaxFrames = 0;
  int tuning = 0;
  int numberOfLayers = 1;
  final Int32List targetBitrate = Int32List(_maxPeriodicity);
  final Int32List rateDecimator = Int32List(_maxPeriodicity);
  int periodicity = 0;
  final Int32List layerId = Int32List(_maxPeriodicity);

  _Oxcf copy() => _Oxcf()
    ..version = version
    ..width = width
    ..height = height
    ..timebaseNum = timebaseNum
    ..timebaseDen = timebaseDen
    ..targetBandwidth = targetBandwidth
    ..noiseSensitivity = noiseSensitivity
    ..sharpness = sharpness
    ..cpuUsed = cpuUsed
    ..rcMaxIntraBitratePct = rcMaxIntraBitratePct
    ..gfCbrBoostPct = gfCbrBoostPct
    ..screenContentMode = screenContentMode
    ..mode = mode
    ..autoKey = autoKey
    ..keyFreq = keyFreq
    ..allowLag = allowLag
    ..lagInFrames = lagInFrames
    ..endUsage = endUsage
    ..underShootPct = underShootPct
    ..overShootPct = overShootPct
    ..startingBufferLevel = startingBufferLevel
    ..optimalBufferLevel = optimalBufferLevel
    ..maximumBufferSize = maximumBufferSize
    ..startingBufferLevelInMs = startingBufferLevelInMs
    ..optimalBufferLevelInMs = optimalBufferLevelInMs
    ..maximumBufferSizeInMs = maximumBufferSizeInMs
    ..fixedQ = fixedQ
    ..worstAllowedQ = worstAllowedQ
    ..bestAllowedQ = bestAllowedQ
    ..cqLevel = cqLevel
    ..allowSpatialResampling = allowSpatialResampling
    ..allowDf = allowDf
    ..dropFramesWaterMark = dropFramesWaterMark
    ..twoPassVbrminSection = twoPassVbrminSection
    ..playAlternate = playAlternate
    ..altFreq = altFreq
    ..multiThreaded = multiThreaded
    ..tokenPartitions = tokenPartitions
    ..encodeBreakout = encodeBreakout
    ..errorResilientMode = errorResilientMode
    ..arnrMaxFrames = arnrMaxFrames
    ..tuning = tuning
    ..numberOfLayers = numberOfLayers
    ..targetBitrate.setAll(0, targetBitrate)
    ..rateDecimator.setAll(0, rateDecimator)
    ..periodicity = periodicity
    ..layerId.setAll(0, layerId);
}

/// A YV12_BUFFER_CONFIG allocated by vp8_yv12_alloc_frame_buffer: planes of
/// the 16-aligned size with a [border]-pixel border, in one buffer.
final class _Yv12 {
  _Yv12(int width, int height)
      : yWidth = (width + 15) & ~15,
        yHeight = (height + 15) & ~15,
        yCropWidth = width,
        yCropHeight = height {
    yStride = ((yWidth + 2 * border) + 31) & ~31;
    final yplaneSize = (yHeight + 2 * border) * yStride;
    uvWidth = yWidth >> 1;
    uvHeight = yHeight >> 1;
    uvStride = yStride >> 1;
    final uvplaneSize = (uvHeight + border) * uvStride;
    buf = Uint8List(yplaneSize + 2 * uvplaneSize);
    yOff = border * yStride + border;
    uOff = yplaneSize + (border ~/ 2) * uvStride + border ~/ 2;
    vOff = yplaneSize + uvplaneSize + (border ~/ 2) * uvStride + border ~/ 2;
  }

  final int border = _border;
  final int yWidth, yHeight, yCropWidth, yCropHeight;
  late final int yStride, uvWidth, uvHeight, uvStride;
  late final Uint8List buf;
  late final ByteData bd = ByteData.sublistView(buf);
  late final int yOff, uOff, vOff;
  int flags = 0;

  int get uvCropWidth => (yCropWidth + 1) >> 1;
  int get uvCropHeight => (yCropHeight + 1) >> 1;
}

/// LAYER_CONTEXT.
final class _LayerContext {
  double framerate = 0;
  int targetBandwidth = 0;
  int startingBufferLevel = 0, optimalBufferLevel = 0, maximumBufferSize = 0;
  int startingBufferLevelInMs = 0, optimalBufferLevelInMs = 0;
  int maximumBufferSizeInMs = 0;
  int avgFrameSizeForLayer = 0;
  int bufferLevel = 0, bitsOffTarget = 0;
  int totalActualBits = 0, totalTargetVsActual = 0;
  int worstQuality = 0, activeWorstQuality = 0;
  int bestQuality = 0, activeBestQuality = 0;
  int niAvQi = 0, niTotQi = 0, niFrames = 0, avgFrameQindex = 0;
  double rateCorrectionFactor = 0;
  double keyFrameRateCorrectionFactor = 0;
  double gfRateCorrectionFactor = 0;
  int zbinOverQuant = 0;
  int interFrameTarget = 0;
  int totalByteCount = 0;
  int filterLevel = 0;
  int framesSinceLastDropOvershoot = 0;
  int forceMaxqp = 0;
  int lastFramePercentIntra = 0;
  final Int32List countMbRefFrameUsage = Int32List(4);
  final Int32List lastQ = Int32List(2);
}

/// FRAME_CONTEXT: the probabilities that persist between frames.
final class _FrameContext {
  final Uint8List bmodeProb = Uint8List(9);
  final Uint8List ymodeProb = Uint8List(4);
  final Uint8List uvModeProb = Uint8List(3);
  final Uint8List subMvRefProb = Uint8List(3);
  final Uint8List coefProbs = Uint8List(4 * 8 * 3 * 11);
  final Uint8List mvc = Uint8List(2 * 19);

  void copyFrom(_FrameContext o) {
    bmodeProb.setAll(0, o.bmodeProb);
    ymodeProb.setAll(0, o.ymodeProb);
    uvModeProb.setAll(0, o.uvModeProb);
    subMvRefProb.setAll(0, o.subMvRefProb);
    coefProbs.setAll(0, o.coefProbs);
    mvc.setAll(0, o.mvc);
  }
}

/// SPEED_FEATURES.
final class _SpeedFeatures {
  int rd = 0;
  int searchMethod = 0;
  int improvedQuant = 0;
  int improvedDct = 0;
  int autoFilter = 0;
  int recodeLoop = 0;
  int iterativeSubPixel = 0;
  int halfPixelSearch = 0;
  int quarterPixelSearch = 0;
  final Int32List threshMult = Int32List(_maxModes);
  int maxStepSearchSteps = _maxMvsearchSteps;
  int firstStep = 0;
  int optimizeCoefficients = 1;
  int useFastquantForPick = 0;
  int noSkipBlock4x4Search = 1;
  int improvedMvPred = 1;
}

/// Quantizer tables for one plane type, [Q][16] each (VP8_COMP Y1quant...).
final class _QuantTables {
  final Int16List quant = Int16List(_qindexRange * 16);
  final Int16List quantShift = Int16List(_qindexRange * 16);
  final Int16List zbin = Int16List(_qindexRange * 16);
  final Int16List round = Int16List(_qindexRange * 16);
  final Int16List zrunZbinBoost = Int16List(_qindexRange * 16);
  final Int16List quantFast = Int16List(_qindexRange * 16);

  /// VP8_COMMON Y1dequant etc.: [Q][2].
  final Int16List dequant = Int16List(_qindexRange * 2);
}
