// Pure-Dart port of the libopus SILK decoder (v1.5.2, FIXED_POINT, no
// DEEP_PLC / OSCE): dec_API.c, init_decoder.c, decoder_set_fs.c,
// decode_frame.c, decode_indices.c, decode_pulses.c, shell_coder.c (decode),
// code_signs.c (decode), decode_pitch.c, gain_quant.c (dequant),
// decode_parameters.c, decode_core.c, PLC.c, CNG.c, stereo_decode_pred.c,
// stereo_MS_to_LR.c.
//
// Copyright (c) 2006-2011 Skype Limited. BSD 3-clause licence:
// LICENSES/opus.txt.

import 'dart:typed_data';

import '../celt/entcode.dart';
import 'nlsf.dart';
import 'resampler.dart';
import 'sigproc.dart';
import 'tables.dart';

const int typeNoVoiceActivity = 0;
const int typeUnvoiced = 1;
const int typeVoiced = 2;

const int codeIndependently = 0;
const int codeIndependentlyNoLtpScaling = 1;
const int codeConditionally = 2;

/// C `FLAG_DECODE_NORMAL`, `FLAG_PACKET_LOST`, `FLAG_DECODE_LBRR`.
const int flagDecodeNormal = 0;
const int flagPacketLost = 1;
const int flagDecodeLbrr = 2;

const int silkDecInvalidSamplingFrequency = -200;
const int silkDecInvalidFrameSize = -203;

const int _maxNbSubfr = 4;
const int _maxFrameLength = 320;
const int _maxSubFrameLength = 80;
const int _ltpOrder = 5;
const int _maxFramesPerPacket = 3;
const int _shellFrameLength = 16;
const int _nLevelsQgain = 64;
const int _minDeltaGainQuant = -4;
const int _maxDeltaGainQuant = 36;
const int _offsetGain = (2 * 128) ~/ 6 + 16 * 128; // OFFSET
const int _invScaleQ16 = (65536 * (((88 - 2) * 128) ~/ 6)) ~/ (64 - 1);
const int _quantLevelAdjustQ10 = 80;
const int _bweAfterLossQ16 = 63570;
const int _cngBufMaskMax = 255;
const int _cngGainSmthQ16 = 4634;
const int _cngGainSmthThresholdQ16 = 46396;
const int _cngNlsfSmthQ16 = 16348;

/// C `SideInfoIndices`.
class SilkIndices {
  final Int8List gainsIndices = Int8List(_maxNbSubfr);
  final Int8List ltpIndex = Int8List(_maxNbSubfr);
  final Int8List nlsfIndices = Int8List(maxLpcOrder + 1);
  int lagIndex = 0;
  int contourIndex = 0;
  int signalType = 0;
  int quantOffsetType = 0;
  int nlsfInterpCoefQ2 = 0;
  int perIndex = 0;
  int ltpScaleIndex = 0;
  int seed = 0;

  void reset() {
    gainsIndices.fillRange(0, _maxNbSubfr, 0);
    ltpIndex.fillRange(0, _maxNbSubfr, 0);
    nlsfIndices.fillRange(0, maxLpcOrder + 1, 0);
    lagIndex = contourIndex = signalType = quantOffsetType = 0;
    nlsfInterpCoefQ2 = perIndex = ltpScaleIndex = seed = 0;
  }
}

/// C `silk_decoder_control`.
class _DecCtrl {
  final Int32List pitchL = Int32List(_maxNbSubfr);
  final Int32List gainsQ16 = Int32List(_maxNbSubfr);

  /// C `PredCoef_Q12[2][MAX_LPC_ORDER]`: row r at offset r * 16.
  final Int16List predCoefQ12 = Int16List(2 * maxLpcOrder);
  final Int16List ltpCoefQ14 = Int16List(_ltpOrder * _maxNbSubfr);
  int ltpScaleQ14 = 0;
}

/// C `silk_PLC_struct`.
class _PlcState {
  int pitchLQ8 = 0;
  final Int16List ltpCoefQ14 = Int16List(_ltpOrder);
  final Int16List prevLpcQ12 = Int16List(maxLpcOrder);
  int lastFrameLost = 0;
  int randSeed = 0;
  int randScaleQ14 = 0;
  int concEnergy = 0;
  int concEnergyShift = 0;
  int prevLtpScaleQ14 = 0;
  final Int32List prevGainQ16 = Int32List(2);
  int fsKHz = 0;
  int nbSubfr = 0;
  int subfrLength = 0;

  void clear() {
    pitchLQ8 = 0;
    ltpCoefQ14.fillRange(0, _ltpOrder, 0);
    prevLpcQ12.fillRange(0, maxLpcOrder, 0);
    lastFrameLost = randSeed = randScaleQ14 = concEnergy = 0;
    concEnergyShift = prevLtpScaleQ14 = fsKHz = nbSubfr = subfrLength = 0;
    prevGainQ16.fillRange(0, 2, 0);
  }
}

/// C `silk_CNG_struct`.
class _CngState {
  final Int32List excBufQ14 = Int32List(_maxFrameLength);
  final Int16List smthNlsfQ15 = Int16List(maxLpcOrder);
  final Int32List synthState = Int32List(maxLpcOrder);
  int smthGainQ16 = 0;
  int randSeed = 0;
  int fsKHz = 0;

  void clear() {
    excBufQ14.fillRange(0, _maxFrameLength, 0);
    smthNlsfQ15.fillRange(0, maxLpcOrder, 0);
    synthState.fillRange(0, maxLpcOrder, 0);
    smthGainQ16 = randSeed = fsKHz = 0;
  }
}

/// C `silk_decoder_state`: one SILK channel.
class SilkChannelDecoder {
  SilkChannelDecoder() {
    reset();
  }

  int prevGainQ16 = 0;
  final Int32List excQ14 = Int32List(_maxFrameLength);
  final Int32List sLpcQ14Buf = Int32List(maxLpcOrder);
  final Int16List outBuf = Int16List(_maxFrameLength + 2 * _maxSubFrameLength);
  int lagPrev = 0;
  int lastGainIndex = 0;
  int fsKHz = 0;
  int fsApiHz = 0;
  int nbSubfr = 0;
  int frameLength = 0;
  int subfrLength = 0;
  int ltpMemLength = 0;
  int lpcOrder = 0;
  final Int16List prevNlsfQ15 = Int16List(maxLpcOrder);
  int firstFrameAfterReset = 0;
  List<int> pitchLagLowBitsIcdf = const [];
  List<int> pitchContourIcdf = const [];
  int nFramesDecoded = 0;
  int nFramesPerPacket = 0;
  int ecPrevSignalType = 0;
  int ecPrevLagIndex = 0;
  final Int32List vadFlags = Int32List(_maxFramesPerPacket);
  int lbrrFlag = 0;
  final Int32List lbrrFlags = Int32List(_maxFramesPerPacket);
  final SilkResampler resampler = SilkResampler();
  NlsfCodebook nlsfCb = silkNlsfCbNbMb;
  final SilkIndices indices = SilkIndices();
  final _CngState _cng = _CngState();
  int lossCnt = 0;
  int prevSignalType = 0;
  final _PlcState _plc = _PlcState();

  /// C `silk_reset_decoder` (also `silk_init_decoder`).
  void reset() {
    prevGainQ16 = 0;
    excQ14.fillRange(0, excQ14.length, 0);
    sLpcQ14Buf.fillRange(0, sLpcQ14Buf.length, 0);
    outBuf.fillRange(0, outBuf.length, 0);
    lagPrev = lastGainIndex = fsKHz = fsApiHz = nbSubfr = frameLength = 0;
    subfrLength = ltpMemLength = lpcOrder = 0;
    prevNlsfQ15.fillRange(0, maxLpcOrder, 0);
    pitchLagLowBitsIcdf = const [];
    pitchContourIcdf = const [];
    nFramesDecoded = nFramesPerPacket = ecPrevSignalType = ecPrevLagIndex = 0;
    vadFlags.fillRange(0, _maxFramesPerPacket, 0);
    lbrrFlag = 0;
    lbrrFlags.fillRange(0, _maxFramesPerPacket, 0);
    resampler.clear();
    indices.reset();
    _cng.clear();
    lossCnt = prevSignalType = 0;
    _plc.clear();
    firstFrameAfterReset = 1;
    prevGainQ16 = 65536;
    _cngReset();
    _plcReset();
  }

