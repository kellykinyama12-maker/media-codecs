// Pure-Dart VP9 decoder (profiles 0 and 1, 8-bit, single-threaded): a port
// of libvpx 1.16.0 vp9/decoder/{vp9_decoder,vp9_decodeframe}.c and the
// superframe handling of vp9/vp9_dx_iface.c. Output is bit-exact with
// libvpx (checked against the official test-vector MD5s).

import 'dart:typed_data';

import 'bit_reader.dart';
import 'common.dart';
import 'decode_mv.dart';
import 'detokenize.dart';
import 'dsp/inv_txfm.dart';
import 'entropy.dart';
import 'loopfilter_frame.dart';
import 'recon.dart';
import 'tables.g.dart';

export 'common.dart' show Vp9DecodeException, Vp9Frame;

final List<List<Int16List>> _scans = [
  [scan0_0, scan0_1, scan0_2, scan0_3],
  [scan1_0, scan1_1, scan1_2, scan1_3],
  [scan2_0, scan2_1, scan2_2, scan2_3],
  [scan3_0, scan3_1, scan3_2, scan3_3],
];
final List<List<Int16List>> _neighbors = [
  [neighbors0_0, neighbors0_1, neighbors0_2, neighbors0_3],
  [neighbors1_0, neighbors1_1, neighbors1_2, neighbors1_3],
  [neighbors2_0, neighbors2_1, neighbors2_2, neighbors2_3],
  [neighbors3_0, neighbors3_1, neighbors3_2, neighbors3_3],
];

/// Largest frame area accepted (guards allocations on corrupt data).
const int _maxArea = 1 << 26;

/// A VP9 decoder. Feed it one compressed packet (an IVF/WebM frame, which may
/// be a superframe) at a time with [decode].
final class Vp9Decoder {
  final Vp9Common _cm = Vp9Common();

  // VP9Decoder (pbi) state.
  bool _needResync = true;
  int _refreshFrameFlags = 0;
  bool _holdRefBuf = false;
  int _curFrameIdx = -1;

  // vpx_codec_alg_priv_t state.
  bool _ctxNeedResync = true;
  bool _haveStreamInfo = false;
  bool _readyForNewData = true;

  final List<TileState> _tiles = [];

  /// Decodes one packet and returns the frame to show, if any (libvpx shows
  /// at most one frame per packet: the last frame of a superframe, when it
  /// is shown). Throws [Vp9DecodeException] on corrupt or unsupported data.
  List<Vp9Frame> decode(Uint8List data) {
    if (data.isEmpty) return const [];
    final sizes = _parseSuperframeIndex(data);
    try {
      if (sizes.isNotEmpty) {
        var start = 0;
        for (final size in sizes) {
          if (size > data.length - start) {
            vp9Error('Invalid frame size in index');
          }
          _decodeOne(data, start, start + size);
          start += size;
        }
      } else {
        var start = 0;
        final end = data.length;
        while (start < end) {
          start = _decodeOne(data, start, end);
          while (start < end && data[start] == 0) {
            ++start;
          }
        }
      }
    } on Vp9DecodeException {
      rethrow;
    } on RangeError catch (e) {
      _onError();
      throw Vp9DecodeException('Corrupt frame ($e)');
    }
    return _getFrame();
  }

  // -------------------------------------------------------------------------
  // vp9_dx_iface.c

  /// vp9_parse_superframe_index.
  static List<int> _parseSuperframeIndex(Uint8List data) {
    final marker = data[data.length - 1];
    if ((marker & 0xe0) == 0xc0) {
      final frames = (marker & 0x7) + 1;
      final mag = ((marker >> 3) & 0x3) + 1;
      final indexSz = 2 + mag * frames;
      if (data.length < indexSz) {
        throw Vp9DecodeException('Invalid superframe index');
      }
      if (data[data.length - indexSz] != marker) {
        throw Vp9DecodeException('Invalid superframe index');
      }
      var x = data.length - indexSz + 1;
      final sizes = <int>[];
      for (var i = 0; i < frames; ++i) {
        var sz = 0;
        for (var j = 0; j < mag; ++j) {
          sz |= data[x++] << (j * 8);
        }
        sizes.add(sz);
      }
      return sizes;
    }
    return const [];
  }

  /// decoder_peek_si_internal: true if the frame is a key frame or an
  /// intra-only frame whose header gives the stream size.
  bool _peekStreamInfo(Uint8List data, int start, int end) {
    final size = end - start;
    if (size < 1) vp9Error('Truncated packet');
    final rb = BitReader(data, start, end);
    final frameMarker = rb.readLiteral(2);
    var profile = rb.readBit() | (rb.readBit() << 1);
    if (profile > 2) profile += rb.readBit();
    if (frameMarker != 2 || profile >= 4) vp9Error('Invalid frame marker');
    if (rb.readBit() != 0) return false; // show_existing_frame
    if (size < 10) vp9Error('Truncated packet');
    final isKf = rb.readBit() == 0;
    final showFrame = rb.readBit();
    final errorResilient = rb.readBit();
    if (isKf) {
      if (!_readSyncCode(rb)) vp9Error('Invalid frame sync code');
      if (!_skipColorConfig(profile, rb)) vp9Error('Unsupported color format');
      return true;
    }
    final intraOnly = showFrame != 0 ? 0 : rb.readBit();
    if (errorResilient == 0) rb.readLiteral(2);
    if (intraOnly != 0) {
      if (!_readSyncCode(rb)) vp9Error('Invalid frame sync code');
      if (profile > 0 && !_skipColorConfig(profile, rb)) {
        vp9Error('Unsupported color format');
      }
      return true;
    }
    return false;
  }

  static bool _skipColorConfig(int profile, BitReader rb) {
    if (profile >= 2) rb.readBit();
    final colorSpace = rb.readLiteral(3);
    if (colorSpace != 7) {
      rb.readBit();
      if (profile == 1 || profile == 3) rb.readLiteral(3);
    } else {
      if (profile == 1 || profile == 3) {
        rb.readBit();
      } else {
        return false;
      }
    }
    return true;
  }

  /// decode_one: returns the end of the consumed data.
  int _decodeOne(Uint8List data, int start, int end) {
    if (!_haveStreamInfo) {
      if (!_peekStreamInfo(data, start, end)) {
        throw Vp9DecodeException('Stream must start with a key frame');
      }
      _haveStreamInfo = true;
    }
    final consumed = _receiveCompressedData(data, start, end);
    // check_resync
    if (_ctxNeedResync &&
        !_needResync &&
        (_cm.intraOnly || _cm.frameType == keyFrame)) {
      _ctxNeedResync = false;
    }
    return consumed;
  }

  /// decoder_get_frame / vp9_get_raw_frame.
  List<Vp9Frame> _getFrame() {
    if (_readyForNewData) return const [];
    _readyForNewData = true;
    if (!_cm.showFrame) return const [];
    if (_ctxNeedResync) return const [];
    return [Vp9Frame.fromBuffer(_cm.frameToShow!)];
  }

  // -------------------------------------------------------------------------
  // vp9_decoder.c

  void _decreaseRefCount(int idx) {
    if (idx >= 0) {
      final b = _cm.frameBufs[idx];
      if (b.refCount > 0) --b.refCount;
    }
  }

  int _getFreeFb() {
    for (var i = 0; i < frameBuffers; ++i) {
      if (_cm.frameBufs[i].refCount == 0) {
        _cm.frameBufs[i].refCount = 1;
        return i;
      }
    }
    return -1;
  }

