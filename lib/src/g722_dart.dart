// Pure-Dart ITU-T G.722 wideband audio codec.
//
// A straight port of the native `g722.cc` sub-band ADPCM implementation, bit
// identical to it (verified by cross-check tests). Use this where the native
// shim is unavailable or undesirable; prefer the native [G722Encoder] /
// [G722Decoder] for speed. Operates on 16 kHz 16-bit PCM, one byte per two
// input samples at 64 kbps (56/48 kbps also supported).

import 'dart:typed_data';

// --- Quantization / scaling tables (ITU-T G.722) -----------------------------

const List<int> _qmfFwd = [
  3, -11, 12, 32, -210, 951, 3876, -805, 362, -156, 53, -11, //
];
const List<int> _qmfRev = [
  -11, 53, -156, 362, -805, 3876, 951, -210, 32, 12, -11, 3, //
];
const List<int> _qm2 = [-7408, -1616, 7408, 1616];
const List<int> _qm4 = [
  0, -20456, -12896, -8968, -6288, -4240, -2584, -1200, //
  20456, 12896, 8968, 6288, 4240, 2584, 1200, 0,
];
const List<int> _qm5 = [
  -280, -280, -23352, -17560, -14120, -11664, -9752, -8184, //
  -6864, -5712, -4696, -3784, -2960, -2208, -1520, -880,
  23352, 17560, 14120, 11664, 9752, 8184, 6864, 5712,
  4696, 3784, 2960, 2208, 1520, 880, 280, -280,
];
const List<int> _qm6 = [
  -136, -136, -136, -136, -24808, -21904, -19008, -16704, //
  -14984, -13512, -12280, -11192, -10232, -9360, -8576, -7856,
  -7192, -6576, -6000, -5456, -4944, -4464, -4008, -3576,
  -3168, -2776, -2400, -2032, -1688, -1360, -1040, -728,
  24808, 21904, 19008, 16704, 14984, 13512, 12280, 11192,
  10232, 9360, 8576, 7856, 7192, 6576, 6000, 5456,
  4944, 4464, 4008, 3576, 3168, 2776, 2400, 2032,
  1688, 1360, 1040, 728, 432, 136, -432, -136,
];
const List<int> _q6 = [
  0, 35, 72, 110, 150, 190, 233, 276, 323, 370, 422, //
  473, 530, 587, 650, 714, 786, 858, 940, 1023, 1121, 1219,
  1339, 1458, 1612, 1765, 1980, 2195, 2557, 2919, 0, 0,
];
const List<int> _iln = [
  0, 63, 62, 31, 30, 29, 28, 27, 26, 25, 24, 23, 22, 21, 20, 19, //
  18, 17, 16, 15, 14, 13, 12, 11, 10, 9, 8, 7, 6, 5, 4, 0,
];
const List<int> _ilp = [
  0, 61, 60, 59, 58, 57, 56, 55, 54, 53, 52, 51, 50, 49, 48, 47, //
  46, 45, 44, 43, 42, 41, 40, 39, 38, 37, 36, 35, 34, 33, 32, 0,
];
const List<int> _ihn = [0, 1, 0];
const List<int> _ihp = [0, 3, 2];
const List<int> _wl = [-60, -30, 58, 172, 334, 538, 1198, 3042];
const List<int> _rl42 = [0, 7, 6, 5, 4, 3, 2, 1, 7, 6, 5, 4, 3, 2, 1, 0];
const List<int> _wh = [0, -214, 798];
const List<int> _rh2 = [2, 1, 2, 1];
const List<int> _ilb = [
  2048, 2093, 2139, 2186, 2233, 2282, 2332, 2383, 2435, 2489, 2543, //
  2599, 2656, 2714, 2774, 2834, 2896, 2960, 3025, 3091, 3158, 3228,
  3298, 3371, 3444, 3520, 3597, 3676, 3756, 3838, 3922, 4008,
];

// --- Saturating 16-bit arithmetic (Dart int is 64-bit, so clamp explicitly) --

int _saturate16(int v) {
  if (v > 32767) return 32767;
  if (v < -32768) return -32768;
  return v;
}

