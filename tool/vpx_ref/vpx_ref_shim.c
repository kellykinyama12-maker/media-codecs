/* vpx_ref_shim.c - test-only exports for the libvpx reference DLL.
 *
 * Flat entry points the Dart cross-check tests (test/vp8/) need where
 * libvpx's own API uses structs.
 */
#include <stdlib.h>
#include <string.h>
#include "vpx/vpx_decoder.h"
#include "vpx/vpx_encoder.h"
#include "vpx/vp8cx.h"
#include "vpx/vp8dx.h"

#define REF_EXPORT __declspec(dllexport)

/* ---- decoder ---------------------------------------------------------- */

REF_EXPORT vpx_codec_ctx_t *ref_dec_create(void) {
  vpx_codec_ctx_t *c = calloc(1, sizeof(*c));
  vpx_codec_dec_cfg_t cfg = {1, 0, 0};
  if (vpx_codec_dec_init(c, vpx_codec_vp8_dx(), &cfg, 0)) {
    free(c);
    return NULL;
  }
  return c;
}

/* Decodes one frame; copies the shown image (cropped I420) to out.
 * Returns bytes written, 0 if no frame is shown, -1 on error. */
REF_EXPORT int ref_dec_decode(vpx_codec_ctx_t *c, const unsigned char *data,
                              int len, unsigned char *out, int cap, int *w,
                              int *h) {
  vpx_codec_iter_t it = NULL;
  vpx_image_t *img;
  int p, n = 0;
  if (vpx_codec_decode(c, data, (unsigned)len, NULL, 0)) return -1;
  img = vpx_codec_get_frame(c, &it);
  if (!img) return 0;
  *w = img->d_w;
  *h = img->d_h;
  for (p = 0; p < 3; p++) {
    int pw = p ? (img->d_w + 1) / 2 : img->d_w;
    int ph = p ? (img->d_h + 1) / 2 : img->d_h;
    int y;
    for (y = 0; y < ph; y++) {
      if (n + pw > cap) return -1;
      memcpy(out + n, img->planes[p] + y * img->stride[p], pw);
      n += pw;
    }
  }
  return n;
}

REF_EXPORT void ref_dec_destroy(vpx_codec_ctx_t *c) {
  vpx_codec_destroy(c);
  free(c);
}

/* ---- encoder ---------------------------------------------------------- */

typedef struct {
  vpx_codec_ctx_t ctx;
  vpx_image_t img;
  int w, h;
} ref_enc;

/* Creates a libvpx VP8 encoder. rc_mode: 0 VBR, 1 CBR, 2 CQ. */
REF_EXPORT ref_enc *ref_enc_create(int w, int h, int fps, int kbps,
                                   int rc_mode, int kf_max, int error_res,
                                   int partitions, int cpu_used,
                                   int noise_sens, int sharpness, int min_q,
                                   int max_q, int lag) {
  ref_enc *e = calloc(1, sizeof(*e));
  vpx_codec_enc_cfg_t cfg;
  vpx_codec_enc_config_default(vpx_codec_vp8_cx(), &cfg, 0);
  cfg.g_w = w;
  cfg.g_h = h;
  cfg.g_timebase.num = 1;
  cfg.g_timebase.den = fps;
  cfg.rc_target_bitrate = kbps;
  cfg.rc_end_usage = rc_mode == 1 ? VPX_CBR : rc_mode == 2 ? VPX_CQ : VPX_VBR;
  cfg.kf_max_dist = kf_max;
  cfg.g_error_resilient = error_res;
  cfg.rc_min_quantizer = min_q;
  cfg.rc_max_quantizer = max_q;
  cfg.g_lag_in_frames = lag;
  cfg.g_threads = 1;
  if (vpx_codec_enc_init(&e->ctx, vpx_codec_vp8_cx(), &cfg, 0)) {
    free(e);
    return NULL;
  }
  vpx_codec_control(&e->ctx, VP8E_SET_TOKEN_PARTITIONS, partitions);
  vpx_codec_control(&e->ctx, VP8E_SET_CPUUSED, cpu_used);
  vpx_codec_control(&e->ctx, VP8E_SET_NOISE_SENSITIVITY, noise_sens);
  vpx_codec_control(&e->ctx, VP8E_SET_SHARPNESS, sharpness);
  vpx_codec_control(&e->ctx, VP8E_SET_ENABLEAUTOALTREF, lag > 0);
  if (rc_mode == 2) vpx_codec_control(&e->ctx, VP8E_SET_CQ_LEVEL, (min_q + max_q) / 2);
  vpx_img_wrap(&e->img, VPX_IMG_FMT_I420, w, h, 1, NULL);
  e->w = w;
  e->h = h;
  return e;
}

/* Encodes one tightly packed I420 frame (NULL to flush). Writes the
 * frames it produces back to back into out, each preceded by a 4-byte
 * little-endian length. Returns bytes written or -1. */
