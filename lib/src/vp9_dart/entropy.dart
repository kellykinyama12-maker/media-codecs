// Probability updates and backward adaptation: ports of libvpx 1.16.0
// vp9/decoder/vp9_dsubexp.c, vpx_dsp/prob.{h,c} and the adaptation parts of
// vp9/common/{vp9_entropy,vp9_entropymode,vp9_entropymv}.c. Frame contexts
// are raw FRAME_CONTEXT byte images (see tables.g.dart offsets).

import 'dart:typed_data';

import 'bit_reader.dart';
import 'common.dart';
import 'tables.g.dart';

/// inv_map_table in vp9_dsubexp.c.
final Uint8List _invMapTable = () {
  final t = Uint8List(255);
  var n = 0;
  for (var k = 0; k < 20; k++) {
    t[n++] = 7 + 13 * k;
  }
  for (var v = 1; v < 254; v++) {
    if ((v - 7) % 13 != 0 || v < 7) t[n++] = v;
  }
  t[n++] = 253;
  assert(n == 255);
  return t;
}();

int _invRecenterNonneg(int v, int m) {
  if (v > 2 * m) return v;
  return (v & 1) != 0 ? m - ((v + 1) >> 1) : m + (v >> 1);
}

int _invRemapProb(int v, int m) {
  if (v >= 255) vp9Error('Invalid probability update');
  v = _invMapTable[v];
  m--;
  if ((m << 1) <= 255) {
    return 1 + _invRecenterNonneg(v, m);
  } else {
    return 255 - _invRecenterNonneg(v, 255 - 1 - m);
  }
}

int _decodeUniform(BoolReader r) {
  const l = 8;
  const m = (1 << l) - 191;
  final v = r.readLiteral(l - 1);
  return v < m ? v : (v << 1) - m + r.readBit();
}

int _decodeTermSubexp(BoolReader r) {
  if (r.readBit() == 0) return r.readLiteral(4);
  if (r.readBit() == 0) return r.readLiteral(4) + 16;
  if (r.readBit() == 0) return r.readLiteral(5) + 32;
  return _decodeUniform(r) + 64;
}

/// vp9_diff_update_prob on `p[i]`.
void diffUpdateProb(BoolReader r, Uint8List p, int i) {
  if (r.read(252) != 0) {
    final delp = _decodeTermSubexp(r);
    p[i] = _invRemapProb(delp, p[i]);
  }
}

/// get_prob.
int _getProb(int num, int den) {
  final p = (num * 256 + (den >> 1)) ~/ den;
  return p > 255 ? 255 : (p < 1 ? 1 : p);
}

int _weightedProb(int prob1, int prob2, int factor) =>
    (prob1 * (256 - factor) + prob2 * factor + 128) >> 8;

/// merge_probs.
int _mergeProbs(int preProb, int ct0, int ct1, int countSat, int maxFactor) {
  final den = ct0 + ct1;
  final prob = den == 0 ? 128 : _getProb(ct0, den);
  final count = den < countSat ? den : countSat;
  final factor = maxFactor * count ~/ countSat;
  return _weightedProb(preProb, prob, factor);
}

const List<int> _countToUpdateFactor = [
  0, 6, 12, 19, 25, 32, 38, 44, 51, 57, 64, //
  70, 76, 83, 89, 96, 102, 108, 115, 121, 128,
];

/// mode_mv_merge_probs.
int modeMvMergeProbs(int preProb, int ct0, int ct1) {
  final den = ct0 + ct1;
  if (den == 0) return preProb;
  final count = den < 20 ? den : 20;
  final factor = _countToUpdateFactor[count];
  return _weightedProb(preProb, _getProb(ct0, den), factor);
}

