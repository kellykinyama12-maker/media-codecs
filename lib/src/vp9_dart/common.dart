// Shared VP9 decoder state and data types: a port of the parts of libvpx
// 1.16.0 vp9/common/{vp9_blockd,vp9_onyxc_int,vp9_enums,vp9_scale,
// vp9_seg_common,vp9_loopfilter}.h that the decoder needs (8-bit only).

import 'dart:typed_data';

import 'bit_reader.dart';
import 'tables.g.dart';

/// Thrown by `Vp9Decoder.decode` when the stream is corrupt or unsupported.
final class Vp9DecodeException implements Exception {
  Vp9DecodeException(this.message);

  final String message;

  @override
  String toString() => 'Vp9DecodeException: $message';
}

/// `vpx_internal_error`.
Never vp9Error(String message) => throw Vp9DecodeException(message);

// BLOCK_SIZE
const int block4x4 = 0, block4x8 = 1, block8x4 = 2, block8x8 = 3;
const int block8x16 = 4, block16x8 = 5, block16x16 = 6, block16x32 = 7;
const int block32x16 = 8, block32x32 = 9, block32x64 = 10, block64x32 = 11;
const int block64x64 = 12, blockInvalid = 13, blockSizes = 13;

// PARTITION_TYPE
const int partitionNone = 0, partitionHorz = 1, partitionVert = 2;
const int partitionSplit = 3;

// PREDICTION_MODE (intra modes 0..9 are in dsp/intrapred.dart)
const int nearestMv = 10, nearMv = 11, zeroMv = 12, newMv = 13;

// TX_MODE
const int only4x4 = 0, allow32x32 = 3, txModeSelect = 4;

// INTERP_FILTER
const int eightTap = 0, eightTapSmooth = 1, eightTapSharp = 2;
const int bilinearFilter = 3, switchableFilters = 3, switchable = 4;

// REFERENCE_MODE
const int singleReference = 0, compoundReference = 1;
const int referenceModeSelect = 2;

// MV_REFERENCE_FRAME
const int noRefFrame = -1, intraFrame = 0, lastFrame = 1, goldenFrame = 2;
const int altrefFrame = 3;

// FRAME_TYPE
const int keyFrame = 0, interFrame = 1;

// Segmentation
const int maxSegments = 8;
const int segLvlAltQ = 0, segLvlAltLf = 1, segLvlRefFrame = 2, segLvlSkip = 3;
const int segmentDeltaData = 0, segmentAbsData = 1;

const int refFrames = 8, refsPerFrame = 3, frameBuffers = 12;
const int frameContexts = 4;
const int miBlockSize = 8, miSize = 8;
const int maxLoopFilter = 63;

/// VP9_DEC_BORDER_IN_PIXELS.
const int decBorder = 32;

/// `MODE_INFO` (one per decoded block; shared by the 8x8 cells it covers).
final class ModeInfo {
  int sbType = 0;
  int mode = 0;
  int txSize = 0;
  int skip = 0;
  int segmentId = 0;
  int segIdPredicted = 0;
  int uvMode = 0;
  int interpFilter = 0;
  int ref0 = 0;
  int ref1 = noRefFrame;

  /// mv[ref] as (row, col): `[2 * ref]`, `[2 * ref + 1]`.
  final Int32List mv = Int32List(4);

  /// bmi[b].as_mode.
  final Uint8List bmiMode = Uint8List(4);

  /// bmi[b].as_mv[ref] as (row, col): `[4 * b + 2 * ref + rc]`.
  final Int32List bmiMv = Int32List(16);

  bool get isInter => ref0 > intraFrame;
  bool get hasSecondRef => ref1 > intraFrame;

  /// get_y_mode.
  int yMode(int block) => sbType < block8x8 ? bmiMode[block] : mode;

  /// Struct assignment (`*this = *o`).
  void copyFrom(ModeInfo o) {
    sbType = o.sbType;
    mode = o.mode;
    txSize = o.txSize;
    skip = o.skip;
    segmentId = o.segmentId;
    segIdPredicted = o.segIdPredicted;
    uvMode = o.uvMode;
    interpFilter = o.interpFilter;
    ref0 = o.ref0;
    ref1 = o.ref1;
    mv.setAll(0, o.mv);
    bmiMode.setAll(0, o.bmiMode);
    bmiMv.setAll(0, o.bmiMv);
  }