  /// C `silk_decoder_set_fs`.
  int setFs(int fsKHzNew, int fsApiHzNew) {
    var ret = 0;
    subfrLength = 5 * fsKHzNew;
    final frameLengthNew = nbSubfr * subfrLength;
    if (fsKHz != fsKHzNew || fsApiHz != fsApiHzNew) {
      ret += resampler.init(fsKHzNew * 1000, fsApiHzNew, false);
      fsApiHz = fsApiHzNew;
    }
    if (fsKHz != fsKHzNew || frameLengthNew != frameLength) {
      if (fsKHzNew == 8) {
        pitchContourIcdf = nbSubfr == _maxNbSubfr
            ? silk_pitch_contour_NB_iCDF
            : silk_pitch_contour_10_ms_NB_iCDF;
      } else {
        pitchContourIcdf = nbSubfr == _maxNbSubfr
            ? silk_pitch_contour_iCDF
            : silk_pitch_contour_10_ms_iCDF;
      }
      if (fsKHz != fsKHzNew) {
        ltpMemLength = 20 * fsKHzNew;
        if (fsKHzNew == 8 || fsKHzNew == 12) {
          lpcOrder = 10;
          nlsfCb = silkNlsfCbNbMb;
        } else {
          lpcOrder = maxLpcOrder;
          nlsfCb = silkNlsfCbWb;
        }
        pitchLagLowBitsIcdf = fsKHzNew == 16
            ? silk_uniform8_iCDF
            : (fsKHzNew == 12 ? silk_uniform6_iCDF : silk_uniform4_iCDF);
        firstFrameAfterReset = 1;
        lagPrev = 100;
        lastGainIndex = 10;
        prevSignalType = typeNoVoiceActivity;
        outBuf.fillRange(0, outBuf.length, 0);
        sLpcQ14Buf.fillRange(0, sLpcQ14Buf.length, 0);
      }
      fsKHz = fsKHzNew;
      frameLength = frameLengthNew;
    }
    return ret;
  }

  // ---------------------------------------------------------------- indices

  /// C `silk_decode_indices`.
  void decodeIndices(
    EcDec dec,
    int frameIndex,
    bool decodeLbrr,
    int condCoding,
  ) {
    final ind = indices;
    int ix;
    if (decodeLbrr || vadFlags[frameIndex] != 0) {
      ix = dec.icdf(silk_type_offset_VAD_iCDF, 8) + 2;
    } else {
      ix = dec.icdf(silk_type_offset_no_VAD_iCDF, 8);
    }
    ind.signalType = ix >> 1;
    ind.quantOffsetType = ix & 1;
    if (condCoding == codeConditionally) {
      ind.gainsIndices[0] = dec.icdf(silk_delta_gain_iCDF, 8);
    } else {
      ind.gainsIndices[0] =
          dec.icdf(silk_gain_iCDF, 8, ind.signalType * 8) << 3;
      ind.gainsIndices[0] += dec.icdf(silk_uniform8_iCDF, 8);
    }
    for (var i = 1; i < nbSubfr; i++) {
      ind.gainsIndices[i] = dec.icdf(silk_delta_gain_iCDF, 8);
    }
    final cb = nlsfCb;
    ind.nlsfIndices[0] = dec.icdf(
      cb.cb1Icdf,
      8,
      (ind.signalType >> 1) * cb.nVectors,
    );
    final ecIx = Int16List(maxLpcOrder);
    final predQ8 = Uint8List(maxLpcOrder);
    silkNlsfUnpack(ecIx, predQ8, cb, ind.nlsfIndices[0]);
    for (var i = 0; i < cb.order; i++) {
      ix = dec.icdf(cb.ecIcdf, 8, ecIx[i]);
      if (ix == 0) {
        ix -= dec.icdf(silk_NLSF_EXT_iCDF, 8);
      } else if (ix == 2 * nlsfQuantMaxAmplitude) {
        ix += dec.icdf(silk_NLSF_EXT_iCDF, 8);
      }
      ind.nlsfIndices[i + 1] = ix - nlsfQuantMaxAmplitude;
    }
    if (nbSubfr == _maxNbSubfr) {
      ind.nlsfInterpCoefQ2 = dec.icdf(silk_NLSF_interpolation_factor_iCDF, 8);
    } else {
      ind.nlsfInterpCoefQ2 = 4;
    }
    if (ind.signalType == typeVoiced) {
      var decodeAbsoluteLagIndex = true;
      if (condCoding == codeConditionally && ecPrevSignalType == typeVoiced) {
        var deltaLagIndex = dec.icdf(silk_pitch_delta_iCDF, 8);
        if (deltaLagIndex > 0) {
          deltaLagIndex -= 9;
          ind.lagIndex = s16(ecPrevLagIndex + deltaLagIndex);
          decodeAbsoluteLagIndex = false;
        }
      }
      if (decodeAbsoluteLagIndex) {
        ind.lagIndex = s16(dec.icdf(silk_pitch_lag_iCDF, 8) * (fsKHz >> 1));
        ind.lagIndex = s16(ind.lagIndex + dec.icdf(pitchLagLowBitsIcdf, 8));
      }
      ecPrevLagIndex = ind.lagIndex;
      ind.contourIndex = dec.icdf(pitchContourIcdf, 8);
      ind.perIndex = dec.icdf(silk_LTP_per_index_iCDF, 8);
      for (var k = 0; k < nbSubfr; k++) {
        ind.ltpIndex[k] = dec.icdf(silkLtpGainIcdfPtrs[ind.perIndex], 8);
      }
      if (condCoding == codeIndependently) {
        ind.ltpScaleIndex = dec.icdf(silk_LTPscale_iCDF, 8);
      } else {
        ind.ltpScaleIndex = 0;
      }
    }
    ecPrevSignalType = ind.signalType;
    ind.seed = dec.icdf(silk_uniform4_iCDF, 8);
  }

  // ---------------------------------------------------------- frame decode

