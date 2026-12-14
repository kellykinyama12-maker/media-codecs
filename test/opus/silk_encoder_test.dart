@TestOn('vm')
library;

import 'dart:ffi';
import 'dart:math';
import 'dart:typed_data';

import 'package:media_codecs/src/opus_dart/celt/entcode.dart';
import 'package:media_codecs/src/opus_dart/silk/encoder.dart';
import 'package:test/test.dart';

import 'opus_ref.dart';

typedef _P = Pointer<Void>;

/// `silk_EncControlStruct` is 26 C ints, in declaration order.
const _fields = 26;

void _toC(SilkEncControl c, Pointer<Int32> p) {
  final v = [
    c.nChannelsAPI, c.nChannelsInternal, c.apiSampleRate, //
    c.maxInternalSampleRate, c.minInternalSampleRate,
    c.desiredInternalSampleRate, c.payloadSizeMs, c.bitRate,
    c.packetLossPercentage, c.complexity, c.useInBandFEC, 0 /* useDRED */,
    c.lbrrCoded, c.useDTX, c.useCBR, c.maxBits, c.toMono, c.opusCanSwitch,
    c.reducedDependency, c.internalSampleRate, c.allowBandwidthSwitch,
    c.inWBmodeWithoutVariableLP, c.stereoWidthQ14, c.switchReady,
    c.signalType, c.offset,
  ];
  p.asTypedList(_fields).setAll(0, v);
}

List<int> _outputs(SilkEncControl c) => [
      c.maxBits, c.internalSampleRate, c.allowBandwidthSwitch, //
      c.inWBmodeWithoutVariableLP, c.stereoWidthQ14, c.switchReady,
      c.signalType, c.offset,
    ];

List<int> _outputsC(Pointer<Int32> p) {
  final v = p.asTypedList(_fields);
  return [v[15], v[19], v[20], v[21], v[22], v[23], v[24], v[25]];
}

Int16List _speech(Random r, int n, int channels, int phase, int kind) {
  final pcm = Int16List(n * channels);
  for (var i = 0; i < n; i++) {
    final t = (phase + i) / 48000;
    for (var c = 0; c < channels; c++) {
      double v;
      if (kind == 0) {
        v = 0;
        for (var h = 1; h < 14; h++) {
          v += sin(2 * pi * h * 130 * (1 + 0.03 * sin(2 * pi * 4 * t)) * t) / h;
        }
        v *= 9000 * (0.6 + 0.4 * sin(2 * pi * 2 * t));
      } else if (kind == 1) {
        v = (r.nextDouble() * 2 - 1) * 12000;
      } else {
        v = 20000 * sin(2 * pi * 310 * (1 + c * 0.01) * t) +
            4000 * (r.nextDouble() - 0.5);
      }
      pcm[i * channels + c] = v.round().clamp(-32768, 32767);
    }
  }
  return pcm;
}