  /// memset(0).
  void clear() {
    sbType = 0;
    mode = 0;
    txSize = 0;
    skip = 0;
    segmentId = 0;
    segIdPredicted = 0;
    uvMode = 0;
    interpFilter = 0;
    ref0 = 0;
    ref1 = 0;
    mv.fillRange(0, 4, 0);
    bmiMode.fillRange(0, 4, 0);
    bmiMv.fillRange(0, 16, 0);
  }
}

/// `struct scale_factors` (vp9_scale.c).
final class ScaleFactors {
  static const int refScaleShift = 14;
  static const int refNoScale = 1 << refScaleShift;
  static const int refInvalidScale = -1;

  int xScaleFp = refInvalidScale;
  int yScaleFp = refInvalidScale;
  int xStepQ4 = 16;
  int yStepQ4 = 16;

  bool get isValid =>
      xScaleFp != refInvalidScale && yScaleFp != refInvalidScale;

  bool get isScaled =>
      isValid && (xScaleFp != refNoScale || yScaleFp != refNoScale);

  int scaledX(int v) => (v * xScaleFp) >> refScaleShift;
  int scaledY(int v) => (v * yScaleFp) >> refScaleShift;

  /// sf->scale_value_x.
  int scaleValueX(int v) => isScaled ? scaledX(v) : v;
  int scaleValueY(int v) => isScaled ? scaledY(v) : v;

  /// vp9_setup_scale_factors_for_frame.
  void setup(int otherW, int otherH, int thisW, int thisH) {
    if (!validRefFrameSize(otherW, otherH, thisW, thisH)) {
      xScaleFp = refInvalidScale;
      yScaleFp = refInvalidScale;
      return;
    }
    xScaleFp = (otherW << refScaleShift) ~/ thisW;
    yScaleFp = (otherH << refScaleShift) ~/ thisH;
    xStepQ4 = scaledX(16);
    yStepQ4 = scaledY(16);
  }
}

/// valid_ref_frame_size.
bool validRefFrameSize(int refW, int refH, int thisW, int thisH) =>
    2 * thisW >= refW &&
    2 * thisH >= refH &&
    thisW <= 16 * refW &&
    thisH <= 16 * refH;

/// A frame buffer (`RefCntBuffer`: YV12_BUFFER_CONFIG + MV_REF array) with a
/// [decBorder]-pixel border, laid out like vpx_realloc_frame_buffer.
final class FrameBuffer {
  int refCount = 0;

  int yCropWidth = 0, yCropHeight = 0, yWidth = 0, yHeight = 0;
  int uvCropWidth = 0, uvCropHeight = 0, uvWidth = 0, uvHeight = 0;
  int yStride = 0, uvStride = 0;
  int subsamplingX = 0, subsamplingY = 0;

  /// Planes; `planeOffset[p]` is the index of pixel (0, 0).
  final List<Uint8List> planes = [Uint8List(0), Uint8List(0), Uint8List(0)];
  final Int32List planeOffset = Int32List(3);

  /// MV_REF per mi: ref0, ref1, mv0 row, mv0 col, mv1 row, mv1 col.
  Int32List? mvs;
  int mvMiRows = 0, mvMiCols = 0;

  int stride(int plane) => plane == 0 ? yStride : uvStride;
  int cropWidth(int plane) => plane == 0 ? yCropWidth : uvCropWidth;
  int cropHeight(int plane) => plane == 0 ? yCropHeight : uvCropHeight;

  /// The border in pixels (luma).
  int border = decBorder;

