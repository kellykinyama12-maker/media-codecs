// Pure-Dart port of the libopus SILK encoder top level (v1.5.2, FIXED_POINT):
// silk/enc_API.c, init_encoder.c, control_codec.c, control_SNR.c,
// control_audio_bandwidth.c, check_control_input.c, VAD.c,
// HP_variable_cutoff.c, encode_indices.c, stereo_LR_to_MS.c,
// process_NLSFs.c and silk/fixed/{encode_frame, find_pitch_lags,
// find_pred_coefs, noise_shape_analysis, process_gains, LTP_scale_ctrl}_FIX.c.
//
// Copyright (c) 2006-2011 Skype Limited.
// BSD 3-clause licence: LICENSES/opus.txt.

import 'dart:typed_data';

import '../celt/entcode.dart';
import 'decoder.dart'
    show
        SilkIndices,
        codeConditionally,
        codeIndependently,
        codeIndependentlyNoLtpScaling,
        typeNoVoiceActivity,
        typeUnvoiced,
        typeVoiced;
import 'enc_dsp.dart';
import 'enc_quant.dart';
import 'nlsf.dart';
import 'nsq.dart';
import 'pitch_analysis.dart';
import 'resampler.dart';
import 'sigproc.dart';
import 'tables.dart';

const int _maxNbSubfr = 4;
const int _maxFrameLength = 320;
const int _maxLpcOrder = 16;
const int _maxShapeLpcOrder = 24;
const int _ltpOrder = 5;
const int _maxFramesPerPacket = 3;
const int _laShapeMs = 5;
const int _laShapeMax = _laShapeMs * 16;
const int _vadNBands = 4;
const int _nLevelsQgain = 64;
const int _minDeltaGainQuant = -4;
const int _maxDeltaGainQuant = 36;
const int _offsetGain = (2 * 128) ~/ 6 + 16 * 128;
const int _invScaleQ16 = (65536 * (((88 - 2) * 128) ~/ 6)) ~/ (64 - 1);
const int _nlsfQuantMaxAmplitude = 4;
const int _stereoInterpLenMs = 8;
const int _bitreservoirDecayTimeMs = 500;
const int _nbSpeechFramesBeforeDtx = 10;
const int _maxConsecutiveDtx = 20;
const int _transitionFrames = 5120 ~/ 20;
const int _silkPeMinComplex = 0;
const int _silkPeMidComplex = 1;
const int _silkPeMaxComplex = 2;

/// SILK encoder error codes (C `SILK_ENC_*`).
const int silkEncInputInvalidNoOfSamples = -101;
const int silkEncFsNotSupported = -102;
const int silkEncPacketSizeNotSupported = -103;
const int silkEncInvalidLossRate = -105;
const int silkEncInvalidComplexitySetting = -106;
const int silkEncInvalidInbandFecSetting = -107;
const int silkEncInvalidDtxSetting = -108;
const int silkEncInvalidCbrSetting = -109;
const int silkEncInvalidNumberOfChannelsError = -111;

/// C `silk_EncControlStruct`.
class SilkEncControl {
  int nChannelsAPI = 1;
  int nChannelsInternal = 1;
  int apiSampleRate = 0;
  int maxInternalSampleRate = 0;
  int minInternalSampleRate = 0;
  int desiredInternalSampleRate = 0;
  int payloadSizeMs = 0;
  int bitRate = 0;
  int packetLossPercentage = 0;
  int complexity = 0;
  int useInBandFEC = 0;
  int lbrrCoded = 0;
  int useDTX = 0;
  int useCBR = 0;
  int maxBits = 0;
  int toMono = 0;
  int opusCanSwitch = 0;
  int reducedDependency = 0;
  int internalSampleRate = 0;
  int allowBandwidthSwitch = 0;
  int inWBmodeWithoutVariableLP = 0;
  int stereoWidthQ14 = 0;
  int switchReady = 0;
  int signalType = 0;
  int offset = 0;
}

void _copyIndices(SilkIndices d, SilkIndices s) {
  d.gainsIndices.setAll(0, s.gainsIndices);
  d.ltpIndex.setAll(0, s.ltpIndex);
  d.nlsfIndices.setAll(0, s.nlsfIndices);
  d
    ..lagIndex = s.lagIndex
    ..contourIndex = s.contourIndex
    ..signalType = s.signalType
    ..quantOffsetType = s.quantOffsetType
    ..nlsfInterpCoefQ2 = s.nlsfInterpCoefQ2
    ..perIndex = s.perIndex
    ..ltpScaleIndex = s.ltpScaleIndex
    ..seed = s.seed;
}

/// C `silk_gains_dequant`. Returns the new previous index.
int _gainsDequant(Int32List gainQ16, Int8List ind, int prevInd,
    bool conditional, int nbSubfr) {
  for (var k = 0; k < nbSubfr; k++) {
    if (k == 0 && !conditional) {
      prevInd = silk_max(ind[k], prevInd - 16);
    } else {
      final indTmp = ind[k] + _minDeltaGainQuant;
      final thr = 2 * _maxDeltaGainQuant - _nLevelsQgain + prevInd;
      if (indTmp > thr) {
        prevInd += (indTmp << 1) - thr;
      } else {
        prevInd += indTmp;
      }
    }
    prevInd = silk_LIMIT(prevInd, 0, _nLevelsQgain - 1);
    gainQ16[k] = silk_log2lin(
        silk_min(silk_SMULWB(_invScaleQ16, prevInd) + _offsetGain, 3967));
  }
  return prevInd;
}

SilkLpState _copyLp(SilkLpState s) => SilkLpState()
  ..inLpState.setAll(0, s.inLpState)
  ..transitionFrameNo = s.transitionFrameNo
  ..mode = s.mode
  ..savedFsKHz = s.savedFsKHz;

// ------------------------------------------------------------------ VAD

/// C `silk_VAD_state`.
class _VadState {
  final Int32List anaState = Int32List(2);
  final Int32List anaState1 = Int32List(2);
  final Int32List anaState2 = Int32List(2);
  final Int32List xnrgSubfr = Int32List(_vadNBands);
  final Int32List nrgRatioSmthQ8 = Int32List(_vadNBands);
  int hpState = 0;
  final Int32List nl = Int32List(_vadNBands);
  final Int32List invNl = Int32List(_vadNBands);
  final Int32List noiseLevelBias = Int32List(_vadNBands);
  int counter = 0;

  /// C `silk_VAD_Init`.
  _VadState() {
    for (var b = 0; b < _vadNBands; b++) {
      noiseLevelBias[b] = silk_max(50 ~/ (b + 1), 1);
    }
    for (var b = 0; b < _vadNBands; b++) {
      nl[b] = 100 * noiseLevelBias[b];
      invNl[b] = silk_int32_MAX ~/ nl[b];
    }
    counter = 15;
    nrgRatioSmthQ8.fillRange(0, _vadNBands, 100 * 256);
  }

  void _getNoiseLevels(Int32List pX) {
    int minCoef;
    if (counter < 1000) {
      minCoef = silk_int16_MAX ~/ ((counter >> 4) + 1);
      counter++;
    } else {
      minCoef = 0;
    }
    for (var k = 0; k < _vadNBands; k++) {
      var nlk = nl[k];
      final nrg = silk_ADD_POS_SAT32(pX[k], noiseLevelBias[k]);
      final invNrg = silk_int32_MAX ~/ nrg;
      int coef;
      if (nrg > silk_LSHIFT(nlk, 3)) {
        coef = 1024 >> 3;
      } else if (nrg < nlk) {
        coef = 1024;
      } else {
        coef = silk_SMULWB(silk_SMULWW(invNrg, nlk), 1024 << 1);
      }
      coef = silk_max(coef, minCoef);
      invNl[k] = silk_SMLAWB(invNl[k], invNrg - invNl[k], coef);
      nlk = silk_int32_MAX ~/ invNl[k];
      nl[k] = silk_min(nlk, 0x00FFFFFF);
    }
  }
}

const List<int> _tiltWeights = [30000, 6000, -12000, -12000];

// ------------------------------------------------------------ control SNR

const List<int> _targetRateNb21 = [
  0, 15, 39, 52, 61, 68, 74, 79, 84, 88, 92, 95, 99, 102, 105, 108, 111, //
  114, 117, 119, 122, 124, 126, 129, 131, 133, 135, 137, 139, 142, 143, 145,
  147, 149, 151, 153, 155, 157, 158, 160, 162, 163, 165, 167, 168, 170, 171,
  173, 174, 176, 177, 179, 180, 182, 183, 185, 186, 187, 189, 190, 192, 193,
  194, 196, 197, 199, 200, 201, 203, 204, 205, 207, 208, 209, 211, 212, 213,
  215, 216, 217, 219, 220, 221, 223, 224, 225, 227, 228, 230, 231, 232, 234,
  235, 236, 238, 239, 241, 242, 243, 245, 246, 248, 249, 250, 252, 253, 255,
];
const List<int> _targetRateMb21 = [
  0, 0, 28, 43, 52, 59, 65, 70, 74, 78, 81, 85, 87, 90, 93, 95, 98, 100, //
  102, 105, 107, 109, 111, 113, 115, 116, 118, 120, 122, 123, 125, 127, 128,
  130, 131, 133, 134, 136, 137, 138, 140, 141, 143, 144, 145, 147, 148, 149,
  151, 152, 153, 154, 156, 157, 158, 159, 160, 162, 163, 164, 165, 166, 167,
  168, 169, 171, 172, 173, 174, 175, 176, 177, 178, 179, 180, 181, 182, 183,
  184, 185, 186, 187, 188, 188, 189, 190, 191, 192, 193, 194, 195, 196, 197,
  198, 199, 200, 201, 202, 203, 203, 204, 205, 206, 207, 208, 209, 210, 211,
  212, 213, 214, 214, 215, 216, 217, 218, 219, 220, 221, 222, 223, 224, 224,
  225, 226, 227, 228, 229, 230, 231, 232, 233, 234, 235, 236, 236, 237, 238,
  239, 240, 241, 242, 243, 244, 245, 246, 247, 248, 249, 250, 251, 252, 253,
  254, 255,
];
const List<int> _targetRateWb21 = [
  0, 0, 0, 8, 29, 41, 49, 56, 62, 66, 70, 74, 77, 80, 83, 86, 88, 91, 93, //
  95, 97, 99, 101, 103, 105, 107, 108, 110, 112, 113, 115, 116, 118, 119,
  121, 122, 123, 125, 126, 127, 129, 130, 131, 132, 134, 135, 136, 137, 138,
  140, 141, 142, 143, 144, 145, 146, 147, 148, 149, 150, 151, 152, 153, 154,
  156, 157, 158, 159, 159, 160, 161, 162, 163, 164, 165, 166, 167, 168, 169,
  170, 171, 171, 172, 173, 174, 175, 176, 177, 177, 178, 179, 180, 181, 181,
  182, 183, 184, 185, 185, 186, 187, 188, 189, 189, 190, 191, 192, 192, 193,
  194, 195, 195, 196, 197, 198, 198, 199, 200, 200, 201, 202, 203, 203, 204,
  205, 206, 206, 207, 208, 209, 209, 210, 211, 211, 212, 213, 214, 214, 215,
  216, 216, 217, 218, 219, 219, 220, 221, 221, 222, 223, 224, 224, 225, 226,
  226, 227, 228, 229, 229, 230, 231, 232, 232, 233, 234, 234, 235, 236, 237,
  237, 238, 239, 240, 240, 241, 242, 243, 243, 244, 245, 246, 246, 247, 248,
  249, 249, 250, 251, 252, 253, 255,
];

// ------------------------------------------------------------- stereo

/// C `stereo_enc_state`.
class _StereoEncState {
  final Int16List predPrevQ13 = Int16List(2);
  final Int16List sMid = Int16List(2);
  final Int16List sSide = Int16List(2);
  final Int32List midSideAmpQ0 = Int32List(4);
  int smthWidthQ14 = 0;
  int widthPrevQ14 = 0;
  int silentSideLen = 0;

  /// predIx[frame][2][3], flattened.
  final Int8List predIx = Int8List(_maxFramesPerPacket * 6);
  final Int8List midOnlyFlags = Int8List(_maxFramesPerPacket);

