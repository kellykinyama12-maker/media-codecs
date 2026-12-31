part of '../encoder.dart';

/// vp9_prob_cost (vp9_cost.c).
final Uint16List _probCost = Uint16List.fromList(const [
  4096, 4096, 3584, 3284, 3072, 2907, 2772, 2659, 2560, 2473, 2395, 2325,
  2260, //
  2201, 2147, 2096, 2048, 2003, 1961, 1921, 1883, 1847, 1813, 1780, 1748, 1718,
  1689, 1661, 1635, 1609, 1584, 1559, 1536, 1513, 1491, 1470, 1449, 1429, 1409,
  1390, 1371, 1353, 1335, 1318, 1301, 1284, 1268, 1252, 1236, 1221, 1206, 1192,
  1177, 1163, 1149, 1136, 1123, 1110, 1097, 1084, 1072, 1059, 1047, 1036, 1024,
  1013, 1001, 990, 979, 968, 958, 947, 937, 927, 917, 907, 897, 887,
  878, 868, 859, 850, 841, 832, 823, 814, 806, 797, 789, 780, 772,
  764, 756, 748, 740, 732, 724, 717, 709, 702, 694, 687, 680, 673,
  665, 658, 651, 644, 637, 631, 624, 617, 611, 604, 598, 591, 585,
  578, 572, 566, 560, 554, 547, 541, 535, 530, 524, 518, 512, 506,
  501, 495, 489, 484, 478, 473, 467, 462, 456, 451, 446, 441, 435,
  430, 425, 420, 415, 410, 405, 400, 395, 390, 385, 380, 375, 371,
  366, 361, 356, 352, 347, 343, 338, 333, 329, 324, 320, 316, 311,
  307, 302, 298, 294, 289, 285, 281, 277, 273, 268, 264, 260, 256,
  252, 248, 244, 240, 236, 232, 228, 224, 220, 216, 212, 209, 205,
  201, 197, 194, 190, 186, 182, 179, 175, 171, 168, 164, 161, 157,
  153, 150, 146, 143, 139, 136, 132, 129, 125, 122, 119, 115, 112,
  109, 105, 102, 99, 95, 92, 89, 86, 82, 79, 76, 73, 70,
  66, 63, 60, 57, 54, 51, 48, 45, 42, 38, 35, 32, 29,
  26, 23, 20, 18, 15, 12, 9, 6, 3,
]);

int _costZero(int prob) => _probCost[prob];
int _costOne(int prob) => _probCost[256 - prob];
int _costBit(int prob, int bit) => _probCost[bit != 0 ? 256 - prob : prob];

void _costTree(Int32List costs, int cOff, Int8List tree, Uint8List probs,
    int pOff, int i, int c) {
  final prob = probs[pOff + (i >> 1)];
  for (var b = 0; b <= 1; ++b) {
    final cc = c + _costBit(prob, b);
    final ii = tree[i + b];
    if (ii <= 0) {
      costs[cOff - ii] = cc;
    } else {
      _costTree(costs, cOff, tree, probs, pOff, ii, cc);
    }
  }
}

/// vp9_cost_tokens.
void _costTokens(
    Int32List costs, int cOff, Uint8List probs, int pOff, Int8List tree) {
  _costTree(costs, cOff, tree, probs, pOff, 0, 0);
}

/// vp9_cost_tokens_skip.
void _costTokensSkip(
    Int32List costs, int cOff, Uint8List probs, int pOff, Int8List tree) {
  costs[cOff - tree[0]] = _costBit(probs[pOff], 0);
  _costTree(costs, cOff, tree, probs, pOff, 2, 0);
}

/// vp9_get_mv_joint.
int _mvJoint(int row, int col) =>
    row == 0 ? (col == 0 ? 0 : 1) : (col == 0 ? 2 : 3);

/// vp9_get_mv_class: class of magnitude-1 value z; offset in [_mvOffset].
int _mvOffset = 0;
int _mvClass(int z) {
  int c;
  if (z >= 2 * 4096) {
    c = 10;
  } else {
    final n = z >> 3;
    c = n == 0 ? 0 : n.bitLength - 1;
  }
  _mvOffset = z - (c != 0 ? 2 << (c + 2) : 0);
  return c;
}