  /// release_fb_on_decoder_exit + releasing the current frame.
  void _onError() {
    final cm = _cm;
    if (_holdRefBuf) {
      var refIndex = 0;
      for (var mask = _refreshFrameFlags; mask != 0; mask >>= 1) {
        final oldIdx = cm.refFrameMap[refIndex];
        _decreaseRefCount(oldIdx);
        if ((mask & 1) != 0) _decreaseRefCount(oldIdx);
        ++refIndex;
      }
      for (; refIndex < refFrames && !cm.showExistingFrame; ++refIndex) {
        _decreaseRefCount(cm.refFrameMap[refIndex]);
      }
      _holdRefBuf = false;
    }
    _decreaseRefCount(cm.newFbIdx);
    _readyForNewData = true;
    _needResync = true;
    _ctxNeedResync = true;
  }

  void _swapFrameBuffers() {
    final cm = _cm;
    var refIndex = 0;
    for (var mask = _refreshFrameFlags; mask != 0; mask >>= 1) {
      final oldIdx = cm.refFrameMap[refIndex];
      _decreaseRefCount(oldIdx);
      if ((mask & 1) != 0) _decreaseRefCount(oldIdx);
      cm.refFrameMap[refIndex] = cm.nextRefFrameMap[refIndex];
      ++refIndex;
    }
    for (; refIndex < refFrames && !cm.showExistingFrame; ++refIndex) {
      _decreaseRefCount(cm.refFrameMap[refIndex]);
      cm.refFrameMap[refIndex] = cm.nextRefFrameMap[refIndex];
    }
    _holdRefBuf = false;
    cm.frameToShow = cm.frameBufs[cm.newFbIdx];
    --cm.frameBufs[cm.newFbIdx].refCount;
    cm.frameRefIdx.fillRange(0, 3, -1);
  }

  /// vp9_receive_compressed_data.
  int _receiveCompressedData(Uint8List data, int start, int end) {
    final cm = _cm;
    _readyForNewData = false;
    cm.newFbIdx = _getFreeFb();
    if (cm.newFbIdx < 0) {
      _readyForNewData = true;
      throw Vp9DecodeException('Unable to find free frame buffer');
    }
    _curFrameIdx = cm.newFbIdx;
    _holdRefBuf = false;
    int consumed;
    try {
      consumed = _decodeFrame(data, start, end);
      _swapFrameBuffers();
    } on Vp9DecodeException {
      _onError();
      rethrow;
    } on Error catch (e) {
      _onError();
      throw Vp9DecodeException('Corrupt frame ($e)');
    }
    if (!cm.showExistingFrame) {
      cm.lastShowFrame = cm.showFrame;
      cm.prevFrame = cm.frameBufs[_curFrameIdx];
      if (cm.seg.enabled) {
        final t = cm.segMapIdx;
        cm.segMapIdx = cm.prevSegMapIdx;
        cm.prevSegMapIdx = t;
      }
    }
    cm.lastWidth = cm.width;
    cm.lastHeight = cm.height;
    if (cm.showFrame) cm.currentVideoFrame++;
    return consumed;
  }

  // -------------------------------------------------------------------------
  // vp9_decodeframe.c: headers.

  static bool _readSyncCode(BitReader rb) =>
      rb.readLiteral(8) == 0x49 &&
      rb.readLiteral(8) == 0x83 &&
      rb.readLiteral(8) == 0x42;

  void _readBitdepthColorspaceSampling(BitReader rb) {
    final cm = _cm;
    if (cm.profile >= 2) vp9Error('Unsupported bitstream profile');
    cm.bitDepth = 8;
    cm.colorSpace = rb.readLiteral(3);
    if (cm.colorSpace != 7) {
      cm.colorRange = rb.readBit();
      if (cm.profile == 1 || cm.profile == 3) {
        cm.subsamplingX = rb.readBit();
        cm.subsamplingY = rb.readBit();
        if (cm.subsamplingX == 1 && cm.subsamplingY == 1) {
          vp9Error('4:2:0 color not supported in profile 1 or 3');
        }
        if (rb.readBit() != 0) vp9Error('Reserved bit set');
      } else {
        cm.subsamplingX = cm.subsamplingY = 1;
      }
    } else {
      cm.colorRange = 1;
      if (cm.profile == 1 || cm.profile == 3) {
        cm.subsamplingX = cm.subsamplingY = 0;
        if (rb.readBit() != 0) vp9Error('Reserved bit set');
      } else {
        vp9Error('4:4:4 color not supported in profile 0 or 2');
      }
    }
  }

  void _readFrameSize(BitReader rb, List<int> wh) {
    wh[0] = rb.readLiteral(16) + 1;
    wh[1] = rb.readLiteral(16) + 1;
  }

  /// vp9_alloc_context_buffers / vp9_set_mb_mi.
  void _setMbMi(int width, int height) {
    final cm = _cm;
    cm.miCols = ((width + 7) & ~7) >> 3;
    cm.miRows = ((height + 7) & ~7) >> 3;
  }

  void _allocContextBuffers(int width, int height) {
    final cm = _cm;
    _setMbMi(width, height);
    final miSizeNeeded = cm.miRows * cm.miCols;
    if (cm.mi.length < miSizeNeeded) {
      cm.mi = List.generate(miSizeNeeded, (_) => ModeInfo());
    }
    if (cm.aboveContextAllocCols < cm.miCols) {
      cm.aboveContext = Uint8List(2 * cm.alignedMiCols * 3);
      cm.aboveSegContext = Uint8List(cm.alignedMiCols);
      cm.aboveContextAllocCols = cm.miCols;
    }
    if (cm.segMapAllocSize < cm.miRows * cm.miCols) {
      cm.segMapArray[0] = Uint8List(cm.miRows * cm.miCols);
      cm.segMapArray[1] = Uint8List(cm.miRows * cm.miCols);
      cm.segMapAllocSize = cm.miRows * cm.miCols;
      cm.segMapIdx = 0;
      cm.prevSegMapIdx = 1;
    }
  }

  /// resize_context_buffers.
  void _resizeContextBuffers(int width, int height) {
    final cm = _cm;
    if (width * height > _maxArea) {
      vp9Error('Dimensions of ${width}x$height beyond allowed size');
    }
    if (cm.width != width || cm.height != height) {
      final newMiRows = ((height + 7) & ~7) >> 3;
      final newMiCols = ((width + 7) & ~7) >> 3;
      if (newMiCols > cm.miCols || newMiRows > cm.miRows) {
        _allocContextBuffers(width, height);
      } else {
        _setMbMi(width, height);
      }
      // vp9_init_context_buffers
      cm.miGrid = List<ModeInfo?>.filled(cm.miRows * cm.miCols, null);
      cm.lastFrameSegMap.fillRange(0, cm.miRows * cm.miCols, 0);
      cm.width = width;
      cm.height = height;
    }
    final cur = cm.curFrame;
    if (cur.mvs == null ||
        cm.miRows > cur.mvMiRows ||
        cm.miCols > cur.mvMiCols) {
      cur.mvs = Int32List(cm.miRows * cm.miCols * 6);
      cur.mvMiRows = cm.miRows;
      cur.mvMiCols = cm.miCols;
    }
  }

