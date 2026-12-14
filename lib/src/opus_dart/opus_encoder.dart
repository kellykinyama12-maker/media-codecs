// Pure-Dart port of libopus src/opus_encoder.c and the parts of
// src/repacketizer.c it needs (v1.5.2, FIXED_POINT, DISABLE_FLOAT_API: no
// tonality analysis, no DRED, no multistream energy masking or LFE).
//
// Copyright (c) 2010-2011 Xiph.Org Foundation, Skype Limited.
// Written by Jean-Marc Valin and Koen Vos.
// BSD 3-clause licence: LICENSES/opus.txt.

import 'dart:typed_data';

import 'celt/celt_encoder.dart';
import 'celt/entcode.dart';
import 'celt/fixed.dart';
import 'celt/mathops.dart';
import 'opus_decoder.dart'
    show
        OpusPacketInfo,
        bandwidthFullband,
        bandwidthMediumband,
        bandwidthNarrowband,
        bandwidthSuperwideband,
        bandwidthWideband,
        modeCeltOnly,
        modeHybrid,
        modeSilkOnly,
        opusPacketGetNbFrames,
        opusPacketGetSamplesPerFrame,
        opusPacketParse;
import 'silk/enc_dsp.dart' show silkBiquadAltStride1, silkBiquadAltStride2;
import 'silk/encoder.dart';
import 'silk/sigproc.dart';

const int opusApplicationVoip = 2048;
const int opusApplicationAudio = 2049;
const int opusApplicationRestrictedLowdelay = 2051;
const int opusAuto = -1000;
const int opusSignalVoice = 3001;
const int opusSignalMusic = 3002;
const int opusFramesizeArg = 5000;
const int opusFramesize2_5Ms = 5001;
const int opusFramesize40Ms = 5005;
const int opusFramesize120Ms = 5009;

const int _opusOk = 0;
const int _opusBadArg = -1;
const int _opusBufferTooSmall = -2;
const int _opusInternalError = -3;
const int _opusInvalidPacket = -4;
const int _q15One = 32767;
const int _maxEncoderBuffer = 480;

const List<int> _monoVoiceBandwidthThresholds = [
  9000, 700, 9000, 700, 13500, 1000, 14000, 2000, //
];
const List<int> _monoMusicBandwidthThresholds = [
  9000, 700, 9000, 700, 11000, 1000, 12000, 2000, //
];
const List<int> _stereoVoiceBandwidthThresholds = [
  9000, 700, 9000, 700, 13500, 1000, 14000, 2000, //
];
const List<int> _stereoMusicBandwidthThresholds = [
  9000, 700, 9000, 700, 11000, 1000, 12000, 2000, //
];
const int _stereoVoiceThreshold = 19000;
const int _stereoMusicThreshold = 17000;
const List<List<int>> _modeThresholds = [
  [64000, 10000],
  [44000, 10000],
];
const List<int> _fecThresholds = [
  12000, 1000, 14000, 1000, 16000, 1000, 20000, 1000, 22000, 1000, //
];

int _genToc(int mode, int framerate, int bandwidth, int channels) {
  var period = 0;
  while (framerate < 400) {
    framerate <<= 1;
    period++;
  }
  int toc;
  if (mode == modeSilkOnly) {
    toc = (bandwidth - bandwidthNarrowband) << 5;
    toc |= (period - 2) << 3;
  } else if (mode == modeCeltOnly) {
    var tmp = bandwidth - bandwidthMediumband;
    if (tmp < 0) tmp = 0;
    toc = 0x80;
    toc |= tmp << 5;
    toc |= period << 3;
  } else {
    toc = 0x60;
    toc |= (bandwidth - bandwidthSuperwideband) << 4;
    toc |= (period - 2) << 3;
  }
  toc |= (channels == 2 ? 1 : 0) << 2;
  return toc & 0xFF;
}

/// C `frame_size_select`.
int opusFrameSizeSelect(int frameSize, int variableDuration, int fs) {
  int newSize;
  if (frameSize < fs ~/ 400) return -1;
  if (variableDuration == opusFramesizeArg) {
    newSize = frameSize;
  } else if (variableDuration >= opusFramesize2_5Ms &&
      variableDuration <= opusFramesize120Ms) {
    if (variableDuration <= opusFramesize40Ms) {
      newSize = (fs ~/ 400) << (variableDuration - opusFramesize2_5Ms);
    } else {
      newSize = (variableDuration - opusFramesize2_5Ms - 2) * fs ~/ 50;
    }
  } else {
    return -1;
  }
  if (newSize > frameSize) return -1;
  if (400 * newSize != fs &&
      200 * newSize != fs &&
      100 * newSize != fs &&
      50 * newSize != fs &&
      25 * newSize != fs &&
      50 * newSize != 3 * fs &&
      50 * newSize != 4 * fs &&
      50 * newSize != 5 * fs &&
      50 * newSize != 6 * fs) {
    return -1;
  }
  return newSize;
}

// ------------------------------------------------------------ repacketizer

int _encodeSize(int size, Uint8List data, int off) {
  if (size < 252) {
    data[off] = size;
    return 1;
  }
  data[off] = 252 + (size & 0x3);
  data[off + 1] = (size - data[off]) >> 2;
  return 2;
}

/// C `OpusRepacketizer` (without padding extensions, which this encoder
/// never produces).
class _Repacketizer {
  int toc = 0;
  int nbFrames = 0;
  int framesize = 0;
  final List<Uint8List> _frameBufs = [];
  final List<int> _frameOffs = [];
  final List<int> _len = [];

  /// C `opus_repacketizer_cat`.
  int cat(Uint8List data, int off, int len) {
    if (len < 1) return _opusInvalidPacket;
    if (nbFrames == 0) {
      toc = data[off];
      framesize = opusPacketGetSamplesPerFrame(data[off], 8000);
    } else if ((toc & 0xFC) != (data[off] & 0xFC)) {
      return _opusInvalidPacket;
    }
    final currNbFrames =
        opusPacketGetNbFrames(Uint8List.sublistView(data, off), len);
    if (currNbFrames < 1) return _opusInvalidPacket;
    if ((currNbFrames + nbFrames) * framesize > 960) return _opusInvalidPacket;
    final r = opusPacketParse(data, off, len);
    if (r is! OpusPacketInfo) return r as int;
    for (var i = 0; i < r.count; i++) {
      _frameBufs.add(data);
      _frameOffs.add(r.frameOffsets[i]);
      _len.add(r.sizes[i]);
    }
    nbFrames += r.count;
    return _opusOk;
  }

