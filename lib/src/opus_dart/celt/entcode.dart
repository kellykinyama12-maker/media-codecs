// Pure-Dart port of the libopus range coder (celt/entcode.c, entdec.c,
// entenc.c, mfrngcod.h), libopus v1.5.2.
//
// Copyright (c) 2001-2011 Timothy B. Terriberry
// Copyright (c) 2008-2009 Xiph.Org Foundation
// Redistribution and use permitted under the BSD 3-clause licence in
// LICENSES/opus.txt.
//
// `ec_window`, `rng`, `val` etc. are opus_uint32 in C; here they are Dart ints
// kept in [0, 2^32) with explicit `& _u32` where C would wrap.

import 'dart:typed_data';

const int _u32 = 0xFFFFFFFF;

/// Bits of fractional precision used by `tellFrac` (C `BITRES`).
const int bitRes = 3;

const int _symBits = 8;
const int _codeBits = 32;
const int _symMax = (1 << _symBits) - 1;
const int _codeShift = _codeBits - _symBits - 1;
const int _codeTop = 1 << (_codeBits - 1);
const int _codeBot = _codeTop >> _symBits;
const int _codeExtra = (_codeBits - 2) % _symBits + 1;
const int _windowSize = 32;
const int _uintBits = 8;

/// C `EC_ILOG`: number of significant bits in a uint32 (0 for 0). Like C,
/// negative int32 values are treated as their uint32 bit pattern.
@pragma('vm:prefer-inline')
int ecIlog(int v) => (v & 0xFFFFFFFF).bitLength;

/// C `celt_udiv`.
@pragma('vm:prefer-inline')
int celtUdiv(int n, int d) => n ~/ d;

/// C `celt_sudiv` (truncates towards zero, like C).
@pragma('vm:prefer-inline')
int celtSudiv(int n, int d) => n ~/ d;

const List<int> _tellCorrection = [
  35733, 38967, 42495, 46340, 50535, 55109, 60097, 65535, //
];

/// C `struct ec_ctx`: state shared by [EcEnc] and [EcDec].
abstract class EcCtx {
  EcCtx(this.buf, this.storage, this.bufOffset);

  /// Buffer being read/written; the coder's bytes start at [bufOffset].
  Uint8List buf;
  int bufOffset;
  int storage;
  int endOffs = 0;
  int endWindow = 0;
  int nendBits = 0;
  int nbitsTotal = 0;
  int offs = 0;
  int rng = 0;
  int val = 0;
  int ext = 0;
  int rem = 0;
  int error = 0;

  /// C `ec_range_bytes`.
  int get rangeBytes => offs;

  /// C `ec_tell`: bits used so far, rounded up.
  int tell() => nbitsTotal - ecIlog(rng);

  /// C `ec_tell_frac`: bits used so far in 1/8 bit units.
  int tellFrac() {
    final nbits = nbitsTotal << bitRes;
    var l = ecIlog(rng);
    final r = rng >> (l - 16);
    var b = (r >> 12) - 8;
    if (r > _tellCorrection[b]) b++;
    l = (l << 3) + b;
    return nbits - l;
  }
}

/// Range decoder (C `ec_dec`).
class EcDec extends EcCtx {
  /// C `ec_dec_init`. Reads [storage] bytes of [buf] starting at [offset].
  EcDec(super.buf, super.storage, [super.bufOffset = 0]) {
    nbitsTotal =
        _codeBits + 1 - ((_codeBits - _codeExtra) ~/ _symBits) * _symBits;
    rng = 1 << _codeExtra;
    rem = _readByte();
    val = rng - 1 - (rem >> (_symBits - _codeExtra));
    _normalize();
  }

  int _readByte() => offs < storage ? buf[bufOffset + offs++] : 0;

  int _readByteFromEnd() =>
      endOffs < storage ? buf[bufOffset + storage - ++endOffs] : 0;

  void _normalize() {
    while (rng <= _codeBot) {
      nbitsTotal += _symBits;
      rng = rng << _symBits;
      var sym = rem;
      rem = _readByte();
      sym = (sym << _symBits | rem) >> (_symBits - _codeExtra);
      val = ((val << _symBits) + (_symMax & ~sym)) & (_codeTop - 1);
    }
  }

  /// C `ec_decode`.
  int decode(int ft) {
    ext = celtUdiv(rng, ft);
    final s = val ~/ ext;
    return ft - (s + 1 < ft ? s + 1 : ft);
  }

  /// C `ec_decode_bin`.
  int decodeBin(int bits) {
    ext = rng >> bits;
    final s = val ~/ ext;
    final ft = 1 << bits;
    return ft - (s + 1 < ft ? s + 1 : ft);
  }