  void _setupRenderSize(BitReader rb) {
    final cm = _cm;
    cm.renderWidth = cm.width;
    cm.renderHeight = cm.height;
    if (rb.readBit() != 0) {
      final wh = [0, 0];
      _readFrameSize(rb, wh);
      cm.renderWidth = wh[0];
      cm.renderHeight = wh[1];
    }
  }

  void _setupFrameSize(BitReader rb) {
    final cm = _cm;
    final wh = [0, 0];
    _readFrameSize(rb, wh);
    _resizeContextBuffers(wh[0], wh[1]);
    _setupRenderSize(rb);
    cm.curFrame.realloc(cm.width, cm.height, cm.subsamplingX, cm.subsamplingY);
  }

  void _setupFrameSizeWithRefs(BitReader rb) {
    final cm = _cm;
    var width = 0, height = 0;
    var found = false;
    for (var i = 0; i < refsPerFrame; ++i) {
      if (rb.readBit() != 0) {
        final idx = cm.frameRefIdx[i];
        if (idx != -1) {
          final buf = cm.frameBufs[idx];
          width = buf.yCropWidth;
          height = buf.yCropHeight;
          found = true;
          break;
        } else {
          vp9Error('Failed to decode frame size');
        }
      }
    }
    if (!found) {
      final wh = [0, 0];
      _readFrameSize(rb, wh);
      width = wh[0];
      height = wh[1];
    }
    if (width <= 0 || height <= 0) vp9Error('Invalid frame size');
    var hasValidRefFrame = false;
    for (var i = 0; i < refsPerFrame; ++i) {
      final idx = cm.frameRefIdx[i];
      if (idx != -1) {
        final b = cm.frameBufs[idx];
        if (validRefFrameSize(b.yCropWidth, b.yCropHeight, width, height)) {
          hasValidRefFrame = true;
        }
      }
    }
    if (!hasValidRefFrame) vp9Error('Referenced frame has invalid size');
    for (var i = 0; i < refsPerFrame; ++i) {
      final idx = cm.frameRefIdx[i];
      if (idx == -1 ||
          cm.frameBufs[idx].subsamplingX != cm.subsamplingX ||
          cm.frameBufs[idx].subsamplingY != cm.subsamplingY) {
        vp9Error('Referenced frame has incompatible color format');
      }
    }
    _resizeContextBuffers(width, height);
    _setupRenderSize(rb);
    cm.curFrame.realloc(cm.width, cm.height, cm.subsamplingX, cm.subsamplingY);
  }

  void _setupLoopfilter(BitReader rb) {
    final lf = _cm.lf;
    lf.filterLevel = rb.readLiteral(6);
    lf.sharpnessLevel = rb.readLiteral(3);
    lf.modeRefDeltaUpdate = false;
    lf.modeRefDeltaEnabled = rb.readBit() != 0;
    if (lf.modeRefDeltaEnabled) {
      lf.modeRefDeltaUpdate = rb.readBit() != 0;
      if (lf.modeRefDeltaUpdate) {
        for (var i = 0; i < 4; i++) {
          if (rb.readBit() != 0) lf.refDeltas[i] = rb.readSignedLiteral(6);
        }
        for (var i = 0; i < 2; i++) {
          if (rb.readBit() != 0) lf.modeDeltas[i] = rb.readSignedLiteral(6);
        }
      }
    }
  }

  int _readDeltaQ(BitReader rb) =>
      rb.readBit() != 0 ? rb.readSignedLiteral(4) : 0;

  void _setupQuantization(BitReader rb) {
    final cm = _cm;
    cm.baseQindex = rb.readLiteral(8);
    cm.yDcDeltaQ = _readDeltaQ(rb);
    cm.uvDcDeltaQ = _readDeltaQ(rb);
    cm.uvAcDeltaQ = _readDeltaQ(rb);
    cm.lossless = cm.baseQindex == 0 &&
        cm.yDcDeltaQ == 0 &&
        cm.uvDcDeltaQ == 0 &&
        cm.uvAcDeltaQ == 0;
  }

  void _setupSegmentation(BitReader rb) {
    final seg = _cm.seg;
    seg.updateMap = false;
    seg.updateData = false;
    seg.enabled = rb.readBit() != 0;
    if (!seg.enabled) return;
    seg.updateMap = rb.readBit() != 0;
    if (seg.updateMap) {
      for (var i = 0; i < 7; i++) {
        seg.treeProbs[i] = rb.readBit() != 0 ? rb.readLiteral(8) : 255;
      }
      seg.temporalUpdate = rb.readBit() != 0;
      for (var i = 0; i < 3; i++) {
        seg.predProbs[i] =
            seg.temporalUpdate && rb.readBit() != 0 ? rb.readLiteral(8) : 255;
      }
    }
    seg.updateData = rb.readBit() != 0;
    if (seg.updateData) {
      seg.absDelta = rb.readBit();
      seg.clearAll();
      for (var i = 0; i < maxSegments; i++) {
        for (var j = 0; j < 4; j++) {
          var data = 0;
          if (rb.readBit() != 0) {
            seg.featureMask[i] |= 1 << j;
            final max = segFeatureDataMax[j];
            data = rb.readLiteral(max == 0 ? 0 : max.bitLength);
            if (data > max) data = max;
            if (segFeatureDataSigned[j] != 0 && rb.readBit() != 0) data = -data;
          }
          seg.featureData[i * 4 + j] = data;
        }
      }
    }
  }

  int _clampQ(int q) => q < 0 ? 0 : (q > 255 ? 255 : q);

  void _setupSegmentationDequant() {
    final cm = _cm;
    int qindexFor(int i) {
      if (cm.seg.active(i, segLvlAltQ)) {
        final data = cm.seg.data(i, segLvlAltQ);
        return _clampQ(
            cm.seg.absDelta == segmentAbsData ? data : cm.baseQindex + data);
      }
      return cm.baseQindex;
    }

    final n = cm.seg.enabled ? maxSegments : 1;
    for (var i = 0; i < n; ++i) {
      final q = cm.seg.enabled ? qindexFor(i) : cm.baseQindex;
      cm.yDequant[2 * i] = dcQLookup[_clampQ(q + cm.yDcDeltaQ)];
      cm.yDequant[2 * i + 1] = acQLookup[_clampQ(q)];
      cm.uvDequant[2 * i] = dcQLookup[_clampQ(q + cm.uvDcDeltaQ)];
      cm.uvDequant[2 * i + 1] = acQLookup[_clampQ(q + cm.uvAcDeltaQ)];
    }
  }

  void _setupTileInfo(BitReader rb) {
    final cm = _cm;
    final sb64Cols = cm.alignedMiCols >> 3;
    var minLog2 = 0;
    while ((64 << minLog2) < sb64Cols) {
      ++minLog2;
    }
    var maxLog2 = 1;
    while ((sb64Cols >> maxLog2) >= 4) {
      ++maxLog2;
    }
    maxLog2--;
    var maxOnes = maxLog2 - minLog2;
    cm.log2TileCols = minLog2;
    while (maxOnes-- > 0 && rb.readBit() != 0) {
      cm.log2TileCols++;
    }
    if (cm.log2TileCols > 6) vp9Error('Invalid number of tile columns');
    cm.log2TileRows = rb.readBit();
    if (cm.log2TileRows != 0) cm.log2TileRows += rb.readBit();
  }