/// RD functions from vp9_rd.c and the cost tables from vp9_encodemv.c.
extension _Rd on _Enc {
  /// vp9_compute_rd_mult (one pass).
  int _computeRdMult(int qindex) {
    final q = vp9DcQuant(qindex, 0);
    var rdmult = q * q;
    double mult;
    if (cm.frameType == keyFrame) {
      mult = 4.35 + (0.001 * qindex);
    } else if (rc.isSrcFrameAltRef == 0 &&
        (refreshGoldenFrame || refreshAltRefFrame)) {
      mult = 4.25 + (0.001 * qindex);
    } else {
      mult = 4.15 + (0.001 * qindex);
    }
    rdmult = (rdmult.toDouble() * mult * 1.0).toInt();
    return rdmult > 0 ? rdmult : 1;
  }

  /// set_error_per_bit.
  void _setErrorPerBit(int rdmult) {
    x.errorperbit = rdmult >> _rdEpbShift;
    x.errorperbit += (x.errorperbit == 0) ? 1 : 0;
  }

  /// vp9_initialize_me_consts.
  void _initializeMeConsts(int qindex) {
    final q = _RateCtrl.qindexToQ(qindex);
    x.sadperbit16 = (0.0418 * q + 2.4107).toInt();
    x.sadperbit4 = (0.063 * q + 2.742).toInt();
  }

  static const List<int> _rdThreshBlockSizeFactor = [
    2, 3, 3, 4, 6, 6, 8, 12, 12, 16, 24, 24, 32, //
  ];

  /// set_block_thresholds.
  void _setBlockThresholds() {
    for (var segmentId = 0; segmentId < maxSegments; ++segmentId) {
      final qindex = _clampI(
          _getQindex(segmentId, cm.baseQindex) + cm.yDcDeltaQ, 0, _maxq);
      final qd = vp9DcQuant(qindex, 0) / 4.0;
      final q = _imax((math.pow(qd, 1.25) * 5.12).toInt(), 8);
      for (var bsize = 0; bsize < blockSizes; ++bsize) {
        final t = q * _rdThreshBlockSizeFactor[bsize];
        final threshMax = _intMax ~/ t;
        final base = (segmentId * blockSizes + bsize) * _maxModes;
        if (bsize >= block8x8) {
          for (var i = 0; i < _maxModes; ++i) {
            rd.threshes[base + i] = rd.threshMult[i] < threshMax
                ? rd.threshMult[i] * t ~/ 4
                : _intMax;
          }
        } else {
          const sub = [2500, 2500, 2500, 4500, 4500, 2500];
          for (var i = 0; i < 6; ++i) {
            rd.threshes[base + i] =
                sub[i] < threshMax ? sub[i] * t ~/ 4 : _intMax;
          }
        }
      }
    }
  }

  /// vp9_set_rd_speed_thresholds.
  void _setRdSpeedThresholds() {
    final t = rd.threshMult;
    t.fillRange(0, _maxModes, 0);
    if (sf.adaptiveRdThresh != 0) {
      t[_thrNearestMv] = 300;
      t[_thrNearestG] = 300;
      t[_thrNearestA] = 300;
    }
    t[_thrDc] += 1000;
    t[_thrNewMv] += 1000;
    t[_thrNewA] += 1000;
    t[_thrNewG] += 1000;
    t[_thrNearMv] += 1000;
    t[_thrNearA] += 1000;
    t[_thrCompNearestLa] += 1000;
    t[_thrCompNearestGa] += 1000;
    t[_thrTm] += 1000;
    t[_thrCompNearLa] += 1500;
    t[_thrCompNewLa] += 2000;
    t[_thrNearG] += 1000;
    t[_thrCompNearGa] += 1500;
    t[_thrCompNewGa] += 2000;
    t[_thrZeroMv] += 2000;
    t[_thrZeroG] += 2000;
    t[_thrZeroA] += 2000;
    t[_thrCompZeroLa] += 2500;
    t[_thrCompZeroGa] += 2500;
    t[_thrHPred] += 2000;
    t[_thrVPred] += 2000;
    t[_thrD45Pred] += 2500;
    t[_thrD135Pred] += 2500;
    t[_thrD117Pred] += 2500;
    t[_thrD153Pred] += 2500;
    t[_thrD207Pred] += 2500;
    t[_thrD63Pred] += 2500;
  }