  /// C `opus_repacketizer_out_range_impl` (not self-delimited, no
  /// extensions).
  int outRange(int begin, int end, Uint8List data, int dOff, int maxlen,
      bool pad) {
    if (begin < 0 || begin >= end || end > nbFrames) return _opusBadArg;
    final count = end - begin;
    int lenAt(int i) => _len[begin + i];
    var totSize = 0;
    var ptr = dOff;
    if (count == 1) {
      totSize += lenAt(0) + 1;
      if (totSize > maxlen) return _opusBufferTooSmall;
      data[ptr++] = toc & 0xFC;
    } else if (count == 2) {
      if (lenAt(1) == lenAt(0)) {
        totSize += 2 * lenAt(0) + 1;
        if (totSize > maxlen) return _opusBufferTooSmall;
        data[ptr++] = (toc & 0xFC) | 0x1;
      } else {
        totSize += lenAt(0) + lenAt(1) + 2 + (lenAt(0) >= 252 ? 1 : 0);
        if (totSize > maxlen) return _opusBufferTooSmall;
        data[ptr++] = (toc & 0xFC) | 0x2;
        ptr += _encodeSize(lenAt(0), data, ptr);
      }
    }
    if (count > 2 || (pad && totSize < maxlen)) {
      ptr = dOff;
      totSize = 0;
      var vbr = false;
      for (var i = 1; i < count; i++) {
        if (lenAt(i) != lenAt(0)) {
          vbr = true;
          break;
        }
      }
      if (vbr) {
        totSize += 2;
        for (var i = 0; i < count - 1; i++) {
          totSize += 1 + (lenAt(i) >= 252 ? 1 : 0) + lenAt(i);
        }
        totSize += lenAt(count - 1);
        if (totSize > maxlen) return _opusBufferTooSmall;
        data[ptr++] = (toc & 0xFC) | 0x3;
        data[ptr++] = count | 0x80;
      } else {
        totSize += count * lenAt(0) + 2;
        if (totSize > maxlen) return _opusBufferTooSmall;
        data[ptr++] = (toc & 0xFC) | 0x3;
        data[ptr++] = count;
      }
      final padAmount = pad ? (maxlen - totSize) : 0;
      if (padAmount != 0) {
        data[dOff + 1] |= 0x40;
        final nb255s = (padAmount - 1) ~/ 255;
        if (totSize + nb255s + 1 > maxlen) return _opusBufferTooSmall;
        for (var i = 0; i < nb255s; i++) {
          data[ptr++] = 255;
        }
        data[ptr++] = padAmount - 255 * nb255s - 1;
        totSize += padAmount;
      }
      if (vbr) {
        for (var i = 0; i < count - 1; i++) {
          ptr += _encodeSize(lenAt(i), data, ptr);
        }
      }
    }
    for (var i = 0; i < count; i++) {
      final l = lenAt(i);
      final src = _frameBufs[begin + i];
      final so = _frameOffs[begin + i];
      // OPUS_MOVE: the source may overlap the destination.
      final tmp = Uint8List.fromList(Uint8List.sublistView(src, so, so + l));
      data.setRange(ptr, ptr + l, tmp);
      ptr += l;
    }
    if (pad) {
      while (ptr < dOff + maxlen) {
        data[ptr++] = 0;
      }
    }
    return totSize;
  }
}

/// C `opus_packet_pad`.
int opusPacketPad(Uint8List data, int off, int len, int newLen) {
  if (len < 1) return _opusBadArg;
  if (len == newLen) return _opusOk;
  if (len > newLen) return _opusBadArg;
  final copy = Uint8List.fromList(Uint8List.sublistView(data, off, off + len));
  final rp = _Repacketizer();
  var ret = rp.cat(copy, 0, len);
  if (ret != _opusOk) return ret;
  ret = rp.outRange(0, rp.nbFrames, data, off, newLen, true);
  return ret > 0 ? _opusOk : ret;
}

// ---------------------------------------------------------------- encoder

/// C `StereoWidthState`.
class _StereoWidthState {
  int xx = 0, xy = 0, yy = 0;
  int smoothedWidth = 0;
  int maxFollower = 0;
}

/// C `OpusEncoder`.
class OpusEncoderState {
  /// C `opus_encoder_init`.
  OpusEncoderState(this.fs, this.channels, this.application)
      : celt = CeltEncoder(fs, channels) {
    if (![48000, 24000, 16000, 12000, 8000].contains(fs) ||
        (channels != 1 && channels != 2) ||
        (application != opusApplicationVoip &&
            application != opusApplicationAudio &&
            application != opusApplicationRestrictedLowdelay)) {
      throw ArgumentError('invalid Opus encoder parameters');
    }
    silk.query(silkMode);
    silkMode
      ..nChannelsAPI = channels
      ..nChannelsInternal = channels
      ..apiSampleRate = fs
      ..maxInternalSampleRate = 16000
      ..minInternalSampleRate = 8000
      ..desiredInternalSampleRate = 16000
      ..payloadSizeMs = 20
      ..bitRate = 25000
      ..packetLossPercentage = 0
      ..complexity = 9
      ..useInBandFEC = 0
      ..useDTX = 0
      ..useCBR = 0
      ..reducedDependency = 0;
    celt.complexity = silkMode.complexity;
    bitrateBps = 3000 + fs * channels;
    encoderBuffer = fs ~/ 100;
    delayCompensation = fs ~/ 250;
    _resetVolatile();
  }

  final int fs;
  final int channels;
  int application;
  final CeltEncoder celt;
  SilkEncoder silk = SilkEncoder();
  final SilkEncControl silkMode = SilkEncControl();
  int delayCompensation = 0;
  int forceChannels = opusAuto;
  int signalType = opusAuto;
  int userBandwidth = opusAuto;
  int maxBandwidth = bandwidthFullband;
  int userForcedMode = opusAuto;
  int voiceRatio = -1;
  bool useVbr = true;
  bool vbrConstraint = true;
  int variableDuration = opusFramesizeArg;
  int bitrateBps = 0;
  int userBitrateBps = opusAuto;
  int lsbDepth = 24;
  int encoderBuffer = 0;
  bool useDtx = false;
  int fecConfig = 0;

  // ---- cleared by OPUS_RESET_STATE ----
  int streamChannels = 0;
  int hybridStereoWidthQ14 = 0;
  int variableHpSmth2Q15 = 0;
  int prevHbGain = 0;
  final Int32List _hpMem = Int32List(4);
  int mode = 0;
  int prevMode = 0;
  int prevChannels = 0;
  int prevFramesize = 0;
  int bandwidth = 0;
  int autoBandwidth = 0;
  int silkBwSwitch = 0;
  int first = 0;
  _StereoWidthState _widthMem = _StereoWidthState();
  final Int16List _delayBuffer = Int16List(_maxEncoderBuffer * 2);
  int nonfinalFrame = 0;

  /// C `OPUS_GET_FINAL_RANGE`.
  int rangeFinal = 0;

  void _resetVolatile() {
    _hpMem.fillRange(0, 4, 0);
    prevMode = prevChannels = prevFramesize = 0;
    autoBandwidth = silkBwSwitch = nonfinalFrame = 0;
    _widthMem = _StereoWidthState();
    _delayBuffer.fillRange(0, _delayBuffer.length, 0);
    rangeFinal = 0;
    streamChannels = channels;
    hybridStereoWidthQ14 = 1 << 14;
    prevHbGain = _q15One;
    first = 1;
    mode = modeHybrid;
    bandwidth = bandwidthFullband;
    variableHpSmth2Q15 = silk_LSHIFT(silk_lin2log(60), 8);
  }

  /// C `OPUS_RESET_STATE`.
  void reset() {
    celt.reset();
    silk = SilkEncoder();
    _resetVolatile();
  }

  /// C `OPUS_SET_BITRATE`.
  void setBitrate(int value) {
    if (value != opusAuto && value != opusBitrateMax) {
      if (value <= 0) throw ArgumentError.value(value, 'bitrate');
      if (value <= 500) {
        value = 500;
      } else if (value > 300000 * channels) {
        value = 300000 * channels;
      }
    }
    userBitrateBps = value;
  }

