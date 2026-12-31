@TestOn('vm')
library;

import 'dart:ffi';
import 'dart:math';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';
import 'package:media_codecs/src/vp9_dart/dsp/variance.dart';
import 'package:test/test.dart';

import '../vp8/vpx_ref.dart' show VpxRef, vpxRefSkip;

typedef _U8 = Pointer<Uint8>;
typedef _CSad = Uint32 Function(_U8, Int32, _U8, Int32);
typedef _DSad = int Function(_U8, int, _U8, int);
typedef _CSadAvg = Uint32 Function(_U8, Int32, _U8, Int32, _U8);
typedef _DSadAvg = int Function(_U8, int, _U8, int, _U8);
typedef _CSad4d = Void Function(
    _U8, Int32, Pointer<Pointer<Uint8>>, Int32, Pointer<Uint32>);
typedef _DSad4d = void Function(
    _U8, int, Pointer<Pointer<Uint8>>, int, Pointer<Uint32>);
typedef _CVar = Uint32 Function(_U8, Int32, _U8, Int32, Pointer<Uint32>);
typedef _DVar = int Function(_U8, int, _U8, int, Pointer<Uint32>);
typedef _CSubVar = Uint32 Function(
    _U8, Int32, Int32, Int32, _U8, Int32, Pointer<Uint32>);
typedef _DSubVar = int Function(_U8, int, int, int, _U8, int, Pointer<Uint32>);
typedef _CSubAvgVar = Uint32 Function(
    _U8, Int32, Int32, Int32, _U8, Int32, Pointer<Uint32>, _U8);
typedef _DSubAvgVar = int Function(
    _U8, int, int, int, _U8, int, Pointer<Uint32>, _U8);
typedef _CGetVar = Void Function(
    _U8, Int32, _U8, Int32, Pointer<Uint32>, Pointer<Int32>);
typedef _DGetVar = void Function(
    _U8, int, _U8, int, Pointer<Uint32>, Pointer<Int32>);

typedef _CH = Void Function(Pointer<Int16>, IntPtr, Pointer<Int16>);
typedef _DH = void Function(Pointer<Int16>, int, Pointer<Int16>);

const _stride = 100;
const _size = _stride * 80;
const _off = 2 * _stride + 3;

const _sizes = [
  [64, 64], [64, 32], [32, 64], [32, 32], [32, 16], [16, 32], [16, 16], //
  [16, 8], [8, 16], [8, 8], [8, 4], [4, 8], [4, 4],
];

