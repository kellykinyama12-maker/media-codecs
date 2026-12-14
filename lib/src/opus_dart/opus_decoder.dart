// Pure-Dart port of the libopus Opus decoder layer (v1.5.2, FIXED_POINT,
// int16 API, no DRED / deep PLC): src/opus_decoder.c and the packet parsing
// helpers of src/opus.c.
//
// Copyright (c) 2010 Xiph.Org Foundation, Skype Limited.
// Written by Jean-Marc Valin and Koen Vos. BSD 3-clause licence:
// LICENSES/opus.txt.

import 'dart:typed_data';

import 'celt/celt_decoder.dart';
import 'celt/entcode.dart';
import 'celt/fixed.dart';
import 'celt/mathops.dart';
import 'silk/decoder.dart';

export 'celt/celt_decoder.dart'
    show
        opusOk,
        opusBadArg,
        opusBufferTooSmall,
        opusInternalError,
        opusInvalidPacket;

const int modeSilkOnly = 1000;
const int modeHybrid = 1001;
const int modeCeltOnly = 1002;

const int bandwidthNarrowband = 1101;
const int bandwidthMediumband = 1102;
const int bandwidthWideband = 1103;
const int bandwidthSuperwideband = 1104;
const int bandwidthFullband = 1105;

/// Result of [opusPacketParse].
class OpusPacketInfo {
  OpusPacketInfo(
    this.toc,
    this.count,
    this.sizes,
    this.payloadOffset,
    this.frameOffsets,
    this.packetOffset,
  );
  final int toc;
  final int count;
  final List<int> sizes;
  final int payloadOffset;
  final List<int> frameOffsets;
  final int packetOffset;
}

/// C `opus_packet_get_samples_per_frame`.
int opusPacketGetSamplesPerFrame(int toc, int fs) {
  if (toc & 0x80 != 0) {
    return (fs << ((toc >> 3) & 0x3)) ~/ 400;
  } else if ((toc & 0x60) == 0x60) {
    return toc & 0x08 != 0 ? fs ~/ 50 : fs ~/ 100;
  }
  final a = (toc >> 3) & 0x3;
  return a == 3 ? fs * 60 ~/ 1000 : (fs << a) ~/ 100;
}

/// C `opus_packet_get_mode`.
int opusPacketGetMode(int toc) {
  if (toc & 0x80 != 0) return modeCeltOnly;
  if ((toc & 0x60) == 0x60) return modeHybrid;
  return modeSilkOnly;
}

/// C `opus_packet_get_bandwidth`.
int opusPacketGetBandwidth(int toc) {
  if (toc & 0x80 != 0) {
    final bw = bandwidthMediumband + ((toc >> 5) & 0x3);
    return bw == bandwidthMediumband ? bandwidthNarrowband : bw;
  }
  if ((toc & 0x60) == 0x60) {
    return toc & 0x10 != 0 ? bandwidthFullband : bandwidthSuperwideband;
  }
  return bandwidthNarrowband + ((toc >> 5) & 0x3);
}

/// C `opus_packet_get_nb_channels`.
int opusPacketGetNbChannels(int toc) => toc & 0x4 != 0 ? 2 : 1;

/// C `opus_packet_get_nb_frames`.
int opusPacketGetNbFrames(Uint8List packet, int len) {
  if (len < 1) return opusBadArg;
  final count = packet[0] & 0x3;
  if (count == 0) return 1;
  if (count != 3) return 2;
  if (len < 2) return opusInvalidPacket;
  return packet[1] & 0x3F;
}

/// C `opus_packet_get_nb_samples`.
int opusPacketGetNbSamples(Uint8List packet, int len, int fs) {
  final count = opusPacketGetNbFrames(packet, len);
  if (count < 0) return count;
  final samples = count * opusPacketGetSamplesPerFrame(packet[0], fs);
  if (samples * 25 > fs * 3) return opusInvalidPacket;
  return samples;
}

