// Pure-Dart port of libopus celt/rate.c + rate.h (v1.5.2): CELT bit
// allocation.
//
// Copyright (c) 2007-2009 Xiph.Org Foundation, 2007-2009 Timothy B.
// Terriberry. Written by Timothy B. Terriberry and Jean-Marc Valin.
// BSD 3-clause licence: LICENSES/opus.txt.

import 'dart:typed_data';

import 'entcode.dart';
import 'fixed.dart';
import 'modes.dart';

const int maxPseudo = 40;
const int logMaxPseudo = 6;
const int celtMaxPulses = 128;
const int maxFineBits = 8;
const int fineOffset = 21;
const int qthetaOffset = 4;
const int qthetaOffsetTwophase = 16;

const int _allocSteps = 6;

const List<int> _log2FracTable = [
  0, 8, 13, 16, 19, 21, 23, 24, 26, 27, 28, 29, 30, 31, 32, //
  32, 33, 34, 34, 35, 36, 36, 37, 37,
];

/// C `get_pulses`.
@pragma('vm:prefer-inline')
int getPulses(int i) => i < 8 ? i : (8 + (i & 7)) << ((i >> 3) - 1);

/// C `bits2pulses`.
int bits2pulses(CeltMode m, int band, int lm, int bits) {
  lm++;
  final cache = m.cache.index[lm * m.nbEBands + band];
  final cb = m.cache.bits;
  var lo = 0;
  var hi = cb[cache];
  bits--;
  for (var i = 0; i < logMaxPseudo; i++) {
    final mid = (lo + hi + 1) >> 1;
    if (cb[cache + mid] >= bits) {
      hi = mid;
    } else {
      lo = mid;
    }
  }
  return bits - (lo == 0 ? -1 : cb[cache + lo]) <= cb[cache + hi] - bits
      ? lo
      : hi;
}

/// C `pulses2bits`.
int pulses2bits(CeltMode m, int band, int lm, int pulses) {
  lm++;
  final cache = m.cache.index[lm * m.nbEBands + band];
  return pulses == 0 ? 0 : m.cache.bits[cache + pulses] + 1;
}

/// In/out scalars of [cltComputeAllocation] (C `int *intensity`,
/// `int *dual_stereo`, `opus_int32 *balance`).
class AllocResult {
  int intensity = 0;
  int dualStereo = 0;
  int balance = 0;
}

int _udiv(int n, int d) => s32(u32(n) ~/ d);

