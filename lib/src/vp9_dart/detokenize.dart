// Coefficient token decoding: port of libvpx 1.16.0
// vp9/decoder/vp9_detokenize.c (8-bit).

import 'dart:typed_data';

import 'bit_reader.dart';
import 'common.dart';
import 'tables.g.dart';

final Uint8List _tokenCache = Uint8List(32 * 32);

/// decode_coefs: reads one transform block's tokens into [dqcoeff]
/// (dequantised, at scan positions) and returns the eob.
int decodeCoefs(
    BoolReader r,
    Uint8List fc,
    FrameCounts? counts,
    int planeType,
    int ref,
    Int16List dqcoeff,
    int txSize,
    int dqDc,
    int dqAc,
    int ctx,
    Int16List scan,
    Int16List nb) {
  final maxEob = 16 << (txSize << 1);
  final probBase = fcCoefProbs + ((txSize * 2 + planeType) * 2 + ref) * 108;
  final countBase = ((txSize * 2 + planeType) * 2 + ref) * 36;
  final coefCounts = counts?.coef;
  final eobCounts = counts?.eobBranch;
  final bandTranslate = txSize == 0 ? coefbandTrans4x4 : coefbandTrans8x8plus;
  final dqShift = txSize == 3 ? 1 : 0;
  final tokenCache = _tokenCache;
  var dqv = dqDc;
  var c = 0;
  var bi = 0;

  while (c < maxEob) {
    var val = -1;
    var band = bandTranslate[bi++];
    var prob = probBase + (band * 6 + ctx) * 3;
    eobCounts?[countBase + band * 6 + ctx]++;
    if (r.read(fc[prob]) == 0) {
      coefCounts?[(countBase + band * 6 + ctx) * 4 + 3]++;
      break;
    }

    while (r.read(fc[prob + 1]) == 0) {
      coefCounts?[(countBase + band * 6 + ctx) * 4]++;
      dqv = dqAc;
      tokenCache[scan[c]] = 0;
      ++c;
      if (c >= maxEob) return c; // zero tokens at the end (no eob token)
      ctx = (1 + tokenCache[nb[2 * c]] + tokenCache[nb[2 * c + 1]]) >> 1;
      band = bandTranslate[bi++];
      prob = probBase + (band * 6 + ctx) * 3;
    }

    int v;
    if (r.read(fc[prob + 2]) != 0) {
      final p = (fc[prob + 2] - 1) * 8;
      final pf = pareto8Full;
      coefCounts?[(countBase + band * 6 + ctx) * 4 + 2]++;
      if (r.read(pf[p]) != 0) {
        if (r.read(pf[p + 3]) != 0) {
          tokenCache[scan[c]] = 5;
          if (r.read(pf[p + 5]) != 0) {
            if (r.read(pf[p + 7]) != 0) {
              val = 67 + _readCoeff(r, cat6Prob, 14);
            } else {
              val = 35 + _readCoeff(r, cat5Prob, 5);
            }
          } else if (r.read(pf[p + 6]) != 0) {
            val = 19 + _readCoeff(r, cat4Prob, 4);
          } else {
            val = 11 + _readCoeff(r, cat3Prob, 3);
          }
        } else {
          tokenCache[scan[c]] = 4;
          if (r.read(pf[p + 4]) != 0) {
            val = 7 + _readCoeff(r, cat2Prob, 2);
          } else {
            val = 5 + _readCoeff(r, cat1Prob, 1);
          }
        }
        v = ((val * dqv).toSigned(32)) >> dqShift;
      } else {
        if (r.read(pf[p + 1]) != 0) {
          tokenCache[scan[c]] = 3;
          v = ((3 + r.read(pf[p + 2])) * dqv) >> dqShift;
        } else {
          tokenCache[scan[c]] = 2;
          v = (2 * dqv) >> dqShift;
        }
      }
    } else {
      coefCounts?[(countBase + band * 6 + ctx) * 4 + 1]++;
      tokenCache[scan[c]] = 1;
      v = dqv >> dqShift;
    }
    // Int16List stores truncate like the (tran_low_t) cast.
    dqcoeff[scan[c]] = r.read(128) != 0 ? -v : v;
    ++c;
    ctx = (1 + tokenCache[nb[2 * c]] + tokenCache[nb[2 * c + 1]]) >> 1;
    dqv = dqAc;
  }
  return c;
}

int _readCoeff(BoolReader r, Uint8List probs, int n) {
  var val = 0;
  for (var i = 0; i < n; ++i) {
    val = (val << 1) | r.read(probs[i]);
  }
  return val;
}