REF_EXPORT int ref_enc_encode(ref_enc *e, unsigned char *i420, long long pts,
                              int force_kf, int deadline_rt,
                              unsigned char *out, int cap) {
  vpx_codec_iter_t it = NULL;
  const vpx_codec_cx_pkt_t *pkt;
  int n = 0;
  vpx_image_t *img = NULL;
  if (i420) {
    int cw = (e->w + 1) / 2, ch = (e->h + 1) / 2;
    e->img.planes[0] = i420;
    e->img.planes[1] = i420 + e->w * e->h;
    e->img.planes[2] = i420 + e->w * e->h + cw * ch;
    e->img.stride[0] = e->w;
    e->img.stride[1] = e->img.stride[2] = cw;
    img = &e->img;
  }
  if (vpx_codec_encode(&e->ctx, img, pts, 1,
                       force_kf ? VPX_EFLAG_FORCE_KF : 0,
                       deadline_rt ? VPX_DL_REALTIME : VPX_DL_GOOD_QUALITY))
    return -1;
  while ((pkt = vpx_codec_get_cx_data(&e->ctx, &it)) != NULL) {
    int sz;
    if (pkt->kind != VPX_CODEC_CX_FRAME_PKT) continue;
    sz = (int)pkt->data.frame.sz;
    if (n + 4 + sz > cap) return -1;
    out[n] = sz & 255;
    out[n + 1] = (sz >> 8) & 255;
    out[n + 2] = (sz >> 16) & 255;
    out[n + 3] = (sz >> 24) & 255;
    memcpy(out + n + 4, pkt->data.frame.buf, sz);
    n += 4 + sz;
  }
  return n;
}

REF_EXPORT void ref_enc_destroy(ref_enc *e) {
  vpx_codec_destroy(&e->ctx);
  free(e);
}

/* ---- DSP wrappers over struct-taking functions ------------------------ */

#include "vp8/common/blockd.h"
#include "vp8/common/loopfilter.h"
#include "vp8/common/reconintra.h"
#include "vp8/common/reconintra4x4.h"
#include "vp8_rtcd.h"

/* 16x16 (size 16) or 8x8 (size 8) intra prediction. above[-1] is the
 * top-left pixel; left has `size` contiguous pixels. */
REF_EXPORT void ref_intra_mb(int size, int mode, unsigned char *above,
                             unsigned char *left, int up_avail,
                             int left_avail, unsigned char *dst, int stride) {
  MACROBLOCKD xd;
  MODE_INFO mi;
  memset(&xd, 0, sizeof(xd));
  memset(&mi, 0, sizeof(mi));
  vp8_init_intra_predictors();
  xd.mode_info_context = &mi;
  xd.up_available = up_avail;
  xd.left_available = left_avail;
  if (size == 16) {
    mi.mbmi.mode = mode;
    vp8_build_intra_predictors_mby_s(&xd, above, left, 1, dst, stride);
  } else {
    unsigned char vdst[8 * 8];
    mi.mbmi.uv_mode = mode;
    vp8_build_intra_predictors_mbuv_s(&xd, above, above, left, left, 1, dst,
                                      vdst, stride);
  }
}

/* 4x4 intra prediction; above has 8 pixels (above-right included). */
REF_EXPORT void ref_intra4x4(int mode, unsigned char *above,
                             unsigned char *left, unsigned char top_left,
                             unsigned char *dst, int stride) {
  vp8_init_intra4x4_predictors_internal();
  vp8_intra4x4_predict(above, left, 1, (B_PREDICTION_MODE)mode, dst, stride,
                       top_left);
}

/* Normal loop filters: kind 0 mbh, 1 mbv, 2 bh, 3 bv. u/v may be NULL. */
REF_EXPORT void ref_loop_filter(int kind, unsigned char *y, unsigned char *u,
                                unsigned char *v, int ystride, int uvstride,
                                int mblim, int blim, int lim, int hev) {
  unsigned char a[16], b[16], c[16], d[16];
  loop_filter_info lfi;
  memset(a, mblim, 16);
  memset(b, blim, 16);
  memset(c, lim, 16);
  memset(d, hev, 16);
  lfi.mblim = a;
  lfi.blim = b;
  lfi.lim = c;
  lfi.hev_thr = d;
  switch (kind) {
    case 0: vp8_loop_filter_mbh_c(y, u, v, ystride, uvstride, &lfi); break;
    case 1: vp8_loop_filter_mbv_c(y, u, v, ystride, uvstride, &lfi); break;
    case 2: vp8_loop_filter_bh_c(y, u, v, ystride, uvstride, &lfi); break;
    default: vp8_loop_filter_bv_c(y, u, v, ystride, uvstride, &lfi); break;
  }
}

/* Simple loop filters: kind 0 horizontal edge, 1 vertical edge, 2 bhs,
 * 3 bvs. */
REF_EXPORT void ref_loop_filter_simple(int kind, unsigned char *y,
                                       int ystride, int blim) {
  unsigned char b[16];
  memset(b, blim, 16);
  switch (kind) {
    case 0: vp8_loop_filter_simple_horizontal_edge_c(y, ystride, b); break;
    case 1: vp8_loop_filter_simple_vertical_edge_c(y, ystride, b); break;
    case 2: vp8_loop_filter_bhs_c(y, ystride, b); break;
    default: vp8_loop_filter_bvs_c(y, ystride, b); break;
  }
}