/// vpx_tree_merge_probs: probabilities at `probs[off..]` (from `pre[off..]`)
/// with leaf counts at `counts[cOff..]`.
void treeMergeProbs(Int8List tree, Uint8List pre, Uint8List probs, int off,
    Uint32List counts, int cOff) {
  int impl(int i) {
    final l = tree[i];
    final left = l <= 0 ? counts[cOff - l] : impl(l);
    final r = tree[i + 1];
    final right = r <= 0 ? counts[cOff - r] : impl(r);
    probs[off + (i >> 1)] = modeMvMergeProbs(pre[off + (i >> 1)], left, right);
    return left + right;
  }

  impl(0);
}

/// vp9_adapt_coef_probs.
void adaptCoefProbs(Uint8List fc, Uint8List preFc, FrameCounts counts,
    bool frameIsIntraOnly, bool lastFrameWasKey) {
  int updateFactor;
  const countSat = 24;
  if (frameIsIntraOnly) {
    updateFactor = 112;
  } else if (lastFrameWasKey) {
    updateFactor = 128;
  } else {
    updateFactor = 112;
  }
  final c = counts.coef, eb = counts.eobBranch;
  for (var t = 0; t < 4; t++) {
    for (var i = 0; i < 2; i++) {
      for (var j = 0; j < 2; j++) {
        for (var k = 0; k < 6; k++) {
          final nctx = k == 0 ? 3 : 6;
          for (var l = 0; l < nctx; l++) {
            final idx = (((t * 2 + i) * 2 + j) * 6 + k) * 6 + l;
            final n0 = c[idx * 4], n1 = c[idx * 4 + 1], n2 = c[idx * 4 + 2];
            final neob = c[idx * 4 + 3];
            final p = fcCoefProbs + idx * 3;
            fc[p] = _mergeProbs(
                preFc[p], neob, eb[idx] - neob, countSat, updateFactor);
            fc[p + 1] =
                _mergeProbs(preFc[p + 1], n0, n1 + n2, countSat, updateFactor);
            fc[p + 2] =
                _mergeProbs(preFc[p + 2], n1, n2, countSat, updateFactor);
          }
        }
      }
    }
  }
}

/// vp9_adapt_mode_probs.
void adaptModeProbs(Uint8List fc, Uint8List pre, FrameCounts counts,
    int interpFilter, int txMode) {
  for (var i = 0; i < 4; i++) {
    fc[fcIntraInterProb + i] = modeMvMergeProbs(pre[fcIntraInterProb + i],
        counts.intraInter[2 * i], counts.intraInter[2 * i + 1]);
  }
  for (var i = 0; i < 5; i++) {
    fc[fcCompInterProb + i] = modeMvMergeProbs(pre[fcCompInterProb + i],
        counts.compInter[2 * i], counts.compInter[2 * i + 1]);
  }
  for (var i = 0; i < 5; i++) {
    fc[fcCompRefProb + i] = modeMvMergeProbs(pre[fcCompRefProb + i],
        counts.compRef[2 * i], counts.compRef[2 * i + 1]);
  }
  for (var i = 0; i < 5; i++) {
    for (var j = 0; j < 2; j++) {
      final o = fcSingleRefProb + i * 2 + j;
      final c = (i * 2 + j) * 2;
      fc[o] = modeMvMergeProbs(
          pre[o], counts.singleRef[c], counts.singleRef[c + 1]);
    }
  }
  for (var i = 0; i < 7; i++) {
    treeMergeProbs(interModeTree, pre, fc, fcInterModeProbs + i * 3,
        counts.interMode, i * 4);
  }
  for (var i = 0; i < 4; i++) {
    treeMergeProbs(
        intraModeTree, pre, fc, fcYModeProb + i * 9, counts.yMode, i * 10);
  }
  for (var i = 0; i < 10; i++) {
    treeMergeProbs(
        intraModeTree, pre, fc, fcUvModeProb + i * 9, counts.uvMode, i * 10);
  }
  for (var i = 0; i < 16; i++) {
    treeMergeProbs(partitionTree, pre, fc, fcPartitionProb + i * 3,
        counts.partition, i * 4);
  }
  if (interpFilter == switchable) {
    for (var i = 0; i < 4; i++) {
      treeMergeProbs(switchableInterpTree, pre, fc,
          fcSwitchableInterpProb + i * 2, counts.switchableInterp, i * 3);
    }
  }
  if (txMode == txModeSelect) {
    for (var i = 0; i < 2; i++) {
      final c8 = counts.tx8, c16 = counts.tx16, c32 = counts.tx32;
      // tx_counts_to_branch_counts_8x8
      var o = fcTxP8x8 + i;
      fc[o] = modeMvMergeProbs(pre[o], c8[i * 2], c8[i * 2 + 1]);
      // _16x16
      o = fcTxP16x16 + i * 2;
      fc[o] =
          modeMvMergeProbs(pre[o], c16[i * 3], c16[i * 3 + 1] + c16[i * 3 + 2]);
      fc[o + 1] = modeMvMergeProbs(pre[o + 1], c16[i * 3 + 1], c16[i * 3 + 2]);
      // _32x32
      o = fcTxP32x32 + i * 3;
      fc[o] = modeMvMergeProbs(
          pre[o], c32[i * 4], c32[i * 4 + 1] + c32[i * 4 + 2] + c32[i * 4 + 3]);
      fc[o + 1] = modeMvMergeProbs(
          pre[o + 1], c32[i * 4 + 1], c32[i * 4 + 2] + c32[i * 4 + 3]);
      fc[o + 2] = modeMvMergeProbs(pre[o + 2], c32[i * 4 + 2], c32[i * 4 + 3]);
    }
  }
  for (var i = 0; i < 3; i++) {
    fc[fcSkipProbs + i] = modeMvMergeProbs(
        pre[fcSkipProbs + i], counts.skip[2 * i], counts.skip[2 * i + 1]);
  }
}