  /// C `OPUS_SET_MAX_BANDWIDTH`.
  void setMaxBandwidth(int value) {
    if (value < bandwidthNarrowband || value > bandwidthFullband) {
      throw ArgumentError.value(value, 'maxBandwidth');
    }
    maxBandwidth = value;
    silkMode.maxInternalSampleRate = _bwToRate(value);
  }

  /// C `OPUS_SET_BANDWIDTH`.
  void setBandwidth(int value) {
    if ((value < bandwidthNarrowband || value > bandwidthFullband) &&
        value != opusAuto) {
      throw ArgumentError.value(value, 'bandwidth');
    }
    userBandwidth = value;
    silkMode.maxInternalSampleRate = _bwToRate(value);
  }

  static int _bwToRate(int bw) => bw == bandwidthNarrowband
      ? 8000
      : bw == bandwidthMediumband
          ? 12000
          : 16000;

  /// C `OPUS_SET_COMPLEXITY`.
  set complexity(int value) {
    if (value < 0 || value > 10) throw ArgumentError.value(value);
    silkMode.complexity = value;
    celt.complexity = value;
  }

  int get complexity => silkMode.complexity;

  /// C `OPUS_SET_INBAND_FEC` (0, 1 or 2).
  set inbandFec(int value) {
    if (value < 0 || value > 2) throw ArgumentError.value(value);
    fecConfig = value;
    silkMode.useInBandFEC = value != 0 ? 1 : 0;
  }

  /// C `OPUS_SET_PACKET_LOSS_PERC`.
  set packetLossPerc(int value) {
    if (value < 0 || value > 100) throw ArgumentError.value(value);
    silkMode.packetLossPercentage = value;
    celt.lossRate = value;
  }

  /// C `OPUS_SET_VBR`.
  set vbr(bool value) {
    useVbr = value;
    silkMode.useCBR = value ? 0 : 1;
  }

  /// C `OPUS_SET_FORCE_CHANNELS`.
  set forcedChannels(int value) {
    if ((value < 1 || value > channels) && value != opusAuto) {
      throw ArgumentError.value(value);
    }
    forceChannels = value;
  }

  /// C `OPUS_SET_LSB_DEPTH`.
  set lsbDepthBits(int value) {
    if (value < 8 || value > 24) throw ArgumentError.value(value);
    lsbDepth = value;
  }

  /// C `OPUS_SET_FORCE_MODE`.
  set forcedMode(int value) {
    if ((value < modeSilkOnly || value > modeCeltOnly) && value != opusAuto) {
      throw ArgumentError.value(value);
    }
    userForcedMode = value;
  }

  /// C `OPUS_SET_PREDICTION_DISABLED`.
  set predictionDisabled(bool value) =>
      silkMode.reducedDependency = value ? 1 : 0;

  /// C `OPUS_SET_PHASE_INVERSION_DISABLED`.
  set phaseInversionDisabled(bool value) => celt.disableInv = value;

  /// C `OPUS_GET_LOOKAHEAD`.
  int get lookahead {
    var v = fs ~/ 400;
    if (application != opusApplicationRestrictedLowdelay) {
      v += delayCompensation;
    }
    return v;
  }

  /// C `OPUS_GET_IN_DTX` (SILK DTX only: CELT DTX needs the float
  /// analysis).
  bool get inDtx {
    if (silkMode.useDTX != 0 &&
        (prevMode == modeSilkOnly || prevMode == modeHybrid)) {
      for (var n = 0; n < silkMode.nChannelsInternal; n++) {
        if (silk.channels[n].noSpeechCounter < 10) return false;
      }
      return true;
    }
    return false;
  }

  void _celtSetBitrate(int value) {
    if (value <= 500 && value != opusBitrateMax) return;
    celt.setBitrate(value);
  }

  int _userBitrateToBitrate(int frameSize, int maxDataBytes) {
    if (frameSize == 0) frameSize = fs ~/ 400;
    if (userBitrateBps == opusAuto) {
      return 60 * fs ~/ frameSize + fs * channels;
    } else if (userBitrateBps == opusBitrateMax) {
      return maxDataBytes * 8 * fs ~/ frameSize;
    }
    return userBitrateBps;
  }

  /// C `compute_stereo_width`.
  int _computeStereoWidth(Int16List pcm, int pOff, int frameSize) {
    final mem = _widthMem;
    final frameRate = fs ~/ frameSize;
    final shortAlpha =
        s16(_q15One - MULT16_16(25, _q15One) ~/ imax(50, frameRate));
    var xx = 0, xy = 0, yy = 0;
    for (var i = 0; i < frameSize - 3; i += 4) {
      var pxx = 0, pxy = 0, pyy = 0;
      for (var k = 0; k < 4; k++) {
        final x = pcm[pOff + 2 * (i + k)];
        final y = pcm[pOff + 2 * (i + k) + 1];
        pxx += MULT16_16(x, x) >> 2;
        pxy += MULT16_16(x, y) >> 2;
        pyy += MULT16_16(y, y) >> 2;
      }
      xx += s32(pxx) >> 10;
      xy += s32(pxy) >> 10;
      yy += s32(pyy) >> 10;
    }
    xx = s32(xx);
    xy = s32(xy);
    yy = s32(yy);
    mem.xx = s32(mem.xx + MULT16_32_Q15(shortAlpha, s32(xx - mem.xx)));
    mem.xy = s32(mem.xy + MULT16_32_Q15(shortAlpha, s32(xy - mem.xy)));
    mem.yy = s32(mem.yy + MULT16_32_Q15(shortAlpha, s32(yy - mem.yy)));
    mem.xx = imax(0, mem.xx);
    mem.xy = imax(0, mem.xy);
    mem.yy = imax(0, mem.yy);
    if (imax(mem.xx, mem.yy) > 210) {
      final sqrtXx = s16(celtSqrt(mem.xx));
      final sqrtYy = s16(celtSqrt(mem.yy));
      final qrrtXx = s16(celtSqrt(sqrtXx));
      final qrrtYy = s16(celtSqrt(sqrtYy));
      mem.xy = imin(mem.xy, s32(sqrtXx * sqrtYy));
      final corr =
          s16(fracDiv32(mem.xy, 1 + MULT16_16(sqrtXx, sqrtYy)) >> 16);
      final ldiff = s16(MULT16_16(_q15One, (qrrtXx - qrrtYy).abs()) ~/
          (1 + qrrtXx + qrrtYy));
      final width = s16(MULT16_16_Q15(
          celtSqrt(1073741824 - MULT16_16(corr, corr)), ldiff));
      mem.smoothedWidth =
          s16(mem.smoothedWidth + (width - mem.smoothedWidth) ~/ frameRate);
      mem.maxFollower =
          s16(imax(mem.maxFollower - 655 ~/ frameRate, mem.smoothedWidth));
    }
    return s16(imin(_q15One, MULT16_16(20, mem.maxFollower)));
  }