  /// C `silk_stereo_LR_to_MS`. [x1]/[x2] start 2 samples before the frame
  /// (offsets [o1]/[o2] point at C `x1`/`x2`). Returns the mid-only flag.
  int lrToMs(Int16List x1, int o1, Int16List x2, int o2, int frameIx,
      Int32List midSideRatesBps, int totalRateBps, int prevSpeechActQ8,
      int toMono, int fsKHz, int frameLength) {
    final mid = o1 - 2;
    final side = Int16List(frameLength + 2);
    for (var n = 0; n < frameLength + 2; n++) {
      final sum = x1[mid + n] + x2[o2 - 2 + n];
      final diff = x1[mid + n] - x2[o2 - 2 + n];
      x1[mid + n] = silk_RSHIFT_ROUND(sum, 1);
      side[n] = silk_SAT16(silk_RSHIFT_ROUND(diff, 1));
    }
    x1.setRange(mid, mid + 2, sMid);
    side.setRange(0, 2, sSide);
    sMid.setRange(0, 2, x1, mid + frameLength);
    sSide.setRange(0, 2, side, frameLength);
    final lpMid = Int16List(frameLength);
    final hpMid = Int16List(frameLength);
    for (var n = 0; n < frameLength; n++) {
      final sum = silk_RSHIFT_ROUND(
          silk_ADD_LSHIFT32(x1[mid + n] + x1[mid + n + 2], x1[mid + n + 1], 1),
          2);
      lpMid[n] = sum;
      hpMid[n] = x1[mid + n + 1] - sum;
    }
    final lpSide = Int16List(frameLength);
    final hpSide = Int16List(frameLength);
    for (var n = 0; n < frameLength; n++) {
      final sum = silk_RSHIFT_ROUND(
          silk_ADD_LSHIFT32(side[n] + side[n + 2], side[n + 1], 1), 2);
      lpSide[n] = sum;
      hpSide[n] = side[n + 1] - sum;
    }
    final is10msFrame = frameLength == 10 * fsKHz;
    var smoothCoefQ16 = is10msFrame ? 328 : 655;
    smoothCoefQ16 = silk_SMULWB(
        silk_SMULBB(prevSpeechActQ8, prevSpeechActQ8), smoothCoefQ16);
    final predQ13 = Int32List(2);
    final (p0, lpRatioQ14) = silkStereoFindPredictor(
        lpMid, 0, lpSide, 0, midSideAmpQ0, frameLength, smoothCoefQ16);
    final (p1, hpRatioQ14) = silkStereoFindPredictor(hpMid, 0, hpSide, 0,
        Int32List.sublistView(midSideAmpQ0, 2), frameLength, smoothCoefQ16);
    predQ13[0] = p0;
    predQ13[1] = p1;
    var fracQ16 = silk_SMLABB(hpRatioQ14, lpRatioQ14, 3);
    fracQ16 = silk_min(fracQ16, 65536);
    totalRateBps -= is10msFrame ? 1200 : 600;
    if (totalRateBps < 1) totalRateBps = 1;
    final minMidRateBps = silk_SMLABB(2000, fsKHz, 600);
    final frac3Q16 = 3 * fracQ16;
    int widthQ14;
    midSideRatesBps[0] =
        silk_DIV32_varQ(totalRateBps, 851968 + frac3Q16, 16 + 3);
    if (midSideRatesBps[0] < minMidRateBps) {
      midSideRatesBps[0] = minMidRateBps;
      midSideRatesBps[1] = totalRateBps - midSideRatesBps[0];
      widthQ14 = silk_DIV32_varQ(
          silk_LSHIFT(midSideRatesBps[1], 1) - minMidRateBps,
          silk_SMULWB(65536 + frac3Q16, minMidRateBps),
          14 + 2);
      widthQ14 = silk_LIMIT(widthQ14, 0, 16384);
    } else {
      midSideRatesBps[1] = totalRateBps - midSideRatesBps[0];
      widthQ14 = 16384;
    }
    smthWidthQ14 =
        s16(silk_SMLAWB(smthWidthQ14, widthQ14 - smthWidthQ14, smoothCoefQ16));
    var midOnlyFlag = 0;
    final ix = Int8List.sublistView(predIx, frameIx * 6, frameIx * 6 + 6);
    if (toMono != 0) {
      widthQ14 = 0;
      predQ13[0] = 0;
      predQ13[1] = 0;
      silkStereoQuantPred(predQ13, ix);
    } else if (widthPrevQ14 == 0 &&
        (8 * totalRateBps < 13 * minMidRateBps ||
            silk_SMULWB(fracQ16, smthWidthQ14) < 819)) {
      predQ13[0] = silk_SMULBB(smthWidthQ14, predQ13[0]) >> 14;
      predQ13[1] = silk_SMULBB(smthWidthQ14, predQ13[1]) >> 14;
      silkStereoQuantPred(predQ13, ix);
      widthQ14 = 0;
      predQ13[0] = 0;
      predQ13[1] = 0;
      midSideRatesBps[0] = totalRateBps;
      midSideRatesBps[1] = 0;
      midOnlyFlag = 1;
    } else if (widthPrevQ14 != 0 &&
        (8 * totalRateBps < 11 * minMidRateBps ||
            silk_SMULWB(fracQ16, smthWidthQ14) < 328)) {
      predQ13[0] = silk_SMULBB(smthWidthQ14, predQ13[0]) >> 14;
      predQ13[1] = silk_SMULBB(smthWidthQ14, predQ13[1]) >> 14;
      silkStereoQuantPred(predQ13, ix);
      widthQ14 = 0;
      predQ13[0] = 0;
      predQ13[1] = 0;
    } else if (smthWidthQ14 > 15565) {
      silkStereoQuantPred(predQ13, ix);
      widthQ14 = 16384;
    } else {
      predQ13[0] = silk_SMULBB(smthWidthQ14, predQ13[0]) >> 14;
      predQ13[1] = silk_SMULBB(smthWidthQ14, predQ13[1]) >> 14;
      silkStereoQuantPred(predQ13, ix);
      widthQ14 = smthWidthQ14;
    }
    if (midOnlyFlag == 1) {
      silentSideLen += frameLength - _stereoInterpLenMs * fsKHz;
      if (silentSideLen < _laShapeMs * fsKHz) {
        midOnlyFlag = 0;
      } else {
        silentSideLen = 10000;
      }
    } else {
      silentSideLen = 0;
    }
    silentSideLen = s16(silentSideLen);
    if (midOnlyFlag == 0 && midSideRatesBps[1] < 1) {
      midSideRatesBps[1] = 1;
      midSideRatesBps[0] = silk_max(1, totalRateBps - midSideRatesBps[1]);
    }
    var pred0Q13 = -predPrevQ13[0];
    var pred1Q13 = -predPrevQ13[1];
    var wQ24 = silk_LSHIFT(widthPrevQ14, 10);
    final denomQ16 = (1 << 16) ~/ (_stereoInterpLenMs * fsKHz);
    final delta0Q13 = -silk_RSHIFT_ROUND(
        silk_SMULBB(predQ13[0] - predPrevQ13[0], denomQ16), 16);
    final delta1Q13 = -silk_RSHIFT_ROUND(
        silk_SMULBB(predQ13[1] - predPrevQ13[1], denomQ16), 16);
    final deltawQ24 =
        silk_LSHIFT(silk_SMULWB(widthQ14 - widthPrevQ14, denomQ16), 10);
    for (var n = 0; n < _stereoInterpLenMs * fsKHz; n++) {
      pred0Q13 += delta0Q13;
      pred1Q13 += delta1Q13;
      wQ24 += deltawQ24;
      var sum = silk_LSHIFT(
          silk_ADD_LSHIFT32(x1[mid + n] + x1[mid + n + 2], x1[mid + n + 1], 1),
          9);
      sum = silk_SMLAWB(silk_SMULWB(wQ24, side[n + 1]), sum, pred0Q13);
      sum = silk_SMLAWB(sum, silk_LSHIFT(x1[mid + n + 1], 11), pred1Q13);
      x2[o2 + n - 1] = silk_SAT16(silk_RSHIFT_ROUND(sum, 8));
    }
    pred0Q13 = -predQ13[0];
    pred1Q13 = -predQ13[1];
    wQ24 = silk_LSHIFT(widthQ14, 10);
    for (var n = _stereoInterpLenMs * fsKHz; n < frameLength; n++) {
      var sum = silk_LSHIFT(
          silk_ADD_LSHIFT32(x1[mid + n] + x1[mid + n + 2], x1[mid + n + 1], 1),
          9);
      sum = silk_SMLAWB(silk_SMULWB(wQ24, side[n + 1]), sum, pred0Q13);
      sum = silk_SMLAWB(sum, silk_LSHIFT(x1[mid + n + 1], 11), pred1Q13);
      x2[o2 + n - 1] = silk_SAT16(silk_RSHIFT_ROUND(sum, 8));
    }
    predPrevQ13[0] = predQ13[0];
    predPrevQ13[1] = predQ13[1];
    widthPrevQ14 = s16(widthQ14);
    midOnlyFlags[frameIx] = midOnlyFlag;
    return midOnlyFlag;
  }
}

// ------------------------------------------------------- encoder control

/// C `silk_encoder_control_FIX`.
class _EncCtrl {
  final Int32List gainsQ16 = Int32List(_maxNbSubfr);
  final Int16List predCoefQ12 = Int16List(2 * _maxLpcOrder);
  final Int16List ltpCoefQ14 = Int16List(_ltpOrder * _maxNbSubfr);
  int ltpScaleQ14 = 0;
  final Int32List pitchL = Int32List(_maxNbSubfr);
  final Int16List arQ13 = Int16List(_maxNbSubfr * _maxShapeLpcOrder);
  final Int32List lfShpQ14 = Int32List(_maxNbSubfr);
  final Int32List tiltQ14 = Int32List(_maxNbSubfr);
  final Int32List harmShapeGainQ14 = Int32List(_maxNbSubfr);
  int lambdaQ10 = 0;
  int inputQualityQ14 = 0;
  int codingQualityQ14 = 0;
  int predGainQ16 = 0;
  int ltpPredCodGainQ7 = 0;
  final Int32List resNrg = Int32List(_maxNbSubfr);
  final Int32List resNrgQ = Int32List(_maxNbSubfr);
  final Int32List gainsUnqQ16 = Int32List(_maxNbSubfr);
  int lastGainIndexPrev = 0;
}

/// One SILK channel encoder: C `silk_encoder_state_FIX` (with `sCmn`
/// flattened in). A new instance is C `silk_init_encoder`.
class SilkChannelEncoder {
  SilkChannelEncoder() {
    variableHpSmth1Q15 =
        silk_LSHIFT(silk_lin2log(3932160) - (16 << 7), 8);
    variableHpSmth2Q15 = variableHpSmth1Q15;
  }

  final Int32List inHpState = Int32List(2);
  int variableHpSmth1Q15 = 0;
  int variableHpSmth2Q15 = 0;
  SilkLpState sLP = SilkLpState();
  final _VadState _vad = _VadState();
  final SilkNsqState sNSQ = SilkNsqState();
  final Int16List prevNLSFqQ15 = Int16List(_maxLpcOrder);
  int speechActivityQ8 = 0;
  int allowBandwidthSwitch = 0;
  int lbrrPrevLastGainIndex = 0;
  int prevSignalType = 0;
  int prevLag = 0;
  int pitchLpcWinLength = 0;
  int maxPitchLag = 0;
  int apiFsHz = 0;
  int prevApiFsHz = 0;
  int maxInternalFsHz = 0;
  int minInternalFsHz = 0;
  int desiredInternalFsHz = 0;
  int fsKHz = 0;
  int nbSubfr = 0;
  int frameLength = 0;
  int subfrLength = 0;
  int ltpMemLength = 0;
  int laPitch = 0;
  int laShape = 0;
  int shapeWinLength = 0;
  int targetRateBps = 0;
  int packetSizeMs = 0;
  int packetLossPerc = 0;
  int frameCounter = 0;
  int complexity = 0;
  int nStatesDelayedDecision = 0;
  int useInterpolatedNLSFs = 0;
  int shapingLPCOrder = 0;
  int predictLPCOrder = 0;
  int pitchEstimationComplexity = 0;
  int pitchEstimationLPCOrder = 0;
  int pitchEstimationThresholdQ16 = 0;
  int sumLogGainQ7 = 0;
  int nlsfMsvqSurvivors = 0;
  int firstFrameAfterReset = 1;
  int controlledSinceLastPayload = 0;
  int warpingQ16 = 0;
  int useCBR = 0;
  int prefillFlag = 0;
  List<int> pitchLagLowBitsIcdf = const [];
  List<int> pitchContourIcdf = const [];
  NlsfCodebook? nlsfCb;
  final Int32List inputQualityBandsQ15 = Int32List(_vadNBands);
  int inputTiltQ15 = 0;
  int snrDbQ7 = 0;
  final Int8List vadFlags = Int8List(_maxFramesPerPacket);
  int lbrrFlag = 0;
  final Int32List lbrrFlags = Int32List(_maxFramesPerPacket);
  final SilkIndices indices = SilkIndices();
  final Int8List pulses = Int8List(_maxFrameLength);
  final Int16List inputBuf = Int16List(_maxFrameLength + 2);
  int inputBufIx = 0;
  int nFramesPerPacket = 0;
  int nFramesEncoded = 0;
  int nChannelsAPI = 0;
  int nChannelsInternal = 0;
  int channelNb = 0;
  int ecPrevSignalType = 0;
  int ecPrevLagIndex = 0;
  final SilkResampler resampler = SilkResampler();
  int useDTX = 0;
  int inDTX = 0;
  int noSpeechCounter = 0;
  int useInBandFEC = 0;
  int lbrrEnabled = 0;
  int lbrrGainIncreases = 0;
  final List<SilkIndices> indicesLbrr =
      List.generate(_maxFramesPerPacket, (_) => SilkIndices());
  final List<Int8List> pulsesLbrr =
      List.generate(_maxFramesPerPacket, (_) => Int8List(_maxFrameLength));

  // silk_shape_state_FIX
  int lastGainIndex = 0;
  int harmShapeGainSmthQ16 = 0;
  int tiltSmthQ16 = 0;

  final Int16List xBuf = Int16List(2 * _maxFrameLength + _laShapeMax);
  int ltpCorrQ15 = 0;
  int resNrgSmth = 0;

  void _resetShape() {
    lastGainIndex = 0;
    harmShapeGainSmthQ16 = 0;
    tiltSmthQ16 = 0;
  }