  /// C `silk_decode_parameters`.
  void _decodeParameters(_DecCtrl ctrl, int condCoding) {
    final ind = indices;
    // silk_gains_dequant
    var prevInd = lastGainIndex;
    for (var k = 0; k < nbSubfr; k++) {
      if (k == 0 && condCoding != codeConditionally) {
        prevInd = silk_max(ind.gainsIndices[k], prevInd - 16);
      } else {
        final indTmp = ind.gainsIndices[k] + _minDeltaGainQuant;
        final thr = 2 * _maxDeltaGainQuant - _nLevelsQgain + prevInd;
        if (indTmp > thr) {
          prevInd += (indTmp << 1) - thr;
        } else {
          prevInd += indTmp;
        }
      }
      prevInd = silk_LIMIT(prevInd, 0, _nLevelsQgain - 1);
      ctrl.gainsQ16[k] = silk_log2lin(
        silk_min(silk_SMULWB(_invScaleQ16, prevInd) + _offsetGain, 3967),
      );
    }
    lastGainIndex = prevInd;

    final nlsfQ15 = Int16List(maxLpcOrder);
    silkNlsfDecode(nlsfQ15, ind.nlsfIndices, nlsfCb);
    silkNlsf2a(ctrl.predCoefQ12, nlsfQ15, lpcOrder, maxLpcOrder);
    if (firstFrameAfterReset == 1) ind.nlsfInterpCoefQ2 = 4;
    if (ind.nlsfInterpCoefQ2 < 4) {
      final nlsf0Q15 = Int16List(maxLpcOrder);
      for (var i = 0; i < lpcOrder; i++) {
        nlsf0Q15[i] =
            prevNlsfQ15[i] +
            (silk_MUL(ind.nlsfInterpCoefQ2, nlsfQ15[i] - prevNlsfQ15[i]) >> 2);
      }
      silkNlsf2a(ctrl.predCoefQ12, nlsf0Q15, lpcOrder);
    } else {
      ctrl.predCoefQ12.setRange(0, lpcOrder, ctrl.predCoefQ12, maxLpcOrder);
    }
    prevNlsfQ15.setRange(0, lpcOrder, nlsfQ15);
    if (lossCnt != 0) {
      silk_bwexpander(ctrl.predCoefQ12, lpcOrder, _bweAfterLossQ16);
      silk_bwexpander(
        ctrl.predCoefQ12,
        lpcOrder,
        _bweAfterLossQ16,
        maxLpcOrder,
      );
    }
    if (ind.signalType == typeVoiced) {
      _decodePitch(ind.lagIndex, ind.contourIndex, ctrl.pitchL);
      final cbk = silkLtpVqPtrsQ7[ind.perIndex];
      for (var k = 0; k < nbSubfr; k++) {
        final ix = ind.ltpIndex[k];
        for (var i = 0; i < _ltpOrder; i++) {
          ctrl.ltpCoefQ14[k * _ltpOrder + i] = cbk[ix * _ltpOrder + i] << 7;
        }
      }
      ctrl.ltpScaleQ14 = silk_LTPScales_table_Q14[ind.ltpScaleIndex];
    } else {
      ctrl.pitchL.fillRange(0, nbSubfr, 0);
      ctrl.ltpCoefQ14.fillRange(0, _ltpOrder * nbSubfr, 0);
      ind.perIndex = 0;
      ctrl.ltpScaleQ14 = 0;
    }
  }

  /// C `silk_decode_pitch`.
  void _decodePitch(int lagIndex, int contourIndex, Int32List pitchLags) {
    List<int> cb;
    int cbkSize;
    if (fsKHz == 8) {
      if (nbSubfr == _maxNbSubfr) {
        cb = silk_CB_lags_stage2;
        cbkSize = 11;
      } else {
        cb = silk_CB_lags_stage2_10_ms;
        cbkSize = 3;
      }
    } else {
      if (nbSubfr == _maxNbSubfr) {
        cb = silk_CB_lags_stage3;
        cbkSize = 34;
      } else {
        cb = silk_CB_lags_stage3_10_ms;
        cbkSize = 12;
      }
    }
    final minLag = 2 * fsKHz;
    final maxLag = 18 * fsKHz;
    final lag = minLag + lagIndex;
    for (var k = 0; k < nbSubfr; k++) {
      pitchLags[k] = silk_LIMIT(
        lag + cb[k * cbkSize + contourIndex],
        minLag,
        maxLag,
      );
    }
  }

  /// C `silk_decode_core`.
  void _decodeCore(_DecCtrl ctrl, Int16List xq, int xqOff, Int16List pulses) {
    final ind = indices;
    final sLtp = Int16List(ltpMemLength);
    final sLtpQ15 = Int32List(ltpMemLength + frameLength);
    final resQ14 = Int32List(subfrLength);
    final sLpcQ14 = Int32List(subfrLength + maxLpcOrder);
    final offsetQ10 =
        silk_Quantization_Offsets_Q10[(ind.signalType >> 1) * 2 +
            ind.quantOffsetType];
    final nlsfInterpolationFlag = ind.nlsfInterpCoefQ2 < 4;
    var randSeed = ind.seed;
    for (var i = 0; i < frameLength; i++) {
      randSeed = silk_RAND(randSeed);
      var e = pulses[i] << 14;
      if (e > 0) {
        e -= _quantLevelAdjustQ10 << 4;
      } else if (e < 0) {
        e += _quantLevelAdjustQ10 << 4;
      }
      e += offsetQ10 << 4;
      if (randSeed < 0) e = -e;
      excQ14[i] = e;
      randSeed = silk_ADD32_ovflw(randSeed, pulses[i]);
    }
    sLpcQ14.setRange(0, maxLpcOrder, sLpcQ14Buf);
    var pexc = 0;
    var pxq = xqOff;
    var sLtpBufIdx = ltpMemLength;
    final aQ12 = Int16List(maxLpcOrder);
    var lag = 0;
    for (var k = 0; k < nbSubfr; k++) {
      aQ12.setRange(0, lpcOrder, ctrl.predCoefQ12, (k >> 1) * maxLpcOrder);
      final bOff = k * _ltpOrder;
      var signalType = ind.signalType;
      final gainQ10 = ctrl.gainsQ16[k] >> 6;
      var invGainQ31 = silk_INVERSE32_varQ(ctrl.gainsQ16[k], 47);
      int gainAdjQ16;
      if (ctrl.gainsQ16[k] != prevGainQ16) {
        gainAdjQ16 = silk_DIV32_varQ(prevGainQ16, ctrl.gainsQ16[k], 16);
        for (var i = 0; i < maxLpcOrder; i++) {
          sLpcQ14[i] = silk_SMULWW(gainAdjQ16, sLpcQ14[i]);
        }
      } else {
        gainAdjQ16 = 1 << 16;
      }
      prevGainQ16 = ctrl.gainsQ16[k];
      if (lossCnt != 0 &&
          prevSignalType == typeVoiced &&
          ind.signalType != typeVoiced &&
          k < _maxNbSubfr ~/ 2) {
        ctrl.ltpCoefQ14.fillRange(bOff, bOff + _ltpOrder, 0);
        ctrl.ltpCoefQ14[bOff + _ltpOrder ~/ 2] = 4096; // 0.25 in Q14
        signalType = typeVoiced;
        ctrl.pitchL[k] = lagPrev;
      }
      if (signalType == typeVoiced) {
        lag = ctrl.pitchL[k];
        if (k == 0 || (k == 2 && nlsfInterpolationFlag)) {
          final startIdx = ltpMemLength - lag - lpcOrder - _ltpOrder ~/ 2;
          if (k == 2) {
            outBuf.setRange(
              ltpMemLength,
              ltpMemLength + 2 * subfrLength,
              xq,
              xqOff,
            );
          }
          silkLpcAnalysisFilter(
            sLtp,
            startIdx,
            outBuf,
            startIdx + k * subfrLength,
            aQ12,
            0,
            ltpMemLength - startIdx,
            lpcOrder,
          );
          if (k == 0) {
            invGainQ31 = silk_LSHIFT(
              silk_SMULWB(invGainQ31, ctrl.ltpScaleQ14),
              2,
            );
          }
          for (var i = 0; i < lag + _ltpOrder ~/ 2; i++) {
            sLtpQ15[sLtpBufIdx - i - 1] = silk_SMULWB(
              invGainQ31,
              sLtp[ltpMemLength - i - 1],
            );
          }
        } else if (gainAdjQ16 != 1 << 16) {
          for (var i = 0; i < lag + _ltpOrder ~/ 2; i++) {
            sLtpQ15[sLtpBufIdx - i - 1] = silk_SMULWW(
              gainAdjQ16,
              sLtpQ15[sLtpBufIdx - i - 1],
            );
          }
        }
      }
      Int32List pres;
      int presOff;
      if (signalType == typeVoiced) {
        var p = sLtpBufIdx - lag + _ltpOrder ~/ 2;
        final b = ctrl.ltpCoefQ14;
        for (var i = 0; i < subfrLength; i++) {
          var ltpPredQ13 = 2;
          ltpPredQ13 = silk_SMLAWB(ltpPredQ13, sLtpQ15[p], b[bOff]);
          ltpPredQ13 = silk_SMLAWB(ltpPredQ13, sLtpQ15[p - 1], b[bOff + 1]);
          ltpPredQ13 = silk_SMLAWB(ltpPredQ13, sLtpQ15[p - 2], b[bOff + 2]);
          ltpPredQ13 = silk_SMLAWB(ltpPredQ13, sLtpQ15[p - 3], b[bOff + 3]);
          ltpPredQ13 = silk_SMLAWB(ltpPredQ13, sLtpQ15[p - 4], b[bOff + 4]);
          p++;
          resQ14[i] = silk_ADD_LSHIFT32(excQ14[pexc + i], ltpPredQ13, 1);
          sLtpQ15[sLtpBufIdx] = silk_LSHIFT(resQ14[i], 1);
          sLtpBufIdx++;
        }
        pres = resQ14;
        presOff = 0;
      } else {
        pres = excQ14;
        presOff = pexc;
      }
      for (var i = 0; i < subfrLength; i++) {
        var lpcPredQ10 = lpcOrder >> 1;
        final base = maxLpcOrder + i;
        for (var j = 0; j < lpcOrder; j++) {
          lpcPredQ10 = silk_SMLAWB(lpcPredQ10, sLpcQ14[base - j - 1], aQ12[j]);
        }
        sLpcQ14[base] = silk_ADD_SAT32(
          pres[presOff + i],
          silk_LSHIFT_SAT32(lpcPredQ10, 4),
        );
        xq[pxq + i] = silk_SAT16(
          silk_RSHIFT_ROUND(silk_SMULWW(sLpcQ14[base], gainQ10), 8),
        );
      }
      sLpcQ14.setRange(0, maxLpcOrder, sLpcQ14, subfrLength);
      pexc += subfrLength;
      pxq += subfrLength;
    }
    sLpcQ14Buf.setRange(0, maxLpcOrder, sLpcQ14);
  }

