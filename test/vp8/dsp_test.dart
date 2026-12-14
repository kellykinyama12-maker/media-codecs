@TestOn('vm')
library;

import 'dart:ffi';
import 'dart:math';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';
import 'package:media_codecs/src/vp8_dart/encoder/fdct.dart';
import 'package:media_codecs/src/vp8_dart/idct.dart';
import 'package:media_codecs/src/vp8_dart/inter_pred.dart';
import 'package:media_codecs/src/vp8_dart/intra_pred.dart';
import 'package:media_codecs/src/vp8_dart/loop_filter.dart';
import 'package:test/test.dart';

import 'vpx_ref.dart';

typedef _U8 = Pointer<Uint8>;
typedef _S16 = Pointer<Int16>;

/// Scoped native buffers.
class _Mem {
  final _ptrs = <Pointer>[];
  _U8 u8(Uint8List d) {
    final p = calloc<Uint8>(d.length);
    p.asTypedList(d.length).setAll(0, d);
    _ptrs.add(p);
    return p;
  }

  _S16 s16(Int16List d) {
    final p = calloc<Int16>(d.length);
    p.asTypedList(d.length).setAll(0, d);
    _ptrs.add(p);
    return p;
  }

  void free() => _ptrs.forEach(calloc.free);
}

/// Smooth picture with steps and noise, so loop filters take every branch.
Uint8List _picture(Random r, int n) {
  final out = Uint8List(n);
  var v = r.nextInt(256);
  for (var i = 0; i < n; i++) {
    switch (r.nextInt(10)) {
      case 0:
        v = r.nextInt(256);
      case 1 || 2:
        v += r.nextInt(31) - 15;
      default:
        v += r.nextInt(5) - 2;
    }
    v = v.clamp(0, 255);
    out[i] = v;
  }
  return out;
}

Int16List _coeffs(Random r, int n) => Int16List.fromList([
      for (var i = 0; i < n; i++)
        switch (r.nextInt(6)) {
          0 => 0,
          1 => r.nextBool() ? 32767 : -32768,
          2 => r.nextInt(4096) - 2048,
          _ => r.nextInt(128) - 64,
        },
    ]);