  /// vp9_setup_past_independence.
  void _setupPastIndependence() {
    final cm = _cm;
    cm.seg.clearAll();
    cm.seg.absDelta = segmentDeltaData;
    final n = cm.miRows * cm.miCols;
    if (cm.lastFrameSegMap.length >= n) cm.lastFrameSegMap.fillRange(0, n, 0);
    if (cm.currentFrameSegMap.length >= n) {
      cm.currentFrameSegMap.fillRange(0, n, 0);
    }
    final lf = cm.lf;
    lf.modeRefDeltaEnabled = true;
    lf.modeRefDeltaUpdate = true;
    lf.refDeltas[intraFrame] = 1;
    lf.refDeltas[lastFrame] = 0;
    lf.refDeltas[goldenFrame] = -1;
    lf.refDeltas[altrefFrame] = -1;
    lf.modeDeltas[0] = 0;
    lf.modeDeltas[1] = 0;
    lf.lastSharpnessLevel = -1;
    cm.fc.setAll(0, defaultFrameContext);
    cm.fcInitialized = true;
    if (cm.frameType == keyFrame ||
        cm.errorResilientMode ||
        cm.resetFrameContext == 3) {
      for (var i = 0; i < frameContexts; ++i) {
        cm.frameContextsData[i].setAll(0, cm.fc);
        cm.frameContextInitialized[i] = true;
      }
    } else if (cm.resetFrameContext == 2) {
      cm.frameContextsData[cm.frameContextIdx].setAll(0, cm.fc);
      cm.frameContextInitialized[cm.frameContextIdx] = true;
    }
    cm.refFrameSignBias.fillRange(0, 4, 0);
    cm.frameContextIdx = 0;
  }

  /// read_uncompressed_header: returns first_partition_size (0 for
  /// show_existing_frame).
  int _readUncompressedHeader(BitReader rb) {
    final cm = _cm;
    cm.lastFrameType = cm.frameType;
    cm.lastIntraOnly = cm.intraOnly;
    if (rb.readLiteral(2) != 2) vp9Error('Invalid frame marker');
    var profile = rb.readBit() | (rb.readBit() << 1);
    if (profile > 2) profile += rb.readBit();
    cm.profile = profile;
    if (cm.profile >= 2) vp9Error('Unsupported bitstream profile');

    cm.showExistingFrame = rb.readBit() != 0;
    if (cm.showExistingFrame) {
      final frameToShow = cm.refFrameMap[rb.readLiteral(3)];
      if (frameToShow < 0 || cm.frameBufs[frameToShow].refCount < 1) {
        vp9Error('Buffer $frameToShow does not contain a decoded frame');
      }
      // ref_cnt_fb
      _decreaseRefCount(cm.newFbIdx);
      cm.newFbIdx = frameToShow;
      cm.frameBufs[frameToShow].refCount++;
      _refreshFrameFlags = 0;
      cm.lf.filterLevel = 0;
      cm.showFrame = true;
      return 0;
    }

    cm.frameType = rb.readBit();
    cm.showFrame = rb.readBit() != 0;
    cm.errorResilientMode = rb.readBit() != 0;

    if (cm.frameType == keyFrame) {
      if (!_readSyncCode(rb)) vp9Error('Invalid frame sync code');
      _readBitdepthColorspaceSampling(rb);
      _refreshFrameFlags = (1 << refFrames) - 1;
      cm.frameRefIdx.fillRange(0, 3, -1);
      _setupFrameSize(rb);
      if (_needResync) {
        cm.refFrameMap.fillRange(0, refFrames, -1);
        // flush_all_fb_on_key
        if (cm.currentVideoFrame > 0) {
          for (var i = 0; i < frameBuffers; ++i) {
            if (i != cm.newFbIdx) cm.frameBufs[i].refCount = 0;
          }
        }
        _needResync = false;
      }
    } else {
      cm.intraOnly = cm.showFrame ? false : rb.readBit() != 0;
      cm.resetFrameContext = cm.errorResilientMode ? 0 : rb.readLiteral(2);
      if (cm.intraOnly) {
        if (!_readSyncCode(rb)) vp9Error('Invalid frame sync code');
        if (cm.profile > 0) {
          _readBitdepthColorspaceSampling(rb);
        } else {
          cm.colorSpace = 1; // VPX_CS_BT_601
          cm.colorRange = 0;
          cm.subsamplingX = cm.subsamplingY = 1;
          cm.bitDepth = 8;
        }
        _refreshFrameFlags = rb.readLiteral(refFrames);
        _setupFrameSize(rb);
        if (_needResync) {
          cm.refFrameMap.fillRange(0, refFrames, -1);
          _needResync = false;
        }
      } else if (!_needResync) {
        _refreshFrameFlags = rb.readLiteral(refFrames);
        for (var i = 0; i < refsPerFrame; ++i) {
          final ref = rb.readLiteral(3);
          cm.frameRefIdx[i] = cm.refFrameMap[ref];
          cm.refFrameSignBias[lastFrame + i] = rb.readBit();
        }
        _setupFrameSizeWithRefs(rb);
        cm.allowHighPrecisionMv = rb.readBit() != 0;
        cm.interpFilter = rb.readBit() != 0
            ? switchable
            : const [
                eightTapSmooth,
                eightTap,
                eightTapSharp,
                bilinearFilter
              ][rb.readLiteral(2)];
        for (var i = 0; i < refsPerFrame; ++i) {
          final b = cm.frameBufs[cm.frameRefIdx[i]];
          cm.frameRefSf[i]
              .setup(b.yCropWidth, b.yCropHeight, cm.width, cm.height);
        }
      }
    }

    if (_needResync) {
      vp9Error('Keyframe / intra-only frame required to reset decoder state');
    }

    if (!cm.errorResilientMode) {
      cm.refreshFrameContext = rb.readBit() != 0;
      cm.frameParallelDecodingMode = rb.readBit() != 0;
      if (!cm.frameParallelDecodingMode) cm.counts.clear();
    } else {
      cm.refreshFrameContext = false;
      cm.frameParallelDecodingMode = true;
    }
    cm.frameContextIdx = rb.readLiteral(2);

    // Generate next_ref_frame_map.
    var refIndex = 0;
    for (var mask = _refreshFrameFlags; mask != 0; mask >>= 1) {
      if ((mask & 1) != 0) {
        cm.nextRefFrameMap[refIndex] = cm.newFbIdx;
        ++cm.frameBufs[cm.newFbIdx].refCount;
      } else {
        cm.nextRefFrameMap[refIndex] = cm.refFrameMap[refIndex];
      }
      if (cm.refFrameMap[refIndex] >= 0) {
        ++cm.frameBufs[cm.refFrameMap[refIndex]].refCount;
      }
      ++refIndex;
    }
    for (; refIndex < refFrames; ++refIndex) {
      cm.nextRefFrameMap[refIndex] = cm.refFrameMap[refIndex];
      if (cm.refFrameMap[refIndex] >= 0) {
        ++cm.frameBufs[cm.refFrameMap[refIndex]].refCount;
      }
    }
    _holdRefBuf = true;

    if (cm.frameIsIntraOnly || cm.errorResilientMode) _setupPastIndependence();

    _setupLoopfilter(rb);
    _setupQuantization(rb);
    _setupSegmentation(rb);
    _setupSegmentationDequant();
    _setupTileInfo(rb);
    final sz = rb.readLiteral(16);
    if (rb.error) vp9Error('Truncated packet');
    if (sz == 0) vp9Error('Invalid header size');
    return sz;
  }