/// C `opus_packet_has_lbrr`: whether [packet] carries SILK in-band FEC.
int opusPacketHasLbrr(Uint8List packet, int len) {
  final toc = packet[0];
  if (opusPacketGetMode(toc) == modeCeltOnly) return 0;
  final frameSize = opusPacketGetSamplesPerFrame(toc, 48000);
  final nbFrames = frameSize > 960 ? frameSize ~/ 960 : 1;
  final parsed = opusPacketParse(packet, 0, len);
  if (parsed is int) return parsed;
  final info = parsed as OpusPacketInfo;
  if (info.count <= 0) return info.count;
  final b = packet[info.frameOffsets[0]];
  var lbrr = (b >> (7 - nbFrames)) & 0x1;
  if (opusPacketGetNbChannels(toc) == 2) {
    lbrr |= (b >> (6 - 2 * nbFrames)) & 0x1;
  }
  return lbrr;
}

/// C `parse_size`: returns (bytes consumed, size) or (-1, -1).
(int, int) _parseSize(Uint8List data, int off, int len) {
  if (len < 1) return (-1, -1);
  if (data[off] < 252) return (1, data[off]);
  if (len < 2) return (-1, -1);
  return (2, 4 * data[off + 1] + data[off]);
}

/// C `opus_packet_parse_impl`. Returns the parsed info, or an error code
/// (negative int) for invalid packets.
Object opusPacketParse(
  Uint8List data,
  int off,
  int len, {
  bool selfDelimited = false,
}) {
  if (len < 0) return opusBadArg;
  if (len == 0) return opusInvalidPacket;
  final data0 = off;
  final framesize = opusPacketGetSamplesPerFrame(data[off], 48000);
  var cbr = false;
  final toc = data[off++];
  len--;
  var lastSize = len;
  var pad = 0;
  int count;
  final size = List<int>.filled(48, 0);
  switch (toc & 0x3) {
    case 0:
      count = 1;
    case 1:
      count = 2;
      cbr = true;
      if (!selfDelimited) {
        if (len & 0x1 != 0) return opusInvalidPacket;
        lastSize = len ~/ 2;
        size[0] = lastSize;
      }
    case 2:
      count = 2;
      final (bytes, s) = _parseSize(data, off, len);
      len -= bytes;
      if (s < 0 || s > len) return opusInvalidPacket;
      size[0] = s;
      off += bytes;
      lastSize = len - s;
    default:
      if (len < 1) return opusInvalidPacket;
      final ch = data[off++];
      count = ch & 0x3F;
      if (count <= 0 || framesize * count > 5760) return opusInvalidPacket;
      len--;
      if (ch & 0x40 != 0) {
        int p;
        do {
          if (len <= 0) return opusInvalidPacket;
          p = data[off++];
          len--;
          final tmp = p == 255 ? 254 : p;
          len -= tmp;
          pad += tmp;
        } while (p == 255);
      }
      if (len < 0) return opusInvalidPacket;
      cbr = ch & 0x80 == 0;
      if (!cbr) {
        lastSize = len;
        for (var i = 0; i < count - 1; i++) {
          final (bytes, s) = _parseSize(data, off, len);
          len -= bytes;
          if (s < 0 || s > len) return opusInvalidPacket;
          size[i] = s;
          off += bytes;
          lastSize -= bytes + s;
        }
        if (lastSize < 0) return opusInvalidPacket;
      } else if (!selfDelimited) {
        lastSize = len ~/ count;
        if (lastSize * count != len) return opusInvalidPacket;
        for (var i = 0; i < count - 1; i++) {
          size[i] = lastSize;
        }
      }
  }
  if (selfDelimited) {
    final (bytes, s) = _parseSize(data, off, len);
    len -= bytes;
    if (s < 0 || s > len) return opusInvalidPacket;
    size[count - 1] = s;
    off += bytes;
    if (cbr) {
      if (s * count > len) return opusInvalidPacket;
      for (var i = 0; i < count - 1; i++) {
        size[i] = s;
      }
    } else if (bytes + s > lastSize) {
      return opusInvalidPacket;
    }
  } else {
    if (lastSize > 1275) return opusInvalidPacket;
    size[count - 1] = lastSize;
  }
  final payloadOffset = off - data0;
  final frames = <int>[];
  for (var i = 0; i < count; i++) {
    frames.add(off);
    off += size[i];
  }
  return OpusPacketInfo(
    toc,
    count,
    size.sublist(0, count),
    payloadOffset,
    frames,
    pad + off - data0,
  );
}

