// mc_probe.c — exercises the mediacodecs_ffi C ABI on a device/emulator.
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdint.h>

#include "mediacodecs_ffi.h"

int main(void) {
  printf("version: %s\n", mc_version());
  printf("vpx=%d h264=%d\n", mc_have_vpx(), mc_have_h264());

  const int W = 640, H = 480;
  const int ySize = W * H;
  const int cSize = ((W + 1) / 2) * ((H + 1) / 2);
  const int i420Len = ySize + 2 * cSize;
  uint8_t* i420 = (uint8_t*)malloc(i420Len);
  // Simple gradient so the frame isn't flat.
  for (int y = 0; y < H; y++)
    for (int x = 0; x < W; x++) i420[y * W + x] = (uint8_t)((x + y) & 0xff);
  memset(i420 + ySize, 128, 2 * cSize);

  // VP8 encode -> decode.
  mc_vpx_encoder* venc = mc_vpx_encoder_create(8, W, H, 30, 1000000);
  mc_vpx_decoder* vdec = mc_vpx_decoder_create(8);
  if (venc && vdec) {
    uint8_t* out = (uint8_t*)malloc(i420Len);
    int32_t kf = 0;
    int32_t n = mc_vpx_encode(venc, i420, i420Len, out, i420Len, &kf);
    uint8_t* dec = (uint8_t*)malloc(i420Len);
    int32_t dw = 0, dh = 0;
    int32_t dn = mc_vpx_decode(vdec, out, n, dec, i420Len, &dw, &dh);
    printf("VP8: encoded %d B (kf=%d) -> decoded %dx%d (%d B)\n", n, kf, dw, dh,
           dn);
    free(out);
    free(dec);
  } else {
    printf("VP8: create failed\n");
  }
  if (venc) mc_vpx_encoder_destroy(venc);
  if (vdec) mc_vpx_decoder_destroy(vdec);

  // Opus is pure Dart (lib/src/opus_encoder.dart / opus_decoder.dart).

  free(i420);
  return 0;
}
