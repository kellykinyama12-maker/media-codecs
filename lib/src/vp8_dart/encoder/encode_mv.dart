// VP8 motion-vector bitstream encoder. Bit-exact inverse of
// `readMv` / `readMvComponent` in `../mv_decode.dart`, which itself ports
// libvpx `read_mvcomponent` / `read_mv` from vp8/decoder/decodemv.c.
//
// Reference encoder: vp8/encoder/encodemv.c `encode_mvcomponent` / `encode_mv`.
//
// MV components are passed in quarter-pel units (matching the decoder's
// `readMvComponent` return value). The full `Mv` class stores 1/8-pel units,
// so `writeMv` halves row/col before encoding.

import '../constants/mode_mv_probs.dart' show mvpCount;
import '../mv.dart';
import 'bool_encoder.dart';
import 'tree_encode.dart';

/// Encode one MV component (row OR column) in quarter-pel units.
/// `mvc` is the 38-byte two-context array; `ctxOff` is 0 (row) or 19 (col).
void writeMvComponent(BoolEncoder bc, int v, List<int> mvc, int ctxOff) {
  final int x = v < 0 ? -v : v;

  if (x < mvnumShort) {
    bc.writeBool(0, mvc[ctxOff + mvpIsShort]);
    final probs = <int>[
      mvc[ctxOff + mvpShort + 0],
      mvc[ctxOff + mvpShort + 1],
      mvc[ctxOff + mvpShort + 2],
      mvc[ctxOff + mvpShort + 3],
      mvc[ctxOff + mvpShort + 4],
      mvc[ctxOff + mvpShort + 5],
      mvc[ctxOff + mvpShort + 6],
    ];
    treeEncode(bc, vp8SmallMvTree, probs, x);
    if (x == 0) return;
  } else {
    bc.writeBool(1, mvc[ctxOff + mvpIsShort]);
    // Low 3 bits (0..2), ascending — matches the decoder's first loop.
    for (var i = 0; i < 3; i++) {
      bc.writeBool((x >> i) & 1, mvc[ctxOff + mvpBits + i]);
    }
    // High bits (mvlongWidth-1 .. 4), descending — matches second loop.
    for (var i = mvlongWidth - 1; i > 3; i--) {
      bc.writeBool((x >> i) & 1, mvc[ctxOff + mvpBits + i]);
    }
    // Bit 3 is only transmitted when there are higher bits. When absent the
    // decoder adds 8 unconditionally (so values 8..15 omit it, since they
    // necessarily have bit 3 = 1 anyway).
    if ((x & 0xFFF0) != 0) {
      bc.writeBool((x >> 3) & 1, mvc[ctxOff + mvpBits + 3]);
    }
  }

  bc.writeBool(v < 0 ? 1 : 0, mvc[ctxOff + mvpSign]);
}

/// Encode a full MV. `mv` is in 1/8-pel units (the [Mv] convention); we
/// convert to quarter-pel by halving each component to match the decoder
/// pipeline which multiplies the per-component result by 2.
void writeMv(BoolEncoder bc, Mv mv, List<int> mvc) {
  writeMvComponent(bc, mv.row >> 1, mvc, 0);
  writeMvComponent(bc, mv.col >> 1, mvc, mvpCount);
}
