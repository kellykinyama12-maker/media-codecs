// Pure-Dart port of libopus celt/celt_decoder.c (v1.5.2, FIXED_POINT,
// without DEEP_PLC / DRED / QEXT / custom modes).
//
// Copyright (c) 2007-2008 CSIRO, 2007-2010 Xiph.Org Foundation,
// 2008 Gregory Maxwell. Written by Jean-Marc Valin and Gregory Maxwell.
// BSD 3-clause licence: LICENSES/opus.txt.

import 'dart:typed_data';

import 'bands.dart';
import 'celt.dart';
import 'celt_lpc.dart';
import 'entcode.dart';
import 'fixed.dart';
import 'mathops.dart';
import 'mdct.dart';
import 'modes.dart';
import 'pitch.dart';
import 'quant_bands.dart';
import 'rate.dart';
import 'vq.dart';

const int _plcPitchLagMax = 720;
const int _plcPitchLagMin = 100;
const int decodeBufferSize = 2048;

/// Opus error codes (opus_defines.h).
const int opusOk = 0;
const int opusBadArg = -1;
const int opusBufferTooSmall = -2;
const int opusInternalError = -3;
const int opusInvalidPacket = -4;

/// C `OpusCustomDecoder` / `CELTDecoder`.
class CeltDecoder {
  /// C `celt_decoder_init`: [samplingRate] is the output rate (8/12/16/24/48
  /// kHz), [channels] 1 or 2.
  CeltDecoder(int samplingRate, this.channels)
    : mode = mode48000_960_120,
      overlap = mode48000_960_120.overlap,
      _decodeMem = Int32List(
        channels * (decodeBufferSize + mode48000_960_120.overlap),
      ),
      _lpc = Int16List(channels * celtLpcOrder),
      _oldBandE = Int16List(2 * mode48000_960_120.nbEBands),
      _oldLogE = Int16List(2 * mode48000_960_120.nbEBands),
      _oldLogE2 = Int16List(2 * mode48000_960_120.nbEBands),
      _backgroundLogE = Int16List(2 * mode48000_960_120.nbEBands) {
    if (channels < 1 || channels > 2) {
      throw ArgumentError.value(channels, 'channels');
    }
    downsample = resamplingFactor(samplingRate);
    if (downsample == 0) {
      throw ArgumentError.value(samplingRate, 'samplingRate');
    }
    streamChannels = channels;
    end = mode.effEBands;
    disableInv = channels == 1;
    reset();
  }

  final CeltMode mode;
  final int overlap;
  final int channels;
  int streamChannels = 1;
  int downsample = 1;
  int start = 0;
  int end = 0;
  int signalling = 1;
  bool disableInv = false;
  int complexity = 0;

  // ---- reset on OPUS_RESET_STATE (C fields from DECODER_RESET_START) ----
  /// Final range of the last decoded frame (C `rng`, OPUS_GET_FINAL_RANGE).
  int rng = 0;
  int error = 0;
  int lastPitchIndex = 0;
  int lossDuration = 0;
  bool skipPlc = false;
  int postfilterPeriod = 0;
  int postfilterPeriodOld = 0;
  int postfilterGain = 0;
  int postfilterGainOld = 0;
  int postfilterTapset = 0;
  int postfilterTapsetOld = 0;
  bool prefilterAndFold = false;
  final Int32List _preemphMemD = Int32List(2);
  final Int32List _decodeMem;
  final Int16List _lpc;
  final Int16List _oldBandE;
  final Int16List _oldLogE;
  final Int16List _oldLogE2;
  final Int16List _backgroundLogE;

