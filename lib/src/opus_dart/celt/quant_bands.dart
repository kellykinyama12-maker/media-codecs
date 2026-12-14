// Pure-Dart port of libopus celt/quant_bands.c (v1.5.2, FIXED_POINT): band
// energy quantisation.
//
// Copyright (c) 2007-2008 CSIRO, 2007-2009 Xiph.Org Foundation.
// Written by Jean-Marc Valin. BSD 3-clause licence: LICENSES/opus.txt.

import 'dart:typed_data';

import 'entcode.dart';
import 'fixed.dart';
import 'laplace.dart';
import 'mathops.dart';
import 'modes.dart';
import 'rate.dart';
import 'tables_quant_bands.dart';

export 'tables_quant_bands.dart' show eMeans;

const List<int> _predCoef = [29440, 26112, 21248, 16384];
const List<int> _betaCoef = [30147, 22282, 12124, 6554];
const int _betaIntra = 4915;
const List<int> _smallEnergyIcdf = [2, 1, 0];

/// Offset of C `e_prob_model[lm][intra]` in [eProbModel].
int _probModel(int lm, int intra) => (lm * 2 + intra) * 42;

int _lossDistortion(
  Int16List eBands,
  Int16List oldEBands,
  int start,
  int end,
  int len,
  int c,
) {
  var dist = 0;
  for (var ch = 0; ch < c; ch++) {
    for (var i = start; i < end; i++) {
      final d = SUB16(eBands[i + ch * len] >> 3, oldEBands[i + ch * len] >> 3);
      dist = MAC16_16(dist, d, d);
    }
  }
  return imin(200, dist >> (2 * dbShift - 6));
}

int _quantCoarseEnergyImpl(
  CeltMode m,
  int start,
  int end,
  Int16List eBands,
  Int16List oldEBands,
  int budget,
  int tell,
  int probModel,
  Int16List error,
  EcEnc enc,
  int c,
  int lm,
  int intra,
  int maxDecay,
  bool lfe,
) {
  var badness = 0;
  final prev = [0, 0];
  if (tell + 3 <= budget) enc.bitLogp(intra, 3);
  final int coef, beta;
  if (intra != 0) {
    coef = 0;
    beta = _betaIntra;
  } else {
    beta = _betaCoef[lm];
    coef = _predCoef[lm];
  }
  final nb = m.nbEBands;
  for (var i = start; i < end; i++) {
    for (var ch = 0; ch < c; ch++) {
      final x = eBands[i + ch * nb];
      final oldE = imax(-9216, oldEBands[i + ch * nb]);
      final f = SHL32(x, 7) - PSHR32(MULT16_16(coef, oldE), 8) - prev[ch];
      var qi = (f + 65536) >> (dbShift + 7);
      final decayBound = s16(imax(-28672, oldEBands[i + ch * nb] - maxDecay));
      if (qi < 0 && x < decayBound) {
        qi += SUB16(decayBound, x) >> dbShift;
        if (qi > 0) qi = 0;
      }
      final qi0 = qi;
      tell = enc.tell();
      final bitsLeft = budget - tell - 3 * c * (end - i);
      if (i != start && bitsLeft < 30) {
        if (bitsLeft < 24) qi = imin(1, qi);
        if (bitsLeft < 16) qi = imax(-1, qi);
      }
      if (lfe && i >= 2) qi = imin(qi, 0);
      if (budget - tell >= 15) {
        final pi = probModel + 2 * imin(i, 20);
        qi = ecLaplaceEncode(
          enc,
          qi,
          eProbModel[pi] << 7,
          eProbModel[pi + 1] << 6,
        );
      } else if (budget - tell >= 2) {
        qi = imax(-1, imin(qi, 1));
        enc.icdf(2 * qi ^ (qi < 0 ? -1 : 0), _smallEnergyIcdf, 2);
      } else if (budget - tell >= 1) {
        qi = imin(0, qi);
        enc.bitLogp(-qi, 1);
      } else {
        qi = -1;
      }
      error[i + ch * nb] = PSHR32(f, 7) - SHL16(qi, dbShift);
      badness += (qi0 - qi).abs();
      final q = SHL32(qi, dbShift);
      var tmp = PSHR32(MULT16_16(coef, oldE), 8) + prev[ch] + SHL32(q, 7);
      tmp = imax(-3670016, tmp);
      oldEBands[i + ch * nb] = PSHR32(tmp, 7);
      prev[ch] = prev[ch] + SHL32(q, 7) - MULT16_16(beta, PSHR32(q, 8));
    }
  }
  return lfe ? 0 : badness;
}