int _saturate15(int v) {
  if (v > 16383) return 16383;
  if (v < -16384) return -16384;
  return v;
}

int _satAdd16(int a, int b) => _saturate16(a + b);

int _satSub16(int a, int b) => _saturate16(a - b);

/// Per-band adaptive predictor state.
class _Band {
  int nb = 0;
  int det = 0;
  int s = 0;
  int sz = 0;
  int r = 0;
  final List<int> p = [0, 0];
  final List<int> a = [0, 0];
  final List<int> b = [0, 0, 0, 0, 0, 0];
  final List<int> d = [0, 0, 0, 0, 0, 0, 0];
}

/// Dot product over a 12-tap circular buffer starting at [pos].
int _circularDot(List<int> buf, List<int> coef, int pos) {
  var sum = 0;
  for (var i = 0; i < 12; i++) {
    sum += buf[pos] * coef[i];
    if (++pos >= 12) pos = 0;
  }
  return sum;
}

/// Adaptive predictor update, shared by both sub-bands and both directions.
void _block4(_Band s, int dx) {
  // RECONS / PARREC
  final r = _satAdd16(s.s, dx);
  final p = _satAdd16(s.sz, dx);

  // UPPOL2
  var wd1 = _saturate16(s.a[0] << 2);
  var wd32 = ((p ^ s.p[0]) & 0x8000) != 0 ? wd1 : -wd1;
  if (wd32 > 32767) wd32 = 32767;
  var wd3 = _saturate16((((p ^ s.p[1]) & 0x8000) != 0 ? -128 : 128) +
      (wd32 >> 7) +
      ((s.a[1] * 32512) >> 15));
  if (wd3 > 12288) {
    wd3 = 12288;
  } else if (wd3 < -12288) {
    wd3 = -12288;
  }
  final ap1 = wd3;

  // UPPOL1
  wd1 = ((p ^ s.p[0]) & 0x8000) != 0 ? -192 : 192;
  var wd2 = (s.a[0] * 32640) >> 15;
  var ap0 = _satAdd16(wd1, wd2);
  wd3 = _satSub16(15360, ap1);
  if (ap0 > wd3) {
    ap0 = wd3;
  } else if (ap0 < -wd3) {
    ap0 = -wd3;
  }

  // FILTEP
  wd1 = _satAdd16(r, r);
  wd1 = (ap0 * wd1) >> 15;
  wd2 = _satAdd16(s.r, s.r);
  wd2 = (ap1 * wd2) >> 15;
  final sp = _satAdd16(wd1, wd2);
  s.r = r;
  s.a[1] = ap1;
  s.a[0] = ap0;
  s.p[1] = s.p[0];
  s.p[0] = p;

  // UPZERO / DELAYA / FILTEZ
  wd1 = (dx == 0) ? 0 : 128;
  s.d[0] = dx;
  var sz = 0;
  for (var i = 5; i >= 0; i--) {
    wd2 = ((s.d[i + 1] ^ dx) & 0x8000) != 0 ? -wd1 : wd1;
    wd3 = (s.b[i] * 32640) >> 15;
    s.b[i] = _satAdd16(wd2, wd3);
    wd3 = _satAdd16(s.d[i], s.d[i]);
    sz += (s.b[i] * wd3) >> 15;
    s.d[i + 1] = s.d[i];
  }
  s.sz = _saturate16(sz);

  // PREDIC
  s.s = _satAdd16(sp, s.sz);
}

int _bitsForBitrate(int bitrate) {
  if (bitrate == 48000) return 6;
  if (bitrate == 56000) return 7;
  return 8; // 64000 (default)
}

/// Pure-Dart G.722 encoder (16 kHz PCM16 in, 64/56/48 kbps out).
class G722EncoderDart {
  /// [sampleRate] must be 16000; [bitrate] is 64000 (default), 56000 or 48000.
  G722EncoderDart({int sampleRate = 16000, int bitrate = 64000})
      : _bitsPerSample = _bitsForBitrate(bitrate) {
    if (sampleRate != 16000) {
      throw ArgumentError('G.722 requires a 16000 Hz sample rate');
    }
    _band[0].det = 32;
    _band[1].det = 8;
  }

