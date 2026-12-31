// VP8 4x4 inverse DCT and 4x4 inverse Walsh-Hadamard transform.
//
// Verbatim port of:
//   * vp8/common/idctllm.c (vp8_short_idct4x4llm_c, vp8_dc_only_idct_add_c,
//     vp8_short_inv_walsh4x4_c, vp8_short_inv_walsh4x4_1_c)
//
// Coefficient layout is row-major: index `r*4+c`.

import 'dart:typed_data';

const int _cospi8sqrt2minus1 = 20091;
const int _sinpi8sqrt2 = 35468;

/// 4x4 inverse DCT followed by clamped add to `pred`, writing into `dst`.
///
/// `input` is 16 dequantized coefficients (row-major). `pred` and `dst`
/// can be the same buffer. Strides are in bytes (i.e. one row).
final Int16List _idctTmp = Int16List(16);
final Int16List _walshTmp = Int16List(16);

void idct4x4Add(
  Int16List input,
  int inputOffset,
  Uint8List pred,
  int predOffset,
  int predStride,
  Uint8List dst,
  int dstOffset,
  int dstStride,
) {
  // libvpx's idctllm.c uses a `short output[16]` temp; the second 1-D
  // transform reads from output and writes back into output in-place.
  final Int16List tmp = _idctTmp;

  // Pass 1: column-wise transform. Per libvpx, ip starts at input + 0 and
  // is incremented by 1 each iteration; ip[0], ip[4], ip[8], ip[12] are
  // the four elements of column `i`. Output is written at op[0], op[4],
  // op[8], op[12].
  for (int i = 0; i < 4; i++) {
    final int v0 = input[inputOffset + i];
    final int v4 = input[inputOffset + i + 4];
    final int v8 = input[inputOffset + i + 8];
    final int v12 = input[inputOffset + i + 12];

    final int a1 = v0 + v8;
    final int b1 = v0 - v8;

    int temp1 = (v4 * _sinpi8sqrt2) >> 16;
    int temp2 = v12 + ((v12 * _cospi8sqrt2minus1) >> 16);
    final int c1 = temp1 - temp2;

    temp1 = v4 + ((v4 * _cospi8sqrt2minus1) >> 16);
    temp2 = (v12 * _sinpi8sqrt2) >> 16;
    final int d1 = temp1 + temp2;

    tmp[i + 0] = a1 + d1;
    tmp[i + 12] = a1 - d1;
    tmp[i + 4] = b1 + c1;
    tmp[i + 8] = b1 - c1;
  }

  // Pass 2: row-wise transform. Reads row `i`, writes back same row.
  for (int i = 0; i < 4; i++) {
    final int row = i * 4;
    final int v0 = tmp[row + 0];
    final int v1 = tmp[row + 1];
    final int v2 = tmp[row + 2];
    final int v3 = tmp[row + 3];

    final int a1 = v0 + v2;
    final int b1 = v0 - v2;

    int temp1 = (v1 * _sinpi8sqrt2) >> 16;
    int temp2 = v3 + ((v3 * _cospi8sqrt2minus1) >> 16);
    final int c1 = temp1 - temp2;

    temp1 = v1 + ((v1 * _cospi8sqrt2minus1) >> 16);
    temp2 = (v3 * _sinpi8sqrt2) >> 16;
    final int d1 = temp1 + temp2;

    tmp[row + 0] = (a1 + d1 + 4) >> 3;
    tmp[row + 3] = (a1 - d1 + 4) >> 3;
    tmp[row + 1] = (b1 + c1 + 4) >> 3;
    tmp[row + 2] = (b1 - c1 + 4) >> 3;
  }

  for (int r = 0; r < 4; r++) {
    for (int c = 0; c < 4; c++) {
      dst[dstOffset + r * dstStride + c] =
          _clamp255(tmp[r * 4 + c] + pred[predOffset + r * predStride + c]);
    }
  }
}

// Branch-free clamp to [0, 255] of v in [-2^31, 2^31).
@pragma('vm:prefer-inline')
int _clamp255(int v) {
  v &= ~(v >> 63);
  return (v | ((255 - v) >> 63)) & 255;
}

/// DC-only fast path: equivalent to `idct4x4Add` when only coefficient[0]
/// is non-zero.
void dcOnlyIdct4x4Add(
  int inputDc,
  Uint8List pred,
  int predOffset,
  int predStride,
  Uint8List dst,
  int dstOffset,
  int dstStride,
) {
  final int a1 = (inputDc + 4) >> 3;
  for (int r = 0; r < 4; r++) {
    final p = predOffset + r * predStride, d = dstOffset + r * dstStride;
    dst[d] = _clamp255(a1 + pred[p]);
    dst[d + 1] = _clamp255(a1 + pred[p + 1]);
    dst[d + 2] = _clamp255(a1 + pred[p + 2]);
    dst[d + 3] = _clamp255(a1 + pred[p + 3]);
  }
}

/// Inverse Walsh-Hadamard 4x4 (C `vp8_short_inv_walsh4x4_c`). Reads 16
/// inputs and writes 16 outputs at `mbDqcoeff[i*16]` (the DC slot of each
/// of the 16 4x4 luma blocks).
///
/// Like libvpx, the first pass's results are stored as 16-bit values, so
/// they wrap on extreme inputs exactly as C does.
void inverseWalsh4x4(
  Int16List input,
  int inputOffset,
  Int16List mbDqcoeff,
  int mbDqcoeffOffset,
) {
  final t = _walshTmp;
  for (var i = 0; i < 4; i++) {
    final ip = inputOffset + i;
    final a1 = input[ip] + input[ip + 12];
    final b1 = input[ip + 4] + input[ip + 8];
    final c1 = input[ip + 4] - input[ip + 8];
    final d1 = input[ip] - input[ip + 12];
    t[i] = a1 + b1;
    t[4 + i] = c1 + d1;
    t[8 + i] = a1 - b1;
    t[12 + i] = d1 - c1;
  }
  for (var i = 0; i < 4; i++) {
    final o = 4 * i;
    final a1 = t[o] + t[o + 3];
    final b1 = t[o + 1] + t[o + 2];
    final c1 = t[o + 1] - t[o + 2];
    final d1 = t[o] - t[o + 3];
    final out = mbDqcoeffOffset + o * 16;
    mbDqcoeff[out] = (a1 + b1 + 3) >> 3;
    mbDqcoeff[out + 16] = (c1 + d1 + 3) >> 3;
    mbDqcoeff[out + 32] = (a1 - b1 + 3) >> 3;
    mbDqcoeff[out + 48] = (d1 - c1 + 3) >> 3;
  }
}

/// DC-only IWHT fast path. Writes `((input[0] + 3) >> 3)` to every DC slot.
void inverseWalsh4x4Dc(
  int inputDc,
  Int16List mbDqcoeff,
  int mbDqcoeffOffset,
) {
  final int a1 = (inputDc + 3) >> 3;
  for (int i = 0; i < 16; i++) {
    mbDqcoeff[mbDqcoeffOffset + i * 16] = a1;
  }
}