/// C `quant_coarse_energy`. Returns the updated `*delayedIntra`.
int quantCoarseEnergy(
  CeltMode m,
  int start,
  int end,
  int effEnd,
  Int16List eBands,
  Int16List oldEBands,
  int budget,
  Int16List error,
  EcEnc enc,
  int c,
  int lm,
  int nbAvailableBytes,
  bool forceIntra,
  int delayedIntra,
  bool twoPass,
  int lossRate,
  bool lfe,
) {
  var intra =
      forceIntra ||
      (!twoPass &&
          delayedIntra > 2 * c * (end - start) &&
          nbAvailableBytes > (end - start) * c);
  final intraBias = s32(
    u32(u32(budget * delayedIntra) * lossRate) ~/ (c * 512),
  );
  final newDistortion = _lossDistortion(
    eBands,
    oldEBands,
    start,
    effEnd,
    m.nbEBands,
    c,
  );
  final tell = enc.tell();
  if (tell + 3 > budget) twoPass = intra = false;
  var maxDecay = 16384;
  if (end - start > 10) {
    maxDecay = s16(imin(maxDecay, SHL32(nbAvailableBytes, dbShift - 3)));
  }
  if (lfe) maxDecay = 3072;
  final encStartState = enc.snapshot();
  final n = c * m.nbEBands;
  final oldEBandsIntra = Int16List(n)..setRange(0, n, oldEBands);
  final errorIntra = Int16List(n);
  var badness1 = 0;
  if (twoPass || intra) {
    badness1 = _quantCoarseEnergyImpl(
      m,
      start,
      end,
      eBands,
      oldEBandsIntra,
      budget,
      tell,
      _probModel(lm, 1),
      errorIntra,
      enc,
      c,
      lm,
      1,
      maxDecay,
      lfe,
    );
  }
  if (!intra) {
    final tellIntra = enc.tellFrac();
    final encIntraState = enc.snapshot();
    final nstartBytes = encStartState.rangeBytes;
    final nintraBytes = encIntraState.rangeBytes;
    final intraBuf = encIntraState.bufOffset + nstartBytes;
    final saved = enc.buf.sublist(
      intraBuf,
      intraBuf + nintraBytes - nstartBytes,
    );
    enc.restore(encStartState);
    final badness2 = _quantCoarseEnergyImpl(
      m,
      start,
      end,
      eBands,
      oldEBands,
      budget,
      tell,
      _probModel(lm, 0),
      error,
      enc,
      c,
      lm,
      0,
      maxDecay,
      lfe,
    );
    if (twoPass &&
        (badness1 < badness2 ||
            (badness1 == badness2 && enc.tellFrac() + intraBias > tellIntra))) {
      enc.restore(encIntraState);
      enc.buf.setRange(intraBuf, intraBuf + saved.length, saved);
      oldEBands.setRange(0, n, oldEBandsIntra);
      error.setRange(0, n, errorIntra);
      intra = true;
    }
  } else {
    oldEBands.setRange(0, n, oldEBandsIntra);
    error.setRange(0, n, errorIntra);
  }
  if (intra) return newDistortion;
  return MULT16_32_Q15(
        MULT16_16_Q15(_predCoef[lm], _predCoef[lm]),
        delayedIntra,
      ) +
      newDistortion;
}

/// C `quant_fine_energy`.
void quantFineEnergy(
  CeltMode m,
  int start,
  int end,
  Int16List oldEBands,
  Int16List error,
  Int32List fineQuant,
  EcEnc enc,
  int c,
) {
  final nb = m.nbEBands;
  for (var i = start; i < end; i++) {
    final frac = 1 << fineQuant[i];
    if (fineQuant[i] <= 0) continue;
    for (var ch = 0; ch < c; ch++) {
      var q2 = (error[i + ch * nb] + 512) >> (dbShift - fineQuant[i]);
      if (q2 > frac - 1) q2 = frac - 1;
      if (q2 < 0) q2 = 0;
      enc.bits(q2, fineQuant[i]);
      final offset = SUB16((SHL32(q2, dbShift) + 512) >> fineQuant[i], 512);
      oldEBands[i + ch * nb] += offset;
      error[i + ch * nb] -= offset;
    }
  }
}