  /// C `silk_decode_frame`. Writes [frameLength] samples to [out] from
  /// [outOff].
  int decodeFrame(
    EcDec? dec,
    Int16List out,
    int outOff,
    int lostFlag,
    int condCoding,
  ) {
    final l = frameLength;
    final ctrl = _DecCtrl();
    if (lostFlag == flagDecodeNormal ||
        (lostFlag == flagDecodeLbrr && lbrrFlags[nFramesDecoded] == 1)) {
      final pulses = Int16List(
        (l + _shellFrameLength - 1) & ~(_shellFrameLength - 1),
      );
      decodeIndices(
        dec!,
        nFramesDecoded,
        lostFlag != flagDecodeNormal,
        condCoding,
      );
      silkDecodePulses(
        dec,
        pulses,
        indices.signalType,
        indices.quantOffsetType,
        frameLength,
      );
      _decodeParameters(ctrl, condCoding);
      _decodeCore(ctrl, out, outOff, pulses);
      final mvLen = ltpMemLength - frameLength;
      outBuf.setRange(0, mvLen, outBuf, frameLength);
      outBuf.setRange(mvLen, mvLen + frameLength, out, outOff);
      _plcRun(ctrl, out, outOff, false);
      lossCnt = 0;
      prevSignalType = indices.signalType;
      firstFrameAfterReset = 0;
    } else {
      _plcRun(ctrl, out, outOff, true);
      final mvLen = ltpMemLength - frameLength;
      outBuf.setRange(0, mvLen, outBuf, frameLength);
      outBuf.setRange(mvLen, mvLen + frameLength, out, outOff);
    }
    _cngApply(ctrl, out, outOff, l);
    _plcGlueFrames(out, outOff, l);
    lagPrev = ctrl.pitchL[nbSubfr - 1];
    return l;
  }

  // ------------------------------------------------------------------ PLC

  static const List<int> _harmAttQ15 = [32440, 31130];
  static const List<int> _plcRandAttenuateVQ15 = [31130, 26214];
  static const List<int> _plcRandAttenuateUvQ15 = [32440, 29491];

  void _plcReset() {
    _plc.pitchLQ8 = frameLength << (8 - 1);
    _plc.prevGainQ16[0] = 1 << 16;
    _plc.prevGainQ16[1] = 1 << 16;
    _plc.subfrLength = 20;
    _plc.nbSubfr = 2;
  }

  void _plcRun(_DecCtrl ctrl, Int16List frame, int off, bool lost) {
    if (fsKHz != _plc.fsKHz) {
      _plcReset();
      _plc.fsKHz = fsKHz;
    }
    if (lost) {
      _plcConceal(ctrl, frame, off);
      lossCnt++;
    } else {
      _plcUpdate(ctrl);
    }
  }

  void _plcUpdate(_DecCtrl ctrl) {
    final plc = _plc;
    prevSignalType = indices.signalType;
    var ltpGainQ14 = 0;
    if (indices.signalType == typeVoiced) {
      for (var j = 0; j * subfrLength < ctrl.pitchL[nbSubfr - 1]; j++) {
        if (j == nbSubfr) break;
        var temp = 0;
        for (var i = 0; i < _ltpOrder; i++) {
          temp += ctrl.ltpCoefQ14[(nbSubfr - 1 - j) * _ltpOrder + i];
        }
        if (temp > ltpGainQ14) {
          ltpGainQ14 = temp;
          final o = (nbSubfr - 1 - j) * _ltpOrder;
          plc.ltpCoefQ14.setRange(0, _ltpOrder, ctrl.ltpCoefQ14, o);
          plc.pitchLQ8 = ctrl.pitchL[nbSubfr - 1 - j] << 8;
        }
      }
      plc.ltpCoefQ14.fillRange(0, _ltpOrder, 0);
      plc.ltpCoefQ14[_ltpOrder ~/ 2] = ltpGainQ14;
      if (ltpGainQ14 < 11469) {
        final scaleQ10 = silk_DIV32(11469 << 10, silk_max(ltpGainQ14, 1));
        for (var i = 0; i < _ltpOrder; i++) {
          plc.ltpCoefQ14[i] = silk_SMULBB(plc.ltpCoefQ14[i], scaleQ10) >> 10;
        }
      } else if (ltpGainQ14 > 15565) {
        final scaleQ14 = silk_DIV32(15565 << 14, silk_max(ltpGainQ14, 1));
        for (var i = 0; i < _ltpOrder; i++) {
          plc.ltpCoefQ14[i] = silk_SMULBB(plc.ltpCoefQ14[i], scaleQ14) >> 14;
        }
      }
    } else {
      plc.pitchLQ8 = (fsKHz * 18) << 8;
      plc.ltpCoefQ14.fillRange(0, _ltpOrder, 0);
    }
    plc.prevLpcQ12.setRange(0, lpcOrder, ctrl.predCoefQ12, maxLpcOrder);
    plc.prevLtpScaleQ14 = ctrl.ltpScaleQ14;
    plc.prevGainQ16.setRange(0, 2, ctrl.gainsQ16, nbSubfr - 2);
    plc.subfrLength = subfrLength;
    plc.nbSubfr = nbSubfr;
  }

