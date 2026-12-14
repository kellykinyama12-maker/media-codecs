// The encoder's motion search uses Float32x4 SAD and six-tap kernels with
// early exits. They must make exactly the decisions a plain scalar search
// makes; these brute-force references use the scalar SAD helpers.

import 'dart:math';
import 'dart:typed_data';

import 'package:media_codecs/src/vp8_dart/constants/mode_mv_probs.dart'
    show defaultMvContext;
import 'package:media_codecs/src/vp8_dart/encoder/motion_search.dart';
import 'package:media_codecs/src/vp8_dart/encoder/mv_cost.dart';
import 'package:media_codecs/src/vp8_dart/inter_pred.dart';
import 'package:media_codecs/src/vp8_dart/mv.dart';
import 'package:media_codecs/src/vp8_dart/ref_frame.dart';
import 'package:test/test.dart';

const _w = 128, _h = 96;

Uint8List _plane(int w, int h, Random r, double phase) {
  final p = Uint8List(w * h);
  for (var y = 0; y < h; y++) {
    for (var x = 0; x < w; x++) {
      final v = 128 +
          60 * sin((x + phase) / 5.3) * cos((y - phase) / 7.1) +
          r.nextInt(21) -
          10;
      p[y * w + x] = v.round().clamp(0, 255);
    }
  }
  return p;
}

RefFrame _ref(Uint8List y) {
  final ref = RefFrame(width: _w, height: _h);
  refFrameFromPlanes(
    dst: ref,
    srcY: y,
    srcYStride: _w,
    srcU: Uint8List(_w * _h ~/ 4)..fillRange(0, _w * _h ~/ 4, 128),
    srcV: Uint8List(_w * _h ~/ 4)..fillRange(0, _w * _h ~/ 4, 128),
    srcUvStride: _w ~/ 2,
  );
  return ref;
}

/// Scalar reference: libvpx-style six-tap prediction, then a plain SAD.
int _refSad(Uint8List src, RefFrame ref, int mbRow, int mbCol, Mv mv) {
  final pred = Uint8List(256);
  final off = ref.yOrigin +
      (mbRow * 16 + (mv.row >> 3)) * ref.yStride +
      mbCol * 16 +
      (mv.col >> 3);
  sixtapPredict16x16(
      ref.y, off, ref.yStride, mv.col & 7, mv.row & 7, pred, 0, 16);
  var sad = 0;
  for (var y = 0; y < 16; y++) {
    for (var x = 0; x < 16; x++) {
      final d = src[(mbRow * 16 + y) * _w + mbCol * 16 + x] - pred[y * 16 + x];
      sad += d < 0 ? -d : d;
    }
  }
  return sad;
}

int _term(int dy, int dx, int sadPerBit, int bias) => sadPerBit > 0
    ? (sadPerBit * mvBitCost(Mv(dy << 3, dx << 3), defaultMvContext)) >> 8
    : bias * (dy.abs() + dx.abs());

