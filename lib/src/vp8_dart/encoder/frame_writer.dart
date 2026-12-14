// Vendored from dart_vp8; upstream style kept.
// ignore_for_file: unused_local_variable, unnecessary_cast, no_leading_underscores_for_local_identifiers

// VP8 keyframe bitstream writer (minimal-features subset).
//
// Port of the keyframe path of `vp8/encoder/bitstream.c::vp8_pack_bitstream`.
// Produces a complete VP8 frame payload (the bytes between IVF/WebM frame
// boundaries) decodable by our own `Vp8Decoder` and, by extension, libvpx
// `vpxdec`.
//
// Subset implemented:
//   * Key frame only (frame_type = 0).
//   * Version 0, show_frame = 1, horiz/vert scale = 0.
//   * Color space = 0, clamping_type = 0.
//   * Segmentation disabled.
//   * Loop filter: type, level and sharpness as supplied by caller; no
//     mode/ref LF deltas.
//   * log2_num_token_partitions = 0 (single token partition).
//   * Flat base qindex; all five q-deltas = 0.
//   * refresh_entropy_probs = 1 (always reset to defaults next frame).
//   * No coef-probability updates: emits the 1056 "should-update" bits
//     all as zero, at the per-position update probabilities.
//   * mb_no_coeff_skip = 0 (skip flag and skip-prob are absent; every MB
//     transmits coefficients regardless).
//   * Per-MB: kfwrite_ymode (DC/V/H/TM/B_PRED) + write_uv_mode (DC/V/H/TM).
//     B_PRED is rejected by this writer for now (no per-block B-modes).
//   * Tokens packed into a single token partition using `packTokens`.

import 'dart:typed_data';

import '../constants/coef_probs.dart';
import '../constants/mode_mv_probs.dart'
    show
        kfYModeProb,
        kfUvModeProb,
        kfBmodeProb,
        defaultYModeProb,
        defaultUvModeProb,
        defaultMvContext,
        mvUpdateProbs,
        mvpCount;
import '../intra_pred.dart';
import '../mode_info.dart';
import '../mv.dart';
import '../ref_frame.dart';
import '../tree.dart';
import '../frame_header.dart' show maxMbSegments;
import 'bmode_context.dart'
    show
        aboveBmodeContext,
        kfBmodeProbsPerBlock,
        leftBmodeContext,
        ymodeToBmodeContext;
import 'bool_encoder.dart';
import 'encode_inter_mb.dart';
import 'encode_loop_filter.dart';
import 'encode_mb.dart';
import 'encode_mv.dart';
import 'fquant.dart';
import 'intra_mode_rate.dart' show kfYModeBitCost, uvModeBitCost, kfBPredRate;
import 'intra_mode_select.dart';
import 'pack_tokens.dart';
import 'tree_encode.dart';
import 'precoded_mbs.dart';
import 'tokenize.dart';

// Reused across frames; encodeKeyframe/encodeInterFrame are not reentrant.
final TokenBuffer _frameTokens = TokenBuffer();

/// Emit a "delta-Q" field: one bit "has-delta", then 4-bit magnitude +
/// sign bit when the delta is nonzero. Inverse of the decoder's
/// `_readDeltaQ` in `frame_header.dart`.
void _writeDeltaQ(BoolEncoder bc, int delta) {
  if (delta == 0) {
    bc.writeBool(0, 128);
  } else {
    bc.writeBool(1, 128);
    final mag = delta.abs();
    bc.writeLiteral(mag, 4);
    bc.writeBool(delta < 0 ? 1 : 0, 128);
  }
}

/// Per-frame segmentation override. When passed to [encodeKeyframe] or
/// [encodeInterFrame], the encoder emits an enabled-segmentation header
/// (updateMap=1, updateData=1) and uses a per-segment quantizer derived
/// from [qiDeltas]. [perMbSegmentIds] then picks which segment each MB
/// belongs to (values 0..3). Classic VC use case: lower qi on a face
/// region for sharper perceptual quality at the same bitrate.
class EncoderSegmentation {
  EncoderSegmentation({
    required this.qiDeltas,
    this.absDelta = false,
  }) {
    if (qiDeltas.length != maxMbSegments) {
      throw ArgumentError(
          'qiDeltas must have length $maxMbSegments (got ${qiDeltas.length})');
    }
    for (final d in qiDeltas) {
      if (d < -127 || d > 127) {
        throw ArgumentError('qiDelta $d outside [-127,127]');
      }
    }
  }

  /// Per-segment quantizer values. When [absDelta] is false (default)
  /// these are added to the base `qi`; when true they replace it.
  /// Length must equal [maxMbSegments] (=4).
  final List<int> qiDeltas;

  /// false (delta) | true (absolute). Matches the VP8 spec bit name.
  final bool absDelta;
}

/// Emit one segmentation `feature_data` entry: 1 "present" bit, then
/// `bits` magnitude bits + 1 sign bit when present. Mirrors the
/// decoder loop in `frame_header.dart`.
void _writeSegFeatureValue(BoolEncoder bc, int v, int bits) {
  if (v == 0) {
    bc.writeBool(0, 128);
  } else {
    bc.writeBool(1, 128);
    final mag = v.abs();
    bc.writeLiteral(mag, bits);
    bc.writeBool(v < 0 ? 1 : 0, 128);
  }
}

/// Emit the segmentation block of a VP8 frame header. Either a single
/// `segmentation_enabled=0` bit (when [seg] is null) or the full
/// enabled + updateMap + updateData payload otherwise.
void _writeSegmentationHeader(
    BoolEncoder bc, EncoderSegmentation? seg, int lfDeltaBits) {
  if (seg == null) {
    bc.writeBool(0, 128); // segmentation_enabled = 0
    return;
  }
  bc.writeBool(1, 128); // segmentation_enabled
  bc.writeBool(1, 128); // update_mb_segmentation_map
  bc.writeBool(1, 128); // update_segment_feature_data
  bc.writeBool(seg.absDelta ? 1 : 0, 128);
  // altQ: 7-bit magnitude + sign per segment.
  for (var s = 0; s < maxMbSegments; s++) {
    _writeSegFeatureValue(bc, seg.qiDeltas[s], 7);
  }
  // altLf: 6-bit magnitude + sign per segment. We don't expose LF
  // deltas yet, so write all zeros (each "present" bit is 0).
  for (var s = 0; s < maxMbSegments; s++) {
    _writeSegFeatureValue(bc, 0, lfDeltaBits);
  }
  // mb_segment_tree_probs: 3 entries. Write "no update" (decoder uses
  // default 255 for each) so segment IDs are cheap to encode without
  // needing frequency estimation.
  for (var i = 0; i < 3; i++) {
    bc.writeBool(0, 128);
  }
}

const List<int> _segDefaultTreeProbs = <int>[255, 255, 255];

/// Build per-segment quantizer tables. When [seg] is null, returns the
/// same base table four times (all segments share quantization).
/// Quantizer tables of an unsegmented frame at [qi] (as [encodeInterFrame]
/// uses them).
QuantizerTables quantizerTablesForQi(int qi) => _buildSegQTables(qi, null)[0];

List<QuantizerTables> _buildSegQTables(int baseQi, EncoderSegmentation? seg) {
  if (seg == null) {
    final qt = QuantizerTables.build(qi: baseQi);
    return List<QuantizerTables>.filled(maxMbSegments, qt, growable: false);
  }
  return List<QuantizerTables>.generate(maxMbSegments, (s) {
    final d = seg.qiDeltas[s];
    final eff = seg.absDelta ? d : baseQi + d;
    final clamped = eff < 0 ? 0 : (eff > 127 ? 127 : eff);
    return QuantizerTables.build(qi: clamped);
  }, growable: false);
}

void _validateSegInputs({
  required EncoderSegmentation? segmentation,
  required Uint8List? perMbSegmentIds,
  required int mbCount,
}) {
  if (segmentation == null) {
    if (perMbSegmentIds != null) {
      throw ArgumentError(
          'perMbSegmentIds requires a non-null segmentation spec');
    }
    return;
  }
  if (perMbSegmentIds == null) {
    throw ArgumentError(
        'segmentation requires perMbSegmentIds (length $mbCount)');
  }
  if (perMbSegmentIds.length != mbCount) {
    throw ArgumentError(
        'perMbSegmentIds.length=${perMbSegmentIds.length} but mbCount=$mbCount');
  }
  for (final s in perMbSegmentIds) {
    if (s < 0 || s >= maxMbSegments) {
      throw ArgumentError('segment id $s outside [0,$maxMbSegments)');
    }
  }
}

/// Per-MB mode description consumed by [encodeKeyframe].
class IntraMbSpec {
  IntraMbSpec({required this.yMode, required this.uvMode, this.bModes});
  final int yMode; // dcPred / vPred / hPred / tmPred / bPred
  final int uvMode; // dcPred / vPred / hPred / tmPred
  /// When [yMode] is [bPred], this holds the 16 per-4x4-block sub-modes
  /// in raster order (`bDcPred..bHuPred`). Ignored for the 16x16 modes.
  final List<int>? bModes;
}

