// P73 (foundational): rate of the per-MB `mb_no_coeff_skip` flag bit and
// a skip-vs-coded RD predicate. No wiring yet -- a later phase may use
// this to defer the skip decision until after tokenization so the
// encoder picks the lower-rdCost branch instead of relying purely on
// "all EOB == 0" (the current cheap heuristic in frame_writer.dart).
//
// Bit convention (libvpx): when mbNoCoeffSkip is on, each MB writes one
// bool with prob `probSkipFalse`. Bit = 1 -> skip (no residual tokens),
// bit = 0 -> coded (tokens follow). The name `probSkipFalse` is the
// libvpx convention: prob that the bit is FALSE (= 0 = coded).

import 'distortion.dart' show rdCost;
import 'mv_cost.dart' show boolBitCost;

/// Cost (1/256 bit) of writing one `mb_no_coeff_skip` flag.
int skipFlagBitCost(bool isSkip, int probSkipFalse) =>
    boolBitCost(isSkip ? 1 : 0, probSkipFalse);

/// True iff skipping yields a strictly lower Lagrangian cost than coding.
///
/// `skipSse`    : SSE of the reconstruction when residual is dropped
///                (i.e. recon = pred). Always >= `codedSse`.
/// `codedSse`   : SSE after tokens are quantized + reconstructed.
/// `codedRate`  : total token rate (1/256 bit) of the coded branch,
///                EXCLUDING the skip flag bit itself.
/// `rdMult`     : Lagrangian multiplier (units match `rdCost`).
/// `probSkipFalse`: skip-flag prob, [1,255].
bool preferSkip({
  required int skipSse,
  required int codedSse,
  required int codedRate,
  required int rdMult,
  required int probSkipFalse,
}) {
  final skipRate = skipFlagBitCost(true, probSkipFalse);
  final codedTotalRate = codedRate + skipFlagBitCost(false, probSkipFalse);
  final skipCost = rdCost(distortion: skipSse, rate: skipRate, rdMult: rdMult);
  final codedCost =
      rdCost(distortion: codedSse, rate: codedTotalRate, rdMult: rdMult);
  return skipCost < codedCost;
}
