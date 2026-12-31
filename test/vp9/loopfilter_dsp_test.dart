// Cross-checks the Dart VP9 loop filter kernels against libvpx's generic C
// versions (vpx_dsp/loopfilter.c) in the test-only reference DLL.

import 'dart:ffi';
import 'dart:math';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';
import 'package:media_codecs/src/vp9_dart/dsp/loopfilter.dart';
import 'package:test/test.dart';

import '../vp8/vpx_ref.dart' show VpxRef, vpxRefSkip;

typedef _U8 = Pointer<Uint8>;
typedef _CSingle = Void Function(_U8, Int32, _U8, _U8, _U8);
typedef _DSingle = void Function(_U8, int, _U8, _U8, _U8);
typedef _CDual = Void Function(_U8, Int32, _U8, _U8, _U8, _U8, _U8, _U8);
typedef _DDual = void Function(_U8, int, _U8, _U8, _U8, _U8, _U8, _U8);

const _rows = 32, _maxPitch = 64, _cases = 4000;

/// Per-line pixel patterns (16 pixels p7..q7 across the edge).
void _fillLine(Random r, Uint8List s, int i, int step) {
  final mode = r.nextInt(8);
  // Levels on both sides; a step across the edge of up to ~24.
  final a = r.nextInt(256);
  final b = (a + r.nextInt(49) - 24).clamp(0, 255);
  switch (mode) {
    case 0: // fully random
      for (var k = -8; k < 8; k++) {
        s[i + k * step] = r.nextInt(256);
      }
    case 1: // extremes, to hit the int8 clamps
      const ext = [0, 1, 2, 3, 127, 128, 252, 253, 254, 255];
      for (var k = -8; k < 8; k++) {
        s[i + k * step] = ext[r.nextInt(ext.length)];
      }
    case 2 || 3: // flat & flat2: two levels with +-1 noise
      for (var k = -8; k < 8; k++) {
        final base = k < 0 ? a : b;
        s[i + k * step] = (base + r.nextInt(3) - 1).clamp(0, 255);
      }
    case 4: // flat but not flat2: outer pixels deviate
      for (var k = -8; k < 8; k++) {
        final base = k < 0 ? a : b;
        final outer = k < -4 || k >= 4;
        final d = outer && r.nextInt(3) == 0 ? r.nextInt(9) - 4 : 0;
        s[i + k * step] = (base + d + r.nextInt(2)).clamp(0, 255);
      }
    case 5: // small random walk on each side (mask true, flat mostly false)
      var v = a;
      for (var k = -1; k >= -8; k--) {
        s[i + k * step] = v;
        v = (v + r.nextInt(9) - 4).clamp(0, 255);
      }
      v = b;
      for (var k = 0; k < 8; k++) {
        s[i + k * step] = v;
        v = (v + r.nextInt(9) - 4).clamp(0, 255);
      }
    case 6: // high edge variance around the edge, smooth elsewhere
      for (var k = -8; k < 8; k++) {
        s[i + k * step] = ((k < 0 ? a : b) + r.nextInt(3) - 1).clamp(0, 255);
      }
      s[i - 2 * step] = (a + r.nextInt(41) - 20).clamp(0, 255);
      s[i + step] = (b + r.nextInt(41) - 20).clamp(0, 255);
    default: // large step across a flat edge
      final c = r.nextBool() ? r.nextInt(40) : 215 + r.nextInt(41);
      final d = 255 - c;
      for (var k = -8; k < 8; k++) {
        s[i + k * step] = ((k < 0 ? c : d) + r.nextInt(2)).clamp(0, 255);
      }
  }
}

/// A (blimit, limit, thresh) set: either as libvpx's VP9 loop filter derives
/// it from a filter level and sharpness, or arbitrary bytes.
List<int> _params(Random r) {
  if (r.nextInt(4) == 0) {
    return [r.nextInt(256), r.nextInt(256), r.nextInt(256)];
  }
  final lvl = r.nextInt(64), sharp = r.nextInt(8);
  var inside = lvl >> ((sharp > 0 ? 1 : 0) + (sharp > 4 ? 1 : 0));
  if (sharp > 0 && inside > 9 - sharp) inside = 9 - sharp;
  if (inside < 1) inside = 1;
  return [2 * (lvl + 2) + inside, inside, lvl >> 4];
}