  SilkNsqParams get _nsqParams => SilkNsqParams(
        fsKHz: fsKHz,
        nbSubfr: nbSubfr,
        frameLength: frameLength,
        subfrLength: subfrLength,
        ltpMemLength: ltpMemLength,
        predictLPCOrder: predictLPCOrder,
        shapingLPCOrder: shapingLPCOrder,
        warpingQ16: warpingQ16,
        nStatesDelayedDecision: nStatesDelayedDecision,
      );

  // ------------------------------------------------------------ control

  /// C `silk_control_encoder`.
  int control(SilkEncControl encControl, int allowBwSwitch, int channelNb,
      int forceFsKHz) {
    var ret = 0;
    useDTX = encControl.useDTX;
    useCBR = encControl.useCBR;
    apiFsHz = encControl.apiSampleRate;
    maxInternalFsHz = encControl.maxInternalSampleRate;
    minInternalFsHz = encControl.minInternalSampleRate;
    desiredInternalFsHz = encControl.desiredInternalSampleRate;
    useInBandFEC = encControl.useInBandFEC;
    nChannelsAPI = encControl.nChannelsAPI;
    nChannelsInternal = encControl.nChannelsInternal;
    allowBandwidthSwitch = allowBwSwitch;
    this.channelNb = channelNb;
    if (controlledSinceLastPayload != 0 && prefillFlag == 0) {
      if (apiFsHz != prevApiFsHz && fsKHz > 0) {
        ret += _setupResamplers(fsKHz);
      }
      return ret;
    }
    var fs = _controlAudioBandwidth(encControl);
    if (forceFsKHz != 0) fs = forceFsKHz;
    ret += _setupResamplers(fs);
    ret += _setupFs(fs, encControl.payloadSizeMs);
    _setupComplexity(encControl.complexity);
    packetLossPerc = encControl.packetLossPercentage;
    // silk_setup_LBRR
    final lbrrInPreviousPacket = lbrrEnabled;
    lbrrEnabled = encControl.lbrrCoded;
    if (lbrrEnabled != 0) {
      if (lbrrInPreviousPacket == 0) {
        lbrrGainIncreases = 7;
      } else {
        lbrrGainIncreases =
            silk_max(7 - silk_SMULWB(packetLossPerc, 13107), 3);
      }
    }
    controlledSinceLastPayload = 1;
    return ret;
  }

  int _setupResamplers(int fs) {
    var ret = 0;
    if (fsKHz != fs || prevApiFsHz != apiFsHz) {
      if (fsKHz == 0) {
        ret += resampler.init(apiFsHz, fs * 1000, true);
      } else {
        final bufLengthMs = silk_LSHIFT(nbSubfr * 5, 1) + _laShapeMs;
        final oldBufSamples = bufLengthMs * fsKHz;
        final temp = SilkResampler();
        ret += temp.init(fsKHz * 1000, apiFsHz, false);
        final apiBufSamples = bufLengthMs * (apiFsHz ~/ 1000);
        final xBufApi = Int16List(apiBufSamples);
        temp.resample(xBufApi, 0, xBuf, 0, oldBufSamples);
        ret += resampler.init(apiFsHz, fs * 1000, true);
        resampler.resample(xBuf, 0, xBufApi, 0, apiBufSamples);
      }
    }
    prevApiFsHz = apiFsHz;
    return ret;
  }

  int _setupFs(int fs, int packetSizeMs) {
    var ret = 0;
    if (packetSizeMs != this.packetSizeMs) {
      if (packetSizeMs != 10 &&
          packetSizeMs != 20 &&
          packetSizeMs != 40 &&
          packetSizeMs != 60) {
        ret = silkEncPacketSizeNotSupported;
      }
      if (packetSizeMs <= 10) {
        nFramesPerPacket = 1;
        nbSubfr = packetSizeMs == 10 ? 2 : 1;
        frameLength = packetSizeMs * fs;
        pitchLpcWinLength = 14 * fs;
        pitchContourIcdf = fsKHz == 8
            ? silk_pitch_contour_10_ms_NB_iCDF
            : silk_pitch_contour_10_ms_iCDF;
      } else {
        nFramesPerPacket = packetSizeMs ~/ 20;
        nbSubfr = _maxNbSubfr;
        frameLength = 20 * fs;
        pitchLpcWinLength = 24 * fs;
        pitchContourIcdf =
            fsKHz == 8 ? silk_pitch_contour_NB_iCDF : silk_pitch_contour_iCDF;
      }
      this.packetSizeMs = packetSizeMs;
      targetRateBps = 0;
    }
    if (fsKHz != fs) {
      _resetShape();
      sNSQ.reset();
      prevNLSFqQ15.fillRange(0, _maxLpcOrder, 0);
      sLP.inLpState.fillRange(0, 2, 0);
      inputBufIx = 0;
      nFramesEncoded = 0;
      targetRateBps = 0;
      prevLag = 100;
      firstFrameAfterReset = 1;
      lastGainIndex = 10;
      sNSQ.lagPrev = 100;
      sNSQ.prevGainQ16 = 65536;
      prevSignalType = typeNoVoiceActivity;
      fsKHz = fs;
      if (fsKHz == 8) {
        pitchContourIcdf = nbSubfr == _maxNbSubfr
            ? silk_pitch_contour_NB_iCDF
            : silk_pitch_contour_10_ms_NB_iCDF;
      } else {
        pitchContourIcdf = nbSubfr == _maxNbSubfr
            ? silk_pitch_contour_iCDF
            : silk_pitch_contour_10_ms_iCDF;
      }
      if (fsKHz == 8 || fsKHz == 12) {
        predictLPCOrder = 10;
        nlsfCb = silkNlsfCbNbMb;
      } else {
        predictLPCOrder = _maxLpcOrder;
        nlsfCb = silkNlsfCbWb;
      }
      subfrLength = 5 * fs;
      frameLength = subfrLength * nbSubfr;
      ltpMemLength = 20 * fs;
      laPitch = 2 * fs;
      maxPitchLag = 18 * fs;
      pitchLpcWinLength = nbSubfr == _maxNbSubfr ? 24 * fs : 14 * fs;
      if (fsKHz == 16) {
        pitchLagLowBitsIcdf = silk_uniform8_iCDF;
      } else if (fsKHz == 12) {
        pitchLagLowBitsIcdf = silk_uniform6_iCDF;
      } else {
        pitchLagLowBitsIcdf = silk_uniform4_iCDF;
      }
    }
    return ret;
  }

  void _setupComplexity(int c) {
    if (c < 1) {
      _cplx(_silkPeMinComplex, 52429, 6, 12, 3, 1, 0, 2, false);
    } else if (c < 2) {
      _cplx(_silkPeMidComplex, 49807, 8, 14, 5, 1, 0, 3, false);
    } else if (c < 3) {
      _cplx(_silkPeMinComplex, 52429, 6, 12, 3, 2, 0, 2, false);
    } else if (c < 4) {
      _cplx(_silkPeMidComplex, 49807, 8, 14, 5, 2, 0, 4, false);
    } else if (c < 6) {
      _cplx(_silkPeMidComplex, 48497, 10, 16, 5, 2, 1, 6, true);
    } else if (c < 8) {
      _cplx(_silkPeMidComplex, 47186, 12, 20, 5, 3, 1, 8, true);
    } else {
      _cplx(_silkPeMaxComplex, 45875, 16, 24, 5, 4, 1, 16, true);
    }
    pitchEstimationLPCOrder = silk_min(pitchEstimationLPCOrder, predictLPCOrder);
    shapeWinLength = 5 * fsKHz + 2 * laShape;
    complexity = c;
  }

  void _cplx(int peComplexity, int peThresQ16, int peOrder, int shapeOrder,
      int laShapeMul, int nStates, int interp, int survivors, bool warp) {
    pitchEstimationComplexity = peComplexity;
    pitchEstimationThresholdQ16 = peThresQ16;
    pitchEstimationLPCOrder = peOrder;
    shapingLPCOrder = shapeOrder;
    laShape = laShapeMul * fsKHz;
    nStatesDelayedDecision = nStates;
    useInterpolatedNLSFs = interp;
    nlsfMsvqSurvivors = survivors;
    warpingQ16 = warp ? fsKHz * 983 : 0;
  }

  /// C `silk_control_audio_bandwidth`.
  int _controlAudioBandwidth(SilkEncControl encControl) {
    var origKHz = fsKHz;
    if (origKHz == 0) origKHz = sLP.savedFsKHz;
    var fs = origKHz;
    var fsHz = fs * 1000;
    if (fsHz == 0) {
      fsHz = silk_min(desiredInternalFsHz, apiFsHz);
      fs = fsHz ~/ 1000;
    } else if (fsHz > apiFsHz ||
        fsHz > maxInternalFsHz ||
        fsHz < minInternalFsHz) {
      fsHz = apiFsHz;
      fsHz = silk_min(fsHz, maxInternalFsHz);
      fsHz = silk_max(fsHz, minInternalFsHz);
      fs = fsHz ~/ 1000;
    } else {
      if (sLP.transitionFrameNo >= _transitionFrames) sLP.mode = 0;
      if (allowBandwidthSwitch != 0 || encControl.opusCanSwitch != 0) {
        if (origKHz * 1000 > desiredInternalFsHz) {
          if (sLP.mode == 0) {
            sLP.transitionFrameNo = _transitionFrames;
            sLP.inLpState.fillRange(0, 2, 0);
          }
          if (encControl.opusCanSwitch != 0) {
            sLP.mode = 0;
            fs = origKHz == 16 ? 12 : 8;
          } else {
            if (sLP.transitionFrameNo <= 0) {
              encControl.switchReady = 1;
              encControl.maxBits -= encControl.maxBits *
                  5 ~/
                  (encControl.payloadSizeMs + 5);
            } else {
              sLP.mode = -2;
            }
          }
        } else if (origKHz * 1000 < desiredInternalFsHz) {
          if (encControl.opusCanSwitch != 0) {
            fs = origKHz == 8 ? 12 : 16;
            sLP.transitionFrameNo = 0;
            sLP.inLpState.fillRange(0, 2, 0);
            sLP.mode = 1;
          } else {
            if (sLP.mode == 0) {
              encControl.switchReady = 1;
              encControl.maxBits -= encControl.maxBits *
                  5 ~/
                  (encControl.payloadSizeMs + 5);
            } else {
              sLP.mode = 1;
            }
          }
        } else {
          if (sLP.mode < 0) sLP.mode = 1;
        }
      }
    }
    return fs;
  }

  /// C `silk_control_SNR`.
  void controlSnr(int targetRate) {
    targetRateBps = targetRate;
    if (nbSubfr == 2) targetRate -= 2000 + fsKHz ~/ 16;
    final List<int> table;
    if (fsKHz == 8) {
      table = _targetRateNb21;
    } else if (fsKHz == 12) {
      table = _targetRateMb21;
    } else {
      table = _targetRateWb21;
    }
    var id = (targetRate + 200) ~/ 400;
    id = silk_min(id - 10, table.length - 1);
    snrDbQ7 = id <= 0 ? 0 : table[id] * 21;
  }

  // ---------------------------------------------------------------- VAD