void main() {
  group('VP8 DSP matches libvpx', skip: vpxRefSkip, () {
    late final DynamicLibrary lib;
    setUpAll(() => lib = vref.lib);
    final r = Random(42);
    const iters = 3000;

    test('inverse DCT, DC-only IDCT, inverse Walsh', () {
      final idct = lib.lookupFunction<
          Void Function(_S16, _U8, Int32, _U8, Int32),
          void Function(_S16, _U8, int, _U8, int)>('vp8_short_idct4x4llm_c');
      final dcOnly = lib.lookupFunction<
          Void Function(Int16, _U8, Int32, _U8, Int32),
          void Function(int, _U8, int, _U8, int)>('vp8_dc_only_idct_add_c');
      final walsh = lib.lookupFunction<Void Function(_S16, _S16),
          void Function(_S16, _S16)>('vp8_short_inv_walsh4x4_c');
      final walsh1 = lib.lookupFunction<Void Function(_S16, _S16),
          void Function(_S16, _S16)>('vp8_short_inv_walsh4x4_1_c');
      for (var i = 0; i < iters; i++) {
        final m = _Mem();
        try {
          final input = _coeffs(r, 16);
          final pred = _picture(r, 4 * 9);
          final dst = Uint8List(4 * 7);
          final cDst = m.u8(dst);
          idct(m.s16(input), m.u8(pred), 9, cDst, 7);
          idct4x4Add(input, 0, pred, 0, 9, dst, 0, 7);
          expect(dst, cDst.asTypedList(dst.length), reason: 'idct $input');

          final dc = input[0];
          final dst2 = Uint8List(4 * 5);
          final cDst2 = m.u8(dst2);
          dcOnly(dc, m.u8(pred), 9, cDst2, 5);
          dcOnlyIdct4x4Add(dc, pred, 0, 9, dst2, 0, 5);
          expect(dst2, cDst2.asTypedList(dst2.length), reason: 'dc $dc');

          final out = Int16List(256);
          final cOut = m.s16(out);
          walsh(m.s16(input), cOut);
          inverseWalsh4x4(input, 0, out, 0);
          expect(out, cOut.asTypedList(256), reason: 'walsh $input');
          final out1 = Int16List(256);
          final cOut1 = m.s16(out1);
          walsh1(m.s16(input), cOut1);
          inverseWalsh4x4Dc(dc, out1, 0);
          expect(out1, cOut1.asTypedList(256), reason: 'walsh1 $dc');
        } finally {
          m.free();
        }
      }
    });

    test('forward DCT 4x4 / 8x4 and Walsh', () {
      final fns = {
        'vp8_short_fdct4x4_c': shortFdct4x4,
        'vp8_short_fdct8x4_c': shortFdct8x4,
        'vp8_short_walsh4x4_c': shortWalsh4x4,
      };
      for (final MapEntry(key: name, value: dart) in fns.entries) {
        final c = lib.lookupFunction<Void Function(_S16, _S16, Int32),
            void Function(_S16, _S16, int)>(name);
        for (var i = 0; i < iters; i++) {
          final m = _Mem();
          try {
            const pitchShorts = 12;
            // Residuals are 9-bit (pixel minus prediction); the Walsh input
            // is the DC terms, up to about 13 bits.
            final lim = name.contains('walsh') ? 8192 : 512;
            final input = Int16List.fromList([
              for (var k = 0; k < 4 * pitchShorts; k++)
                r.nextInt(3) == 0 ? (r.nextBool() ? lim - 1 : -lim) : r.nextInt(2 * lim) - lim,
            ]);
            final out = Int16List(32);
            final cOut = m.s16(out);
            c(m.s16(input), cOut, pitchShorts * 2);
            dart(input, 0, out, 0, pitchShorts * 2);
            expect(out, cOut.asTypedList(32), reason: '$name $input');
          } finally {
            m.free();
          }
        }
      }
    });

    test('six-tap and bilinear sub-pixel predictors, every size', () {
      final dartFns = {
        'vp8_sixtap_predict4x4_c': (sixtapPredict4x4, 4, 4),
        'vp8_sixtap_predict8x4_c': (sixtapPredict8x4, 8, 4),
        'vp8_sixtap_predict8x8_c': (sixtapPredict8x8, 8, 8),
        'vp8_sixtap_predict16x16_c': (sixtapPredict16x16, 16, 16),
        'vp8_bilinear_predict4x4_c': (bilinearPredict4x4, 4, 4),
        'vp8_bilinear_predict8x4_c': (bilinearPredict8x4, 8, 4),
        'vp8_bilinear_predict8x8_c': (bilinearPredict8x8, 8, 8),
        'vp8_bilinear_predict16x16_c': (bilinearPredict16x16, 16, 16),
      };
      for (final MapEntry(key: name, value: (dart, _, h)) in dartFns.entries) {
        final c = lib.lookupFunction<
            Void Function(_U8, Int32, Int32, Int32, _U8, Int32),
            void Function(_U8, int, int, int, _U8, int)>(name);
        for (var i = 0; i < iters ~/ 4; i++) {
          final m = _Mem();
          try {
            const stride = 32;
            final src = _picture(r, stride * 32);
            final srcOff = 8 * stride + 8;
            final x = r.nextInt(8), y = r.nextInt(8);
            final dst = Uint8List(h * 24);
            final cDst = m.u8(dst);
            c(m.u8(src) + srcOff, stride, x, y, cDst, 24);
            dart(src, srcOff, stride, x, y, dst, 0, 24);
            expect(dst, cDst.asTypedList(dst.length), reason: '$name x=$x y=$y');
          } finally {
            m.free();
          }
        }
      }
    });

    test('intra predictors: 16x16, 8x8 chroma, all 4x4 modes', () {
      final mb = lib.lookupFunction<
          Void Function(Int32, Int32, _U8, _U8, Int32, Int32, _U8, Int32),
          void Function(int, int, _U8, _U8, int, int, _U8, int)>('ref_intra_mb');
      final b4 = lib.lookupFunction<
          Void Function(Int32, _U8, _U8, Uint8, _U8, Int32),
          void Function(int, _U8, _U8, int, _U8, int)>('ref_intra4x4');
      for (var i = 0; i < iters; i++) {
        final m = _Mem();
        try {
          final size = r.nextBool() ? 16 : 8;
          final mode = r.nextInt(4);
          final up = r.nextBool(), left = r.nextBool();
          final above = _picture(r, 1 + size); // [0] is the top-left
          final leftPx = _picture(r, size);
          final dst = Uint8List(size * 20);
          final cDst = m.u8(dst);
          mb(size, mode, m.u8(above) + 1, m.u8(leftPx), up ? 1 : 0,
              left ? 1 : 0, cDst, 20);
          (size == 16 ? predict16x16 : predict8x8)(mode, dst, 0, 20, above, 1,
              leftPx, 0, above[0], up, left);
          expect(dst, cDst.asTypedList(dst.length),
              reason: 'size $size mode $mode up $up left $left');

          final bMode = r.nextInt(10);
          final ab = _picture(r, 8), lf = _picture(r, 4);
          final tl = r.nextInt(256);
          final d4 = Uint8List(4 * 6);
          final cD4 = m.u8(d4);
          b4(bMode, m.u8(ab), m.u8(lf), tl, cD4, 6);
          predict4x4(bMode, d4, 0, 6, tl, ab, 0, lf, 0);
          expect(d4, cD4.asTypedList(d4.length), reason: '4x4 mode $bMode');
        } finally {
          m.free();
        }
      }
    });

    test('loop filters: normal (MB/block, both directions) and simple', () {
      final lf = lib.lookupFunction<
          Void Function(Int32, _U8, _U8, _U8, Int32, Int32, Int32, Int32,
              Int32, Int32),
          void Function(int, _U8, _U8, _U8, int, int, int, int, int,
              int)>('ref_loop_filter');
      final lfs = lib.lookupFunction<Void Function(Int32, _U8, Int32, Int32),
          void Function(int, _U8, int, int)>('ref_loop_filter_simple');
      final normal = [loopFilterMbh, loopFilterMbv, loopFilterBh, loopFilterBv];
      final simple = [
        (Uint8List y, int o, int s, int b) =>
            loopFilterSimpleHorizontalEdge(y, o, s, b),
        (Uint8List y, int o, int s, int b) =>
            loopFilterSimpleVerticalEdge(y, o, s, b),
        loopFilterBhs,
        loopFilterBvs,
      ];
      for (var i = 0; i < iters; i++) {
        final m = _Mem();
        try {
          const ys = 32, uvs = 16;
          final kind = r.nextInt(4);
          final level = r.nextInt(64);
          final interior = 1 + r.nextInt(63);
          final mblim = min(255, (level + 2) * 2 + interior);
          final blim = min(255, level * 2 + interior);
          final hev = r.nextInt(4);
          final y = _picture(r, ys * 32);
          final u = _picture(r, uvs * 16), v = _picture(r, uvs * 16);
          final cy = m.u8(y), cu = m.u8(u), cv = m.u8(v);
          const yo = 8 * ys + 8, uvo = 4 * uvs + 4;
          final withUv = r.nextBool();
          lf(kind, cy + yo, withUv ? cu + uvo : nullptr,
              withUv ? cv + uvo : nullptr, ys, uvs, mblim, blim, interior, hev);
          normal[kind](y, yo, ys, withUv ? u : null, uvo, withUv ? v : null,
              uvo, uvs, LoopFilterInfo(mblim, blim, interior, hev));
          expect(y, cy.asTypedList(y.length), reason: 'normal $kind Y');
          if (withUv) {
            expect(u, cu.asTypedList(u.length), reason: 'normal $kind U');
            expect(v, cv.asTypedList(v.length), reason: 'normal $kind V');
          }

          final ys2 = _picture(r, ys * 32);
          final cys2 = m.u8(ys2);
          final sk = r.nextInt(4);
          lfs(sk, cys2 + yo, ys, blim);
          simple[sk](ys2, yo, ys, blim);
          expect(ys2, cys2.asTypedList(ys2.length), reason: 'simple $sk');
        } finally {
          m.free();
        }
      }
    });
  });
}