  /// read_compressed_header: returns true on error.
  bool _readCompressedHeader(Uint8List data, int start, int size) {
    final cm = _cm;
    final fc = cm.fc;
    final r = BoolReader(data, start, start + size);
    if (!r.markerOk) vp9Error('Failed to allocate bool decoder 0');

    if (cm.lossless) {
      cm.txMode = only4x4;
    } else {
      cm.txMode = r.readLiteral(2);
      if (cm.txMode == allow32x32) cm.txMode += r.readBit();
    }
    if (cm.txMode == txModeSelect) {
      for (var i = 0; i < 2; ++i) {
        diffUpdateProb(r, fc, fcTxP8x8 + i);
      }
      for (var i = 0; i < 2; ++i) {
        for (var j = 0; j < 2; ++j) {
          diffUpdateProb(r, fc, fcTxP16x16 + i * 2 + j);
        }
      }
      for (var i = 0; i < 2; ++i) {
        for (var j = 0; j < 3; ++j) {
          diffUpdateProb(r, fc, fcTxP32x32 + i * 3 + j);
        }
      }
    }
    // read_coef_probs
    final maxTx = txModeToBiggestTxSize[cm.txMode];
    for (var tx = 0; tx <= maxTx; ++tx) {
      if (r.readBit() != 0) {
        for (var i = 0; i < 2; ++i) {
          for (var j = 0; j < 2; ++j) {
            for (var k = 0; k < 6; ++k) {
              for (var l = 0; l < (k == 0 ? 3 : 6); ++l) {
                for (var m = 0; m < 3; ++m) {
                  diffUpdateProb(
                      r,
                      fc,
                      fcCoefProbs +
                          ((((tx * 2 + i) * 2 + j) * 6 + k) * 6 + l) * 3 +
                          m);
                }
              }
            }
          }
        }
      }
    }
    for (var k = 0; k < 3; ++k) {
      diffUpdateProb(r, fc, fcSkipProbs + k);
    }

    if (!cm.frameIsIntraOnly) {
      for (var i = 0; i < 7; ++i) {
        for (var j = 0; j < 3; ++j) {
          diffUpdateProb(r, fc, fcInterModeProbs + i * 3 + j);
        }
      }
      if (cm.interpFilter == switchable) {
        for (var j = 0; j < 4; ++j) {
          for (var i = 0; i < 2; ++i) {
            diffUpdateProb(r, fc, fcSwitchableInterpProb + j * 2 + i);
          }
        }
      }
      for (var i = 0; i < 4; i++) {
        diffUpdateProb(r, fc, fcIntraInterProb + i);
      }
      // read_frame_reference_mode
      var compoundAllowed = false;
      for (var i = 1; i < refsPerFrame; ++i) {
        if (cm.refFrameSignBias[i + 1] != cm.refFrameSignBias[1]) {
          compoundAllowed = true;
        }
      }
      if (compoundAllowed) {
        cm.referenceMode = r.readBit() != 0
            ? (r.readBit() != 0 ? referenceModeSelect : compoundReference)
            : singleReference;
      } else {
        cm.referenceMode = singleReference;
      }
      if (cm.referenceMode != singleReference) _setupCompoundReferenceMode();
      // read_frame_reference_mode_probs
      if (cm.referenceMode == referenceModeSelect) {
        for (var i = 0; i < 5; ++i) {
          diffUpdateProb(r, fc, fcCompInterProb + i);
        }
      }
      if (cm.referenceMode != compoundReference) {
        for (var i = 0; i < 5; ++i) {
          diffUpdateProb(r, fc, fcSingleRefProb + i * 2);
          diffUpdateProb(r, fc, fcSingleRefProb + i * 2 + 1);
        }
      }
      if (cm.referenceMode != singleReference) {
        for (var i = 0; i < 5; ++i) {
          diffUpdateProb(r, fc, fcCompRefProb + i);
        }
      }
      for (var j = 0; j < 4; j++) {
        for (var i = 0; i < 9; ++i) {
          diffUpdateProb(r, fc, fcYModeProb + j * 9 + i);
        }
      }
      for (var j = 0; j < 16; ++j) {
        for (var i = 0; i < 3; ++i) {
          diffUpdateProb(r, fc, fcPartitionProb + j * 3 + i);
        }
      }
      _readMvProbs(r, fc, cm.allowHighPrecisionMv);
    }
    return r.hasError;
  }

  static void _updateMvProbs(BoolReader r, Uint8List p, int off, int n) {
    for (var i = 0; i < n; ++i) {
      if (r.read(252) != 0) p[off + i] = (r.readLiteral(7) << 1) | 1;
    }
  }

  static void _readMvProbs(BoolReader r, Uint8List fc, bool allowHp) {
    _updateMvProbs(r, fc, fcMvJoints, 3);
    for (var i = 0; i < 2; ++i) {
      final b = fcMvComps + i * mvCompSize;
      _updateMvProbs(r, fc, b + mvcSign, 1);
      _updateMvProbs(r, fc, b + mvcClasses, 10);
      _updateMvProbs(r, fc, b + mvcClass0, 1);
      _updateMvProbs(r, fc, b + mvcBits, 10);
    }
    for (var i = 0; i < 2; ++i) {
      final b = fcMvComps + i * mvCompSize;
      for (var j = 0; j < 2; ++j) {
        _updateMvProbs(r, fc, b + mvcClass0Fp + j * 3, 3);
      }
      _updateMvProbs(r, fc, b + mvcFp, 3);
    }
    if (allowHp) {
      for (var i = 0; i < 2; ++i) {
        final b = fcMvComps + i * mvCompSize;
        _updateMvProbs(r, fc, b + mvcClass0Hp, 1);
        _updateMvProbs(r, fc, b + mvcHp, 1);
      }
    }
  }

  void _setupCompoundReferenceMode() {
    final cm = _cm;
    final s = cm.refFrameSignBias;
    if (s[lastFrame] == s[goldenFrame]) {
      cm.compFixedRef = altrefFrame;
      cm.compVarRef[0] = lastFrame;
      cm.compVarRef[1] = goldenFrame;
    } else if (s[lastFrame] == s[altrefFrame]) {
      cm.compFixedRef = goldenFrame;
      cm.compVarRef[0] = lastFrame;
      cm.compVarRef[1] = altrefFrame;
    } else {
      cm.compFixedRef = lastFrame;
      cm.compVarRef[0] = goldenFrame;
      cm.compVarRef[1] = altrefFrame;
    }
  }