  /// C `OPUS_RESET_STATE`.
  void reset() {
    rng = 0;
    error = 0;
    lastPitchIndex = 0;
    lossDuration = 0;
    postfilterPeriod = postfilterPeriodOld = 0;
    postfilterGain = postfilterGainOld = 0;
    postfilterTapset = postfilterTapsetOld = 0;
    prefilterAndFold = false;
    _preemphMemD.fillRange(0, 2, 0);
    _decodeMem.fillRange(0, _decodeMem.length, 0);
    _lpc.fillRange(0, _lpc.length, 0);
    _oldBandE.fillRange(0, _oldBandE.length, 0);
    _backgroundLogE.fillRange(0, _backgroundLogE.length, 0);
    _oldLogE.fillRange(0, _oldLogE.length, -28672);
    _oldLogE2.fillRange(0, _oldLogE2.length, -28672);
    skipPlc = true;
  }

  /// C `OPUS_GET_LOOKAHEAD`.
  int get lookahead => overlap ~/ downsample;

  /// C `CELT_GET_AND_CLEAR_ERROR`.
  int getAndClearError() {
    final e = error;
    error = 0;
    return e;
  }

  int _memBase(int c) => c * (decodeBufferSize + overlap);

  void _deemphasis(
    List<int> outSyn,
    Int16List pcm,
    int pcmOff,
    int n,
    int c,
    int downsample,
    bool accum,
  ) {
    final mem = _decodeMem;
    final coef0 = mode.preemph[0];
    if (downsample == 1 && c == 2 && !accum) {
      final x0 = outSyn[0], x1 = outSyn[1];
      var m0 = _preemphMemD[0], m1 = _preemphMemD[1];
      for (var j = 0; j < n; j++) {
        final tmp0 = mem[x0 + j] + m0;
        final tmp1 = mem[x1 + j] + m1;
        m0 = MULT16_32_Q15(coef0, tmp0);
        m1 = MULT16_32_Q15(coef0, tmp1);
        pcm[pcmOff + 2 * j] = SIG2WORD16(tmp0);
        pcm[pcmOff + 2 * j + 1] = SIG2WORD16(tmp1);
      }
      _preemphMemD[0] = m0;
      _preemphMemD[1] = m1;
      return;
    }
    final scratch = Int32List(n);
    final nd = n ~/ downsample;
    var applyDownsampling = false;
    for (var ch = 0; ch < c; ch++) {
      var m = _preemphMemD[ch];
      final x = outSyn[ch];
      final y = pcmOff + ch;
      if (downsample > 1) {
        for (var j = 0; j < n; j++) {
          final tmp = mem[x + j] + m;
          m = MULT16_32_Q15(coef0, tmp);
          scratch[j] = tmp;
        }
        applyDownsampling = true;
      } else if (accum) {
        for (var j = 0; j < n; j++) {
          final tmp = mem[x + j] + m;
          m = MULT16_32_Q15(coef0, tmp);
          pcm[y + j * c] = SAT16(pcm[y + j * c] + SIG2WORD16(tmp));
        }
      } else {
        for (var j = 0; j < n; j++) {
          final tmp = mem[x + j] + m;
          m = MULT16_32_Q15(coef0, tmp);
          pcm[y + j * c] = SIG2WORD16(tmp);
        }
      }
      _preemphMemD[ch] = m;
      if (applyDownsampling) {
        if (accum) {
          for (var j = 0; j < nd; j++) {
            pcm[y + j * c] = SAT16(
              pcm[y + j * c] + SIG2WORD16(scratch[j * downsample]),
            );
          }
        } else {
          for (var j = 0; j < nd; j++) {
            pcm[y + j * c] = SIG2WORD16(scratch[j * downsample]);
          }
        }
      }
    }
  }