  static int _decideFec(int useInBandFEC, int packetLossPerc, int lastFec,
      int mode, List<int> bandwidth, int rate) {
    if (useInBandFEC == 0 || packetLossPerc == 0 || mode == modeCeltOnly) {
      return 0;
    }
    final origBandwidth = bandwidth[0];
    for (;;) {
      var thres = _fecThresholds[2 * (bandwidth[0] - bandwidthNarrowband)];
      final hysteresis =
          _fecThresholds[2 * (bandwidth[0] - bandwidthNarrowband) + 1];
      if (lastFec == 1) thres -= hysteresis;
      if (lastFec == 0) thres += hysteresis;
      thres = silk_SMULWB(
          silk_MUL(thres, 125 - silk_min(packetLossPerc, 25)), 655);
      if (rate > thres) {
        return 1;
      } else if (packetLossPerc <= 5) {
        return 0;
      } else if (bandwidth[0] > bandwidthNarrowband) {
        bandwidth[0]--;
      } else {
        break;
      }
    }
    bandwidth[0] = origBandwidth;
    return 0;
  }

  static const List<List<int>> _rateTable = [
    [0, 0, 0, 0, 0],
    [12000, 10000, 10000, 11000, 11000],
    [16000, 13500, 13500, 15000, 15000],
    [20000, 16000, 16000, 18000, 18000],
    [24000, 18000, 18000, 21000, 21000],
    [32000, 22000, 22000, 28000, 28000],
    [64000, 38000, 38000, 50000, 50000],
  ];

  static int _computeSilkRateForHybrid(int rate, int bandwidth, int frame20ms,
      bool vbr, int fec, int channels) {
    rate ~/= channels;
    final entry = 1 + frame20ms + 2 * fec;
    final n = _rateTable.length;
    var i = 1;
    for (; i < n; i++) {
      if (_rateTable[i][0] > rate) break;
    }
    int silkRate;
    if (i == n) {
      silkRate = _rateTable[i - 1][entry];
      silkRate += (rate - _rateTable[i - 1][0]) ~/ 2;
    } else {
      final lo = _rateTable[i - 1][entry];
      final hi = _rateTable[i][entry];
      final x0 = _rateTable[i - 1][0];
      final x1 = _rateTable[i][0];
      silkRate = (lo * (x1 - rate) + hi * (rate - x0)) ~/ (x1 - x0);
    }
    if (!vbr) silkRate += 100;
    if (bandwidth == bandwidthSuperwideband) silkRate += 300;
    silkRate *= channels;
    if (channels == 2 && rate >= 12000) silkRate -= 1000;
    return silkRate;
  }

  static int _computeEquivRate(int bitrate, int channels, int frameRate,
      bool vbr, int mode, int complexity, int loss) {
    var equiv = bitrate;
    if (frameRate > 50) equiv -= (40 * channels + 20) * (frameRate - 50);
    if (!vbr) equiv -= equiv ~/ 12;
    equiv = equiv * (90 + complexity) ~/ 100;
    if (mode == modeSilkOnly || mode == modeHybrid) {
      if (complexity < 2) equiv = equiv * 4 ~/ 5;
      equiv -= equiv * loss ~/ (6 * loss + 10);
    } else if (mode == modeCeltOnly) {
      if (complexity < 5) equiv = equiv * 9 ~/ 10;
    } else {
      equiv -= equiv * loss ~/ (12 * loss + 20);
    }
    return equiv;
  }

  static int _computeRedundancyBytes(
      int maxDataBytes, int bitrateBps, int frameRate, int channels) {
    final baseBits = 40 * channels + 20;
    var redundancyRate = bitrateBps + baseBits * (200 - frameRate);
    redundancyRate = 3 * redundancyRate ~/ 2;
    var redundancyBytes = redundancyRate ~/ 1600;
    final availableBits = maxDataBytes * 8 - 2 * baseBits;
    final cap =
        (availableBits * 240 ~/ (240 + 48000 ~/ frameRate) + baseBits) ~/ 8;
    redundancyBytes = imin(redundancyBytes, cap);
    if (redundancyBytes > 4 + 8 * channels) {
      redundancyBytes = imin(257, redundancyBytes);
    } else {
      redundancyBytes = 0;
    }
    return redundancyBytes;
  }

  /// C `opus_encode`: encodes one frame of interleaved 16-bit [pcm] (from
  /// [pcmOff]) into [data] (at most [outDataBytes] bytes from [dataOff]).
  /// Returns the packet length or a negative error code.
  int encode(Int16List pcm, int pcmOff, int analysisFrameSize, Uint8List data,
      int dataOff, int outDataBytes) {
    final frameSize = opusFrameSizeSelect(analysisFrameSize, variableDuration, fs);
    return _encodeNative(pcm, pcmOff, frameSize, data, dataOff, outDataBytes, 16);
  }