/// C `struct OpusDecoder` with `opus_decode` (int16 output).
class OpusDecoderState {
  /// C `opus_decoder_init`. [fs]: 8000, 12000, 16000, 24000 or 48000;
  /// [channels]: 1 or 2.
  OpusDecoderState(this.fs, this.channels) : _celt = CeltDecoder(fs, channels) {
    if (![48000, 24000, 16000, 12000, 8000].contains(fs) ||
        (channels != 1 && channels != 2)) {
      throw ArgumentError('unsupported rate/channels: $fs / $channels');
    }
    _silk.init();
    _decControl
      ..apiSampleRate = fs
      ..nChannelsApi = channels;
    _celt.signalling = 0;
    _resetFields();
  }

  final int fs;
  final int channels;
  final SilkDecoder _silk = SilkDecoder();
  final CeltDecoder _celt;
  final SilkDecControl _decControl = SilkDecControl();

  /// Output gain in Q8 dB (C `OPUS_SET_GAIN`).
  int decodeGain = 0;
  int complexity = 0;

  int _streamChannels = 1;
  int _bandwidth = 0;
  int _mode = 0;
  int _prevMode = 0;
  int _frameSize = 0;
  int _prevRedundancy = 0;
  int _lastPacketDuration = 0;
  int _rangeFinal = 0;

  void _resetFields() {
    _streamChannels = channels;
    _bandwidth = _mode = _prevMode = _prevRedundancy = 0;
    _lastPacketDuration = _rangeFinal = 0;
    _frameSize = fs ~/ 400;
  }

  /// C `OPUS_RESET_STATE`.
  void reset() {
    _resetFields();
    _celt.reset();
    _silk.reset();
  }

  /// C `OPUS_GET_FINAL_RANGE`.
  int get finalRange => _rangeFinal;

  /// C `OPUS_GET_LAST_PACKET_DURATION`.
  int get lastPacketDuration => _lastPacketDuration;

  /// C `OPUS_GET_BANDWIDTH`.
  int get bandwidth => _bandwidth;

  /// C `OPUS_GET_PITCH`.
  int get pitch => _prevMode == modeCeltOnly
      ? _celt.postfilterPeriod
      : _decControl.prevPitchLag;

  /// C `OPUS_SET_PHASE_INVERSION_DISABLED`.
  set phaseInversionDisabled(bool v) => _celt.disableInv = v;

  static void _smoothFade(
    Int16List in1,
    int o1,
    Int16List in2,
    int o2,
    Int16List out,
    int oo,
    int overlap,
    int channels,
    List<int> window,
    int fs,
  ) {
    final inc = 48000 ~/ fs;
    for (var c = 0; c < channels; c++) {
      for (var i = 0; i < overlap; i++) {
        final w = MULT16_16_Q15(window[i * inc], window[i * inc]);
        out[oo + i * channels + c] =
            MAC16_16(
              MULT16_16(w, in2[o2 + i * channels + c]),
              q15One - w,
              in1[o1 + i * channels + c],
            ) >>
            15;
      }
    }
  }