  void _plcConceal(_DecCtrl ctrl, Int16List frame, int off) {
    final plc = _plc;
    final sLtpQ14 = Int32List(ltpMemLength + frameLength);
    final sLtp = Int16List(ltpMemLength);
    final prevGainQ10 = [plc.prevGainQ16[0] >> 6, plc.prevGainQ16[1] >> 6];
    if (firstFrameAfterReset != 0) {
      plc.prevLpcQ12.fillRange(0, maxLpcOrder, 0);
    }
    // silk_PLC_energy
    final excBuf = Int16List(2 * subfrLength);
    for (var k = 0; k < 2; k++) {
      for (var i = 0; i < subfrLength; i++) {
        excBuf[k * subfrLength + i] = silk_SAT16(
          silk_SMULWW(
                excQ14[i + (k + nbSubfr - 2) * subfrLength],
                prevGainQ10[k],
              ) >>
              8,
        );
      }
    }
    final (energy1, shift1) = silk_sum_sqr_shift(excBuf, 0, subfrLength);
    final (energy2, shift2) = silk_sum_sqr_shift(
      excBuf,
      subfrLength,
      subfrLength,
    );
    int randOff;
    if (energy1 >> shift2 < energy2 >> shift1) {
      randOff = silk_max(0, (plc.nbSubfr - 1) * plc.subfrLength - 128);
    } else {
      randOff = silk_max(0, plc.nbSubfr * plc.subfrLength - 128);
    }
    final b = plc.ltpCoefQ14;
    var randScaleQ14 = plc.randScaleQ14;
    final harmGainQ15 = _harmAttQ15[silk_min(1, lossCnt)];
    var randGainQ15 = prevSignalType == typeVoiced
        ? _plcRandAttenuateVQ15[silk_min(1, lossCnt)]
        : _plcRandAttenuateUvQ15[silk_min(1, lossCnt)];
    silk_bwexpander(plc.prevLpcQ12, lpcOrder, 64881); // BWE_COEF 0.99
    final aQ12 = Int16List(maxLpcOrder)..setRange(0, lpcOrder, plc.prevLpcQ12);
    if (lossCnt == 0) {
      randScaleQ14 = 1 << 14;
      if (prevSignalType == typeVoiced) {
        for (var i = 0; i < _ltpOrder; i++) {
          randScaleQ14 = s16(randScaleQ14 - b[i]);
        }
        randScaleQ14 = silk_max(3277, randScaleQ14);
        randScaleQ14 = s16(
          silk_SMULBB(randScaleQ14, plc.prevLtpScaleQ14) >> 14,
        );
      } else {
        final invGainQ30 = silkLpcInversePredGain(plc.prevLpcQ12, lpcOrder);
        var downScaleQ30 = silk_min((1 << 30) >> 3, invGainQ30);
        downScaleQ30 = silk_max((1 << 30) >> 8, downScaleQ30);
        downScaleQ30 = silk_LSHIFT(downScaleQ30, 3);
        randGainQ15 = silk_SMULWB(downScaleQ30, randGainQ15) >> 14;
      }
    }
    var randSeed = plc.randSeed;
    var lag = silk_RSHIFT_ROUND(plc.pitchLQ8, 8);
    var sLtpBufIdx = ltpMemLength;
    var idx = ltpMemLength - lag - lpcOrder - _ltpOrder ~/ 2;
    silkLpcAnalysisFilter(
      sLtp,
      idx,
      outBuf,
      idx,
      aQ12,
      0,
      ltpMemLength - idx,
      lpcOrder,
    );
    var invGainQ30 = silk_INVERSE32_varQ(plc.prevGainQ16[1], 46);
    invGainQ30 = silk_min(invGainQ30, silk_int32_MAX >> 1);
    for (var i = idx + lpcOrder; i < ltpMemLength; i++) {
      sLtpQ14[i] = silk_SMULWB(invGainQ30, sLtp[i]);
    }
    for (var k = 0; k < nbSubfr; k++) {
      var p = sLtpBufIdx - lag + _ltpOrder ~/ 2;
      for (var i = 0; i < subfrLength; i++) {
        var ltpPredQ12 = 2;
        ltpPredQ12 = silk_SMLAWB(ltpPredQ12, sLtpQ14[p], b[0]);
        ltpPredQ12 = silk_SMLAWB(ltpPredQ12, sLtpQ14[p - 1], b[1]);
        ltpPredQ12 = silk_SMLAWB(ltpPredQ12, sLtpQ14[p - 2], b[2]);
        ltpPredQ12 = silk_SMLAWB(ltpPredQ12, sLtpQ14[p - 3], b[3]);
        ltpPredQ12 = silk_SMLAWB(ltpPredQ12, sLtpQ14[p - 4], b[4]);
        p++;
        randSeed = silk_RAND(randSeed);
        idx = (randSeed >> 25) & 127;
        sLtpQ14[sLtpBufIdx] = silk_LSHIFT(
          silk_SMLAWB(ltpPredQ12, excQ14[randOff + idx], randScaleQ14),
          2,
        );
        sLtpBufIdx++;
      }
      for (var j = 0; j < _ltpOrder; j++) {
        b[j] = silk_SMULBB(harmGainQ15, b[j]) >> 15;
      }
      randScaleQ14 = s16(silk_SMULBB(randScaleQ14, randGainQ15) >> 15);
      plc.pitchLQ8 = silk_SMLAWB(plc.pitchLQ8, plc.pitchLQ8, 655);
      plc.pitchLQ8 = silk_min(plc.pitchLQ8, (18 * fsKHz) << 8);
      lag = silk_RSHIFT_ROUND(plc.pitchLQ8, 8);
    }
    final sLpc = ltpMemLength - maxLpcOrder;
    sLtpQ14.setRange(sLpc, sLpc + maxLpcOrder, sLpcQ14Buf);
    for (var i = 0; i < frameLength; i++) {
      var lpcPredQ10 = lpcOrder >> 1;
      final base = sLpc + maxLpcOrder + i;
      for (var j = 0; j < lpcOrder; j++) {
        lpcPredQ10 = silk_SMLAWB(lpcPredQ10, sLtpQ14[base - j - 1], aQ12[j]);
      }
      sLtpQ14[base] = silk_ADD_SAT32(
        sLtpQ14[base],
        silk_LSHIFT_SAT32(lpcPredQ10, 4),
      );
      frame[off + i] = silk_SAT16(
        silk_RSHIFT_ROUND(silk_SMULWW(sLtpQ14[base], prevGainQ10[1]), 8),
      );
    }
    sLpcQ14Buf.setRange(0, maxLpcOrder, sLtpQ14, sLpc + frameLength);
    plc.randSeed = randSeed;
    plc.randScaleQ14 = randScaleQ14;
    ctrl.pitchL.fillRange(0, _maxNbSubfr, lag);
  }

  void _plcGlueFrames(Int16List frame, int off, int length) {
    final plc = _plc;
    if (lossCnt != 0) {
      final (e, s) = silk_sum_sqr_shift(frame, off, length);
      plc.concEnergy = e;
      plc.concEnergyShift = s;
      plc.lastFrameLost = 1;
    } else {
      if (plc.lastFrameLost != 0) {
        var (energy, energyShift) = silk_sum_sqr_shift(frame, off, length);
        if (energyShift > plc.concEnergyShift) {
          plc.concEnergy >>= energyShift - plc.concEnergyShift;
        } else if (energyShift < plc.concEnergyShift) {
          energy >>= plc.concEnergyShift - energyShift;
        }
        if (energy > plc.concEnergy) {
          var lz = silk_CLZ32(plc.concEnergy);
          lz = lz - 1;
          plc.concEnergy = silk_LSHIFT(plc.concEnergy, lz);
          energy >>= silk_max(24 - lz, 0);
          final fracQ24 = silk_DIV32(plc.concEnergy, silk_max(energy, 1));
          var gainQ16 = silk_LSHIFT(silk_SQRT_APPROX(fracQ24), 4);
          var slopeQ16 = silk_DIV32((1 << 16) - gainQ16, length);
          slopeQ16 = silk_LSHIFT(slopeQ16, 2);
          for (var i = 0; i < length; i++) {
            frame[off + i] = silk_SMULWB(gainQ16, frame[off + i]);
            gainQ16 += slopeQ16;
            if (gainQ16 > 1 << 16) break;
          }
        }
      }
      plc.lastFrameLost = 0;
    }
  }

  // ------------------------------------------------------------------ CNG

  void _cngReset() {
    final step = silk_DIV32(silk_int16_MAX, lpcOrder + 1);
    var acc = 0;
    for (var i = 0; i < lpcOrder; i++) {
      acc += step;
      _cng.smthNlsfQ15[i] = acc;
    }
    _cng.smthGainQ16 = 0;
    _cng.randSeed = 3176576;
  }