  final int _bitsPerSample;
  final List<int> _x = List<int>.filled(12, 0);
  final List<int> _y = List<int>.filled(12, 0);
  int _ptr = 0;
  final List<_Band> _band = [_Band(), _Band()];
  bool _closed = false;

  /// Encodes [pcm] (an even number of 16 kHz PCM16 samples) into G.722 bytes.
  Uint8List encode(Int16List pcm) {
    if (_closed) throw StateError('G722EncoderDart is closed');
    if (pcm.length.isOdd) {
      throw ArgumentError('G.722 requires an even number of samples');
    }
    final out = Uint8List(pcm.length ~/ 2);
    var bytes = 0;
    for (var j = 0; j + 1 < pcm.length;) {
      // Transmit QMF: split into low/high 8 kHz sub-bands.
      _x[_ptr] = pcm[j++];
      _y[_ptr] = pcm[j++];
      if (++_ptr >= 12) _ptr = 0;
      final sumodd = _circularDot(_x, _qmfFwd, _ptr);
      final sumeven = _circularDot(_y, _qmfRev, _ptr);
      final xlow = _as16((sumeven + sumodd) >> 14);
      final xhigh = _as16((sumeven - sumodd) >> 14);

      // Low sub-band ADPCM.
      final el = _satSub16(xlow, _band[0].s);
      var wd = (el >= 0) ? el : ~el;
      var i = 1;
      for (; i < 30; i++) {
        final wd1 = (_q6[i] * _band[0].det) >> 12;
        if (wd < wd1) break;
      }
      final ilow = (el < 0) ? _iln[i] : _ilp[i];

      final ril = ilow >> 2;
      var wd2 = _qm4[ril];
      final dlow = _as16((_band[0].det * wd2) >> 15);

      final il4 = _rl42[ril];
      wd = (_band[0].nb * 127) >> 7;
      _band[0].nb = _as16(wd + _wl[il4]);
      if (_band[0].nb < 0) {
        _band[0].nb = 0;
      } else if (_band[0].nb > 18432) {
        _band[0].nb = 18432;
      }
      var wd1 = (_band[0].nb >> 6) & 31;
      wd2 = 8 - (_band[0].nb >> 11);
      var wd3 = (wd2 < 0) ? (_ilb[wd1] << -wd2) : (_ilb[wd1] >> wd2);
      _band[0].det = _as16(wd3 << 2);
      _block4(_band[0], dlow);

      // High sub-band ADPCM.
      final eh = _satSub16(xhigh, _band[1].s);
      wd = (eh >= 0) ? eh : ~eh;
      wd1 = (564 * _band[1].det) >> 12;
      final mih = (wd >= wd1) ? 2 : 1;
      final ihigh = (eh < 0) ? _ihn[mih] : _ihp[mih];

      wd2 = _qm2[ihigh];
      final dhigh = _as16((_band[1].det * wd2) >> 15);

      final ih2 = _rh2[ihigh];
      wd = (_band[1].nb * 127) >> 7;
      _band[1].nb = _as16(wd + _wh[ih2]);
      if (_band[1].nb < 0) {
        _band[1].nb = 0;
      } else if (_band[1].nb > 22528) {
        _band[1].nb = 22528;
      }
      wd1 = (_band[1].nb >> 6) & 31;
      wd2 = 10 - (_band[1].nb >> 11);
      wd3 = (wd2 < 0) ? (_ilb[wd1] << -wd2) : (_ilb[wd1] >> wd2);
      _band[1].det = _as16(wd3 << 2);
      _block4(_band[1], dhigh);

      final code = ((ihigh << 6) | ilow) >> (8 - _bitsPerSample);
      out[bytes++] = code & 0xFF;
    }
    return out;
  }

  void close() => _closed = true;
}