  int _decodeFrame(
    Uint8List? data,
    int dataOff,
    int len,
    Int16List pcm,
    int pcmOff,
    int frameSize,
    bool decodeFec,
  ) {
    final f20 = fs ~/ 50;
    final f10 = f20 >> 1;
    final f5 = f10 >> 1;
    final f2_5 = f5 >> 1;
    if (frameSize < f2_5) return opusBufferTooSmall;
    frameSize = imin(frameSize, fs ~/ 25 * 3);
    if (len <= 1) {
      data = null;
      frameSize = imin(frameSize, _frameSize);
    }
    int audiosize, mode, bandwidth;
    EcDec? dec;
    if (data != null) {
      audiosize = _frameSize;
      mode = _mode;
      bandwidth = _bandwidth;
      dec = EcDec(data, len, dataOff);
    } else {
      audiosize = frameSize;
      mode = _prevRedundancy != 0 ? modeCeltOnly : _prevMode;
      bandwidth = 0;
      if (mode == 0) {
        pcm.fillRange(pcmOff, pcmOff + audiosize * channels, 0);
        return audiosize;
      }
      if (audiosize > f20) {
        do {
          final ret = _decodeFrame(
            null,
            0,
            0,
            pcm,
            pcmOff,
            imin(audiosize, f20),
            false,
          );
          if (ret < 0) return ret;
          pcmOff += ret * channels;
          audiosize -= ret;
        } while (audiosize > 0);
        return frameSize;
      } else if (audiosize < f20) {
        if (audiosize > f10) {
          audiosize = f10;
        } else if (mode != modeSilkOnly && audiosize > f5 && audiosize < f10) {
          audiosize = f5;
        }
      }
    }
    final celtAccum = mode != modeCeltOnly && frameSize >= f10;
    var transition = false;
    Int16List? pcmTransition;
    if (data != null &&
        _prevMode > 0 &&
        ((mode == modeCeltOnly &&
                _prevMode != modeCeltOnly &&
                _prevRedundancy == 0) ||
            (mode != modeCeltOnly && _prevMode == modeCeltOnly))) {
      transition = true;
    }
    if (transition && mode == modeCeltOnly) {
      pcmTransition = Int16List(f5 * channels);
      _decodeFrame(null, 0, 0, pcmTransition, 0, imin(f5, audiosize), false);
    }
    if (audiosize > frameSize) return opusBadArg;
    frameSize = audiosize;

    Int16List? pcmSilk;
    if (mode != modeCeltOnly && !celtAccum) {
      pcmSilk = Int16List(imax(f10, frameSize) * channels);
    }
    if (mode != modeCeltOnly) {
      final Int16List out = celtAccum ? pcm : pcmSilk!;
      var outOff = celtAccum ? pcmOff : 0;
      if (_prevMode == modeCeltOnly) _silk.reset();
      _decControl.payloadSizeMs = imax(10, 1000 * audiosize ~/ fs);
      if (data != null) {
        _decControl.nChannelsInternal = _streamChannels;
        if (mode == modeSilkOnly) {
          _decControl.internalSampleRate = switch (bandwidth) {
            bandwidthNarrowband => 8000,
            bandwidthMediumband => 12000,
            _ => 16000,
          };
        } else {
          _decControl.internalSampleRate = 16000;
        }
      }
      final lostFlag = data == null
          ? flagPacketLost
          : (decodeFec ? flagDecodeLbrr : flagDecodeNormal);
      var decodedSamples = 0;
      do {
        final first = decodedSamples == 0;
        var (silkRet, silkFrameSize) = _silk.decode(
          _decControl,
          lostFlag,
          first,
          dec,
          out,
          outOff,
        );
        if (silkRet != 0) {
          if (lostFlag != flagDecodeNormal) {
            silkFrameSize = frameSize;
            out.fillRange(outOff, outOff + frameSize * channels, 0);
          } else {
            return opusInternalError;
          }
        }
        outOff += silkFrameSize * channels;
        decodedSamples += silkFrameSize;
      } while (decodedSamples < frameSize);
    }

    var startBand = 0;
    var redundancy = false;
    var redundancyBytes = 0;
    var celtToSilk = false;
    if (!decodeFec &&
        mode != modeCeltOnly &&
        data != null &&
        dec!.tell() + 17 + 20 * (mode == modeHybrid ? 1 : 0) <= 8 * len) {
      if (mode == modeHybrid) {
        redundancy = dec.bitLogp(12) != 0;
      } else {
        redundancy = true;
      }
      if (redundancy) {
        celtToSilk = dec.bitLogp(1) != 0;
        redundancyBytes = mode == modeHybrid
            ? dec.uint(256) + 2
            : len - ((dec.tell() + 7) >> 3);
        len -= redundancyBytes;
        if (len * 8 < dec.tell()) {
          len = 0;
          redundancyBytes = 0;
          redundancy = false;
        }
        dec.storage -= redundancyBytes;
      }
    }
    if (mode != modeCeltOnly) startBand = 17;
    if (redundancy) transition = false;
    if (transition && mode != modeCeltOnly) {
      pcmTransition = Int16List(f5 * channels);
      _decodeFrame(null, 0, 0, pcmTransition, 0, imin(f5, audiosize), false);
    }
    if (bandwidth != 0) {
      _celt.end = switch (bandwidth) {
        bandwidthNarrowband => 13,
        bandwidthMediumband || bandwidthWideband => 17,
        bandwidthSuperwideband => 19,
        _ => 21,
      };
    }
    _celt.streamChannels = _streamChannels;
    Int16List? redundantAudio;
    if (redundancy) redundantAudio = Int16List(f5 * channels);
    var redundantRng = 0;
    if (redundancy && celtToSilk) {
      _celt.start = 0;
      _celt.decode(
        data,
        dataOff + len,
        redundancyBytes,
        redundantAudio!,
        0,
        f5,
      );
      redundantRng = _celt.rng;
    }
    _celt.start = startBand;
    var celtRet = 0;
    if (mode != modeSilkOnly) {
      final celtFrameSize = imin(f20, frameSize);
      if (mode != _prevMode && _prevMode > 0 && _prevRedundancy == 0) {
        _celt.reset();
      }
      celtRet = _celt.decode(
        decodeFec ? null : data,
        dataOff,
        len,
        pcm,
        pcmOff,
        celtFrameSize,
        dec: dec,
        accum: celtAccum,
      );
    } else {
      if (!celtAccum) {
        pcm.fillRange(pcmOff, pcmOff + frameSize * channels, 0);
      }
      if (_prevMode == modeHybrid &&
          !(redundancy && celtToSilk && _prevRedundancy != 0)) {
        _celt.start = 0;
        _celt.decode(
          Uint8List.fromList(const [0xFF, 0xFF]),
          0,
          2,
          pcm,
          pcmOff,
          f2_5,
          accum: celtAccum,
        );
      }
    }
    if (mode != modeCeltOnly && !celtAccum) {
      for (var i = 0; i < frameSize * channels; i++) {
        pcm[pcmOff + i] = SAT16(pcm[pcmOff + i] + pcmSilk![i]);
      }
    }
    final window = _celt.mode.window;
    if (redundancy && !celtToSilk) {
      _celt.reset();
      _celt.start = 0;
      _celt.decode(
        data,
        dataOff + len,
        redundancyBytes,
        redundantAudio!,
        0,
        f5,
      );
      redundantRng = _celt.rng;
      final o = pcmOff + channels * (frameSize - f2_5);
      _smoothFade(
        pcm,
        o,
        redundantAudio,
        channels * f2_5,
        pcm,
        o,
        f2_5,
        channels,
        window,
        fs,
      );
    }
    if (redundancy &&
        celtToSilk &&
        (_prevMode != modeSilkOnly || _prevRedundancy != 0)) {
      for (var c = 0; c < channels; c++) {
        for (var i = 0; i < f2_5; i++) {
          pcm[pcmOff + channels * i + c] = redundantAudio![channels * i + c];
        }
      }
      _smoothFade(
        redundantAudio!,
        channels * f2_5,
        pcm,
        pcmOff + channels * f2_5,
        pcm,
        pcmOff + channels * f2_5,
        f2_5,
        channels,
        window,
        fs,
      );
    }
    if (transition) {
      final pt = pcmTransition!;
      if (audiosize >= f5) {
        for (var i = 0; i < channels * f2_5; i++) {
          pcm[pcmOff + i] = pt[i];
        }
        _smoothFade(
          pt,
          channels * f2_5,
          pcm,
          pcmOff + channels * f2_5,
          pcm,
          pcmOff + channels * f2_5,
          f2_5,
          channels,
          window,
          fs,
        );
      } else {
        _smoothFade(
          pt,
          0,
          pcm,
          pcmOff,
          pcm,
          pcmOff,
          f2_5,
          channels,
          window,
          fs,
        );
      }
    }
    if (decodeGain != 0) {
      // QCONST16(6.48814081e-4f, 25) == 21771
      final gain = celtExp2(MULT16_16_P15(21771, decodeGain));
      for (var i = 0; i < frameSize * channels; i++) {
        final x = MULT16_32_P16(pcm[pcmOff + i], gain);
        pcm[pcmOff + i] = SATURATE(x, 32767);
      }
    }
    _rangeFinal = len <= 1 ? 0 : (dec!.rng ^ redundantRng);
    _prevMode = mode;
    _prevRedundancy = redundancy && !celtToSilk ? 1 : 0;
    return celtRet < 0 ? celtRet : audiosize;
  }