  void _synthesis(
    Int16List x,
    List<int> outSyn,
    Int16List oldBandE,
    int start,
    int effEnd,
    int c,
    int cc,
    bool isTransient,
    int lm,
    int downsample,
    bool silence,
  ) {
    final mem = _decodeMem;
    final nb = mode.nbEBands;
    final n = mode.shortMdctSize << lm;
    final freq = Int32List(n);
    final m = 1 << lm;
    final int b, nB, shift;
    if (isTransient) {
      b = m;
      nB = mode.shortMdctSize;
      shift = mode.maxLM;
    } else {
      b = 1;
      nB = mode.shortMdctSize << lm;
      shift = mode.maxLM - lm;
    }
    if (cc == 2 && c == 1) {
      denormaliseBands(
        mode,
        x,
        0,
        freq,
        0,
        oldBandE,
        0,
        start,
        effEnd,
        m,
        downsample,
        silence,
      );
      final freq2 = outSyn[1] + overlap ~/ 2;
      mem.setRange(freq2, freq2 + n, freq);
      for (var i = 0; i < b; i++) {
        cltMdctBackward(
          mode.mdct,
          mem,
          freq2 + i,
          mem,
          outSyn[0] + nB * i,
          mode.window,
          overlap,
          shift,
          b,
        );
      }
      for (var i = 0; i < b; i++) {
        cltMdctBackward(
          mode.mdct,
          freq,
          i,
          mem,
          outSyn[1] + nB * i,
          mode.window,
          overlap,
          shift,
          b,
        );
      }
    } else if (cc == 1 && c == 2) {
      final freq2 = outSyn[0] + overlap ~/ 2;
      denormaliseBands(
        mode,
        x,
        0,
        freq,
        0,
        oldBandE,
        0,
        start,
        effEnd,
        m,
        downsample,
        silence,
      );
      denormaliseBands(
        mode,
        x,
        n,
        mem,
        freq2,
        oldBandE,
        nb,
        start,
        effEnd,
        m,
        downsample,
        silence,
      );
      for (var i = 0; i < n; i++) {
        freq[i] = (freq[i] >> 1) + (mem[freq2 + i] >> 1);
      }
      for (var i = 0; i < b; i++) {
        cltMdctBackward(
          mode.mdct,
          freq,
          i,
          mem,
          outSyn[0] + nB * i,
          mode.window,
          overlap,
          shift,
          b,
        );
      }
    } else {
      for (var ch = 0; ch < cc; ch++) {
        denormaliseBands(
          mode,
          x,
          ch * n,
          freq,
          0,
          oldBandE,
          ch * nb,
          start,
          effEnd,
          m,
          downsample,
          silence,
        );
        for (var i = 0; i < b; i++) {
          cltMdctBackward(
            mode.mdct,
            freq,
            i,
            mem,
            outSyn[ch] + nB * i,
            mode.window,
            overlap,
            shift,
            b,
          );
        }
      }
    }
    for (var ch = 0; ch < cc; ch++) {
      final o = outSyn[ch];
      for (var i = 0; i < n; i++) {
        mem[o + i] = SATURATE(mem[o + i], sigSat);
      }
    }
  }

  static void _tfDecode(
    int start,
    int end,
    bool isTransient,
    Int32List tfRes,
    int lm,
    EcDec dec,
  ) {
    var budget = dec.storage * 8;
    var tell = dec.tell();
    var logp = isTransient ? 2 : 4;
    final tfSelectRsv = lm > 0 && tell + logp + 1 <= budget ? 1 : 0;
    budget -= tfSelectRsv;
    var tfChanged = 0, curr = 0;
    for (var i = start; i < end; i++) {
      if (tell + logp <= budget) {
        curr ^= dec.bitLogp(logp);
        tell = dec.tell();
        tfChanged |= curr;
      }
      tfRes[i] = curr;
      logp = isTransient ? 4 : 5;
    }
    var tfSelect = 0;
    final t = isTransient ? 1 : 0;
    if (tfSelectRsv != 0 &&
        tfSelectTable[lm * 8 + 4 * t + 0 + tfChanged] !=
            tfSelectTable[lm * 8 + 4 * t + 2 + tfChanged]) {
      tfSelect = dec.bitLogp(1);
    }
    for (var i = start; i < end; i++) {
      tfRes[i] = tfSelectTable[lm * 8 + 4 * t + 2 * tfSelect + tfRes[i]];
    }
  }