/// Result of [encodeKeyframe]: the bytes plus the encoder's own
/// reconstruction (useful for tests that want to verify the decoder
/// produces the same pixels).
class EncodedKeyframe {
  EncodedKeyframe({
    required this.bytes,
    required this.reconY,
    required this.reconU,
    required this.reconV,
    required this.yStride,
    required this.uvStride,
    this.mbs,
  });
  final Uint8List bytes;
  final Uint8List reconY;
  final Uint8List reconU;
  final Uint8List reconV;
  final int yStride;
  final int uvStride;

  /// The per-MB (yMode, uvMode) actually used by the keyframe path — useful
  /// for tests that want to verify intra mode selection picked non-DC
  /// modes. Null for inter frames.
  final List<IntraMbSpec>? mbs;
}

/// Encode a single intra (key) frame. Source planes must be sized
/// `mbCols*16 * mbRows*16` (Y) and `mbCols*8 * mbRows*8` (UV) — i.e.
/// padded out to MB boundaries. `width`/`height` are written to the
/// keyframe extension as the cropped display size.
///
/// `mbs` is a list of length `mbCols * mbRows` in raster order; if `null`,
/// behavior depends on `pickIntraModes`: when true (default), each MB's
/// (yMode, uvMode) is chosen by SAD against the reconstruction-so-far;
/// when false, every MB falls back to DC_PRED/DC_PRED.
EncodedKeyframe encodeKeyframe({
  required int width,
  required int height,
  required int qi,
  required Uint8List srcY,
  required Uint8List srcU,
  required Uint8List srcV,
  required int srcYStride,
  required int srcUvStride,
  List<IntraMbSpec>? mbs,
  int filterLevel = 0,
  int sharpness = 0,
  int filterType = 1, // 1 = simple
  bool mbNoCoeffSkip = false,
  int probSkipFalse = 255,
  bool pickIntraModes = true,

  /// When true (and [pickIntraModes] is also true), the auto-picker also
  /// considers B_PRED (per-4x4 intra) alongside the four 16x16 modes.
  /// Defaults to false because B_PRED costs extra mode and token bits;
  /// only worth it on textured content where it actually wins on SAD.
  bool enableBpred = false,

  /// SAD margin the B_PRED total must beat the best 16x16 mode by
  /// before B_PRED is picked. Higher values favour the cheaper 16x16
  /// modes. Only consulted when [enableBpred] is true.
  int bPredSadBias = 256,

  /// log2 of the number of residual token partitions (0..3 → 1/2/4/8).
  /// Multiple partitions enable per-row-group packet-loss isolation and
  /// parallel decoding. Each partition gets rows {p, p+N, p+2N, ...}
  /// for partition p; entropy context is still global so the tokens for
  /// row r are computed identically regardless of N.
  int log2NumTokenPartitions = 0,

  /// Optional per-segment quantizer override. When non-null, the frame
  /// emits an enabled-segmentation header and uses per-segment qi for
  /// each MB. [perMbSegmentIds] is then required (length mbCount).
  EncoderSegmentation? segmentation,

  /// Per-MB segment id (0..3). Required when [segmentation] is non-null,
  /// must be null otherwise.
  Uint8List? perMbSegmentIds,

  /// P71: opt-in RD intra-mode picker inputs. When [rdSadPerBit16] > 0
  /// AND [kfYModeProbs]/[kfUvModeProbs] are non-null, the auto-picker
  /// replaces the hand-tuned fixed mode-bias arrays with per-mode
  /// Lagrangian bias `(rdSadPerBit16 * treeBitCost(probs, mode)) >> 8`.
  /// When left at defaults the picker uses the legacy bias arrays and
  /// output is byte-identical to pre-P71.
  int rdSadPerBit16 = 0,
  List<int>? kfYModeProbs,
  List<int>? kfUvModeProbs,
}) {
  if (mbNoCoeffSkip && (probSkipFalse < 1 || probSkipFalse > 255)) {
    throw ArgumentError(
        'probSkipFalse must be in [1,255] when mbNoCoeffSkip is true');
  }
  if (log2NumTokenPartitions < 0 || log2NumTokenPartitions > 3) {
    throw ArgumentError('log2NumTokenPartitions must be in [0,3]');
  }
  final mbCols = (width + 15) >> 4;
  final mbRows = (height + 15) >> 4;
  final mbCount = mbCols * mbRows;
  _validateSegInputs(
      segmentation: segmentation,
      perMbSegmentIds: perMbSegmentIds,
      mbCount: mbCount);
  if ((1 << log2NumTokenPartitions) > mbRows) {
    throw ArgumentError(
        'log2NumTokenPartitions=$log2NumTokenPartitions requires mbRows>=${1 << log2NumTokenPartitions} (got $mbRows)');
  }
  final bool autoPickModes = mbs == null && pickIntraModes;

  // P71: pre-compute per-mode RD bias arrays once per frame.
  List<int>? rdYBias;
  List<int>? rdUvBias;
  if (autoPickModes &&
      rdSadPerBit16 > 0 &&
      kfYModeProbs != null &&
      kfUvModeProbs != null) {
    rdYBias = List<int>.generate(
      4,
      (m) => (rdSadPerBit16 * kfYModeBitCost(m, kfYModeProbs)) >> 8,
    );
    rdUvBias = List<int>.generate(
      4,
      (m) => (rdSadPerBit16 * uvModeBitCost(m, kfUvModeProbs)) >> 8,
    );
  }
  mbs ??= List<IntraMbSpec>.generate(
    mbCount,
    (_) => IntraMbSpec(yMode: dcPred, uvMode: dcPred),
  );
  if (mbs.length != mbCount) {
    throw ArgumentError('encodeKeyframe: mbs length ${mbs.length} != $mbCount');
  }

  // ----- 1. Build all per-MB qcoeff/eobs and the on-canvas reconstruction.

  final yStride = mbCols * 16;
  final uvStride = mbCols * 8;
  final reconY = Uint8List(yStride * mbRows * 16);
  final reconU = Uint8List(uvStride * mbRows * 8);
  final reconV = Uint8List(uvStride * mbRows * 8);

  final segQTables = _buildSegQTables(qi, segmentation);
  // Loop filter still operates on the base-segment quantizer; per-MB
  // LF deltas are out of scope until a later phase.
  final qTables = segQTables[0];

  // Tokens for all MBs, bucketed per MB row. The flat byte stream is
  // produced later by walking these per-partition.
  final tctx = TokenizerContext()..resetAll();
  // Per-column above-context row (9 bytes per MB column).
  final aboveCtxRow = Uint8List(mbCols * 9);
  final tokens = _frameTokens..clear();
  // Token-buffer end offset of each MB row (rows are tokenized in order).
  final rowEnd = Int32List(mbRows);
  // Per-MB skip flag (mb_no_coeff_skip path); 0 elsewhere.
  final skipBits = Uint8List(mbCount);

  // P77: per-MB bmode-context scratch for the auto-picker. Maintained
  // only when autoPickModes is on so the B_PRED RD branch in
  // `_pickIntraSpec` can compute exact `kfBmodeProb[above][left]` rows
  // via `kfBmodeProbsPerBlock`. Mirrors the equivalent buffers in the
  // writer loop below; the writer keeps its own copies because the two
  // loops are fused here but conceptually independent passes.
  final pickAboveBmodes = autoPickModes ? Uint8List(mbCols * 4) : null;
  final pickAboveYModes = autoPickModes ? Int8List(mbCols) : null;
  final pickLeftBmodes = autoPickModes ? Uint8List(4) : null;

  for (var r = 0; r < mbRows; r++) {
    // Reset left context at the start of each row.
    for (var k = 0; k < 9; k++) {
      tctx.left[k] = 0;
    }
    int? pickLeftYMode;
    if (pickLeftBmodes != null) {
      for (var k = 0; k < 4; k++) {
        pickLeftBmodes[k] = 0;
      }
    }
    for (var c = 0; c < mbCols; c++) {
      var mb = mbs[r * mbCols + c];
      if (autoPickModes) {
        mb = _pickIntraSpec(
          mbRow: r,
          mbCol: c,
          srcY: srcY,
          srcYStride: srcYStride,
          srcU: srcU,
          srcV: srcV,
          srcUvStride: srcUvStride,
          reconY: reconY,
          reconU: reconU,
          reconV: reconV,
          yStride: yStride,
          uvStride: uvStride,
          mbCols: mbCols,
          enableBpred: enableBpred,
          bPredSadBias: bPredSadBias,
          rdYBias: rdYBias,
          rdUvBias: rdUvBias,
          rdSadPerBit16: rdSadPerBit16,
          rdKfYProbs: rdYBias == null ? null : kfYModeProbs,
          pickAboveBmodes: pickAboveBmodes,
          pickAboveYModes: pickAboveYModes,
          pickLeftBmodes: pickLeftBmodes,
          pickLeftYMode: pickLeftYMode,
        );
        mbs[r * mbCols + c] = mb;
        // Update neighbour scratch for the next MB in this row and
        // (lazily) the next row. Mirrors the writer-loop updates.
        if (mb.yMode == bPred) {
          for (var r4 = 0; r4 < 4; r4++) {
            pickLeftBmodes![r4] = mb.bModes![r4 * 4 + 3];
          }
        } else {
          final v = ymodeToBmodeContext(mb.yMode);
          for (var r4 = 0; r4 < 4; r4++) {
            pickLeftBmodes![r4] = v;
          }
        }
        pickLeftYMode = mb.yMode;
        pickAboveYModes![c] = mb.yMode;
        if (mb.yMode == bPred) {
          for (var k = 0; k < 4; k++) {
            pickAboveBmodes![c * 4 + k] = mb.bModes![12 + k];
          }
        } else {
          final v = ymodeToBmodeContext(mb.yMode);
          for (var k = 0; k < 4; k++) {
            pickAboveBmodes![c * 4 + k] = v;
          }
        }
      }
      final segIdKf =
          perMbSegmentIds == null ? 0 : perMbSegmentIds[r * mbCols + c];
      final encoded = _encodeOneMb(
        mb: mb,
        mbRow: r,
        mbCol: c,
        mbCols: mbCols,
        srcY: srcY,
        srcYStride: srcYStride,
        srcU: srcU,
        srcUvStride: srcUvStride,
        srcV: srcV,
        reconY: reconY,
        reconU: reconU,
        reconV: reconV,
        yStride: yStride,
        uvStride: uvStride,
        qTables: segQTables[segIdKf],
      );

      // Load this column's above context.
      for (var k = 0; k < 9; k++) {
        tctx.above[k] = aboveCtxRow[c * 9 + k];
      }
      final bool canSkip = encoded.skipCoeff && mb.yMode != bPred;
      final bool skip = mbNoCoeffSkip && canSkip;
      // Record the "actual" skip status (independent of mbNoCoeffSkip) so
      // the loop filter can match the decoder's forced skipCoeff. See the
      // decoder in `lib/src/decoder.dart`: it forces `mb.skipCoeff = true`
      // whenever `eobTotal == 0 && !is4x4`, irrespective of the
      // mb_no_coeff_skip header flag.
      skipBits[r * mbCols + c] = canSkip ? 1 : 0;
      if (skip) {
        // Skipped MB: decoder zeroes all 9 above/left context bytes.
        for (var k = 0; k < 9; k++) {
          tctx.above[k] = 0;
          tctx.left[k] = 0;
        }
      } else {
        tokenizeMbPacked(
          qcoeff: encoded.qcoeff,
          eobs: encoded.eobs,
          hasY2: encoded.hasY2,
          ctx: tctx,
          output: tokens,
        );
        rowEnd[r] = tokens.length;
      }
      for (var k = 0; k < 9; k++) {
        aboveCtxRow[c * 9 + k] = tctx.above[k];
      }
    }
  }

  // ----- 2. Pack tokens into the token partition.

  // Apply the in-loop deblocking filter to the reconstruction, so the
  // returned `reconY/U/V` matches what the decoder will produce.
  if (filterLevel > 0) {
    final filterMi = List<ModeInfo>.generate(mbCount, (i) {
      final m = ModeInfo()
        ..yMode = mbs![i].yMode
        ..refFrame = refIntra
        ..skipCoeff = skipBits[i] != 0;
      return m;
    });
    applyEncoderLoopFilter(
      y: reconY,
      yStride: yStride,
      u: reconU,
      v: reconV,
      uvStride: uvStride,
      mbRows: mbRows,
      mbCols: mbCols,
      mi: filterMi,
      filterLevel: filterLevel,
      sharpness: sharpness,
      filterType: filterType,
      isKeyFrame: true,
    );
  }

  // ----- 2. Pack tokens into one BoolEncoder per partition. Each
  // partition p gets MB rows {p, p+N, p+2N, ...}. Entropy context is
  // global so the token *list* for row r is identical regardless of N.
  final numParts = 1 << log2NumTokenPartitions;
  // Rows with no tokenized MB end where the previous row did.
  for (var r = 1; r < mbRows; r++) {
    if (rowEnd[r] < rowEnd[r - 1]) rowEnd[r] = rowEnd[r - 1];
  }
  final partBytes = List<Uint8List>.generate(numParts, (p) {
    final bc = BoolEncoder();
    for (var r = p; r < mbRows; r += numParts) {
      packTokensPacked(bc, tokens.data, r == 0 ? 0 : rowEnd[r - 1], rowEnd[r],
          defaultCoefProbs);
    }
    return bc.finish();
  });

  // ----- 3. Build the compressed header (first partition).

  final hdrBc = BoolEncoder();
  // color_space (1 bit) + clamping_type (1 bit). Keyframe-only.
  hdrBc.writeBool(0, 128);
  hdrBc.writeBool(0, 128);
  // segmentation_enabled (and full feature/map block when enabled).
  _writeSegmentationHeader(hdrBc, segmentation, 6);
  // filter_type (1 bit) + filter_level (6 bits) + sharpness_level (3 bits).
  hdrBc.writeBool(filterType, 128);
  hdrBc.writeLiteral(filterLevel, 6);
  hdrBc.writeLiteral(sharpness, 3);
  // mode_ref_lf_delta_enabled = 0.
  hdrBc.writeBool(0, 128);
  // log2_num_token_partitions.
  hdrBc.writeLiteral(log2NumTokenPartitions, 2);
  // Base qindex (7 bits) + 5 deltas (all zero).
  hdrBc.writeLiteral(qi, 7);
  _writeDeltaQ(hdrBc, 0);
  _writeDeltaQ(hdrBc, 0);
  _writeDeltaQ(hdrBc, 0);
  _writeDeltaQ(hdrBc, 0);
  _writeDeltaQ(hdrBc, 0);
  // refresh_entropy_probs = 1.
  hdrBc.writeBool(1, 128);
  // Coef-probability "should-update" bits: all zero, each at its own
  // update probability.
  for (var i = 0; i < blockTypes; i++) {
    for (var j = 0; j < coefBands; j++) {
      for (var k = 0; k < prevCoefContexts; k++) {
        for (var l = 0; l < entropyNodes; l++) {
          final idx = coefProbIndex(i, j, k, l);
          hdrBc.writeBool(0, coefUpdateProbs[idx]);
        }
      }
    }
  }
  // mb_no_coeff_skip flag (+ prob_skip_false byte when enabled).
  hdrBc.writeBool(mbNoCoeffSkip ? 1 : 0, 128);
  if (mbNoCoeffSkip) {
    hdrBc.writeLiteral(probSkipFalse, 8);
  }

  // Per-MB modes. Tracks B_PRED neighbour contexts (above/left b-modes per
  // 4x4 block) just like the decoder's parsing loop in mode_info.dart.
  final aboveBmodes = Uint8List(mbCols * 4);
  final aboveYModes = Int8List(mbCols);
  final leftBmodes = Uint8List(4);
  for (var r = 0; r < mbRows; r++) {
    // Reset left context at the start of each row.
    int? leftYMode;
    for (var k = 0; k < 4; k++) {
      leftBmodes[k] = 0;
    }
    for (var c = 0; c < mbCols; c++) {
      final i = r * mbCols + c;
      final mb = mbs[i];
      if (segmentation != null) {
        treeEncode(
            hdrBc, mbFeatureTree, _segDefaultTreeProbs, perMbSegmentIds![i]);
      }
      if (mbNoCoeffSkip) {
        hdrBc.writeBool(skipBits[i], probSkipFalse);
      }
      treeEncode(hdrBc, kfYmodeTree, kfYModeProb, mb.yMode);
      if (mb.yMode == bPred) {
        final bModes = mb.bModes;
        if (bModes == null || bModes.length != 16) {
          throw StateError('B_PRED MB at ($r,$c) missing bModes (length 16)');
        }
        for (var b = 0; b < 16; b++) {
          final a = aboveBmodeContext(
            b: b,
            mbCol: c,
            curBmodes: bModes,
            aboveBmodes: aboveBmodes,
            aboveYModes: aboveYModes,
            topRow: r == 0,
          );
          final l = leftBmodeContext(
            b: b,
            curBmodes: bModes,
            leftYMode: leftYMode,
            leftBmodes: leftBmodes,
          );
          treeEncode(hdrBc, bmodeTree, kfBmodeProb[a][l], bModes[b]);
        }
      }
      treeEncode(hdrBc, uvModeTree, kfUvModeProb, mb.uvMode);

      // Update left context for the next MB in this row.
      if (mb.yMode == bPred) {
        for (var r4 = 0; r4 < 4; r4++) {
          leftBmodes[r4] = mb.bModes![r4 * 4 + 3];
        }
      } else {
        final v = ymodeToBmodeContext(mb.yMode);
        for (var r4 = 0; r4 < 4; r4++) {
          leftBmodes[r4] = v;
        }
      }
      leftYMode = mb.yMode;
    }
    // Snapshot above context for the next row.
    for (var c = 0; c < mbCols; c++) {
      final mb = mbs[r * mbCols + c];
      aboveYModes[c] = mb.yMode;
      if (mb.yMode == bPred) {
        for (var k = 0; k < 4; k++) {
          aboveBmodes[c * 4 + k] = mb.bModes![12 + k];
        }
      } else {
        final v = ymodeToBmodeContext(mb.yMode);
        for (var k = 0; k < 4; k++) {
          aboveBmodes[c * 4 + k] = v;
        }
      }
    }
  }
  final hdrBytes = hdrBc.finish();

  // ----- 4. Assemble the final byte stream.

  final firstPartLen = hdrBytes.length;
  // Frame tag: 1-bit type (0=key) | 3-bit version | 1-bit show | 19-bit size.
  const version = 0;
  const showFrame = 1;
  const frameType = 0; // key
  final tagVal =
      (firstPartLen << 5) | (showFrame << 4) | (version << 1) | frameType;
  final tag0 = tagVal & 0xff;
  final tag1 = (tagVal >> 8) & 0xff;
  final tag2 = (tagVal >> 16) & 0xff;

  // Keyframe extension: 3-byte sync code + 4-byte (scale|width, scale|height).
  final wRaw = width & 0x3fff; // horiz_scale = 0 in top two bits.
  final hRaw = height & 0x3fff;

  final out = BytesBuilder(copy: false);
  out.add(<int>[tag0, tag1, tag2]);
  out.add(<int>[
    0x9d,
    0x01,
    0x2a,
    wRaw & 0xff,
    (wRaw >> 8) & 0xff,
    hRaw & 0xff,
    (hRaw >> 8) & 0xff,
  ]);
  out.add(hdrBytes);
  // (numParts-1) 3-byte little-endian size table.
  for (var p = 0; p < numParts - 1; p++) {
    final s = partBytes[p].length;
    out.add(<int>[s & 0xff, (s >> 8) & 0xff, (s >> 16) & 0xff]);
  }
  for (final pb in partBytes) {
    out.add(pb);
  }

  // The boolean decoder over-reads its source by a few bytes; libvpx pads
  // the input. Append a small zero pad so a tightly-sized buffer at the
  // very end of a frame can be read by `BoolDecoder` without going OOB.
  out.add(Uint8List(8));

  return EncodedKeyframe(
    bytes: out.toBytes(),
    reconY: reconY,
    reconU: reconU,
    reconV: reconV,
    yStride: yStride,
    uvStride: uvStride,
    mbs: mbs,
  );
}