  /// C `silk_VAD_GetSA_Q8_c` on `inputBuf + 1`.
  void _vadGetSaQ8() {
    final v = _vad;
    final dfl1 = frameLength >> 1;
    final dfl2 = frameLength >> 2;
    var dfl = frameLength >> 3;
    final xOffset = [0, dfl + dfl2, 0, 0];
    xOffset[2] = xOffset[1] + dfl;
    xOffset[3] = xOffset[2] + dfl2;
    final x = Int16List(xOffset[3] + dfl1);
    silkAnaFiltBank1(inputBuf, 1, v.anaState, x, 0, x, xOffset[3], frameLength);
    silkAnaFiltBank1(x, 0, v.anaState1, x, 0, x, xOffset[2], dfl1);
    silkAnaFiltBank1(x, 0, v.anaState2, x, 0, x, xOffset[1], dfl2);
    x[dfl - 1] = x[dfl - 1] >> 1;
    final hpStateTmp = x[dfl - 1];
    for (var i = dfl - 1; i > 0; i--) {
      x[i - 1] = x[i - 1] >> 1;
      x[i] -= x[i - 1];
    }
    x[0] -= v.hpState;
    v.hpState = hpStateTmp;
    final xnrg = Int32List(_vadNBands);
    for (var b = 0; b < _vadNBands; b++) {
      dfl = frameLength >> silk_min(_vadNBands - b, _vadNBands - 1);
      final decSubframeLength = dfl >> 2;
      var decSubframeOffset = 0;
      xnrg[b] = v.xnrgSubfr[b];
      var sumSquared = 0;
      for (var s = 0; s < 4; s++) {
        sumSquared = 0;
        for (var i = 0; i < decSubframeLength; i++) {
          final xTmp = x[xOffset[b] + i + decSubframeOffset] >> 3;
          sumSquared = silk_SMLABB(sumSquared, xTmp, xTmp);
        }
        if (s < 3) {
          xnrg[b] = silk_ADD_POS_SAT32(xnrg[b], sumSquared);
        } else {
          xnrg[b] = silk_ADD_POS_SAT32(xnrg[b], sumSquared >> 1);
        }
        decSubframeOffset += decSubframeLength;
      }
      v.xnrgSubfr[b] = sumSquared;
    }
    v._getNoiseLevels(xnrg);
    var sumSquared = 0;
    var inputTilt = 0;
    final nrgToNoiseRatioQ8 = Int32List(_vadNBands);
    for (var b = 0; b < _vadNBands; b++) {
      final speechNrg = xnrg[b] - v.nl[b];
      if (speechNrg > 0) {
        if ((xnrg[b] & 0xFF800000) == 0) {
          nrgToNoiseRatioQ8[b] = (xnrg[b] << 8) ~/ (v.nl[b] + 1);
        } else {
          nrgToNoiseRatioQ8[b] = xnrg[b] ~/ ((v.nl[b] >> 8) + 1);
        }
        var snrQ7 = silk_lin2log(nrgToNoiseRatioQ8[b]) - 8 * 128;
        sumSquared = silk_SMLABB(sumSquared, snrQ7, snrQ7);
        if (speechNrg < (1 << 20)) {
          snrQ7 = silk_SMULWB(
              silk_LSHIFT(silk_SQRT_APPROX(speechNrg), 6), snrQ7);
        }
        inputTilt = silk_SMLAWB(inputTilt, _tiltWeights[b], snrQ7);
      } else {
        nrgToNoiseRatioQ8[b] = 256;
      }
    }
    sumSquared = sumSquared ~/ _vadNBands;
    final pSnrDbQ7 = s16(3 * silk_SQRT_APPROX(sumSquared));
    var saQ15 = silkSigmQ15(silk_SMULWB(45000, pSnrDbQ7) - 128);
    inputTiltQ15 = silk_LSHIFT(silkSigmQ15(inputTilt) - 16384, 1);
    var speechNrg = 0;
    for (var b = 0; b < _vadNBands; b++) {
      speechNrg += (b + 1) * ((xnrg[b] - v.nl[b]) >> 4);
    }
    speechNrg = s32(speechNrg);
    if (frameLength == 20 * fsKHz) speechNrg >>= 1;
    if (speechNrg <= 0) {
      saQ15 >>= 1;
    } else if (speechNrg < 16384) {
      speechNrg = silk_LSHIFT(speechNrg, 16);
      speechNrg = silk_SQRT_APPROX(speechNrg);
      saQ15 = silk_SMULWB(32768 + speechNrg, saQ15);
    }
    speechActivityQ8 = silk_min(saQ15 >> 7, silk_uint8_MAX);
    var smoothCoefQ16 = silk_SMULWB(4096, silk_SMULWB(saQ15, saQ15));
    if (frameLength == 10 * fsKHz) smoothCoefQ16 >>= 1;
    for (var b = 0; b < _vadNBands; b++) {
      v.nrgRatioSmthQ8[b] = silk_SMLAWB(v.nrgRatioSmthQ8[b],
          nrgToNoiseRatioQ8[b] - v.nrgRatioSmthQ8[b], smoothCoefQ16);
      final snrQ7 = 3 * (silk_lin2log(v.nrgRatioSmthQ8[b]) - 8 * 128);
      inputQualityBandsQ15[b] = silkSigmQ15((snrQ7 - 16 * 128) >> 4);
    }
  }

  /// C `silk_encode_do_VAD_FIX`.
  void encodeDoVad(int activity) {
    const activityThreshold = 13;
    _vadGetSaQ8();
    if (activity == 0 && speechActivityQ8 >= activityThreshold) {
      speechActivityQ8 = activityThreshold - 1;
    }
    if (speechActivityQ8 < activityThreshold) {
      indices.signalType = typeNoVoiceActivity;
      noSpeechCounter++;
      if (noSpeechCounter <= _nbSpeechFramesBeforeDtx) {
        inDTX = 0;
      } else if (noSpeechCounter >
          _maxConsecutiveDtx + _nbSpeechFramesBeforeDtx) {
        noSpeechCounter = _nbSpeechFramesBeforeDtx;
        inDTX = 0;
      }
      vadFlags[nFramesEncoded] = 0;
    } else {
      noSpeechCounter = 0;
      inDTX = 0;
      indices.signalType = typeUnvoiced;
      vadFlags[nFramesEncoded] = 1;
    }
  }

  // ------------------------------------------------------ encode indices

  /// C `silk_encode_indices`.
  void encodeIndices(EcEnc enc, int frameIndex, bool encodeLbrr,
      int condCoding) {
    final ind = encodeLbrr ? indicesLbrr[frameIndex] : indices;
    final cb = nlsfCb!;
    final typeOffset = 2 * ind.signalType + ind.quantOffsetType;
    if (encodeLbrr || typeOffset >= 2) {
      enc.icdf(typeOffset - 2, silk_type_offset_VAD_iCDF, 8);
    } else {
      enc.icdf(typeOffset, silk_type_offset_no_VAD_iCDF, 8);
    }
    if (condCoding == codeConditionally) {
      enc.icdf(ind.gainsIndices[0], silk_delta_gain_iCDF, 8);
    } else {
      enc.icdf(ind.gainsIndices[0] >> 3, silk_gain_iCDF,
          8, ind.signalType * 8);
      enc.icdf(ind.gainsIndices[0] & 7, silk_uniform8_iCDF, 8);
    }
    for (var i = 1; i < nbSubfr; i++) {
      enc.icdf(ind.gainsIndices[i], silk_delta_gain_iCDF, 8);
    }
    enc.icdf(ind.nlsfIndices[0], cb.cb1Icdf, 8,
        (ind.signalType >> 1) * cb.nVectors);
    final ecIx = Int16List(_maxLpcOrder);
    final predQ8 = Uint8List(_maxLpcOrder);
    silkNlsfUnpack(ecIx, predQ8, cb, ind.nlsfIndices[0]);
    for (var i = 0; i < cb.order; i++) {
      final v = ind.nlsfIndices[i + 1];
      if (v >= _nlsfQuantMaxAmplitude) {
        enc.icdf(2 * _nlsfQuantMaxAmplitude, cb.ecIcdf, 8, ecIx[i]);
        enc.icdf(v - _nlsfQuantMaxAmplitude, silk_NLSF_EXT_iCDF, 8);
      } else if (v <= -_nlsfQuantMaxAmplitude) {
        enc.icdf(0, cb.ecIcdf, 8, ecIx[i]);
        enc.icdf(-v - _nlsfQuantMaxAmplitude, silk_NLSF_EXT_iCDF, 8);
      } else {
        enc.icdf(v + _nlsfQuantMaxAmplitude, cb.ecIcdf, 8, ecIx[i]);
      }
    }
    if (nbSubfr == _maxNbSubfr) {
      enc.icdf(ind.nlsfInterpCoefQ2, silk_NLSF_interpolation_factor_iCDF, 8);
    }
    if (ind.signalType == typeVoiced) {
      var encodeAbsoluteLagIndex = true;
      if (condCoding == codeConditionally && ecPrevSignalType == typeVoiced) {
        var deltaLagIndex = ind.lagIndex - ecPrevLagIndex;
        if (deltaLagIndex < -8 || deltaLagIndex > 11) {
          deltaLagIndex = 0;
        } else {
          deltaLagIndex = deltaLagIndex + 9;
          encodeAbsoluteLagIndex = false;
        }
        enc.icdf(deltaLagIndex, silk_pitch_delta_iCDF, 8);
      }
      if (encodeAbsoluteLagIndex) {
        final pitchHighBits = ind.lagIndex ~/ (fsKHz >> 1);
        final pitchLowBits = ind.lagIndex - pitchHighBits * (fsKHz >> 1);
        enc.icdf(pitchHighBits, silk_pitch_lag_iCDF, 8);
        enc.icdf(pitchLowBits, pitchLagLowBitsIcdf, 8);
      }
      ecPrevLagIndex = ind.lagIndex;
      enc.icdf(ind.contourIndex, pitchContourIcdf, 8);
      enc.icdf(ind.perIndex, silk_LTP_per_index_iCDF, 8);
      for (var k = 0; k < nbSubfr; k++) {
        enc.icdf(ind.ltpIndex[k], silkLtpGainIcdfPtrs[ind.perIndex], 8);
      }
      if (condCoding == codeIndependently) {
        enc.icdf(ind.ltpScaleIndex, silk_LTPscale_iCDF, 8);
      }
    }
    ecPrevSignalType = ind.signalType;
    enc.icdf(ind.seed, silk_uniform4_iCDF, 8);
  }

  // --------------------------------------------------- analysis stages

  /// C `silk_find_pitch_lags_FIX`. [x] is `xBuf` from offset 0.
  void _findPitchLags(_EncCtrl ctrl, Int16List res) {
    final bufLen = laPitch + frameLength + ltpMemLength;
    final wsig = Int16List(pitchLpcWinLength);
    var xOff = bufLen - pitchLpcWinLength;
    var wOff = 0;
    silkApplySineWindow(wsig, wOff, xBuf, xOff, 1, laPitch);
    wOff += laPitch;
    xOff += laPitch;
    final mid = pitchLpcWinLength - (laPitch << 1);
    wsig.setRange(wOff, wOff + mid, xBuf, xOff);
    wOff += mid;
    xOff += mid;
    silkApplySineWindow(wsig, wOff, xBuf, xOff, 2, laPitch);
    final autoCorr = Int32List(16 + 1);
    silkAutocorr(autoCorr, wsig, 0, pitchLpcWinLength,
        pitchEstimationLPCOrder + 1);
    autoCorr[0] = silk_SMLAWB(autoCorr[0], autoCorr[0], 66) + 1;
    final rcQ15 = Int16List(16);
    final resNrg = silkSchur(rcQ15, autoCorr, pitchEstimationLPCOrder);
    ctrl.predGainQ16 =
        silk_DIV32_varQ(autoCorr[0], silk_max(resNrg, 1), 16);
    final aQ24 = Int32List(16);
    silkK2a(aQ24, rcQ15, pitchEstimationLPCOrder);
    final aQ12 = Int16List(16);
    for (var i = 0; i < pitchEstimationLPCOrder; i++) {
      aQ12[i] = silk_SAT16(aQ24[i] >> 12);
    }
    silk_bwexpander(aQ12, pitchEstimationLPCOrder, 64881);
    silkLpcAnalysisFilter(res, 0, xBuf, 0, aQ12, 0, bufLen,
        pitchEstimationLPCOrder);
    if (indices.signalType != typeNoVoiceActivity &&
        firstFrameAfterReset == 0) {
      var thrhldQ13 = 4915;
      thrhldQ13 = silk_SMLABB(thrhldQ13, -32, pitchEstimationLPCOrder);
      thrhldQ13 = silk_SMLAWB(thrhldQ13, -209714, speechActivityQ8);
      thrhldQ13 = silk_SMLABB(thrhldQ13, -1228, prevSignalType >> 1);
      thrhldQ13 = silk_SMLAWB(thrhldQ13, -1637, inputTiltQ15);
      thrhldQ13 = silk_SAT16(thrhldQ13);
      final out = SilkPitchOutputs()
        ..lagIndex = indices.lagIndex
        ..contourIndex = indices.contourIndex
        ..ltpCorrQ15 = ltpCorrQ15;
      final r = silkPitchAnalysisCore(
          res,
          0,
          ctrl.pitchL,
          out,
          prevLag,
          pitchEstimationThresholdQ16,
          thrhldQ13,
          fsKHz,
          pitchEstimationComplexity,
          nbSubfr);
      indices.lagIndex = out.lagIndex;
      indices.contourIndex = out.contourIndex;
      ltpCorrQ15 = out.ltpCorrQ15;
      indices.signalType = r == 0 ? typeVoiced : typeUnvoiced;
    } else {
      ctrl.pitchL.fillRange(0, _maxNbSubfr, 0);
      indices.lagIndex = 0;
      indices.contourIndex = 0;
      ltpCorrQ15 = 0;
    }
  }

  /// C `warped_gain`.
  static int _warpedGain(Int32List coefsQ24, int lambdaQ16, int order) {
    lambdaQ16 = -lambdaQ16;
    var gainQ24 = coefsQ24[order - 1];
    for (var i = order - 2; i >= 0; i--) {
      gainQ24 = silk_SMLAWB(coefsQ24[i], gainQ24, lambdaQ16);
    }
    gainQ24 = silk_SMLAWB(1 << 24, gainQ24, -lambdaQ16);
    return silk_INVERSE32_varQ(gainQ24, 40);
  }