  /// vp9_decode_frame: returns the end of the frame's data.
  int _decodeFrame(Uint8List data, int start, int end) {
    final cm = _cm;
    final rb = BitReader(data, start, end);
    final firstPartitionSize = _readUncompressedHeader(rb);
    if (rb.error) vp9Error('Truncated packet');
    if (firstPartitionSize == 0) {
      return start + (cm.profile <= 2 ? 1 : 2);
    }
    final hdrEnd = start + rb.bytesRead;
    if (firstPartitionSize > end - hdrEnd) {
      vp9Error('Truncated packet or corrupt header length');
    }
    cm.usePrevFrameMvs = !cm.errorResilientMode &&
        cm.width == cm.lastWidth &&
        cm.height == cm.lastHeight &&
        !cm.lastIntraOnly &&
        cm.lastShowFrame &&
        cm.lastFrameType != keyFrame &&
        cm.prevFrame?.mvs != null;

    cm.fc.setAll(0, cm.frameContextsData[cm.frameContextIdx]);
    if (!cm.frameContextInitialized[cm.frameContextIdx]) {
      vp9Error('Uninitialized entropy context.');
    }
    if (_readCompressedHeader(data, hdrEnd, firstPartitionSize)) {
      vp9Error('Decode failed. Frame data header is corrupted.');
    }
    if (cm.lf.filterLevel != 0) loopFilterFrameInit(cm, cm.lf.filterLevel);

    final dataEnd = _decodeTiles(data, hdrEnd + firstPartitionSize, end);

    if (!cm.errorResilientMode && !cm.frameParallelDecodingMode) {
      final pre = cm.frameContextsData[cm.frameContextIdx];
      adaptCoefProbs(cm.fc, pre, cm.counts, cm.frameIsIntraOnly,
          cm.lastFrameType == keyFrame);
      if (!cm.frameIsIntraOnly) {
        adaptModeProbs(cm.fc, pre, cm.counts, cm.interpFilter, cm.txMode);
        adaptMvProbs(cm.fc, pre, cm.counts, cm.allowHighPrecisionMv);
      }
    }
    if (cm.refreshFrameContext) {
      cm.frameContextsData[cm.frameContextIdx].setAll(0, cm.fc);
    }
    return dataEnd;
  }

  // -------------------------------------------------------------------------
  // vp9_decodeframe.c: tiles and blocks.

  static int _tileOffset(int idx, int mis, int log2) {
    final sbCols = ((mis + 7) & ~7) >> 3;
    final offset = ((idx * sbCols) >> log2) << 3;
    return offset < mis ? offset : mis;
  }

  int _decodeTiles(Uint8List data, int start, int end) {
    final cm = _cm;
    final tileCols = 1 << cm.log2TileCols;
    final tileRows = 1 << cm.log2TileRows;
    final alignedCols = cm.alignedMiCols;

    cm.aboveContext.fillRange(0, 3 * 2 * alignedCols, 0);
    cm.aboveSegContext.fillRange(0, alignedCols, 0);

    // vp9_reset_lfm
    if (cm.lf.filterLevel != 0) {
      cm.lfmStride = alignedCols >> 3;
      final n = ((cm.miRows + 7) >> 3) * cm.lfmStride;
      if (cm.lfm.length < n) {
        cm.lfm = List.generate(n, (_) => LoopFilterMask());
      }
      for (var i = 0; i < n; i++) {
        cm.lfm[i].clear();
      }
    }

    // get_tile_buffers + per-tile setup.
    _tiles.clear();
    var p = start;
    for (var r = 0; r < tileRows; ++r) {
      for (var c = 0; c < tileCols; ++c) {
        final isLast = r == tileRows - 1 && c == tileCols - 1;
        int size;
        if (!isLast) {
          if (end - p < 4) {
            vp9Error('Truncated packet or corrupt tile length');
          }
          size = (data[p] << 24) |
              (data[p + 1] << 16) |
              (data[p + 2] << 8) |
              data[p + 3];
          p += 4;
          if (size > end - p) vp9Error('Truncated packet or corrupt tile size');
        } else {
          size = end - p;
        }
        if (size == 0) vp9Error('Truncated packet or corrupt tile length');
        final reader = BoolReader(data, p, p + size);
        if (!reader.markerOk) vp9Error('Failed to allocate bool decoder 1');
        final t = TileState(reader);
        t.counts = cm.frameParallelDecodingMode ? null : cm.counts;
        t.tile.miRowStart = _tileOffset(r, cm.miRows, cm.log2TileRows);
        t.tile.miRowEnd = _tileOffset(r + 1, cm.miRows, cm.log2TileRows);
        t.tile.miColStart = _tileOffset(c, cm.miCols, cm.log2TileCols);
        t.tile.miColEnd = _tileOffset(c + 1, cm.miCols, cm.log2TileCols);
        _tiles.add(t);
        p += size;
      }
    }

    for (var tileRow = 0; tileRow < tileRows; ++tileRow) {
      final rowStart = _tileOffset(tileRow, cm.miRows, cm.log2TileRows);
      final rowEnd = _tileOffset(tileRow + 1, cm.miRows, cm.log2TileRows);
      for (var miRow = rowStart; miRow < rowEnd; miRow += miBlockSize) {
        for (var tileCol = 0; tileCol < tileCols; ++tileCol) {
          final t = _tiles[tileRow * tileCols + tileCol];
          t.leftContext.fillRange(0, t.leftContext.length, 0);
          t.leftSegContext.fillRange(0, 8, 0);
          for (var miCol = t.tile.miColStart;
              miCol < t.tile.miColEnd;
              miCol += miBlockSize) {
            _decodePartition(t, miRow, miCol, block64x64, 4);
          }
          if (t.reader.hasError) vp9Error('Failed to decode tile data');
        }
      }
    }

    if (cm.lf.filterLevel != 0) loopFilterFrame(cm, cm.curFrame);

    return _tiles.last.reader.findEnd();
  }

  void _decodePartition(
      TileState xd, int miRow, int miCol, int bsize, int n4x4L2) {
    final cm = _cm;
    final n8x8L2 = n4x4L2 - 1;
    final num8x8Wh = 1 << n8x8L2;
    final hbs = num8x8Wh >> 1;
    final hasRows = (miRow + hbs) < cm.miRows;
    final hasCols = (miCol + hbs) < cm.miCols;
    if (miRow >= cm.miRows || miCol >= cm.miCols) return;

    // read_partition
    final above = (cm.aboveSegContext[miCol] >> n8x8L2) & 1;
    final left = (xd.leftSegContext[miRow & 7] >> n8x8L2) & 1;
    final ctx = left * 2 + above + n8x8L2 * 4;
    final Uint8List probs;
    final int po;
    if (cm.frameIsIntraOnly) {
      probs = kfPartitionProbs;
      po = ctx * 3;
    } else {
      probs = cm.fc;
      po = fcPartitionProb + ctx * 3;
    }
    final r = xd.reader;
    int partition;
    if (hasRows && hasCols) {
      partition = r.readTree(partitionTree, probs, po);
    } else if (!hasRows && hasCols) {
      partition = r.read(probs[po + 1]) != 0 ? partitionSplit : partitionHorz;
    } else if (hasRows && !hasCols) {
      partition = r.read(probs[po + 2]) != 0 ? partitionSplit : partitionVert;
    } else {
      partition = partitionSplit;
    }
    xd.counts?.partition[ctx * 4 + partition]++;

    final subsize = subsizeLookup[partition * blockSizes + bsize];
    if (hbs == 0) {
      xd.bmodeBlocksWl = (partition & partitionVert) != 0 ? 0 : 1;
      xd.bmodeBlocksHl = (partition & partitionHorz) != 0 ? 0 : 1;
      _decodeBlock(xd, miRow, miCol, subsize, 1, 1);
    } else {
      switch (partition) {
        case partitionNone:
          _decodeBlock(xd, miRow, miCol, subsize, n4x4L2, n4x4L2);
        case partitionHorz:
          _decodeBlock(xd, miRow, miCol, subsize, n4x4L2, n8x8L2);
          if (hasRows) {
            _decodeBlock(xd, miRow + hbs, miCol, subsize, n4x4L2, n8x8L2);
          }
        case partitionVert:
          _decodeBlock(xd, miRow, miCol, subsize, n8x8L2, n4x4L2);
          if (hasCols) {
            _decodeBlock(xd, miRow, miCol + hbs, subsize, n8x8L2, n4x4L2);
          }
        default:
          _decodePartition(xd, miRow, miCol, subsize, n8x8L2);
          _decodePartition(xd, miRow, miCol + hbs, subsize, n8x8L2);
          _decodePartition(xd, miRow + hbs, miCol, subsize, n8x8L2);
          _decodePartition(xd, miRow + hbs, miCol + hbs, subsize, n8x8L2);
      }
    }

    if (bsize >= block8x8 &&
        (bsize == block8x8 || partition != partitionSplit)) {
      final a = partitionContextLookup[subsize * 2];
      final l = partitionContextLookup[subsize * 2 + 1];
      cm.aboveSegContext.fillRange(miCol, miCol + num8x8Wh, a);
      final lo = miRow & 7;
      xd.leftSegContext.fillRange(lo, lo + num8x8Wh, l);
    }
  }