  /// fill_mode_costs.
  void _fillModeCosts() {
    final fc = cm.fc;
    for (var i = 0; i < 10; ++i) {
      for (var j = 0; j < 10; ++j) {
        _costTokens(yModeCosts, (i * 10 + j) * 10, kfYModeProb,
            (i * 10 + j) * 9, intraModeTree);
      }
    }
    _costTokens(mbmodeCost, 0, fc, fcYModeProb + 9, intraModeTree);
    for (var i = 0; i < 10; ++i) {
      _costTokens(intraUvModeCost, i * 10, kfUvModeProb, i * 9, intraModeTree);
      _costTokens(intraUvModeCost, 100 + i * 10, fc, fcUvModeProb + i * 9,
          intraModeTree);
    }
    for (var i = 0; i < 4; ++i) {
      _costTokens(switchableInterpCosts, i * 3, fc,
          fcSwitchableInterpProb + i * 2, switchableInterpTree);
    }
    for (var i = 1; i < 4; ++i) {
      for (var j = 0; j < 2; ++j) {
        final probOff = i == 1
            ? fcTxP8x8 + j
            : (i == 2 ? fcTxP16x16 + j * 2 : fcTxP32x32 + j * 3);
        for (var k = 0; k <= i; ++k) {
          var cost = 0;
          for (var m = 0; m <= k - (k == i ? 1 : 0); ++m) {
            if (m == k) {
              cost += _costZero(fc[probOff + m]);
            } else {
              cost += _costOne(fc[probOff + m]);
            }
          }
          txSizeCost[((i - 1) * 2 + j) * 4 + k] = cost;
        }
      }
    }
  }

  /// build_nmv_component_cost_table.
  void _buildNmvComponentCostTable(Int32List mvcost, int comp, bool usehp) {
    final fc = cm.fc;
    final b = fcMvComps + comp * mvCompSize;
    final classCost = Int32List(11), class0Cost = Int32List(2);
    final class0FpCost = Int32List(8), fpCost = Int32List(4);
    final signCost0 = _costZero(fc[b + mvcSign]);
    final signCost1 = _costOne(fc[b + mvcSign]);
    _costTokens(classCost, 0, fc, b + mvcClasses, mvClassTree);
    _costTokens(class0Cost, 0, fc, b + mvcClass0, mvClass0Tree);
    final bitsCost = Int32List(20);
    for (var i = 0; i < 10; ++i) {
      bitsCost[i * 2] = _costZero(fc[b + mvcBits + i]);
      bitsCost[i * 2 + 1] = _costOne(fc[b + mvcBits + i]);
    }
    for (var i = 0; i < 2; ++i) {
      _costTokens(class0FpCost, i * 4, fc, b + mvcClass0Fp + i * 3, mvFpTree);
    }
    _costTokens(fpCost, 0, fc, b + mvcFp, mvFpTree);
    final class0HpCost0 = _costZero(fc[b + mvcClass0Hp]);
    final class0HpCost1 = _costOne(fc[b + mvcClass0Hp]);
    final hpCost0 = _costZero(fc[b + mvcHp]);
    final hpCost1 = _costOne(fc[b + mvcHp]);
    const o0 = _mvMax;
    mvcost[o0] = 0;
    for (var o = 0; o < (2 << 3); ++o) {
      var cost = classCost[0];
      final v = o + 1;
      final d = o >> 3;
      final f = (o >> 1) & 3;
      cost += class0Cost[d];
      cost += class0FpCost[d * 4 + f];
      if (usehp) {
        final e = o & 1;
        cost += e != 0 ? class0HpCost1 : class0HpCost0;
      }
      mvcost[o0 + v] = cost + signCost0;
      mvcost[o0 - v] = cost + signCost1;
    }
    for (var c = 1; c < 11; ++c) {
      for (var d = 0; d < (1 << c); ++d) {
        var wholeCost = classCost[c];
        final nb = c + 1 - 1;
        for (var i = 0; i < nb; ++i) {
          wholeCost += bitsCost[i * 2 + ((d >> i) & 1)];
        }
        for (var f = 0; f < 4; ++f) {
          final cost = wholeCost + fpCost[f];
          final v = (2 << (c + 2)) + d * 8 + f * 2 + 1;
          if (usehp) {
            mvcost[o0 + v] = cost + hpCost0 + signCost0;
            mvcost[o0 - v] = cost + hpCost0 + signCost1;
            if (v + 1 > _mvMax) break;
            mvcost[o0 + v + 1] = cost + hpCost1 + signCost0;
            mvcost[o0 - v - 1] = cost + hpCost1 + signCost1;
          } else {
            mvcost[o0 + v] = cost + signCost0;
            mvcost[o0 - v] = cost + signCost1;
            if (v + 1 > _mvMax) break;
            mvcost[o0 + v + 1] = cost + signCost0;
            mvcost[o0 - v - 1] = cost + signCost1;
          }
        }
      }
    }
  }