  /// C `limit_warped_coefs`.
  static void _limitWarpedCoefs(
      Int32List coefsQ24, int lambdaQ16, int limitQ24, int order) {
    var ind = 0;
    lambdaQ16 = -lambdaQ16;
    for (var i = order - 1; i > 0; i--) {
      coefsQ24[i - 1] = silk_SMLAWB(coefsQ24[i - 1], coefsQ24[i], lambdaQ16);
    }
    lambdaQ16 = -lambdaQ16;
    var nomQ16 = silk_SMLAWB(65536, -lambdaQ16, lambdaQ16);
    var denQ24 = silk_SMLAWB(1 << 24, coefsQ24[0], lambdaQ16);
    var gainQ16 = silk_DIV32_varQ(nomQ16, denQ24, 24);
    for (var i = 0; i < order; i++) {
      coefsQ24[i] = silk_SMULWW(gainQ16, coefsQ24[i]);
    }
    final limitQ20 = limitQ24 >> 4;
    for (var iter = 0; iter < 10; iter++) {
      var maxabsQ24 = -1;
      for (var i = 0; i < order; i++) {
        final tmp = coefsQ24[i].abs();
        if (tmp > maxabsQ24) {
          maxabsQ24 = tmp;
          ind = i;
        }
      }
      final maxabsQ20 = maxabsQ24 >> 4;
      if (maxabsQ20 <= limitQ20) return;
      for (var i = 1; i < order; i++) {
        coefsQ24[i - 1] =
            silk_SMLAWB(coefsQ24[i - 1], coefsQ24[i], lambdaQ16);
      }
      gainQ16 = silk_INVERSE32_varQ(gainQ16, 32);
      for (var i = 0; i < order; i++) {
        coefsQ24[i] = silk_SMULWW(gainQ16, coefsQ24[i]);
      }
      final chirpQ16 = 64881 -
          silk_DIV32_varQ(
              silk_SMULWB(maxabsQ20 - limitQ20, silk_SMLABB(819, 102, iter)),
              silk_MUL(maxabsQ20, ind + 1),
              22);
      silk_bwexpander_32(coefsQ24, order, chirpQ16);
      lambdaQ16 = -lambdaQ16;
      for (var i = order - 1; i > 0; i--) {
        coefsQ24[i - 1] =
            silk_SMLAWB(coefsQ24[i - 1], coefsQ24[i], lambdaQ16);
      }
      lambdaQ16 = -lambdaQ16;
      nomQ16 = silk_SMLAWB(65536, -lambdaQ16, lambdaQ16);
      denQ24 = silk_SMLAWB(1 << 24, coefsQ24[0], lambdaQ16);
      gainQ16 = silk_DIV32_varQ(nomQ16, denQ24, 24);
      for (var i = 0; i < order; i++) {
        coefsQ24[i] = silk_SMULWW(gainQ16, coefsQ24[i]);
      }
    }
  }

  /// C `silk_noise_shape_analysis_FIX`. [pitchRes] from [prOff]; the frame
  /// starts at `xBuf[xOff]`.
  void _noiseShapeAnalysis(
      _EncCtrl ctrl, Int16List pitchRes, int prOff, int xOff) {
    var xPtr = xOff - laShape;
    var snrAdjDbQ7 = snrDbQ7;
    ctrl.inputQualityQ14 =
        (inputQualityBandsQ15[0] + inputQualityBandsQ15[1]) >> 2;
    ctrl.codingQualityQ14 =
        silkSigmQ15(silk_RSHIFT_ROUND(snrAdjDbQ7 - 2560, 4)) >> 1;
    if (useCBR == 0) {
      var bQ8 = 256 - speechActivityQ8;
      bQ8 = silk_SMULWB(silk_LSHIFT(bQ8, 8), bQ8);
      snrAdjDbQ7 = silk_SMLAWB(snrAdjDbQ7, silk_SMULBB(-8, bQ8),
          silk_SMULWB(16384 + ctrl.inputQualityQ14, ctrl.codingQualityQ14));
    }
    if (indices.signalType == typeVoiced) {
      snrAdjDbQ7 = silk_SMLAWB(snrAdjDbQ7, 512, ltpCorrQ15);
    } else {
      snrAdjDbQ7 = silk_SMLAWB(snrAdjDbQ7,
          silk_SMLAWB(3072, -104858, snrDbQ7), 16384 - ctrl.inputQualityQ14);
    }
    if (indices.signalType == typeVoiced) {
      indices.quantOffsetType = 0;
    } else {
      final nSamples = fsKHz << 1;
      var energyVariationQ7 = 0;
      var logEnergyPrevQ7 = 0;
      var p = prOff;
      final nSegs = (5 * nbSubfr) ~/ 2;
      for (var k = 0; k < nSegs; k++) {
        var (nrg, scale) = silk_sum_sqr_shift(pitchRes, p, nSamples);
        nrg += nSamples >> scale;
        final logEnergyQ7 = silk_lin2log(nrg);
        if (k > 0) energyVariationQ7 += (logEnergyQ7 - logEnergyPrevQ7).abs();
        logEnergyPrevQ7 = logEnergyQ7;
        p += nSamples;
      }
      indices.quantOffsetType = energyVariationQ7 > 77 * (nSegs - 1) ? 0 : 1;
    }
    var strengthQ16 = silk_SMULWB(ctrl.predGainQ16, 66);
    final bwExpQ16 = silk_DIV32_varQ(
        61604, silk_SMLAWW(65536, strengthQ16, strengthQ16), 16);
    final int warpingQ16;
    if (this.warpingQ16 > 0) {
      warpingQ16 = silk_SMLAWB(this.warpingQ16, ctrl.codingQualityQ14, 2621);
    } else {
      warpingQ16 = 0;
    }
    final xWindowed = Int16List(shapeWinLength);
    final autoCorr = Int32List(_maxShapeLpcOrder + 1);
    final reflCoefQ16 = Int32List(_maxShapeLpcOrder);
    final arQ24 = Int32List(_maxShapeLpcOrder);
    for (var k = 0; k < nbSubfr; k++) {
      final flatPart = fsKHz * 3;
      final slopePart = (shapeWinLength - flatPart) >> 1;
      silkApplySineWindow(xWindowed, 0, xBuf, xPtr, 1, slopePart);
      var shift = slopePart;
      xWindowed.setRange(shift, shift + flatPart, xBuf, xPtr + shift);
      shift += flatPart;
      silkApplySineWindow(xWindowed, shift, xBuf, xPtr + shift, 2, slopePart);
      xPtr += subfrLength;
      int scale;
      if (this.warpingQ16 > 0) {
        scale = silkWarpedAutocorrelation(autoCorr, xWindowed, 0, warpingQ16,
            shapeWinLength, shapingLPCOrder);
      } else {
        scale = silkAutocorr(
            autoCorr, xWindowed, 0, shapeWinLength, shapingLPCOrder + 1);
      }
      autoCorr[0] = s32(autoCorr[0] +
          silk_max(silk_SMULWB(autoCorr[0] >> 4, 31), 1));
      var nrg = silkSchur64(reflCoefQ16, autoCorr, shapingLPCOrder);
      silkK2aQ16(arQ24, reflCoefQ16, shapingLPCOrder);
      var qnrg = -scale;
      if (qnrg & 1 != 0) {
        qnrg -= 1;
        nrg >>= 1;
      }
      final tmp32 = silk_SQRT_APPROX(nrg);
      qnrg >>= 1;
      ctrl.gainsQ16[k] = silk_LSHIFT_SAT32(tmp32, 16 - qnrg);
      if (this.warpingQ16 > 0) {
        final gainMultQ16 = _warpedGain(arQ24, warpingQ16, shapingLPCOrder);
        if (ctrl.gainsQ16[k] < 16384) {
          ctrl.gainsQ16[k] = silk_SMULWW(ctrl.gainsQ16[k], gainMultQ16);
        } else {
          ctrl.gainsQ16[k] = silk_SMULWW(
              silk_RSHIFT_ROUND(ctrl.gainsQ16[k], 1), gainMultQ16);
          if (ctrl.gainsQ16[k] >= (silk_int32_MAX >> 1)) {
            ctrl.gainsQ16[k] = silk_int32_MAX;
          } else {
            ctrl.gainsQ16[k] = ctrl.gainsQ16[k] << 1;
          }
        }
      }
      silk_bwexpander_32(arQ24, shapingLPCOrder, bwExpQ16);
      if (this.warpingQ16 > 0) {
        _limitWarpedCoefs(arQ24, warpingQ16, 67092087, shapingLPCOrder);
        for (var i = 0; i < shapingLPCOrder; i++) {
          ctrl.arQ13[k * _maxShapeLpcOrder + i] =
              silk_SAT16(silk_RSHIFT_ROUND(arQ24[i], 11));
        }
      } else {
        silkLpcFit(Int16List.sublistView(ctrl.arQ13, k * _maxShapeLpcOrder),
            arQ24, 13, 24, shapingLPCOrder);
      }
    }
    final gainMultQ16 = silk_log2lin(-silk_SMLAWB(-2048, snrAdjDbQ7, 10486));
    final gainAddQ16 = silk_log2lin(silk_SMLAWB(2048, 256, 10486));
    for (var k = 0; k < nbSubfr; k++) {
      ctrl.gainsQ16[k] = silk_SMULWW(ctrl.gainsQ16[k], gainMultQ16);
      ctrl.gainsQ16[k] = silk_ADD_POS_SAT32(ctrl.gainsQ16[k], gainAddQ16);
    }
    strengthQ16 = silk_MUL(
        64, silk_SMLAWB(4096, 4096, inputQualityBandsQ15[0] - 32768));
    strengthQ16 = silk_MUL(strengthQ16, speechActivityQ8) >> 8;
    int tiltQ16;
    if (indices.signalType == typeVoiced) {
      final fsKHzInv = 3277 ~/ fsKHz;
      for (var k = 0; k < nbSubfr; k++) {
        final bQ14 = fsKHzInv + 49152 ~/ ctrl.pitchL[k];
        ctrl.lfShpQ14[k] = silk_LSHIFT(
                16384 - bQ14 - silk_SMULWB(strengthQ16, bQ14), 16) |
            ((bQ14 - 16384) & 0xFFFF);
      }
      tiltQ16 = -16384 -
          silk_SMULWB(65536 - 16384, silk_SMULWB(5872026, speechActivityQ8));
    } else {
      final bQ14 = 21299 ~/ fsKHz;
      ctrl.lfShpQ14[0] = silk_LSHIFT(
              16384 - bQ14 - silk_SMULWB(strengthQ16, silk_SMULWB(39322, bQ14)),
              16) |
          ((bQ14 - 16384) & 0xFFFF);
      for (var k = 1; k < nbSubfr; k++) {
        ctrl.lfShpQ14[k] = ctrl.lfShpQ14[0];
      }
      tiltQ16 = -16384;
    }
    int harmShapeGainQ16;
    if (indices.signalType == typeVoiced) {
      harmShapeGainQ16 = silk_SMLAWB(
          19661,
          65536 -
              silk_SMULWB(
                  262144 - silk_LSHIFT(ctrl.codingQualityQ14, 4),
                  ctrl.inputQualityQ14),
          13107);
      harmShapeGainQ16 = silk_SMULWB(silk_LSHIFT(harmShapeGainQ16, 1),
          silk_SQRT_APPROX(silk_LSHIFT(ltpCorrQ15, 15)));
    } else {
      harmShapeGainQ16 = 0;
    }
    for (var k = 0; k < _maxNbSubfr; k++) {
      harmShapeGainSmthQ16 = silk_SMLAWB(harmShapeGainSmthQ16,
          harmShapeGainQ16 - harmShapeGainSmthQ16, 26214);
      tiltSmthQ16 = silk_SMLAWB(tiltSmthQ16, tiltQ16 - tiltSmthQ16, 26214);
      ctrl.harmShapeGainQ14[k] = silk_RSHIFT_ROUND(harmShapeGainSmthQ16, 2);
      ctrl.tiltQ14[k] = silk_RSHIFT_ROUND(tiltSmthQ16, 2);
    }
  }

  /// C `silk_LTP_scale_ctrl_FIX`.
  void _ltpScaleCtrl(_EncCtrl ctrl, int condCoding) {
    if (condCoding == codeIndependently) {
      var roundLoss = packetLossPerc * nFramesPerPacket;
      if (lbrrFlag != 0) {
        roundLoss = 2 + silk_SMULBB(roundLoss, roundLoss) ~/ 100;
      }
      final g = silk_SMULBB(ctrl.ltpPredCodGainQ7, roundLoss);
      indices.ltpScaleIndex = (g > silk_log2lin(128 * 7 + 2900 - snrDbQ7))
          ? 1
          : 0;
      indices.ltpScaleIndex +=
          (g > silk_log2lin(128 * 7 + 3900 - snrDbQ7)) ? 1 : 0;
    } else {
      indices.ltpScaleIndex = 0;
    }
    ctrl.ltpScaleQ14 = silk_LTPScales_table_Q14[indices.ltpScaleIndex];
  }

  /// C `silk_process_NLSFs`.
  void _processNlsfs(Int16List predCoefQ12, Int16List nlsfQ15) {
    var nlsfMuQ20 = silk_SMLAWB(3146, -268434, speechActivityQ8);
    if (nbSubfr == 2) nlsfMuQ20 = nlsfMuQ20 + (nlsfMuQ20 >> 1);
    final nlsfWQw = Int16List(_maxLpcOrder);
    silkNlsfVqWeightsLaroia(nlsfWQw, nlsfQ15, predictLPCOrder);
    final doInterpolate =
        useInterpolatedNLSFs == 1 && indices.nlsfInterpCoefQ2 < 4;
    final nlsf0TempQ15 = Int16List(_maxLpcOrder);
    if (doInterpolate) {
      silkInterpolate(nlsf0TempQ15, prevNLSFqQ15, nlsfQ15,
          indices.nlsfInterpCoefQ2, predictLPCOrder);
      final nlsfW0TempQw = Int16List(_maxLpcOrder);
      silkNlsfVqWeightsLaroia(nlsfW0TempQw, nlsf0TempQ15, predictLPCOrder);
      final iSqrQ15 = silk_LSHIFT(
          silk_SMULBB(indices.nlsfInterpCoefQ2, indices.nlsfInterpCoefQ2), 11);
      for (var i = 0; i < predictLPCOrder; i++) {
        nlsfWQw[i] = (nlsfWQw[i] >> 1) +
            (silk_SMULBB(nlsfW0TempQw[i], iSqrQ15) >> 16);
      }
    }
    silkNlsfEncode(indices.nlsfIndices, nlsfQ15, nlsfCb!, nlsfWQw, nlsfMuQ20,
        nlsfMsvqSurvivors, indices.signalType);
    silkNlsf2a(predCoefQ12, nlsfQ15, predictLPCOrder, _maxLpcOrder);
    if (doInterpolate) {
      silkInterpolate(nlsf0TempQ15, prevNLSFqQ15, nlsfQ15,
          indices.nlsfInterpCoefQ2, predictLPCOrder);
      silkNlsf2a(predCoefQ12, nlsf0TempQ15, predictLPCOrder);
    } else {
      predCoefQ12.setRange(
          0, predictLPCOrder, predCoefQ12, _maxLpcOrder);
    }
  }