void main() {
  final r = Random(7);
  final refs = [for (var i = 0; i < 3; i++) _ref(_plane(_w, _h, r, i * 1.7))];
  final srcs = [for (var i = 0; i < 3; i++) _plane(_w, _h, r, i * 1.7 + 0.6)];

  // Interior MBs only, so no candidate is clamped at the frame edge.
  final mbs = [
    for (var mr = 1; mr < _h ~/ 16 - 1; mr++)
      for (var mc = 1; mc < _w ~/ 16 - 1; mc++) (mr, mc),
  ];

  test('integer searches pick the scalar brute-force optimum', () {
    for (var f = 0; f < refs.length; f++) {
      for (final (mr, mc) in mbs) {
        for (final (sadPerBit, bias) in [(0, 0), (0, 3), (60, 0)]) {
          for (final center in [Mv(0, 0), Mv(-16, 24)]) {
            final cy = center.row >> 3, cx = center.col >> 3;
            int sadAt(int dy, int dx) => _refSad(
                srcs[f], refs[f], mr, mc, Mv((cy + dy) * 8, (cx + dx) * 8));
            // Same scan as the search: (0, 0) first, then the window in order.
            var bestSad = sadAt(0, 0), bestCost = bestSad;
            var bestDy = 0, bestDx = 0;
            for (var dy = -4; dy <= 4; dy++) {
              for (var dx = -4; dx <= 4; dx++) {
                if (dy == 0 && dx == 0) continue;
                final sad = sadAt(dy, dx);
                final cost = sad + _term(dy, dx, sadPerBit, bias);
                if (cost < bestCost) {
                  bestCost = cost;
                  bestSad = sad;
                  bestDy = dy;
                  bestDx = dx;
                }
              }
            }
            final got = naiveIntegerMotionSearchSeeded(
              srcY: srcs[f],
              srcYStride: _w,
              ref: refs[f],
              mbRow: mr,
              mbCol: mc,
              centerMv: center,
              mvRateBias: bias,
              sadPerBit: sadPerBit,
            );
            final why = 'mb($mr,$mc) f$f spb$sadPerBit bias$bias c$center';
            expect(
              [got.mv.row, got.mv.col],
              [(cy + bestDy) * 8, (cx + bestDx) * 8],
              reason: why,
            );
            expect(got.sad, bestSad, reason: why);
          }
        }
      }
    }
  });

  test('sad16x16At and sad16x16Subpel match the scalar reference', () {
    for (var f = 0; f < refs.length; f++) {
      for (final (mr, mc) in mbs) {
        for (var k = 0; k < 12; k++) {
          final mv = Mv(r.nextInt(49) - 24, r.nextInt(49) - 24);
          final why = 'mb($mr,$mc) f$f mv(${mv.row},${mv.col})';
          final subpel = sad16x16Subpel(
              srcY: srcs[f],
              srcYStride: _w,
              ref: refs[f],
              mbRow: mr,
              mbCol: mc,
              mv: mv);
          expect(subpel, _refSad(srcs[f], refs[f], mr, mc, mv), reason: why);
          final full = sad16x16At(
              srcY: srcs[f],
              srcYStride: _w,
              ref: refs[f],
              mbRow: mr,
              mbCol: mc,
              dy: mv.row >> 3,
              dx: mv.col >> 3);
          expect(full,
              _refSad(srcs[f], refs[f], mr, mc, Mv(mv.row & ~7, mv.col & ~7)),
              reason: why);
        }
      }
    }
  });

  test('sub-pel refinement matches a scalar six-tap reference', () {
    for (var f = 0; f < refs.length; f++) {
      for (final (mr, mc) in mbs) {
        for (final sadPerBit in [0, 60]) {
          for (final start in [Mv(0, 0), Mv(8, -16), Mv(-24, 16)]) {
            int cost(Mv mv, int sad) => sadPerBit > 0
                ? sad + ((sadPerBit * mvBitCost(mv, defaultMvContext)) >> 8)
                : sad;
            int sadAt(Mv mv) => _refSad(srcs[f], refs[f], mr, mc, mv);
            var best = start;
            var bestSad = sadAt(best);
            var bestCost = cost(best, bestSad);
            for (final step in [4, 2]) {
              while (true) {
                Mv? imp;
                var impSad = bestSad, impCost = bestCost;
                for (var dr = -step; dr <= step; dr += step) {
                  for (var dc = -step; dc <= step; dc += step) {
                    if (dr == 0 && dc == 0) continue;
                    final c = Mv(best.row + dr, best.col + dc);
                    final s = sadAt(c);
                    if (cost(c, s) < impCost) {
                      impCost = cost(c, s);
                      impSad = s;
                      imp = c;
                    }
                  }
                }
                if (imp == null) break;
                best = imp;
                bestSad = impSad;
                bestCost = impCost;
              }
            }
            final got = subPelRefineSearch(
              srcY: srcs[f],
              srcYStride: _w,
              ref: refs[f],
              mbRow: mr,
              mbCol: mc,
              integerMv: start,
              sadPerBit: sadPerBit,
            );
            final why = 'mb($mr,$mc) f$f spb$sadPerBit start$start';
            expect([got.mv.row, got.mv.col], [best.row, best.col], reason: why);
            expect(got.sad, bestSad, reason: why);
          }
        }
      }
    }
  });

  test('fast sub-pel step matches a scalar reference', () {
    for (var f = 0; f < refs.length; f++) {
      for (final (mr, mc) in mbs) {
        for (final sadPerBit in [0, 60]) {
          for (final start in [Mv(0, 0), Mv(8, -16), Mv(-24, 16)]) {
            int cost(Mv mv, int sad) => sadPerBit > 0
                ? sad + ((sadPerBit * mvBitCost(mv, defaultMvContext)) >> 8)
                : sad;
            var best = start;
            var bestSad = _refSad(srcs[f], refs[f], mr, mc, best);
            var bestCost = cost(best, bestSad);
            // libvpx's 5-point step: left, right, up, down, then the
            // diagonal towards the cheaper horizontal and vertical sides.
            for (final step in [4, 2]) {
              final r0 = best.row, c0 = best.col;
              final costs = <int>[];
              var nb = best, nSad = bestSad, nCost = bestCost;
              for (final (dr, dc) in [(0, -1), (0, 1), (-1, 0), (1, 0)]) {
                final m = Mv(r0 + dr * step, c0 + dc * step);
                final sad = _refSad(srcs[f], refs[f], mr, mc, m);
                costs.add(cost(m, sad));
                if (costs.last < nCost) {
                  nb = m;
                  nSad = sad;
                  nCost = costs.last;
                }
              }
              final d = Mv(r0 + (costs[2] < costs[3] ? -step : step),
                  c0 + (costs[0] < costs[1] ? -step : step));
              final dSad = _refSad(srcs[f], refs[f], mr, mc, d);
              if (cost(d, dSad) < nCost) {
                nb = d;
                nSad = dSad;
                nCost = cost(d, dSad);
              }
              best = nb;
              bestSad = nSad;
              bestCost = nCost;
            }
            final got = subPelRefineSearch(
                srcY: srcs[f],
                srcYStride: _w,
                ref: refs[f],
                mbRow: mr,
                mbCol: mc,
                integerMv: start,
                sadPerBit: sadPerBit,
                fast: true);
            final why = 'mb($mr,$mc) f$f spb$sadPerBit start$start';
            expect([got.mv.row, got.mv.col], [best.row, best.col],
                reason: why);
            expect(got.sad, bestSad, reason: why);
          }
        }
      }
    }
  });

  test('a shared mirror filled in slices gives the same SADs', () {
    final ref = refs[1];
    final len = mirrorPlaneLength(ref.y.length);
    final planes = [for (var k = 0; k < 4; k++) Float32List(len)];
    // Uneven slices, as several isolates would fill them.
    final cut = len ~/ 2 + 3;
    for (final (a, b) in [(0, 1000), (1000, cut), (cut, len)]) {
      fillMirrorRows(ref.y, planes, a, b);
    }
    useSharedMirror(ref, planes);
    for (final (mr, mc) in mbs) {
      for (var k = 0; k < 8; k++) {
        final mv = Mv(r.nextInt(49) - 24, r.nextInt(49) - 24);
        expect(
            sad16x16Subpel(
                srcY: srcs[1],
                srcYStride: _w,
                ref: ref,
                mbRow: mr,
                mbCol: mc,
                mv: mv),
            _refSad(srcs[1], ref, mr, mc, mv));
        expect(
            sad16x16At(
                srcY: srcs[1],
                srcYStride: _w,
                ref: ref,
                mbRow: mr,
                mbCol: mc,
                dy: mv.row >> 3,
                dx: mv.col >> 3),
            _refSad(srcs[1], ref, mr, mc, Mv(mv.row & ~7, mv.col & ~7)));
      }
    }
  });
}
