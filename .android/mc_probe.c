// mc_probe.c — exercises the mediacodecs_ffi C ABI on a device/emulator.
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdint.h>

#include "mediacodecs_ffi.h"

int main(void) {
  printf("version: %s\n", mc_version());
  printf("opus=%d vpx=%d h264=%d\n", mc_have_opus(), mc_have_vpx(),
         mc_have_h264());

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

  // Opus encode -> decode (20 ms mono sine).
  mc_opus_encoder* oenc = mc_opus_encoder_create(48000, 1, 64000);
  mc_opus_decoder* odec = mc_opus_decoder_create(48000, 1);
  if (oenc && odec) {
    int16_t pcm[960];
    for (int i = 0; i < 960; i++) pcm[i] = (int16_t)(2000 * (i % 50 - 25));
    uint8_t pkt[4000];
    int32_t pn = mc_opus_encode(oenc, pcm, 960, pkt, sizeof pkt);
    int16_t back[5760];
    int32_t bn = mc_opus_decode(odec, pkt, pn, back, 5760);
    printf("Opus: 960 -> %d B -> %d samples\n", pn, bn);
  } else {
    printf("Opus: create failed\n");
  }
  if (oenc) mc_opus_encoder_destroy(oenc);
  if (odec) mc_opus_decoder_destroy(odec);

  free(i420);
  return 0;
}