void main() {
  final skip = vpxRefSkip;
  if (skip != null) {
    test('variance', () {}, skip: skip);
    return;
  }
  final lib = VpxRef.instance!.lib;
  final cSrc = calloc<Uint8>(_size), cRef = calloc<Uint8>(_size);
  final cSec = calloc<Uint8>(64 * 64), cSse = calloc<Uint32>(4);
  final cSum = calloc<Int32>(1), cPtrs = calloc<Pointer<Uint8>>(4);
  final cDiff = calloc<Int16>(64 * 80), cCoef = calloc<Int16>(1024);
  final cCoef2 = calloc<Int16>(1024), cMin = calloc<Int32>(2);
  final src = Uint8List(_size), ref = Uint8List(_size);
  final sec = Uint8List(64 * 64);
  final diff = Int16List(64 * 80), coef = Int16List(1100);
  final coef2 = Int16List(1100);
  final r = Random(11);

  tearDownAll(() {
    for (final p in <Pointer>[
      cSrc, cRef, cSec, cSse, cSum, cPtrs, cDiff, cCoef, cCoef2, cMin, //
    ]) {
      calloc.free(p);
    }
  });

  void fillPix() {
    final mode = r.nextInt(3);
    for (var i = 0; i < _size; i++) {
      final a = mode == 0 ? r.nextInt(256) : (i % 37) * 6 + r.nextInt(8);
      final b = mode == 2 ? a : r.nextInt(256);
      src[i] = a;
      ref[i] = mode == 1 ? (a + r.nextInt(9) - 4).clamp(0, 255) : b;
      cSrc[i] = src[i];
      cRef[i] = ref[i];
    }
    for (var i = 0; i < 64 * 64; i++) {
      sec[i] = r.nextInt(256);
      cSec[i] = sec[i];
    }
  }

  test('sad / sad_avg / sad x4d match libvpx', () {
    final dOut = Int32List(4), offs = Int32List(4);
    for (final s in _sizes) {
      final w = s[0], h = s[1];
      final sad = lib.lookupFunction<_CSad, _DSad>('vpx_sad${w}x${h}_c');
      final sadSkip =
          lib.lookupFunction<_CSad, _DSad>('vpx_sad_skip_${w}x${h}_c');
      final sadAvg =
          lib.lookupFunction<_CSadAvg, _DSadAvg>('vpx_sad${w}x${h}_avg_c');
      final sad4d =
          lib.lookupFunction<_CSad4d, _DSad4d>('vpx_sad${w}x${h}x4d_c');
      for (var it = 0; it < 40; it++) {
        fillPix();
        final ro = _off + r.nextInt(8) - 2;
        expect(vpxSad(src, _off, _stride, ref, ro, _stride, w, h),
            sad(cSrc + _off, _stride, cRef + ro, _stride));
        expect(vpxSadSkip(src, _off, _stride, ref, ro, _stride, w, h),
            sadSkip(cSrc + _off, _stride, cRef + ro, _stride));
        expect(vpxSadAvg(src, _off, _stride, ref, ro, _stride, w, h, sec, 0),
            sadAvg(cSrc + _off, _stride, cRef + ro, _stride, cSec));
        for (var k = 0; k < 4; k++) {
          offs[k] = _off + r.nextInt(5) - 2 + (r.nextInt(3) - 1) * _stride;
          cPtrs[k] = cRef + offs[k];
        }
        vpxSadX4d(src, _off, _stride, ref, offs, _stride, w, h, dOut);
        sad4d(cSrc + _off, _stride, cPtrs, _stride, cSse);
        for (var k = 0; k < 4; k++) {
          expect(dOut[k], cSse[k]);
        }
      }
    }
  });

  test('variance / sub-pixel variance match libvpx', () {
    for (final s in _sizes) {
      final w = s[0], h = s[1];
      final v = lib.lookupFunction<_CVar, _DVar>('vpx_variance${w}x${h}_c');
      final sv = lib.lookupFunction<_CSubVar, _DSubVar>(
          'vpx_sub_pixel_variance${w}x${h}_c');
      final sav = lib.lookupFunction<_CSubAvgVar, _DSubAvgVar>(
          'vpx_sub_pixel_avg_variance${w}x${h}_c');
      for (var it = 0; it < 40; it++) {
        fillPix();
        final ro = _off + r.nextInt(8) - 2;
        expect(vpxVariance(src, _off, _stride, ref, ro, _stride, w, h),
            v(cSrc + _off, _stride, cRef + ro, _stride, cSse));
        expect(varSse, cSse[0]);
        final xo = r.nextInt(8), yo = r.nextInt(8);
        expect(
            vpxSubPixelVariance(
                src, _off, _stride, xo, yo, ref, ro, _stride, w, h),
            sv(cSrc + _off, _stride, xo, yo, cRef + ro, _stride, cSse));
        expect(varSse, cSse[0]);
        expect(
            vpxSubPixelAvgVariance(
                src, _off, _stride, xo, yo, ref, ro, _stride, w, h, sec, 0),
            sav(cSrc + _off, _stride, xo, yo, cRef + ro, _stride, cSse, cSec));
        expect(varSse, cSse[0]);
      }
    }
    for (final n in [8, 16]) {
      final gv =
          lib.lookupFunction<_CGetVar, _DGetVar>('vpx_get${n}x${n}var_c');
      for (var it = 0; it < 100; it++) {
        fillPix();
        vpxGetVar(src, _off, _stride, ref, _off + 1, _stride, n, n);
        gv(cSrc + _off, _stride, cRef + _off + 1, _stride, cSse, cSum);
        expect(varSse, cSse[0]);
        expect(varSum, cSum[0]);
      }
    }
    for (final s in [
      [16, 16], [16, 8], [8, 16], [8, 8], //
    ]) {
      final m = lib.lookupFunction<_CVar, _DVar>('vpx_mse${s[0]}x${s[1]}_c');
      fillPix();
      expect(vpxMse(src, _off, _stride, ref, _off, _stride, s[0], s[1]),
          m(cSrc + _off, _stride, cRef + _off, _stride, cSse));
    }
  });

  test('avg / minmax / hadamard / satd / int_pro / vector_var match libvpx',
      () {
    final avg8 =
        lib.lookupFunction<Uint32 Function(_U8, Int32), int Function(_U8, int)>(
            'vpx_avg_8x8_c');
    final avg4 =
        lib.lookupFunction<Uint32 Function(_U8, Int32), int Function(_U8, int)>(
            'vpx_avg_4x4_c');
    final minmax = lib.lookupFunction<
        Void Function(_U8, Int32, _U8, Int32, Pointer<Int32>, Pointer<Int32>),
        void Function(_U8, int, _U8, int, Pointer<Int32>,
            Pointer<Int32>)>('vpx_minmax_8x8_c');
    final h8 = lib.lookupFunction<_CH, _DH>('vpx_hadamard_8x8_c');
    final h16 = lib.lookupFunction<_CH, _DH>('vpx_hadamard_16x16_c');
    final h32 = lib.lookupFunction<_CH, _DH>('vpx_hadamard_32x32_c');
    final satd = lib.lookupFunction<Int32 Function(Pointer<Int16>, Int32),
        int Function(Pointer<Int16>, int)>('vpx_satd_c');
    final proRow = lib.lookupFunction<
        Void Function(Pointer<Int16>, _U8, Int32, Int32),
        void Function(Pointer<Int16>, _U8, int, int)>('vpx_int_pro_row_c');
    final proCol =
        lib.lookupFunction<Int16 Function(_U8, Int32), int Function(_U8, int)>(
            'vpx_int_pro_col_c');
    final vvar = lib.lookupFunction<
        Int32 Function(Pointer<Int16>, Pointer<Int16>, Int32),
        int Function(Pointer<Int16>, Pointer<Int16>, int)>('vpx_vector_var_c');
    for (var it = 0; it < 300; it++) {
      fillPix();
      final o = _off + r.nextInt(30);
      expect(vpxAvg8x8(src, o, _stride), avg8(cSrc + o, _stride));
      expect(vpxAvg4x4(src, o, _stride), avg4(cSrc + o, _stride));
      vpxMinmax8x8(src, o, _stride, ref, o + 1, _stride);
      minmax(cSrc + o, _stride, cRef + o + 1, _stride, cMin, cMin + 1);
      expect([minmaxMin, minmaxMax], [cMin[0], cMin[1]]);
      for (var i = 0; i < 64 * 80; i++) {
        diff[i] = src[i] - ref[i];
        cDiff[i] = diff[i];
      }
      for (final n in [8, 16, 32]) {
        final f = n == 8 ? h8 : (n == 16 ? h16 : h32);
        f(cDiff + 3, 64, cCoef);
        (n == 8
                ? vpxHadamard8x8
                : (n == 16 ? vpxHadamard16x16 : vpxHadamard32x32))(
            diff, 3, 64, coef, 5);
        for (var k = 0; k < n * n; k++) {
          expect(coef[5 + k], cCoef[k], reason: 'hadamard $n coef $k');
        }
        expect(vpxSatd(coef, 5, n * n), satd(cCoef, n * n));
      }
      for (final hgt in [16, 32, 64]) {
        proRow(cCoef, cSrc + 3, _stride, hgt);
        vpxIntProRow(coef, 0, src, 3, _stride, hgt);
        for (var k = 0; k < 16; k++) {
          expect(coef[k], cCoef[k]);
        }
        expect(vpxIntProCol(src, o, hgt), proCol(cSrc + o, hgt));
      }
      for (final bwl in [2, 3, 4]) {
        final n = 4 << bwl;
        for (var k = 0; k < n; k++) {
          coef[k] = r.nextInt(511);
          coef2[k] = r.nextInt(511);
          cCoef[k] = coef[k];
          cCoef2[k] = coef2[k];
        }
        expect(vpxVectorVar(coef, 0, coef2, 0, bwl), vvar(cCoef, cCoef2, bwl));
      }
    }
  });

  test('subtract / block_error / comp_avg_pred match libvpx', () {
    final sub = lib.lookupFunction<
        Void Function(
            Int32, Int32, Pointer<Int16>, IntPtr, _U8, IntPtr, _U8, IntPtr),
        void Function(int, int, Pointer<Int16>, int, _U8, int, _U8,
            int)>('vpx_subtract_block_c');
    final be = lib.lookupFunction<
        Int64 Function(Pointer<Int16>, Pointer<Int16>, IntPtr, Pointer<Int64>),
        int Function(Pointer<Int16>, Pointer<Int16>, int,
            Pointer<Int64>)>('vp9_block_error_c');
    final befp = lib.lookupFunction<
        Int64 Function(Pointer<Int16>, Pointer<Int16>, Int32),
        int Function(
            Pointer<Int16>, Pointer<Int16>, int)>('vp9_block_error_fp_c');
    final cap = lib.lookupFunction<
        Void Function(_U8, _U8, Int32, Int32, _U8, Int32),
        void Function(_U8, _U8, int, int, _U8, int)>('vpx_comp_avg_pred_c');
    final ssz = calloc<Int64>(1);
    final cComp = calloc<Uint8>(64 * 64);
    final comp = Uint8List(64 * 64);
    try {
      for (var it = 0; it < 200; it++) {
        fillPix();
        final s = _sizes[r.nextInt(_sizes.length)];
        sub(s[1], s[0], cDiff, 64, cSrc + _off, _stride, cRef + 1, _stride);
        vpxSubtractBlock(
            s[1], s[0], diff, 0, 64, src, _off, _stride, ref, 1, _stride);
        for (var y = 0; y < s[1]; y++) {
          for (var x = 0; x < s[0]; x++) {
            expect(diff[y * 64 + x], cDiff[y * 64 + x]);
          }
        }
        final n = [16, 64, 256, 1024][r.nextInt(4)];
        for (var k = 0; k < n; k++) {
          coef[k] = r.nextInt(8000) - 4000;
          coef2[k] = coef[k] + r.nextInt(200) - 100;
          cCoef[k] = coef[k];
          cCoef2[k] = coef2[k];
        }
        expect(vp9BlockError(coef, 0, coef2, 0, n), be(cCoef, cCoef2, n, ssz));
        expect(blockErrorSsz, ssz[0]);
        expect(vp9BlockErrorFp(coef, 0, coef2, 0, n), befp(cCoef, cCoef2, n));
        cap(cComp, cSec, s[0], s[1], cRef + _off, _stride);
        vpxCompAvgPred(comp, 0, sec, 0, s[0], s[1], ref, _off, _stride);
        for (var k = 0; k < s[0] * s[1]; k++) {
          expect(comp[k], cComp[k]);
        }
      }
    } finally {
      calloc.free(ssz);
      calloc.free(cComp);
    }
  });
}