  /// vpx_realloc_frame_buffer (contents are not preserved or cleared).
  void realloc(int width, int height, int ssX, int ssY,
      {int border = decBorder}) {
    this.border = border;
    final alignedWidth = (width + 7) & ~7;
    final alignedHeight = (height + 7) & ~7;
    final yStr = ((alignedWidth + 2 * border) + 31) & ~31;
    final uvW = alignedWidth >> ssX;
    final uvH = alignedHeight >> ssY;
    final uvStr = yStr >> ssX;
    final uvBorderW = border >> ssX;
    final uvBorderH = border >> ssY;
    final ySize = (alignedHeight + 2 * border) * yStr;
    final uvSize = (uvH + 2 * uvBorderH) * uvStr;
    if (planes[0].length < ySize) planes[0] = Uint8List(ySize);
    if (planes[1].length < uvSize) {
      planes[1] = Uint8List(uvSize);
      planes[2] = Uint8List(uvSize);
    }
    yCropWidth = width;
    yCropHeight = height;
    yWidth = alignedWidth;
    yHeight = alignedHeight;
    yStride = yStr;
    uvWidth = uvW;
    uvHeight = uvH;
    uvCropWidth = (width + ssX) >> ssX;
    uvCropHeight = (height + ssY) >> ssY;
    uvStride = uvStr;
    subsamplingX = ssX;
    subsamplingY = ssY;
    planeOffset[0] = border * yStr + border;
    planeOffset[1] = uvBorderH * uvStr + uvBorderW;
    planeOffset[2] = planeOffset[1];
  }
}

/// A decoded, shown 8-bit picture cropped to the display size. Chroma
/// planes are `((width + subsamplingX) >> subsamplingX)` x
/// `((height + subsamplingY) >> subsamplingY)`; all planes are tightly
/// packed (stride == plane width).
final class Vp9Frame {
  Vp9Frame(this.width, this.height, this.subsamplingX, this.subsamplingY,
      this.y, this.u, this.v);

  final int width, height, subsamplingX, subsamplingY;
  final Uint8List y, u, v;

  int get chromaWidth => (width + subsamplingX) >> subsamplingX;
  int get chromaHeight => (height + subsamplingY) >> subsamplingY;

  /// Y, U and V back to back (the layout hashed by the test-vector MD5s).
  Uint8List toBytes() {
    final out = Uint8List(y.length + u.length + v.length);
    out.setAll(0, y);
    out.setAll(y.length, u);
    out.setAll(y.length + u.length, v);
    return out;
  }

  static Vp9Frame fromBuffer(FrameBuffer b) {
    Uint8List crop(int p) {
      final w = b.cropWidth(p), h = b.cropHeight(p), s = b.stride(p);
      final out = Uint8List(w * h);
      final src = b.planes[p];
      var o = b.planeOffset[p];
      for (var r = 0; r < h; r++) {
        out.setRange(r * w, r * w + w, src, o);
        o += s;
      }
      return out;
    }

    return Vp9Frame(b.yCropWidth, b.yCropHeight, b.subsamplingX, b.subsamplingY,
        crop(0), crop(1), crop(2));
  }
}

/// `struct segmentation`.
final class Segmentation {
  bool enabled = false;
  bool updateMap = false;
  bool updateData = false;
  bool temporalUpdate = false;
  int absDelta = segmentDeltaData;
  final Uint8List treeProbs = Uint8List(7)..fillRange(0, 7, 255);
  final Uint8List predProbs = Uint8List(3)..fillRange(0, 3, 255);
  final Int32List featureMask = Int32List(maxSegments);
  final Int32List featureData = Int32List(maxSegments * 4);

  void clearAll() {
    featureMask.fillRange(0, maxSegments, 0);
    featureData.fillRange(0, featureData.length, 0);
  }

  /// segfeature_active.
  bool active(int segmentId, int feature) =>
      enabled && (featureMask[segmentId] & (1 << feature)) != 0;

  int data(int segmentId, int feature) => featureData[segmentId * 4 + feature];
}

/// `struct loopfilter` + `loop_filter_info_n`.
final class LoopFilterParams {
  int filterLevel = 0;
  int sharpnessLevel = 0;
  int lastSharpnessLevel = 0;
  bool modeRefDeltaEnabled = false;
  bool modeRefDeltaUpdate = false;
  final Int32List refDeltas = Int32List(4);
  final Int32List modeDeltas = Int32List(2);

  // loop_filter_info_n
  final Uint8List lim = Uint8List(maxLoopFilter + 1);
  final Uint8List mblim = Uint8List(maxLoopFilter + 1);
  final Uint8List hevThr = Uint8List(maxLoopFilter + 1);

  /// lvl[seg][ref][mode] at `(seg * 4 + ref) * 2 + mode`.
  final Uint8List lvl = Uint8List(maxSegments * 4 * 2);

  LoopFilterParams() {
    updateSharpness(0);
    for (var l = 0; l <= maxLoopFilter; l++) {
      hevThr[l] = l >> 4;
    }
  }

