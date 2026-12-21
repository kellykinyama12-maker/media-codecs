part of '../encoder.dart';

// Quantization: port of vp8/encoder/vp8_quantize.c and the dequantizer
// lookups of vp8/common/quant_common.c.

int _qclamp(int q) => q < 0 ? 0 : (q > 127 ? 127 : q);

int _vp8DcQuant(int q, int delta) => dcQLookup[_qclamp(q + delta)];
int _vp8Dc2Quant(int q, int delta) => dcQLookup[_qclamp(q + delta)] * 2;
int _vp8DcUvQuant(int q, int delta) {
  final r = dcQLookup[_qclamp(q + delta)];
  return r > 132 ? 132 : r;
}

int _vp8AcYQuant(int q) => acQLookup[_qclamp(q)];
int _vp8Ac2Quant(int q, int delta) {
  // For all x in [0..284], x*155/100 is bitwise equal to (x*101581) >> 16.
  final r = (acQLookup[_qclamp(q + delta)] * 101581) >> 16;
  return r < 8 ? 8 : r;
}

int _vp8AcUvQuant(int q, int delta) => acQLookup[_qclamp(q + delta)];

const List<int> _zigzag = [
  0,
  1,
  4,
  8,
  5,
  2,
  3,
  6,
  9,
  12,
  13,
  10,
  7,
  11,
  14,
  15
];

const List<int> _zbinBoostInit = [
  0, 0, 8, 10, 12, 14, 16, 20, 24, 28, 32, 36, 40, 44, 44, 44, //
];

int _getMsb(int n) => n.bitLength - 1;

extension _Quantize on _Enc {
  static void _invertQuant(
      int improved, Int16List quant, Int16List shift, int idx, int d) {
    if (improved != 0) {
      final l = _getMsb(d);
      final m = 1 + (1 << (16 + l)) ~/ d;
      quant[idx] = m - (1 << 16);
      shift[idx] = 1 << (16 - l);
    } else {
      quant[idx] = (1 << 16) ~/ d;
      shift[idx] = 0;
    }
  }

  static void _fill(_QuantTables t, int improved, int q, int i, int quantVal,
      int zbinFactor, int roundFactor) {
    final k = q * 16 + i;
    t.quantFast[k] = (1 << 16) ~/ quantVal;
    _invertQuant(improved, t.quant, t.quantShift, k, quantVal);
    t.zbin[k] = ((zbinFactor * quantVal) + 64) >> 7;
    t.round[k] = (roundFactor * quantVal) >> 7;
    t.dequant[q * 2 + i] = quantVal;
    t.zrunZbinBoost[k] = (quantVal * _zbinBoostInit[i]) >> 7;
  }

  /// vp8cx_init_quantizer.
  void initQuantizer() {
    final imp = sf.improvedQuant;
    for (var q = 0; q < _qindexRange; ++q) {
      final zf = q < 48 ? 84 : 80; // qzbin_factors / _y2
      const rf = 48; // qrounding_factors / _y2
      _fill(qY1, imp, q, 0, _vp8DcQuant(q, y1dcDeltaQ), zf, rf);
      _fill(qY2, imp, q, 0, _vp8Dc2Quant(q, y2dcDeltaQ), zf, rf);
      _fill(qUv, imp, q, 0, _vp8DcUvQuant(q, uvdcDeltaQ), zf, rf);
      _fill(qY1, imp, q, 1, _vp8AcYQuant(q), zf, rf);
      _fill(qY2, imp, q, 1, _vp8Ac2Quant(q, y2acDeltaQ), zf, rf);
      _fill(qUv, imp, q, 1, _vp8AcUvQuant(q, uvacDeltaQ), zf, rf);
      for (final t in [qY1, qY2, qUv]) {
        final b = q * 16;
        for (var i = 2; i < 16; ++i) {
          t.quantFast[b + i] = t.quantFast[b + 1];
          t.quant[b + i] = t.quant[b + 1];
          t.quantShift[b + i] = t.quantShift[b + 1];
          t.zbin[b + i] = t.zbin[b + 1];
          t.round[b + i] = t.round[b + 1];
          t.zrunZbinBoost[b + i] =
              (t.dequant[q * 2 + 1] * _zbinBoostInit[i]) >> 7;
        }
      }
    }
  }

  int _zbinExtraY(int qIndex) =>
      (qY1.dequant[qIndex * 2 + 1] *
          (zbinOverQuant + zbinModeBoost + actZbinAdj)) >>
      7;
  int _zbinExtraUv(int qIndex) =>
      (qUv.dequant[qIndex * 2 + 1] *
          (zbinOverQuant + zbinModeBoost + actZbinAdj)) >>
      7;
  int _zbinExtraY2(int qIndex) =>
      (qY2.dequant[qIndex * 2 + 1] *
          ((zbinOverQuant ~/ 2) + zbinModeBoost + actZbinAdj)) >>
      7;