/// Encode one MB at (mbRow, mbCol), pulling neighbour samples from the
/// already-reconstructed `reconY`/`reconU`/`reconV` planes (or border
/// fills when off the top/left of the frame).
EncodedMb _encodeOneMb({
  required IntraMbSpec mb,
  required int mbRow,
  required int mbCol,
  required int mbCols,
  required Uint8List srcY,
  required int srcYStride,
  required Uint8List srcU,
  required Uint8List srcV,
  required int srcUvStride,
  required Uint8List reconY,
  required Uint8List reconU,
  required Uint8List reconV,
  required int yStride,
  required int uvStride,
  required QuantizerTables qTables,
}) {
  final upAvail = mbRow > 0;
  final leftAvail = mbCol > 0;

  final aboveY = Uint8List(16);
  final leftY = Uint8List(16);
  int topLeftY;
  final yOff = mbRow * 16 * yStride + mbCol * 16;
  if (upAvail) {
    final ar = yOff - yStride;
    for (var i = 0; i < 16; i++) {
      aboveY[i] = reconY[ar + i];
    }
  } else {
    aboveY.fillRange(0, 16, 127);
  }
  if (leftAvail) {
    for (var r = 0; r < 16; r++) {
      leftY[r] = reconY[yOff + r * yStride - 1];
    }
  } else {
    leftY.fillRange(0, 16, 129);
  }
  if (upAvail && leftAvail) {
    topLeftY = reconY[yOff - yStride - 1];
  } else if (upAvail) {
    topLeftY = 129;
  } else if (leftAvail) {
    topLeftY = 127;
  } else {
    topLeftY = 127;
  }

  Uint8List _gatherAbove(Uint8List plane, int off, int stride, int n) {
    final out = Uint8List(n);
    if (upAvail) {
      final ar = off - stride;
      for (var i = 0; i < n; i++) {
        out[i] = plane[ar + i];
      }
    } else {
      out.fillRange(0, n, 127);
    }
    return out;
  }

  Uint8List _gatherLeft(Uint8List plane, int off, int stride, int n) {
    final out = Uint8List(n);
    if (leftAvail) {
      for (var r = 0; r < n; r++) {
        out[r] = plane[off + r * stride - 1];
      }
    } else {
      out.fillRange(0, n, 129);
    }
    return out;
  }

  int _topLeft(Uint8List plane, int off, int stride) {
    if (upAvail && leftAvail) return plane[off - stride - 1];
    if (upAvail) return 129;
    if (leftAvail) return 127;
    return 127;
  }

  final uvOff = mbRow * 8 * uvStride + mbCol * 8;
  final aboveU = _gatherAbove(reconU, uvOff, uvStride, 8);
  final leftU = _gatherLeft(reconU, uvOff, uvStride, 8);
  final tlU = _topLeft(reconU, uvOff, uvStride);
  final aboveV = _gatherAbove(reconV, uvOff, uvStride, 8);
  final leftV = _gatherLeft(reconV, uvOff, uvStride, 8);
  final tlV = _topLeft(reconV, uvOff, uvStride);

  if (mb.yMode == bPred) {
    final bModes = mb.bModes;
    if (bModes == null || bModes.length != 16) {
      throw ArgumentError(
          'IntraMbSpec with yMode=bPred requires bModes of length 16');
    }
    // Above-right 4 samples for blocks at column 3 of any sub-row. Matches
    // the decoder's aboveRight pre-compute in _reconstructLumaBpred.
    final aboveRightY = Uint8List(4);
    if (upAvail) {
      if (mbCol < mbCols - 1) {
        final base = yOff - yStride + 16;
        for (var i = 0; i < 4; i++) {
          aboveRightY[i] = reconY[base + i];
        }
      } else {
        final rep = reconY[yOff - yStride + 15];
        for (var i = 0; i < 4; i++) {
          aboveRightY[i] = rep;
        }
      }
    } else {
      for (var i = 0; i < 4; i++) {
        aboveRightY[i] = 127;
      }
    }
    return encodeIntraMbBpred(
      bModes: bModes,
      uvMode: mb.uvMode,
      srcY: srcY,
      srcYOff: yOff,
      srcYStride: srcYStride,
      srcU: srcU,
      srcUOff: uvOff,
      srcUStride: srcUvStride,
      srcV: srcV,
      srcVOff: uvOff,
      srcVStride: srcUvStride,
      dstY: reconY,
      dstYOff: yOff,
      dstYStride: yStride,
      dstU: reconU,
      dstUOff: uvOff,
      dstV: reconV,
      dstVOff: uvOff,
      dstUvStride: uvStride,
      aboveU: aboveU,
      aboveUOff: 0,
      leftU: leftU,
      leftUOff: 0,
      topLeftU: tlU,
      aboveV: aboveV,
      aboveVOff: 0,
      leftV: leftV,
      leftVOff: 0,
      topLeftV: tlV,
      aboveRightY: aboveRightY,
      upAvail: upAvail,
      leftAvail: leftAvail,
      qTables: qTables,
    );
  }

  return encodeIntraMb16x16(
    yMode: mb.yMode,
    uvMode: mb.uvMode,
    srcY: srcY,
    srcYOff: yOff,
    srcYStride: srcYStride,
    srcU: srcU,
    srcUOff: uvOff,
    srcUStride: srcUvStride,
    srcV: srcV,
    srcVOff: uvOff,
    srcVStride: srcUvStride,
    dstY: reconY,
    dstYOff: yOff,
    dstYStride: yStride,
    dstU: reconU,
    dstUOff: uvOff,
    dstV: reconV,
    dstVOff: uvOff,
    dstUvStride: uvStride,
    aboveY: aboveY,
    aboveYOff: 0,
    leftY: leftY,
    leftYOff: 0,
    topLeftY: topLeftY,
    aboveU: aboveU,
    aboveUOff: 0,
    leftU: leftU,
    leftUOff: 0,
    topLeftU: tlU,
    aboveV: aboveV,
    aboveVOff: 0,
    leftV: leftV,
    leftVOff: 0,
    topLeftV: tlV,
    upAvail: upAvail,
    leftAvail: leftAvail,
    qTables: qTables,
  );
}