  /// C `silk_find_pred_coefs_FIX`. Residual from [resPitch] at [rpOff];
  /// frame at `xBuf[xOff]`.
  void _findPredCoefs(_EncCtrl ctrl, Int16List resPitch, int rpOff, int xOff,
      int condCoding) {
    final invGainsQ16 = Int32List(_maxNbSubfr);
    final localGains = Int32List(_maxNbSubfr);
    final nlsfQ15 = Int16List(_maxLpcOrder);
    var minGainQ16 = silk_int32_MAX >> 6;
    for (var i = 0; i < nbSubfr; i++) {
      minGainQ16 = silk_min(minGainQ16, ctrl.gainsQ16[i]);
    }
    for (var i = 0; i < nbSubfr; i++) {
      invGainsQ16[i] = silk_DIV32_varQ(minGainQ16, ctrl.gainsQ16[i], 16 - 2);
      invGainsQ16[i] = silk_max(invGainsQ16[i], 100);
      localGains[i] = (1 << 16) ~/ invGainsQ16[i];
    }
    final lpcInPre = Int16List(nbSubfr * predictLPCOrder + frameLength);
    if (indices.signalType == typeVoiced) {
      final xXLtpQ17 = Int32List(nbSubfr * _ltpOrder);
      final xxLtpQ17 = Int32List(nbSubfr * _ltpOrder * _ltpOrder);
      silkFindLtp(xxLtpQ17, xXLtpQ17, resPitch, rpOff, ctrl.pitchL,
          subfrLength, nbSubfr);
      final (perIndex, newSumLogGainQ7, predGainDbQ7) = silkQuantLtpGains(
          ctrl.ltpCoefQ14, indices.ltpIndex, sumLogGainQ7, xxLtpQ17,
          xXLtpQ17, subfrLength, nbSubfr);
      indices.perIndex = perIndex;
      sumLogGainQ7 = newSumLogGainQ7;
      ctrl.ltpPredCodGainQ7 = predGainDbQ7;
      _ltpScaleCtrl(ctrl, condCoding);
      silkLtpAnalysisFilter(lpcInPre, xBuf, xOff - predictLPCOrder,
          ctrl.ltpCoefQ14, ctrl.pitchL, invGainsQ16, subfrLength, nbSubfr,
          predictLPCOrder);
    } else {
      var xPtr = xOff - predictLPCOrder;
      var xPre = 0;
      for (var i = 0; i < nbSubfr; i++) {
        silkScaleCopyVector16(lpcInPre, xPre, xBuf, xPtr, invGainsQ16[i],
            subfrLength + predictLPCOrder);
        xPre += subfrLength + predictLPCOrder;
        xPtr += subfrLength;
      }
      ctrl.ltpCoefQ14.fillRange(0, nbSubfr * _ltpOrder, 0);
      ctrl.ltpPredCodGainQ7 = 0;
      sumLogGainQ7 = 0;
    }
    int minInvGainQ30;
    if (firstFrameAfterReset != 0) {
      minInvGainQ30 = 10737418;
    } else {
      minInvGainQ30 = silk_log2lin(
          silk_SMLAWB(16 << 7, ctrl.ltpPredCodGainQ7, 21845));
      minInvGainQ30 = silk_DIV32_varQ(
          minInvGainQ30,
          silk_SMULWW(10000, silk_SMLAWB(65536, 196608, ctrl.codingQualityQ14)),
          14);
    }
    indices.nlsfInterpCoefQ2 = silkFindLpc(
        nlsfQ15,
        lpcInPre,
        0,
        minInvGainQ30,
        useInterpolatedNLSFs: useInterpolatedNLSFs != 0,
        firstFrameAfterReset: firstFrameAfterReset != 0,
        predictLPCOrder: predictLPCOrder,
        subfrLength: subfrLength,
        nbSubfr: nbSubfr,
        prevNLSFqQ15: prevNLSFqQ15);
    _processNlsfs(ctrl.predCoefQ12, nlsfQ15);
    silkResidualEnergy(ctrl.resNrg, ctrl.resNrgQ, lpcInPre, 0, ctrl.predCoefQ12,
        localGains, subfrLength, nbSubfr, predictLPCOrder);
    prevNLSFqQ15.setAll(0, nlsfQ15);
  }

  /// C `silk_process_gains_FIX`.
  void _processGains(_EncCtrl ctrl, int condCoding) {
    if (indices.signalType == typeVoiced) {
      final sQ16 =
          -silkSigmQ15(silk_RSHIFT_ROUND(ctrl.ltpPredCodGainQ7 - 1536, 4));
      for (var k = 0; k < nbSubfr; k++) {
        ctrl.gainsQ16[k] =
            silk_SMLAWB(ctrl.gainsQ16[k], ctrl.gainsQ16[k], sQ16);
      }
    }
    final invMaxSqrValQ16 =
        silk_log2lin(silk_SMULWB(8894 - snrDbQ7, 21627)) ~/ subfrLength;
    for (var k = 0; k < nbSubfr; k++) {
      final resNrg = ctrl.resNrg[k];
      var resNrgPart = silk_SMULWW(resNrg, invMaxSqrValQ16);
      if (ctrl.resNrgQ[k] > 0) {
        resNrgPart = silk_RSHIFT_ROUND(resNrgPart, ctrl.resNrgQ[k]);
      } else {
        if (resNrgPart >= (silk_int32_MAX >> -ctrl.resNrgQ[k])) {
          resNrgPart = silk_int32_MAX;
        } else {
          resNrgPart = silk_LSHIFT(resNrgPart, -ctrl.resNrgQ[k]);
        }
      }
      var gain = ctrl.gainsQ16[k];
      var gainSquared = silk_ADD_SAT32(resNrgPart, silk_SMMUL(gain, gain));
      if (gainSquared < silk_int16_MAX) {
        gainSquared = silk_SMLAWW(silk_LSHIFT(resNrgPart, 16), gain, gain);
        gain = silk_SQRT_APPROX(gainSquared);
        gain = silk_min(gain, silk_int32_MAX >> 8);
        ctrl.gainsQ16[k] = silk_LSHIFT_SAT32(gain, 8);
      } else {
        gain = silk_SQRT_APPROX(gainSquared);
        gain = silk_min(gain, silk_int32_MAX >> 16);
        ctrl.gainsQ16[k] = silk_LSHIFT_SAT32(gain, 16);
      }
    }
    ctrl.gainsUnqQ16.setRange(0, nbSubfr, ctrl.gainsQ16);
    ctrl.lastGainIndexPrev = lastGainIndex;
    lastGainIndex = silkGainsQuant(indices.gainsIndices, ctrl.gainsQ16,
        lastGainIndex, condCoding == codeConditionally ? 1 : 0, nbSubfr);
    if (indices.signalType == typeVoiced) {
      indices.quantOffsetType =
          ctrl.ltpPredCodGainQ7 + (inputTiltQ15 >> 8) > 128 ? 0 : 1;
    }
    final quantOffsetQ10 = silk_Quantization_Offsets_Q10[
        (indices.signalType >> 1) * 2 + indices.quantOffsetType];
    ctrl.lambdaQ10 = 1229 +
        silk_SMULBB(-50, nStatesDelayedDecision) +
        silk_SMULWB(-52428, speechActivityQ8) +
        silk_SMULWB(-409, ctrl.inputQualityQ14) +
        silk_SMULWB(-818, ctrl.codingQualityQ14) +
        silk_SMULWB(52429, quantOffsetQ10);
  }

  void _runNsq(SilkNsqState nsq, SilkIndices ind, Int16List x16, int xOff,
      Int8List pulsesOut, _EncCtrl ctrl) {
    if (nStatesDelayedDecision > 1 || warpingQ16 > 0) {
      silkNsqDelDec(
          _nsqParams,
          nsq,
          ind,
          x16,
          xOff,
          pulsesOut,
          0,
          ctrl.predCoefQ12,
          ctrl.ltpCoefQ14,
          ctrl.arQ13,
          ctrl.harmShapeGainQ14,
          ctrl.tiltQ14,
          ctrl.lfShpQ14,
          ctrl.gainsQ16,
          ctrl.pitchL,
          ctrl.lambdaQ10,
          ctrl.ltpScaleQ14);
    } else {
      silkNsq(
          _nsqParams,
          nsq,
          ind,
          x16,
          xOff,
          pulsesOut,
          0,
          ctrl.predCoefQ12,
          ctrl.ltpCoefQ14,
          ctrl.arQ13,
          ctrl.harmShapeGainQ14,
          ctrl.tiltQ14,
          ctrl.lfShpQ14,
          ctrl.gainsQ16,
          ctrl.pitchL,
          ctrl.lambdaQ10,
          ctrl.ltpScaleQ14);
    }
  }

  /// C `silk_LBRR_encode_FIX`.
  void _lbrrEncode(_EncCtrl ctrl, int xOff, int condCoding) {
    if (lbrrEnabled == 0 || speechActivityQ8 <= 77) return;
    final indLbrr = indicesLbrr[nFramesEncoded];
    lbrrFlags[nFramesEncoded] = 1;
    final nsqLbrr = SilkNsqState()..copyFrom(sNSQ);
    _copyIndices(indLbrr, indices);
    final tempGainsQ16 = Int32List.fromList(ctrl.gainsQ16);
    if (nFramesEncoded == 0 || lbrrFlags[nFramesEncoded - 1] == 0) {
      lbrrPrevLastGainIndex = lastGainIndex;
      indLbrr.gainsIndices[0] = silk_min(
          indLbrr.gainsIndices[0] + lbrrGainIncreases, _nLevelsQgain - 1);
    }
    lbrrPrevLastGainIndex = _gainsDequant(ctrl.gainsQ16, indLbrr.gainsIndices,
        lbrrPrevLastGainIndex, condCoding == codeConditionally, nbSubfr);
    _runNsq(nsqLbrr, indLbrr, xBuf, xOff, pulsesLbrr[nFramesEncoded], ctrl);
    ctrl.gainsQ16.setRange(0, nbSubfr, tempGainsQ16);
  }

