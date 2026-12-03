// RED — redundant audio data (RFC 2198), pure Dart.
//
// A packet-level container used in WebRTC/SIP to bundle a primary payload with
// one or more older (redundant) payloads for loss resilience. This is a
// mux/demux of the RED framing, not an audio transform, so it needs no native
// library.

import 'dart:typed_data';

/// One block inside a RED packet.
class RedBlock {
  const RedBlock({
    required this.payloadType,
    required this.data,
    this.timestampOffset = 0,
  });

  /// 7-bit RTP payload type of this block.
  final int payloadType;

  /// Timestamp offset (14-bit) of a redundant block relative to the primary;
  /// 0 for the primary block.
  final int timestampOffset;

  /// The encoded media for this block.
  final Uint8List data;
}

/// Builds RFC 2198 RED packets from a list of blocks (primary block last).
class RedEncoder {
  /// Encodes [blocks] into a RED packet. The final entry is the primary block
  /// (timestamp offset 0); all earlier entries are redundant. Returns the
  /// packed bytes.
  Uint8List encode(List<RedBlock> blocks) {
    if (blocks.isEmpty) {
      throw ArgumentError('RED needs at least the primary block');
    }
    final b = BytesBuilder(copy: false);
    // Redundant headers (4 bytes each): F=1 | PT(7) | tsOffset(14) | len(10).
    for (var i = 0; i < blocks.length - 1; i++) {
      final blk = blocks[i];
      _checkPt(blk.payloadType);
      if (blk.timestampOffset < 0 || blk.timestampOffset > 0x3FFF) {
        throw ArgumentError('timestamp offset out of 14-bit range');
      }
      if (blk.data.length > 0x3FF) {
        throw ArgumentError('redundant block longer than 1023 bytes');
      }
      // F=1 | PT(7) | tsOffset(14) | len(10), written as explicit bytes so the
      // framing stays correct under dart2js's 32-bit bitwise ops.
      final ts = blk.timestampOffset;
      final len = blk.data.length;
      b.addByte(0x80 | (blk.payloadType & 0x7F));
      b.addByte((ts >> 6) & 0xFF);
      b.addByte(((ts & 0x3F) << 2) | ((len >> 8) & 0x03));
      b.addByte(len & 0xFF);
    }
    // Primary header (1 byte): F=0 | PT(7).
    final primary = blocks.last;
    _checkPt(primary.payloadType);
    b.addByte(primary.payloadType & 0x7F);
    // Payloads in order: redundant blocks first, primary last.
    for (final blk in blocks) {
      b.add(blk.data);
    }
    return b.toBytes();
  }

  void _checkPt(int pt) {
    if (pt < 0 || pt > 0x7F) throw ArgumentError('payload type out of range');
  }
}

/// Parses RFC 2198 RED packets into their constituent blocks.
class RedDecoder {
  /// Decodes a RED [packet] into blocks (primary last). Throws [FormatException]
  /// on malformed input.
  List<RedBlock> decode(Uint8List packet) {
    final headers = <_Header>[];
    var pos = 0;
    while (true) {
      if (pos >= packet.length) {
        throw const FormatException('truncated RED headers');
      }
      final first = packet[pos];
      if (first & 0x80 == 0) {
        headers.add(_Header(first & 0x7F, 0, null)); // primary, length unknown
        pos += 1;
        break;
      }
      if (pos + 4 > packet.length) {
        throw const FormatException('truncated RED block header');
      }
      final pt = first & 0x7F;
      final tsOffset =
          ((packet[pos + 1] << 6) | (packet[pos + 2] >> 2)) & 0x3FFF;
      final len = ((packet[pos + 2] & 0x03) << 8) | packet[pos + 3];
      headers.add(_Header(pt, tsOffset, len));
      pos += 4;
    }

    final blocks = <RedBlock>[];
    for (var i = 0; i < headers.length; i++) {
      final h = headers[i];
      final int len;
      if (h.length == null) {
        len = packet.length - pos; // primary takes the remainder
      } else {
        len = h.length!;
      }
      if (pos + len > packet.length) {
        throw const FormatException('RED block data exceeds packet');
      }
      blocks.add(RedBlock(
        payloadType: h.pt,
        timestampOffset: h.tsOffset,
        data: Uint8List.sublistView(packet, pos, pos + len),
      ));
      pos += len;
    }
    return blocks;
  }
}

class _Header {
  const _Header(this.pt, this.tsOffset, this.length);
  final int pt;
  final int tsOffset;
  final int? length; // null for the primary block
}