  int _encodeNative(Int16List pcm, int pcmOff, int frameSize, Uint8List data,
      int dataOff, int outDataBytes, int lsbDepth) {
    var ret = 0;
    var prefill = 0;
    var redundancy = 0;
    var celtToSilk = 0;
    var toCelt = 0;
    var maxDataBytes = imin(1276, outDataBytes);
    var cbrBytes = -1;
    rangeFinal = 0;
    if (frameSize <= 0 || maxDataBytes <= 0) return _opusBadArg;
    if (maxDataBytes == 1 && fs == frameSize * 10) return _opusBufferTooSmall;
    lsbDepth = imin(lsbDepth, this.lsbDepth);
    voiceRatio = -1;
    final stereoWidth = channels == 2 && forceChannels != 1
        ? _computeStereoWidth(pcm, pcmOff, frameSize)
        : 0;
    bitrateBps = _userBitrateToBitrate(frameSize, maxDataBytes);
    var frameRate = fs ~/ frameSize;
    if (!useVbr) {
      final frameRate12 = 12 * fs ~/ frameSize;
      cbrBytes = imin((12 * bitrateBps ~/ 8 + frameRate12 ~/ 2) ~/ frameRate12,
          maxDataBytes);
      bitrateBps = cbrBytes * frameRate12 * 8 ~/ 12;
      maxDataBytes = imax(1, cbrBytes);
    }
    if (maxDataBytes < 3 ||
        bitrateBps < 3 * frameRate * 8 ||
        (frameRate < 50 &&
            (maxDataBytes * frameRate < 300 || bitrateBps < 2400))) {
      var tocmode = mode;
      var bw = bandwidth == 0 ? bandwidthNarrowband : bandwidth;
      var packetCode = 0;
      var numMultiframes = 0;
      if (tocmode == 0) tocmode = modeSilkOnly;
      if (frameRate > 100) tocmode = modeCeltOnly;
      if (frameRate == 25 && tocmode != modeSilkOnly) {
        frameRate = 50;
        packetCode = 1;
      }
      if (frameRate <= 16) {
        if (outDataBytes == 1 || (tocmode == modeSilkOnly && frameRate != 10)) {
          tocmode = modeSilkOnly;
          packetCode = frameRate <= 12 ? 1 : 0;
          frameRate = frameRate == 12 ? 25 : 16;
        } else {
          numMultiframes = 50 ~/ frameRate;
          frameRate = 50;
          packetCode = 3;
        }
      }
      if (tocmode == modeSilkOnly && bw > bandwidthWideband) {
        bw = bandwidthWideband;
      } else if (tocmode == modeCeltOnly && bw == bandwidthMediumband) {
        bw = bandwidthNarrowband;
      } else if (tocmode == modeHybrid && bw <= bandwidthSuperwideband) {
        bw = bandwidthSuperwideband;
      }
      data[dataOff] = _genToc(tocmode, frameRate, bw, streamChannels);
      data[dataOff] |= packetCode;
      ret = packetCode <= 1 ? 1 : 2;
      maxDataBytes = imax(maxDataBytes, ret);
      if (packetCode == 3) data[dataOff + 1] = numMultiframes;
      if (!useVbr) {
        ret = opusPacketPad(data, dataOff, ret, maxDataBytes);
        ret = ret == _opusOk ? maxDataBytes : _opusInternalError;
      }
      return ret;
    }
    final maxRate = frameRate * maxDataBytes * 8;
    var equivRate = _computeEquivRate(bitrateBps, channels, fs ~/ frameSize,
        useVbr, 0, silkMode.complexity, silkMode.packetLossPercentage);
    int voiceEst;
    if (signalType == opusSignalVoice) {
      voiceEst = 127;
    } else if (signalType == opusSignalMusic) {
      voiceEst = 0;
    } else if (voiceRatio >= 0) {
      voiceEst = voiceRatio * 327 >> 8;
      if (application == opusApplicationAudio) voiceEst = imin(voiceEst, 115);
    } else if (application == opusApplicationVoip) {
      voiceEst = 115;
    } else {
      voiceEst = 48;
    }
    if (forceChannels != opusAuto && channels == 2) {
      streamChannels = forceChannels;
    } else {
      if (channels == 2) {
        var stereoThreshold = _stereoMusicThreshold +
            ((voiceEst *
                    voiceEst *
                    (_stereoVoiceThreshold - _stereoMusicThreshold)) >>
                14);
        if (streamChannels == 2) {
          stereoThreshold -= 1000;
        } else {
          stereoThreshold += 1000;
        }
        streamChannels = equivRate > stereoThreshold ? 2 : 1;
      } else {
        streamChannels = channels;
      }
    }
    equivRate = _computeEquivRate(bitrateBps, streamChannels, fs ~/ frameSize,
        useVbr, 0, silkMode.complexity, silkMode.packetLossPercentage);
    silkMode.useDTX = useDtx ? 1 : 0;
    if (application == opusApplicationRestrictedLowdelay) {
      mode = modeCeltOnly;
    } else if (userForcedMode == opusAuto) {
      final modeVoice = MULT16_32_Q15(_q15One - stereoWidth, _modeThresholds[0][0]) +
          MULT16_32_Q15(stereoWidth, _modeThresholds[1][0]);
      final modeMusic = MULT16_32_Q15(_q15One - stereoWidth, _modeThresholds[1][1]) +
          MULT16_32_Q15(stereoWidth, _modeThresholds[1][1]);
      var threshold =
          modeMusic + ((voiceEst * voiceEst * (modeVoice - modeMusic)) >> 14);
      if (application == opusApplicationVoip) threshold += 8000;
      if (prevMode == modeCeltOnly) {
        threshold -= 4000;
      } else if (prevMode > 0) {
        threshold += 4000;
      }
      mode = equivRate >= threshold ? modeCeltOnly : modeSilkOnly;
      if (silkMode.useInBandFEC != 0 &&
          silkMode.packetLossPercentage > (128 - voiceEst) >> 4 &&
          (fecConfig != 2 || voiceEst > 25)) {
        mode = modeSilkOnly;
      }
      if (silkMode.useDTX != 0 && voiceEst > 100) mode = modeSilkOnly;
      if (maxDataBytes <
          (frameRate > 50 ? 9000 : 6000) * frameSize ~/ (fs * 8)) {
        mode = modeCeltOnly;
      }
    } else {
      mode = userForcedMode;
    }
    if (mode != modeCeltOnly && frameSize < fs ~/ 100) mode = modeCeltOnly;
    if (prevMode > 0 &&
        ((mode != modeCeltOnly && prevMode == modeCeltOnly) ||
            (mode == modeCeltOnly && prevMode != modeCeltOnly))) {
      redundancy = 1;
      celtToSilk = mode != modeCeltOnly ? 1 : 0;
      if (celtToSilk == 0) {
        if (frameSize >= fs ~/ 100) {
          mode = prevMode;
          toCelt = 1;
        } else {
          redundancy = 0;
        }
      }
    }
    if (streamChannels == 1 &&
        prevChannels == 2 &&
        silkMode.toMono == 0 &&
        mode != modeCeltOnly &&
        prevMode != modeCeltOnly) {
      silkMode.toMono = 1;
      streamChannels = 2;
    } else {
      silkMode.toMono = 0;
    }
    equivRate = _computeEquivRate(bitrateBps, streamChannels, fs ~/ frameSize,
        useVbr, mode, silkMode.complexity, silkMode.packetLossPercentage);
    if (mode != modeCeltOnly && prevMode == modeCeltOnly) {
      silk = SilkEncoder();
      prefill = 1;
    }
    if (mode == modeCeltOnly ||
        first != 0 ||
        silkMode.allowBandwidthSwitch != 0) {
      final List<int> voiceThresholds, musicThresholds;
      if (channels == 2 && forceChannels != 1) {
        voiceThresholds = _stereoVoiceBandwidthThresholds;
        musicThresholds = _stereoMusicBandwidthThresholds;
      } else {
        voiceThresholds = _monoVoiceBandwidthThresholds;
        musicThresholds = _monoMusicBandwidthThresholds;
      }
      final thresholds = List<int>.generate(
          8,
          (i) =>
              musicThresholds[i] +
              ((voiceEst * voiceEst * (voiceThresholds[i] - musicThresholds[i])) >>
                  14));
      var bw = bandwidthFullband;
      do {
        var threshold = thresholds[2 * (bw - bandwidthMediumband)];
        final hysteresis = thresholds[2 * (bw - bandwidthMediumband) + 1];
        if (first == 0) {
          if (autoBandwidth >= bw) {
            threshold -= hysteresis;
          } else {
            threshold += hysteresis;
          }
        }
        if (equivRate >= threshold) break;
      } while (--bw > bandwidthNarrowband);
      if (bw == bandwidthMediumband) bw = bandwidthWideband;
      bandwidth = autoBandwidth = bw;
      if (first == 0 &&
          mode != modeCeltOnly &&
          silkMode.inWBmodeWithoutVariableLP == 0 &&
          bandwidth > bandwidthWideband) {
        bandwidth = bandwidthWideband;
      }
    }
    if (bandwidth > maxBandwidth) bandwidth = maxBandwidth;
    if (userBandwidth != opusAuto) bandwidth = userBandwidth;
    if (mode != modeCeltOnly && maxRate < 15000) {
      bandwidth = imin(bandwidth, bandwidthWideband);
    }
    if (fs <= 24000 && bandwidth > bandwidthSuperwideband) {
      bandwidth = bandwidthSuperwideband;
    }
    if (fs <= 16000 && bandwidth > bandwidthWideband) {
      bandwidth = bandwidthWideband;
    }
    if (fs <= 12000 && bandwidth > bandwidthMediumband) {
      bandwidth = bandwidthMediumband;
    }
    if (fs <= 8000 && bandwidth > bandwidthNarrowband) {
      bandwidth = bandwidthNarrowband;
    }
    final bwRef = [bandwidth];
    silkMode.lbrrCoded = _decideFec(silkMode.useInBandFEC,
        silkMode.packetLossPercentage, silkMode.lbrrCoded, mode, bwRef,
        equivRate);
    bandwidth = bwRef[0];
    celt.lsbDepth = lsbDepth;
    if (mode == modeCeltOnly && bandwidth == bandwidthMediumband) {
      bandwidth = bandwidthWideband;
    }
    final currBandwidth = bandwidth;
    if (mode == modeSilkOnly && currBandwidth > bandwidthWideband) {
      mode = modeHybrid;
    }
    if (mode == modeHybrid && currBandwidth <= bandwidthWideband) {
      mode = modeSilkOnly;
    }
    if ((frameSize > fs ~/ 50 && mode != modeSilkOnly) ||
        frameSize > 3 * fs ~/ 50) {
      int encFrameSize;
      if (mode == modeSilkOnly) {
        if (frameSize == 2 * fs ~/ 25) {
          encFrameSize = fs ~/ 25;
        } else if (frameSize == 3 * fs ~/ 25) {
          encFrameSize = 3 * fs ~/ 50;
        } else {
          encFrameSize = fs ~/ 50;
        }
      } else {
        encFrameSize = fs ~/ 50;
      }
      final nbFrames = frameSize ~/ encFrameSize;
      final maxHeaderBytes = nbFrames == 2 ? 3 : (2 + (nbFrames - 1) * 2);
      int repacketizeLen;
      if (useVbr || userBitrateBps == opusBitrateMax) {
        repacketizeLen = outDataBytes;
      } else {
        repacketizeLen = imin(cbrBytes, outDataBytes);
      }
      final maxLenSum = nbFrames + repacketizeLen - maxHeaderBytes;
      final tmpData = Uint8List(maxLenSum);
      var currData = 0;
      final rp = _Repacketizer();
      final bakToMono = silkMode.toMono;
      if (bakToMono != 0) {
        forceChannels = 1;
      } else {
        prevChannels = streamChannels;
      }
      var totSize = 0;
      var dtxCount = 0;
      for (var i = 0; i < nbFrames; i++) {
        silkMode.toMono = 0;
        nonfinalFrame = i < nbFrames - 1 ? 1 : 0;
        final frameToCelt = toCelt != 0 && i == nbFrames - 1 ? 1 : 0;
        final frameRedundancy = redundancy != 0 &&
                (frameToCelt != 0 || (toCelt == 0 && i == 0))
            ? 1
            : 0;
        var currMax = imin(3 * bitrateBps ~/ (3 * 8 * fs ~/ encFrameSize),
            maxLenSum ~/ nbFrames);
        currMax = imin(maxLenSum - totSize, currMax);
        final tmpLen = _encodeFrameNative(
            pcm,
            pcmOff + i * (channels * encFrameSize),
            encFrameSize,
            tmpData,
            currData,
            currMax,
            frameRedundancy,
            celtToSilk,
            prefill,
            equivRate,
            frameToCelt);
        if (tmpLen < 0) return _opusInternalError;
        if (tmpLen == 1) dtxCount++;
        ret = rp.cat(tmpData, currData, tmpLen);
        if (ret < 0) return _opusInternalError;
        totSize += tmpLen;
        currData += tmpLen;
      }
      ret = rp.outRange(0, nbFrames, data, dataOff, repacketizeLen,
          !useVbr && dtxCount != nbFrames);
      if (ret < 0) ret = _opusInternalError;
      silkMode.toMono = bakToMono;
      return ret;
    }
    return _encodeFrameNative(pcm, pcmOff, frameSize, data, dataOff,
        maxDataBytes, redundancy, celtToSilk, prefill, equivRate, toCelt);
  }