  /// C `silk_encode_frame_FIX`. Returns the number of bytes used so far.
  int encodeFrame(EcEnc enc, int condCoding, int maxBits, bool useCBR) {
    final ctrl = _EncCtrl();
    final gainLock = List<bool>.filled(_maxNbSubfr, false);
    final bestGainMult = Int32List(_maxNbSubfr);
    final bestSum = Int32List(_maxNbSubfr);
    final bitsMargin = useCBR ? 5 : maxBits ~/ 4;
    var lastGainIndexCopy2 = 0;
    var nBitsLower = 0, nBitsUpper = 0, gainMultLower = 0, gainMultUpper = 0;
    indices.seed = frameCounter++ & 3;
    final xFrame = ltpMemLength;
    silkLpVariableCutoff(sLP, inputBuf, 1, frameLength);
    xBuf.setRange(xFrame + _laShapeMs * fsKHz,
        xFrame + _laShapeMs * fsKHz + frameLength, inputBuf, 1);
    if (prefillFlag == 0) {
      final resPitch = Int16List(laPitch + frameLength + ltpMemLength);
      final resPitchFrame = ltpMemLength;
      _findPitchLags(ctrl, resPitch);
      _noiseShapeAnalysis(ctrl, resPitch, resPitchFrame, xFrame);
      _findPredCoefs(ctrl, resPitch, resPitchFrame, xFrame, condCoding);
      _processGains(ctrl, condCoding);
      _lbrrEncode(ctrl, xFrame, condCoding);
      const maxIter = 6;
      var gainMultQ8 = 256;
      var foundLower = false;
      var foundUpper = false;
      var gainsId = silkGainsId(indices.gainsIndices, nbSubfr);
      var gainsIdLower = -1;
      var gainsIdUpper = -1;
      final rangeEncCopy = enc.snapshot();
      EcEnc? rangeEncCopy2;
      final nsqCopy = SilkNsqState()..copyFrom(sNSQ);
      final nsqCopy2 = SilkNsqState();
      final seedCopy = indices.seed;
      final ecPrevLagIndexCopy = ecPrevLagIndex;
      final ecPrevSignalTypeCopy = ecPrevSignalType;
      final ecBufCopy = Uint8List(1275);
      var nBits = 0;
      for (var iter = 0;; iter++) {
        if (gainsId == gainsIdLower) {
          nBits = nBitsLower;
        } else if (gainsId == gainsIdUpper) {
          nBits = nBitsUpper;
        } else {
          if (iter > 0) {
            enc.restore(rangeEncCopy);
            sNSQ.copyFrom(nsqCopy);
            indices.seed = seedCopy;
            ecPrevLagIndex = ecPrevLagIndexCopy;
            ecPrevSignalType = ecPrevSignalTypeCopy;
          }
          _runNsq(sNSQ, indices, xBuf, xFrame, pulses, ctrl);
          if (iter == maxIter && !foundLower) {
            rangeEncCopy2 = enc.snapshot();
          }
          encodeIndices(enc, nFramesEncoded, false, condCoding);
          silkEncodePulses(enc, indices.signalType, indices.quantOffsetType,
              pulses, frameLength);
          nBits = enc.tell();
          if (iter == maxIter && !foundLower && nBits > maxBits) {
            enc.restore(rangeEncCopy2!);
            lastGainIndex = ctrl.lastGainIndexPrev;
            for (var i = 0; i < nbSubfr; i++) {
              indices.gainsIndices[i] = 4;
            }
            if (condCoding != codeConditionally) {
              indices.gainsIndices[0] = ctrl.lastGainIndexPrev;
            }
            ecPrevLagIndex = ecPrevLagIndexCopy;
            ecPrevSignalType = ecPrevSignalTypeCopy;
            pulses.fillRange(0, frameLength, 0);
            encodeIndices(enc, nFramesEncoded, false, condCoding);
            silkEncodePulses(enc, indices.signalType, indices.quantOffsetType,
                pulses, frameLength);
            nBits = enc.tell();
          }
          if (!useCBR && iter == 0 && nBits <= maxBits) break;
        }
        if (iter == maxIter) {
          if (foundLower && (gainsId == gainsIdLower || nBits > maxBits)) {
            enc.restore(rangeEncCopy2!);
            enc.buf.setRange(enc.bufOffset, enc.bufOffset + rangeEncCopy2.offs,
                ecBufCopy);
            sNSQ.copyFrom(nsqCopy2);
            lastGainIndex = lastGainIndexCopy2;
          }
          break;
        }
        if (nBits > maxBits) {
          if (!foundLower && iter >= 2) {
            ctrl.lambdaQ10 = ctrl.lambdaQ10 + (ctrl.lambdaQ10 >> 1);
            foundUpper = false;
            gainsIdUpper = -1;
          } else {
            foundUpper = true;
            nBitsUpper = nBits;
            gainMultUpper = gainMultQ8;
            gainsIdUpper = gainsId;
          }
        } else if (nBits < maxBits - bitsMargin) {
          foundLower = true;
          nBitsLower = nBits;
          gainMultLower = gainMultQ8;
          if (gainsId != gainsIdLower) {
            gainsIdLower = gainsId;
            rangeEncCopy2 = enc.snapshot();
            ecBufCopy.setRange(0, enc.offs, enc.buf, enc.bufOffset);
            nsqCopy2.copyFrom(sNSQ);
            lastGainIndexCopy2 = lastGainIndex;
          }
        } else {
          break;
        }
        if (!foundLower && nBits > maxBits) {
          for (var i = 0; i < nbSubfr; i++) {
            var sum = 0;
            for (var j = i * subfrLength; j < (i + 1) * subfrLength; j++) {
              sum += pulses[j].abs();
            }
            if (iter == 0 || (sum < bestSum[i] && !gainLock[i])) {
              bestSum[i] = sum;
              bestGainMult[i] = gainMultQ8;
            } else {
              gainLock[i] = true;
            }
          }
        }
        if (!(foundLower && foundUpper)) {
          if (nBits > maxBits) {
            gainMultQ8 = silk_min(1024, gainMultQ8 * 3 ~/ 2);
          } else {
            gainMultQ8 = silk_max(64, gainMultQ8 * 4 ~/ 5);
          }
        } else {
          gainMultQ8 = gainMultLower +
              ((gainMultUpper - gainMultLower) * (maxBits - nBitsLower)) ~/
                  (nBitsUpper - nBitsLower);
          final hi = gainMultLower + ((gainMultUpper - gainMultLower) >> 2);
          final lo = gainMultUpper - ((gainMultUpper - gainMultLower) >> 2);
          if (gainMultQ8 > hi) {
            gainMultQ8 = hi;
          } else if (gainMultQ8 < lo) {
            gainMultQ8 = lo;
          }
        }
        gainMultQ8 = s16(gainMultQ8);
        for (var i = 0; i < nbSubfr; i++) {
          final tmp = gainLock[i] ? bestGainMult[i] : gainMultQ8;
          ctrl.gainsQ16[i] =
              silk_LSHIFT_SAT32(silk_SMULWB(ctrl.gainsUnqQ16[i], tmp), 8);
        }
        lastGainIndex = ctrl.lastGainIndexPrev;
        lastGainIndex = silkGainsQuant(indices.gainsIndices, ctrl.gainsQ16,
            lastGainIndex, condCoding == codeConditionally ? 1 : 0, nbSubfr);
        gainsId = silkGainsId(indices.gainsIndices, nbSubfr);
      }
    }
    xBuf.setRange(0, ltpMemLength + _laShapeMs * fsKHz, xBuf, frameLength);
    if (prefillFlag != 0) return 0;
    prevLag = ctrl.pitchL[nbSubfr - 1];
    prevSignalType = indices.signalType;
    firstFrameAfterReset = 0;
    return (enc.tell() + 7) >> 3;
  }
}

/// C `silk_encoder` (`silk_Encode` and friends).
class SilkEncoder {
  /// C `silk_InitEncoder`.
  SilkEncoder();

  final List<SilkChannelEncoder> channels = [
    SilkChannelEncoder(),
    SilkChannelEncoder()
  ];
  final _StereoEncState _stereo = _StereoEncState();
  int nBitsUsedLBRR = 0;
  int nBitsExceeded = 0;
  int nChannelsAPI = 1;
  int nChannelsInternal = 1;
  int nPrevChannelsInternal = 0;
  int timeSinceSwitchAllowedMs = 0;
  int allowBandwidthSwitch = 0;
  int prevDecodeOnlyMiddle = 0;

  /// C `check_control_input`.
  static int _checkControlInput(SilkEncControl c) {
    const apiRates = [8000, 12000, 16000, 24000, 32000, 44100, 48000];
    const internalRates = [8000, 12000, 16000];
    if (!apiRates.contains(c.apiSampleRate) ||
        !internalRates.contains(c.desiredInternalSampleRate) ||
        !internalRates.contains(c.maxInternalSampleRate) ||
        !internalRates.contains(c.minInternalSampleRate) ||
        c.minInternalSampleRate > c.desiredInternalSampleRate ||
        c.maxInternalSampleRate < c.desiredInternalSampleRate ||
        c.minInternalSampleRate > c.maxInternalSampleRate) {
      return silkEncFsNotSupported;
    }
    if (![10, 20, 40, 60].contains(c.payloadSizeMs)) {
      return silkEncPacketSizeNotSupported;
    }
    if (c.packetLossPercentage < 0 || c.packetLossPercentage > 100) {
      return silkEncInvalidLossRate;
    }
    if (c.useDTX < 0 || c.useDTX > 1) return silkEncInvalidDtxSetting;
    if (c.useCBR < 0 || c.useCBR > 1) return silkEncInvalidCbrSetting;
    if (c.useInBandFEC < 0 || c.useInBandFEC > 1) {
      return silkEncInvalidInbandFecSetting;
    }
    if (c.nChannelsAPI < 1 || c.nChannelsAPI > 2) {
      return silkEncInvalidNumberOfChannelsError;
    }
    if (c.nChannelsInternal < 1 || c.nChannelsInternal > 2) {
      return silkEncInvalidNumberOfChannelsError;
    }
    if (c.nChannelsInternal > c.nChannelsAPI) {
      return silkEncInvalidNumberOfChannelsError;
    }
    if (c.complexity < 0 || c.complexity > 10) {
      return silkEncInvalidComplexitySetting;
    }
    return 0;
  }

  /// Fills [status] like C `silk_InitEncoder`/`silk_QueryEncoder`.
  void query(SilkEncControl status) {
    final s = channels[0];
    status
      ..nChannelsAPI = nChannelsAPI
      ..nChannelsInternal = nChannelsInternal
      ..apiSampleRate = s.apiFsHz
      ..maxInternalSampleRate = s.maxInternalFsHz
      ..minInternalSampleRate = s.minInternalFsHz
      ..desiredInternalSampleRate = s.desiredInternalFsHz
      ..payloadSizeMs = s.packetSizeMs
      ..bitRate = s.targetRateBps
      ..packetLossPercentage = s.packetLossPerc
      ..complexity = s.complexity
      ..useInBandFEC = s.useInBandFEC
      ..useDTX = s.useDTX
      ..useCBR = s.useCBR
      ..internalSampleRate = s.fsKHz * 1000
      ..allowBandwidthSwitch = s.allowBandwidthSwitch
      ..inWBmodeWithoutVariableLP = s.fsKHz == 16 && s.sLP.mode == 0 ? 1 : 0;
  }

