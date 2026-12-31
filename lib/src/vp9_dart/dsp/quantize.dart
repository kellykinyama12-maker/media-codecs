// Quantizers: port of libvpx 1.16.0 vpx_dsp/quantize.c (vpx_quantize_b,
// vpx_quantize_b_32x32) and vp9/encoder/vp9_quantize.c (vp9_quantize_fp,
// vp9_quantize_fp_32x32, the quantizer tables of vp9_init_quantizer),
// 8-bit, bit-exact. Coefficient buffers are int16 (`tran_low_t`).

import 'dart:typed_data';

import '../tables.g.dart';

/// The per-plane quantizer parameters of `struct macroblock_plane` plus the
/// plane's dequantizer, as `[dc, ac]` pairs.
final class PlaneQuant {
  final Int32List zbin = Int32List(2);
  final Int32List round = Int32List(2);
  final Int32List quant = Int32List(2);
  final Int32List quantShift = Int32List(2);
  final Int32List roundFp = Int32List(2);
  final Int32List quantFp = Int32List(2);
  final Int32List dequant = Int32List(2);

  /// quant_thred[] (zbin squared).
  final Int32List quantThred = Int32List(2);
}

int _clamp16(int v) => v < -32768 ? -32768 : (v > 32767 ? 32767 : v);

/// vp9_quantize_fp_c. Returns the eob.
int vp9QuantizeFp(Int16List coeff, int cOff, int n, PlaneQuant p,
    Int16List qcoeff, int qOff, Int16List dqcoeff, int dqOff, Int16List scan) {
  var eob = -1;
  final round = p.roundFp, quant = p.quantFp, dequant = p.dequant;
  // The scan is a permutation of 0..n-1: every output is written.
  final r0 = round[0], q0 = quant[0], d0 = dequant[0];
  final r1 = round[1], q1 = quant[1], d1 = dequant[1];
  for (var i = 0; i < n; i++) {
    final rc = scan[i];
    final c = coeff[cOff + rc];
    final abs = c < 0 ? -c : c;
    int tmp;
    int q;
    if (rc == 0) {
      var t = abs + r0;
      if (t > 32767) t = 32767;
      tmp = (t * q0) >> 16;
      q = c < 0 ? -tmp : tmp;
      dqcoeff[dqOff + rc] = q * d0;
    } else {
      var t = abs + r1;
      if (t > 32767) t = 32767;
      tmp = (t * q1) >> 16;
      q = c < 0 ? -tmp : tmp;
      dqcoeff[dqOff + rc] = q * d1;
    }
    qcoeff[qOff + rc] = q;
    if (tmp != 0) eob = i;
  }
  return eob + 1;
}

/// vp9_quantize_fp_32x32_c. Returns the eob.
int vp9QuantizeFp32x32(Int16List coeff, int cOff, int n, PlaneQuant p,
    Int16List qcoeff, int qOff, Int16List dqcoeff, int dqOff, Int16List scan) {
  var eob = -1;
  qcoeff.fillRange(qOff, qOff + n, 0);
  dqcoeff.fillRange(dqOff, dqOff + n, 0);
  final round = p.roundFp, quant = p.quantFp, dequant = p.dequant;
  for (var i = 0; i < n; i++) {
    final rc = scan[i];
    final k = rc != 0 ? 1 : 0;
    final c = coeff[cOff + rc];
    var tmp = 0;
    var abs = c < 0 ? -c : c;
    if (abs >= (dequant[k] >> 2)) {
      abs += (round[k] + 1) >> 1;
      abs = _clamp16(abs);
      tmp = (abs * quant[k]) >> 15;
      final q = c < 0 ? -tmp : tmp;
      qcoeff[qOff + rc] = q;
      dqcoeff[dqOff + rc] = (q * dequant[k]) ~/ 2;
    }
    if (tmp != 0) eob = i;
  }
  return eob + 1;
}

