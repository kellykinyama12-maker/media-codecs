@TestOn('vm')
library;

import 'dart:ffi';
import 'dart:math';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';
import 'package:media_codecs/src/vp9_dart/dsp/convolve.dart';
import 'package:test/test.dart';

import '../vp8/vpx_ref.dart' show VpxRef, vpxRefSkip;

typedef _CConv = Void Function(Pointer<Uint8>, IntPtr, Pointer<Uint8>, IntPtr,
    Pointer<Int16>, Int32, Int32, Int32, Int32, Int32, Int32);
typedef _DConvNative = void Function(Pointer<Uint8>, int, Pointer<Uint8>, int,
    Pointer<Int16>, int, int, int, int, int, int);
typedef _DartConv = void Function(Uint8List, int, int, Uint8List, int, int,
    InterpKernels, int, int, int, int, int, int);

enum _Kind { copy, horiz, vert, twoD }

class _Fn {
  const _Fn(this.cName, this.dart, this.kind);
  final String cName;
  final _DartConv dart;
  final _Kind kind;
}

const _fns = [
  _Fn('vpx_convolve_copy_c', vpxConvolveCopy, _Kind.copy),
  _Fn('vpx_convolve_avg_c', vpxConvolveAvg, _Kind.copy),
  _Fn('vpx_convolve8_c', vpxConvolve8, _Kind.twoD),
  _Fn('vpx_convolve8_avg_c', vpxConvolve8Avg, _Kind.twoD),
  _Fn('vpx_convolve8_horiz_c', vpxConvolve8Horiz, _Kind.horiz),
  _Fn('vpx_convolve8_vert_c', vpxConvolve8Vert, _Kind.vert),
  _Fn('vpx_convolve8_avg_horiz_c', vpxConvolve8AvgHoriz, _Kind.horiz),
  _Fn('vpx_convolve8_avg_vert_c', vpxConvolve8AvgVert, _Kind.vert),
  _Fn('vpx_scaled_2d_c', vpxScaled2d, _Kind.twoD),
  _Fn('vpx_scaled_avg_2d_c', vpxScaledAvg2d, _Kind.twoD),
  _Fn('vpx_scaled_horiz_c', vpxScaledHoriz, _Kind.horiz),
  _Fn('vpx_scaled_vert_c', vpxScaledVert, _Kind.vert),
  _Fn('vpx_scaled_avg_horiz_c', vpxScaledAvgHoriz, _Kind.horiz),
  _Fn('vpx_scaled_avg_vert_c', vpxScaledAvgVert, _Kind.vert),
];

const _sizes = [4, 8, 16, 32, 64];
const _oddSizes = [
  [1, 1], [2, 3], [3, 5], [7, 9], [12, 20], [33, 17], [64, 1], [1, 64], //
  [48, 24], [24, 48], [63, 61], [5, 64],
];

const _nativeCap = 1 << 20;