  void _hpCutoff(Int16List inp, int inOff, int cutoffHz, Int16List out,
      int outOff, int len) {
    final fcQ19 = silk_SMULBB(2471, cutoffHz) ~/ (fs ~/ 1000);
    final rQ28 = (1 << 28) - silk_MUL(471, fcQ19);
    final bQ28 = Int32List.fromList([rQ28, silk_LSHIFT(-rQ28, 1), rQ28]);
    final rQ22 = rQ28 >> 6;
    final aQ28 = Int32List.fromList([
      silk_SMULWW(rQ22, silk_SMULWW(fcQ19, fcQ19) - 8388608),
      silk_SMULWW(rQ22, rQ22),
    ]);
    if (channels == 1) {
      silkBiquadAltStride1(inp, inOff, bQ28, aQ28, _hpMem, out, outOff, len);
    } else {
      silkBiquadAltStride2(inp, inOff, bQ28, aQ28, _hpMem, out, outOff, len);
    }
  }

  void _dcReject(Int16List inp, int inOff, int cutoffHz, Int16List out,
      int outOff, int len) {
    final shift = celtIlog2(fs ~/ (cutoffHz * 4));
    for (var c = 0; c < channels; c++) {
      for (var i = 0; i < len; i++) {
        final x = SHL32(inp[inOff + channels * i + c], 14);
        final y = s32(x - _hpMem[2 * c]);
        _hpMem[2 * c] = s32(_hpMem[2 * c] + PSHR32(s32(x - _hpMem[2 * c]), shift));
        out[outOff + channels * i + c] = SATURATE(PSHR32(y, 14), 32767);
      }
    }
  }

  void _stereoFade(Int16List buf, int g1, int g2, int overlap48,
      int frameSize, List<int> window) {
    final inc = 48000 ~/ fs;
    final overlap = overlap48 ~/ inc;
    g1 = _q15One - g1;
    g2 = _q15One - g2;
    var i = 0;
    for (; i < overlap; i++) {
      final w = MULT16_16_Q15(window[i * inc], window[i * inc]);
      final g = s16(SHR32(MAC16_16(MULT16_16(w, g2), _q15One - w, g1), 15));
      var diff = s16(HALF32(buf[i * channels] - buf[i * channels + 1]));
      diff = MULT16_16_Q15(g, diff);
      buf[i * channels] = buf[i * channels] - diff;
      buf[i * channels + 1] = buf[i * channels + 1] + diff;
    }
    for (; i < frameSize; i++) {
      var diff = s16(HALF32(buf[i * channels] - buf[i * channels + 1]));
      diff = MULT16_16_Q15(g2, diff);
      buf[i * channels] = buf[i * channels] - diff;
      buf[i * channels + 1] = buf[i * channels + 1] + diff;
    }
  }

  void _gainFade(Int16List buf, int off, int g1, int g2, int overlap48,
      int frameSize, List<int> window) {
    final inc = 48000 ~/ fs;
    final overlap = overlap48 ~/ inc;
    for (var i = 0; i < overlap; i++) {
      final w = MULT16_16_Q15(window[i * inc], window[i * inc]);
      final g = s16(SHR32(MAC16_16(MULT16_16(w, g2), _q15One - w, g1), 15));
      for (var c = 0; c < channels; c++) {
        buf[off + i * channels + c] =
            MULT16_16_Q15(g, buf[off + i * channels + c]);
      }
    }
    for (var c = 0; c < channels; c++) {
      for (var i = overlap; i < frameSize; i++) {
        buf[off + i * channels + c] =
            MULT16_16_Q15(g2, buf[off + i * channels + c]);
      }
    }
  }

