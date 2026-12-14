// Phase 61 foundation: rate-distortion constants keyed by base quantizer
// index. Mirrors libvpx's `vp8_initialize_rd_consts` (vp8/encoder/rdopt.c),
// minus the two-pass `next_iiratio` boost and the `zbin_over_quant`
// adjustment -- neither applies to this encoder yet.
//
// All RD mode-decision math in libvpx is `rdMult * R + 128*D` (where D
// is per-pixel SSE and R is the entropy-coded bit count for that
// candidate). Motion search uses `sadPerBit16` / `sadPerBit4` as a
// pre-scaled lambda so it can compare `SAD + sadPerBit * mvBitCost`
// directly against another candidate's SAD without re-multiplying.
//
// No behavioural wiring yet -- subsequent phases (P62+) consume these
// inside motion search and (later) the RD mode-decision loop.

import '../quant.dart' show dcQLookup;

/// Rate-distortion scalars derived from one base [qi] (0..127). Produced
/// by [computeRdConsts]. All fields are non-negative integers; units
/// match libvpx's `RDMULT` / `errorperbit` / `sad_per_bit16` /
/// `sad_per_bit4` so a port of any libvpx RD scoring expression drops
/// straight in.
class RdConsts {
  /// libvpx `RDMULT`. Used as `D * 128 + R * rdMult` in the full RD
  /// score for a mode candidate. Always >= 125 (libvpx floor).
  final int rdMult;

  /// libvpx `mb.errorperbit`. Per-bit SAD penalty for sub-pel motion
  /// search refinement. `max(1, rdMult ~/ 110)`.
  final int errorPerBit;

  /// libvpx `sad_per_bit16`. Per-bit SAD penalty applied to MB-level
  /// (16x16) integer motion search. `(rdMult + 64) >> 7` when
  /// `rdMult <= 1000`, else 0 (at high QI motion bits round to zero
  /// against the dominant SAD).
  final int sadPerBit16;

  /// libvpx `sad_per_bit4`. Per-bit SAD penalty applied to 4x4 sub-block
  /// motion search (SPLITMV). `(rdMult + 32) >> 6` when `rdMult <= 1000`,
  /// else 0.
  final int sadPerBit4;

  const RdConsts({
    required this.rdMult,
    required this.errorPerBit,
    required this.sadPerBit16,
    required this.sadPerBit4,
  });

  @override
  String toString() => 'RdConsts(rdMult: $rdMult, errorPerBit: $errorPerBit, '
      'sadPerBit16: $sadPerBit16, sadPerBit4: $sadPerBit4)';
}

/// Compute [RdConsts] for the given base quantizer index [qi] (0..127).
/// Mirrors `vp8_initialize_rd_consts` minus the two-pass / zbin-OQ
/// adjustments that don't apply to this encoder.
RdConsts computeRdConsts(int qi) {
  if (qi < 0 || qi > 127) {
    throw ArgumentError('computeRdConsts: qi must be in [0,127] (got $qi)');
  }
  final qValue = dcQLookup[qi];
  // libvpx caps the effective Q for RD scaling at 160 (purely an empirical
  // tuning constant; values above this would over-weight the rate term).
  final cappedQ = qValue < 160 ? qValue : 160;
  // RDMULT = round(2.80 * cappedQ^2). Use integer math: 2.80 * 100 = 280,
  // then divide back by 100 with rounding to match the C `(int)(2.80 * x)`
  // cast semantics for non-negative doubles.
  // The C code is `(int)(rdconst * (capped_q * capped_q))` -- which
  // truncates toward zero. capped_q*capped_q is non-negative, so that's a
  // floor. Match it exactly.
  final sq = cappedQ * cappedQ;
  var rdMult = (280 * sq) ~/ 100; // floor(2.80 * sq)
  if (rdMult < 125) rdMult = 125; // libvpx floor

  // errorperbit = max(1, rdMult / 110).
  var errorPerBit = rdMult ~/ 110;
  if (errorPerBit == 0) errorPerBit = 1;

  final int sadPerBit16;
  final int sadPerBit4;
  if (rdMult > 1000) {
    sadPerBit16 = 0;
    sadPerBit4 = 0;
  } else {
    sadPerBit16 = (rdMult + 64) >> 7;
    sadPerBit4 = (rdMult + 32) >> 6;
  }

  return RdConsts(
    rdMult: rdMult,
    errorPerBit: errorPerBit,
    sadPerBit16: sadPerBit16,
    sadPerBit4: sadPerBit4,
  );
}