/// Pure-Dart G.722 decoder (G.722 bytes in, 16 kHz PCM16 out).
class G722DecoderDart {
  G722DecoderDart({int sampleRate = 16000, int bitrate = 64000})
      : _bitsPerSample = _bitsForBitrate(bitrate) {
    if (sampleRate != 16000) {
      throw ArgumentError('G.722 requires a 16000 Hz sample rate');
    }
    _band[0].det = 32;
    _band[1].det = 8;
  }

  final int _bitsPerSample;
  final List<int> _x = List<int>.filled(12, 0);
  final List<int> _y = List<int>.filled(12, 0);
  int _ptr = 0;
  final List<_Band> _band = [_Band(), _Band()];
  bool _closed = false;

  /// Decodes [data] G.722 bytes; returns 2 * `data.length` PCM16 samples.
  Int16List decode(Uint8List data) {
    if (_closed) throw StateError('G722DecoderDart is closed');
    final out = Int16List(data.length * 2);
    var outlen = 0;
    for (var j = 0; j < data.length;) {
      final code = data[j++];

      int wd1;
      int ihigh;
      int wd2;
      switch (_bitsPerSample) {
        case 7:
          wd1 = code & 0x1F;
          ihigh = (code >> 5) & 0x03;
          wd2 = _qm5[wd1];
          wd1 >>= 1;
          break;
        case 6:
          wd1 = code & 0x0F;
          ihigh = (code >> 4) & 0x03;
          wd2 = _qm4[wd1];
          break;
        default: // 8
          wd1 = code & 0x3F;
          ihigh = (code >> 6) & 0x03;
          wd2 = _qm6[wd1];
          wd1 >>= 2;
          break;
      }

      // Low sub-band.
      final wd2l = (_band[0].det * wd2) >> 15;
      final rlow = _saturate15(_band[0].s + wd2l);

      wd2 = _qm4[wd1];
      final dlow = _as16((_band[0].det * wd2) >> 15);

      final il4 = _rl42[wd1];
      var wd = (_band[0].nb * 127) >> 7;
      wd += _wl[il4];
      if (wd < 0) {
        wd = 0;
      } else if (wd > 18432) {
        wd = 18432;
      }
      _band[0].nb = _as16(wd);
      var wd1s = (_band[0].nb >> 6) & 31;
      var wd2s = 8 - (_band[0].nb >> 11);
      var wd3 = (wd2s < 0) ? (_ilb[wd1s] << -wd2s) : (_ilb[wd1s] >> wd2s);
      _band[0].det = _as16(wd3 << 2);
      _block4(_band[0], dlow);

      // High sub-band.
      wd2 = _qm2[ihigh];
      final dhigh = _as16((_band[1].det * wd2) >> 15);
      final rhigh = _saturate15(dhigh + _band[1].s);

      final ih2 = _rh2[ihigh];
      wd = (_band[1].nb * 127) >> 7;
      wd += _wh[ih2];
      if (wd < 0) {
        wd = 0;
      } else if (wd > 22528) {
        wd = 22528;
      }
      _band[1].nb = _as16(wd);
      wd1s = (_band[1].nb >> 6) & 31;
      wd2s = 10 - (_band[1].nb >> 11);
      wd3 = (wd2s < 0) ? (_ilb[wd1s] << -wd2s) : (_ilb[wd1s] >> wd2s);
      _band[1].det = _as16(wd3 << 2);
      _block4(_band[1], dhigh);

      // Receive QMF: recombine the two sub-bands into 16 kHz PCM.
      _x[_ptr] = _as16(rlow + rhigh);
      _y[_ptr] = _as16(rlow - rhigh);
      if (++_ptr >= 12) _ptr = 0;
      out[outlen++] = _saturate16(_circularDot(_y, _qmfRev, _ptr) >> 11);
      out[outlen++] = _saturate16(_circularDot(_x, _qmfFwd, _ptr) >> 11);
    }
    return out;
  }

  void close() => _closed = true;
}

// Truncate to a signed 16-bit value, matching the native (int16_t) casts.
int _as16(int v) {
  v &= 0xFFFF;
  return (v & 0x8000) != 0 ? v - 0x10000 : v;
}
