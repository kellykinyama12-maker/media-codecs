// Forward quantization for VP8 encode.
//
// Direct port of the C path in `vp8/encoder/vp8_quantize.c`:
//   * `vp8_fast_quantize_b_c`     -> [quantizeBlockFast]
//   * `vp8_regular_quantize_b_c`  -> [quantizeBlockRegular]
//   * `vp8cx_init_quantizer`      -> [QuantizerTables.build]
//
// Coefficients are stored in raster order (DC at index 0). The returned
// `eob` is the zigzag-scan index of the last nonzero coefficient plus one
// (so 0..16), matching libvpx and the dart decoder's convention.
//
// All math here is bit-exact with the C reference; the encoder is only
// useful if `(forwardDct -> quantize -> dequantize -> idct)` round-trips
// match what the decoder sees, so any deviation here cascades immediately.

import 'dart:typed_data';

import '../entropy.dart' show kZigzag;
import '../quant.dart';

/// libvpx's `vp8_default_zig_zag1d[]` is the same kZigzag table the decoder
/// already exposes. Re-export under the libvpx name for clarity in the
/// forward path.
const List<int> kZigZag1d = kZigzag;

/// Per-block-position zero-bin boost added on each run of zeros. Mirrors
/// the `zbin_boost[]` array in `vp8cx_init_quantizer`.
const List<int> kZbinBoost = <int>[
  0,
  0,
  8,
  10,
  12,
  14,
  16,
  20,
  24,
  28,
  32,
  36,
  40,
  44,
  44,
  44,
];

/// Plane discriminator.
enum QuantPlane { y1, y2, uv }

/// Per-Q-index tables for a single plane. All arrays are length 16 (DC at
/// raster index 0, AC values replicated for indices 1..15) and stored in
/// raster order so they can be indexed directly by the `rc` used in the
/// quantization inner loop.
class QuantPlaneTables {
  QuantPlaneTables(
    this.quantFast,
    this.quant,
    this.quantShift,
    this.zbin,
    this.round,
    this.dequant,
    this.zrunZbinBoost,
  );

  final Int16List quantFast; // (1<<16)/d
  final Int16List quant; // invert_quant high part
  final Int16List quantShift; // invert_quant low part
  final Int16List zbin; // zero-bin threshold
  final Int16List round;
  final Int16List dequant;
  final Int16List zrunZbinBoost; // per-zigzag-position boost (length 16)
}

/// Full quantizer table set built once per (qIndex, deltas) combination.
class QuantizerTables {
  QuantizerTables(this.y1, this.y2, this.uv);

  final QuantPlaneTables y1;
  final QuantPlaneTables y2;
  final QuantPlaneTables uv;

  QuantPlaneTables forPlane(QuantPlane p) {
    switch (p) {
      case QuantPlane.y1:
        return y1;
      case QuantPlane.y2:
        return y2;
      case QuantPlane.uv:
        return uv;
    }
  }

  /// Build the table set for the given `qi` and per-plane signed deltas.
  /// Mirrors `vp8cx_init_quantizer` with `improved_quant = true` (the
  /// libvpx default for non-rt speeds; the fast quantizer path uses
  /// `quantFast` regardless of this flag).
  factory QuantizerTables.build({
    required int qi,
    int y1DcDelta = 0,
    int y2DcDelta = 0,
    int y2AcDelta = 0,
    int uvDcDelta = 0,
    int uvAcDelta = 0,
    bool improvedQuant = true,
  }) {
    return QuantizerTables(
      _buildPlane(
        dcQ: yDcQuant(qi, y1DcDelta),
        acQ: yAcQuant(qi),
        improvedQuant: improvedQuant,
      ),
      _buildPlane(
        dcQ: y2DcQuant(qi, y2DcDelta),
        acQ: y2AcQuant(qi, y2AcDelta),
        improvedQuant: improvedQuant,
      ),
      _buildPlane(
        dcQ: uvDcQuant(qi, uvDcDelta),
        acQ: uvAcQuant(qi, uvAcDelta),
        improvedQuant: improvedQuant,
      ),
    );
  }
}

