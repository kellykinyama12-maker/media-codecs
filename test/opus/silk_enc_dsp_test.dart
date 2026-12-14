@TestOn('vm')
library;

import 'dart:ffi';
import 'dart:math';
import 'dart:typed_data';

import 'package:media_codecs/src/opus_dart/silk/enc_dsp.dart';
import 'package:media_codecs/src/opus_dart/silk/nlsf.dart';
import 'package:media_codecs/src/opus_dart/silk/pitch_analysis.dart';
import 'package:media_codecs/src/opus_dart/silk/tables.dart';
import 'package:test/test.dart';

import 'opus_ref.dart';

typedef _P = Pointer<Void>;
typedef _I = Pointer<Int32>;
typedef _S = Pointer<Int16>;

final _r = Random(77);

/// Audio-like test signal: silence, quiet/loud noise, periodic, full scale.
Int16List _audio(int n) {
  final kind = _r.nextInt(7);
  final amp = [0, 3, 60, 1000, 8000, 20000, 32767][_r.nextInt(7)];
  final out = Int16List(n);
  if (kind == 0 || amp == 0) {
    if (_r.nextInt(3) == 0) return out;
  }
  final period = 16 + _r.nextInt(300);
  final phase = _r.nextDouble() * 6.28;
  for (var i = 0; i < n; i++) {
    double v;
    switch (kind) {
      case 1:
      case 2:
        v =
            amp *
                (sin(phase + 2 * pi * i / period) +
                    0.5 * sin(2 * phase + 4 * pi * i / period) +
                    0.3 * sin(6 * pi * i / period)) /
                1.8 +
            (_r.nextDouble() - 0.5) * amp * 0.1;
      case 3:
        v = (_r.nextDouble() * 2 - 1) * amp;
      case 4:
        v = _r.nextBool() ? amp.toDouble() : -amp - 1.0;
      case 5:
        // Decaying noise burst.
        v = (_r.nextDouble() * 2 - 1) * amp * exp(-3.0 * i / n);
      default:
        v = (_r.nextInt(2 * amp + 1) - amp).toDouble();
    }
    out[i] = v.round().clamp(-32768, 32767);
  }
  return out;
}

Int16List _rand16(int n, [int bits = 16]) => Int16List.fromList([
  for (var i = 0; i < n; i++) _r.nextInt(1 << bits) - (1 << (bits - 1)),
]);

int _rand32() => _r.nextInt(1 << 32) - (1 << 31);

/// A random stable NLSF vector (Q15) of order [d].
Int16List _nlsf(int d) {
  final v = [for (var i = 0; i < d; i++) 200 + _r.nextInt(32300)]..sort();
  final out = Int16List.fromList(v);
  silkNlsfStabilize(
    out,
    d == 16 ? silk_NLSF_DELTA_MIN_WB_Q15 : silk_NLSF_DELTA_MIN_NB_MB_Q15,
    d,
  );
  return out;
}

final _lpcOrders = [10, 16];
final _anyEvenOrders = [2, 4, 6, 8, 10, 12, 14, 16];