  void _decodeBlock(
      TileState xd, int miRow, int miCol, int bsize, int bwl, int bhl) {
    final cm = _cm;
    final less8x8 = bsize < block8x8;
    final bw = 1 << (bwl - 1);
    final bh = 1 << (bhl - 1);
    final xMis = bw < cm.miCols - miCol ? bw : cm.miCols - miCol;
    final yMis = bh < cm.miRows - miRow ? bh : cm.miRows - miRow;
    final ssX = cm.subsamplingX, ssY = cm.subsamplingY;
    final cur = cm.curFrame;

    // set_offsets
    final offset = miRow * cm.miCols + miCol;
    xd.miOffset = offset;
    final mi = cm.mi[offset];
    mi.sbType = bsize;
    final grid = cm.miGrid;
    for (var y = 0; y < yMis; ++y) {
      final o = offset + y * cm.miCols;
      for (var x = 0; x < xMis; ++x) {
        grid[o + x] = mi;
      }
    }
    final alignedCols = cm.alignedMiCols;
    for (var i = 0; i < 3; i++) {
      final px = i == 0 ? 0 : ssX, py = i == 0 ? 0 : ssY;
      xd.n4W[i] = (bw << 1) >> px;
      xd.n4H[i] = (bh << 1) >> py;
      xd.n4Wl[i] = bwl - px;
      xd.n4Hl[i] = bhl - py;
      xd.aboveCtxOff[i] = i * 2 * alignedCols + ((miCol * 2) >> px);
      xd.leftCtxOff[i] = i * 16 + (((miRow * 2) & 15) >> py);
      final stride = cur.stride(i);
      xd.dstOff[i] = cur.planeOffset[i] +
          ((miSize * miRow) >> py) * stride +
          ((miSize * miCol) >> px);
    }
    xd.mbToTopEdge = -((miRow * miSize) * 8);
    xd.mbToBottomEdge = ((cm.miRows - bh - miRow) * miSize) * 8;
    xd.mbToLeftEdge = -((miCol * miSize) * 8);
    xd.mbToRightEdge = ((cm.miCols - bw - miCol) * miSize) * 8;
    xd.aboveMi = miRow != 0 ? grid[offset - cm.miCols] : null;
    xd.leftMi = miCol > xd.tile.miColStart ? grid[offset - 1] : null;

    if (bsize >= block8x8 && (ssX != 0 || ssY != 0)) {
      if (ssSizeLookup[bsize * 4 + ssX * 2 + ssY] == blockInvalid) {
        vp9Error('Invalid block size.');
      }
    }

    readModeInfo(cm, xd, mi, miRow, miCol, xMis, yMis);

    if (mi.skip != 0) {
      // dec_reset_skip_context
      for (var i = 0; i < 3; i++) {
        final a = xd.aboveCtxOff[i];
        cm.aboveContext.fillRange(a, a + xd.n4W[i], 0);
        final l = xd.leftCtxOff[i];
        xd.leftContext.fillRange(l, l + xd.n4H[i], 0);
      }
    }

    if (!mi.isInter) {
      for (var plane = 0; plane < 3; ++plane) {
        final px = plane == 0 ? 0 : ssX, py = plane == 0 ? 0 : ssY;
        final txSize = plane != 0
            ? uvTxsizeLookup[mi.sbType * 16 + mi.txSize * 4 + px * 2 + py]
            : mi.txSize;
        final step = 1 << txSize;
        final maxW = xd.n4W[plane] +
            (xd.mbToRightEdge >= 0 ? 0 : xd.mbToRightEdge >> (5 + px));
        final maxH = xd.n4H[plane] +
            (xd.mbToBottomEdge >= 0 ? 0 : xd.mbToBottomEdge >> (5 + py));
        xd.maxBlocksWide = xd.mbToRightEdge >= 0 ? 0 : maxW;
        xd.maxBlocksHigh = xd.mbToBottomEdge >= 0 ? 0 : maxH;
        final buf = cur.planes[plane];
        final stride = cur.stride(plane);
        for (var row = 0; row < maxH; row += step) {
          for (var col = 0; col < maxW; col += step) {
            // predict_and_reconstruct_intra_block
            final dst = xd.dstOff[plane] + 4 * row * stride + 4 * col;
            var mode = plane == 0 ? mi.mode : mi.uvMode;
            if (mi.sbType < block8x8 && plane == 0) {
              mode = mi.bmiMode[(row << 1) + col];
            }
            predictIntraBlock(xd, cur, plane, xd.n4Wl[plane], txSize, mode, buf,
                dst, stride, col, row);
            if (mi.skip == 0) {
              final txType = (plane != 0 || cm.lossless)
                  ? 0
                  : intraModeToTxTypeLookup[mode];
              final eob =
                  _decodeBlockTokens(xd, mi, plane, txSize, txType, col, row);
              if (eob > 0) {
                _inverseTransform(
                    xd, txType, txSize, buf, dst, stride, eob, true);
              }
            }
          }
        }
      }
    } else {
      decBuildInterPredictorsSb(cm, xd, mi, miRow, miCol);
      if (mi.skip == 0) {
        var eobtotal = 0;
        for (var plane = 0; plane < 3; ++plane) {
          final px = plane == 0 ? 0 : ssX, py = plane == 0 ? 0 : ssY;
          final txSize = plane != 0
              ? uvTxsizeLookup[mi.sbType * 16 + mi.txSize * 4 + px * 2 + py]
              : mi.txSize;
          final step = 1 << txSize;
          final maxW = xd.n4W[plane] +
              (xd.mbToRightEdge >= 0 ? 0 : xd.mbToRightEdge >> (5 + px));
          final maxH = xd.n4H[plane] +
              (xd.mbToBottomEdge >= 0 ? 0 : xd.mbToBottomEdge >> (5 + py));
          xd.maxBlocksWide = xd.mbToRightEdge >= 0 ? 0 : maxW;
          xd.maxBlocksHigh = xd.mbToBottomEdge >= 0 ? 0 : maxH;
          final buf = cur.planes[plane];
          final stride = cur.stride(plane);
          for (var row = 0; row < maxH; row += step) {
            for (var col = 0; col < maxW; col += step) {
              final eob =
                  _decodeBlockTokens(xd, mi, plane, txSize, 0, col, row);
              if (eob > 0) {
                final dst = xd.dstOff[plane] + 4 * row * stride + 4 * col;
                _inverseTransform(xd, 0, txSize, buf, dst, stride, eob, false);
              }
              eobtotal += eob;
            }
          }
        }
        if (!less8x8 && eobtotal == 0) mi.skip = 1;
      }
    }

    if (cm.lf.filterLevel != 0) buildMask(cm, mi, miRow, miCol, bw, bh);
  }