/// C `quant_energy_finalise`.
void quantEnergyFinalise(
  CeltMode m,
  int start,
  int end,
  Int16List oldEBands,
  Int16List error,
  Int32List fineQuant,
  Int32List finePriority,
  int bitsLeft,
  EcEnc enc,
  int c,
) {
  final nb = m.nbEBands;
  for (var prio = 0; prio < 2; prio++) {
    for (var i = start; i < end && bitsLeft >= c; i++) {
      if (fineQuant[i] >= maxFineBits || finePriority[i] != prio) continue;
      for (var ch = 0; ch < c; ch++) {
        final q2 = error[i + ch * nb] < 0 ? 0 : 1;
        enc.bits(q2, 1);
        final offset = (SHL16(q2, dbShift) - 512) >> (fineQuant[i] + 1);
        oldEBands[i + ch * nb] += offset;
        error[i + ch * nb] -= offset;
        bitsLeft--;
      }
    }
  }
}

/// C `unquant_coarse_energy`.
void unquantCoarseEnergy(
  CeltMode m,
  int start,
  int end,
  Int16List oldEBands,
  int intra,
  EcDec dec,
  int c,
  int lm,
) {
  final probModel = _probModel(lm, intra);
  final prev = [0, 0];
  final int coef, beta;
  if (intra != 0) {
    coef = 0;
    beta = _betaIntra;
  } else {
    beta = _betaCoef[lm];
    coef = _predCoef[lm];
  }
  final budget = dec.storage * 8;
  final nb = m.nbEBands;
  for (var i = start; i < end; i++) {
    for (var ch = 0; ch < c; ch++) {
      final tell = dec.tell();
      int qi;
      if (budget - tell >= 15) {
        final pi = probModel + 2 * imin(i, 20);
        qi = ecLaplaceDecode(dec, eProbModel[pi] << 7, eProbModel[pi + 1] << 6);
      } else if (budget - tell >= 2) {
        qi = dec.icdf(_smallEnergyIcdf, 2);
        qi = (qi >> 1) ^ -(qi & 1);
      } else if (budget - tell >= 1) {
        qi = -dec.bitLogp(1);
      } else {
        qi = -1;
      }
      final q = SHL32(qi, dbShift);
      final idx = i + ch * nb;
      oldEBands[idx] = imax(-9216, oldEBands[idx]);
      var tmp =
          PSHR32(MULT16_16(coef, oldEBands[idx]), 8) + prev[ch] + SHL32(q, 7);
      tmp = imax(-3670016, tmp);
      oldEBands[idx] = PSHR32(tmp, 7);
      prev[ch] = prev[ch] + SHL32(q, 7) - MULT16_16(beta, PSHR32(q, 8));
    }
  }
}

/// C `unquant_fine_energy`.
void unquantFineEnergy(
  CeltMode m,
  int start,
  int end,
  Int16List oldEBands,
  Int32List fineQuant,
  EcDec dec,
  int c,
) {
  final nb = m.nbEBands;
  for (var i = start; i < end; i++) {
    if (fineQuant[i] <= 0) continue;
    for (var ch = 0; ch < c; ch++) {
      final q2 = dec.bits(fineQuant[i]);
      final offset = SUB16((SHL32(q2, dbShift) + 512) >> fineQuant[i], 512);
      oldEBands[i + ch * nb] += offset;
    }
  }
}

/// C `unquant_energy_finalise`.
void unquantEnergyFinalise(
  CeltMode m,
  int start,
  int end,
  Int16List oldEBands,
  Int32List fineQuant,
  Int32List finePriority,
  int bitsLeft,
  EcDec dec,
  int c,
) {
  final nb = m.nbEBands;
  for (var prio = 0; prio < 2; prio++) {
    for (var i = start; i < end && bitsLeft >= c; i++) {
      if (fineQuant[i] >= maxFineBits || finePriority[i] != prio) continue;
      for (var ch = 0; ch < c; ch++) {
        final q2 = dec.bits(1);
        final offset = (SHL16(q2, dbShift) - 512) >> (fineQuant[i] + 1);
        oldEBands[i + ch * nb] += offset;
        bitsLeft--;
      }
    }
  }
}

/// C `amp2Log2`.
void amp2Log2(
  CeltMode m,
  int effEnd,
  int end,
  Int32List bandE,
  Int16List bandLogE,
  int c,
) {
  final nb = m.nbEBands;
  for (var ch = 0; ch < c; ch++) {
    for (var i = 0; i < effEnd; i++) {
      bandLogE[i + ch * nb] =
          celtLog2(bandE[i + ch * nb]) - SHL16(eMeans[i], 6) + 2048;
    }
    for (var i = effEnd; i < end; i++) {
      bandLogE[ch * nb + i] = -14336;
    }
  }
}