  /// vp9_build_nmv_cost_table.
  void _buildNmvCostTable(bool usehp) {
    _costTokens(nmvjointcost, 0, cm.fc, fcMvJoints, mvJointTree);
    final t = usehp ? nmvcostHp : nmvcost;
    _buildNmvComponentCostTable(t[0], 0, usehp);
    _buildNmvComponentCostTable(t[1], 1, usehp);
  }

  /// vp9_initialize_rd_consts.
  void _initializeRdConsts() {
    rd.rddiv = _rddivBits;
    rd.rdmult = _computeRdMult(cm.baseQindex + cm.yDcDeltaQ);
    _setErrorPerBit(rd.rdmult);
    x.selectTxSize =
        (sf.txSizeSearchMethod == _useLargestall && cm.frameType != keyFrame)
            ? 0
            : 1;
    _setBlockThresholds();
    if (sf.useNonrdPickMode == 0 || cm.frameType == keyFrame) {
      _fillTokenCosts();
    }
    if (sf.partitionSearchType != _varBasedPartition ||
        cm.frameType == keyFrame) {
      for (var i = 0; i < 16; ++i) {
        if (cm.frameIsIntraOnly) {
          _costTokens(
              partitionCost, i * 4, kfPartitionProbs, i * 3, partitionTree);
        } else {
          _costTokens(partitionCost, i * 4, cm.fc, fcPartitionProb + i * 3,
              partitionTree);
        }
      }
    }
    if (sf.useNonrdPickMode == 0 ||
        (cm.currentVideoFrame & 0x07) == 1 ||
        cm.frameType == keyFrame) {
      _fillModeCosts();
      if (!cm.frameIsIntraOnly) {
        _buildNmvCostTable(cm.allowHighPrecisionMv);
        for (var i = 0; i < 7; ++i) {
          _costTokens(interModeCost, i * 4, cm.fc, fcInterModeProbs + i * 3,
              interModeTree);
        }
      }
    }
  }

  /// fill_token_costs: token_costs[tx][plane][ref][band][skip][ctx][token].
  void _fillTokenCosts() {
    final probs = Uint8List(11);
    final full = Uint8List(11);
    for (var t = 0; t < 4; ++t) {
      for (var i = 0; i < 2; ++i) {
        for (var j = 0; j < 2; ++j) {
          for (var k = 0; k < 6; ++k) {
            final nctx = k == 0 ? 3 : 6;
            for (var l = 0; l < nctx; ++l) {
              final p =
                  fcCoefProbs + ((((t * 2 + i) * 2 + j) * 6 + k) * 6 + l) * 3;
              probs[0] = cm.fc[p];
              probs[1] = cm.fc[p + 1];
              probs[2] = cm.fc[p + 2];
              _modelToFullProbs(probs, full);
              final base = ((((t * 2 + i) * 2 + j) * 6 + k) * 2) * 6 * 12;
              _costTokens(tokenCosts, base + l * 12, full, 0, _coefTree);
              _costTokensSkip(
                  tokenCosts, base + 6 * 12 + l * 12, full, 0, _coefTree);
            }
          }
        }
      }
    }
  }

  /// RDMULT-weighted intra penalty (vp9_get_intra_cost_penalty).
  int _intraCostPenalty(int bsize, int qindex, int qdelta) {
    var reductionFac = bsize <= block16x16 ? (bsize <= block8x8 ? 4 : 2) : 0;
    if (ne.enabled != 0 && ne.level == _kHigh) reductionFac = 0;
    return (20 * vp9DcQuant(qindex, qdelta)) >> reductionFac;
  }
}

/// vp9_coef_tree (tokens: ZERO 0, ONE 1, TWO 2, THREE 3, FOUR 4, CAT1..6
/// 5..10, EOB 11).
final Int8List _coefTree = Int8List.fromList(const [
  -11, 2, 0, 4, -1, 6, 8, 12, -2, 10, -3, -4, 14, 16, -5, -6, 18, 20, //
  -7, -8, -9, -10,
]);

/// vp9_model_to_full_probs.
void _modelToFullProbs(Uint8List model, Uint8List full) {
  full[0] = model[0];
  full[1] = model[1];
  full[2] = model[2];
  final pIdx = model[2] - 1;
  for (var i = 0; i < 8; i++) {
    full[3 + i] = pareto8Full[pIdx * 8 + i];
  }
}