  void _cngApply(_DecCtrl ctrl, Int16List frame, int off, int length) {
    final cng = _cng;
    if (fsKHz != cng.fsKHz) {
      _cngReset();
      cng.fsKHz = fsKHz;
    }
    if (lossCnt == 0 && prevSignalType == typeNoVoiceActivity) {
      for (var i = 0; i < lpcOrder; i++) {
        cng.smthNlsfQ15[i] += silk_SMULWB(
          prevNlsfQ15[i] - cng.smthNlsfQ15[i],
          _cngNlsfSmthQ16,
        );
      }
      var maxGainQ16 = 0;
      var subfr = 0;
      for (var i = 0; i < nbSubfr; i++) {
        if (ctrl.gainsQ16[i] > maxGainQ16) {
          maxGainQ16 = ctrl.gainsQ16[i];
          subfr = i;
        }
      }
      cng.excBufQ14.setRange(
        subfrLength,
        nbSubfr * subfrLength,
        cng.excBufQ14,
        0,
      );
      cng.excBufQ14.setRange(0, subfrLength, excQ14, subfr * subfrLength);
      for (var i = 0; i < nbSubfr; i++) {
        cng.smthGainQ16 += silk_SMULWB(
          ctrl.gainsQ16[i] - cng.smthGainQ16,
          _cngGainSmthQ16,
        );
        cng.smthGainQ16 = s32(cng.smthGainQ16);
        if (silk_SMULWW(cng.smthGainQ16, _cngGainSmthThresholdQ16) >
            ctrl.gainsQ16[i]) {
          cng.smthGainQ16 = ctrl.gainsQ16[i];
        }
      }
    }
    if (lossCnt != 0) {
      final sig = Int32List(length + maxLpcOrder);
      var gainQ16 = silk_SMULWW(_plc.randScaleQ14, _plc.prevGainQ16[1]);
      if (gainQ16 >= (1 << 21) || cng.smthGainQ16 > (1 << 23)) {
        gainQ16 = silk_SMULTT(gainQ16, gainQ16);
        gainQ16 = silk_SUB_LSHIFT32(
          silk_SMULTT(cng.smthGainQ16, cng.smthGainQ16),
          gainQ16,
          5,
        );
        gainQ16 = silk_LSHIFT(silk_SQRT_APPROX(gainQ16), 16);
      } else {
        gainQ16 = silk_SMULWW(gainQ16, gainQ16);
        gainQ16 = silk_SUB_LSHIFT32(
          silk_SMULWW(cng.smthGainQ16, cng.smthGainQ16),
          gainQ16,
          5,
        );
        gainQ16 = silk_LSHIFT(silk_SQRT_APPROX(gainQ16), 8);
      }
      final gainQ10 = gainQ16 >> 6;
      // silk_CNG_exc
      var excMask = _cngBufMaskMax;
      while (excMask > length) {
        excMask >>= 1;
      }
      var seed = cng.randSeed;
      for (var i = 0; i < length; i++) {
        seed = silk_RAND(seed);
        sig[maxLpcOrder + i] = cng.excBufQ14[(seed >> 24) & excMask];
      }
      cng.randSeed = seed;
      final aQ12 = Int16List(maxLpcOrder);
      silkNlsf2a(aQ12, cng.smthNlsfQ15, lpcOrder);
      sig.setRange(0, maxLpcOrder, cng.synthState);
      for (var i = 0; i < length; i++) {
        var lpcPredQ10 = lpcOrder >> 1;
        final base = maxLpcOrder + i;
        for (var j = 0; j < lpcOrder; j++) {
          lpcPredQ10 = silk_SMLAWB(lpcPredQ10, sig[base - j - 1], aQ12[j]);
        }
        sig[base] = silk_ADD_SAT32(sig[base], silk_LSHIFT_SAT32(lpcPredQ10, 4));
        frame[off + i] = silk_SAT16(
          frame[off + i] +
              silk_SAT16(silk_RSHIFT_ROUND(silk_SMULWW(sig[base], gainQ10), 8)),
        );
      }
      cng.synthState.setRange(0, maxLpcOrder, sig, length);
    } else {
      cng.synthState.fillRange(0, lpcOrder, 0);
    }
  }
}

// ------------------------------------------------------------------ pulses

void _decodeSplit(
  Int16List out,
  int i1,
  int i2,
  EcDec dec,
  int p,
  List<int> shellTable,
) {
  if (p > 0) {
    out[i1] = dec.icdf(shellTable, 8, silk_shell_code_table_offsets[p]);
    out[i2] = p - out[i1];
  } else {
    out[i1] = 0;
    out[i2] = 0;
  }
}

/// C `silk_shell_decoder`: 16 pulse magnitudes into [p0] from [o].
void silkShellDecoder(Int16List p0, int o, EcDec dec, int pulses4) {
  final p3 = Int16List(2), p2 = Int16List(4), p1 = Int16List(8);
  const t0 = silk_shell_code_table0, t1 = silk_shell_code_table1;
  const t2 = silk_shell_code_table2, t3 = silk_shell_code_table3;
  _decodeSplit(p3, 0, 1, dec, pulses4, t3);
  _decodeSplit(p2, 0, 1, dec, p3[0], t2);
  _decodeSplit(p1, 0, 1, dec, p2[0], t1);
  _decodeSplit(p0, o, o + 1, dec, p1[0], t0);
  _decodeSplit(p0, o + 2, o + 3, dec, p1[1], t0);
  _decodeSplit(p1, 2, 3, dec, p2[1], t1);
  _decodeSplit(p0, o + 4, o + 5, dec, p1[2], t0);
  _decodeSplit(p0, o + 6, o + 7, dec, p1[3], t0);
  _decodeSplit(p2, 2, 3, dec, p3[1], t2);
  _decodeSplit(p1, 4, 5, dec, p2[2], t1);
  _decodeSplit(p0, o + 8, o + 9, dec, p1[4], t0);
  _decodeSplit(p0, o + 10, o + 11, dec, p1[5], t0);
  _decodeSplit(p1, 6, 7, dec, p2[3], t1);
  _decodeSplit(p0, o + 12, o + 13, dec, p1[6], t0);
  _decodeSplit(p0, o + 14, o + 15, dec, p1[7], t0);
}

/// C `silk_decode_signs`.
void silkDecodeSigns(
  EcDec dec,
  Int16List pulses,
  int length,
  int signalType,
  int quantOffsetType,
  List<int> sumPulses,
) {
  final icdf = [0, 0];
  final icdfOff = 7 * (quantOffsetType + (signalType << 1));
  length = (length + _shellFrameLength ~/ 2) >> 4;
  var q = 0;
  for (var i = 0; i < length; i++) {
    final p = sumPulses[i];
    if (p > 0) {
      icdf[0] = silk_sign_iCDF[icdfOff + silk_min(p & 0x1F, 6)];
      for (var j = 0; j < _shellFrameLength; j++) {
        if (pulses[q + j] > 0) {
          pulses[q + j] *= (dec.icdf(icdf, 8) << 1) - 1;
        }
      }
    }
    q += _shellFrameLength;
  }
}

/// C `silk_decode_pulses`.
void silkDecodePulses(
  EcDec dec,
  Int16List pulses,
  int signalType,
  int quantOffsetType,
  int frameLength,
) {
  final rateLevelIndex = dec.icdf(
    silk_rate_levels_iCDF,
    8,
    (signalType >> 1) * 9,
  );
  var iter = frameLength >> 4;
  if (iter * _shellFrameLength < frameLength) iter++;
  final sumPulses = List<int>.filled(iter, 0);
  final nLshifts = List<int>.filled(iter, 0);
  for (var i = 0; i < iter; i++) {
    sumPulses[i] = dec.icdf(silk_pulses_per_block_iCDF, 8, rateLevelIndex * 18);
    while (sumPulses[i] == 16 + 1) {
      nLshifts[i]++;
      sumPulses[i] = dec.icdf(
        silk_pulses_per_block_iCDF,
        8,
        9 * 18 + (nLshifts[i] == 10 ? 1 : 0),
      );
    }
  }
  for (var i = 0; i < iter; i++) {
    if (sumPulses[i] > 0) {
      silkShellDecoder(pulses, i * _shellFrameLength, dec, sumPulses[i]);
    } else {
      pulses.fillRange(i * _shellFrameLength, (i + 1) * _shellFrameLength, 0);
    }
  }
  for (var i = 0; i < iter; i++) {
    if (nLshifts[i] > 0) {
      final nLs = nLshifts[i];
      final p = i * _shellFrameLength;
      for (var k = 0; k < _shellFrameLength; k++) {
        var absQ = pulses[p + k];
        for (var j = 0; j < nLs; j++) {
          absQ = silk_LSHIFT(absQ, 1);
          absQ += dec.icdf(silk_lsb_iCDF, 8);
        }
        pulses[p + k] = absQ;
      }
      sumPulses[i] |= nLs << 5;
    }
  }
  silkDecodeSigns(
    dec,
    pulses,
    frameLength,
    signalType,
    quantOffsetType,
    sumPulses,
  );
}