/// vp9_adapt_mv_probs.
void adaptMvProbs(
    Uint8List fc, Uint8List pre, FrameCounts counts, bool allowHp) {
  treeMergeProbs(mvJointTree, pre, fc, fcMvJoints, counts.mvJoints, 0);
  for (var i = 0; i < 2; i++) {
    final b = fcMvComps + i * mvCompSize;
    final c = counts.mvComps;
    final cb = i * FrameCounts.mvcCountSize;
    fc[b + mvcSign] = modeMvMergeProbs(pre[b + mvcSign],
        c[cb + FrameCounts.cSign], c[cb + FrameCounts.cSign + 1]);
    treeMergeProbs(
        mvClassTree, pre, fc, b + mvcClasses, c, cb + FrameCounts.cClasses);
    treeMergeProbs(
        mvClass0Tree, pre, fc, b + mvcClass0, c, cb + FrameCounts.cClass0);
    for (var j = 0; j < 10; j++) {
      final cc = cb + FrameCounts.cBits + 2 * j;
      fc[b + mvcBits + j] =
          modeMvMergeProbs(pre[b + mvcBits + j], c[cc], c[cc + 1]);
    }
    for (var j = 0; j < 2; j++) {
      treeMergeProbs(mvFpTree, pre, fc, b + mvcClass0Fp + 3 * j, c,
          cb + FrameCounts.cClass0Fp + 4 * j);
    }
    treeMergeProbs(mvFpTree, pre, fc, b + mvcFp, c, cb + FrameCounts.cFp);
    if (allowHp) {
      fc[b + mvcClass0Hp] = modeMvMergeProbs(pre[b + mvcClass0Hp],
          c[cb + FrameCounts.cClass0Hp], c[cb + FrameCounts.cClass0Hp + 1]);
      fc[b + mvcHp] = modeMvMergeProbs(
          pre[b + mvcHp], c[cb + FrameCounts.cHp], c[cb + FrameCounts.cHp + 1]);
    }
  }
}
