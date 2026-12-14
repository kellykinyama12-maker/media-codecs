@TestOn('vm')
library;

import 'dart:ffi';
import 'dart:math';
import 'dart:typed_data';

import 'package:media_codecs/src/opus_dart/celt/entcode.dart';
import 'package:media_codecs/src/opus_dart/silk/enc_quant.dart';
import 'package:media_codecs/src/opus_dart/silk/nlsf.dart';
import 'package:media_codecs/src/opus_dart/silk/tables.dart';
import 'package:test/test.dart';

import 'opus_ref.dart';

typedef _P = Pointer<Void>;
typedef _I8 = Pointer<Int8>;
typedef _I16 = Pointer<Int16>;
typedef _I32 = Pointer<Int32>;
typedef _U8 = Pointer<Uint8>;

/// A Dart range encoder and a C `ec_enc` fed in lock-step.
class _EncPair {
  _EncPair(this.s, {int size = 1500})
    : dartBuf = Uint8List(size),
      cBuf = s.alloc<Uint8>(size),
      ctx = s.alloc<Void>(ref.ecCtxSize),
      size = size {
    dart = EcEnc(dartBuf, size);
    _init(ctx, cBuf, size);
  }

  static final _init = ref.lib
      .lookupFunction<
        Void Function(_P, _U8, Uint32),
        void Function(_P, _U8, int)
      >('ec_enc_init');
  static final _done = ref.lib
      .lookupFunction<Void Function(_P), void Function(_P)>('ec_enc_done');

  final NativeScope s;
  final int size;
  final Uint8List dartBuf;
  final _U8 cBuf;
  final _P ctx;
  late final EcEnc dart;

  void check(String why) {
    expect(dart.tell(), ref.ecTell(ctx), reason: '$why tell');
    expect(dart.rng, ref.ecRng(ctx), reason: '$why rng');
  }

  void finish(String why) {
    check(why);
    dart.done();
    _done(ctx);
    expect(dart.error, ref.ecError(ctx), reason: '$why error');
    expect(dartBuf, cBuf.asTypedList(size), reason: '$why bytes');
  }
}

Int16List _randomNlsf(Random r, int order) {
  while (true) {
    final v = List<int>.generate(order, (_) => 100 + r.nextInt(32568))..sort();
    var ok = true;
    for (var i = 1; i < order; i++) {
      if (v[i] - v[i - 1] < 20 + r.nextInt(200)) ok = false;
    }
    if (ok || r.nextInt(4) == 0) return Int16List.fromList(v);
  }
}

Int16List _laroia(Int16List nlsf, int order) {
  final w = Int16List(order);
  silkNlsfVqWeightsLaroia(w, nlsf, order);
  return w;
}

