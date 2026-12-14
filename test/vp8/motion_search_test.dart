// The encoder's motion search uses Float32x4 SAD and six-tap kernels with
// early exits. They must make exactly the decisions a plain scalar search
// makes; these brute-force references use the scalar SAD helpers.

import 'dart:math';
import 'dart:typed_data';

import 'package:media_codecs/src/vp8_dart/constants/mode_mv_probs.dart'
    show defaultMvContext;
import 'package:media_codecs/src/vp8_dart/encoder/motion_search.dart';
import 'package:media_codecs/src/vp8_dart/encoder/mv_cost.dart';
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
            int sadAt(int dy, int dx) => sad16x16At(
                  srcY: srcs[f],
                  srcYStride: _w,
                  ref: refs[f],
                  mbRow: mr,
                  mbCol: mc,
                  dy: cy + dy,
                  dx: cx + dx,
                );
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

  test('sub-pel refinement matches a scalar six-tap reference', () {
    for (var f = 0; f < refs.length; f++) {
      for (final (mr, mc) in mbs) {
        for (final sadPerBit in [0, 60]) {
          for (final start in [Mv(0, 0), Mv(8, -16), Mv(-24, 16)]) {
            int cost(Mv mv, int sad) => sadPerBit > 0
                ? sad + ((sadPerBit * mvBitCost(mv, defaultMvContext)) >> 8)
                : sad;
            int sadAt(Mv mv) => sad16x16Subpel(
                  srcY: srcs[f],
                  srcYStride: _w,
                  ref: refs[f],
                  mbRow: mr,
                  mbCol: mc,
                  mv: mv,
                );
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
}
