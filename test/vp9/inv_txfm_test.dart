@TestOn('vm')
library;

import 'dart:ffi';
import 'dart:math';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';
import 'package:media_codecs/src/vp9_dart/dsp/inv_txfm.dart';
import 'package:test/test.dart';

import '../vp8/vpx_ref.dart' show VpxRef, vpxRefSkip;

typedef _I16 = Pointer<Int16>;
typedef _U8 = Pointer<Uint8>;

typedef _CAdd = Void Function(_U8 /* input */, _U8, Int32);
typedef _DAddC = void Function(_U8, _U8, int);
typedef _CIht = Void Function(_U8, _U8, Int32, Int32);
typedef _DIhtC = void Function(_U8, _U8, int, int);
typedef _CEob = Void Function(_U8, _U8, Int32, Int32);
typedef _DEobC = void Function(_U8, _U8, int, int);
typedef _CIhtEob = Void Function(Int32, _U8, _U8, Int32, Int32);
typedef _DIhtEobC = void Function(int, _U8, _U8, int, int);

typedef _DartAdd = void Function(
    Int16List input, int inOff, Uint8List dest, int destOff, int stride);
typedef _DartEob = void Function(Int16List input, int inOff, Uint8List dest,
    int destOff, int stride, int eob);
typedef _DartIhtEob = void Function(Int16List input, int inOff, Uint8List dest,
    int destOff, int stride, int eob, int txType);

const _stride = 48;
const _inOff = 8;
const _destOff = 5;

int _cases = 0;

/// Shared native and Dart buffers for one test run.
class _Bufs {
  _Bufs()
      : cIn = calloc<Int16>(1024),
        cDest = calloc<Uint8>(_destOff + 32 * _stride);

  final _I16 cIn;
  final _U8 cDest;
  final input = Int16List(_inOff + 1024);
  final dest = Uint8List(_destOff + 32 * _stride);

  _U8 get inPtr => cIn.cast<Uint8>();
  _U8 get destPtr => cDest + _destOff;

  void free() {
    calloc.free(cIn);
    calloc.free(cDest);
  }

  /// Fills coefficients of an n x n block, non-zero only in the upper-left
  /// `region` x `region` (dcOnly: only input[0]), and random dest pixels.
  void fill(Random r, int n, int region, {bool dcOnly = false}) {
    input.fillRange(0, input.length, -12345); // garbage outside the block
    input.fillRange(_inOff, _inOff + n * n, 0);
    final mode = r.nextInt(6);
    final rowZeroProb = r.nextInt(3) == 0 ? 0.5 : 0.0;
    for (var y = 0; y < region; y++) {
      if (r.nextDouble() < rowZeroProb) continue;
      for (var x = 0; x < region; x++) {
        if (dcOnly && (x | y) != 0) continue;
        int v;
        switch (mode) {
          case 0: // realistic: magnitude decays with frequency
            final m = max(1, 2048 >> (x + y) ~/ 2);
            v = r.nextInt(2 * m + 1) - m;
          case 1: // full int16 range
            v = r.nextInt(65536) - 32768;
          case 2: // extremes
            const ex = [-32768, 32767, 0, -1, 1, 16384, -16384];
            v = ex[r.nextInt(ex.length)];
          case 3: // sparse moderate
            v = r.nextInt(8) == 0 ? r.nextInt(8193) - 4096 : 0;
          case 4: // mid range
            v = r.nextInt(16385) - 8192;
          default: // single extreme with small others
            v = r.nextInt(16) == 0
                ? (r.nextBool() ? 32767 : -32768)
                : r.nextInt(65) - 32;
        }
        input[_inOff + y * n + x] = v;
      }
    }
    for (var i = 0; i < n * n; i++) {
      cIn[i] = input[_inOff + i];
    }
    final pixMode = r.nextInt(4);
    for (var i = 0; i < dest.length; i++) {
      final p = switch (pixMode) {
        0 => r.nextInt(256),
        1 => r.nextBool() ? 0 : 255,
        2 => 128,
        _ => r.nextInt(16) + (r.nextBool() ? 0 : 240),
      };
      dest[i] = p;
      cDest[i] = p;
    }
  }

