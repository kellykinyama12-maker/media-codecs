// Minimal IVF muxer: inverse of `ivf_reader.dart`.
//
// File layout:
//   bytes  0..3  : 'DKIF'
//   bytes  4..5  : version (0)
//   bytes  6..7  : header length (32)
//   bytes  8..11 : fourcc ('VP80')
//   bytes 12..13 : width
//   bytes 14..15 : height
//   bytes 16..19 : timebase denominator (e.g. fps numerator)
//   bytes 20..23 : timebase numerator   (e.g. fps denominator)
//   bytes 24..27 : frame count
//   bytes 28..31 : unused
// Per frame:
//   4-byte LE payload size + 8-byte LE pts + payload.

import 'dart:typed_data';

const int _fourccVp8 = 0x30385056; // 'VP80'

class IvfWriter {
  IvfWriter({
    required this.width,
    required this.height,
    this.timebaseNumerator = 1,
    this.timebaseDenominator = 30,
  });

  final int width;
  final int height;
  final int timebaseNumerator;
  final int timebaseDenominator;

  final BytesBuilder _frames = BytesBuilder(copy: false);
  int _frameCount = 0;

  void addFrame(Uint8List payload, {int pts = 0}) {
    final hdr = ByteData(12)
      ..setUint32(0, payload.length, Endian.little)
      ..setUint32(4, pts & 0xFFFFFFFF, Endian.little)
      ..setUint32(8, (pts >> 32) & 0xFFFFFFFF, Endian.little);
    _frames.add(hdr.buffer.asUint8List());
    _frames.add(payload);
    _frameCount++;
  }

  Uint8List finish() {
    final fileHdr = ByteData(32)
      ..setUint8(0, 0x44) // 'D'
      ..setUint8(1, 0x4B) // 'K'
      ..setUint8(2, 0x49) // 'I'
      ..setUint8(3, 0x46) // 'F'
      ..setUint16(4, 0, Endian.little)
      ..setUint16(6, 32, Endian.little)
      ..setUint32(8, _fourccVp8, Endian.little)
      ..setUint16(12, width, Endian.little)
      ..setUint16(14, height, Endian.little)
      ..setUint32(16, timebaseDenominator, Endian.little)
      ..setUint32(20, timebaseNumerator, Endian.little)
      ..setUint32(24, _frameCount, Endian.little)
      ..setUint32(28, 0, Endian.little);

    final out = BytesBuilder(copy: false)
      ..add(fileHdr.buffer.asUint8List())
      ..add(_frames.toBytes());
    return out.toBytes();
  }
}