// ------------------------------------------------------------------ stereo

/// C `stereo_dec_state`.
class _StereoDecState {
  final Int16List predPrevQ13 = Int16List(2);
  final Int16List sMid = Int16List(2);
  final Int16List sSide = Int16List(2);

  void clear() {
    predPrevQ13.fillRange(0, 2, 0);
    sMid.fillRange(0, 2, 0);
    sSide.fillRange(0, 2, 0);
  }
}

/// C `silk_stereo_decode_pred`.
void _stereoDecodePred(EcDec dec, Int32List predQ13) {
  final ix = List<int>.filled(6, 0); // ix[n][k] at n * 3 + k
  var n = dec.icdf(silk_stereo_pred_joint_iCDF, 8);
  ix[2] = n ~/ 5;
  ix[5] = n - 5 * ix[2];
  for (n = 0; n < 2; n++) {
    ix[n * 3] = dec.icdf(silk_uniform3_iCDF, 8);
    ix[n * 3 + 1] = dec.icdf(silk_uniform5_iCDF, 8);
  }
  for (n = 0; n < 2; n++) {
    ix[n * 3] += 3 * ix[n * 3 + 2];
    final lowQ13 = silk_stereo_pred_quant_Q13[ix[n * 3]];
    final stepQ13 = silk_SMULWB(
      silk_stereo_pred_quant_Q13[ix[n * 3] + 1] - lowQ13,
      6554,
    );
    predQ13[n] = silk_SMLABB(lowQ13, stepQ13, 2 * ix[n * 3 + 1] + 1);
  }
  predQ13[0] -= predQ13[1];
}

/// C `silk_stereo_MS_to_LR`. [x1]/[x2] hold frameLength + 2 samples.
void _stereoMsToLr(
  _StereoDecState state,
  Int16List x1,
  int o1,
  Int16List x2,
  int o2,
  Int32List predQ13,
  int fsKHz,
  int frameLength,
) {
  x1.setRange(o1, o1 + 2, state.sMid);
  x2.setRange(o2, o2 + 2, state.sSide);
  state.sMid.setRange(0, 2, x1, o1 + frameLength);
  state.sSide.setRange(0, 2, x2, o2 + frameLength);
  var pred0Q13 = state.predPrevQ13[0];
  var pred1Q13 = state.predPrevQ13[1];
  final denomQ16 = silk_DIV32(1 << 16, 8 * fsKHz);
  final delta0Q13 = silk_RSHIFT_ROUND(
    silk_SMULBB(predQ13[0] - state.predPrevQ13[0], denomQ16),
    16,
  );
  final delta1Q13 = silk_RSHIFT_ROUND(
    silk_SMULBB(predQ13[1] - state.predPrevQ13[1], denomQ16),
    16,
  );
  int mix(int n) {
    var sum = silk_LSHIFT(
      silk_ADD_LSHIFT32(x1[o1 + n] + x1[o1 + n + 2], x1[o1 + n + 1], 1),
      9,
    );
    sum = silk_SMLAWB(x2[o2 + n + 1] << 8, sum, pred0Q13);
    sum = silk_SMLAWB(sum, x1[o1 + n + 1] << 11, pred1Q13);
    return silk_SAT16(silk_RSHIFT_ROUND(sum, 8));
  }

  for (var n = 0; n < 8 * fsKHz; n++) {
    pred0Q13 += delta0Q13;
    pred1Q13 += delta1Q13;
    x2[o2 + n + 1] = mix(n);
  }
  pred0Q13 = predQ13[0];
  pred1Q13 = predQ13[1];
  for (var n = 8 * fsKHz; n < frameLength; n++) {
    x2[o2 + n + 1] = mix(n);
  }
  state.predPrevQ13[0] = predQ13[0];
  state.predPrevQ13[1] = predQ13[1];
  for (var n = 0; n < frameLength; n++) {
    final sum = x1[o1 + n + 1] + x2[o2 + n + 1];
    final diff = x1[o1 + n + 1] - x2[o2 + n + 1];
    x1[o1 + n + 1] = silk_SAT16(sum);
    x2[o2 + n + 1] = silk_SAT16(diff);
  }
}

// ------------------------------------------------------------------ API

/// C `silk_DecControlStruct`.
class SilkDecControl {
  int nChannelsApi = 1;
  int nChannelsInternal = 1;
  int apiSampleRate = 48000;
  int internalSampleRate = 16000;
  int payloadSizeMs = 20;
  int prevPitchLag = 0;
}

/// C `silk_decoder` (the two-channel SILK decoder used by Opus).
class SilkDecoder {
  final List<SilkChannelDecoder> channelState = [
    SilkChannelDecoder(),
    SilkChannelDecoder(),
  ];
  final _StereoDecState _stereo = _StereoDecState();
  int nChannelsApi = 0;
  int nChannelsInternal = 0;
  int prevDecodeOnlyMiddle = 0;

  /// C `silk_ResetDecoder`.
  void reset() {
    for (final c in channelState) {
      c.reset();
    }
    _stereo.clear();
    prevDecodeOnlyMiddle = 0;
  }

  /// C `silk_InitDecoder`.
  void init() {
    reset();
    nChannelsApi = 0;
    nChannelsInternal = 0;
  }