  /// vp9_decode_block_tokens.
  int _decodeBlockTokens(TileState xd, ModeInfo mi, int plane, int txSize,
      int txType, int x, int y) {
    final cm = _cm;
    final dq = plane == 0 ? cm.yDequant : cm.uvDequant;
    final seg = mi.segmentId;
    final above = cm.aboveContext;
    final left = xd.leftContext;
    final a = xd.aboveCtxOff[plane] + x;
    final l = xd.leftCtxOff[plane] + y;
    final n = 1 << txSize;
    var ctxA = 0, ctxL = 0;
    for (var i = 0; i < n; i++) {
      ctxA |= above[a + i];
      ctxL |= left[l + i];
    }
    final ctx = (ctxA != 0 ? 1 : 0) + (ctxL != 0 ? 1 : 0);
    final eob = decodeCoefs(
        xd.reader,
        cm.fc,
        xd.counts,
        plane > 0 ? 1 : 0,
        mi.isInter ? 1 : 0,
        xd.dqcoeff,
        txSize,
        dq[2 * seg],
        dq[2 * seg + 1],
        ctx,
        _scans[txSize][txType],
        _neighbors[txSize][txType]);
    final nz = eob > 0 ? 1 : 0;
    var validA = n, validL = n;
    if (txSize != 0) {
      if (xd.maxBlocksWide != 0 && n + x > xd.maxBlocksWide) {
        validA = xd.maxBlocksWide - x;
      }
      if (xd.maxBlocksHigh != 0 && n + y > xd.maxBlocksHigh) {
        validL = xd.maxBlocksHigh - y;
      }
    }
    for (var i = 0; i < n; i++) {
      above[a + i] = i < validA ? nz : 0;
      left[l + i] = i < validL ? nz : 0;
    }
    return eob;
  }

  /// inverse_transform_block_{inter,intra}.
  void _inverseTransform(TileState xd, int txType, int txSize, Uint8List dst,
      int dstOff, int stride, int eob, bool intra) {
    final dq = xd.dqcoeff;
    if (_cm.lossless) {
      vp9Iwht4x4Add(dq, 0, dst, dstOff, stride, eob);
    } else {
      switch (txSize) {
        case 0:
          if (intra) {
            vp9Iht4x4Add(dq, 0, dst, dstOff, stride, eob, txType);
          } else {
            vp9Idct4x4Add(dq, 0, dst, dstOff, stride, eob);
          }
        case 1:
          if (intra) {
            vp9Iht8x8Add(dq, 0, dst, dstOff, stride, eob, txType);
          } else {
            vp9Idct8x8Add(dq, 0, dst, dstOff, stride, eob);
          }
        case 2:
          if (intra) {
            vp9Iht16x16Add(dq, 0, dst, dstOff, stride, eob, txType);
          } else {
            vp9Idct16x16Add(dq, 0, dst, dstOff, stride, eob);
          }
        default:
          vp9Idct32x32Add(dq, 0, dst, dstOff, stride, eob);
      }
    }
    if (eob == 1) {
      dq[0] = 0;
    } else if (txType == 0 && txSize <= 2 && eob <= 10) {
      dq.fillRange(0, 4 * (4 << txSize), 0);
    } else if (txSize == 3 && eob <= 34) {
      dq.fillRange(0, 256, 0);
    } else {
      dq.fillRange(0, 16 << (txSize << 1), 0);
    }
  }

  // -------------------------------------------------------------------------
  // Debug accessors (mirror tool/vpx_ref/vpx_ref_shim_vp9.c).

  /// Header/state of the last decoded frame, laid out like
  /// `ref_vp9_frame_info`.
  List<int> debugFrameInfo() {
    final cm = _cm;
    return [
      cm.frameType, cm.showFrame ? 1 : 0, cm.intraOnly ? 1 : 0, //
      cm.width, cm.height, cm.baseQindex, cm.yDcDeltaQ, cm.uvDcDeltaQ,
      cm.uvAcDeltaQ, cm.lf.filterLevel, cm.lf.sharpnessLevel, cm.txMode,
      cm.interpFilter, cm.referenceMode, cm.allowHighPrecisionMv ? 1 : 0,
      cm.refreshFrameContext ? 1 : 0, cm.frameParallelDecodingMode ? 1 : 0,
      cm.frameContextIdx, cm.log2TileCols, cm.log2TileRows,
      cm.seg.enabled ? 1 : 0, cm.seg.updateMap ? 1 : 0,
      cm.seg.temporalUpdate ? 1 : 0, cm.errorResilientMode ? 1 : 0,
      cm.showExistingFrame ? 1 : 0, cm.miRows, cm.miCols, cm.subsamplingX,
      cm.subsamplingY, cm.lf.modeRefDeltaEnabled ? 1 : 0, ...cm.lf.refDeltas,
      ...cm.lf.modeDeltas, cm.profile, cm.bitDepth,
      cm.usePrevFrameMvs ? 1 : 0, cm.resetFrameContext,
      cm.refFrameSignBias[1], cm.refFrameSignBias[2], cm.refFrameSignBias[3],
      ...cm.refFrameMap, cm.newFbIdx, cm.currentVideoFrame,
    ];
  }

  /// cm->fc (which < 0) or frame_contexts[which] as FRAME_CONTEXT bytes.
  Uint8List debugFrameContext(int which) =>
      Uint8List.fromList(which < 0 ? _cm.fc : _cm.frameContextsData[which]);

  /// Mode info grid like `ref_vp9_mode_info` (16 ints per mi).
  Int32List debugModeInfo() {
    final cm = _cm;
    final out = Int32List(cm.miRows * cm.miCols * 16);
    var n = 0;
    for (var i = 0; i < cm.miRows * cm.miCols; i++) {
      final mi = cm.miGrid[i];
      if (mi == null) {
        n += 16;
        continue;
      }
      out[n++] = mi.sbType;
      out[n++] = mi.mode;
      out[n++] = mi.uvMode;
      out[n++] = mi.txSize;
      out[n++] = mi.skip;
      out[n++] = mi.segmentId;
      out[n++] = mi.ref0;
      out[n++] = mi.ref1;
      out[n++] = mi.interpFilter;
      for (var k = 0; k < 4; k++) {
        out[n++] = mi.mv[k];
      }
      for (var k = 1; k < 4; k++) {
        out[n++] = mi.sbType < block8x8 ? mi.bmiMode[k] : -1;
      }
    }
    return out;
  }

  /// Sub-block MVs like `ref_vp9_bmi_mvs` (16 ints per mi).
  Int32List debugBmiMvs() {
    final cm = _cm;
    final out = Int32List(cm.miRows * cm.miCols * 16);
    for (var i = 0; i < cm.miRows * cm.miCols; i++) {
      final mi = cm.miGrid[i];
      if (mi != null) out.setRange(i * 16, i * 16 + 16, mi.bmiMv);
    }
    return out;
  }

  /// The most recently decoded frame (frame_to_show), cropped.
  Vp9Frame? debugLastFrame() {
    final f = _cm.frameToShow;
    return f == null ? null : Vp9Frame.fromBuffer(f);
  }
}