int _interpBits2pulses(
  CeltMode m,
  int start,
  int end,
  int skipStart,
  Int32List bits1,
  Int32List bits2,
  Int32List thresh,
  Int32List cap,
  int total,
  AllocResult out,
  int skipRsv,
  int intensityRsv,
  int dualStereoRsv,
  Int32List bits,
  Int32List ebits,
  Int32List finePriority,
  int c,
  int lm,
  EcCtx ec,
  bool encode,
  int prev,
  int signalBandwidth,
) {
  final eBands = m.eBands;
  final allocFloor = c << bitRes;
  final stereo = c > 1 ? 1 : 0;
  final logM = lm << bitRes;
  var lo = 0;
  var hi = 1 << _allocSteps;
  int psum;
  for (var i = 0; i < _allocSteps; i++) {
    final mid = (lo + hi) >> 1;
    psum = 0;
    var done = false;
    for (var j = end; j-- > start;) {
      final tmp = bits1[j] + ((mid * bits2[j]) >> _allocSteps);
      if (tmp >= thresh[j] || done) {
        done = true;
        psum += imin(tmp, cap[j]);
      } else if (tmp >= allocFloor) {
        psum += allocFloor;
      }
    }
    if (psum > total) {
      hi = mid;
    } else {
      lo = mid;
    }
  }
  psum = 0;
  var done = false;
  for (var j = end; j-- > start;) {
    var tmp = bits1[j] + ((lo * bits2[j]) >> _allocSteps);
    if (tmp < thresh[j] && !done) {
      tmp = tmp >= allocFloor ? allocFloor : 0;
    } else {
      done = true;
    }
    tmp = imin(tmp, cap[j]);
    bits[j] = tmp;
    psum += tmp;
  }
  int codedBands;
  for (codedBands = end; ; codedBands--) {
    final j = codedBands - 1;
    if (j <= skipStart) {
      total += skipRsv;
      break;
    }
    var left = total - psum;
    final percoeff = _udiv(left, eBands[codedBands] - eBands[start]);
    left -= (eBands[codedBands] - eBands[start]) * percoeff;
    final rem = imax(left - (eBands[j] - eBands[start]), 0);
    final bandWidth = eBands[codedBands] - eBands[j];
    var bandBits = bits[j] + percoeff * bandWidth + rem;
    if (bandBits >= imax(thresh[j], allocFloor + (1 << bitRes))) {
      if (encode) {
        final depthThreshold = codedBands > 17 ? (j < prev ? 7 : 9) : 0;
        final enc = ec as EcEnc;
        if (codedBands <= start + 2 ||
            (bandBits > ((depthThreshold * bandWidth << lm << bitRes) >> 4) &&
                j <= signalBandwidth)) {
          enc.bitLogp(1, 1);
          break;
        }
        enc.bitLogp(0, 1);
      } else if ((ec as EcDec).bitLogp(1) != 0) {
        break;
      }
      psum += 1 << bitRes;
      bandBits -= 1 << bitRes;
    }
    psum -= bits[j] + intensityRsv;
    if (intensityRsv > 0) intensityRsv = _log2FracTable[j - start];
    psum += intensityRsv;
    if (bandBits >= allocFloor) {
      psum += allocFloor;
      bits[j] = allocFloor;
    } else {
      bits[j] = 0;
    }
  }
  assert(codedBands > start);
  if (intensityRsv > 0) {
    if (encode) {
      out.intensity = imin(out.intensity, codedBands);
      (ec as EcEnc).uint(out.intensity - start, codedBands + 1 - start);
    } else {
      out.intensity = start + (ec as EcDec).uint(codedBands + 1 - start);
    }
  } else {
    out.intensity = 0;
  }
  if (out.intensity <= start) {
    total += dualStereoRsv;
    dualStereoRsv = 0;
  }
  if (dualStereoRsv > 0) {
    if (encode) {
      (ec as EcEnc).bitLogp(out.dualStereo, 1);
    } else {
      out.dualStereo = (ec as EcDec).bitLogp(1);
    }
  } else {
    out.dualStereo = 0;
  }
  var left = total - psum;
  final percoeff = _udiv(left, eBands[codedBands] - eBands[start]);
  left -= (eBands[codedBands] - eBands[start]) * percoeff;
  for (var j = start; j < codedBands; j++) {
    bits[j] += percoeff * (eBands[j + 1] - eBands[j]);
  }
  for (var j = start; j < codedBands; j++) {
    final tmp = imin(left, eBands[j + 1] - eBands[j]);
    bits[j] += tmp;
    left -= tmp;
  }
  var balance = 0;
  var j = start;
  for (; j < codedBands; j++) {
    final n0 = eBands[j + 1] - eBands[j];
    final n = n0 << lm;
    final bit = bits[j] + balance;
    int excess;
    if (n > 1) {
      excess = imax(bit - cap[j], 0);
      bits[j] = bit - excess;
      final den =
          c * n +
          ((c == 2 && n > 2 && out.dualStereo == 0 && j < out.intensity)
              ? 1
              : 0);
      final nClogN = den * (m.logN[j] + logM);
      var offset = (nClogN >> 1) - den * fineOffset;
      if (n == 2) offset += (den << bitRes) >> 2;
      if (bits[j] + offset < den * 2 << bitRes) {
        offset += nClogN >> 2;
      } else if (bits[j] + offset < den * 3 << bitRes) {
        offset += nClogN >> 3;
      }
      ebits[j] = imax(0, bits[j] + offset + (den << (bitRes - 1)));
      ebits[j] = _udiv(ebits[j], den) >> bitRes;
      if (c * ebits[j] > (bits[j] >> bitRes)) {
        ebits[j] = bits[j] >> stereo >> bitRes;
      }
      ebits[j] = imin(ebits[j], maxFineBits);
      finePriority[j] = ebits[j] * (den << bitRes) >= bits[j] + offset ? 1 : 0;
      bits[j] -= c * ebits[j] << bitRes;
    } else {
      excess = imax(0, bit - (c << bitRes));
      bits[j] = bit - excess;
      ebits[j] = 0;
      finePriority[j] = 1;
    }
    if (excess > 0) {
      final extraFine = imin(
        excess >> (stereo + bitRes),
        maxFineBits - ebits[j],
      );
      ebits[j] += extraFine;
      final extraBits = extraFine * c << bitRes;
      finePriority[j] = extraBits >= excess - balance ? 1 : 0;
      excess -= extraBits;
    }
    balance = excess;
  }
  out.balance = balance;
  for (; j < end; j++) {
    ebits[j] = bits[j] >> stereo >> bitRes;
    bits[j] = 0;
    finePriority[j] = ebits[j] < 1 ? 1 : 0;
  }
  return codedBands;
}

