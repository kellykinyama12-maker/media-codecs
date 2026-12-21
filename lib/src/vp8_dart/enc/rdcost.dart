part of '../encoder.dart';

// RD constants and costs: vp8_initialize_rd_consts, fill_token_costs,
// vp8cx_initialize_me_consts and vp8_auto_select_speed from
// vp8/encoder/rdopt.c, vp8_init_mode_costs from modecosts.c and
// vp8_cost_tokens from treewriter.c.

const List<int> _autoSpeedThresh = [
  1000, 200, 150, 130, 150, 125, 120, 115, 115, 115, 115, 115, 115, 115, //
  115, 115, 105,
];

/// vp8_cost_tokens / vp8_cost_tokens2: costs of every leaf of [t] from node
/// [start] into `c[co + token]`.
void _costTokens(
    Int32List c, int co, List<int> p, int po, List<int> t, int start) {
  void cost(int i, int acc) {
    final prob = p[po + (i >> 1)];
    do {
      final j = t[i];
      final d = acc + _costBit(prob, i & 1);
      if (j <= 0) {
        c[co - j] = d;
      } else {
        cost(j, d);
      }
    } while ((++i & 1) != 0);
  }

  cost(start, 0);
}

extension _RdCost on _Enc {
  /// vp8cx_initialize_me_consts.
  void initializeMeConsts(int qIndex) {
    sadperbit16 = _sadPerBit16Lut[qIndex];
    sadperbit4 = _sadPerBit4Lut[qIndex];
  }

  /// cal_mvsadcosts.
  void calMvsadcosts() {
    final ln2f = Float32List.fromList([0.693147180559945309417])[0];
    final rc = rdCosts;
    final c0 = _rcMvsadcost0 + _mvfpMax + 1, c1 = _rcMvsadcost1 + _mvfpMax + 1;
    rc[c0] = 300;
    rc[c1] = 300;
    for (var i = 1; i <= _mvfpMax; i++) {
      final z = (256 * (2 * (math.log(8.0 * i) / ln2f + .6))).truncate();
      rc[c0 + i] = z;
      rc[c1 + i] = z;
      rc[c0 - i] = z;
      rc[c1 - i] = z;
    }
  }

  void _fillTokenCosts(Uint8List p) {
    for (var i = 0; i < 4; ++i) {
      for (var j = 0; j < 8; ++j) {
        for (var k = 0; k < 3; ++k) {
          final ctx = (i * 8 + j) * 3 + k;
          _costTokens(rdCosts, _rcTokenCosts + ctx * 12, p, ctx * 11, _coefTree,
              (k == 0 && j > (i == 0 ? 1 : 0)) ? 2 : 0);
        }
      }
    }
  }

  /// vp8_init_mode_costs.
  void initModeCosts() {
    final rc = rdCosts;
    for (var i = 0; i < 10; ++i) {
      for (var j = 0; j < 10; ++j) {
        _costTokens(rc, _rcBmodeCosts + (i * 10 + j) * 10, _kfBmodeProb,
            (i * 10 + j) * 9, _bmodeTree, 0);
      }
    }
    _costTokens(rc, _rcInterBmodeCosts, fc.bmodeProb, 0, _bmodeTree, 0);
    _costTokens(rc, _rcInterBmodeCosts, fc.subMvRefProb, 0, _subMvRefTree, 0);
    _costTokens(rc, _rcMbmodeCost + 10, fc.ymodeProb, 0, _ymodeTree, 0);
    _costTokens(rc, _rcMbmodeCost, _kfYmodeProb, 0, _kfYmodeTree, 0);
    _costTokens(rc, _rcIntraUvModeCost + 10, fc.uvModeProb, 0, _uvModeTree, 0);
    _costTokens(rc, _rcIntraUvModeCost, _kfUvModeProb, 0, _uvModeTree, 0);
  }

  /// vp8_initialize_rd_consts.
  void initializeRdConsts(int qvalue) {
    final cappedQ = qvalue < 160 ? qvalue.toDouble() : 160.0;
    const rdconst = 2.80;
    rdmultFrame = (rdconst * (cappedQ * cappedQ)).truncate();
    if (zbinOverQuant > 0) {
      final oqFactor = 1.0 + (0.0015625 * zbinOverQuant);
      final modq = (cappedQ * oqFactor).truncate().toDouble();
      rdmultFrame = (rdconst * (modq * modq)).truncate();
    }
    errorperbit = rdmultFrame ~/ 110;
    if (errorperbit == 0) errorperbit = 1;

    setSpeedFeatures();

    modeTestHitCounts.fillRange(0, _maxModes, 0);

    var q = math.pow(qvalue, 1.25).toDouble().truncate();
    if (q < 8) q = 8;
    if (rdmultFrame > 1000) {
      rddivFrame = 1;
      rdmultFrame ~/= 100;
      for (var i = 0; i < _maxModes; ++i) {
        final t = sf.threshMult[i];
        rdThreshes[i] = t < _intMax ? t * q ~/ 100 : _intMax;
        rdBaselineThresh[i] = rdThreshes[i];
      }
    } else {
      rddivFrame = 100;
      for (var i = 0; i < _maxModes; ++i) {
        final t = sf.threshMult[i];
        rdThreshes[i] = t < (_intMax ~/ q) ? t * q : _intMax;
        rdBaselineThresh[i] = rdThreshes[i];
      }
    }
    final l = refreshAltRefFrame != 0
        ? lfcA
        : (refreshGoldenFrame != 0 ? lfcG : lfcN);
    _fillTokenCosts(l.coefProbs);
    initModeCosts();
  }

  /// vp8_auto_select_speed (timing based, as libvpx).
  void autoSelectSpeed() {
    var msForCompress = (1000000 / framerate).truncate();
    msForCompress = msForCompress * (16 - oxcf.cpuUsed) ~/ 16;
    if (avgPickModeTime < msForCompress &&
        (avgEncodeTime - avgPickModeTime) < msForCompress) {
      if (avgPickModeTime == 0) {
        speed = 4;
      } else {
        if (msForCompress * 100 < avgEncodeTime * 95) {
          speed += 2;
          avgPickModeTime = 0;
          avgEncodeTime = 0;
          if (speed > 16) speed = 16;
        }
        if (msForCompress * 100 > avgEncodeTime * _autoSpeedThresh[speed]) {
          speed -= 1;
          avgPickModeTime = 0;
          avgEncodeTime = 0;
          if (speed < 4) speed = 4;
        }
      }
    } else {
      speed += 4;
      if (speed > 16) speed = 16;
      avgPickModeTime = 0;
      avgEncodeTime = 0;
    }
  }
}