  /// update_sharpness.
  void updateSharpness(int sharpness) {
    for (var l = 0; l <= maxLoopFilter; l++) {
      var blockInsideLimit =
          l >> ((sharpness > 0 ? 1 : 0) + (sharpness > 4 ? 1 : 0));
      if (sharpness > 0 && blockInsideLimit > 9 - sharpness) {
        blockInsideLimit = 9 - sharpness;
      }
      if (blockInsideLimit < 1) blockInsideLimit = 1;
      lim[l] = blockInsideLimit;
      mblim[l] = 2 * (l + 2) + blockInsideLimit;
    }
  }

  /// get_filter_level.
  int filterLevelOf(ModeInfo mi) =>
      lvl[(mi.segmentId * 4 + mi.ref0) * 2 + modeLfLut[mi.mode]];
}

/// `LOOP_FILTER_MASK`.
final class LoopFilterMask {
  final List<int> leftY = List<int>.filled(4, 0);
  final List<int> aboveY = List<int>.filled(4, 0);
  int int4x4Y = 0;
  final List<int> leftUv = List<int>.filled(4, 0);
  final List<int> aboveUv = List<int>.filled(4, 0);
  int int4x4Uv = 0;
  final Uint8List lflY = Uint8List(64);

  void clear() {
    for (var i = 0; i < 4; i++) {
      leftY[i] = 0;
      aboveY[i] = 0;
      leftUv[i] = 0;
      aboveUv[i] = 0;
    }
    int4x4Y = 0;
    int4x4Uv = 0;
    lflY.fillRange(0, 64, 0);
  }
}

/// `FRAME_COUNTS` as flat counters.
final class FrameCounts {
  final yMode = Uint32List(4 * 10);
  final uvMode = Uint32List(10 * 10);
  final partition = Uint32List(16 * 4);

  /// coef[tx][plane][ref][band][ctx][4]
  final coef = Uint32List(4 * 2 * 2 * 6 * 6 * 4);

  /// eob_branch[tx][plane][ref][band][ctx]
  final eobBranch = Uint32List(4 * 2 * 2 * 6 * 6);
  final switchableInterp = Uint32List(4 * 3);
  final interMode = Uint32List(7 * 4);
  final intraInter = Uint32List(4 * 2);
  final compInter = Uint32List(5 * 2);
  final singleRef = Uint32List(5 * 2 * 2);
  final compRef = Uint32List(5 * 2);
  final tx32 = Uint32List(2 * 4);
  final tx16 = Uint32List(2 * 3);
  final tx8 = Uint32List(2 * 2);
  final skip = Uint32List(3 * 2);
  final mvJoints = Uint32List(4);

  /// Per MV component ([mvcCountSize] each): sign 0 (2), classes 2 (11),
  /// class0 13 (2), bits 15 (10 x 2), class0_fp 35 (2 x 4), fp 43 (4),
  /// class0_hp 47 (2), hp 49 (2).
  final mvComps = Uint32List(2 * mvcCountSize);

  static const int mvcCountSize = 51;
  static const int cSign = 0, cClasses = 2, cClass0 = 13, cBits = 15;
  static const int cClass0Fp = 35, cFp = 43, cClass0Hp = 47, cHp = 49;

  void clear() {
    for (final l in [
      yMode, uvMode, partition, coef, eobBranch, switchableInterp, //
      interMode, intraInter, compInter, singleRef, compRef, tx32, tx16, tx8,
      skip, mvJoints, mvComps,
    ]) {
      l.fillRange(0, l.length, 0);
    }
  }
}

/// `TileInfo`.
final class TileInfo {
  int miRowStart = 0, miRowEnd = 0, miColStart = 0, miColEnd = 0;
}

/// Per-tile decoding state (`TileWorkerData` + `MACROBLOCKD`).
final class TileState {
  TileState(this.reader);

  final BoolReader reader;
  final TileInfo tile = TileInfo();
  FrameCounts? counts;

  /// tran_low_t dqcoeff[32 * 32].
  final Int16List dqcoeff = Int16List(32 * 32);

  /// left_context[plane][16].
  final Uint8List leftContext = Uint8List(3 * 16);

  /// left_seg_context[8].
  final Uint8List leftSegContext = Uint8List(8);