/// C `clt_compute_allocation`. [out] carries `intensity` / `dual_stereo` in
/// (encoder) and out, and `balance` out. Returns the number of coded bands.
int cltComputeAllocation(
  CeltMode m,
  int start,
  int end,
  Int32List offsets,
  Int32List cap,
  int allocTrim,
  AllocResult out,
  int total,
  Int32List pulses,
  Int32List ebits,
  Int32List finePriority,
  int c,
  int lm,
  EcCtx ec,
  bool encode,
  int prev,
  int signalBandwidth,
) {
  final eBands = m.eBands;
  total = imax(total, 0);
  final len = m.nbEBands;
  var skipStart = start;
  final skipRsv = total >= 1 << bitRes ? 1 << bitRes : 0;
  total -= skipRsv;
  var intensityRsv = 0, dualStereoRsv = 0;
  if (c == 2) {
    intensityRsv = _log2FracTable[end - start];
    if (intensityRsv > total) {
      intensityRsv = 0;
    } else {
      total -= intensityRsv;
      dualStereoRsv = total >= 1 << bitRes ? 1 << bitRes : 0;
      total -= dualStereoRsv;
    }
  }
  final bits1 = Int32List(len);
  final bits2 = Int32List(len);
  final thresh = Int32List(len);
  final trimOffset = Int32List(len);
  for (var j = start; j < end; j++) {
    final n = eBands[j + 1] - eBands[j];
    thresh[j] = imax(c << bitRes, (3 * n << lm << bitRes) >> 4);
    trimOffset[j] =
        (c * n * (allocTrim - 5 - lm) * (end - j - 1) * (1 << (lm + bitRes))) >>
        6;
    if (n << lm == 1) trimOffset[j] -= c << bitRes;
  }
  var lo = 1;
  var hi = m.nbAllocVectors - 1;
  do {
    var done = false;
    var psum = 0;
    final mid = (lo + hi) >> 1;
    for (var j = end; j-- > start;) {
      final n = eBands[j + 1] - eBands[j];
      var bitsj = (c * n * m.allocVectors[mid * len + j] << lm) >> 2;
      if (bitsj > 0) bitsj = imax(0, bitsj + trimOffset[j]);
      bitsj += offsets[j];
      if (bitsj >= thresh[j] || done) {
        done = true;
        psum += imin(bitsj, cap[j]);
      } else if (bitsj >= c << bitRes) {
        psum += c << bitRes;
      }
    }
    if (psum > total) {
      hi = mid - 1;
    } else {
      lo = mid + 1;
    }
  } while (lo <= hi);
  hi = lo--;
  for (var j = start; j < end; j++) {
    final n = eBands[j + 1] - eBands[j];
    var bits1j = (c * n * m.allocVectors[lo * len + j] << lm) >> 2;
    var bits2j = hi >= m.nbAllocVectors
        ? cap[j]
        : (c * n * m.allocVectors[hi * len + j] << lm) >> 2;
    if (bits1j > 0) bits1j = imax(0, bits1j + trimOffset[j]);
    if (bits2j > 0) bits2j = imax(0, bits2j + trimOffset[j]);
    if (lo > 0) bits1j += offsets[j];
    bits2j += offsets[j];
    if (offsets[j] > 0) skipStart = j;
    bits2j = imax(0, bits2j - bits1j);
    bits1[j] = bits1j;
    bits2[j] = bits2j;
  }
  return _interpBits2pulses(
    m,
    start,
    end,
    skipStart,
    bits1,
    bits2,
    thresh,
    cap,
    total,
    out,
    skipRsv,
    intensityRsv,
    dualStereoRsv,
    pulses,
    ebits,
    finePriority,
    c,
    lm,
    ec,
    encode,
    prev,
    signalBandwidth,
  );
}