  void _setZbinExtras(int qIndex) {
    zbinExtraY = _zbinExtraY(qIndex).toSigned(16);
    zbinExtraUv = _zbinExtraUv(qIndex).toSigned(16);
    zbinExtraY2 = _zbinExtraY2(qIndex).toSigned(16);
  }

  /// vp8cx_mb_init_quantizer.
  void mbInitQuantizer(bool okToSkip) {
    int qIndex;
    if (segmentationEnabled != 0) {
      final seg = miSegmentId[miIdx];
      if (mbSegmentAbsDelta == 1) {
        qIndex = segmentFeatureDataMbd[seg];
      } else {
        qIndex = baseQindex + segmentFeatureDataMbd[seg];
        qIndex = qIndex >= 0 ? (qIndex <= _maxq ? qIndex : _maxq) : 0;
      }
    } else {
      qIndex = baseQindex;
    }
    if (!okToSkip || qIndex != qIndexMb) {
      dequantY1Dc[0] = 1;
      dequantY1[0] = qY1.dequant[qIndex * 2];
      dequantY2[0] = qY2.dequant[qIndex * 2];
      dequantUv[0] = qUv.dequant[qIndex * 2];
      for (var i = 1; i < 16; ++i) {
        dequantY1Dc[i] = qY1.dequant[qIndex * 2 + 1];
        dequantY1[i] = qY1.dequant[qIndex * 2 + 1];
        dequantY2[i] = qY2.dequant[qIndex * 2 + 1];
        dequantUv[i] = qUv.dequant[qIndex * 2 + 1];
      }
      _setZbinExtras(qIndex);
      qIndexMb = qIndex;
      lastZbinOverQuant = zbinOverQuant;
      lastZbinModeBoost = zbinModeBoost;
      lastActZbinAdj = actZbinAdj;
    } else if (lastZbinOverQuant != zbinOverQuant ||
        lastZbinModeBoost != zbinModeBoost ||
        lastActZbinAdj != actZbinAdj) {
      _setZbinExtras(qIndex);
      lastZbinOverQuant = zbinOverQuant;
      lastZbinModeBoost = zbinModeBoost;
      lastActZbinAdj = actZbinAdj;
    }
  }

  /// vp8_update_zbin_extra.
  void updateZbinExtra() => _setZbinExtras(qIndexMb);

  /// vp8cx_frame_init_quantizer.
  void frameInitQuantizer() {
    zbinModeBoost = 0;
    mbInitQuantizer(false);
  }

  /// vp8_set_quantizer.
  void setQuantizer(int q) {
    var update = false;
    baseQindex = q;
    y1dcDeltaQ = 0;
    y2acDeltaQ = 0;
    final newDeltaQ = q < 4 ? 4 - q : 0;
    update |= y2dcDeltaQ != newDeltaQ;
    y2dcDeltaQ = newDeltaQ;
    var newUvDeltaQ = 0;
    if (oxcf.screenContentMode != 0 && q > 40) {
      newUvDeltaQ = -(0.15 * q).truncate();
      if (newUvDeltaQ < -15) newUvDeltaQ = -15;
    }
    update |= uvdcDeltaQ != newUvDeltaQ;
    uvdcDeltaQ = newUvDeltaQ;
    uvacDeltaQ = newUvDeltaQ;
    for (var i = 0; i < 4; ++i) {
      segmentFeatureDataMbd[i] = segmentFeatureData[i];
    }
    if (update) initQuantizer();
  }

  /// vp8_regular_quantize_b / vp8_fast_quantize_b for block [b] (0..24),
  /// using [quantizeRegular] to pick the variant.
  void quantizeB(int b) {
    final _QuantTables t;
    final Int16List dq;
    final int zbinExtra;
    if (b < 16) {
      t = qY1;
      dq = dequantY1;
      zbinExtra = zbinExtraY;
    } else if (b < 24) {
      t = qUv;
      dq = dequantUv;
      zbinExtra = zbinExtraUv;
    } else {
      t = qY2;
      dq = dequantY2;
      zbinExtra = zbinExtraY2;
    }
    final base = qIndexMb * 16;
    eobs[b] = quantizeRegular
        ? regularQuantizeB(
            coeff,
            b * 16,
            t.zbin,
            t.round,
            t.quant,
            t.quantShift,
            base,
            t.zrunZbinBoost,
            base,
            zbinExtra,
            qcoeff,
            dqcoeff,
            dq)
        : fastQuantizeB(
            coeff, b * 16, t.round, t.quantFast, base, qcoeff, dqcoeff, dq);
  }

  /// vp8_quantize_mby.
  void quantizeMby() {
    final mode = miMode[miIdx];
    final has2nd = mode != _bPred && mode != _splitMv;
    for (var i = 0; i < 16; ++i) {
      quantizeB(i);
    }
    if (has2nd) quantizeB(24);
  }

  /// vp8_quantize_mbuv.
  void quantizeMbuv() {
    for (var i = 16; i < 24; ++i) {
      quantizeB(i);
    }
  }
}