  // Current block (set_offsets).
  int miOffset = 0; // index into the mi grid of the block's top-left
  ModeInfo? aboveMi, leftMi;
  int mbToLeftEdge = 0, mbToRightEdge = 0, mbToTopEdge = 0;
  int mbToBottomEdge = 0;
  int bmodeBlocksWl = 0, bmodeBlocksHl = 0;
  int maxBlocksWide = 0, maxBlocksHigh = 0;

  // Per plane.
  final Int32List n4W = Int32List(3), n4H = Int32List(3);
  final Int32List n4Wl = Int32List(3), n4Hl = Int32List(3);
  final Int32List aboveCtxOff = Int32List(3), leftCtxOff = Int32List(3);
  final Int32List dstOff = Int32List(3);
}

/// `VP9_COMMON` (the subset used by the decoder).
final class Vp9Common {
  int width = 0, height = 0, lastWidth = 0, lastHeight = 0;
  int renderWidth = 0, renderHeight = 0;
  int miRows = 0, miCols = 0;
  int subsamplingX = 0, subsamplingY = 0;
  int profile = 0, bitDepth = 8, colorSpace = 0, colorRange = 0;

  int frameType = keyFrame, lastFrameType = keyFrame;
  bool intraOnly = false, lastIntraOnly = false;
  bool showFrame = false, lastShowFrame = false, showExistingFrame = false;
  bool errorResilientMode = false;
  int resetFrameContext = 0;
  bool refreshFrameContext = false, frameParallelDecodingMode = false;
  int frameContextIdx = 0;
  bool allowHighPrecisionMv = false;
  int interpFilter = eightTap;
  bool usePrevFrameMvs = false;
  int currentVideoFrame = 0;

  final Int32List refFrameSignBias = Int32List(4);
  final Int32List refFrameMap = Int32List(refFrames)..fillRange(0, 8, -1);
  final Int32List nextRefFrameMap = Int32List(refFrames)..fillRange(0, 8, -1);
  final Int32List frameRefIdx = Int32List(refsPerFrame)..fillRange(0, 3, -1);
  final List<ScaleFactors> frameRefSf =
      List.generate(refsPerFrame, (_) => ScaleFactors());
  int newFbIdx = -1;
  final List<FrameBuffer> frameBufs =
      List.generate(frameBuffers, (_) => FrameBuffer());
  FrameBuffer? prevFrame;
  FrameBuffer? frameToShow;

  int txMode = 0;
  int referenceMode = singleReference;
  int compFixedRef = altrefFrame;
  final Int32List compVarRef = Int32List(2);

  int baseQindex = 0, yDcDeltaQ = 0, uvDcDeltaQ = 0, uvAcDeltaQ = 0;
  bool lossless = false;

  /// y_dequant[seg][dc, ac] / uv_dequant.
  final Int32List yDequant = Int32List(maxSegments * 2);
  final Int32List uvDequant = Int32List(maxSegments * 2);

  final Segmentation seg = Segmentation();
  final LoopFilterParams lf = LoopFilterParams();
  int log2TileCols = 0, log2TileRows = 0;

  /// cm->fc and cm->frame_contexts as FRAME_CONTEXT byte images.
  final Uint8List fc = Uint8List(frameContextSize);
  final List<Uint8List> frameContextsData =
      List.generate(frameContexts, (_) => Uint8List(frameContextSize));
  bool fcInitialized = false;
  final List<bool> frameContextInitialized =
      List<bool>.filled(frameContexts, false);
  final FrameCounts counts = FrameCounts();

  // Context buffers (vp9_alloc_context_buffers).
  List<ModeInfo> mi = const [];
  List<ModeInfo?> miGrid = const [];
  Uint8List aboveContext = Uint8List(0);
  Uint8List aboveSegContext = Uint8List(0);
  int aboveContextAllocCols = 0;
  final List<Uint8List> segMapArray = [Uint8List(0), Uint8List(0)];
  int segMapIdx = 0, prevSegMapIdx = 1;
  int segMapAllocSize = 0;
  List<LoopFilterMask> lfm = const [];
  int lfmStride = 0;

  Uint8List get currentFrameSegMap => segMapArray[segMapIdx];
  Uint8List get lastFrameSegMap => segMapArray[prevSegMapIdx];

  bool get frameIsIntraOnly => frameType == keyFrame || intraOnly;

  FrameBuffer get curFrame => frameBufs[newFbIdx];

  int get alignedMiCols => (miCols + 7) & ~7;
}