  int _plcPitchSearch(int c) {
    final lp = Int16List(decodeBufferSize >> 1);
    pitchDownsample(
      [_decodeMem, _decodeMem],
      [_memBase(0), _memBase(1)],
      lp,
      decodeBufferSize,
      c,
    );
    final pitch = pitchSearch(
      lp,
      _plcPitchLagMax >> 1,
      lp,
      0,
      decodeBufferSize - _plcPitchLagMax,
      _plcPitchLagMax - _plcPitchLagMin,
    );
    return _plcPitchLagMax - pitch;
  }

  void _prefilterAndFold(int n) {
    final etmp = Int32List(overlap);
    for (var c = 0; c < channels; c++) {
      final base = _memBase(c);
      combFilter(
        etmp,
        0,
        _decodeMem,
        base + decodeBufferSize - n,
        postfilterPeriodOld,
        postfilterPeriod,
        overlap,
        s16(-postfilterGainOld),
        s16(-postfilterGain),
        postfilterTapsetOld,
        postfilterTapset,
        const [],
        0,
      );
      for (var i = 0; i < overlap ~/ 2; i++) {
        _decodeMem[base + decodeBufferSize - n + i] =
            MULT16_32_Q15(mode.window[i], etmp[overlap - 1 - i]) +
            MULT16_32_Q15(mode.window[overlap - i - 1], etmp[i]);
      }
    }
  }