/// vpx_quantize_b_c. Returns the eob.
int vpxQuantizeB(Int16List coeff, int cOff, int n, PlaneQuant p,
    Int16List qcoeff, int qOff, Int16List dqcoeff, int dqOff, Int16List scan) {
  var nonZeroCount = n, eob = -1;
  final zbin = p.zbin, round = p.round, quant = p.quant;
  final quantShift = p.quantShift, dequant = p.dequant;
  qcoeff.fillRange(qOff, qOff + n, 0);
  dqcoeff.fillRange(dqOff, dqOff + n, 0);
  for (var i = n - 1; i >= 0; i--) {
    final rc = scan[i];
    final k = rc != 0 ? 1 : 0;
    final c = coeff[cOff + rc];
    if (c < zbin[k] && c > -zbin[k]) {
      nonZeroCount--;
    } else {
      break;
    }
  }
  for (var i = 0; i < nonZeroCount; i++) {
    final rc = scan[i];
    final k = rc != 0 ? 1 : 0;
    final c = coeff[cOff + rc];
    final abs = c < 0 ? -c : c;
    if (abs >= zbin[k]) {
      var tmp = _clamp16(abs + round[k]);
      tmp = ((((tmp * quant[k]) >> 16) + tmp) * quantShift[k]) >> 16;
      final q = c < 0 ? -tmp : tmp;
      qcoeff[qOff + rc] = q;
      dqcoeff[dqOff + rc] = q * dequant[k];
      if (tmp != 0) eob = i;
    }
  }
  return eob + 1;
}

/// vpx_quantize_b_32x32_c. Returns the eob.
int vpxQuantizeB32x32(Int16List coeff, int cOff, PlaneQuant p, Int16List qcoeff,
    int qOff, Int16List dqcoeff, int dqOff, Int16List scan) {
  const n = 1024;
  final zbin0 = (p.zbin[0] + 1) >> 1, zbin1 = (p.zbin[1] + 1) >> 1;
  final round = p.round, quant = p.quant;
  final quantShift = p.quantShift, dequant = p.dequant;
  var eob = -1;
  qcoeff.fillRange(qOff, qOff + n, 0);
  dqcoeff.fillRange(dqOff, dqOff + n, 0);
  for (var i = 0; i < n; i++) {
    final rc = scan[i];
    final k = rc != 0 ? 1 : 0;
    final c = coeff[cOff + rc];
    final zb = k == 0 ? zbin0 : zbin1;
    if (!(c >= zb || c <= -zb)) continue;
    var abs = c < 0 ? -c : c;
    abs += (round[k] + 1) >> 1;
    abs = _clamp16(abs);
    final tmp = ((((abs * quant[k]) >> 16) + abs) * quantShift[k]) >> 15;
    final q = c < 0 ? -tmp : tmp;
    qcoeff[qOff + rc] = q;
    dqcoeff[dqOff + rc] = (q * dequant[k]) ~/ 2;
    if (tmp != 0) eob = i;
  }
  return eob + 1;
}

/// vp9_dc_quant (8-bit).
int vp9DcQuant(int qindex, int delta) {
  final q = qindex + delta;
  return dcQLookup[q < 0 ? 0 : (q > 255 ? 255 : q)];
}

/// vp9_ac_quant (8-bit).
int vp9AcQuant(int qindex, int delta) {
  final q = qindex + delta;
  return acQLookup[q < 0 ? 0 : (q > 255 ? 255 : q)];
}

/// `QUANTS` + `cpi->{y,uv}_dequant` (vp9_init_quantizer): `[q * 8 + i]`
/// with i = 0 for DC and i >= 1 for AC.
final class Vp9Quants {
  final yQuant = Int16List(256 * 8), yQuantShift = Int16List(256 * 8);
  final yZbin = Int16List(256 * 8), yRound = Int16List(256 * 8);
  final yQuantFp = Int16List(256 * 8), yRoundFp = Int16List(256 * 8);
  final uvQuant = Int16List(256 * 8), uvQuantShift = Int16List(256 * 8);
  final uvZbin = Int16List(256 * 8), uvRound = Int16List(256 * 8);
  final uvQuantFp = Int16List(256 * 8), uvRoundFp = Int16List(256 * 8);
  final yDequant = Int16List(256 * 8), uvDequant = Int16List(256 * 8);

