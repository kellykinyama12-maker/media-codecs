// Phase 80: per-block trellis quantization (vp8_optimize_b port).
//
// Pure-add foundational module. Given an already-quantized 4x4 block
// (qcoeff / dqcoeff / eob), the original DCT [coeff] reference, and a
// Lagrangian rate-distortion multiplier, walk a Viterbi trellis over
// the coefficient positions to decide -- per non-zero position --
// whether to keep the quantizer's output or decrement |q| by one (and
// possibly all the way to zero, shrinking the block's EOB).
//
// Direct port of `vp8_optimize_b` (libvpx/vp8/encoder/encodemb.c).
// Mutates [qcoeff] and [dqcoeff] in place; returns the new EOB and
// the updated above/left non-zero entropy context bits the caller
// should write into its per-MB context vectors.
//
// No wiring -- callers will land in a later phase behind an opt-in
// `useTrellisQuant` flag.

import 'dart:typed_data';

import '../entropy.dart' show kZigzag;
import 'dct_value_tokens.dart' show dctExtraForValue, dctTokenForValue;
import 'token_rate.dart' show tokenExtraSignCost, tokenTreeCost;
import 'token_tables.dart'
    show kCoefBands, kDctEobToken, kDctMaxValue, kPrevTokenClass, kZeroToken;

/// Per-plane RD multiplier applied on top of the frame `rdMult`.
/// Mirrors `plane_rd_mult[]` in encodemb.c (indexed by blockType).
const List<int> kPlaneRdMult = <int>[4, 16, 2, 4];

/// Result of [optimizeBlock]: the new EOB plus the entropy context
/// bits the caller should propagate (0 if the block is all zero, 1
/// otherwise -- matches libvpx's `*a = *l = (final_eob != !type)`).
class OptimizeBlockResult {
  final int eob;
  final int aboveCtx;
  final int leftCtx;
  const OptimizeBlockResult(this.eob, this.aboveCtx, this.leftCtx);
}

class _TokenState {
  int rate = 0;
  int error = 0;
  int next = 16;
  int tokenId = kDctEobToken;
  int qc = 0;
}

int _rdcost(int rdMult, int rdDiv, int rate, int error) =>
    ((128 + rate * rdMult) >> 8) + rdDiv * error;

int _rdtrunc(int rdMult, int rate) => (128 + rate * rdMult) & 0xFF;