  void _decodeLost(int n, int lm) {
    final c = channels;
    final nb = mode.nbEBands;
    final eBands = mode.eBands;
    final mem = _decodeMem;
    final outSyn = [
      for (var ch = 0; ch < c; ch++) _memBase(ch) + decodeBufferSize - n,
    ];
    final noiseBased = lossDuration >= 40 || start != 0 || skipPlc;
    if (noiseBased) {
      final effEnd = imax(start, imin(end, mode.effEBands));
      final x = Int16List(c * n);
      for (var ch = 0; ch < c; ch++) {
        final b = _memBase(ch);
        mem.setRange(b, b + decodeBufferSize - n + overlap, mem, b + n);
      }
      if (prefilterAndFold) _prefilterAndFold(n);
      final decay = lossDuration == 0 ? 1536 : 512;
      for (var ch = 0; ch < c; ch++) {
        for (var i = start; i < end; i++) {
          _oldBandE[ch * nb + i] = imax(
            _backgroundLogE[ch * nb + i],
            _oldBandE[ch * nb + i] - decay,
          );
        }
      }
      var seed = rng;
      for (var ch = 0; ch < c; ch++) {
        for (var i = start; i < effEnd; i++) {
          final boffs = n * ch + (eBands[i] << lm);
          final blen = (eBands[i + 1] - eBands[i]) << lm;
          for (var j = 0; j < blen; j++) {
            seed = celtLcgRand(seed);
            x[boffs + j] = s32(seed) >> 20;
          }
          renormaliseVector(x, boffs, blen, q15One);
        }
      }
      rng = seed;
      _synthesis(
        x,
        outSyn,
        _oldBandE,
        start,
        effEnd,
        c,
        c,
        false,
        lm,
        downsample,
        false,
      );
      prefilterAndFold = false;
      skipPlc = true;
    } else {
      var fade = q15One;
      int pitchIndex;
      if (lossDuration == 0) {
        lastPitchIndex = pitchIndex = _plcPitchSearch(c);
      } else {
        pitchIndex = lastPitchIndex;
        fade = 26214; // QCONST16(.8f, 15)
      }
      final excLength = imin(2 * pitchIndex, maxPeriod);
      final excBuf = Int16List(maxPeriod + celtLpcOrder);
      const exc = celtLpcOrder;
      final firTmp = Int16List(excLength);
      final window = mode.window;
      for (var ch = 0; ch < c; ch++) {
        var s1 = 0;
        final buf = _memBase(ch);
        for (var i = 0; i < maxPeriod + celtLpcOrder; i++) {
          excBuf[exc + i - celtLpcOrder] = SROUND16(
            mem[buf + decodeBufferSize - maxPeriod - celtLpcOrder + i],
            sigShift,
          );
        }
        final lpcOff = ch * celtLpcOrder;
        if (lossDuration == 0) {
          final ac = Int32List(celtLpcOrder + 1);
          celtAutocorr(
            excBuf,
            exc,
            ac,
            window,
            overlap,
            celtLpcOrder,
            maxPeriod,
          );
          ac[0] += ac[0] >> 13;
          for (var i = 1; i <= celtLpcOrder; i++) {
            ac[i] -= MULT16_32_Q15(2 * i * i, ac[i]);
          }
          celtLpc(_lpc, ac, celtLpcOrder, lpcOff);
          while (true) {
            var tmp = q15One;
            var sum = 4096;
            for (var i = 0; i < celtLpcOrder; i++) {
              sum += _lpc[lpcOff + i].abs();
            }
            if (sum < 65535) break;
            for (var i = 0; i < celtLpcOrder; i++) {
              tmp = s16(MULT16_16_Q15(32440, tmp));
              _lpc[lpcOff + i] = MULT16_16_Q15(_lpc[lpcOff + i], tmp);
            }
          }
        }
        final lpc = Int16List.sublistView(_lpc, lpcOff, lpcOff + celtLpcOrder);
        celtFir(
          excBuf,
          exc + maxPeriod - excLength,
          lpc,
          firTmp,
          0,
          excLength,
          celtLpcOrder,
        );
        excBuf.setRange(exc + maxPeriod - excLength, exc + maxPeriod, firTmp);
        int decay;
        {
          var e1 = 1, e2 = 1;
          final shift = imax(
            0,
            2 *
                    celtZlog2(
                      celtMaxabs16(
                        excBuf,
                        exc + maxPeriod - excLength,
                        excLength,
                      ),
                    ) -
                20,
          );
          final decayLength = excLength >> 1;
          for (var i = 0; i < decayLength; i++) {
            var e = excBuf[exc + maxPeriod - decayLength + i];
            e1 += MULT16_16(e, e) >> shift;
            e = excBuf[exc + maxPeriod - 2 * decayLength + i];
            e2 += MULT16_16(e, e) >> shift;
          }
          e1 = s32(e1);
          e2 = s32(e2);
          e1 = imin(e1, e2);
          decay = s16(celtSqrt(fracDiv32(e1 >> 1, e2)));
        }
        mem.setRange(buf, buf + decodeBufferSize - n, mem, buf + n);
        final extrapolationOffset = maxPeriod - pitchIndex;
        final extrapolationLen = n + overlap;
        var attenuation = s16(MULT16_16_Q15(fade, decay));
        for (var i = 0, j = 0; i < extrapolationLen; i++, j++) {
          if (j >= pitchIndex) {
            j -= pitchIndex;
            attenuation = s16(MULT16_16_Q15(attenuation, decay));
          }
          mem[buf + decodeBufferSize - n + i] = SHL32(
            MULT16_16_Q15(attenuation, excBuf[exc + extrapolationOffset + j]),
            sigShift,
          );
          final tmp = SROUND16(
            mem[buf +
                decodeBufferSize -
                maxPeriod -
                n +
                extrapolationOffset +
                j],
            sigShift,
          );
          s1 += MULT16_16(tmp, tmp) >> 10;
        }
        s1 = s32(s1);
        {
          final lpcMem = Int16List(celtLpcOrder);
          for (var i = 0; i < celtLpcOrder; i++) {
            lpcMem[i] = SROUND16(
              mem[buf + decodeBufferSize - n - 1 - i],
              sigShift,
            );
          }
          final o = buf + decodeBufferSize - n;
          celtIir(mem, o, lpc, mem, o, extrapolationLen, celtLpcOrder, lpcMem);
          for (var i = 0; i < extrapolationLen; i++) {
            mem[o + i] = SATURATE(mem[o + i], sigSat);
          }
        }
        {
          var s2 = 0;
          final o = buf + decodeBufferSize - n;
          for (var i = 0; i < extrapolationLen; i++) {
            final tmp = SROUND16(mem[o + i], sigShift);
            s2 += MULT16_16(tmp, tmp) >> 10;
          }
          s2 = s32(s2);
          if (!(s1 > (s2 >> 2))) {
            mem.fillRange(o, o + extrapolationLen, 0);
          } else if (s1 < s2) {
            final ratio = s16(celtSqrt(fracDiv32((s1 >> 1) + 1, s2 + 1)));
            for (var i = 0; i < overlap; i++) {
              final tmpG = s16(
                q15One - MULT16_16_Q15(window[i], q15One - ratio),
              );
              mem[o + i] = MULT16_32_Q15(tmpG, mem[o + i]);
            }
            for (var i = overlap; i < extrapolationLen; i++) {
              mem[o + i] = MULT16_32_Q15(ratio, mem[o + i]);
            }
          }
        }
      }
      prefilterAndFold = true;
    }
    lossDuration = imin(10000, lossDuration + (1 << lm));
  }