void main() {
  group('VP9 loop filter vs libvpx', skip: vpxRefSkip, () {
    late _U8 buf, prm;
    setUpAll(() {
      buf = calloc<Uint8>(_rows * _maxPitch);
      prm = calloc<Uint8>(6);
    });
    tearDownAll(() {
      calloc
        ..free(buf)
        ..free(prm);
    });

    // [lines]: positions filtered; [vertical]: edge orientation.
    void check(
      String name,
      int lines,
      bool vertical,
      bool dualParams,
      int taps,
      void Function(Uint8List s, int off, int pitch, List<int> p0, List<int> p1)
          dart,
      void Function(_U8 s, int pitch) c,
    ) {
      test(name, () {
        final r = Random(name.hashCode);
        // Counts of lines where the outermost written pixel changed, per
        // filter branch: filter4 (p1/q1), filter8 (p2/q2), filter16 (p6/q6).
        final changed = <int, int>{2: 0, 3: 0, 7: 0};
        for (var t = 0; t < _cases; t++) {
          final pitch = 32 + r.nextInt(_maxPitch - 32 + 1);
          final off = (8 + r.nextInt(4)) * pitch + 8 + r.nextInt(4);
          final size = _rows * pitch;
          final s = Uint8List(size);
          for (var k = 0; k < size; k++) {
            s[k] = r.nextInt(256);
          }
          final step = vertical ? 1 : pitch, adv = vertical ? pitch : 1;
          for (var n = 0; n < lines; n++) {
            _fillLine(r, s, off + n * adv, step);
          }
          final p0 = _params(r), p1 = dualParams ? _params(r) : p0;
          prm.asTypedList(6).setAll(0, [...p0, ...p1]);
          final native = buf.asTypedList(size)..setAll(0, s);
          final orig = Uint8List.fromList(s);

          dart(s, off, pitch, p0, p1);
          c(buf + off, pitch);

          if (!_eq(s, native)) {
            final k = _firstDiff(s, native);
            fail('case $t (pitch $pitch, off $off, params $p0 $p1): '
                'first diff at ${k ~/ pitch},${k % pitch}: '
                'dart ${s[k]} c ${native[k]} (orig ${orig[k]})');
          }
          for (var n = 0; n < lines; n++) {
            final i = off + n * adv;
            for (final d in changed.keys.toList()) {
              if (d <= taps && s[i - d * step] != orig[i - d * step]) {
                changed[d] = changed[d]! + 1;
              }
            }
          }
        }
        // Every filter branch must have been exercised.
        expect(changed[2], greaterThan(100), reason: 'filter4');
        if (taps >= 3) expect(changed[3], greaterThan(100), reason: 'filter8');
        if (taps >= 7) expect(changed[7], greaterThan(100), reason: 'filter16');
      });
    }

    final lib = VpxRef.instance?.lib;
    _DSingle single(String n) => lib!.lookupFunction<_CSingle, _DSingle>(n);
    _DDual dual(String n) => lib!.lookupFunction<_CDual, _DDual>(n);
    _U8 at(int k) => prm + k;

    void checkSingle(
      String name,
      int lines,
      bool vertical,
      int taps,
      void Function(Uint8List, int, int, int, int, int) f,
    ) =>
        check(
            name,
            lines,
            vertical,
            false,
            taps,
            (s, off, pitch, p, _) => f(s, off, pitch, p[0], p[1], p[2]),
            (s, pitch) => single(name)(s, pitch, at(0), at(1), at(2)));

    void checkDual(
      String name,
      bool vertical,
      int taps,
      void Function(Uint8List, int, int, int, int, int, int, int, int) f,
    ) =>
        check(
            name,
            16,
            vertical,
            true,
            taps,
            (s, off, pitch, p, q) =>
                f(s, off, pitch, p[0], p[1], p[2], q[0], q[1], q[2]),
            (s, pitch) =>
                dual(name)(s, pitch, at(0), at(1), at(2), at(3), at(4), at(5)));

    checkSingle('vpx_lpf_horizontal_4_c', 8, false, 2, vpxLpfHorizontal4);
    checkDual('vpx_lpf_horizontal_4_dual_c', false, 2, vpxLpfHorizontal4Dual);
    checkSingle('vpx_lpf_vertical_4_c', 8, true, 2, vpxLpfVertical4);
    checkDual('vpx_lpf_vertical_4_dual_c', true, 2, vpxLpfVertical4Dual);
    checkSingle('vpx_lpf_horizontal_8_c', 8, false, 3, vpxLpfHorizontal8);
    checkDual('vpx_lpf_horizontal_8_dual_c', false, 3, vpxLpfHorizontal8Dual);
    checkSingle('vpx_lpf_vertical_8_c', 8, true, 3, vpxLpfVertical8);
    checkDual('vpx_lpf_vertical_8_dual_c', true, 3, vpxLpfVertical8Dual);
    checkSingle('vpx_lpf_horizontal_16_c', 8, false, 7, vpxLpfHorizontal16);
    checkSingle(
        'vpx_lpf_horizontal_16_dual_c', 16, false, 7, vpxLpfHorizontal16Dual);
    checkSingle('vpx_lpf_vertical_16_c', 8, true, 7, vpxLpfVertical16);
    checkSingle(
        'vpx_lpf_vertical_16_dual_c', 16, true, 7, vpxLpfVertical16Dual);
  });
}

bool _eq(Uint8List a, Uint8List b) => _firstDiff(a, b) < 0;

int _firstDiff(Uint8List a, Uint8List b) {
  for (var k = 0; k < a.length; k++) {
    if (a[k] != b[k]) return k;
  }
  return -1;
}
