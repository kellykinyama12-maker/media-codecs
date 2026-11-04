// vpx.cc — VP8/VP9 video encode/decode (libvpx). Stub when HAVE_VPX is unset.
//
// Video buffers are tightly packed I420 (Y: w*h, U/V: ceil(w/2)*ceil(h/2)).

#include "mediacodecs_ffi.h"

#ifdef HAVE_VPX

#include <vpx/vp8cx.h>
#include <vpx/vp8dx.h>
#include <vpx/vpx_decoder.h>
#include <vpx/vpx_encoder.h>

#include <cstring>

struct mc_vpx_encoder {
  vpx_codec_ctx_t ctx;
  int width;
  int height;
  long pts;
};
struct mc_vpx_decoder {
  vpx_codec_ctx_t ctx;
};

extern "C" {

mc_vpx_encoder* mc_vpx_encoder_create(int32_t codec, int32_t width,
                                      int32_t height, int32_t fps,
                                      int32_t bitrate) {
  vpx_codec_iface_t* iface =
      codec == 9 ? vpx_codec_vp9_cx() : vpx_codec_vp8_cx();
  vpx_codec_enc_cfg_t cfg;
  if (vpx_codec_enc_config_default(iface, &cfg, 0)) return nullptr;
  cfg.g_w = width;
  cfg.g_h = height;
  cfg.g_timebase.num = 1;
  cfg.g_timebase.den = fps > 0 ? fps : 30;
  cfg.rc_target_bitrate = (bitrate > 0 ? bitrate : 1000000) / 1000;  // kbps
  cfg.g_error_resilient = VPX_ERROR_RESILIENT_DEFAULT;
  cfg.g_lag_in_frames = 0;  // emit each frame immediately (VP9 defaults >0)

  auto* e = new mc_vpx_encoder();
  e->width = width;
  e->height = height;
  e->pts = 0;
  if (vpx_codec_enc_init(&e->ctx, iface, &cfg, 0)) {
    delete e;
    return nullptr;
  }
  return e;
}

int32_t mc_vpx_encode(mc_vpx_encoder* enc, const uint8_t* i420,
                      int32_t /*i420_len*/, uint8_t* out, int32_t out_cap,
                      int32_t* keyframe) {
  if (!enc) return -1;
  vpx_image_t img;
  if (!vpx_img_wrap(&img, VPX_IMG_FMT_I420, enc->width, enc->height, 1,
                    const_cast<unsigned char*>(i420))) {
    return -1;
  }
  if (vpx_codec_encode(&enc->ctx, &img, enc->pts++, 1, 0, VPX_DL_REALTIME)) {
    return -1;
  }

  vpx_codec_iter_t iter = nullptr;
  const vpx_codec_cx_pkt_t* pkt = nullptr;
  int32_t written = 0;
  int32_t kf = 0;
  while ((pkt = vpx_codec_get_cx_data(&enc->ctx, &iter))) {
    if (pkt->kind != VPX_CODEC_CX_FRAME_PKT) continue;
    const int32_t sz = static_cast<int32_t>(pkt->data.frame.sz);
    if (written + sz <= out_cap) {
      memcpy(out + written, pkt->data.frame.buf, sz);
      written += sz;
    }
    if (pkt->data.frame.flags & VPX_FRAME_IS_KEY) kf = 1;
  }
  if (keyframe) *keyframe = kf;
  return written;
}

void mc_vpx_encoder_destroy(mc_vpx_encoder* enc) {
  if (enc) {
    vpx_codec_destroy(&enc->ctx);
    delete enc;
  }
}

mc_vpx_decoder* mc_vpx_decoder_create(int32_t codec) {
  vpx_codec_iface_t* iface =
      codec == 9 ? vpx_codec_vp9_dx() : vpx_codec_vp8_dx();
  auto* d = new mc_vpx_decoder();
  if (vpx_codec_dec_init(&d->ctx, iface, nullptr, 0)) {
    delete d;
    return nullptr;
  }
  return d;
}

int32_t mc_vpx_decode(mc_vpx_decoder* dec, const uint8_t* data, int32_t len,
                      uint8_t* i420_out, int32_t out_cap, int32_t* width,
                      int32_t* height) {
  if (!dec) return -1;
  if (vpx_codec_decode(&dec->ctx, data, len, nullptr, 0)) return -1;

  vpx_codec_iter_t iter = nullptr;
  vpx_image_t* img = vpx_codec_get_frame(&dec->ctx, &iter);
  if (!img) return 0;

  const int w = img->d_w;
  const int h = img->d_h;
  const int cw = (w + 1) / 2;
  const int ch = (h + 1) / 2;
  const int need = w * h + 2 * cw * ch;
  if (need > out_cap) return -1;

  int o = 0;
  for (int y = 0; y < h; y++) {
    memcpy(i420_out + o, img->planes[VPX_PLANE_Y] + y * img->stride[VPX_PLANE_Y],
           w);
    o += w;
  }
  for (int y = 0; y < ch; y++) {
    memcpy(i420_out + o, img->planes[VPX_PLANE_U] + y * img->stride[VPX_PLANE_U],
           cw);
    o += cw;
  }
  for (int y = 0; y < ch; y++) {
    memcpy(i420_out + o, img->planes[VPX_PLANE_V] + y * img->stride[VPX_PLANE_V],
           cw);
    o += cw;
  }
  if (width) *width = w;
  if (height) *height = h;
  return need;
}

void mc_vpx_decoder_destroy(mc_vpx_decoder* dec) {
  if (dec) {
    vpx_codec_destroy(&dec->ctx);
    delete dec;
  }
}

int32_t mc_have_vpx(void) { return 1; }

}  // extern "C"

#else  // --- stub -----------------------------------------------------------

struct mc_vpx_encoder {};
struct mc_vpx_decoder {};

extern "C" {
mc_vpx_encoder* mc_vpx_encoder_create(int32_t, int32_t, int32_t, int32_t,
                                      int32_t) {
  return nullptr;
}
int32_t mc_vpx_encode(mc_vpx_encoder*, const uint8_t*, int32_t, uint8_t*,
                      int32_t, int32_t*) {
  return -1;
}
void mc_vpx_encoder_destroy(mc_vpx_encoder*) {}
mc_vpx_decoder* mc_vpx_decoder_create(int32_t) { return nullptr; }
int32_t mc_vpx_decode(mc_vpx_decoder*, const uint8_t*, int32_t, uint8_t*,
                      int32_t, int32_t*, int32_t*) {
  return -1;
}
void mc_vpx_decoder_destroy(mc_vpx_decoder*) {}
int32_t mc_have_vpx(void) { return 0; }
}  // extern "C"

#endif