  static int _msb(int n) => n.bitLength - 1;

  /// vp9_init_quantizer.
  void init(int yDcDeltaQ, int uvDcDeltaQ, int uvAcDeltaQ, int sharpness) {
    for (var q = 0; q < 256; q++) {
      final quant0 = vp9DcQuant(q, 0);
      var qzbinFactor = q == 0 ? 64 : (quant0 < 148 ? 84 : 80);
      var qroundingFactor = q == 0 ? 64 : 48;
      final sharpnessAdjustment = 16 * (7 - sharpness) ~/ 7;
      if (sharpness > 0 && q > 0) {
        qzbinFactor = 64 + sharpnessAdjustment;
        qroundingFactor = 64 - sharpnessAdjustment;
      }
      for (var i = 0; i < 2; ++i) {
        var qroundingFactorFp = i == 0 ? 48 : 42;
        if (q == 0) qroundingFactorFp = 64;
        if (sharpness > 0) qroundingFactorFp = 64 - sharpnessAdjustment;
        final k = q * 8 + i;
        void set(Int16List quant, Int16List shift, Int16List fp, Int16List rfp,
            Int16List zbin, Int16List round, Int16List deq, int qv) {
          final l = _msb(qv);
          final m = 1 + (1 << (16 + l)) ~/ qv;
          quant[k] = m - (1 << 16);
          shift[k] = 1 << (16 - l);
          fp[k] = (1 << 16) ~/ qv;
          rfp[k] = (qroundingFactorFp * qv) >> 7;
          zbin[k] = (qzbinFactor * qv + 64) >> 7;
          round[k] = (qroundingFactor * qv) >> 7;
          deq[k] = qv;
        }

        set(yQuant, yQuantShift, yQuantFp, yRoundFp, yZbin, yRound, yDequant,
            i == 0 ? vp9DcQuant(q, yDcDeltaQ) : vp9AcQuant(q, 0));
        set(
            uvQuant,
            uvQuantShift,
            uvQuantFp,
            uvRoundFp,
            uvZbin,
            uvRound,
            uvDequant,
            i == 0 ? vp9DcQuant(q, uvDcDeltaQ) : vp9AcQuant(q, uvAcDeltaQ));
      }
      for (var i = 2; i < 8; i++) {
        for (final t in [
          yQuant, yQuantFp, yRoundFp, yQuantShift, yZbin, yRound, yDequant, //
          uvQuant, uvQuantFp, uvRoundFp, uvQuantShift, uvZbin, uvRound,
          uvDequant,
        ]) {
          t[q * 8 + i] = t[q * 8 + 1];
        }
      }
    }
  }

  /// The plane parameters for [qindex] (vp9_init_plane_quantizers).
  void setPlane(PlaneQuant p, int qindex, bool uv) {
    for (var i = 0; i < 2; i++) {
      final k = qindex * 8 + i;
      p.quant[i] = (uv ? uvQuant : yQuant)[k];
      p.quantFp[i] = (uv ? uvQuantFp : yQuantFp)[k];
      p.roundFp[i] = (uv ? uvRoundFp : yRoundFp)[k];
      p.quantShift[i] = (uv ? uvQuantShift : yQuantShift)[k];
      p.zbin[i] = (uv ? uvZbin : yZbin)[k];
      p.round[i] = (uv ? uvRound : yRound)[k];
      p.dequant[i] = (uv ? uvDequant : yDequant)[k];
      p.quantThred[i] = p.zbin[i] * p.zbin[i];
    }
  }
}