void main() {
  group('SILK encoder matches libopus', skip: opusRefSkip, () {
    late final int Function(Pointer<Int32>) getSize;
    late final int Function(_P, int, Pointer<Int32>) init;
    late final int Function(_P, Pointer<Int32>, Pointer<Int16>, int, _P,
        Pointer<Int32>, int, int) encode;
    late final void Function(_P, Pointer<Uint8>, int) ecInit;
    late final void Function(_P) ecDone;

    setUpAll(() {
      final lib = ref.lib;
      getSize = lib.lookupFunction<Int32 Function(Pointer<Int32>),
          int Function(Pointer<Int32>)>('silk_Get_Encoder_Size');
      init = lib.lookupFunction<Int32 Function(_P, Int32, Pointer<Int32>),
          int Function(_P, int, Pointer<Int32>)>('silk_InitEncoder');
      encode = lib.lookupFunction<
          Int32 Function(_P, Pointer<Int32>, Pointer<Int16>, Int32, _P,
              Pointer<Int32>, Int32, Int32),
          int Function(_P, Pointer<Int32>, Pointer<Int16>, int, _P,
              Pointer<Int32>, int, int)>('silk_Encode');
      ecInit = lib.lookupFunction<Void Function(_P, Pointer<Uint8>, Uint32),
          void Function(_P, Pointer<Uint8>, int)>('ec_enc_init');
      ecDone = lib.lookupFunction<Void Function(_P), void Function(_P)>(
          'ec_enc_done');
    });

    void run(int seed, int apiFs, int chApi, int chInt, int frames) {
      final r = Random(seed);
      final scope = NativeScope();
      try {
        final sz = scope.alloc<Int32>(4);
        getSize(sz);
        final cEnc = scope.alloc<Void>(sz.value);
        final cCtl = scope.alloc<Int32>(4 * _fields);
        expect(init(cEnc, 0, cCtl), 0);
        final dEnc = SilkEncoder();
        final ctl = SilkEncControl();
        dEnc.query(ctl);
        final cPcm = scope.alloc<Int16>(2 * 2 * 2880);
        final cBuf = scope.alloc<Uint8>(1275);
        final cEc = scope.alloc<Void>(ref.ecCtxSize);
        final cNBytes = scope.alloc<Int32>(4);
        var phase = 0;
        var kind = 0;
        for (var frame = 0; frame < frames; frame++) {
          if (frame % 4 == 0) {
            kind = r.nextInt(3);
            ctl
              ..nChannelsAPI = chApi
              ..nChannelsInternal = chApi == 2 && r.nextInt(3) == 0 ? 3 - chInt : chInt
              ..apiSampleRate = apiFs
              ..maxInternalSampleRate = [16000, 16000, 12000][r.nextInt(3)]
              ..minInternalSampleRate = [8000, 8000, 16000][r.nextInt(3)]
              ..desiredInternalSampleRate = [8000, 12000, 16000][r.nextInt(3)]
              ..payloadSizeMs = [10, 20, 20, 40, 60][r.nextInt(5)]
              ..bitRate = [6000, 12000, 20000, 32000, 60000, 80000, 80000, 80000][r.nextInt(8)]
              ..packetLossPercentage = [0, 0, 10, 30][r.nextInt(4)]
              ..complexity = r.nextInt(11)
              ..useInBandFEC = r.nextInt(2)
              ..lbrrCoded = r.nextInt(2)
              ..useDTX = r.nextInt(4) == 0 ? 1 : 0
              ..useCBR = r.nextInt(3) == 0 ? 1 : 0
              ..toMono = ctl.nChannelsInternal == 2 && r.nextInt(6) == 0 ? 1 : 0
              ..opusCanSwitch = r.nextInt(3) == 0 ? 1 : 0
              ..reducedDependency = r.nextInt(8) == 0 ? 1 : 0;
            if (ctl.desiredInternalSampleRate > ctl.maxInternalSampleRate) {
              ctl.desiredInternalSampleRate = ctl.maxInternalSampleRate;
            }
            if (ctl.minInternalSampleRate > ctl.desiredInternalSampleRate) {
              ctl.minInternalSampleRate = 8000;
            }
          }
          final n = apiFs * ctl.payloadSizeMs ~/ 1000;
          final pcm = _speech(r, n, chApi, phase, kind);
          phase += n * 48000 ~/ apiFs;
          cPcm.asTypedList(pcm.length).setAll(0, pcm);
          final nbBytes = [1275, 1275, 250, 240, 200, 120, 60, 30][r.nextInt(8)];
          ctl.maxBits = (nbBytes - 1) * 8;
          if (r.nextInt(3) == 0) ctl.maxBits = ctl.maxBits * r.nextInt(100) ~/ 100;
          _toC(ctl, cCtl);
          ecInit(cEc, cBuf, nbBytes);
          final cRet = encode(cEnc, cCtl, cPcm, n, cEc, cNBytes, 0, 1);
          final off = r.nextInt(300);
          final big = Uint8List(nbBytes + off);
          final dEc = EcEnc(big, nbBytes, off);
          final (dRet, dN) = dEnc.encode(ctl, pcm, 0, n, dEc, 0, 1);
          final why = 'frame $frame ms=${ctl.payloadSizeMs} '
              'br=${ctl.bitRate} cx=${ctl.complexity} maxBits=${ctl.maxBits}';
          expect(dRet, cRet, reason: why);
          expect(dN, cNBytes.value, reason: 'nBytes $why');
          expect(dEc.tell(), ref.ecTell(cEc), reason: 'tell $why');
          expect(dEc.rng, ref.ecRng(cEc), reason: 'rng $why');
          expect(_outputs(ctl), _outputsC(cCtl), reason: 'ctl $why');
          ecDone(cEc);
          dEc.done();
          expect(Uint8List.sublistView(big, off), cBuf.asTypedList(nbBytes), reason: 'bytes $why');
        }
      } finally {
        scope.free();
      }
    }

    for (final (fs, chApi, chInt) in [
      (16000, 1, 1),
      (48000, 1, 1),
      (8000, 1, 1),
      (24000, 2, 1),
      (48000, 2, 2),
      (16000, 2, 2),
    ]) {
      test('$fs Hz, $chApi->$chInt ch', () {
        for (var s = 0; s < 4; s++) {
          run(s * 7919 + fs + 10 * chApi + chInt, fs, chApi, chInt, 400);
        }
      });
    }
  });
}