  /// C `silk_Encode`. Encodes [nSamplesIn] samples per channel of
  /// interleaved [samplesIn] (from [inOff]) into [enc]. Returns (error,
  /// nBytesOut).
  (int, int) encode(SilkEncControl encControl, Int16List samplesIn, int inOff,
      int nSamplesIn, EcEnc enc, int prefillFlag, int activity) {
    var ret = 0;
    var nBytesOut = 0;
    var tmpPayloadSizeMs = 0, tmpComplexity = 0;
    if (encControl.reducedDependency != 0) {
      channels[0].firstFrameAfterReset = 1;
      channels[1].firstFrameAfterReset = 1;
    }
    channels[0].nFramesEncoded = channels[1].nFramesEncoded = 0;
    ret = _checkControlInput(encControl);
    if (ret != 0) return (ret, 0);
    encControl.switchReady = 0;
    if (encControl.nChannelsInternal > nChannelsInternal) {
      channels[1] = SilkChannelEncoder();
      _stereo.predPrevQ13.fillRange(0, 2, 0);
      _stereo.sSide.fillRange(0, 2, 0);
      _stereo.midSideAmpQ0
        ..[0] = 0
        ..[1] = 1
        ..[2] = 0
        ..[3] = 1;
      _stereo.widthPrevQ14 = 0;
      _stereo.smthWidthQ14 = 16384;
      if (nChannelsAPI == 2) {
        channels[1].resampler.copyFrom(channels[0].resampler);
        channels[1].inHpState.setAll(0, channels[0].inHpState);
      }
    }
    final transition = encControl.payloadSizeMs != channels[0].packetSizeMs ||
        nChannelsInternal != encControl.nChannelsInternal;
    nChannelsAPI = encControl.nChannelsAPI;
    nChannelsInternal = encControl.nChannelsInternal;
    final nBlocksOf10ms = (100 * nSamplesIn) ~/ encControl.apiSampleRate;
    final totBlocks = nBlocksOf10ms > 1 ? nBlocksOf10ms >> 1 : 1;
    var currBlock = 0;
    if (prefillFlag != 0) {
      if (nBlocksOf10ms != 1) return (silkEncInputInvalidNoOfSamples, 0);
      SilkLpState? saveLp;
      if (prefillFlag == 2) {
        saveLp = _copyLp(channels[0].sLP);
        saveLp.savedFsKHz = channels[0].fsKHz;
      }
      for (var n = 0; n < encControl.nChannelsInternal; n++) {
        channels[n] = SilkChannelEncoder();
        if (prefillFlag == 2) channels[n].sLP = _copyLp(saveLp!);
      }
      tmpPayloadSizeMs = encControl.payloadSizeMs;
      encControl.payloadSizeMs = 10;
      tmpComplexity = encControl.complexity;
      encControl.complexity = 0;
      for (var n = 0; n < encControl.nChannelsInternal; n++) {
        channels[n].controlledSinceLastPayload = 0;
        channels[n].prefillFlag = 1;
      }
    } else {
      if (nBlocksOf10ms * encControl.apiSampleRate != 100 * nSamplesIn ||
          nSamplesIn < 0) {
        return (silkEncInputInvalidNoOfSamples, 0);
      }
      if (1000 * nSamplesIn >
          encControl.payloadSizeMs * encControl.apiSampleRate) {
        return (silkEncInputInvalidNoOfSamples, 0);
      }
    }
    for (var n = 0; n < encControl.nChannelsInternal; n++) {
      final forceFsKHz = n == 1 ? channels[0].fsKHz : 0;
      ret = channels[n]
          .control(encControl, allowBandwidthSwitch, n, forceFsKHz);
      if (ret != 0) return (ret, 0);
      if (channels[n].firstFrameAfterReset != 0 || transition) {
        for (var i = 0; i < channels[0].nFramesPerPacket; i++) {
          channels[n].lbrrFlags[i] = 0;
        }
      }
      channels[n].inDTX = channels[n].useDTX;
    }
    final s0 = channels[0];
    final nSamplesToBufferMax = 10 * nBlocksOf10ms * s0.fsKHz;
    final nSamplesFromInputMax =
        (nSamplesToBufferMax * s0.apiFsHz) ~/ (s0.fsKHz * 1000);
    final buf = Int16List(nSamplesFromInputMax);
    final msTargetRatesBps = Int32List(2);
    while (true) {
      final s0 = channels[0];
      final s1 = channels[1];
      var currNBitsUsedLBRR = 0;
      var nSamplesToBuffer = s0.frameLength - s0.inputBufIx;
      nSamplesToBuffer = silk_min(nSamplesToBuffer, nSamplesToBufferMax);
      final nSamplesFromInput =
          (nSamplesToBuffer * s0.apiFsHz) ~/ (s0.fsKHz * 1000);
      if (encControl.nChannelsAPI == 2 && encControl.nChannelsInternal == 2) {
        final id = s0.nFramesEncoded;
        for (var n = 0; n < nSamplesFromInput; n++) {
          buf[n] = samplesIn[inOff + 2 * n];
        }
        if (nPrevChannelsInternal == 1 && id == 0) {
          s1.resampler.copyFrom(s0.resampler);
        }
        s0.resampler.resample(
            s0.inputBuf, s0.inputBufIx + 2, buf, 0, nSamplesFromInput);
        s0.inputBufIx += nSamplesToBuffer;
        nSamplesToBuffer = s1.frameLength - s1.inputBufIx;
        nSamplesToBuffer =
            silk_min(nSamplesToBuffer, 10 * nBlocksOf10ms * s1.fsKHz);
        for (var n = 0; n < nSamplesFromInput; n++) {
          buf[n] = samplesIn[inOff + 2 * n + 1];
        }
        s1.resampler.resample(
            s1.inputBuf, s1.inputBufIx + 2, buf, 0, nSamplesFromInput);
        s1.inputBufIx += nSamplesToBuffer;
      } else if (encControl.nChannelsAPI == 2 &&
          encControl.nChannelsInternal == 1) {
        for (var n = 0; n < nSamplesFromInput; n++) {
          final sum = samplesIn[inOff + 2 * n] + samplesIn[inOff + 2 * n + 1];
          buf[n] = silk_RSHIFT_ROUND(sum, 1);
        }
        s0.resampler.resample(
            s0.inputBuf, s0.inputBufIx + 2, buf, 0, nSamplesFromInput);
        if (nPrevChannelsInternal == 2 && s0.nFramesEncoded == 0) {
          s1.resampler.resample(
              s1.inputBuf, s1.inputBufIx + 2, buf, 0, nSamplesFromInput);
          for (var n = 0; n < s0.frameLength; n++) {
            s0.inputBuf[s0.inputBufIx + n + 2] =
                (s0.inputBuf[s0.inputBufIx + n + 2] +
                        s1.inputBuf[s1.inputBufIx + n + 2]) >>
                    1;
          }
        }
        s0.inputBufIx += nSamplesToBuffer;
      } else {
        buf.setRange(0, nSamplesFromInput, samplesIn, inOff);
        s0.resampler.resample(
            s0.inputBuf, s0.inputBufIx + 2, buf, 0, nSamplesFromInput);
        s0.inputBufIx += nSamplesToBuffer;
      }
      inOff += nSamplesFromInput * encControl.nChannelsAPI;
      nSamplesIn -= nSamplesFromInput;
      allowBandwidthSwitch = 0;
      if (s0.inputBufIx >= s0.frameLength) {
        if (s0.nFramesEncoded == 0 && prefillFlag == 0) {
          final iCdf = [
            256 -
                (256 >>
                    ((s0.nFramesPerPacket + 1) *
                        encControl.nChannelsInternal)),
            0
          ];
          enc.icdf(0, iCdf, 8);
          currNBitsUsedLBRR = enc.tell();
          for (var n = 0; n < encControl.nChannelsInternal; n++) {
            final sn = channels[n];
            var lbrrSymbol = 0;
            for (var i = 0; i < sn.nFramesPerPacket; i++) {
              lbrrSymbol |= sn.lbrrFlags[i] << i;
            }
            sn.lbrrFlag = lbrrSymbol > 0 ? 1 : 0;
            if (lbrrSymbol != 0 && sn.nFramesPerPacket > 1) {
              enc.icdf(lbrrSymbol - 1,
                  silkLbrrFlagsIcdfPtr[sn.nFramesPerPacket - 2], 8);
            }
          }
          for (var i = 0; i < s0.nFramesPerPacket; i++) {
            for (var n = 0; n < encControl.nChannelsInternal; n++) {
              final sn = channels[n];
              if (sn.lbrrFlags[i] != 0) {
                if (encControl.nChannelsInternal == 2 && n == 0) {
                  silkStereoEncodePred(
                      enc, Int8List.sublistView(_stereo.predIx, i * 6));
                  if (s1.lbrrFlags[i] == 0) {
                    silkStereoEncodeMidOnly(enc, _stereo.midOnlyFlags[i]);
                  }
                }
                final condCoding = i > 0 && sn.lbrrFlags[i - 1] != 0
                    ? codeConditionally
                    : codeIndependently;
                sn.encodeIndices(enc, i, true, condCoding);
                silkEncodePulses(
                    enc,
                    sn.indicesLbrr[i].signalType,
                    sn.indicesLbrr[i].quantOffsetType,
                    sn.pulsesLbrr[i],
                    sn.frameLength);
              }
            }
          }
          for (var n = 0; n < encControl.nChannelsInternal; n++) {
            channels[n].lbrrFlags.fillRange(0, _maxFramesPerPacket, 0);
          }
          currNBitsUsedLBRR = enc.tell() - currNBitsUsedLBRR;
        }
        _hpVariableCutoff();
        var nBits = (encControl.bitRate * encControl.payloadSizeMs) ~/ 1000;
        if (prefillFlag == 0) {
          if (currNBitsUsedLBRR < 10) {
            nBitsUsedLBRR = 0;
          } else if (nBitsUsedLBRR < 10) {
            nBitsUsedLBRR = currNBitsUsedLBRR;
          } else {
            nBitsUsedLBRR = (nBitsUsedLBRR + currNBitsUsedLBRR) ~/ 2;
          }
          nBits -= nBitsUsedLBRR;
        }
        nBits = nBits ~/ s0.nFramesPerPacket;
        var targetRateBps = encControl.payloadSizeMs == 10
            ? silk_SMULBB(nBits, 100)
            : silk_SMULBB(nBits, 50);
        targetRateBps -= (nBitsExceeded * 1000) ~/ _bitreservoirDecayTimeMs;
        if (prefillFlag == 0 && s0.nFramesEncoded > 0) {
          final bitsBalance =
              enc.tell() - nBitsUsedLBRR - nBits * s0.nFramesEncoded;
          targetRateBps -= (bitsBalance * 1000) ~/ _bitreservoirDecayTimeMs;
        }
        targetRateBps = silk_LIMIT(targetRateBps, encControl.bitRate, 5000);
        final fi = s0.nFramesEncoded;
        if (encControl.nChannelsInternal == 2) {
          _stereo.lrToMs(
              s0.inputBuf,
              2,
              s1.inputBuf,
              2,
              fi,
              msTargetRatesBps,
              targetRateBps,
              s0.speechActivityQ8,
              encControl.toMono,
              s0.fsKHz,
              s0.frameLength);
          if (_stereo.midOnlyFlags[fi] == 0) {
            if (prevDecodeOnlyMiddle == 1) {
              s1._resetShape();
              s1.sNSQ.reset();
              s1.prevNLSFqQ15.fillRange(0, _maxLpcOrder, 0);
              s1.sLP.inLpState.fillRange(0, 2, 0);
              s1.prevLag = 100;
              s1.sNSQ.lagPrev = 100;
              s1.lastGainIndex = 10;
              s1.prevSignalType = typeNoVoiceActivity;
              s1.sNSQ.prevGainQ16 = 65536;
              s1.firstFrameAfterReset = 1;
            }
            s1.encodeDoVad(activity);
          } else {
            s1.vadFlags[fi] = 0;
          }
          if (prefillFlag == 0) {
            silkStereoEncodePred(
                enc, Int8List.sublistView(_stereo.predIx, fi * 6));
            if (s1.vadFlags[fi] == 0) {
              silkStereoEncodeMidOnly(enc, _stereo.midOnlyFlags[fi]);
            }
          }
        } else {
          s0.inputBuf.setRange(0, 2, _stereo.sMid);
          _stereo.sMid.setRange(0, 2, s0.inputBuf, s0.frameLength);
        }
        s0.encodeDoVad(activity);
        for (var n = 0; n < encControl.nChannelsInternal; n++) {
          final sn = channels[n];
          var maxBits = encControl.maxBits;
          if (totBlocks == 2 && currBlock == 0) {
            maxBits = maxBits * 3 ~/ 5;
          } else if (totBlocks == 3) {
            if (currBlock == 0) {
              maxBits = maxBits * 2 ~/ 5;
            } else if (currBlock == 1) {
              maxBits = maxBits * 3 ~/ 4;
            }
          }
          var useCBR = encControl.useCBR != 0 && currBlock == totBlocks - 1;
          int channelRateBps;
          if (encControl.nChannelsInternal == 1) {
            channelRateBps = targetRateBps;
          } else {
            channelRateBps = msTargetRatesBps[n];
            if (n == 0 && msTargetRatesBps[1] > 0) {
              useCBR = false;
              maxBits -= encControl.maxBits ~/ (totBlocks * 2);
            }
          }
          if (channelRateBps > 0) {
            sn.controlSnr(channelRateBps);
            int condCoding;
            if (s0.nFramesEncoded - n <= 0) {
              condCoding = codeIndependently;
            } else if (n > 0 && prevDecodeOnlyMiddle != 0) {
              condCoding = codeIndependentlyNoLtpScaling;
            } else {
              condCoding = codeConditionally;
            }
            nBytesOut = sn.encodeFrame(enc, condCoding, maxBits, useCBR);
          }
          sn.controlledSinceLastPayload = 0;
          sn.inputBufIx = 0;
          sn.nFramesEncoded++;
        }
        prevDecodeOnlyMiddle = _stereo.midOnlyFlags[s0.nFramesEncoded - 1];
        if (nBytesOut > 0 && s0.nFramesEncoded == s0.nFramesPerPacket) {
          var flags = 0;
          for (var n = 0; n < encControl.nChannelsInternal; n++) {
            final sn = channels[n];
            for (var i = 0; i < sn.nFramesPerPacket; i++) {
              flags = (flags << 1) | sn.vadFlags[i];
            }
            flags = (flags << 1) | sn.lbrrFlag;
          }
          if (prefillFlag == 0) {
            enc.patchInitialBits(
                flags, (s0.nFramesPerPacket + 1) * encControl.nChannelsInternal);
          }
          if (s0.inDTX != 0 &&
              (encControl.nChannelsInternal == 1 || s1.inDTX != 0)) {
            nBytesOut = 0;
          }
          nBitsExceeded += nBytesOut * 8;
          nBitsExceeded -=
              (encControl.bitRate * encControl.payloadSizeMs) ~/ 1000;
          nBitsExceeded = silk_LIMIT(nBitsExceeded, 0, 10000);
          final speechActThrForSwitchQ8 =
              silk_SMLAWB(13, 3188, timeSinceSwitchAllowedMs);
          if (s0.speechActivityQ8 < speechActThrForSwitchQ8) {
            allowBandwidthSwitch = 1;
            timeSinceSwitchAllowedMs = 0;
          } else {
            allowBandwidthSwitch = 0;
            timeSinceSwitchAllowedMs += encControl.payloadSizeMs;
          }
        }
        if (nSamplesIn == 0) break;
      } else {
        break;
      }
      currBlock++;
    }
    final s0f = channels[0];
    nPrevChannelsInternal = encControl.nChannelsInternal;
    encControl.allowBandwidthSwitch = allowBandwidthSwitch;
    encControl.inWBmodeWithoutVariableLP =
        s0f.fsKHz == 16 && s0f.sLP.mode == 0 ? 1 : 0;
    encControl.internalSampleRate = s0f.fsKHz * 1000;
    encControl.stereoWidthQ14 =
        encControl.toMono != 0 ? 0 : _stereo.smthWidthQ14;
    if (prefillFlag != 0) {
      encControl.payloadSizeMs = tmpPayloadSizeMs;
      encControl.complexity = tmpComplexity;
      for (var n = 0; n < encControl.nChannelsInternal; n++) {
        channels[n].controlledSinceLastPayload = 0;
        channels[n].prefillFlag = 0;
      }
    }
    encControl.signalType = s0f.indices.signalType;
    encControl.offset = silk_Quantization_Offsets_Q10[
        (s0f.indices.signalType >> 1) * 2 + s0f.indices.quantOffsetType];
    return (ret, nBytesOut);
  }

  /// C `silk_HP_variable_cutoff` (operates on channel 0).
  void _hpVariableCutoff() {
    final s = channels[0];
    if (s.prevSignalType == typeVoiced) {
      final pitchFreqHzQ16 = ((s.fsKHz * 1000) << 16) ~/ s.prevLag;
      var pitchFreqLogQ7 = silk_lin2log(pitchFreqHzQ16) - (16 << 7);
      final qualityQ15 = s.inputQualityBandsQ15[0];
      pitchFreqLogQ7 = silk_SMLAWB(
          pitchFreqLogQ7,
          silk_SMULWB(silk_LSHIFT(-qualityQ15, 2), qualityQ15),
          pitchFreqLogQ7 - (silk_lin2log(3932160) - (16 << 7)));
      var deltaFreqQ7 = pitchFreqLogQ7 - (s.variableHpSmth1Q15 >> 8);
      if (deltaFreqQ7 < 0) deltaFreqQ7 = deltaFreqQ7 * 3;
      deltaFreqQ7 = silk_LIMIT(deltaFreqQ7, -51, 51);
      s.variableHpSmth1Q15 = silk_SMLAWB(s.variableHpSmth1Q15,
          silk_SMULBB(s.speechActivityQ8, deltaFreqQ7), 6554);
      s.variableHpSmth1Q15 = silk_LIMIT(
          s.variableHpSmth1Q15,
          silk_LSHIFT(silk_lin2log(60), 8),
          silk_LSHIFT(silk_lin2log(100), 8));
    }
  }
}
