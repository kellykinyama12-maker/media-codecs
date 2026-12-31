@TestOn('vm')
library;

import 'dart:ffi';
import 'dart:math';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';
import 'package:media_codecs/src/vp9_dart/dsp/intrapred.dart';
import 'package:test/test.dart';

import '../vp8/vpx_ref.dart' show VpxRef, vpxRefSkip;

typedef _U8 = Pointer<Uint8>;
typedef _CPred = Void Function(_U8, IntPtr, _U8, _U8);
typedef _DPred = void Function(_U8, int, _U8, _U8);

const _sizes = [4, 8, 16, 32];
const _casesPerFn = 300;

/// libvpx `PREDICTION_MODE` order -> C function name stem.
const _modeNames = [
  'dc', 'v', 'h', 'd45', 'd135', 'd117', 'd153', 'd207', 'd63', 'tm', //
];

/// `dc_pred[left][up]` -> C function name stem.
const _dcNames = [
  ['dc_128', 'dc_top'],
  ['dc_left', 'dc'],
];

/// Random, smooth/gradient, flat or extreme edge pixels.
void _edge(Random r, Uint8List e) {
  switch (r.nextInt(5)) {
    case 0:
      for (var i = 0; i < e.length; i++) {
        e[i] = r.nextInt(256);
      }
    case 1:
      var v = r.nextInt(256);
      for (var i = 0; i < e.length; i++) {
        v = (v + r.nextInt(9) - 4).clamp(0, 255);
        e[i] = v;
      }
    case 2:
      final v0 = r.nextInt(256), slope = r.nextDouble() * 16 - 8;
      for (var i = 0; i < e.length; i++) {
        e[i] = (v0 + slope * i).round().clamp(0, 255);
      }
    case 3:
      e.fillRange(0, e.length, r.nextInt(256));
    default:
      for (var i = 0; i < e.length; i++) {
        e[i] = r.nextBool() ? 255 : 0;
      }
  }
}

void _check(String cName, IntraPredFn dartFn, int bs, Random r) {
  final cFn = VpxRef.instance!.lib.lookupFunction<_CPred, _DPred>(cName);
  const maxStride = 32 + 40, margin = 64;
  const dstLen = margin * 2 + 32 * maxStride;
  // above[-1 .. 2*bs + 8): top-left, above and above-right with slack.
  final edgeLen = 1 + 2 * bs + 8;
  final nDst = calloc<Uint8>(dstLen);
  final nAbove = calloc<Uint8>(edgeLen);
  final nLeft = calloc<Uint8>(2 * bs + 8);
  try {
    final dDst = Uint8List(dstLen);
    final above = Uint8List(edgeLen), left = Uint8List(2 * bs + 8);
    for (var t = 0; t < _casesPerFn; t++) {
      _edge(r, above);
      _edge(r, left);
      if (r.nextInt(4) == 0) above[0] = r.nextInt(256);
      final stride = bs + r.nextInt(maxStride - bs + 1);
      final off = margin + r.nextInt(margin);
      for (var i = 0; i < dstLen; i++) {
        dDst[i] = r.nextInt(256);
      }
      nDst.asTypedList(dstLen).setAll(0, dDst);
      nAbove.asTypedList(edgeLen).setAll(0, above);
      nLeft.asTypedList(left.length).setAll(0, left);

      cFn(nDst + off, stride, nAbove + 1, nLeft);
      dartFn(dDst, off, stride, above, 1, left, 0);

      final cOut = nDst.asTypedList(dstLen);
      for (var i = 0; i < dstLen; i++) {
        if (cOut[i] != dDst[i]) {
          final rel = i - off;
          fail('$cName case $t stride $stride: mismatch at '
              '(${rel % stride}, ${rel ~/ stride}): '
              'C ${cOut[i]} Dart ${dDst[i]}');
        }
      }
    }
  } finally {
    calloc
      ..free(nDst)
      ..free(nAbove)
      ..free(nLeft);
  }
}

void main() {
  group('VP9 intra predictors vs libvpx C', skip: vpxRefSkip, () {
    for (var mode = 0; mode < intraModes; mode++) {
      for (var tx = 0; tx < txSizes; tx++) {
        final bs = _sizes[tx];
        final name = 'vpx_${_modeNames[mode]}_predictor_${bs}x${bs}_c';
        test('pred[$mode][$tx] $name', () {
          _check(name, intraPredTable[mode][tx], bs, Random(mode * 16 + tx));
        });
      }
    }
    for (var left = 0; left < 2; left++) {
      for (var up = 0; up < 2; up++) {
        for (var tx = 0; tx < txSizes; tx++) {
          final bs = _sizes[tx];
          final name = 'vpx_${_dcNames[left][up]}_predictor_${bs}x${bs}_c';
          test('dc_pred[$left][$up][$tx] $name', () {
            _check(name, dcPredTable[left][up][tx], bs,
                Random(1000 + left * 64 + up * 16 + tx));
          });
        }
      }
    }
  });
}