  /// C `opus_decode`: decodes [len] bytes of [data] (from [dataOff]) into
  /// [pcm] (interleaved, from [pcmOff]), which must hold [frameSize] samples
  /// per channel. A null [data] (or `len == 0`) conceals a lost packet;
  /// [decodeFec] decodes the in-band FEC copy of the previous packet.
  /// Returns samples per channel, or a negative error code.
  int decode(
    Uint8List? data,
    int dataOff,
    int len,
    Int16List pcm,
    int pcmOff,
    int frameSize, {
    bool decodeFec = false,
  }) {
    if (frameSize <= 0) return opusBadArg;
    if ((decodeFec || len == 0 || data == null) &&
        frameSize % (fs ~/ 400) != 0) {
      return opusBadArg;
    }
    if (len == 0 || data == null) {
      var pcmCount = 0;
      do {
        final ret = _decodeFrame(
          null,
          0,
          0,
          pcm,
          pcmOff + pcmCount * channels,
          frameSize - pcmCount,
          false,
        );
        if (ret < 0) return ret;
        pcmCount += ret;
      } while (pcmCount < frameSize);
      _lastPacketDuration = pcmCount;
      return pcmCount;
    } else if (len < 0) {
      return opusBadArg;
    }
    final toc = data[dataOff];
    final packetMode = opusPacketGetMode(toc);
    final packetBandwidth = opusPacketGetBandwidth(toc);
    final packetFrameSize = opusPacketGetSamplesPerFrame(toc, fs);
    final packetStreamChannels = opusPacketGetNbChannels(toc);
    final parsed = opusPacketParse(data, dataOff, len);
    if (parsed is int) return parsed;
    final info = parsed as OpusPacketInfo;
    var off = dataOff + info.payloadOffset;
    if (decodeFec) {
      if (frameSize < packetFrameSize ||
          packetMode == modeCeltOnly ||
          _mode == modeCeltOnly) {
        return decode(null, 0, 0, pcm, pcmOff, frameSize);
      }
      final durationCopy = _lastPacketDuration;
      if (frameSize - packetFrameSize != 0) {
        final ret = decode(
          null,
          0,
          0,
          pcm,
          pcmOff,
          frameSize - packetFrameSize,
        );
        if (ret < 0) {
          _lastPacketDuration = durationCopy;
          return ret;
        }
      }
      _mode = packetMode;
      _bandwidth = packetBandwidth;
      _frameSize = packetFrameSize;
      _streamChannels = packetStreamChannels;
      final ret = _decodeFrame(
        data,
        off,
        info.sizes[0],
        pcm,
        pcmOff + channels * (frameSize - packetFrameSize),
        packetFrameSize,
        true,
      );
      if (ret < 0) return ret;
      _lastPacketDuration = frameSize;
      return frameSize;
    }
    if (info.count * packetFrameSize > frameSize) return opusBufferTooSmall;
    _mode = packetMode;
    _bandwidth = packetBandwidth;
    _frameSize = packetFrameSize;
    _streamChannels = packetStreamChannels;
    var nbSamples = 0;
    for (var i = 0; i < info.count; i++) {
      final ret = _decodeFrame(
        data,
        off,
        info.sizes[i],
        pcm,
        pcmOff + nbSamples * channels,
        frameSize - nbSamples,
        false,
      );
      if (ret < 0) return ret;
      off += info.sizes[i];
      nbSamples += ret;
    }
    _lastPacketDuration = nbSamples;
    return nbSamples;
  }
}