  int _encodeFrameNative(
      Int16List pcm,
      int pcmOff,
      int frameSize,
      Uint8List data,
      int dataOff,
      int maxDataBytes,
      int redundancy,
      int celtToSilk,
      int prefill,
      int equivRate,
      int toCelt) {
    var ret = 0;
    var nBytes = 0;
    var startBand = 0;
    var redundancyBytes = 0;
    var redundantRng = 0;
    const activity = -1;
    final celtMode = celt.mode;
    rangeFinal = 0;
    var currBandwidth = bandwidth;
    final delayCompensation =
        application == opusApplicationRestrictedLowdelay ? 0 : this.delayCompensation;
    final totalBuffer = delayCompensation;
    final frameRate = fs ~/ frameSize;
    if (silkBwSwitch != 0) {
      redundancy = 1;
      celtToSilk = 1;
      silkBwSwitch = 0;
      prefill = 2;
    }
    if (mode == modeCeltOnly) redundancy = 0;
    if (redundancy != 0) {
      redundancyBytes = _computeRedundancyBytes(
          maxDataBytes, bitrateBps, frameRate, streamChannels);
      if (redundancyBytes == 0) redundancy = 0;
    }
    final bytesTarget = imin(maxDataBytes - redundancyBytes,
            bitrateBps * frameSize ~/ (fs * 8)) -
        1;
    final d = dataOff + 1;
    final enc = EcEnc(data, maxDataBytes - 1, d);
    final pcmBuf = Int16List((totalBuffer + frameSize) * channels);
    pcmBuf.setRange(0, totalBuffer * channels, _delayBuffer,
        (encoderBuffer - totalBuffer) * channels);
    final hpFreqSmth1 = mode == modeCeltOnly
        ? silk_LSHIFT(silk_lin2log(60), 8)
        : silk.channels[0].variableHpSmth1Q15;
    variableHpSmth2Q15 = silk_SMLAWB(
        variableHpSmth2Q15, hpFreqSmth1 - variableHpSmth2Q15, 983);
    final cutoffHz = silk_log2lin(variableHpSmth2Q15 >> 8);
    if (application == opusApplicationVoip) {
      _hpCutoff(pcm, pcmOff, cutoffHz, pcmBuf, totalBuffer * channels,
          frameSize);
    } else {
      _dcReject(pcm, pcmOff, 3, pcmBuf, totalBuffer * channels, frameSize);
    }
    var hbGain = _q15One;
    if (mode != modeCeltOnly) {
      final totalBitRate = 8 * bytesTarget * frameRate;
      if (mode == modeHybrid) {
        silkMode.bitRate = _computeSilkRateForHybrid(
            totalBitRate,
            currBandwidth,
            fs == 50 * frameSize ? 1 : 0,
            useVbr,
            silkMode.lbrrCoded,
            streamChannels);
        final celtRate = totalBitRate - silkMode.bitRate;
        hbGain = s16(_q15One - SHR32(celtExp2(s16(-celtRate)), 1));
      } else {
        silkMode.bitRate = totalBitRate;
      }
      silkMode
        ..payloadSizeMs = 1000 * frameSize ~/ fs
        ..nChannelsAPI = channels
        ..nChannelsInternal = streamChannels;
      if (currBandwidth == bandwidthNarrowband) {
        silkMode.desiredInternalSampleRate = 8000;
      } else if (currBandwidth == bandwidthMediumband) {
        silkMode.desiredInternalSampleRate = 12000;
      } else {
        silkMode.desiredInternalSampleRate = 16000;
      }
      silkMode.minInternalSampleRate = mode == modeHybrid ? 16000 : 8000;
      silkMode.maxInternalSampleRate = 16000;
      if (mode == modeSilkOnly) {
        var effectiveMaxRate = frameRate * maxDataBytes * 8;
        if (frameRate > 50) effectiveMaxRate = effectiveMaxRate * 2 ~/ 3;
        if (effectiveMaxRate < 8000) {
          silkMode.maxInternalSampleRate = 12000;
          silkMode.desiredInternalSampleRate =
              imin(12000, silkMode.desiredInternalSampleRate);
        }
        if (effectiveMaxRate < 7000) {
          silkMode.maxInternalSampleRate = 8000;
          silkMode.desiredInternalSampleRate =
              imin(8000, silkMode.desiredInternalSampleRate);
        }
      }
      silkMode.useCBR = useVbr ? 0 : 1;
      silkMode.maxBits = (maxDataBytes - 1) * 8;
      if (redundancy != 0 && redundancyBytes >= 2) {
        silkMode.maxBits -= redundancyBytes * 8 + 1;
        if (mode == modeHybrid) silkMode.maxBits -= 20;
      }
      if (silkMode.useCBR != 0) {
        if (mode == modeHybrid) {
          final otherBits = s16(imax(
              0, silkMode.maxBits - silkMode.bitRate * frameSize ~/ fs));
          silkMode.maxBits = imax(0, silkMode.maxBits - otherBits * 3 ~/ 4);
          silkMode.useCBR = 0;
        }
      } else {
        if (mode == modeHybrid) {
          final maxBitRate = _computeSilkRateForHybrid(
              silkMode.maxBits * fs ~/ frameSize,
              currBandwidth,
              fs == 50 * frameSize ? 1 : 0,
              useVbr,
              silkMode.lbrrCoded,
              streamChannels);
          silkMode.maxBits = maxBitRate * frameSize ~/ fs;
        }
      }
      if (prefill != 0) {
        final prefillOffset =
            channels * (encoderBuffer - this.delayCompensation - fs ~/ 400);
        _gainFade(_delayBuffer, prefillOffset, 0, _q15One, celtMode.overlap,
            fs ~/ 400, celtMode.window);
        _delayBuffer.fillRange(0, prefillOffset, 0);
        silk.encode(silkMode, _delayBuffer, 0, encoderBuffer,
            EcEnc(Uint8List(1), 0), prefill, activity);
        silkMode.opusCanSwitch = 0;
      }
      final int err;
      (err, nBytes) = silk.encode(silkMode, pcmBuf, totalBuffer * channels,
          frameSize, enc, 0, activity);
      if (err != 0) return _opusInternalError;
      if (mode == modeSilkOnly) {
        if (silkMode.internalSampleRate == 8000) {
          currBandwidth = bandwidthNarrowband;
        } else if (silkMode.internalSampleRate == 12000) {
          currBandwidth = bandwidthMediumband;
        } else if (silkMode.internalSampleRate == 16000) {
          currBandwidth = bandwidthWideband;
        }
      }
      silkMode.opusCanSwitch =
          silkMode.switchReady != 0 && nonfinalFrame == 0 ? 1 : 0;
      if (nBytes == 0) {
        rangeFinal = 0;
        data[dataOff] =
            _genToc(mode, fs ~/ frameSize, currBandwidth, streamChannels);
        return 1;
      }
      if (silkMode.opusCanSwitch != 0) {
        redundancyBytes = _computeRedundancyBytes(
            maxDataBytes, bitrateBps, frameRate, streamChannels);
        redundancy = redundancyBytes != 0 ? 1 : 0;
        celtToSilk = 0;
        silkBwSwitch = 1;
      }
    }
    {
      var endband = 21;
      if (currBandwidth == bandwidthNarrowband) {
        endband = 13;
      } else if (currBandwidth == bandwidthMediumband ||
          currBandwidth == bandwidthWideband) {
        endband = 17;
      } else if (currBandwidth == bandwidthSuperwideband) {
        endband = 19;
      }
      celt.end = endband;
      celt.streamChannels = streamChannels;
    }
    celt.setBitrate(opusBitrateMax);
    if (mode != modeSilkOnly) {
      celt.prediction = silkMode.reducedDependency != 0 ? 0 : 2;
    }
    final tmpPrefill = Int16List(channels * fs ~/ 400);
    if (mode != modeSilkOnly && mode != prevMode && prevMode > 0) {
      tmpPrefill.setRange(0, channels * fs ~/ 400, _delayBuffer,
          (encoderBuffer - totalBuffer - fs ~/ 400) * channels);
    }
    if (channels * (encoderBuffer - (frameSize + totalBuffer)) > 0) {
      _delayBuffer.setRange(
          0,
          channels * (encoderBuffer - frameSize - totalBuffer),
          _delayBuffer,
          channels * frameSize);
      _delayBuffer.setRange(
          channels * (encoderBuffer - frameSize - totalBuffer),
          channels * encoderBuffer,
          pcmBuf);
    } else {
      _delayBuffer.setRange(0, encoderBuffer * channels, pcmBuf,
          (frameSize + totalBuffer - encoderBuffer) * channels);
    }
    if (prevHbGain < _q15One || hbGain < _q15One) {
      _gainFade(pcmBuf, 0, prevHbGain, hbGain, celtMode.overlap, frameSize,
          celtMode.window);
    }
    prevHbGain = hbGain;
    if (mode != modeHybrid || streamChannels == 1) {
      if (equivRate > 32000) {
        silkMode.stereoWidthQ14 = 16384;
      } else if (equivRate < 16000) {
        silkMode.stereoWidthQ14 = 0;
      } else {
        silkMode.stereoWidthQ14 =
            16384 - 2048 * (32000 - equivRate) ~/ (equivRate - 14000);
      }
    }
    if (channels == 2) {
      if (hybridStereoWidthQ14 < (1 << 14) ||
          silkMode.stereoWidthQ14 < (1 << 14)) {
        var g1 = hybridStereoWidthQ14;
        var g2 = s16(silkMode.stereoWidthQ14);
        g1 = g1 == 16384 ? _q15One : SHL16(g1, 1);
        g2 = g2 == 16384 ? _q15One : SHL16(g2, 1);
        _stereoFade(pcmBuf, g1, g2, celtMode.overlap, frameSize,
            celtMode.window);
        hybridStereoWidthQ14 = s16(silkMode.stereoWidthQ14);
      }
    }
    if (mode != modeCeltOnly &&
        enc.tell() + 17 + 20 * (mode == modeHybrid ? 1 : 0) <=
            8 * (maxDataBytes - 1)) {
      if (mode == modeHybrid) enc.bitLogp(redundancy, 12);
      if (redundancy != 0) {
        enc.bitLogp(celtToSilk, 1);
        int maxRedundancy;
        if (mode == modeHybrid) {
          maxRedundancy = (maxDataBytes - 1) - ((enc.tell() + 8 + 3 + 7) >> 3);
        } else {
          maxRedundancy = (maxDataBytes - 1) - ((enc.tell() + 7) >> 3);
        }
        redundancyBytes = imin(maxRedundancy, redundancyBytes);
        redundancyBytes = imin(257, imax(2, redundancyBytes));
        if (mode == modeHybrid) enc.uint(redundancyBytes - 2, 256);
      }
    } else {
      redundancy = 0;
    }
    if (redundancy == 0) {
      silkBwSwitch = 0;
      redundancyBytes = 0;
    }
    if (mode != modeCeltOnly) startBand = 17;
    int nbComprBytes;
    if (mode == modeSilkOnly) {
      ret = (enc.tell() + 7) >> 3;
      enc.done();
      nbComprBytes = ret;
    } else {
      nbComprBytes = (maxDataBytes - 1) - redundancyBytes;
      enc.shrink(nbComprBytes);
    }
    if (mode == modeHybrid) {
      celt
        ..silkSignalType = silkMode.signalType
        ..silkOffset = silkMode.offset;
    }
    if (redundancy != 0 && celtToSilk != 0) {
      celt
        ..start = 0
        ..vbr = false;
      celt.setBitrate(opusBitrateMax);
      final err = celt.encode(pcmBuf, 0, fs ~/ 200, data, d + nbComprBytes,
          redundancyBytes);
      if (err < 0) return _opusInternalError;
      redundantRng = celt.rng;
      celt.reset();
    }
    celt.start = startBand;
    if (mode != modeSilkOnly) {
      celt.vbr = useVbr;
      if (mode == modeHybrid) {
        if (useVbr) {
          _celtSetBitrate(bitrateBps - silkMode.bitRate);
          celt.constrainedVbr = false;
        }
      } else {
        if (useVbr) {
          celt
            ..vbr = true
            ..constrainedVbr = vbrConstraint;
          _celtSetBitrate(bitrateBps);
        }
      }
      if (mode != prevMode && prevMode > 0) {
        celt.reset();
        celt.encode(tmpPrefill, 0, fs ~/ 400, Uint8List(2), 0, 2);
        celt.prediction = 0;
      }
      if (enc.tell() <= 8 * nbComprBytes) {
        ret = celt.encode(pcmBuf, 0, frameSize, data, d, nbComprBytes,
            enc: enc);
        if (ret < 0) return _opusInternalError;
        if (redundancy != 0 &&
            celtToSilk != 0 &&
            mode == modeHybrid &&
            nbComprBytes != ret) {
          final tmp = Uint8List.fromList(Uint8List.sublistView(
              data, d + nbComprBytes, d + nbComprBytes + redundancyBytes));
          data.setRange(d + ret, d + ret + redundancyBytes, tmp);
          nbComprBytes = ret + redundancyBytes;
        }
      }
    }
    if (redundancy != 0 && celtToSilk == 0) {
      final n2 = fs ~/ 200;
      final n4 = fs ~/ 400;
      celt.reset();
      celt
        ..start = 0
        ..prediction = 0
        ..vbr = false;
      celt.setBitrate(opusBitrateMax);
      if (mode == modeHybrid) {
        nbComprBytes = ret;
        enc.shrink(nbComprBytes);
      }
      celt.encode(pcmBuf, channels * (frameSize - n2 - n4), n4, Uint8List(2),
          0, 2);
      final err = celt.encode(pcmBuf, channels * (frameSize - n2), n2, data,
          d + nbComprBytes, redundancyBytes);
      if (err < 0) return _opusInternalError;
      redundantRng = celt.rng;
    }
    data[dataOff] =
        _genToc(mode, fs ~/ frameSize, currBandwidth, streamChannels);
    rangeFinal = enc.rng ^ redundantRng;
    prevMode = toCelt != 0 ? modeCeltOnly : mode;
    prevChannels = streamChannels;
    prevFramesize = frameSize;
    first = 0;
    if (enc.tell() > (maxDataBytes - 1) * 8) {
      if (maxDataBytes < 2) return _opusBufferTooSmall;
      data[dataOff + 1] = 0;
      ret = 1;
      rangeFinal = 0;
    } else if (mode == modeSilkOnly && redundancy == 0) {
      while (ret > 2 && data[dataOff + ret] == 0) {
        ret--;
      }
    }
    ret += 1 + redundancyBytes;
    if (!useVbr) {
      if (opusPacketPad(data, dataOff, ret, maxDataBytes) != _opusOk) {
        return _opusInternalError;
      }
      ret = maxDataBytes;
    }
    return ret;
  }
}
