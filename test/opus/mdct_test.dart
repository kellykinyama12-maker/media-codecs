@TestOn('vm')
library;

import 'dart:ffi';
import 'dart:math';
import 'dart:typed_data';

import 'package:media_codecs/src/opus_dart/celt/kiss_fft.dart';
import 'package:media_codecs/src/opus_dart/celt/mdct.dart';
import 'package:media_codecs/src/opus_dart/celt/modes.dart';
import 'package:test/test.dart';

import 'opus_ref.dart';

typedef _P = Pointer<Void>;
typedef _I = Pointer<Int32>;

void main() {
  group('kiss_fft / mdct match libopus', skip: opusRefSkip, () {
    const m = mode48000_960_120;
    late final _P cMode;
    late final _P cLookup;
    late final List<_P> cKfft;
    setUpAll(() {
      final create = ref.lib
          .lookupFunction<
            _P Function(Int32, Int32, _I),
            _P Function(int, int, _I)
          >('opus_custom_mode_create');
      final kfft = ref.lib
          .lookupFunction<_P Function(_P, Int32), _P Function(_P, int)>(
            'ref_mode_kfft',
          );
      final mdct = ref.lib.lookupFunction<_P Function(_P), _P Function(_P)>(
        'ref_mode_mdct',
      );
      final err = NativeScope();
      cMode = create(48000, 960, err.alloc<Int32>(4));
      err.free();
      cLookup = mdct(cMode);
      cKfft = [for (var i = 0; i < 4; i++) kfft(cMode, i)];
      for (var i = 0; i < 4; i++) {
        expect(cKfft[i].cast<Int32>()[0], m.mdct.kfft[i].nfft);
      }
    });

    final r = Random(13);
    Int32List randomSignal(int n, int bits) => Int32List.fromList([
      for (var i = 0; i < n; i++) r.nextInt(1 << bits) - (1 << (bits - 1)),
    ]);

    test('opus_fft / opus_ifft', () {
      final fft = ref.lib
          .lookupFunction<Void Function(_P, _I, _I), void Function(_P, _I, _I)>(
            'opus_fft_c',
          );
      final ifft = ref.lib
          .lookupFunction<Void Function(_P, _I, _I), void Function(_P, _I, _I)>(
            'opus_ifft_c',
          );
      final scope = NativeScope();
      try {
        final cIn = scope.alloc<Int32>(4 * 960);
        final cOut = scope.alloc<Int32>(4 * 960);
        for (var iter = 0; iter < 400; iter++) {
          final s = iter % 4;
          final st = m.mdct.kfft[s];
          final x = randomSignal(2 * st.nfft, 10 + r.nextInt(18));
          cIn.asTypedList(x.length).setAll(0, x);
          final inverse = iter.isOdd;
          (inverse ? ifft : fft)(cKfft[s], cIn, cOut);
          final d = Int32List(x.length);
          (inverse ? opusIfft : opusFft)(st, x, 0, d, 0);
          expect(
            d,
            cOut.asTypedList(x.length),
            reason: '${inverse ? 'i' : ''}fft nfft=${st.nfft} iter=$iter',
          );
        }
      } finally {
        scope.free();
      }
    });

    test('clt_mdct_forward / clt_mdct_backward', () {
      final fwd = ref.lib
          .lookupFunction<
            Void Function(
              _P,
              _I,
              _I,
              Pointer<Int16>,
              Int32,
              Int32,
              Int32,
              Int32,
            ),
            void Function(_P, _I, _I, Pointer<Int16>, int, int, int, int)
          >('clt_mdct_forward_c');
      final bwd = ref.lib
          .lookupFunction<
            Void Function(
              _P,
              _I,
              _I,
              Pointer<Int16>,
              Int32,
              Int32,
              Int32,
              Int32,
            ),
            void Function(_P, _I, _I, Pointer<Int16>, int, int, int, int)
          >('clt_mdct_backward_c');
      final scope = NativeScope();
      try {
        final cWin = scope.int16s(m.window);
        final cIn = scope.alloc<Int32>(4 * 2048);
        final cOut = scope.alloc<Int32>(4 * 2048);
        for (var iter = 0; iter < 400; iter++) {
          final shift = r.nextInt(4);
          // CELT uses stride = short blocks, so stride * N/2 <= 960.
          final stride = 1 << r.nextInt(shift + 1);
          final n = m.mdct.n >> shift;
          final bits = 10 + r.nextInt(18);
          // Forward: N + overlap... C reads N/2+overlap/2 around; give N+120.
          final x = randomSignal(n + 120, bits);
          cIn.asTypedList(x.length).setAll(0, x);
          cOut.asTypedList(2048).fillRange(0, 2048, 0);
          fwd(cLookup, cIn, cOut, cWin, 120, shift, stride, 0);
          final dOut = Int32List(2048);
          cltMdctForward(m.mdct, x, 0, dOut, 0, m.window, 120, shift, stride);
          expect(
            dOut,
            cOut.asTypedList(2048),
            reason: 'forward shift=$shift stride=$stride iter=$iter',
          );

          // Backward: N/2 coefficients with stride -> N/2 + overlap samples.
          final coef = randomSignal(2048, bits);
          cIn.asTypedList(2048).setAll(0, coef);
          final out0 = randomSignal(2048, bits);
          cOut.asTypedList(2048).setAll(0, out0);
          bwd(cLookup, cIn, cOut, cWin, 120, shift, stride, 0);
          final dOut2 = Int32List.fromList(out0);
          cltMdctBackward(
            m.mdct,
            coef,
            0,
            dOut2,
            0,
            m.window,
            120,
            shift,
            stride,
          );
          expect(
            dOut2,
            cOut.asTypedList(2048),
            reason: 'backward shift=$shift stride=$stride iter=$iter',
          );
        }
      } finally {
        scope.free();
      }
    });
  });
}