/// Pick (yMode, uvMode) for one intra MB by SAD against the partial
/// reconstruction (Phase 12). Walks the same neighbor-extraction logic as
/// [_encodeOneMb] so the chosen mode predicts from the same samples that
/// the decoder will see.
IntraMbSpec _pickIntraSpec({
  required int mbRow,
  required int mbCol,
  required Uint8List srcY,
  required int srcYStride,
  required Uint8List srcU,
  required Uint8List srcV,
  required int srcUvStride,
  required Uint8List reconY,
  required Uint8List reconU,
  required Uint8List reconV,
  required int yStride,
  required int uvStride,
  required int mbCols,
  bool enableBpred = false,
  int bPredSadBias = 256,
  List<int>? rdYBias,
  List<int>? rdUvBias,
  int rdSadPerBit16 = 0,
  List<int>? rdKfYProbs,
  // P77: per-MB neighbour context. When all four are supplied AND the
  // RD B_PRED branch fires, per-block bmode probs are looked up via
  // `kfBmodeProbsPerBlock` instead of being approximated by
  // `kfBmodeProb[bDcPred][bDcPred]`. Caller-maintained scratch:
  // pickAboveBmodes  -- length mbCols*4, column 3 bmodes of MB-above
  // pickAboveYModes  -- length mbCols,  Y-mode of MB-above
  // pickLeftBmodes   -- length 4, column 3 bmodes of MB-left
  // pickLeftYMode    -- Y-mode of MB-left or null at left edge
  Uint8List? pickAboveBmodes,
  Int8List? pickAboveYModes,
  Uint8List? pickLeftBmodes,
  int? pickLeftYMode,
}) {
  final upAvail = mbRow > 0;
  final leftAvail = mbCol > 0;
  final yOff = mbRow * 16 * yStride + mbCol * 16;
  final uvOff = mbRow * 8 * uvStride + mbCol * 8;

  Uint8List gatherAbove(Uint8List plane, int off, int stride, int n) {
    final out = Uint8List(n);
    if (upAvail) {
      final ar = off - stride;
      for (var i = 0; i < n; i++) {
        out[i] = plane[ar + i];
      }
    } else {
      out.fillRange(0, n, 127);
    }
    return out;
  }

  Uint8List gatherLeft(Uint8List plane, int off, int stride, int n) {
    final out = Uint8List(n);
    if (leftAvail) {
      for (var rr = 0; rr < n; rr++) {
        out[rr] = plane[off + rr * stride - 1];
      }
    } else {
      out.fillRange(0, n, 129);
    }
    return out;
  }

  int topLeftOf(Uint8List plane, int off, int stride) {
    if (upAvail && leftAvail) return plane[off - stride - 1];
    if (upAvail) return 129;
    if (leftAvail) return 127;
    return 127;
  }

  final aY = gatherAbove(reconY, yOff, yStride, 16);
  final lY = gatherLeft(reconY, yOff, yStride, 16);
  final tlY = topLeftOf(reconY, yOff, yStride);

  final aU = gatherAbove(reconU, uvOff, uvStride, 8);
  final lU = gatherLeft(reconU, uvOff, uvStride, 8);
  final tlU = topLeftOf(reconU, uvOff, uvStride);
  final aV = gatherAbove(reconV, uvOff, uvStride, 8);
  final lV = gatherLeft(reconV, uvOff, uvStride, 8);
  final tlV = topLeftOf(reconV, uvOff, uvStride);

  // Source-relative offsets (the source plane uses srcYStride / srcUvStride,
  // which may differ from the recon strides).
  final srcYOff = mbRow * 16 * srcYStride + mbCol * 16;
  final srcUvOff = mbRow * 8 * srcUvStride + mbCol * 8;

  final yMode = pickBestY16x16Mode(
    srcY: srcY,
    srcYOff: srcYOff,
    srcYStride: srcYStride,
    aboveY: aY,
    leftY: lY,
    topLeftY: tlY,
    upAvail: upAvail,
    leftAvail: leftAvail,
    rdRateBias: rdYBias,
  );
  final uvMode = pickBestUv8x8Mode(
    srcU: srcU,
    srcUOff: srcUvOff,
    srcV: srcV,
    srcVOff: srcUvOff,
    srcUvStride: srcUvStride,
    aboveU: aU,
    leftU: lU,
    topLeftU: tlU,
    aboveV: aV,
    leftV: lV,
    topLeftV: tlV,
    upAvail: upAvail,
    leftAvail: leftAvail,
    rdRateBias: rdUvBias,
  );

  if (!enableBpred) {
    return IntraMbSpec(yMode: yMode, uvMode: uvMode);
  }

  // Compute the 16x16 best-mode SAD (no bias term) so we can compare to
  // B_PRED total SAD on equal footing.
  final pred16 = Uint8List(256);
  predict16x16(yMode, pred16, 0, 16, aY, 0, lY, 0, tlY, upAvail, leftAvail);
  var sad16 = 0;
  for (var r = 0; r < 16; r++) {
    final s = srcYOff + r * srcYStride;
    final p = r * 16;
    for (var c = 0; c < 16; c++) {
      final d = srcY[s + c] - pred16[p + c];
      sad16 += d < 0 ? -d : d;
    }
  }

  // Above-right window for B_PRED (4 samples at columns 16..19 of the row
  // above the MB). Mirrors the decoder pre-compute.
  final aboveRightY = Uint8List(4);
  if (upAvail) {
    if (mbCol < mbCols - 1) {
      final base = yOff - yStride + 16;
      for (var i = 0; i < 4; i++) {
        aboveRightY[i] = reconY[base + i];
      }
    } else {
      final rep = reconY[yOff - yStride + 15];
      for (var i = 0; i < 4; i++) {
        aboveRightY[i] = rep;
      }
    }
  } else {
    for (var i = 0; i < 4; i++) {
      aboveRightY[i] = 127;
    }
  }

  final bp = pickBestY4x4Modes(
    srcY: srcY,
    srcYOff: srcYOff,
    srcYStride: srcYStride,
    aboveYExternal: aY,
    leftYExternal: lY,
    topLeftY: tlY,
    aboveRightY: aboveRightY,
    upAvail: upAvail,
    leftAvail: leftAvail,
  );

  if (rdSadPerBit16 > 0 && rdKfYProbs != null) {
    // P74: RD-aware 16x16-vs-B_PRED bias. Replace the fixed
    // `bPredSadBias` constant with the actual Lagrangian rate-delta
    // between the two Y-mode signallings (kfYmodeTree change plus the
    // 16 per-block bmode costs).
    //
    // P77: when the caller supplies per-MB neighbour state, look up
    // the exact `kfBmodeProb[above][left]` row for each 4x4 sub-block
    // via `kfBmodeProbsPerBlock`. Otherwise fall back to the P74
    // fixed-representative `kfBmodeProb[bDcPred][bDcPred]` row for all
    // 16 blocks (preserves byte-for-byte the legacy RD-on behaviour
    // for callers that haven't been migrated yet).
    final List<List<int>> perBlockProbs;
    if (pickAboveBmodes != null &&
        pickAboveYModes != null &&
        pickLeftBmodes != null) {
      perBlockProbs = kfBmodeProbsPerBlock(
        curBmodes: bp.bModes,
        mbCol: mbCol,
        aboveBmodes: pickAboveBmodes,
        aboveYModes: pickAboveYModes,
        leftYMode: pickLeftYMode,
        leftBmodes: pickLeftBmodes,
        topRow: mbRow == 0,
      );
    } else {
      final repBmodeProbs = kfBmodeProb[bDcPred][bDcPred];
      perBlockProbs = List<List<int>>.generate(16, (_) => repBmodeProbs);
    }
    final rateBp = kfYModeBitCost(bPred, rdKfYProbs) +
        kfBPredRate(bp.bModes, perBlockProbs);
    final rate16 = kfYModeBitCost(yMode, rdKfYProbs);
    final biasBp = (rdSadPerBit16 * rateBp) >> 8;
    final bias16 = (rdSadPerBit16 * rate16) >> 8;
    if (bp.totalSad + biasBp < sad16 + bias16) {
      return IntraMbSpec(yMode: bPred, uvMode: uvMode, bModes: bp.bModes);
    }
  } else if (bp.totalSad + bPredSadBias < sad16) {
    return IntraMbSpec(yMode: bPred, uvMode: uvMode, bModes: bp.bModes);
  }
  return IntraMbSpec(yMode: yMode, uvMode: uvMode);
}