  void expectSame(String what) {
    for (var i = 0; i < dest.length; i++) {
      if (dest[i] != cDest[i]) {
        final coeffs = input.sublist(_inOff, _inOff + 64);
        fail('$what: dest[$i] dart=${dest[i]} c=${cDest[i]} '
            '(first coeffs: $coeffs)');
      }
    }
    _cases++;
  }
}

int _casesFor(int n) => n == 32 ? 400 : (n == 16 ? 1500 : 4000);

void _checkAdd(String cName, _DartAdd fn, int n, int region,
    {bool dcOnly = false}) {
  final c = VpxRef.instance!.lib.lookupFunction<_CAdd, _DAddC>(cName);
  final b = _Bufs();
  final r = Random(cName.hashCode);
  try {
    for (var k = 0; k < _casesFor(n); k++) {
      b.fill(r, n, region, dcOnly: dcOnly);
      c(b.inPtr, b.destPtr, _stride);
      fn(b.input, _inOff, b.dest, _destOff, _stride);
      b.expectSame('$cName case $k');
    }
  } finally {
    b.free();
  }
}

/// Region of non-zero coefficients implied by `eob` for an n x n DCT block.
int _regionFor(int n, int eob) => switch (n) {
      4 => 4,
      8 => eob <= 12 ? 4 : 8,
      16 => eob <= 10 ? 4 : (eob <= 38 ? 8 : 16),
      _ => eob <= 34 ? 8 : (eob <= 135 ? 16 : 32),
    };

int _randomEob(Random r, int n) {
  final t = r.nextInt(4);
  if (t == 0) return 1;
  // Bias towards the dispatch thresholds.
  final cuts = switch (n) {
    4 => [2, 16],
    8 => [2, 12, 13, 64],
    16 => [2, 10, 11, 38, 39, 256],
    _ => [2, 34, 35, 135, 136, 1024],
  };
  if (t == 1) return cuts[r.nextInt(cuts.length)];
  return 2 + r.nextInt(n * n - 1);
}

void _checkEob(String cName, _DartEob fn, int n) {
  final c = VpxRef.instance!.lib.lookupFunction<_CEob, _DEobC>(cName);
  final b = _Bufs();
  final r = Random(cName.hashCode);
  try {
    for (var k = 0; k < _casesFor(n); k++) {
      final eob = _randomEob(r, n);
      b.fill(r, n, _regionFor(n, eob), dcOnly: eob == 1);
      c(b.inPtr, b.destPtr, _stride, eob);
      fn(b.input, _inOff, b.dest, _destOff, _stride, eob);
      b.expectSame('$cName eob=$eob case $k');
    }
  } finally {
    b.free();
  }
}

void _checkIht(String cName,
    void Function(Int16List, int, Uint8List, int, int, int) fn, int n) {
  final c = VpxRef.instance!.lib.lookupFunction<_CIht, _DIhtC>(cName);
  final b = _Bufs();
  final r = Random(cName.hashCode);
  try {
    for (var tx = 0; tx < 4; tx++) {
      for (var k = 0; k < _casesFor(n); k++) {
        b.fill(r, n, n);
        c(b.inPtr, b.destPtr, _stride, tx);
        fn(b.input, _inOff, b.dest, _destOff, _stride, tx);
        b.expectSame('$cName tx=$tx case $k');
      }
    }
  } finally {
    b.free();
  }
}

