// VP9 bit writers: ports of libvpx 1.16.0 vpx_dsp/bitwriter.{h,c}
// (`vpx_writer`, the boolean encoder) and vpx_dsp/bitwriter_buffer.c
// (`vpx_write_bit_buffer`, raw bits for the uncompressed header), plus
// vp9/encoder/vp9_treewriter.h's vp9_write_tree. Output goes to growable
// byte buffers.

import 'dart:typed_data';

final Uint8List _norm = () {
  final t = Uint8List(256);
  for (var i = 1; i < 256; i++) {
    t[i] = 7 - (i.bitLength - 1);
  }
  return t;
}();

/// `vpx_writer`.
final class Vp9BoolWriter {
  Vp9BoolWriter([int capacity = 4096]) : _buf = Uint8List(capacity);

  Uint8List _buf;
  int _low = 0, _range = 255, _count = -24, _pos = 0;

  /// Bytes written so far.
  int get pos => _pos;

  Uint8List get buffer => _buf;

  /// vpx_start_encode.
  void start() {
    _low = 0;
    _range = 255;
    _count = -24;
    _pos = 0;
    writeBit(0);
  }

  void _put(int b) {
    if (_pos == _buf.length) {
      final n = Uint8List(_buf.length * 2);
      n.setRange(0, _pos, _buf);
      _buf = n;
    }
    _buf[_pos++] = b;
  }

  /// vpx_write.
  void write(int bit, int probability) {
    final split = 1 + (((_range - 1) * probability) >> 8);
    var range = split;
    var low = _low;
    if (bit != 0) {
      low += split;
      range = _range - split;
    }
    var shift = _norm[range];
    range <<= shift;
    var count = _count + shift;
    if (count >= 0) {
      final offset = shift - count;
      if (((low << (offset - 1)) & 0x80000000) != 0) {
        var x = _pos - 1;
        while (x >= 0 && _buf[x] == 0xff) {
          _buf[x] = 0;
          x--;
        }
        _buf[x] += 1;
      }
      _put((low >> (24 - offset)) & 0xff);
      low = (low << offset) & 0xffffff;
      shift = count;
      count -= 8;
    }
    _low = (low << shift) & 0xffffffff;
    _count = count;
    _range = range;
  }

  void writeBit(int bit) => write(bit, 128);

  void writeLiteral(int data, int bits) {
    for (var bit = bits - 1; bit >= 0; bit--) {
      writeBit(1 & (data >> bit));
    }
  }

  /// vp9_write_tree: writes `bits` (len bits, MSB first) along `tree`.
  void writeTree(
      Int8List tree, Uint8List probs, int probOff, int bits, int len) {
    var i = 0;
    do {
      final bit = (bits >> --len) & 1;
      write(bit, probs[probOff + (i >> 1)]);
      i = tree[i + bit];
    } while (len != 0);
  }

  /// vpx_stop_encode.
  void stop() {
    for (var i = 0; i < 32; i++) {
      writeBit(0);
    }
    if ((_buf[_pos - 1] & 0xe0) == 0xc0) _put(0);
  }

  /// The encoded bytes.
  Uint8List takeBytes() => Uint8List.sublistView(_buf, 0, _pos);
}

/// `vpx_write_bit_buffer`.
final class Vp9BitWriter {
  Uint8List _buf = Uint8List(64);
  int bitOffset = 0;

  void writeBit(int bit) {
    final p = bitOffset >> 3;
    final q = 7 - (bitOffset & 7);
    if (p >= _buf.length) {
      final n = Uint8List(_buf.length * 2);
      n.setRange(0, _buf.length, _buf);
      _buf = n;
    }
    if (q == 7) {
      _buf[p] = bit << q;
    } else {
      _buf[p] |= bit << q;
    }
    bitOffset++;
  }

  void writeLiteral(int data, int bits) {
    for (var bit = bits - 1; bit >= 0; bit--) {
      writeBit((data >> bit) & 1);
    }
  }

  void writeInvSignedLiteral(int data, int bits) {
    writeLiteral(data < 0 ? -data : data, bits);
    writeBit(data < 0 ? 1 : 0);
  }

  /// vpx_wb_bytes_written.
  int get bytesWritten => (bitOffset >> 3) + ((bitOffset & 7) > 0 ? 1 : 0);

  Uint8List get buffer => _buf;
}