// ---------------------------------------------------------------------------
// Phase 6c / 6d: inter-frame writer.
// ---------------------------------------------------------------------------

/// Per-MB spec for an inter frame. Use [InterIntraMbSpec] for an intra MB
/// or [InterZeroMvMbSpec] for a ZEROMV inter MB.
abstract class InterMbSpec {
  const InterMbSpec();
}

/// An intra-coded MB inside an inter frame. Uses the inter-frame intra
/// mode trees (`ymodeTree` + `defaultYModeProb`, `uvModeTree` +
/// `defaultUvModeProb`). `B_PRED` is not yet supported.
class InterIntraMbSpec extends InterMbSpec {
  const InterIntraMbSpec({required this.yMode, required this.uvMode});
  final int yMode;
  final int uvMode;
}

/// A ZEROMV inter MB. `refFrame` is one of [refLast], [refGolden],
/// [refAltref]; the matching reference plane must be supplied via
/// [encodeInterFrame]'s `prevRef` / `prevGolden` / `prevAltref`.
class InterZeroMvMbSpec extends InterMbSpec {
  const InterZeroMvMbSpec({this.refFrame = refLast});
  final int refFrame;
}

/// A NEWMV inter MB: explicit motion vector encoded as a delta against
/// the `find_near_mvs` candidate. `mv` is in 1/8-pel units; only
/// quarter-pel-aligned MVs round-trip exactly (`writeMv` truncates to
/// quarter-pel on the wire).
class InterNewMvMbSpec extends InterMbSpec {
  const InterNewMvMbSpec({required this.mv, this.refFrame = refLast});
  final Mv mv;
  final int refFrame;
}