void _checkIhtEob(String cName, _DartIhtEob fn, int n) {
  final c = VpxRef.instance!.lib.lookupFunction<_CIhtEob, _DIhtEobC>(cName);
  final b = _Bufs();
  final r = Random(cName.hashCode);
  try {
    for (var tx = 0; tx < 4; tx++) {
      for (var k = 0; k < _casesFor(n); k++) {
        final eob = _randomEob(r, n);
        // Non-DCT types always use the full transform, any coefficients.
        b.fill(r, n, tx == 0 ? _regionFor(n, eob) : n,
            dcOnly: tx == 0 && eob == 1);
        c(tx, b.inPtr, b.destPtr, _stride, eob);
        fn(b.input, _inOff, b.dest, _destOff, _stride, eob, tx);
        b.expectSame('$cName tx=$tx eob=$eob case $k');
      }
    }
  } finally {
    b.free();
  }
}

void main() {
  group('VP9 inverse transforms vs libvpx C', skip: vpxRefSkip, () {
    tearDownAll(() => print('inv_txfm: $_cases cases compared'));

    final adds = <(String, _DartAdd, int, int, bool)>[
      ('vpx_iwht4x4_16_add_c', iwht4x4_16Add, 4, 4, false),
      ('vpx_iwht4x4_1_add_c', iwht4x4_1Add, 4, 1, true),
      ('vpx_idct4x4_16_add_c', idct4x4_16Add, 4, 4, false),
      ('vpx_idct4x4_1_add_c', idct4x4_1Add, 4, 1, true),
      ('vpx_idct8x8_64_add_c', idct8x8_64Add, 8, 8, false),
      ('vpx_idct8x8_12_add_c', idct8x8_12Add, 8, 4, false),
      ('vpx_idct8x8_1_add_c', idct8x8_1Add, 8, 1, true),
      ('vpx_idct16x16_256_add_c', idct16x16_256Add, 16, 16, false),
      ('vpx_idct16x16_38_add_c', idct16x16_38Add, 16, 8, false),
      ('vpx_idct16x16_10_add_c', idct16x16_10Add, 16, 4, false),
      ('vpx_idct16x16_1_add_c', idct16x16_1Add, 16, 1, true),
      ('vpx_idct32x32_1024_add_c', idct32x32_1024Add, 32, 32, false),
      ('vpx_idct32x32_135_add_c', idct32x32_135Add, 32, 16, false),
      ('vpx_idct32x32_34_add_c', idct32x32_34Add, 32, 8, false),
      ('vpx_idct32x32_1_add_c', idct32x32_1Add, 32, 1, true),
    ];
    for (final (name, fn, n, region, dc) in adds) {
      test(name, () => _checkAdd(name, fn, n, region, dcOnly: dc));
    }

    test('vp9_iht4x4_16_add_c',
        () => _checkIht('vp9_iht4x4_16_add_c', iht4x4_16Add, 4));
    test('vp9_iht8x8_64_add_c',
        () => _checkIht('vp9_iht8x8_64_add_c', iht8x8_64Add, 8));
    test('vp9_iht16x16_256_add_c',
        () => _checkIht('vp9_iht16x16_256_add_c', iht16x16_256Add, 16));

    final eobs = <(String, _DartEob, int)>[
      ('vp9_iwht4x4_add', vp9Iwht4x4Add, 4),
      ('vp9_idct4x4_add', vp9Idct4x4Add, 4),
      ('vp9_idct8x8_add', vp9Idct8x8Add, 8),
      ('vp9_idct16x16_add', vp9Idct16x16Add, 16),
      ('vp9_idct32x32_add', vp9Idct32x32Add, 32),
    ];
    for (final (name, fn, n) in eobs) {
      test(name, () => _checkEob(name, fn, n));
    }

    final ihtEobs = <(String, _DartIhtEob, int)>[
      ('vp9_iht4x4_add', vp9Iht4x4Add, 4),
      ('vp9_iht8x8_add', vp9Iht8x8Add, 8),
      ('vp9_iht16x16_add', vp9Iht16x16Add, 16),
    ];
    for (final (name, fn, n) in ihtEobs) {
      test(name, () => _checkIhtEob(name, fn, n));
    }
  });
}