const List<int> _rateTabQ10 = [
  65536, 6086, 5574, 5275, 5063, 4899, 4764, 4651, 4553, 4389, 4255, 4142,
  4044, //
  3958, 3881, 3811, 3748, 3635, 3538, 3453, 3376, 3307, 3244, 3186, 3133, 3037,
  2952, 2877, 2809, 2747, 2690, 2638, 2589, 2501, 2423, 2353, 2290, 2232, 2179,
  2130, 2084, 2001, 1928, 1862, 1802, 1748, 1698, 1651, 1608, 1530, 1460, 1398,
  1342, 1290, 1243, 1199, 1159, 1086, 1021, 963, 911, 864, 821, 781, 745,
  680, 623, 574, 530, 490, 455, 424, 395, 345, 304, 269, 239, 213,
  190, 171, 154, 126, 104, 87, 73, 61, 52, 44, 38, 28, 21,
  16, 12, 10, 8, 6, 5, 3, 2, 1, 1, 1, 0, 0,
];

const List<int> _distTabQ10 = [
  0, 0, 1, 1, 1, 2, 2, 2, 3, 3, 4, 5, 5, //
  6, 7, 7, 8, 9, 11, 12, 13, 15, 16, 17, 18, 21,
  24, 26, 29, 31, 34, 36, 39, 44, 49, 54, 59, 64, 69,
  73, 78, 88, 97, 106, 115, 124, 133, 142, 151, 167, 184, 200,
  215, 231, 245, 260, 274, 301, 327, 351, 375, 397, 418, 439, 458,
  495, 528, 559, 587, 613, 637, 659, 680, 717, 749, 777, 801, 823,
  842, 859, 874, 899, 919, 936, 949, 960, 969, 977, 983, 994, 1001,
  1006, 1010, 1013, 1015, 1017, 1018, 1020, 1022, 1022, 1023, 1023, 1023, 1024,
];

const List<int> _xsqIqQ10 = [
  0, 4, 8, 12, 16, 20, 24, 28, 32, //
  40, 48, 56, 64, 72, 80, 88, 96, 112,
  128, 144, 160, 176, 192, 208, 224, 256, 288,
  320, 352, 384, 416, 448, 480, 544, 608, 672,
  736, 800, 864, 928, 992, 1120, 1248, 1376, 1504,
  1632, 1760, 1888, 2016, 2272, 2528, 2784, 3040, 3296,
  3552, 3808, 4064, 4576, 5088, 5600, 6112, 6624, 7136,
  7648, 8160, 9184, 10208, 11232, 12256, 13280, 14304, 15328,
  16352, 18400, 20448, 22496, 24544, 26592, 28640, 30688, 32736,
  36832, 40928, 45024, 49120, 53216, 57312, 61408, 65504, 73696,
  81888, 90080, 98272, 106464, 114656, 122848, 131040, 147424, 163808,
  180192, 196576, 212960, 229344, 245728,
];

/// Outputs of [_modelRdFromVarLapndz].
int _modelRate = 0, _modelDist = 0;

/// vp9_model_rd_from_var_lapndz (var, qstep unsigned).
void _modelRdFromVarLapndz(int variance, int nLog2, int qstep) {
  if (variance == 0) {
    _modelRate = 0;
    _modelDist = 0;
    return;
  }
  final xsqQ10_64 =
      (((qstep * qstep) << (nLog2 + 10)) + (variance >> 1)) ~/ variance;
  final xsqQ10 = xsqQ10_64 < 245727 ? xsqQ10_64 : 245727;
  // model_rd_norm.
  final tmp = (xsqQ10 >> 2) + 8;
  final k = (tmp.bitLength - 1) - 3;
  final xq = (k << 3) + ((tmp >> k) & 0x7);
  const oneQ10 = 1 << 10;
  final aQ10 = ((xsqQ10 - _xsqIqQ10[xq]) << 10) >> (2 + k);
  final bQ10 = oneQ10 - aQ10;
  final rQ10 = (_rateTabQ10[xq] * bQ10 + _rateTabQ10[xq + 1] * aQ10) >> 10;
  final dQ10 = (_distTabQ10[xq] * bQ10 + _distTabQ10[xq + 1] * aQ10) >> 10;
  _modelRate = ((rQ10 << nLog2) + (1 << (10 - _probCostShift - 1))) >>
      (10 - _probCostShift);
  _modelDist = (variance * dQ10 + 512) >> 10;
}