/// A NEARESTMV inter MB: reuses the post-swap nearest candidate from
/// `find_near_mvs` (clamped). The actual MV is dictated by neighbours,
/// not the caller.
class InterNearestMvMbSpec extends InterMbSpec {
  const InterNearestMvMbSpec({this.refFrame = refLast});
  final int refFrame;
}

/// A NEARMV inter MB: reuses the post-swap near candidate from
/// `find_near_mvs` (clamped). The actual MV is dictated by neighbours,
/// not the caller.
class InterNearMvMbSpec extends InterMbSpec {
  const InterNearMvMbSpec({this.refFrame = refLast});
  final int refFrame;
}

/// Encode a single inter (non-key) frame. The mix of MB types is
/// controlled by `mbs`; defaults to all DC-PRED intra MBs.
///
/// Refresh flags default to "refresh every slot" (matching pre-phase-9
/// behaviour). When a refresh flag is false the corresponding
/// `copyBufferTo*` 2-bit selector is emitted (0=keep, 1=copy LAST,
/// 2=copy ALT/GOLDEN — see decoder semantics).
EncodedKeyframe encodeInterFrame({
  required int width,
  required int height,
  required int qi,
  required Uint8List srcY,
  required Uint8List srcU,
  required Uint8List srcV,
  required int srcYStride,
  required int srcUvStride,
  List<InterMbSpec>? mbs,
  RefFrame? prevRef,
  RefFrame? prevGolden,
  RefFrame? prevAltref,
  int probIntra = 128,
  int probLast = 128,
  int probGf = 128,
  bool signBiasGolden = false,
  bool signBiasAltref = false,
  int filterLevel = 0,
  int sharpness = 0,
  int filterType = 1,
  bool mbNoCoeffSkip = false,
  int probSkipFalse = 255,
  bool refreshLast = true,
  bool refreshGolden = true,
  bool refreshAltref = true,
  int copyBufferToGf = 0,
  int copyBufferToArf = 0,

  /// log2 of the number of residual token partitions (0..3 → 1/2/4/8).
  /// Multiple partitions enable per-row-group packet-loss isolation and
  /// parallel decoding. See the matching param on [encodeKeyframe].
  int log2NumTokenPartitions = 0,

  /// Optional per-segment quantizer override. See [EncoderSegmentation].
  /// When non-null, [perMbSegmentIds] is required (length mbCount).
  EncoderSegmentation? segmentation,

  /// Per-MB segment id (0..3). Required when [segmentation] is non-null,
  /// must be null otherwise.
  Uint8List? perMbSegmentIds,

  /// Inter MBs already coded elsewhere (see [PrecodedMbs]); used where the
  /// reference and MV match, with the base-segment quantizer.
  PrecodedMbs? precoded,
}) {
  if (mbNoCoeffSkip && (probSkipFalse < 1 || probSkipFalse > 255)) {
    throw ArgumentError(
        'probSkipFalse must be in [1,255] when mbNoCoeffSkip is true');
  }
  if (log2NumTokenPartitions < 0 || log2NumTokenPartitions > 3) {
    throw ArgumentError('log2NumTokenPartitions must be in [0,3]');
  }
  if (precoded != null && segmentation != null) {
    throw ArgumentError('precoded MBs cannot be used with segmentation');
  }
  if (!refreshGolden && (copyBufferToGf < 0 || copyBufferToGf > 2)) {
    throw ArgumentError('copyBufferToGf must be 0..2');
  }
  if (!refreshAltref && (copyBufferToArf < 0 || copyBufferToArf > 2)) {
    throw ArgumentError('copyBufferToArf must be 0..2');
  }
  final mbCols = (width + 15) >> 4;
  final mbRows = (height + 15) >> 4;
  final mbCount = mbCols * mbRows;
  _validateSegInputs(
      segmentation: segmentation,
      perMbSegmentIds: perMbSegmentIds,
      mbCount: mbCount);
  mbs ??= List<InterMbSpec>.generate(
    mbCount,
    (_) => const InterIntraMbSpec(yMode: dcPred, uvMode: dcPred),
  );
  if (mbs.length != mbCount) {
    throw ArgumentError(
      'encodeInterFrame: mbs length ${mbs.length} != $mbCount',
    );
  }

  final yStride = mbCols * 16;
  final uvStride = mbCols * 8;
  final reconY = Uint8List(yStride * mbRows * 16);
  final reconU = Uint8List(uvStride * mbRows * 8);
  final reconV = Uint8List(uvStride * mbRows * 8);
  if (precoded != null) {
    // Every MB not taken from [precoded] is coded below and overwrites its
    // own area; intra MBs only read neighbours that are final by then.
    reconY.setAll(0, precoded.reconY);
    reconU.setAll(0, precoded.reconU);
    reconV.setAll(0, precoded.reconV);
  }

  final segQTables = _buildSegQTables(qi, segmentation);
  // Loop filter still operates on the base-segment quantizer; per-MB
  // LF deltas are out of scope until a later phase.
  final qTables = segQTables[0];

  // Tokens for all MBs, bucketed per MB row. The flat byte stream is
  // produced later by walking these per-partition.
  final tctx = TokenizerContext()..resetAll();
  final aboveCtxRow = Uint8List(mbCols * 9);
  final tokens = _frameTokens..clear();
  // Token-buffer end offset of each MB row (rows are tokenized in order).
  final rowEnd = Int32List(mbRows);

  // Per-MB ModeInfo list, mirroring what the decoder will produce.
  // Required by findNearMvs for MV-ref-tree context selection.
  final miList = List<ModeInfo>.generate(mbCount, (_) => ModeInfo());

  final signBias = <bool>[false, false, signBiasGolden, signBiasAltref];
  final nearMvs = List<Mv>.generate(4, (_) => Mv());
  final cnt = Int32List(4);

  // Build the compressed header up-front. The global fields are
  // independent of per-MB state, and per-MB bits are appended below as
  // each MB is encoded (so neighbour-dependent context lookups can use
  // the freshly-populated `miList`).
  final hdrBc = BoolEncoder();
  _writeSegmentationHeader(hdrBc, segmentation, 6);
  hdrBc.writeBool(filterType, 128);
  hdrBc.writeLiteral(filterLevel, 6);
  hdrBc.writeLiteral(sharpness, 3);
  hdrBc.writeBool(0, 128); // mode_ref_lf_delta_enabled
  hdrBc.writeLiteral(log2NumTokenPartitions, 2);
  hdrBc.writeLiteral(qi, 7);
  _writeDeltaQ(hdrBc, 0);
  _writeDeltaQ(hdrBc, 0);
  _writeDeltaQ(hdrBc, 0);
  _writeDeltaQ(hdrBc, 0);
  _writeDeltaQ(hdrBc, 0);
  hdrBc.writeBool(refreshGolden ? 1 : 0, 128); // refresh_golden_frame
  hdrBc.writeBool(refreshAltref ? 1 : 0, 128); // refresh_altref_frame
  if (!refreshGolden) {
    hdrBc.writeLiteral(copyBufferToGf, 2);
  }
  if (!refreshAltref) {
    hdrBc.writeLiteral(copyBufferToArf, 2);
  }
  hdrBc.writeBool(signBiasGolden ? 1 : 0, 128);
  hdrBc.writeBool(signBiasAltref ? 1 : 0, 128);
  hdrBc.writeBool(1, 128); // refresh_entropy_probs
  hdrBc.writeBool(refreshLast ? 1 : 0, 128); // refresh_last_frame
  for (var i = 0; i < blockTypes; i++) {
    for (var j = 0; j < coefBands; j++) {
      for (var k = 0; k < prevCoefContexts; k++) {
        for (var l = 0; l < entropyNodes; l++) {
          final idx = coefProbIndex(i, j, k, l);
          hdrBc.writeBool(0, coefUpdateProbs[idx]);
        }
      }
    }
  }
  hdrBc.writeBool(mbNoCoeffSkip ? 1 : 0, 128);
  if (mbNoCoeffSkip) {
    hdrBc.writeLiteral(probSkipFalse, 8);
  }
  hdrBc.writeLiteral(probIntra, 8);
  hdrBc.writeLiteral(probLast, 8);
  hdrBc.writeLiteral(probGf, 8);
  hdrBc.writeBool(0, 128); // yModeProb update
  hdrBc.writeBool(0, 128); // uvModeProb update
  for (var ctx = 0; ctx < 2; ctx++) {
    for (var i = 0; i < mvpCount; i++) {
      hdrBc.writeBool(0, mvUpdateProbs[ctx * mvpCount + i]);
    }
  }

  RefFrame refFor(int rf) {
    switch (rf) {
      case refLast:
        if (prevRef == null) {
          throw ArgumentError(
              'encodeInterFrame: prevRef is null but a MB uses LAST');
        }
        return prevRef;
      case refGolden:
        if (prevGolden == null) {
          throw ArgumentError(
              'encodeInterFrame: prevGolden is null but a MB uses GOLDEN');
        }
        return prevGolden;
      case refAltref:
        if (prevAltref == null) {
          throw ArgumentError(
              'encodeInterFrame: prevAltref is null but a MB uses ALTREF');
        }
        return prevAltref;
    }
    throw ArgumentError('encodeInterFrame: bad refFrame $rf');
  }

  for (var r = 0; r < mbRows; r++) {
    for (var k = 0; k < 9; k++) {
      tctx.left[k] = 0;
    }
    for (var c = 0; c < mbCols; c++) {
      final mbIdx = r * mbCols + c;
      final spec = mbs[mbIdx];
      final mi = miList[mbIdx];
      final yOff = r * 16 * yStride + c * 16;
      final uvOff = r * 8 * uvStride + c * 8;

      final segIdInter = perMbSegmentIds == null ? 0 : perMbSegmentIds[mbIdx];
      mi.segmentId = segIdInter;
      if (segmentation != null) {
        treeEncode(hdrBc, mbFeatureTree, _segDefaultTreeProbs, segIdInter);
      }
      final mbQTables = segQTables[segIdInter];

      late EncodedMb encoded;

      // Each branch: compute mi + run residual encode FIRST so we can
      // tell whether this MB is skippable; then emit the (optional) skip
      // bit followed by the mode/ref/MV bits.

      if (spec is InterIntraMbSpec) {
        if (spec.yMode == bPred) {
          throw UnimplementedError('B_PRED not yet supported');
        }
        mi.refFrame = refIntra;
        mi.yMode = spec.yMode;
        mi.uvMode = spec.uvMode;
        mi.mv.row = 0;
        mi.mv.col = 0;

        encoded = _encodeOneMb(
          mb: IntraMbSpec(yMode: spec.yMode, uvMode: spec.uvMode),
          mbRow: r,
          mbCol: c,
          mbCols: mbCols,
          srcY: srcY,
          srcYStride: srcYStride,
          srcU: srcU,
          srcUvStride: srcUvStride,
          srcV: srcV,
          reconY: reconY,
          reconU: reconU,
          reconV: reconV,
          yStride: yStride,
          uvStride: uvStride,
          qTables: mbQTables,
        );

        final canSkip = encoded.skipCoeff && !mi.is4x4;
        final wantSkip = mbNoCoeffSkip && canSkip;
        mi.skipCoeff = canSkip;
        if (mbNoCoeffSkip) {
          hdrBc.writeBool(wantSkip ? 1 : 0, probSkipFalse);
        }

        hdrBc.writeBool(0, probIntra); // intra
        treeEncode(hdrBc, ymodeTree, defaultYModeProb, spec.yMode);
        treeEncode(hdrBc, uvModeTree, defaultUvModeProb, spec.uvMode);
      } else if (spec is InterZeroMvMbSpec) {
        final rf = spec.refFrame;
        if (rf != refLast && rf != refGolden && rf != refAltref) {
          throw ArgumentError('Bad refFrame $rf in InterZeroMvMbSpec');
        }
        mi.refFrame = rf;
        mi.yMode = zeroMv;
        mi.mv.row = 0;
        mi.mv.col = 0;

        final above = r > 0 ? miList[(r - 1) * mbCols + c] : offFrameMi;
        final left = c > 0 ? miList[r * mbCols + (c - 1)] : offFrameMi;
        final aboveLeft =
            (r > 0 && c > 0) ? miList[(r - 1) * mbCols + (c - 1)] : offFrameMi;
        findNearMvs(
          above: above,
          left: left,
          aboveLeft: aboveLeft,
          refFrame: rf,
          signBias: signBias,
          nearMvs: nearMvs,
          cnt: cnt,
        );

        encoded = precoded?.take(mbIdx, rf, 0, 0) ??
            encodeInterMb16x16(
              mv: Mv(0, 0),
              ref: refFor(rf),
              srcY: srcY,
              srcYOff: yOff,
              srcYStride: srcYStride,
              srcU: srcU,
              srcUOff: uvOff,
              srcUStride: srcUvStride,
              srcV: srcV,
              srcVOff: uvOff,
              srcVStride: srcUvStride,
              dstY: reconY,
              dstYOff: yOff,
              dstYStride: yStride,
              dstU: reconU,
              dstUOff: uvOff,
              dstV: reconV,
              dstVOff: uvOff,
              dstUvStride: uvStride,
              mbCol: c,
              mbRow: r,
              qTables: mbQTables,
            );

        final canSkip = encoded.skipCoeff && !mi.is4x4;
        final wantSkip = mbNoCoeffSkip && canSkip;
        mi.skipCoeff = canSkip;
        if (mbNoCoeffSkip) {
          hdrBc.writeBool(wantSkip ? 1 : 0, probSkipFalse);
        }

        hdrBc.writeBool(1, probIntra); // inter
        if (rf == refLast) {
          hdrBc.writeBool(0, probLast);
        } else {
          hdrBc.writeBool(1, probLast);
          hdrBc.writeBool(rf == refGolden ? 0 : 1, probGf);
        }
        hdrBc.writeBool(0, vp8ModeContexts[cnt[0]][0]); // ZEROMV
      } else if (spec is InterNewMvMbSpec) {
        final rf = spec.refFrame;
        if (rf != refLast && rf != refGolden && rf != refAltref) {
          throw ArgumentError('Bad refFrame $rf in InterNewMvMbSpec');
        }
        if ((spec.mv.row & 1) != 0 || (spec.mv.col & 1) != 0) {
          throw ArgumentError(
              'NEWMV target must be quarter-pel aligned (even 1/8-pel)');
        }

        final above = r > 0 ? miList[(r - 1) * mbCols + c] : offFrameMi;
        final left = c > 0 ? miList[r * mbCols + (c - 1)] : offFrameMi;
        final aboveLeft =
            (r > 0 && c > 0) ? miList[(r - 1) * mbCols + (c - 1)] : offFrameMi;
        findNearMvs(
          above: above,
          left: left,
          aboveLeft: aboveLeft,
          refFrame: rf,
          signBias: signBias,
          nearMvs: nearMvs,
          cnt: cnt,
        );

        final mbToLeftEdge = -((c * 16) << 3) - mvMarginEdge;
        final mbToRightEdge = (((mbCols - 1 - c) * 16) << 3) + mvMarginEdge;
        final mbToTopEdge = -((r * 16) << 3) - mvMarginEdge;
        final mbToBottomEdge = (((mbRows - 1 - r) * 16) << 3) + mvMarginEdge;

        // Tie-breaker and swap, mirroring the decoder's mv-ref-tree path.
        if (cnt[3] > 0 && nearMvs[3].asInt == nearMvs[1].asInt) {
          cnt[1] += 1;
        }
        if (cnt[2] > cnt[1]) {
          final tc = cnt[1];
          cnt[1] = cnt[2];
          cnt[2] = tc;
          final tr = nearMvs[1].row;
          final tco = nearMvs[1].col;
          nearMvs[1].row = nearMvs[2].row;
          nearMvs[1].col = nearMvs[2].col;
          nearMvs[2].row = tr;
          nearMvs[2].col = tco;
        }
        final nearIndex = cnt[1] >= cnt[0] ? 1 : 0;
        clampMv2(nearMvs[nearIndex], mbToLeftEdge, mbToRightEdge, mbToTopEdge,
            mbToBottomEdge);
        final splitCnt = ((above.yMode == splitMv ? 1 : 0) +
                    (left.yMode == splitMv ? 1 : 0)) *
                2 +
            (aboveLeft.yMode == splitMv ? 1 : 0);

        mi.refFrame = rf;
        mi.yMode = newMv;
        mi.mv.row = spec.mv.row;
        mi.mv.col = spec.mv.col;

        encoded = precoded?.take(mbIdx, rf, spec.mv.row, spec.mv.col) ??
            encodeInterMb16x16(
              mv: Mv(spec.mv.row, spec.mv.col),
              ref: refFor(rf),
              srcY: srcY,
              srcYOff: yOff,
              srcYStride: srcYStride,
              srcU: srcU,
              srcUOff: uvOff,
              srcUStride: srcUvStride,
              srcV: srcV,
              srcVOff: uvOff,
              srcVStride: srcUvStride,
              dstY: reconY,
              dstYOff: yOff,
              dstYStride: yStride,
              dstU: reconU,
              dstUOff: uvOff,
              dstV: reconV,
              dstVOff: uvOff,
              dstUvStride: uvStride,
              mbCol: c,
              mbRow: r,
              qTables: mbQTables,
            );

        final canSkip = encoded.skipCoeff && !mi.is4x4;
        final wantSkip = mbNoCoeffSkip && canSkip;
        mi.skipCoeff = canSkip;
        if (mbNoCoeffSkip) {
          hdrBc.writeBool(wantSkip ? 1 : 0, probSkipFalse);
        }

        hdrBc.writeBool(1, probIntra); // inter
        if (rf == refLast) {
          hdrBc.writeBool(0, probLast);
        } else {
          hdrBc.writeBool(1, probLast);
          hdrBc.writeBool(rf == refGolden ? 0 : 1, probGf);
        }
        hdrBc.writeBool(1, vp8ModeContexts[cnt[0]][0]); // not ZEROMV
        hdrBc.writeBool(1, vp8ModeContexts[cnt[1]][1]); // not NEAREST
        hdrBc.writeBool(1, vp8ModeContexts[cnt[2]][2]); // not NEAR
        hdrBc.writeBool(0, vp8ModeContexts[splitCnt][3]); // NEWMV (not SPLIT)

        final deltaRow = spec.mv.row - nearMvs[nearIndex].row;
        final deltaCol = spec.mv.col - nearMvs[nearIndex].col;
        writeMv(hdrBc, Mv(deltaRow, deltaCol), defaultMvContext);
      } else if (spec is InterNearestMvMbSpec || spec is InterNearMvMbSpec) {
        final bool wantNearest = spec is InterNearestMvMbSpec;
        final int rf = wantNearest
            ? (spec as InterNearestMvMbSpec).refFrame
            : (spec as InterNearMvMbSpec).refFrame;
        if (rf != refLast && rf != refGolden && rf != refAltref) {
          throw ArgumentError('Bad refFrame $rf in NEAREST/NEARMV spec');
        }

        final above = r > 0 ? miList[(r - 1) * mbCols + c] : offFrameMi;
        final left = c > 0 ? miList[r * mbCols + (c - 1)] : offFrameMi;
        final aboveLeft =
            (r > 0 && c > 0) ? miList[(r - 1) * mbCols + (c - 1)] : offFrameMi;
        findNearMvs(
          above: above,
          left: left,
          aboveLeft: aboveLeft,
          refFrame: rf,
          signBias: signBias,
          nearMvs: nearMvs,
          cnt: cnt,
        );

        final mbToLeftEdge = -((c * 16) << 3) - mvMarginEdge;
        final mbToRightEdge = (((mbCols - 1 - c) * 16) << 3) + mvMarginEdge;
        final mbToTopEdge = -((r * 16) << 3) - mvMarginEdge;
        final mbToBottomEdge = (((mbRows - 1 - r) * 16) << 3) + mvMarginEdge;

        if (cnt[3] > 0 && nearMvs[3].asInt == nearMvs[1].asInt) {
          cnt[1] += 1;
        }
        if (cnt[2] > cnt[1]) {
          final tc = cnt[1];
          cnt[1] = cnt[2];
          cnt[2] = tc;
          final tr = nearMvs[1].row;
          final tco = nearMvs[1].col;
          nearMvs[1].row = nearMvs[2].row;
          nearMvs[1].col = nearMvs[2].col;
          nearMvs[2].row = tr;
          nearMvs[2].col = tco;
        }
        final int candIdx = wantNearest ? 1 : 2;
        clampMv2(nearMvs[candIdx], mbToLeftEdge, mbToRightEdge, mbToTopEdge,
            mbToBottomEdge);
        mi.refFrame = rf;
        mi.yMode = wantNearest ? nearestMv : nearMv;
        mi.mv.row = nearMvs[candIdx].row;
        mi.mv.col = nearMvs[candIdx].col;

        encoded = precoded?.take(mbIdx, rf, mi.mv.row, mi.mv.col) ??
            encodeInterMb16x16(
              mv: Mv(mi.mv.row, mi.mv.col),
              ref: refFor(rf),
              srcY: srcY,
              srcYOff: yOff,
              srcYStride: srcYStride,
              srcU: srcU,
              srcUOff: uvOff,
              srcUStride: srcUvStride,
              srcV: srcV,
              srcVOff: uvOff,
              srcVStride: srcUvStride,
              dstY: reconY,
              dstYOff: yOff,
              dstYStride: yStride,
              dstU: reconU,
              dstUOff: uvOff,
              dstV: reconV,
              dstVOff: uvOff,
              dstUvStride: uvStride,
              mbCol: c,
              mbRow: r,
              qTables: mbQTables,
            );

        final canSkip = encoded.skipCoeff && !mi.is4x4;
        final wantSkip = mbNoCoeffSkip && canSkip;
        mi.skipCoeff = canSkip;
        if (mbNoCoeffSkip) {
          hdrBc.writeBool(wantSkip ? 1 : 0, probSkipFalse);
        }

        hdrBc.writeBool(1, probIntra); // inter
        if (rf == refLast) {
          hdrBc.writeBool(0, probLast);
        } else {
          hdrBc.writeBool(1, probLast);
          hdrBc.writeBool(rf == refGolden ? 0 : 1, probGf);
        }
        hdrBc.writeBool(1, vp8ModeContexts[cnt[0]][0]); // not ZEROMV
        if (wantNearest) {
          hdrBc.writeBool(0, vp8ModeContexts[cnt[1]][1]); // NEAREST
        } else {
          hdrBc.writeBool(1, vp8ModeContexts[cnt[1]][1]); // not NEAREST
          hdrBc.writeBool(0, vp8ModeContexts[cnt[2]][2]); // NEAR
        }
      } else {
        throw ArgumentError('Unknown InterMbSpec subtype: ${spec.runtimeType}');
      }

      for (var k = 0; k < 9; k++) {
        tctx.above[k] = aboveCtxRow[c * 9 + k];
      }
      // Token writing must be gated by the *bitstream* skip signal, not the
      // post-parse skipCoeff. The decoder only skips token parsing when the
      // mb_skip_coeff bit was emitted (mbNoCoeffSkip && canSkip).
      final bool wantSkipBitstream =
          mbNoCoeffSkip && encoded.skipCoeff && !mi.is4x4;
      if (wantSkipBitstream) {
        for (var k = 0; k < 9; k++) {
          tctx.above[k] = 0;
          tctx.left[k] = 0;
        }
      } else {
        tokenizeMbPacked(
          qcoeff: encoded.qcoeff,
          eobs: encoded.eobs,
          hasY2: encoded.hasY2,
          ctx: tctx,
          output: tokens,
        );
        rowEnd[r] = tokens.length;
      }
      for (var k = 0; k < 9; k++) {
        aboveCtxRow[c * 9 + k] = tctx.above[k];
      }
    }
  }

  if (filterLevel > 0) {
    applyEncoderLoopFilter(
      y: reconY,
      yStride: yStride,
      u: reconU,
      v: reconV,
      uvStride: uvStride,
      mbRows: mbRows,
      mbCols: mbCols,
      mi: miList,
      filterLevel: filterLevel,
      sharpness: sharpness,
      filterType: filterType,
      isKeyFrame: false,
    );
  }

  // Pack tokens into one BoolEncoder per partition (see encodeKeyframe).
  final numParts = 1 << log2NumTokenPartitions;
  if (numParts > mbRows) {
    throw ArgumentError(
        'log2NumTokenPartitions=$log2NumTokenPartitions requires mbRows>=$numParts (got $mbRows)');
  }
  // Rows with no tokenized MB end where the previous row did.
  for (var r = 1; r < mbRows; r++) {
    if (rowEnd[r] < rowEnd[r - 1]) rowEnd[r] = rowEnd[r - 1];
  }
  final partBytes = List<Uint8List>.generate(numParts, (p) {
    final bc = BoolEncoder();
    for (var r = p; r < mbRows; r += numParts) {
      packTokensPacked(bc, tokens.data, r == 0 ? 0 : rowEnd[r - 1], rowEnd[r],
          defaultCoefProbs);
    }
    return bc.finish();
  });

  final hdrBytes = hdrBc.finish();

  // ----- Assemble final bytes (no keyframe extension).
  final firstPartLen = hdrBytes.length;
  const version = 0;
  const showFrame = 1;
  const frameType = 1; // inter
  final tagVal =
      (firstPartLen << 5) | (showFrame << 4) | (version << 1) | frameType;
  final tag0 = tagVal & 0xff;
  final tag1 = (tagVal >> 8) & 0xff;
  final tag2 = (tagVal >> 16) & 0xff;

  final out = BytesBuilder(copy: false);
  out.add(<int>[tag0, tag1, tag2]);
  out.add(hdrBytes);
  for (var p = 0; p < numParts - 1; p++) {
    final s = partBytes[p].length;
    out.add(<int>[s & 0xff, (s >> 8) & 0xff, (s >> 16) & 0xff]);
  }
  for (final pb in partBytes) {
    out.add(pb);
  }
  out.add(Uint8List(8));

  return EncodedKeyframe(
    bytes: out.toBytes(),
    reconY: reconY,
    reconU: reconU,
    reconV: reconV,
    yStride: yStride,
    uvStride: uvStride,
  );
}