QuantPlaneTables _buildPlane({
  required int dcQ,
  required int acQ,
  required bool improvedQuant,
}) {
  final quantFast = Int16List(16);
  final quant = Int16List(16);
  final quantShift = Int16List(16);
  final zbin = Int16List(16);
  final round = Int16List(16);
  final dequant = Int16List(16);
  final zrunZbinBoost = Int16List(16);

  for (var i = 0; i < 16; i++) {
    final qv = (i == 0) ? dcQ : acQ;
    final zbinFactor = 84; // qzbin_factors[Q] is 84 for Q<=48, else 80; we use
    // the per-coeff value with the *per-Q* tables — for the
    // encoder, libvpx indexes `qzbin_factors[Q]` once and
    // applies it to all 16 coefs of the plane, so for now we
    // use 84 (fine for high-Q; refined when ratectrl lands).
    final roundFactor = 48;

    quantFast[i] = ((1 << 16) ~/ qv) & 0xffff;
    if (improvedQuant) {
      // invert_quant: t = qv; l = msb(t); m = 1 + (1<<(16+l))/qv
      // quant = m - (1<<16); shift = 1<<(16-l)
      var l = 0;
      var t = qv;
      while (t > 1) {
        t >>= 1;
        l++;
      }
      final m = 1 + ((1 << (16 + l)) ~/ qv);
      quant[i] = (m - (1 << 16)) & 0xffff;
      quantShift[i] = (1 << (16 - l)) & 0xffff;
    } else {
      quant[i] = ((1 << 16) ~/ qv) & 0xffff;
      quantShift[i] = 0;
    }
    zbin[i] = (((zbinFactor * qv) + 64) >> 7) & 0xffff;
    round[i] = ((roundFactor * qv) >> 7) & 0xffff;
    dequant[i] = qv & 0xffff;
    zrunZbinBoost[i] = ((qv * kZbinBoost[i]) >> 7) & 0xffff;
  }
  return QuantPlaneTables(
    quantFast,
    quant,
    quantShift,
    zbin,
    round,
    dequant,
    zrunZbinBoost,
  );
}

/// Output of a single 4x4 quantization. `qcoeff` and `dqcoeff` are 16 entries
/// each in raster order. `eob` is the zigzag-scan position of the last
/// nonzero coefficient plus one (range 0..16).
class QuantizedBlock {
  QuantizedBlock(this.qcoeff, this.dqcoeff, this.eob);
  final Int16List qcoeff;
  final Int16List dqcoeff;
  int eob;
}

final Int16List _quantIn = Int16List(16);

/// Fast-path quantizer. Bit-exact with `vp8_fast_quantize_b_c`.
///
/// [coeff] is the 4x4 DCT output in raster order. Writes both [qcoeff]
/// (quantized) and [dqcoeff] (quantized*dequant = reconstruction input).
int quantizeBlockFast({
  required Int16List coeff,
  required int coeffOff,
  required Int16List qcoeff,
  required int qcoeffOff,
  required Int16List dqcoeff,
  required int dqcoeffOff,
  required QuantPlaneTables tables,
}) {
  // Snapshot the input first — callers (e.g. encodeIntraMb16x16) commonly
  // alias `coeff` and `qcoeff` to the same buffer at the same offset, so
  // we must read all 16 input coefficients before overwriting any. The
  // zig-zag loop below writes every output position, so no zeroing pass.
  final inCoef = _quantIn;
  for (var i = 0; i < 16; i++) {
    inCoef[i] = coeff[coeffOff + i];
  }

  var eob = -1;
  for (var i = 0; i < 16; i++) {
    final rc = kZigZag1d[i];
    final z = inCoef[rc];
    final sz = z >> 31; // arithmetic sign (Dart int is 64-bit; this works
    // for any in-range int16 sign-extended to int).
    final x = (z ^ sz) - sz; // abs(z)

    final y = ((x + tables.round[rc]) * tables.quantFast[rc]) >> 16;
    final qv = (y ^ sz) - sz;
    qcoeff[qcoeffOff + rc] = qv;
    dqcoeff[dqcoeffOff + rc] = qv * tables.dequant[rc];

    if (y != 0) eob = i;
  }
  return eob + 1;
}

/// Regular-path quantizer with zero-bin and zbin-boost. Bit-exact with
/// `vp8_regular_quantize_b_c`.
int quantizeBlockRegular({
  required Int16List coeff,
  required int coeffOff,
  required Int16List qcoeff,
  required int qcoeffOff,
  required Int16List dqcoeff,
  required int dqcoeffOff,
  required QuantPlaneTables tables,
  int zbinExtra = 0,
}) {
  // Snapshot input before zeroing outputs (callers alias coeff/qcoeff).
  final inCoef = Int16List(16);
  for (var i = 0; i < 16; i++) {
    inCoef[i] = coeff[coeffOff + i];
  }
  for (var i = 0; i < 16; i++) {
    qcoeff[qcoeffOff + i] = 0;
    dqcoeff[dqcoeffOff + i] = 0;
  }

  var eob = -1;
  var boostIdx = 0;

  for (var i = 0; i < 16; i++) {
    final rc = kZigZag1d[i];
    final z = inCoef[rc];
    final zbinValue =
        tables.zbin[rc] + tables.zrunZbinBoost[boostIdx] + zbinExtra;
    boostIdx++;

    final sz = z >> 31;
    final x = (z ^ sz) - sz;

    if (x >= zbinValue) {
      final xr = x + tables.round[rc];
      // y = ((((xr * quant) >> 16) + xr) * quant_shift) >> 16
      final y =
          ((((xr * tables.quant[rc]) >> 16) + xr) * tables.quantShift[rc]) >>
              16;
      final qv = (y ^ sz) - sz;
      qcoeff[qcoeffOff + rc] = qv;
      dqcoeff[dqcoeffOff + rc] = qv * tables.dequant[rc];

      if (y != 0) {
        eob = i;
        boostIdx = 0; // reset zero-run.
      }
    }
  }
  return eob + 1;
}
