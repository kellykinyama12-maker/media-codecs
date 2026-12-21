// VP9 bit readers: the boolean (arithmetic) decoder and the plain bit
// reader used by the uncompressed frame header.
//
// Ports of libvpx 1.16.0 vpx_dsp/bitreader.{h,c} (vpx_reader) and
// vpx_dsp/bitreader_buffer.c (vpx_read_bit_buffer). The boolean decoder
// keeps libvpx's 64-bit window exactly (on 64-bit platforms BD_VALUE is
// size_t), so [BoolReader.findEnd] and [BoolReader.hasError] report the
// same positions and errors as libvpx. Dart ints are signed 64-bit; the
// window is compared unsigned and shifted logically where C uses size_t.

import 'dart:typed_data';

/// `vpx_norm`: leading-zero count of a byte (0 for 0).
final Uint8List _norm = Uint8List.fromList([
  for (var i = 0; i < 256; i++) i == 0 ? 0 : (7 - (i.bitLength - 1)),
]);

const int _bdValueSize = 64;
const int _lotsOfBits = 0x40000000;
const int _signBit = 0x8000000000000000;

/// libvpx `vpx_reader`.
final class BoolReader {
  /// `vpx_reader_init`: starts decoding [data] bytes `[start, end)`.
  /// Returns false if the marker bit is set (a corrupt partition), as
  /// libvpx returns nonzero.
  BoolReader(this._buf, int start, this._end) : _pos = start {
    _fill();
    _markerOk = read(128) == 0;
  }

  final Uint8List _buf;
  final int _end;
  int _pos;
  int _value = 0;
  int _range = 255;
  int _count = -8;
  late final bool _markerOk;

  /// False when the partition's leading marker bit was set.
  bool get markerOk => _markerOk;

  /// `vpx_reader_has_error`: bits were read past the end of the data.
  bool get hasError => _count > _bdValueSize && _count < _lotsOfBits;

  void _fill() {
    var value = _value;
    var count = _count;
    final bytesLeft = _end - _pos;
    final bitsLeft = bytesLeft * 8;
    var shift = _bdValueSize - 8 - (count + 8);
    if (bitsLeft > _bdValueSize) {
      final bits = (shift & 0xfffffff8) + 8;
      final b = _buf;
      final p = _pos;
      // 8 bytes big-endian.
      final be = (b[p] << 56) |
          (b[p + 1] << 48) |
          (b[p + 2] << 40) |
          (b[p + 3] << 32) |
          (b[p + 4] << 24) |
          (b[p + 5] << 16) |
          (b[p + 6] << 8) |
          b[p + 7];
      final nv = be >>> (_bdValueSize - bits);
      count += bits;
      _pos = p + (bits >> 3);
      value |= nv << (shift & 7);
    } else {
      final bitsOver = shift + 8 - bitsLeft;
      var loopEnd = 0;
      if (bitsOver >= 0) {
        count += _lotsOfBits;
        loopEnd = bitsOver;
      }
      if (bitsOver < 0 || bitsLeft != 0) {
        while (shift >= loopEnd) {
          count += 8;
          value |= _buf[_pos++] << shift;
          shift -= 8;
        }
      }
    }
    _value = value;
    _count = count;
  }

  /// `vpx_read`: one bool with probability [prob] (of 0) out of 256.
  @pragma('vm:prefer-inline')
  int read(int prob) {
    final split = (_range * prob + (256 - prob)) >> 8;
    if (_count < 0) _fill();
    var value = _value;
    var count = _count;
    final bigsplit = split << 56;
    var range = split;
    var bit = 0;
    // Unsigned 64-bit comparison.
    if ((value ^ _signBit) >= (bigsplit ^ _signBit)) {
      range = _range - split;
      value -= bigsplit;
      bit = 1;
    }
    final shift = _norm[range];
    _range = range << shift;
    _value = value << shift;
    _count = count - shift;
    return bit;
  }

  /// `vpx_read_bit`.
  int readBit() => read(128);

  /// `vpx_read_literal`: [bits] bits, most significant first.
  int readLiteral(int bits) {
    var literal = 0;
    for (var bit = bits - 1; bit >= 0; bit--) {
      literal |= read(128) << bit;
    }
    return literal;
  }

  /// `vpx_read_tree`: a symbol from [tree] (libvpx `vpx_tree_index` layout)
  /// with node probabilities [probs] starting at [probOff].
  int readTree(List<int> tree, List<int> probs, [int probOff = 0]) {
    var i = 0;
    while ((i = tree[i + read(probs[probOff + (i >> 1)])]) > 0) {}
    return -i;
  }

  /// `vpx_reader_find_end`: the byte position just past the data the
  /// decoder has consumed.
  int findEnd() {
    while (_count > 8 && _count < _bdValueSize) {
      _count -= 8;
      _pos--;
    }
    return _pos;
  }
}

/// libvpx `vpx_read_bit_buffer`: MSB-first bits of `[start, end)`. Reading
/// past the end returns 0 bits and sets [error] (libvpx calls its error
/// handler).
final class BitReader {
  BitReader(this._buf, this._start, this._end);

  final Uint8List _buf;
  final int _start, _end;
  int _bitOffset = 0;
  bool error = false;

  /// `vpx_rb_bytes_read`.
  int get bytesRead => (_bitOffset + 7) >> 3;

  /// `vpx_rb_read_bit`.
  int readBit() {
    final off = _bitOffset;
    final p = _start + (off >> 3);
    if (p < _end) {
      _bitOffset = off + 1;
      return (_buf[p] >> (7 - (off & 7))) & 1;
    }
    error = true;
    return 0;
  }

  /// `vpx_rb_read_literal`.
  int readLiteral(int bits) {
    var value = 0;
    for (var bit = bits - 1; bit >= 0; bit--) {
      value |= readBit() << bit;
    }
    return value;
  }

  /// `vpx_rb_read_signed_literal` (also `vpx_rb_read_inv_signed_literal`).
  int readSignedLiteral(int bits) {
    final value = readLiteral(bits);
    return readBit() != 0 ? -value : value;
  }
}