void main() {
  group('SILK encoder quantisers match libopus', skip: opusRefSkip, () {
    late DynamicLibrary lib;
    late NativeScope s;
    setUpAll(() => lib = ref.lib);
    setUp(() => s = NativeScope());
    tearDown(() => s.free());

    test('NLSF_VQ_weights_laroia', () {
      final f = lib
          .lookupFunction<
            Void Function(_I16, _I16, Int32),
            void Function(_I16, _I16, int)
          >('silk_NLSF_VQ_weights_laroia');
      final r = Random(1);
      for (var it = 0; it < 2000; it++) {
        final order = r.nextBool() ? 10 : 16;
        final nlsf = it % 7 == 0
            ? Int16List.fromList(
                (List<int>.generate(order, (_) => r.nextInt(32768))..sort()),
              )
            : _randomNlsf(r, order);
        final pIn = s.int16s(nlsf);
        final pOut = s.alloc<Int16>(2 * order);
        f(pOut, pIn, order);
        expect(_laroia(nlsf, order), pOut.asTypedList(order), reason: '$it');
      }
    });

    test('NLSF_VQ', () {
      final f = lib
          .lookupFunction<
            Void Function(_I32, _I16, _U8, _I16, Int32, Int32),
            void Function(_I32, _I16, _U8, _I16, int, int)
          >('silk_NLSF_VQ');
      final r = Random(2);
      for (var it = 0; it < 500; it++) {
        final cb = r.nextBool() ? silkNlsfCbWb : silkNlsfCbNbMb;
        final nlsf = _randomNlsf(r, cb.order);
        final err = Int32List(cb.nVectors);
        silkNlsfVq(
          err,
          nlsf,
          cb.cb1NlsfQ8,
          cb.cb1WghtQ9,
          cb.nVectors,
          cb.order,
        );
        final pErr = s.alloc<Int32>(4 * cb.nVectors);
        f(
          pErr,
          s.int16s(nlsf),
          s.bytes(cb.cb1NlsfQ8),
          s.int16s(cb.cb1WghtQ9),
          cb.nVectors,
          cb.order,
        );
        expect(err, pErr.asTypedList(cb.nVectors), reason: '$it');
      }
    });

    test('NLSF_del_dec_quant', () {
      final f = lib
          .lookupFunction<
            Int32 Function(
              _I8,
              _I16,
              _I16,
              _U8,
              _I16,
              _U8,
              Int32,
              Int16,
              Int32,
              Int16,
            ),
            int Function(_I8, _I16, _I16, _U8, _I16, _U8, int, int, int, int)
          >('silk_NLSF_del_dec_quant');
      final r = Random(3);
      for (var it = 0; it < 3000; it++) {
        final cb = r.nextBool() ? silkNlsfCbWb : silkNlsfCbNbMb;
        final order = cb.order;
        final amp = [200, 800, 2500, 6000][r.nextInt(4)];
        final x = Int16List.fromList(
          List.generate(order, (_) => r.nextInt(2 * amp + 1) - amp),
        );
        final w = Int16List.fromList(
          List.generate(order, (_) => 1 + r.nextInt(3000)),
        );
        final ecIx = Int16List(maxLpcOrder);
        final pred = Uint8List(maxLpcOrder);
        silkNlsfUnpack(ecIx, pred, cb, r.nextInt(cb.nVectors));
        final mu = 1000 + r.nextInt(8000);
        final ind = Int8List(order);
        final rd = silkNlsfDelDecQuant(
          ind,
          0,
          x,
          w,
          pred,
          ecIx,
          cb.ecRatesQ5,
          cb.quantStepSizeQ16,
          cb.invQuantStepSizeQ6,
          mu,
          order,
        );
        final pInd = s.alloc<Int8>(order);
        final rdC = f(
          pInd,
          s.int16s(x),
          s.int16s(w),
          s.bytes(pred),
          s.int16s(ecIx),
          s.bytes(cb.ecRatesQ5),
          cb.quantStepSizeQ16,
          cb.invQuantStepSizeQ6,
          mu,
          order,
        );
        expect(rd, rdC, reason: '$it rd');
        expect(ind, pInd.asTypedList(order), reason: '$it ind');
      }
    });

    test('NLSF_encode', () {
      final f = lib
          .lookupFunction<
            Int32 Function(_I8, _I16, _P, _I16, Int32, Int32, Int32),
            int Function(_I8, _I16, _P, _I16, int, int, int)
          >('silk_NLSF_encode');
      final cbWb = lib.lookup<Void>('silk_NLSF_CB_WB');
      final cbNb = lib.lookup<Void>('silk_NLSF_CB_NB_MB');
      final r = Random(4);
      for (var it = 0; it < 1500; it++) {
        final wb = r.nextBool();
        final cb = wb ? silkNlsfCbWb : silkNlsfCbNbMb;
        final order = cb.order;
        final nlsf = it % 5 == 0
            ? Int16List.fromList(
                (List<int>.generate(order, (_) => r.nextInt(32768))..sort()),
              )
            : _randomNlsf(r, order);
        final w = _laroia(nlsf, order);
        if (r.nextInt(3) == 0) {
          // Interpolation-weighted variant as in process_NLSFs.
          for (var i = 0; i < order; i++) {
            w[i] = (w[i] >> 1) + (r.nextInt(w[i] + 1) >> 1);
          }
        }
        final mu = r.nextInt(5) == 0
            ? r.nextInt(32768)
            : 1500 + r.nextInt(3500);
        final nSurv = 2 + r.nextInt(15);
        final signalType = r.nextInt(3);
        final pNlsf = s.int16s(nlsf);
        final pW = s.int16s(w);
        final pInd = s.alloc<Int8>(order + 1);
        final rdC = f(pInd, pNlsf, wb ? cbWb : cbNb, pW, mu, nSurv, signalType);
        final ind = Int8List(order + 1);
        final rd = silkNlsfEncode(ind, nlsf, cb, w, mu, nSurv, signalType);
        expect(rd, rdC, reason: '$it rd');
        expect(ind, pInd.asTypedList(order + 1), reason: '$it ind');
        expect(nlsf, pNlsf.asTypedList(order), reason: '$it nlsf');
      }
    });

    test('gains_quant and gains_ID', () {
      final fq = lib
          .lookupFunction<
            Void Function(_I8, _I32, _I8, Int32, Int32),
            void Function(_I8, _I32, _I8, int, int)
          >('silk_gains_quant');
      final fid = lib
          .lookupFunction<Int32 Function(_I8, Int32), int Function(_I8, int)>(
            'silk_gains_ID',
          );
      final r = Random(5);
      for (var it = 0; it < 5000; it++) {
        final nb = r.nextBool() ? 4 : 2;
        final gains = Int32List.fromList(
          List.generate(nb, (_) {
            final e = 4 + r.nextDouble() * 27;
            return min(pow(2, e).round(), 0x7FFFFFFF);
          }),
        );
        final prev = r.nextInt(64);
        final cond = r.nextInt(2);
        final pG = s.int32s(gains);
        final pPrev = s.alloc<Int8>(1)..value = prev;
        final pInd = s.alloc<Int8>(4);
        fq(pInd, pG, pPrev, cond, nb);
        final ind = Int8List(4);
        final prevOut = silkGainsQuant(ind, gains, prev, cond, nb);
        expect(ind, pInd.asTypedList(4), reason: '$it ind');
        expect(gains, pG.asTypedList(nb), reason: '$it gains');
        expect(prevOut, pPrev.value, reason: '$it prev');
        expect(silkGainsId(ind, nb), fid(pInd, nb), reason: '$it id');
      }
    });

    (Int32List, Int32List) ltpCorr(Random r, int nbSubfr, int subfrLen) {
      final xx = Int32List(nbSubfr * 25);
      final xX = Int32List(nbSubfr * 5);
      for (var j = 0; j < nbSubfr; j++) {
        final n = subfrLen + 4;
        final sig = List<double>.generate(n, (_) => r.nextDouble() * 2 - 1);
        for (var i = 1; i < n; i++) {
          sig[i] += 0.8 * sig[i - 1];
        }
        final b = List<double>.generate(5, (_) => r.nextDouble() * 0.6 - 0.1);
        final noise = [0.0, 0.05, 0.3, 1.0][r.nextInt(4)];
        final x = List<double>.generate(subfrLen, (t) {
          var v = 0.0;
          for (var k = 0; k < 5; k++) {
            v += b[k] * sig[t + 4 - k];
          }
          return v + noise * (r.nextDouble() * 2 - 1);
        });
        var nrg = 0.0;
        for (final v in x) {
          nrg += v * v;
        }
        final scale = (1 << 17) / (nrg + 1e-9) * (0.3 + r.nextDouble() * 1.5);
        for (var a = 0; a < 5; a++) {
          var c = 0.0;
          for (var t = 0; t < subfrLen; t++) {
            c += x[t] * sig[t + 4 - a];
          }
          xX[j * 5 + a] = (c * scale).round();
          for (var bb = 0; bb < 5; bb++) {
            var c2 = 0.0;
            for (var t = 0; t < subfrLen; t++) {
              c2 += sig[t + 4 - a] * sig[t + 4 - bb];
            }
            xx[j * 25 + a * 5 + bb] = (c2 * scale).round();
          }
        }
      }
      return (xx, xX);
    }

    test('VQ_WMat_EC', () {
      final f = lib
          .lookupFunction<
            Void Function(
              _I8,
              _I32,
              _I32,
              _I32,
              _I32,
              _I32,
              _I8,
              _U8,
              _U8,
              Int32,
              Int32,
              Int32,
            ),
            void Function(
              _I8,
              _I32,
              _I32,
              _I32,
              _I32,
              _I32,
              _I8,
              _U8,
              _U8,
              int,
              int,
              int,
            )
          >('silk_VQ_WMat_EC_c');
      final r = Random(6);
      for (var it = 0; it < 3000; it++) {
        final subfrLen = [40, 60, 80][r.nextInt(3)];
        final (xx, xX) = ltpCorr(r, 1, subfrLen);
        final k = r.nextInt(3);
        final maxGain = r.nextInt(5) == 0 ? r.nextInt(60) : 30 + r.nextInt(200);
        final pInd = s.alloc<Int8>(1);
        final pRes = s.alloc<Int32>(4);
        final pRd = s.alloc<Int32>(4);
        final pGain = s.alloc<Int32>(4)..value = 77;
        f(
          pInd,
          pRes,
          pRd,
          pGain,
          s.int32s(xx),
          s.int32s(xX),
          s.bytes(silkLtpVqPtrsQ7[k]).cast<Int8>(),
          s.bytes(silkLtpVqGainPtrsQ7[k]),
          s.bytes(silkLtpGainBitsQ5Ptrs[k]),
          subfrLen,
          maxGain,
          silk_LTP_vq_sizes[k],
        );
        final res = silkVqWMatEc(
          xx,
          0,
          xX,
          0,
          silkLtpVqPtrsQ7[k],
          silkLtpVqGainPtrsQ7[k],
          silkLtpGainBitsQ5Ptrs[k],
          subfrLen,
          maxGain,
          silk_LTP_vq_sizes[k],
          77,
        );
        expect(res, (
          pInd.value,
          pRes.value,
          pRd.value,
          pGain.value,
        ), reason: '$it');
      }
    });

    test('quant_LTP_gains', () {
      final f = lib
          .lookupFunction<
            Void Function(
              _I16,
              _I8,
              _I8,
              _I32,
              _I32,
              _I32,
              _I32,
              Int32,
              Int32,
              Int32,
            ),
            void Function(_I16, _I8, _I8, _I32, _I32, _I32, _I32, int, int, int)
          >('silk_quant_LTP_gains');
      final r = Random(7);
      for (var it = 0; it < 1500; it++) {
        final nb = r.nextBool() ? 4 : 2;
        final subfrLen = [40, 60, 80][r.nextInt(3)];
        final (xx, xX) = ltpCorr(r, nb, subfrLen);
        final sumLog = r.nextInt(4) == 0 ? r.nextInt(6000) : r.nextInt(1500);
        final pB = s.alloc<Int16>(2 * 20);
        final pCbk = s.alloc<Int8>(4);
        final pPer = s.alloc<Int8>(1);
        final pSum = s.alloc<Int32>(4)..value = sumLog;
        final pPg = s.alloc<Int32>(4);
        f(
          pB,
          pCbk,
          pPer,
          pSum,
          pPg,
          s.int32s(xx),
          s.int32s(xX),
          subfrLen,
          nb,
          0,
        );
        final b = Int16List(20);
        final cbk = Int8List(4);
        final res = silkQuantLtpGains(b, cbk, sumLog, xx, xX, subfrLen, nb);
        expect(res, (pPer.value, pSum.value, pPg.value), reason: '$it');
        expect(b, pB.asTypedList(20), reason: '$it B');
        expect(cbk, pCbk.asTypedList(4), reason: '$it cbk');
      }
    });

    test('shell_encoder', () {
      final f = lib
          .lookupFunction<Void Function(_P, _I32), void Function(_P, _I32)>(
            'silk_shell_encoder',
          );
      final r = Random(8);
      for (var it = 0; it < 200; it++) {
        final e = _EncPair(s);
        for (var blk = 0; blk < 20; blk++) {
          final p = Int32List(16);
          final total = r.nextInt(17);
          for (var n = 0; n < total; n++) {
            p[r.nextInt(16)]++;
          }
          // Respect the per-level limits that encode_pulses guarantees.
          var okay = true;
          for (var k = 0; k < 8; k++) {
            if (p[2 * k] + p[2 * k + 1] > 8) okay = false;
          }
          for (var k = 0; k < 4; k++) {
            if (p.sublist(4 * k, 4 * k + 4).reduce((a, b) => a + b) > 10) {
              okay = false;
            }
          }
          for (var k = 0; k < 2; k++) {
            if (p.sublist(8 * k, 8 * k + 8).reduce((a, b) => a + b) > 12) {
              okay = false;
            }
          }
          if (!okay) continue;
          silkShellEncoder(e.dart, p);
          f(e.ctx, s.int32s(p));
          e.check('$it/$blk');
        }
        e.finish('$it');
      }
    });

    Int8List randomPulses(Random r, int n) {
      final mode = r.nextInt(5);
      return Int8List.fromList(
        List.generate(n, (_) {
          switch (mode) {
            case 0:
              return 0;
            case 1:
              return r.nextInt(10) == 0 ? r.nextInt(3) - 1 : 0;
            case 2:
              return r.nextInt(5) - 2;
            case 3:
              return r.nextInt(15) - 7;
            default:
              return r.nextInt(50) == 0
                  ? r.nextInt(256) - 128
                  : r.nextInt(7) - 3;
          }
        }),
      );
    }

    test('encode_signs', () {
      final f = lib
          .lookupFunction<
            Void Function(_P, _I8, Int32, Int32, Int32, _I32),
            void Function(_P, _I8, int, int, int, _I32)
          >('silk_encode_signs');
      final r = Random(9);
      for (var it = 0; it < 300; it++) {
        final e = _EncPair(s);
        for (var fr = 0; fr < 3; fr++) {
          final len = [80, 120, 160, 240, 320][r.nextInt(5)];
          final nBlk = (len + 8) >> 4;
          final pulses = randomPulses(r, nBlk * 16);
          final sums = Int32List(nBlk);
          for (var b = 0; b < nBlk; b++) {
            for (var j = 0; j < 16; j++) {
              sums[b] += pulses[b * 16 + j].abs();
            }
            if (r.nextInt(20) == 0) sums[b] += 32 * r.nextInt(3);
          }
          final st = r.nextInt(3);
          final qo = r.nextInt(2);
          silkEncodeSigns(e.dart, pulses, len, st, qo, sums);
          f(e.ctx, s.bytes(pulses).cast<Int8>(), len, st, qo, s.int32s(sums));
          e.check('$it/$fr');
        }
        e.finish('$it');
      }
    });

    test('encode_pulses', () {
      final f = lib
          .lookupFunction<
            Void Function(_P, Int32, Int32, _I8, Int32),
            void Function(_P, int, int, _I8, int)
          >('silk_encode_pulses');
      final r = Random(10);
      for (var it = 0; it < 400; it++) {
        final e = _EncPair(s);
        for (var fr = 0; fr < 3; fr++) {
          final len = [80, 120, 160, 240, 320][r.nextInt(5)];
          final pulses = Int8List(len + 16)
            ..setAll(0, randomPulses(r, len))
            ..fillRange(len, len + 16, 99);
          final st = r.nextInt(3);
          final qo = r.nextInt(2);
          final pP = s.bytes(pulses).cast<Int8>();
          silkEncodePulses(e.dart, st, qo, pulses, len);
          f(e.ctx, st, qo, pP, len);
          e.check('$it/$fr len=$len');
          expect(pulses, pP.asTypedList(len + 16), reason: '$it pulses');
        }
        e.finish('$it');
      }
    });

    test('stereo_find_predictor', () {
      final f = lib
          .lookupFunction<
            Int32 Function(_I32, _I16, _I16, _I32, Int32, Int32),
            int Function(_I32, _I16, _I16, _I32, int, int)
          >('silk_stereo_find_predictor');
      final r = Random(11);
      for (var it = 0; it < 3000; it++) {
        final len = [80, 120, 160, 240, 320][r.nextInt(5)];
        final amp = [3.0, 100.0, 3000.0, 16000.0][r.nextInt(4)];
        final c = r.nextDouble() * 3 - 1.5;
        final noise = r.nextDouble();
        final x = Int16List(len);
        final y = Int16List(len);
        var ph = 0.0;
        for (var i = 0; i < len; i++) {
          ph = 0.9 * ph + (r.nextDouble() * 2 - 1);
          final v = ph * amp / 3;
          x[i] = v.round().clamp(-32768, 32767);
          y[i] = (c * v + noise * amp * (r.nextDouble() * 2 - 1)).round().clamp(
            -32768,
            32767,
          );
        }
        if (it % 50 == 0) x.fillRange(0, len, 0);
        final mid = Int32List.fromList([r.nextInt(20000), r.nextInt(20000)]);
        final smooth = r.nextInt(1400);
        final pRatio = s.alloc<Int32>(4);
        final pMid = s.int32s(mid);
        final predC = f(pRatio, s.int16s(x), s.int16s(y), pMid, len, smooth);
        final res = silkStereoFindPredictor(x, 0, y, 0, mid, len, smooth);
        expect(res, (predC, pRatio.value), reason: '$it');
        expect(mid, pMid.asTypedList(2), reason: '$it mid');
      }
    });

    test('stereo_quant_pred + encode_pred + encode_mid_only', () {
      final fq = lib
          .lookupFunction<Void Function(_I32, _I8), void Function(_I32, _I8)>(
            'silk_stereo_quant_pred',
          );
      final fe = lib
          .lookupFunction<Void Function(_P, _I8), void Function(_P, _I8)>(
            'silk_stereo_encode_pred',
          );
      final fm = lib
          .lookupFunction<Void Function(_P, Int8), void Function(_P, int)>(
            'silk_stereo_encode_mid_only',
          );
      final r = Random(12);
      for (var it = 0; it < 200; it++) {
        final e = _EncPair(s);
        for (var fr = 0; fr < 20; fr++) {
          final pred = Int32List.fromList(
            List.generate(2, (_) => r.nextInt((1 << 15) + 1) - (1 << 14)),
          );
          final pPred = s.int32s(pred);
          final pIx = s.alloc<Int8>(6);
          fq(pPred, pIx);
          final ix = Int8List(6);
          silkStereoQuantPred(pred, ix);
          expect(pred, pPred.asTypedList(2), reason: '$it pred');
          expect(ix, pIx.asTypedList(6), reason: '$it ix');
          silkStereoEncodePred(e.dart, ix);
          fe(e.ctx, pIx);
          final mo = r.nextInt(2);
          silkStereoEncodeMidOnly(e.dart, mo);
          fm(e.ctx, mo);
          e.check('$it/$fr');
        }
        e.finish('$it');
      }
    });
  });
}
