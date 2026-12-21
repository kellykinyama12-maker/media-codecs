@TestOn('vm')
library;

import 'dart:ffi';
import 'dart:math';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';
import 'package:media_codecs/src/vp9_dart/dsp/fwd_txfm.dart';
import 'package:test/test.dart';

import '../vp8/vpx_ref.dart' show VpxRef, vpxRefSkip;

typedef _CFdct = Void Function(Pointer<Int16>, Pointer<Int16>, Int32);
typedef _DFdct = void Function(Pointer<Int16>, Pointer<Int16>, int);
typedef _CFht = Void Function(Pointer<Int16>, Pointer<Int16>, Int32, Int32);
typedef _DFht = void Function(Pointer<Int16>, Pointer<Int16>, int, int);

const _stride = 40;
const _inOff = 3;
const _outOff = 7;

void main() {
  final skip = vpxRefSkip;
  final lib = skip == null ? VpxRef.instance!.lib : null;
  final cIn = calloc<Int16>(_stride * 32 + 64);
  final cOut = calloc<Int16>(32 * 32);
  final input = Int16List(_inOff + _stride * 32);
  final out = Int16List(_outOff + 32 * 32);

  tearDownAll(() {
    calloc.free(cIn);
    calloc.free(cOut);
  });

  // Residuals as the encoder produces them (src - pred in [-255, 255]).
  void fill(Random r, int n) {
    final mode = r.nextInt(4);
    for (var y = 0; y < n; y++) {
      for (var x = 0; x < n; x++) {
        int v;
        switch (mode) {
          case 0:
            v = r.nextInt(511) - 255;
          case 1:
            v = r.nextInt(21) - 10;
          case 2:
            v = r.nextBool() ? 255 : -255;
          default:
            v = r.nextInt(8) == 0 ? r.nextInt(511) - 255 : 0;
        }
        input[_inOff + y * _stride + x] = v;
        cIn[y * _stride + x] = v;
      }
    }
  }

  void check(String name, int n, void Function() c, void Function() d) {
    test('$name matches libvpx', () {
      final r = Random(n * 7919 + name.length);
      for (var it = 0; it < 3000; it++) {
        fill(r, n);
        out.fillRange(0, out.length, 0x5555);
        c();
        d();
        for (var k = 0; k < n * n; k++) {
          if (out[_outOff + k] != cOut[k]) {
            fail('$name iter $it coeff $k: dart ${out[_outOff + k]} '
                'c ${cOut[k]}');
          }
        }
      }
    }, skip: skip);
  }

  if (lib == null) {
    test('forward transforms', () {}, skip: skip);
    return;
  }

  _DFdct fdct(String s) => lib.lookupFunction<_CFdct, _DFdct>(s);
  _DFht fht(String s) => lib.lookupFunction<_CFht, _DFht>(s);

  final c4 = fdct('vpx_fdct4x4_c'), c8 = fdct('vpx_fdct8x8_c');
  final c16 = fdct('vpx_fdct16x16_c'), c32 = fdct('vpx_fdct32x32_c');
  final c32rd = fdct('vpx_fdct32x32_rd_c'), cwht = fdct('vp9_fwht4x4_c');
  final h4 = fht('vp9_fht4x4_c'), h8 = fht('vp9_fht8x8_c');
  final h16 = fht('vp9_fht16x16_c');

  check('fdct4x4', 4, () => c4(cIn, cOut, _stride),
      () => vpxFdct4x4(input, _inOff, _stride, out, _outOff));
  check('fdct8x8', 8, () => c8(cIn, cOut, _stride),
      () => vpxFdct8x8(input, _inOff, _stride, out, _outOff));
  check('fdct16x16', 16, () => c16(cIn, cOut, _stride),
      () => vpxFdct16x16(input, _inOff, _stride, out, _outOff));
  check('fdct32x32', 32, () => c32(cIn, cOut, _stride),
      () => vpxFdct32x32(input, _inOff, _stride, out, _outOff));
  check('fdct32x32_rd', 32, () => c32rd(cIn, cOut, _stride),
      () => vpxFdct32x32(input, _inOff, _stride, out, _outOff, rd: true));
  check('fwht4x4', 4, () => cwht(cIn, cOut, _stride),
      () => vp9Fwht4x4(input, _inOff, _stride, out, _outOff));
  for (var t = 0; t < 4; t++) {
    check('fht4x4 type $t', 4, () => h4(cIn, cOut, _stride, t),
        () => vp9Fht4x4(input, _inOff, _stride, out, _outOff, t));
    check('fht8x8 type $t', 8, () => h8(cIn, cOut, _stride, t),
        () => vp9Fht8x8(input, _inOff, _stride, out, _outOff, t));
    check('fht16x16 type $t', 16, () => h16(cIn, cOut, _stride, t),
        () => vp9Fht16x16(input, _inOff, _stride, out, _outOff, t));
  }
}
