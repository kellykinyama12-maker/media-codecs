// Forward 4x4 DCT and Walsh-Hadamard transforms for VP8 encode.
//
// Direct port of `vp8/encoder/dct.c`. The transforms are exact 16-bit-input,
// 16-bit-output operations; `vp8_short_idct4x4llm` (decoder side, already in
// `idct.dart`) is the inverse pair.
//
// `pitch` follows libvpx convention: bytes per row of the input short array
// (so a contiguous 4x4 buffer with no stride passes `pitch = 8`).

import 'dart:typed_data';

/// Forward 4x4 DCT. [input] is a 16-bit signed buffer; [output] receives the
/// 16 coefficients in raster order (DC at [outOffset]).
void shortFdct4x4(
  Int16List input,
  int inOffset,
  Int16List output,
  int outOffset,
  int pitch,
) {
  final stride = pitch >> 1;

  // Pass 1: rows -> intermediate (written into output).
  var ip = inOffset;
  var op = outOffset;
  for (var i = 0; i < 4; i++) {
    final a1 = (input[ip + 0] + input[ip + 3]) * 8;
    final b1 = (input[ip + 1] + input[ip + 2]) * 8;
    final c1 = (input[ip + 1] - input[ip + 2]) * 8;
    final d1 = (input[ip + 0] - input[ip + 3]) * 8;

    output[op + 0] = a1 + b1;
    output[op + 2] = a1 - b1;
    output[op + 1] = (c1 * 2217 + d1 * 5352 + 14500) >> 12;
    output[op + 3] = (d1 * 2217 - c1 * 5352 + 7500) >> 12;

    ip += stride;
    op += 4;
  }

  // Pass 2: cols of intermediate (in-place inside output).
  ip = outOffset;
  op = outOffset;
  for (var i = 0; i < 4; i++) {
    final a1 = output[ip + 0] + output[ip + 12];
    final b1 = output[ip + 4] + output[ip + 8];
    final c1 = output[ip + 4] - output[ip + 8];
    final d1 = output[ip + 0] - output[ip + 12];

    output[op + 0] = (a1 + b1 + 7) >> 4;
    output[op + 8] = (a1 - b1 + 7) >> 4;
    output[op + 4] =
        ((c1 * 2217 + d1 * 5352 + 12000) >> 16) + (d1 != 0 ? 1 : 0);
    output[op + 12] = (d1 * 2217 - c1 * 5352 + 51000) >> 16;

    ip++;
    op++;
  }
}

/// Two side-by-side forward 4x4 DCTs. [input] holds an 8-wide row of shorts
/// (left block at offset 0, right block at offset 4); [output] receives the
/// two 16-coeff blocks back to back (left at outOffset+0, right at +16).
void shortFdct8x4(
  Int16List input,
  int inOffset,
  Int16List output,
  int outOffset,
  int pitch,
) {
  shortFdct4x4(input, inOffset, output, outOffset, pitch);
  shortFdct4x4(input, inOffset + 4, output, outOffset + 16, pitch);
}

/// Forward Walsh-Hadamard 4x4 used for the Y2 (DC-of-DCs) block.
void shortWalsh4x4(
  Int16List input,
  int inOffset,
  Int16List output,
  int outOffset,
  int pitch,
) {
  final stride = pitch >> 1;

  var ip = inOffset;
  var op = outOffset;
  for (var i = 0; i < 4; i++) {
    final a1 = (input[ip + 0] + input[ip + 2]) * 4;
    final d1 = (input[ip + 1] + input[ip + 3]) * 4;
    final c1 = (input[ip + 1] - input[ip + 3]) * 4;
    final b1 = (input[ip + 0] - input[ip + 2]) * 4;

    output[op + 0] = a1 + d1 + (a1 != 0 ? 1 : 0);
    output[op + 1] = b1 + c1;
    output[op + 2] = b1 - c1;
    output[op + 3] = a1 - d1;

    ip += stride;
    op += 4;
  }

  ip = outOffset;
  op = outOffset;
  for (var i = 0; i < 4; i++) {
    final a1 = output[ip + 0] + output[ip + 8];
    final d1 = output[ip + 4] + output[ip + 12];
    final c1 = output[ip + 4] - output[ip + 12];
    final b1 = output[ip + 0] - output[ip + 8];

    var a2 = a1 + d1;
    var b2 = b1 + c1;
    var c2 = b1 - c1;
    var d2 = a1 - d1;

    if (a2 < 0) a2 += 1;
    if (b2 < 0) b2 += 1;
    if (c2 < 0) c2 += 1;
    if (d2 < 0) d2 += 1;

    output[op + 0] = (a2 + 3) >> 3;
    output[op + 4] = (b2 + 3) >> 3;
    output[op + 8] = (c2 + 3) >> 3;
    output[op + 12] = (d2 + 3) >> 3;

    ip++;
    op++;
  }
}
