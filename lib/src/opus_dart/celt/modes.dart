// Pure-Dart port of the libopus static CELT mode (celt/modes.h, modes.c and
// static_modes_fixed.h, v1.5.2): the single 48 kHz / 960-sample mode that
// Opus uses, plus its FFT and MDCT lookup data.
//
// Copyright (c) 2007-2008 CSIRO, 2007-2009 Xiph.Org Foundation,
// 2008 Gregory Maxwell. BSD 3-clause licence: LICENSES/opus.txt.

import 'tables_modes.dart';

/// C `MAX_PERIOD`.
const int maxPeriod = 1024;

/// C `kiss_fft_state` (static, fixed-point).
class KissFftState {
  const KissFftState(
    this.nfft,
    this.scale,
    this.scaleShift,
    this.shift,
    this.factors,
    this.bitrev,
  );

  final int nfft;

  /// Q15 scale factor (C `opus_val16 scale`).
  final int scale;
  final int scaleShift;

  /// Twiddle decimation: twiddle `k` is at index `k << shift` of
  /// [fftTwiddles48000_960] (C `shift`, -1 for the base state).
  final int shift;
  final List<int> factors;
  final List<int> bitrev;

  /// Interleaved r,i twiddles shared by all states (C `twiddles`).
  List<int> get twiddles => fftTwiddles48000_960;
}

/// C `mdct_lookup`.
class MdctLookup {
  const MdctLookup(this.n, this.maxshift, this.kfft, this.trig);
  final int n;
  final int maxshift;
  final List<KissFftState> kfft;
  final List<int> trig;
}

/// C `PulseCache`.
class PulseCache {
  const PulseCache(this.size, this.index, this.bits, this.caps);
  final int size;
  final List<int> index;
  final List<int> bits;
  final List<int> caps;
}

/// C `struct OpusCustomMode` (aka `CELTMode`).
class CeltMode {
  const CeltMode({
    required this.fs,
    required this.overlap,
    required this.nbEBands,
    required this.effEBands,
    required this.preemph,
    required this.eBands,
    required this.maxLM,
    required this.nbShortMdcts,
    required this.shortMdctSize,
    required this.nbAllocVectors,
    required this.allocVectors,
    required this.logN,
    required this.window,
    required this.mdct,
    required this.cache,
  });

  final int fs;
  final int overlap;
  final int nbEBands;
  final int effEBands;
  final List<int> preemph;
  final List<int> eBands;
  final int maxLM;
  final int nbShortMdcts;
  final int shortMdctSize;
  final int nbAllocVectors;
  final List<int> allocVectors;
  final List<int> logN;
  final List<int> window;
  final MdctLookup mdct;
  final PulseCache cache;
}

const _fftState0 = KissFftState(480, 17476, 8, -1, [
  5,
  96,
  3,
  32,
  4,
  8,
  2,
  4,
  4,
  1,
], fftBitrev480);
const _fftState1 = KissFftState(240, 17476, 7, 1, [
  5,
  48,
  3,
  16,
  4,
  4,
  4,
  1,
], fftBitrev240);
const _fftState2 = KissFftState(120, 17476, 6, 2, [
  5,
  24,
  3,
  8,
  2,
  4,
  4,
  1,
], fftBitrev120);
const _fftState3 = KissFftState(60, 17476, 5, 3, [
  5,
  12,
  3,
  4,
  4,
  1,
], fftBitrev60);

/// C `mode48000_960_120`: the only mode Opus uses.
const CeltMode mode48000_960_120 = CeltMode(
  fs: 48000,
  overlap: 120,
  nbEBands: 21,
  effEBands: 21,
  preemph: [27853, 0, 4096, 8192],
  eBands: eband5ms,
  maxLM: 3,
  nbShortMdcts: 8,
  shortMdctSize: 120,
  nbAllocVectors: 11,
  allocVectors: bandAllocation,
  logN: logN400,
  window: window120,
  mdct: MdctLookup(1920, 3, [
    _fftState0,
    _fftState1,
    _fftState2,
    _fftState3,
  ], mdctTwiddles960),
  cache: PulseCache(392, cacheIndex50, cacheBits50, cacheCaps50),
);

/// C `opus_custom_mode_create` for the static modes: returns the mode for
/// [fs] / [frameSize], or null if unsupported.
CeltMode? celtModeCreate(int fs, int frameSize) {
  const m = mode48000_960_120;
  for (var j = 0; j < 4; j++) {
    if (fs == m.fs && (frameSize << j) == m.shortMdctSize * m.nbShortMdcts) {
      return m;
    }
  }
  return null;
}