  /// C `celt_decode_with_ec`. Decodes [len] bytes of [data] (from
  /// [dataOff]); a null [data] or `len <= 1` runs packet-loss concealment.
  /// [dec] is an already-initialised range decoder (hybrid mode) or null.
  /// Writes interleaved PCM to [pcm] from [pcmOff], adding to it when
  /// [accum]. Returns samples per channel or a negative error.
  int decode(
    Uint8List? data,
    int dataOff,
    int len,
    Int16List pcm,
    int pcmOff,
    int frameSize, {
    EcDec? dec,
    bool accum = false,
  }) {
    final cc = channels;
    final c = streamChannels;
    final nb = mode.nbEBands;
    final eBands = mode.eBands;
    final mem = _decodeMem;
    frameSize *= downsample;
    var lm = 0;
    for (; lm <= mode.maxLM; lm++) {
      if (mode.shortMdctSize << lm == frameSize) break;
    }
    if (lm > mode.maxLM) return opusBadArg;
    final m = 1 << lm;
    if (len < 0 || len > 1275) return opusBadArg;
    final n = m * mode.shortMdctSize;
    final outSyn = [
      for (var ch = 0; ch < cc; ch++) _memBase(ch) + decodeBufferSize - n,
    ];
    var effEnd = end;
    if (effEnd > mode.effEBands) effEnd = mode.effEBands;

    if (data == null || len <= 1) {
      _decodeLost(n, lm);
      _deemphasis(outSyn, pcm, pcmOff, n, cc, downsample, accum);
      return frameSize ~/ downsample;
    }
    if (lossDuration == 0) skipPlc = false;
    dec ??= EcDec(data, len, dataOff);
    if (c == 1) {
      for (var i = 0; i < nb; i++) {
        _oldBandE[i] = imax(_oldBandE[i], _oldBandE[nb + i]);
      }
    }
    var totalBits = len * 8;
    var tell = dec.tell();
    bool silence;
    if (tell >= totalBits) {
      silence = true;
    } else if (tell == 1) {
      silence = dec.bitLogp(15) != 0;
    } else {
      silence = false;
    }
    if (silence) {
      tell = len * 8;
      dec.nbitsTotal += tell - dec.tell();
    }
    var postfilterGainNew = 0;
    var postfilterPitch = 0;
    var postfilterTapsetNew = 0;
    if (start == 0 && tell + 16 <= totalBits) {
      if (dec.bitLogp(1) != 0) {
        final octave = dec.uint(6);
        postfilterPitch = (16 << octave) + dec.bits(4 + octave) - 1;
        final qg = dec.bits(3);
        if (dec.tell() + 2 <= totalBits) {
          postfilterTapsetNew = dec.icdf(tapsetIcdf, 2);
        }
        postfilterGainNew = 3072 * (qg + 1);
      }
      tell = dec.tell();
    }
    var isTransient = false;
    if (lm > 0 && tell + 3 <= totalBits) {
      isTransient = dec.bitLogp(3) != 0;
      tell = dec.tell();
    }
    final shortBlocks = isTransient;
    final intraEner = tell + 3 <= totalBits ? dec.bitLogp(3) : 0;
    if (intraEner == 0 && lossDuration != 0) {
      for (var ch = 0; ch < 2; ch++) {
        var safety = 0;
        final missing = imin(10, lossDuration >> lm);
        if (lm == 0) {
          safety = 1536;
        } else if (lm == 1) {
          safety = 512;
        }
        for (var i = start; i < end; i++) {
          final k = ch * nb + i;
          if (_oldBandE[k] < imax(_oldLogE[k], _oldLogE2[k])) {
            var e0 = _oldBandE[k];
            final e1 = _oldLogE[k];
            final e2 = _oldLogE2[k];
            final slope = imax(e1 - e0, (e2 - e0) >> 1);
            e0 -= imax(0, (1 + missing) * slope);
            _oldBandE[k] = imax(-20480, e0);
          } else {
            _oldBandE[k] = imin(imin(_oldBandE[k], _oldLogE[k]), _oldLogE2[k]);
          }
          _oldBandE[k] -= safety;
        }
      }
    }
    unquantCoarseEnergy(mode, start, end, _oldBandE, intraEner, dec, c, lm);
    final tfRes = Int32List(nb);
    _tfDecode(start, end, isTransient, tfRes, lm, dec);
    tell = dec.tell();
    var spreadDecision = spreadNormal;
    if (tell + 4 <= totalBits) spreadDecision = dec.icdf(spreadIcdf, 5);
    final cap = Int32List(nb);
    initCaps(mode, cap, lm, c);
    final offsets = Int32List(nb);
    var dynallocLogp = 6;
    totalBits <<= bitRes;
    tell = dec.tellFrac();
    for (var i = start; i < end; i++) {
      final width = c * (eBands[i + 1] - eBands[i]) << lm;
      final quanta = imin(width << bitRes, imax(6 << bitRes, width));
      var dynallocLoopLogp = dynallocLogp;
      var boost = 0;
      while (tell + (dynallocLoopLogp << bitRes) < totalBits &&
          boost < cap[i]) {
        final flag = dec.bitLogp(dynallocLoopLogp);
        tell = dec.tellFrac();
        if (flag == 0) break;
        boost += quanta;
        totalBits -= quanta;
        dynallocLoopLogp = 1;
      }
      offsets[i] = boost;
      if (boost > 0) dynallocLogp = imax(2, dynallocLogp - 1);
    }
    final fineQuant = Int32List(nb);
    final allocTrim = tell + (6 << bitRes) <= totalBits
        ? dec.icdf(trimIcdf, 7)
        : 5;
    var bits = ((len * 8) << bitRes) - dec.tellFrac() - 1;
    final antiCollapseRsv =
        isTransient && lm >= 2 && bits >= ((lm + 2) << bitRes)
        ? 1 << bitRes
        : 0;
    bits -= antiCollapseRsv;
    final pulses = Int32List(nb);
    final finePriority = Int32List(nb);
    final alloc = AllocResult();
    final codedBands = cltComputeAllocation(
      mode,
      start,
      end,
      offsets,
      cap,
      allocTrim,
      alloc,
      bits,
      pulses,
      fineQuant,
      finePriority,
      c,
      lm,
      dec,
      false,
      0,
      0,
    );
    unquantFineEnergy(mode, start, end, _oldBandE, fineQuant, dec, c);
    for (var ch = 0; ch < cc; ch++) {
      final b = _memBase(ch);
      mem.setRange(b, b + decodeBufferSize - n + overlap, mem, b + n);
    }
    final collapseMasks = Uint8List(c * nb);
    final x = Int16List(c * n);
    rng = quantAllBands(
      false,
      mode,
      start,
      end,
      x,
      c == 2 ? Int16List.sublistView(x, n) : null,
      collapseMasks,
      null,
      pulses,
      shortBlocks,
      spreadDecision,
      alloc.dualStereo != 0,
      alloc.intensity,
      tfRes,
      len * (8 << bitRes) - antiCollapseRsv,
      alloc.balance,
      dec,
      lm,
      codedBands,
      rng,
      0,
      disableInv,
    );
    var antiCollapseOn = 0;
    if (antiCollapseRsv > 0) antiCollapseOn = dec.bits(1);
    unquantEnergyFinalise(
      mode,
      start,
      end,
      _oldBandE,
      fineQuant,
      finePriority,
      len * 8 - dec.tell(),
      dec,
      c,
    );
    if (antiCollapseOn != 0) {
      antiCollapse(
        mode,
        x,
        collapseMasks,
        lm,
        c,
        n,
        start,
        end,
        _oldBandE,
        _oldLogE,
        _oldLogE2,
        pulses,
        rng,
      );
    }
    if (silence) {
      _oldBandE.fillRange(0, c * nb, -28672);
    }
    if (prefilterAndFold) _prefilterAndFold(n);
    _synthesis(
      x,
      outSyn,
      _oldBandE,
      start,
      effEnd,
      c,
      cc,
      isTransient,
      lm,
      downsample,
      silence,
    );
    for (var ch = 0; ch < cc; ch++) {
      postfilterPeriod = imax(postfilterPeriod, combFilterMinPeriod);
      postfilterPeriodOld = imax(postfilterPeriodOld, combFilterMinPeriod);
      combFilter(
        mem,
        outSyn[ch],
        mem,
        outSyn[ch],
        postfilterPeriodOld,
        postfilterPeriod,
        mode.shortMdctSize,
        postfilterGainOld,
        postfilterGain,
        postfilterTapsetOld,
        postfilterTapset,
        mode.window,
        overlap,
      );
      if (lm != 0) {
        combFilter(
          mem,
          outSyn[ch] + mode.shortMdctSize,
          mem,
          outSyn[ch] + mode.shortMdctSize,
          postfilterPeriod,
          postfilterPitch,
          n - mode.shortMdctSize,
          postfilterGain,
          postfilterGainNew,
          postfilterTapset,
          postfilterTapsetNew,
          mode.window,
          overlap,
        );
      }
    }
    postfilterPeriodOld = postfilterPeriod;
    postfilterGainOld = postfilterGain;
    postfilterTapsetOld = postfilterTapset;
    postfilterPeriod = postfilterPitch;
    postfilterGain = postfilterGainNew;
    postfilterTapset = postfilterTapsetNew;
    if (lm != 0) {
      postfilterPeriodOld = postfilterPeriod;
      postfilterGainOld = postfilterGain;
      postfilterTapsetOld = postfilterTapset;
    }
    if (c == 1) _oldBandE.setRange(nb, 2 * nb, _oldBandE);
    if (!isTransient) {
      _oldLogE2.setRange(0, 2 * nb, _oldLogE);
      _oldLogE.setRange(0, 2 * nb, _oldBandE);
    } else {
      for (var i = 0; i < 2 * nb; i++) {
        _oldLogE[i] = imin(_oldLogE[i], _oldBandE[i]);
      }
    }
    final maxBackgroundIncrease = imin(160, lossDuration + m);
    for (var i = 0; i < 2 * nb; i++) {
      _backgroundLogE[i] = imin(
        _backgroundLogE[i] + maxBackgroundIncrease,
        _oldBandE[i],
      );
    }
    for (var ch = 0; ch < 2; ch++) {
      for (var i = 0; i < start; i++) {
        _oldBandE[ch * nb + i] = 0;
        _oldLogE[ch * nb + i] = _oldLogE2[ch * nb + i] = -28672;
      }
      for (var i = end; i < nb; i++) {
        _oldBandE[ch * nb + i] = 0;
        _oldLogE[ch * nb + i] = _oldLogE2[ch * nb + i] = -28672;
      }
    }
    rng = dec.rng;
    _deemphasis(outSyn, pcm, pcmOff, n, cc, downsample, accum);
    lossDuration = 0;
    prefilterAndFold = false;
    if (dec.tell() > 8 * len) return opusInternalError;
    if (dec.error != 0) error = 1;
    return frameSize ~/ downsample;
  }
}