void main() {
  group('SILK encoder DSP matches libopus', skip: opusRefSkip, () {
    late final DynamicLibrary lib;
    late final NativeScope scope;
    setUpAll(() {
      lib = ref.lib;
      scope = NativeScope();
    });
    tearDownAll(() => scope.free());

    test('A2NLSF (from Burg LPC and NLSF2A)', () {
      final c = lib
          .lookupFunction<
            Void Function(_S, _I, Int32),
            void Function(_S, _I, int)
          >('silk_A2NLSF');
      final cn = scope.alloc<Int16>(2 * 24);
      final ca = scope.alloc<Int32>(4 * 24);
      for (var iter = 0; iter < 3000; iter++) {
        final d = iter.isEven
            ? _lpcOrders[_r.nextInt(2)]
            : _anyEvenOrders[_r.nextInt(_anyEvenOrders.length)];
        final a = Int32List(16);
        switch (d == 10 || d == 16 ? iter % 3 : 1 + iter % 2) {
          case 0:
            final q12 = Int16List(16);
            silkNlsf2a(q12, _nlsf(d), d);
            for (var i = 0; i < d; i++) {
              a[i] = q12[i] << 4;
            }
          case 1:
            final x = _audio(4 * (40 + d));
            silkBurgModified(a, x, 0, 107374, 40 + d, 4, d);
          default:
            final bits = 17 + _r.nextInt(8);
            for (var i = 0; i < d; i++) {
              a[i] = _r.nextInt(1 << bits) - (1 << (bits - 1));
            }
        }
        ca.asTypedList(d).setAll(0, a.sublist(0, d));
        c(cn, ca, d);
        final nlsf = Int16List(d);
        silkA2nlsf(nlsf, a, d);
        expect(nlsf, cn.asTypedList(d), reason: 'iter $iter');
        expect(a.sublist(0, d), ca.asTypedList(d), reason: 'iter $iter');
      }
    });

    test('ana_filt_bank_1', () {
      final c = lib
          .lookupFunction<
            Void Function(_S, _I, _S, _S, Int32),
            void Function(_S, _I, _S, _S, int)
          >('silk_ana_filt_bank_1');
      final cs = scope.alloc<Int32>(8);
      final cl = scope.alloc<Int16>(2 * 480);
      final ch = scope.alloc<Int16>(2 * 480);
      final s = Int32List(2);
      for (var iter = 0; iter < 1000; iter++) {
        if (iter % 10 == 0) {
          s.fillRange(0, 2, 0);
          cs.asTypedList(2).fillRange(0, 2, 0);
        }
        final n = 2 * (1 + _r.nextInt(480));
        final x = _audio(n);
        c(scope.int16s(x), cs, cl, ch, n);
        final l = Int16List(n ~/ 2), h = Int16List(n ~/ 2);
        silkAnaFiltBank1(x, 0, s, l, 0, h, 0, n);
        expect(l, cl.asTypedList(n ~/ 2), reason: 'iter $iter');
        expect(h, ch.asTypedList(n ~/ 2), reason: 'iter $iter');
        expect(s, cs.asTypedList(2), reason: 'iter $iter');
      }
    });

    (List<int>, List<int>) biquad() {
      if (_r.nextBool()) {
        final ind = _r.nextInt(5);
        return (
          silk_Transition_LP_B_Q28.sublist(ind * 3, ind * 3 + 3),
          silk_Transition_LP_A_Q28.sublist(ind * 2, ind * 2 + 2),
        );
      }
      final rr = 0.5 + 0.499 * _r.nextDouble();
      final th = _r.nextDouble() * pi;
      final g = (1 - rr) * (1 - rr) * (0.5 + _r.nextDouble());
      const q = 1 << 28;
      return (
        [(g * q).round(), (2 * g * q).round(), (g * q).round()],
        [(-2 * rr * cos(th) * q).round(), (rr * rr * q).round()],
      );
    }

    test('biquad_alt_stride1 / stride2', () {
      final c1 = lib
          .lookupFunction<
            Void Function(_S, _I, _I, _I, _S, Int32),
            void Function(_S, _I, _I, _I, _S, int)
          >('silk_biquad_alt_stride1');
      final c2 = lib
          .lookupFunction<
            Void Function(_S, _I, _I, _I, _S, Int32),
            void Function(_S, _I, _I, _I, _S, int)
          >('silk_biquad_alt_stride2_c');
      final cs = scope.alloc<Int32>(16);
      final co = scope.alloc<Int16>(2 * 1000);
      for (var iter = 0; iter < 2000; iter++) {
        final stride2 = iter.isOdd;
        final (b, a) = biquad();
        final len = 1 + _r.nextInt(480);
        final ns = stride2 ? 4 : 2;
        final s = Int32List.fromList([
          for (var i = 0; i < ns; i++) _r.nextInt(1 << 20) - (1 << 19),
        ]);
        cs.asTypedList(ns).setAll(0, s);
        final x = _audio(stride2 ? 2 * len : len);
        (stride2 ? c2 : c1)(
          scope.int16s(x),
          scope.int32s(b),
          scope.int32s(a),
          cs,
          co,
          len,
        );
        final o = Int16List(x.length);
        (stride2 ? silkBiquadAltStride2 : silkBiquadAltStride1)(
          x,
          0,
          b,
          a,
          s,
          o,
          0,
          len,
        );
        expect(o, co.asTypedList(x.length), reason: 'iter $iter');
        expect(s, cs.asTypedList(ns), reason: 'iter $iter');
      }
    });

    test('sigm_Q15', () {
      final c = lib.lookupFunction<Int32 Function(Int32), int Function(int)>(
        'silk_sigm_Q15',
      );
      for (var x = -400; x <= 400; x++) {
        expect(silkSigmQ15(x), c(x), reason: 'in $x');
      }
    });

    test('insertion_sort_increasing / decreasing_int16', () {
      final ci = lib
          .lookupFunction<
            Void Function(_I, _I, Int32, Int32),
            void Function(_I, _I, int, int)
          >('silk_insertion_sort_increasing');
      final cd = lib
          .lookupFunction<
            Void Function(_S, _I, Int32, Int32),
            void Function(_S, _I, int, int)
          >('silk_insertion_sort_decreasing_int16');
      final cidx = scope.alloc<Int32>(4 * 200);
      for (var iter = 0; iter < 2000; iter++) {
        final l = 1 + _r.nextInt(150);
        final k = 1 + _r.nextInt(min(l, 24));
        final idx = Int32List(k);
        if (iter.isEven) {
          final a = Int32List.fromList([
            for (var i = 0; i < l; i++)
              iter % 4 == 0 ? _r.nextInt(20) : _rand32(),
          ]);
          final ca = scope.int32s(a);
          ci(ca, cidx, l, k);
          silkInsertionSortIncreasing(a, idx, l, k);
          expect(a, ca.asTypedList(l), reason: 'iter $iter');
        } else {
          final a = iter % 4 == 1
              ? Int16List.fromList([for (var i = 0; i < l; i++) _r.nextInt(9)])
              : _rand16(l);
          final ca = scope.int16s(a);
          cd(ca, cidx, l, k);
          silkInsertionSortDecreasingInt16(a, idx, l, k);
          expect(a, ca.asTypedList(l), reason: 'iter $iter');
        }
        expect(idx, cidx.asTypedList(k), reason: 'iter $iter');
      }
    });

    test('autocorr, schur, schur64, k2a, k2a_Q16', () {
      final cAuto = lib
          .lookupFunction<
            Void Function(_I, _I, _S, Int32, Int32, Int32),
            void Function(_I, _I, _S, int, int, int)
          >('silk_autocorr');
      final cSchur = lib
          .lookupFunction<
            Int32 Function(_S, _I, Int32),
            int Function(_S, _I, int)
          >('silk_schur');
      final cSchur64 = lib
          .lookupFunction<
            Int32 Function(_I, _I, Int32),
            int Function(_I, _I, int)
          >('silk_schur64');
      final cK2a = lib
          .lookupFunction<
            Void Function(_I, _S, Int32),
            void Function(_I, _S, int)
          >('silk_k2a');
      final cK2aQ16 = lib
          .lookupFunction<
            Void Function(_I, _I, Int32),
            void Function(_I, _I, int)
          >('silk_k2a_Q16');
      final cres = scope.alloc<Int32>(4 * 32);
      final cscale = scope.alloc<Int32>(4);
      final crc = scope.alloc<Int16>(2 * 32);
      final crc32 = scope.alloc<Int32>(4 * 32);
      final ca = scope.alloc<Int32>(4 * 32);
      for (var iter = 0; iter < 2000; iter++) {
        final n = 30 + _r.nextInt(450);
        final order = 1 + _r.nextInt(24);
        final count = order + 1;
        final x = _audio(n);
        cAuto(cres, cscale, scope.int16s(x), n, count, 0);
        final res = Int32List(count);
        final scale = silkAutocorr(res, x, 0, n, count);
        expect(scale, cscale.value, reason: 'iter $iter');
        expect(res, cres.asTypedList(count), reason: 'iter $iter');
        if (iter % 3 == 0) {
          // Unnormalised (but valid) correlations exercise other shifts.
          final sh = _r.nextInt(8);
          for (var i = 0; i < count; i++) {
            res[i] >>= sh;
          }
        } else if (iter % 3 == 1) {
          // Synthetic: any c[0] magnitude, occasionally |c[k]| >= c[0].
          res[0] = iter % 12 == 1 ? 0 : 1 + _r.nextInt(0x7FFF0000);
          for (var i = 1; i < count; i++) {
            final lim = _r.nextInt(8) == 0 ? res[0] * 2 : res[0];
            res[i] = (_r.nextDouble() * 2 - 1) * lim ~/ 1;
            if (res[i] > 0x7FFFFFFF) res[i] = 0x7FFFFFFF;
            if (res[i] < -0x7FFFFFFF) res[i] = -0x7FFFFFFF;
          }
        }
        // White-noise correction as done by the encoder.
        if (res[0] < 0x7FFF0000 && iter % 12 != 1) {
          res[0] += (res[0] >> 16) + 1;
        }
        cres.asTypedList(count).setAll(0, res);

        final rc = Int16List(order);
        final e = silkSchur(rc, res, order);
        expect(e, cSchur(crc, cres, order), reason: 'iter $iter');
        expect(rc, crc.asTypedList(order), reason: 'iter $iter');
        final rc32 = Int32List(order);
        final e64 = silkSchur64(rc32, res, order);
        expect(e64, cSchur64(crc32, cres, order), reason: 'iter $iter');
        expect(rc32, crc32.asTypedList(order), reason: 'iter $iter');

        final a = Int32List(order);
        ca.asTypedList(order).fillRange(0, order, 0);
        silkK2a(a, rc, order);
        cK2a(ca, crc, order);
        expect(a, ca.asTypedList(order), reason: 'iter $iter');
        a.fillRange(0, order, 0);
        ca.asTypedList(order).fillRange(0, order, 0);
        silkK2aQ16(a, rc32, order);
        cK2aQ16(ca, crc32, order);
        expect(a, ca.asTypedList(order), reason: 'iter $iter');
      }
    });

    test('apply_sine_window', () {
      final c = lib
          .lookupFunction<
            Void Function(_S, _S, Int32, Int32),
            void Function(_S, _S, int, int)
          >('silk_apply_sine_window');
      final cw = scope.alloc<Int16>(2 * 120);
      for (var iter = 0; iter < 2000; iter++) {
        final len = 16 + 4 * _r.nextInt(27);
        final type = 1 + _r.nextInt(2);
        final x = _audio(len);
        c(cw, scope.int16s(x), type, len);
        final w = Int16List(len);
        silkApplySineWindow(w, 0, x, 0, type, len);
        expect(w, cw.asTypedList(len), reason: 'iter $iter');
      }
    });

    test('warped_autocorrelation', () {
      final c = lib
          .lookupFunction<
            Void Function(_I, _I, _S, Int32, Int32, Int32),
            void Function(_I, _I, _S, int, int, int)
          >('silk_warped_autocorrelation_FIX_c');
      final cc = scope.alloc<Int32>(4 * 25);
      final cs = scope.alloc<Int32>(4);
      for (var iter = 0; iter < 1500; iter++) {
        final len = 1 + _r.nextInt(480);
        final order = 2 * (1 + _r.nextInt(12));
        final warp = _r.nextInt(3) == 0 ? 0 : _r.nextInt(25000);
        final x = _audio(len);
        c(cc, cs, scope.int16s(x), warp, len, order);
        final corr = Int32List(order + 1);
        final scale = silkWarpedAutocorrelation(corr, x, 0, warp, len, order);
        expect(scale, cs.value, reason: 'iter $iter');
        expect(corr, cc.asTypedList(order + 1), reason: 'iter $iter');
      }
    });

    test('burg_modified', () {
      final c = lib
          .lookupFunction<
            Void Function(_I, _I, _I, _S, Int32, Int32, Int32, Int32, Int32),
            void Function(_I, _I, _I, _S, int, int, int, int, int)
          >('silk_burg_modified_c');
      final cn = scope.alloc<Int32>(4);
      final cq = scope.alloc<Int32>(4);
      final ca = scope.alloc<Int32>(4 * 24);
      const gains = [107374, 1073741, 10737418, 1 << 26, 1 << 28];
      for (var iter = 0; iter < 3000; iter++) {
        final d = iter.isEven ? _lpcOrders[_r.nextInt(2)] : 1 + _r.nextInt(16);
        final nb = _r.nextBool() ? 4 : 2;
        final sub = [40, 60, 80][_r.nextInt(3)] + d;
        if (sub * nb > 384) continue;
        final x = _audio(sub * nb);
        if (iter % 5 == 0) {
          // Very quiet input: exercises the negative rshifts paths.
          for (var i = 0; i < x.length; i++) {
            x[i] = x[i] >> (8 + _r.nextInt(8));
          }
        }
        final g = gains[_r.nextInt(gains.length)];
        c(cn, cq, ca, scope.int16s(x), g, sub, nb, d, 0);
        final a = Int32List(d);
        final (nrg, q) = silkBurgModified(a, x, 0, g, sub, nb, d);
        expect(a, ca.asTypedList(d), reason: 'iter $iter');
        expect(nrg, cn.value, reason: 'iter $iter');
        expect(q, cq.value, reason: 'iter $iter');
      }
    });

    test('corrMatrix / corrVector / residual_energy16_covar / regularize', () {
      final cMat = lib
          .lookupFunction<
            Void Function(_S, Int32, Int32, _I, _I, _I, Int32),
            void Function(_S, int, int, _I, _I, _I, int)
          >('silk_corrMatrix_FIX');
      final cVec = lib
          .lookupFunction<
            Void Function(_S, _S, Int32, Int32, _I, Int32, Int32),
            void Function(_S, _S, int, int, _I, int, int)
          >('silk_corrVector_FIX');
      final cRes = lib
          .lookupFunction<
            Int32 Function(_S, _I, _I, Int32, Int32, Int32),
            int Function(_S, _I, _I, int, int, int)
          >('silk_residual_energy16_covar_FIX');
      final cReg = lib
          .lookupFunction<
            Void Function(_I, _I, Int32, Int32),
            void Function(_I, _I, int, int)
          >('silk_regularize_correlations_FIX');
      final cxx = scope.alloc<Int32>(4 * 256);
      final cxt = scope.alloc<Int32>(4 * 16);
      final cnrg = scope.alloc<Int32>(4);
      final csh = scope.alloc<Int32>(4);
      for (var iter = 0; iter < 2000; iter++) {
        final order = iter.isEven ? 5 : 1 + _r.nextInt(16);
        final l = [40, 60, 80, 120, 160][_r.nextInt(5)];
        final x = _audio(l + order - 1);
        final t = iter % 3 == 0 ? _audio(l) : x.sublist(order - 1);
        final cX = scope.int16s(x);
        cMat(cX, l, order, cxx, cnrg, csh, 0);
        final xx = Int32List(order * order);
        final (nrg, sh) = silkCorrMatrix(x, 0, l, order, xx, 0);
        expect(xx, cxx.asTypedList(order * order), reason: 'iter $iter');
        expect(nrg, cnrg.value, reason: 'iter $iter');
        expect(sh, csh.value, reason: 'iter $iter');

        final rs = _r.nextInt(3) == 0 ? sh + _r.nextInt(3) : sh;
        cVec(cX, scope.int16s(t), l, order, cxt, rs, 0);
        final xt = Int32List(order);
        silkCorrVector(x, 0, t, 0, l, order, xt, 0, rs);
        expect(xt, cxt.asTypedList(order), reason: 'iter $iter');

        final cq = 1 + _r.nextInt(15);
        final coef = _rand16(order, 1 + _r.nextInt(16));
        final wxx = nrg;
        final e = silkResidualEnergy16Covar(
          coef,
          0,
          xx,
          0,
          xt,
          0,
          wxx,
          order,
          cq,
        );
        expect(
          e,
          cRes(scope.int16s(coef), cxx, cxt, wxx, order, cq),
          reason: 'iter $iter',
        );

        final noise = _r.nextInt(1 << 20);
        final x0 = Int32List.fromList([nrg]);
        final cx0 = scope.int32s(x0);
        silkRegularizeCorrelations(xx, x0, noise, order);
        cReg(cxx, cx0, noise, order);
        expect(xx, cxx.asTypedList(order * order), reason: 'iter $iter');
        expect(x0, cx0.asTypedList(1), reason: 'iter $iter');
      }
    });

    test('residual_energy', () {
      final c = lib
          .lookupFunction<
            Void Function(_I, _I, _S, _S, _I, Int32, Int32, Int32, Int32),
            void Function(_I, _I, _S, _S, _I, int, int, int, int)
          >('silk_residual_energy_FIX');
      final cn = scope.alloc<Int32>(16);
      final cq = scope.alloc<Int32>(16);
      for (var iter = 0; iter < 1500; iter++) {
        final order = _lpcOrders[_r.nextInt(2)];
        final nb = _r.nextBool() ? 4 : 2;
        final sub = [40, 60, 80][_r.nextInt(3)];
        final x = _audio(nb * (order + sub));
        final a = Int16List(32);
        silkNlsf2a(a, _nlsf(order), order);
        silkNlsf2a(a, _nlsf(order), order, 16);
        final gains = Int32List.fromList([
          for (var i = 0; i < 4; i++) 1 + _r.nextInt(0x7FFFFFFF),
        ]);
        c(
          cn,
          cq,
          scope.int16s(x),
          scope.int16s(a),
          scope.int32s(gains),
          sub,
          nb,
          order,
          0,
        );
        final nrgs = Int32List(4), q = Int32List(4);
        silkResidualEnergy(nrgs, q, x, 0, a, gains, sub, nb, order);
        expect(nrgs.sublist(0, nb), cn.asTypedList(nb), reason: 'iter $iter');
        expect(q.sublist(0, nb), cq.asTypedList(nb), reason: 'iter $iter');
      }
    });

    test('vector ops: scale_copy_vector16, scale_vector32, inner prods', () {
      final cCopy = lib
          .lookupFunction<
            Void Function(_S, _S, Int32, Int32),
            void Function(_S, _S, int, int)
          >('silk_scale_copy_vector16');
      final cScale = lib
          .lookupFunction<
            Void Function(_I, Int32, Int32),
            void Function(_I, int, int)
          >('silk_scale_vector32_Q26_lshift_18');
      final cIp16 = lib
          .lookupFunction<
            Int64 Function(_S, _S, Int32),
            int Function(_S, _S, int)
          >('silk_inner_prod16_c');
      final cIpA = lib
          .lookupFunction<
            Int32 Function(_S, _S, Int32, Int32),
            int Function(_S, _S, int, int)
          >('silk_inner_prod_aligned');
      final co = scope.alloc<Int16>(2 * 500);
      for (var iter = 0; iter < 2000; iter++) {
        final n = 1 + _r.nextInt(480);
        final x = _audio(n), y = _audio(n);
        final g = _r.nextInt(1 << 17);
        cCopy(co, scope.int16s(x), g, n);
        final o = Int16List(n);
        silkScaleCopyVector16(o, 0, x, 0, g, n);
        expect(o, co.asTypedList(n), reason: 'iter $iter');

        final v = Int32List.fromList([for (var i = 0; i < n; i++) _rand32()]);
        final gq26 = _r.nextInt(1 << 27) - (1 << 26);
        final cv = scope.int32s(v);
        cScale(cv, gq26, n);
        silkScaleVector32Q26Lshift18(v, 0, gq26, n);
        expect(v, cv.asTypedList(n), reason: 'iter $iter');

        final cx = scope.int16s(x), cy = scope.int16s(y);
        expect(silkInnerProd16(x, 0, y, 0, n), cIp16(cx, cy, n));
        expect(silkInnerProdAligned(x, 0, y, 0, n), cIpA(cx, cy, n, 0));
      }
    });

    test('interpolate', () {
      final c = lib
          .lookupFunction<
            Void Function(_S, _S, _S, Int32, Int32),
            void Function(_S, _S, _S, int, int)
          >('silk_interpolate');
      final co = scope.alloc<Int16>(2 * 16);
      for (var iter = 0; iter < 1000; iter++) {
        final d = _lpcOrders[_r.nextInt(2)];
        final x0 = iter.isEven ? _nlsf(d) : _rand16(16);
        final x1 = iter.isEven ? _nlsf(d) : _rand16(16);
        final f = _r.nextInt(5);
        c(co, scope.int16s(x0), scope.int16s(x1), f, d);
        final o = Int16List(d);
        silkInterpolate(o, x0, x1, f, d);
        expect(o, co.asTypedList(d), reason: 'iter $iter');
      }
    });

    test('LTP_analysis_filter / find_LTP', () {
      final cFilt = lib
          .lookupFunction<
            Void Function(_S, _S, _S, _I, _I, Int32, Int32, Int32),
            void Function(_S, _S, _S, _I, _I, int, int, int)
          >('silk_LTP_analysis_filter_FIX');
      final cFind = lib
          .lookupFunction<
            Void Function(_I, _I, _S, _I, Int32, Int32, Int32),
            void Function(_I, _I, _S, _I, int, int, int)
          >('silk_find_LTP_FIX');
      final cres = scope.alloc<Int16>(2 * 4 * 400);
      final cXX = scope.alloc<Int32>(4 * 100);
      final cxX = scope.alloc<Int32>(4 * 20);
      for (var iter = 0; iter < 1500; iter++) {
        final fs = [8, 12, 16][_r.nextInt(3)];
        final nb = _r.nextBool() ? 4 : 2;
        final sub = 5 * fs;
        final pre = _lpcOrders[_r.nextInt(2)];
        final maxLag = 18 * fs;
        final hist = maxLag + 2 + pre;
        final x = _audio(hist + nb * sub + pre + 8);
        final pitch = [
          for (var k = 0; k < nb; k++) 2 * fs + _r.nextInt(maxLag - 2 * fs + 1),
        ];
        final coef = Int16List.fromList([
          for (var i = 0; i < 5 * nb; i++)
            _r.nextInt(3) == 0
                ? _r.nextInt(65536) - 32768
                : _r.nextInt(16384) - 4096,
        ]);
        final inv = Int32List.fromList([
          for (var k = 0; k < nb; k++) 1 + _r.nextInt(1 << 22),
        ]);
        final cx = scope.int16s(x);
        final cxOff = Pointer<Int16>.fromAddress(cx.address + 2 * hist);
        final cpitch = scope.int32s(pitch);
        final n = nb * (sub + pre);
        cFilt(
          cres,
          cxOff,
          scope.int16s(coef),
          cpitch,
          scope.int32s(inv),
          sub,
          nb,
          pre,
        );
        final res = Int16List(n);
        silkLtpAnalysisFilter(res, x, hist, coef, pitch, inv, sub, nb, pre);
        expect(res, cres.asTypedList(n), reason: 'iter $iter');

        cFind(cXX, cxX, cxOff, cpitch, sub, nb, 0);
        final xx = Int32List(25 * nb), xX = Int32List(5 * nb);
        silkFindLtp(xx, xX, x, hist, pitch, sub, nb);
        expect(xx, cXX.asTypedList(25 * nb), reason: 'iter $iter');
        expect(xX, cxX.asTypedList(5 * nb), reason: 'iter $iter');
      }
    });

    test('find_LPC', () {
      // Field offsets in silk_encoder_state (gcc, this DLL's build flags).
      const size = 7192;
      const offSubfrLength = 4588;
      const offPredictLpcOrder = 4640;
      const offNbSubfr = 4580;
      const offUseInterp = 4632;
      const offFirstFrame = 4664;
      const offPrevNlsf = 4500;
      const offInterpCoef = 4783;
      const offArch = 5108;
      final c = lib
          .lookupFunction<
            Void Function(_P, _S, _S, Int32),
            void Function(_P, _S, _S, int)
          >('silk_find_LPC_FIX');
      final st = scope.alloc<Uint8>(size);
      final cn = scope.alloc<Int16>(2 * 16);
      const gains = [107374, 1073741, 10737418, 1 << 26];
      for (var iter = 0; iter < 1500; iter++) {
        final order = _lpcOrders[_r.nextInt(2)];
        final nb = iter % 3 == 0 ? 2 : 4;
        final sub = [40, 60, 80][_r.nextInt(3)];
        final useInterp = _r.nextInt(4) != 0;
        final first = _r.nextInt(5) == 0;
        final prev = _nlsf(order);
        final x = _audio(nb * (sub + order));
        if (iter % 4 == 1) {
          // Quiet first half, loud second half.
          for (var i = 0; i < x.length ~/ 2; i++) {
            x[i] = x[i] >> (2 + _r.nextInt(10));
          }
        }
        final g = gains[_r.nextInt(gains.length)];
        final bytes = st.asTypedList(size)..fillRange(0, size, 0);
        final view = ByteData.sublistView(bytes);
        view.setInt32(offSubfrLength, sub, Endian.little);
        view.setInt32(offPredictLpcOrder, order, Endian.little);
        view.setInt32(offNbSubfr, nb, Endian.little);
        view.setInt32(offUseInterp, useInterp ? 1 : 0, Endian.little);
        view.setInt32(offFirstFrame, first ? 1 : 0, Endian.little);
        view.setInt32(offArch, 0, Endian.little);
        for (var i = 0; i < order; i++) {
          view.setInt16(offPrevNlsf + 2 * i, prev[i], Endian.little);
        }
        c(st.cast(), cn, scope.int16s(x), g);
        final nlsf = Int16List(order);
        final coef = silkFindLpc(
          nlsf,
          x,
          0,
          g,
          useInterpolatedNLSFs: useInterp,
          firstFrameAfterReset: first,
          predictLPCOrder: order,
          subfrLength: sub,
          nbSubfr: nb,
          prevNLSFqQ15: prev,
        );
        expect(coef, view.getInt8(offInterpCoef), reason: 'iter $iter');
        expect(nlsf, cn.asTypedList(order), reason: 'iter $iter');
      }
    });

    test('LP_variable_cutoff', () {
      final c = lib
          .lookupFunction<
            Void Function(_P, _S, Int32),
            void Function(_P, _S, int)
          >('silk_LP_variable_cutoff');
      final cst = scope.alloc<Int32>(20);
      final cf = scope.alloc<Int16>(2 * 320);
      final st = SilkLpState();
      for (var iter = 0; iter < 2000; iter++) {
        if (iter % 20 == 0) {
          st.inLpState.fillRange(0, 2, 0);
          st.transitionFrameNo = _r.nextInt(silkTransitionFrames + 1);
          st.mode = [-2, -1, 0, 1, 2][_r.nextInt(5)];
          st.savedFsKHz = 0;
        }
        final cs = cst.asTypedList(5)
          ..[0] = st.inLpState[0]
          ..[1] = st.inLpState[1]
          ..[2] = st.transitionFrameNo
          ..[3] = st.mode
          ..[4] = st.savedFsKHz;
        final len = [80, 160, 240, 320][_r.nextInt(4)];
        final x = _audio(len);
        cf.asTypedList(len).setAll(0, x);
        c(cst.cast(), cf, len);
        silkLpVariableCutoff(st, x, 0, len);
        expect(x, cf.asTypedList(len), reason: 'iter $iter');
        expect(
          [st.inLpState[0], st.inLpState[1], st.transitionFrameNo, st.mode],
          cs.sublist(0, 4),
          reason: 'iter $iter',
        );
      }
    });

    test('resampler_down2 / down2_3', () {
      final c2 = lib
          .lookupFunction<
            Void Function(_I, _S, _S, Int32),
            void Function(_I, _S, _S, int)
          >('silk_resampler_down2');
      final c23 = lib
          .lookupFunction<
            Void Function(_I, _S, _S, Int32),
            void Function(_I, _S, _S, int)
          >('silk_resampler_down2_3');
      final cs = scope.alloc<Int32>(4 * 6);
      final co = scope.alloc<Int16>(2 * 1200);
      final s2 = Int32List(2), s23 = Int32List(6);
      for (var iter = 0; iter < 2000; iter++) {
        final is23 = iter.isOdd;
        final s = is23 ? s23 : s2;
        if (iter % 16 < 2) s.fillRange(0, s.length, 0);
        cs.asTypedList(s.length).setAll(0, s);
        final n = is23
            ? 3 * (1 + _r.nextInt(600))
            : 2 * (1 + _r.nextInt(600)) + (iter % 7 == 0 ? 1 : 0);
        final x = _audio(n);
        final outN = is23 ? 2 * n ~/ 3 : n ~/ 2;
        co.asTypedList(outN).fillRange(0, outN, 0);
        (is23 ? c23 : c2)(cs, co, scope.int16s(x), n);
        final o = Int16List(outN);
        (is23 ? silkResamplerDown2_3 : silkResamplerDown2)(s, o, 0, x, 0, n);
        expect(o, co.asTypedList(outN), reason: 'iter $iter');
        expect(s, cs.asTypedList(s.length), reason: 'iter $iter');
      }
    });

    test('pitch_analysis_core', () {
      final c = lib
          .lookupFunction<
            Int32 Function(
              _S,
              _I,
              _S,
              Pointer<Int8>,
              _I,
              Int32,
              Int32,
              Int32,
              Int32,
              Int32,
              Int32,
              Int32,
            ),
            int Function(
              _S,
              _I,
              _S,
              Pointer<Int8>,
              _I,
              int,
              int,
              int,
              int,
              int,
              int,
              int,
            )
          >('silk_pitch_analysis_core');
      final cp = scope.alloc<Int32>(16);
      final cli = scope.alloc<Int16>(2);
      final cci = scope.alloc<Int8>(1);
      final ccorr = scope.alloc<Int32>(4);
      var voiced = 0;
      final stats = <int, int>{};
      for (var iter = 0; iter < 2500; iter++) {
        final fs = [8, 12, 16][iter % 3];
        final nb = _r.nextInt(3) == 0 ? 2 : 4;
        final complexity = _r.nextInt(3);
        final len = (20 + nb * 5) * fs;
        Int16List x;
        if (_r.nextInt(4) == 0) {
          x = _audio(len);
        } else {
          // Strongly periodic with a pitch inside the search range.
          final period = 2.0 * fs + _r.nextDouble() * 16 * fs;
          final amp = [200, 3000, 12000, 30000][_r.nextInt(4)];
          final ph = _r.nextDouble() * 6.28;
          x = Int16List.fromList([
            for (var i = 0; i < len; i++)
              (amp *
                          (0.6 * sin(ph + 2 * pi * i / period) +
                              0.3 * sin(2 * ph + 4 * pi * i / period) +
                              0.1 * sin(6 * pi * i / period)) +
                      (_r.nextDouble() - 0.5) * amp * 0.2)
                  .round()
                  .clamp(-32768, 32767),
          ]);
        }
        final prevLag = _r.nextBool() ? 0 : 2 * fs + _r.nextInt(16 * fs);
        final thres1 = [0, 19661, 39322, 52429, 65536][_r.nextInt(5)];
        final thres2 = [0, 2458, 4096, 6554, 8192][_r.nextInt(5)];
        final corrIn = _r.nextInt(32768);
        ccorr.value = corrIn;
        cp.asTypedList(4).fillRange(0, 4, -1);
        final ret = c(
          scope.int16s(x),
          cp,
          cli,
          cci,
          ccorr,
          prevLag,
          thres1,
          thres2,
          fs,
          complexity,
          nb,
          0,
        );
        final out = SilkPitchOutputs()..ltpCorrQ15 = corrIn;
        final pitch = Int32List(nb);
        final r = silkPitchAnalysisCore(
          x,
          0,
          pitch,
          out,
          prevLag,
          thres1,
          thres2,
          fs,
          complexity,
          nb,
        );
        expect(r, ret, reason: 'iter $iter');
        expect(pitch, cp.asTypedList(nb), reason: 'iter $iter');
        expect(out.lagIndex, cli.value, reason: 'iter $iter');
        expect(out.contourIndex, cci.value, reason: 'iter $iter');
        expect(out.ltpCorrQ15, ccorr.value, reason: 'iter $iter');
        if (r == 0) voiced++;
        stats[fs] = (stats[fs] ?? 0) + (r == 0 ? 1 : 0);
      }
      expect(voiced, greaterThan(1000));
      expect(stats.length, 3);
    });
  });
}