  /// C `ec_dec_update`.
  void update(int fl, int fh, int ft) {
    final s = (ext * (ft - fh)) & _u32;
    val = (val - s) & _u32;
    rng = fl > 0 ? (ext * (fh - fl)) & _u32 : (rng - s) & _u32;
    _normalize();
  }

  /// C `ec_dec_bit_logp`.
  int bitLogp(int logp) {
    final r = rng;
    final d = val;
    final s = r >> logp;
    final ret = d < s ? 1 : 0;
    if (ret == 0) val = d - s;
    rng = ret != 0 ? s : r - s;
    _normalize();
    return ret;
  }

  /// C `ec_dec_icdf` / `ec_dec_icdf16`. [icdfOffset] mirrors `&table[n]`.
  int icdf(List<int> icdf, int ftb, [int icdfOffset = 0]) {
    var s = rng;
    final d = val;
    final r = s >> ftb;
    var ret = -1;
    int t;
    do {
      t = s;
      s = r * icdf[icdfOffset + ++ret];
    } while (d < s);
    val = d - s;
    rng = t - s;
    _normalize();
    return ret;
  }

  /// C `ec_dec_uint`: a uniform integer in [0, ft).
  int uint(int ft) {
    assert(ft > 1);
    ft--;
    var ftb = ecIlog(ft);
    if (ftb > _uintBits) {
      ftb -= _uintBits;
      final f = (ft >> ftb) + 1;
      final s = decode(f);
      update(s, s + 1, f);
      final t = s << ftb | bits(ftb);
      if (t <= ft) return t;
      error = 1;
      return ft;
    } else {
      ft++;
      final s = decode(ft);
      update(s, s + 1, ft);
      return s;
    }
  }

  /// C `ec_dec_bits`: raw bits read from the end of the buffer.
  int bits(int nbits) {
    var window = endWindow;
    var available = nendBits;
    if (available < nbits) {
      do {
        window |= _readByteFromEnd() << available;
        available += _symBits;
      } while (available <= _windowSize - _symBits);
    }
    final ret = window & ((1 << nbits) - 1);
    window = window >> nbits;
    available -= nbits;
    endWindow = window;
    nendBits = available;
    nbitsTotal += nbits;
    return ret;
  }
}

/// Range encoder (C `ec_enc`).
class EcEnc extends EcCtx {
  /// C `ec_enc_init`. Writes at most [size] bytes into [buf] from [offset].
  EcEnc(super.buf, super.storage, [super.bufOffset = 0]) {
    nbitsTotal = _codeBits + 1;
    rng = _codeTop;
    rem = -1;
  }

  /// C `ec_enc` struct copy (`saved = *enc`). Shares [buf].
  EcEnc snapshot() => EcEnc._copy(this);

  /// C `*enc = saved`.
  void restore(EcEnc s) {
    buf = s.buf;
    bufOffset = s.bufOffset;
    storage = s.storage;
    endOffs = s.endOffs;
    endWindow = s.endWindow;
    nendBits = s.nendBits;
    nbitsTotal = s.nbitsTotal;
    offs = s.offs;
    rng = s.rng;
    val = s.val;
    ext = s.ext;
    rem = s.rem;
    error = s.error;
  }

  EcEnc._copy(EcEnc s) : super(s.buf, s.storage, s.bufOffset) {
    restore(s);
  }

  int _writeByte(int value) {
    if (offs + endOffs >= storage) return -1;
    buf[bufOffset + offs++] = value;
    return 0;
  }

  int _writeByteAtEnd(int value) {
    if (offs + endOffs >= storage) return -1;
    buf[bufOffset + storage - ++endOffs] = value;
    return 0;
  }

  void _carryOut(int c) {
    if (c != _symMax) {
      final carry = c >> _symBits;
      if (rem >= 0) error |= _writeByte(rem + carry);
      if (ext > 0) {
        final sym = (_symMax + carry) & _symMax;
        do {
          error |= _writeByte(sym);
        } while (--ext > 0);
      }
      rem = c & _symMax;
    } else {
      ext++;
    }
  }

  void _normalize() {
    while (rng <= _codeBot) {
      _carryOut(val >> _codeShift);
      val = (val << _symBits) & (_codeTop - 1);
      rng = rng << _symBits;
      nbitsTotal += _symBits;
    }
  }

  /// C `ec_encode`.
  void encode(int fl, int fh, int ft) {
    final r = celtUdiv(rng, ft);
    if (fl > 0) {
      val = (val + rng - r * (ft - fl)) & _u32;
      rng = (r * (fh - fl)) & _u32;
    } else {
      rng = (rng - r * (ft - fh)) & _u32;
    }
    _normalize();
  }