void main() {
  group('vp9 convolve vs libvpx', skip: vpxRefSkip, () {
    late final DynamicLibrary lib = VpxRef.instance!.lib;
    late final Pointer<Pointer<Int16>> cKernels =
        lib.lookup<Pointer<Int16>>('vp9_filter_kernels');
    final srcN = calloc<Uint8>(_nativeCap), dstN = calloc<Uint8>(_nativeCap);
    tearDownAll(() {
      calloc
        ..free(srcN)
        ..free(dstN);
    });
    var totalCases = 0;
    tearDownAll(() => print('convolve: $totalCases cases checked'));

    test('Dart kernel tables equal vp9_filter_kernels', () {
      expect(vp9FilterKernels.length, 5);
      for (var t = 0; t < 5; t++) {
        final c = cKernels[t].asTypedList(16 * 8);
        for (var p = 0; p < 16; p++) {
          expect(vp9FilterKernels[t][p], c.sublist(p * 8, p * 8 + 8),
              reason: 'set $t position $p');
        }
      }
    });

    for (final fn in _fns) {
      for (var t = 0; t < 5; t++) {
        test('${fn.cName} filter set $t', () {
          final cFn = lib.lookupFunction<_CConv, _DConvNative>(fn.cName);
          final kernels = vp9FilterKernels[t];
          final cK = cKernels[t];
          final r = Random(fn.cName.hashCode * 31 + t);

          void run(int w, int h, int x0, int xs, int y0, int ys) {
            totalCases++;
            // The 8-tap passes start 3 pixels left of / 3 rows above the
            // block and span (((n - 1) * step + phase0) >> 4) + 8 samples
            // (vpx_convolve8_c's intermediate_height for the 2D vertical).
            final filtersX = fn.kind == _Kind.horiz || fn.kind == _Kind.twoD;
            final filtersY = fn.kind == _Kind.vert || fn.kind == _Kind.twoD;
            final cols = filtersX ? (((w - 1) * xs + x0) >> 4) + 8 : w;
            final rows = filtersY ? (((h - 1) * ys + y0) >> 4) + 8 : h;
            if (fn.kind == _Kind.twoD) {
              // C asserts / the 64x135 stack temp in vpx_convolve8_c.
              expect(w <= 64 && h <= 64 && xs <= 64, isTrue);
              expect(ys <= 32 || (ys <= 64 && h <= 32), isTrue);
              expect(rows <= 135, isTrue);
            }
            final left = (filtersX ? 3 : 0) + r.nextInt(5);
            final top = (filtersY ? 3 : 0) + r.nextInt(3);
            final srcStride = left + cols + r.nextInt(20);
            final srcLen = srcStride * (top + rows + r.nextInt(3));
            final srcOff = top * srcStride + left;
            final dstStride = w + r.nextInt(20);
            final dstOff = r.nextInt(3) * dstStride + r.nextInt(8);
            final dstLen = dstOff + h * dstStride + r.nextInt(16);
            expect(srcLen <= _nativeCap && dstLen <= _nativeCap, isTrue);

            final src = Uint8List(srcLen);
            final mode = r.nextInt(3);
            for (var i = 0; i < srcLen; i++) {
              src[i] = mode == 0
                  ? r.nextInt(256)
                  : (mode == 1
                      ? (r.nextBool() ? 0 : 255)
                      : ((i * 7) & 255) ^ r.nextInt(16));
            }
            final dst = Uint8List(dstLen);
            for (var i = 0; i < dstLen; i++) {
              dst[i] = r.nextInt(256);
            }
            srcN.asTypedList(srcLen).setAll(0, src);
            final cDst = dstN.asTypedList(dstLen)..setAll(0, dst);

            cFn(srcN + srcOff, srcStride, dstN + dstOff, dstStride, cK, x0, xs,
                y0, ys, w, h);
            fn.dart(src, srcOff, srcStride, dst, dstOff, dstStride, kernels, x0,
                xs, y0, ys, w, h);
            for (var i = 0; i < dstLen; i++) {
              if (dst[i] != cDst[i]) {
                fail('${fn.cName} set $t w=$w h=$h x0=$x0 xs=$xs y0=$y0 '
                    'ys=$ys: dst[$i] dart=${dst[i]} c=${cDst[i]}');
              }
            }
          }

          final sizes = [
            for (final w in _sizes)
              for (final h in _sizes) [w, h],
            ..._oddSizes,
          ];
          // Unscaled: every sub-pixel position on both axes.
          for (final s in sizes) {
            for (var p = 0; p < 16; p++) {
              run(s[0], s[1], p, 16, (p * 7 + 3) & 15, 16);
              run(s[0], s[1], r.nextInt(16), 16, p, 16);
            }
          }
          // Scaled: arbitrary steps within the C asserts.
          for (var i = 0; i < 400; i++) {
            final s = sizes[r.nextInt(sizes.length)];
            final w = s[0], h = s[1];
            final common = r.nextInt(4) != 0;
            final xs = common ? 8 + r.nextInt(25) : 1 + r.nextInt(64);
            final ys =
                common ? 8 + r.nextInt(25) : 1 + r.nextInt(h <= 32 ? 64 : 32);
            run(w, h, r.nextInt(16), xs, r.nextInt(16), ys);
          }
          // Extreme steps: x1/2 (32) at 64x64 and x1/4 (64) with h <= 32.
          for (var p = 0; p < 16; p++) {
            run(64, 64, p, 32, 15 - p, 32);
            run(64, 32, p, 64, 15 - p, 64);
            run(16, 16, 15 - p, 64, p, 64);
          }
        });
      }
    }
  });
}