/// Run Viterbi trellis quantization on one 4x4 block. Mirrors
/// `vp8_optimize_b`. [rdMult] should already include the frame
/// rdMult * `kPlaneRdMult[blockType]` * (intra ? 9/16 : 1) scaling.
OptimizeBlockResult optimizeBlock({
  required Int16List qcoeff,
  required int coeffOffset,
  required Int16List dqcoeff,
  required int dqcoeffOffset,
  required Int16List coeff,
  required int coeffStartOffset,
  required Int16List dequant,
  required int eob,
  required int blockType,
  required int abovePt,
  required int leftPt,
  required List<int> coefProbs,
  required int rdMult,
  required int rdDiv,
}) {
  final i0 = (blockType == 0) ? 1 : 0;

  // tokens[i][s] for i in [0..16], s in {0,1}. Sentinel at i = eob
  // (or 16 when eob==16 already).
  final tokens = List<List<_TokenState>>.generate(
    17,
    (_) => <_TokenState>[_TokenState(), _TokenState()],
  );

  // Initialise sentinel.
  final sentinel0 = tokens[eob][0];
  sentinel0
    ..rate = 0
    ..error = 0
    ..next = 16
    ..tokenId = kDctEobToken
    ..qc = 0;
  final sentinel1 = tokens[eob][1];
  sentinel1
    ..rate = 0
    ..error = 0
    ..next = 16
    ..tokenId = kDctEobToken
    ..qc = 0;

  var next = eob;

  for (var i = eob - 1; i >= i0; i--) {
    final rc = kZigzag[i];
    final x = qcoeff[coeffOffset + rc];

    if (x != 0) {
      final error0 = tokens[next][0].error;
      final error1 = tokens[next][1].error;
      var rate0 = tokens[next][0].rate;
      var rate1 = tokens[next][1].rate;
      final t0 = dctTokenForValue[x + kDctMaxValue];

      // ----- State 0: keep current value -----
      if (next < 16) {
        final band = kCoefBands[i + 1];
        final pt = kPrevTokenClass[t0];
        rate0 += tokenTreeCost(
          tokenId: tokens[next][0].tokenId,
          blockType: blockType,
          band: band,
          ctx: pt,
          skipEob: pt == 0,
          coefProbs: coefProbs,
        );
        rate1 += tokenTreeCost(
          tokenId: tokens[next][1].tokenId,
          blockType: blockType,
          band: band,
          ctx: pt,
          skipEob: pt == 0,
          coefProbs: coefProbs,
        );
      }
      var rdCost0 = _rdcost(rdMult, rdDiv, rate0, error0);
      var rdCost1 = _rdcost(rdMult, rdDiv, rate1, error1);
      if (rdCost0 == rdCost1) {
        rdCost0 = _rdtrunc(rdMult, rate0);
        rdCost1 = _rdtrunc(rdMult, rate1);
      }
      var best = (rdCost1 < rdCost0) ? 1 : 0;
      var baseBits = tokenExtraSignCost(t0, dctExtraForValue[x + kDctMaxValue]);
      final dx0 = dqcoeff[dqcoeffOffset + rc] - coeff[coeffStartOffset + rc];
      var d2 = dx0 * dx0;

      final t0State = tokens[i][0];
      t0State
        ..rate = baseBits + (best == 1 ? rate1 : rate0)
        ..error = d2 + (best == 1 ? error1 : error0)
        ..next = next
        ..tokenId = t0
        ..qc = x;
      final bestMask0Bit = best;

      // ----- State 1: try to decrement |x| by 1 -----
      rate0 = tokens[next][0].rate;
      rate1 = tokens[next][1].rate;

      final absX = x.abs();
      final absC = coeff[coeffStartOffset + rc].abs();
      final dq = dequant[rc];
      final shortcut = (absX * dq > absC) && (absX * dq < absC + dq);

      var xAlt = x;
      var sz = 0;
      if (shortcut) {
        sz = (x < 0) ? -1 : 0;
        xAlt = x - (2 * sz + 1);
      }

      int t0Alt;
      int t1Alt;
      if (xAlt == 0) {
        t0Alt =
            tokens[next][0].tokenId == kDctEobToken ? kDctEobToken : kZeroToken;
        t1Alt =
            tokens[next][1].tokenId == kDctEobToken ? kDctEobToken : kZeroToken;
      } else {
        t0Alt = dctTokenForValue[xAlt + kDctMaxValue];
        t1Alt = t0Alt;
      }

      if (next < 16) {
        final band = kCoefBands[i + 1];
        if (t0Alt != kDctEobToken) {
          final pt = kPrevTokenClass[t0Alt];
          rate0 += tokenTreeCost(
            tokenId: tokens[next][0].tokenId,
            blockType: blockType,
            band: band,
            ctx: pt,
            skipEob: pt == 0,
            coefProbs: coefProbs,
          );
        }
        if (t1Alt != kDctEobToken) {
          final pt = kPrevTokenClass[t1Alt];
          rate1 += tokenTreeCost(
            tokenId: tokens[next][1].tokenId,
            blockType: blockType,
            band: band,
            ctx: pt,
            skipEob: pt == 0,
            coefProbs: coefProbs,
          );
        }
      }

      rdCost0 = _rdcost(rdMult, rdDiv, rate0, error0);
      rdCost1 = _rdcost(rdMult, rdDiv, rate1, error1);
      if (rdCost0 == rdCost1) {
        rdCost0 = _rdtrunc(rdMult, rate0);
        rdCost1 = _rdtrunc(rdMult, rate1);
      }
      final bestAlt = (rdCost1 < rdCost0) ? 1 : 0;
      baseBits =
          tokenExtraSignCost(t0Alt, dctExtraForValue[xAlt + kDctMaxValue]);

      var dxAlt = dx0;
      if (shortcut) {
        dxAlt -= (dq + sz) ^ sz;
        d2 = dxAlt * dxAlt;
      }

      final t1State = tokens[i][1];
      t1State
        ..rate = baseBits + (bestAlt == 1 ? rate1 : rate0)
        ..error = d2 + (bestAlt == 1 ? error1 : error0)
        ..next = next
        ..tokenId = (bestAlt == 1) ? t1Alt : t0Alt
        ..qc = xAlt;
      final bestMask1Bit = bestAlt;

      // best_mask is consulted only during the final trace.
      _bestMask0[i] = bestMask0Bit;
      _bestMask1[i] = bestMask1Bit;

      next = i;
    } else {
      // Zero coefficient: no new trellis node, but cost-update the
      // current head's two states with the cost of writing a ZERO
      // token in band kCoefBands[i+1] (unless that state's token is
      // already EOB).
      final band = kCoefBands[i + 1];
      final hd0 = tokens[next][0];
      final hd1 = tokens[next][1];
      if (hd0.tokenId != kDctEobToken) {
        hd0.rate += tokenTreeCost(
          tokenId: hd0.tokenId,
          blockType: blockType,
          band: band,
          ctx: 0,
          skipEob: false,
          coefProbs: coefProbs,
        );
        hd0.tokenId = kZeroToken;
      }
      if (hd1.tokenId != kDctEobToken) {
        hd1.rate += tokenTreeCost(
          tokenId: hd1.tokenId,
          blockType: blockType,
          band: band,
          ctx: 0,
          skipEob: false,
          coefProbs: coefProbs,
        );
        hd1.tokenId = kZeroToken;
      }
    }
  }

  // ----- Pick the best head path -----
  // Post-loop the C uses `band = vp8_coef_bands[i + 1]` with i = i0-1,
  // i.e. kCoefBands[i0].
  final headBand = kCoefBands[i0];
  final pt = abovePt + leftPt;
  var rate0 = tokens[next][0].rate;
  var rate1 = tokens[next][1].rate;
  final error0 = tokens[next][0].error;
  final error1 = tokens[next][1].error;
  final t0Final = tokens[next][0].tokenId;
  final t1Final = tokens[next][1].tokenId;
  rate0 += tokenTreeCost(
    tokenId: t0Final,
    blockType: blockType,
    band: headBand,
    ctx: pt,
    skipEob: false,
    coefProbs: coefProbs,
  );
  rate1 += tokenTreeCost(
    tokenId: t1Final,
    blockType: blockType,
    band: headBand,
    ctx: pt,
    skipEob: false,
    coefProbs: coefProbs,
  );

  var rdCost0 = _rdcost(rdMult, rdDiv, rate0, error0);
  var rdCost1 = _rdcost(rdMult, rdDiv, rate1, error1);
  if (rdCost0 == rdCost1) {
    rdCost0 = _rdtrunc(rdMult, rate0);
    rdCost1 = _rdtrunc(rdMult, rate1);
  }
  var best = (rdCost1 < rdCost0) ? 1 : 0;

  // Trace the chosen path forward, writing qcoeff/dqcoeff.
  var finalEob = i0 - 1;
  var i = next;
  while (i < eob) {
    final x = tokens[i][best].qc;
    if (x != 0) finalEob = i;
    final rc = kZigzag[i];
    qcoeff[coeffOffset + rc] = x;
    dqcoeff[dqcoeffOffset + rc] = x * dequant[rc];
    final nxt = tokens[i][best].next;
    best = (best == 0 ? _bestMask0[i] : _bestMask1[i]);
    i = nxt;
  }
  finalEob++;

  // Make sure positions BETWEEN trellis nodes that were originally
  // non-zero but got skipped don't exist -- libvpx only writes at
  // trellis nodes and assumes intermediate positions stayed zero,
  // which they did (we never touched them). Same applies here.

  // Final context bits: 1 if final_eob != i0, else 0.
  final ctxBit = (finalEob != i0) ? 1 : 0;
  return OptimizeBlockResult(finalEob, ctxBit, ctxBit);
}

// Per-call scratch arrays. Module-private; optimizeBlock is not
// thread-safe -- callers must serialise (libvpx itself runs trellis
// per-MB on a single thread, so this matches the reference layout).
final List<int> _bestMask0 = List<int>.filled(16, 0);
final List<int> _bestMask1 = List<int>.filled(16, 0);