  /// C `ec_encode_bin`.
  void encodeBin(int fl, int fh, int bits) {
    final r = rng >> bits;
    if (fl > 0) {
      val = (val + rng - r * ((1 << bits) - fl)) & _u32;
      rng = (r * (fh - fl)) & _u32;
    } else {
      rng = (rng - r * ((1 << bits) - fh)) & _u32;
    }
    _normalize();
  }

  /// C `ec_enc_bit_logp`.
  void bitLogp(int value, int logp) {
    var r = rng;
    final l = val;
    final s = r >> logp;
    r -= s;
    if (value != 0) val = (l + r) & _u32;
    rng = value != 0 ? s : r;
    _normalize();
  }

  /// C `ec_enc_icdf` / `ec_enc_icdf16`. [icdfOffset] mirrors `&table[n]`.
  void icdf(int s, List<int> icdf, int ftb, [int icdfOffset = 0]) {
    final r = rng >> ftb;
    if (s > 0) {
      val = (val + rng - r * icdf[icdfOffset + s - 1]) & _u32;
      rng = (r * (icdf[icdfOffset + s - 1] - icdf[icdfOffset + s])) & _u32;
    } else {
      rng = (rng - r * icdf[icdfOffset + s]) & _u32;
    }
    _normalize();
  }

  /// C `ec_enc_uint`: [fl] uniformly in [0, ft).
  void uint(int fl, int ft) {
    assert(ft > 1);
    ft--;
    var ftb = ecIlog(ft);
    if (ftb > _uintBits) {
      ftb -= _uintBits;
      final f = (ft >> ftb) + 1;
      final l = fl >> ftb;
      encode(l, l + 1, f);
      bits(fl & ((1 << ftb) - 1), ftb);
    } else {
      encode(fl, fl + 1, ft + 1);
    }
  }

  /// C `ec_enc_bits`: raw bits written at the end of the buffer.
  void bits(int fl, int nbits) {
    var window = endWindow;
    var used = nendBits;
    assert(nbits > 0);
    if (used + nbits > _windowSize) {
      do {
        error |= _writeByteAtEnd(window & _symMax);
        window >>= _symBits;
        used -= _symBits;
      } while (used >= _symBits);
    }
    window = (window | fl << used) & _u32;
    used += nbits;
    endWindow = window;
    nendBits = used;
    nbitsTotal += nbits;
  }

  /// C `ec_enc_patch_initial_bits`.
  void patchInitialBits(int value, int nbits) {
    assert(nbits <= _symBits);
    final shift = _symBits - nbits;
    final mask = ((1 << nbits) - 1) << shift;
    if (offs > 0) {
      buf[bufOffset] = (buf[bufOffset] & ~mask) | value << shift;
    } else if (rem >= 0) {
      rem = (rem & ~mask) | value << shift;
    } else if (rng <= (_codeTop >> nbits)) {
      val =
          ((val & ~(mask << _codeShift)) | value << (_codeShift + shift)) &
          _u32;
    } else {
      error = -1;
    }
  }

  /// C `ec_enc_shrink`.
  void shrink(int size) {
    assert(offs + endOffs <= size);
    buf.setRange(
      bufOffset + size - endOffs,
      bufOffset + size,
      buf,
      bufOffset + storage - endOffs,
    );
    storage = size;
  }

  /// C `ec_enc_done`: flushes the coder. The packet is the first [storage]
  /// bytes of [buf] from [bufOffset].
  void done() {
    var l = _codeBits - ecIlog(rng);
    var msk = (_codeTop - 1) >> l;
    var end = (val + msk) & ~msk & _u32;
    if ((end | msk) >= ((val + rng) & _u32)) {
      l++;
      msk >>= 1;
      end = (val + msk) & ~msk & _u32;
    }
    while (l > 0) {
      _carryOut(end >> _codeShift);
      end = (end << _symBits) & (_codeTop - 1);
      l -= _symBits;
    }
    if (rem >= 0 || ext > 0) _carryOut(0);
    var window = endWindow;
    var used = nendBits;
    while (used >= _symBits) {
      error |= _writeByteAtEnd(window & _symMax);
      window >>= _symBits;
      used -= _symBits;
    }
    if (error == 0) {
      buf.fillRange(bufOffset + offs, bufOffset + storage - endOffs, 0);
      if (used > 0) {
        if (endOffs >= storage) {
          error = -1;
        } else {
          l = -l;
          if (offs + endOffs >= storage && l < used) {
            window &= (1 << l) - 1;
            error = -1;
          }
          buf[bufOffset + storage - endOffs - 1] |= window;
        }
      }
    }
  }
}