  /// C `silk_Decode`. Writes interleaved samples (nChannelsApi channels) to
  /// [samplesOut] from [outOff]; returns (error code, samples per channel).
  (int, int) decode(
    SilkDecControl ctl,
    int lostFlag,
    bool newPacketFlag,
    EcDec? dec,
    Int16List samplesOut,
    int outOff,
  ) {
    var ret = 0;
    var decodeOnlyMiddle = 0;
    final msPredQ13 = Int32List(2);
    final cs = channelState;
    if (newPacketFlag) {
      for (var n = 0; n < ctl.nChannelsInternal; n++) {
        cs[n].nFramesDecoded = 0;
      }
    }
    if (ctl.nChannelsInternal > nChannelsInternal) cs[1].reset();
    final stereoToMono =
        ctl.nChannelsInternal == 1 &&
        nChannelsInternal == 2 &&
        ctl.internalSampleRate == 1000 * cs[0].fsKHz;
    if (cs[0].nFramesDecoded == 0) {
      for (var n = 0; n < ctl.nChannelsInternal; n++) {
        switch (ctl.payloadSizeMs) {
          case 0:
          case 10:
            cs[n].nFramesPerPacket = 1;
            cs[n].nbSubfr = 2;
          case 20:
            cs[n].nFramesPerPacket = 1;
            cs[n].nbSubfr = 4;
          case 40:
            cs[n].nFramesPerPacket = 2;
            cs[n].nbSubfr = 4;
          case 60:
            cs[n].nFramesPerPacket = 3;
            cs[n].nbSubfr = 4;
          default:
            return (silkDecInvalidFrameSize, 0);
        }
        final fsKHzDec = (ctl.internalSampleRate >> 10) + 1;
        if (fsKHzDec != 8 && fsKHzDec != 12 && fsKHzDec != 16) {
          return (silkDecInvalidSamplingFrequency, 0);
        }
        ret += cs[n].setFs(fsKHzDec, ctl.apiSampleRate);
      }
    }
    if (ctl.nChannelsApi == 2 &&
        ctl.nChannelsInternal == 2 &&
        (nChannelsApi == 1 || nChannelsInternal == 1)) {
      _stereo.predPrevQ13.fillRange(0, 2, 0);
      _stereo.sSide.fillRange(0, 2, 0);
      cs[1].resampler.copyFrom(cs[0].resampler);
    }
    nChannelsApi = ctl.nChannelsApi;
    nChannelsInternal = ctl.nChannelsInternal;
    if (ctl.apiSampleRate > 48 * 1000 || ctl.apiSampleRate < 8000) {
      return (silkDecInvalidSamplingFrequency, 0);
    }
    if (lostFlag != flagPacketLost && cs[0].nFramesDecoded == 0) {
      for (var n = 0; n < ctl.nChannelsInternal; n++) {
        for (var i = 0; i < cs[n].nFramesPerPacket; i++) {
          cs[n].vadFlags[i] = dec!.bitLogp(1);
        }
        cs[n].lbrrFlag = dec!.bitLogp(1);
      }
      for (var n = 0; n < ctl.nChannelsInternal; n++) {
        cs[n].lbrrFlags.fillRange(0, _maxFramesPerPacket, 0);
        if (cs[n].lbrrFlag != 0) {
          if (cs[n].nFramesPerPacket == 1) {
            cs[n].lbrrFlags[0] = 1;
          } else {
            final sym =
                dec!.icdf(silkLbrrFlagsIcdfPtr[cs[n].nFramesPerPacket - 2], 8) +
                1;
            for (var i = 0; i < cs[n].nFramesPerPacket; i++) {
              cs[n].lbrrFlags[i] = (sym >> i) & 1;
            }
          }
        }
      }
      if (lostFlag == flagDecodeNormal) {
        // Skip the LBRR data: decode and discard it.
        for (var i = 0; i < cs[0].nFramesPerPacket; i++) {
          for (var n = 0; n < ctl.nChannelsInternal; n++) {
            if (cs[n].lbrrFlags[i] != 0) {
              final pulses = Int16List(_maxFrameLength);
              if (ctl.nChannelsInternal == 2 && n == 0) {
                _stereoDecodePred(dec!, msPredQ13);
                if (cs[1].lbrrFlags[i] == 0) {
                  decodeOnlyMiddle = dec.icdf(
                    silk_stereo_only_code_mid_iCDF,
                    8,
                  );
                }
              }
              final condCoding = i > 0 && cs[n].lbrrFlags[i - 1] != 0
                  ? codeConditionally
                  : codeIndependently;
              cs[n].decodeIndices(dec!, i, true, condCoding);
              silkDecodePulses(
                dec,
                pulses,
                cs[n].indices.signalType,
                cs[n].indices.quantOffsetType,
                cs[n].frameLength,
              );
            }
          }
        }
      }
    }
    if (ctl.nChannelsInternal == 2) {
      if (lostFlag == flagDecodeNormal ||
          (lostFlag == flagDecodeLbrr &&
              cs[0].lbrrFlags[cs[0].nFramesDecoded] == 1)) {
        _stereoDecodePred(dec!, msPredQ13);
        if ((lostFlag == flagDecodeNormal &&
                cs[1].vadFlags[cs[0].nFramesDecoded] == 0) ||
            (lostFlag == flagDecodeLbrr &&
                cs[1].lbrrFlags[cs[0].nFramesDecoded] == 0)) {
          decodeOnlyMiddle = dec.icdf(silk_stereo_only_code_mid_iCDF, 8);
        } else {
          decodeOnlyMiddle = 0;
        }
      } else {
        for (var n = 0; n < 2; n++) {
          msPredQ13[n] = _stereo.predPrevQ13[n];
        }
      }
    }
    if (ctl.nChannelsInternal == 2 &&
        decodeOnlyMiddle == 0 &&
        prevDecodeOnlyMiddle == 1) {
      final c1 = cs[1];
      c1.outBuf.fillRange(0, c1.outBuf.length, 0);
      c1.sLpcQ14Buf.fillRange(0, c1.sLpcQ14Buf.length, 0);
      c1.lagPrev = 100;
      c1.lastGainIndex = 10;
      c1.prevSignalType = typeNoVoiceActivity;
      c1.firstFrameAfterReset = 1;
    }
    final stride = cs[0].frameLength + 2;
    final tmp = Int16List(ctl.nChannelsInternal * stride);
    final int hasSide;
    if (lostFlag == flagDecodeNormal) {
      hasSide = decodeOnlyMiddle == 0 ? 1 : 0;
    } else {
      hasSide =
          prevDecodeOnlyMiddle == 0 ||
              (ctl.nChannelsInternal == 2 &&
                  lostFlag == flagDecodeLbrr &&
                  cs[1].lbrrFlags[cs[1].nFramesDecoded] == 1)
          ? 1
          : 0;
    }
    var nSamplesOutDec = 0;
    for (var n = 0; n < ctl.nChannelsInternal; n++) {
      if (n == 0 || hasSide != 0) {
        final frameIndex = cs[0].nFramesDecoded - n;
        int condCoding;
        if (frameIndex <= 0) {
          condCoding = codeIndependently;
        } else if (lostFlag == flagDecodeLbrr) {
          condCoding = cs[n].lbrrFlags[frameIndex - 1] != 0
              ? codeConditionally
              : codeIndependently;
        } else if (n > 0 && prevDecodeOnlyMiddle != 0) {
          condCoding = codeIndependentlyNoLtpScaling;
        } else {
          condCoding = codeConditionally;
        }
        nSamplesOutDec = cs[n].decodeFrame(
          dec,
          tmp,
          n * stride + 2,
          lostFlag,
          condCoding,
        );
      } else {
        tmp.fillRange(n * stride + 2, n * stride + 2 + nSamplesOutDec, 0);
      }
      cs[n].nFramesDecoded++;
    }
    if (ctl.nChannelsApi == 2 && ctl.nChannelsInternal == 2) {
      _stereoMsToLr(
        _stereo,
        tmp,
        0,
        tmp,
        stride,
        msPredQ13,
        cs[0].fsKHz,
        nSamplesOutDec,
      );
    } else {
      tmp.setRange(0, 2, _stereo.sMid);
      _stereo.sMid.setRange(0, 2, tmp, nSamplesOutDec);
    }
    final nSamplesOut = silk_DIV32(
      nSamplesOutDec * ctl.apiSampleRate,
      cs[0].fsKHz * 1000,
    );
    final resampleOut = Int16List(nSamplesOut);
    for (
      var n = 0;
      n < silk_min(ctl.nChannelsApi, ctl.nChannelsInternal);
      n++
    ) {
      cs[n].resampler.resample(
        resampleOut,
        0,
        tmp,
        n * stride + 1,
        nSamplesOutDec,
      );
      if (ctl.nChannelsApi == 2) {
        for (var i = 0; i < nSamplesOut; i++) {
          samplesOut[outOff + n + 2 * i] = resampleOut[i];
        }
      } else {
        samplesOut.setRange(outOff, outOff + nSamplesOut, resampleOut);
      }
    }
    if (ctl.nChannelsApi == 2 && ctl.nChannelsInternal == 1) {
      if (stereoToMono) {
        cs[1].resampler.resample(resampleOut, 0, tmp, 1, nSamplesOutDec);
        for (var i = 0; i < nSamplesOut; i++) {
          samplesOut[outOff + 1 + 2 * i] = resampleOut[i];
        }
      } else {
        for (var i = 0; i < nSamplesOut; i++) {
          samplesOut[outOff + 1 + 2 * i] = samplesOut[outOff + 2 * i];
        }
      }
    }
    if (cs[0].prevSignalType == typeVoiced) {
      const multTab = [6, 4, 3];
      ctl.prevPitchLag = cs[0].lagPrev * multTab[(cs[0].fsKHz - 8) >> 2];
    } else {
      ctl.prevPitchLag = 0;
    }
    if (lostFlag == flagPacketLost) {
      for (var i = 0; i < nChannelsInternal; i++) {
        cs[i].lastGainIndex = 10;
      }
    } else {
      prevDecodeOnlyMiddle = decodeOnlyMiddle;
    }
    return (ret, nSamplesOut);
  }
}
