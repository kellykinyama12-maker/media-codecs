/* vpx_ref_shim_vp8enc.c - test-only VP8 encoder exports for the libvpx
 * reference DLL: a configurable encoder (real-time deadline, temporal
 * layers, per-frame flags) and accessors for the encoder's internal state,
 * for the Dart cross-check tests (test/vp8/). Kept apart from
 * vpx_ref_shim.c because the encoder's private headers clash with the
 * decoder's.
 */
#include "./vpx_config.h"
#include <stddef.h>
#include <stdlib.h>
#include <string.h>
#include "vpx/vpx_encoder.h"
#include "vpx/vp8cx.h"

#include "vpx_util/vpx_timestamp.h"
#include "vp8/encoder/onyx_int.h"

#define REF_EXPORT __declspec(dllexport)

/* Mirrors the private structs of vp8/vp8_cx_iface.c up to `cpi`. */
typedef struct {
  struct vpx_codec_pkt_list *pkt_list;
  int cpu_used;
  unsigned int enable_auto_alt_ref;
  unsigned int noise_sensitivity;
  unsigned int Sharpness;
  unsigned int static_thresh;
  unsigned int token_partitions;
  unsigned int arnr_max_frames;
  unsigned int arnr_strength;
  unsigned int arnr_type;
  vp8e_tuning tuning;
  unsigned int cq_level;
  unsigned int rc_max_intra_bitrate_pct;
  unsigned int gf_cbr_boost_pct;
  unsigned int screen_content_mode;
} shim_vp8_extracfg;

typedef struct {
  vpx_codec_priv_t base;
  vpx_codec_enc_cfg_t cfg;
  shim_vp8_extracfg vp8_cfg;
  vpx_rational64_t timestamp_ratio;
  vpx_codec_pts_t pts_offset;
  unsigned char pts_offset_initialized;
  VP8_CONFIG oxcf;
  struct VP8_COMP *cpi;
} shim_vp8_alg_priv;

typedef struct {
  vpx_codec_ctx_t ctx;
  vpx_image_t img;
  int w, h;
} ref_vp8_enc;

static VP8_COMP *enc_cpi(ref_vp8_enc *e) {
  return ((shim_vp8_alg_priv *)e->ctx.priv)->cpi;
}

/* cfg layout (see Vp8EncoderConfig.toShimConfig in lib/src/vp8_dart):
 * 0 width, 1 height, 2 timebase num, 3 timebase den, 4 kbps,
 * 5 end usage (0 VBR, 1 CBR), 6 kf auto, 7 kf_min_dist, 8 kf_max_dist,
 * 9 error resilient, 10 dropframe thresh, 11 undershoot %, 12 overshoot %,
 * 13 buf ms, 14 initial buf ms, 15 optimal buf ms, 16 min q, 17 max q,
 * 18 profile, 19 threads, 20 cpu_used, 21 noise sensitivity,
 * 22 static thresh, 23 token partitions, 24 max intra bitrate %,
 * 25 screen content mode, 26 sharpness, 27 gf cbr boost %,
 * 28 ts_number_layers, 29 ts_periodicity, 30..34 ts_target_bitrate,
 * 35..39 ts_rate_decimator, 40..55 ts_layer_id. */
static void apply_cfg(vpx_codec_enc_cfg_t *cfg, const int *c) {
  int i;
  cfg->g_w = c[0];
  cfg->g_h = c[1];
  cfg->g_timebase.num = c[2];
  cfg->g_timebase.den = c[3];
  cfg->rc_target_bitrate = c[4];
  cfg->rc_end_usage = c[5] == 1 ? VPX_CBR : VPX_VBR;
  cfg->kf_mode = c[6] ? VPX_KF_AUTO : VPX_KF_DISABLED;
  cfg->kf_min_dist = c[7];
  cfg->kf_max_dist = c[8];
  cfg->g_error_resilient = c[9];
  cfg->rc_dropframe_thresh = c[10];
  cfg->rc_undershoot_pct = c[11];
  cfg->rc_overshoot_pct = c[12];
  cfg->rc_buf_sz = c[13];
  cfg->rc_buf_initial_sz = c[14];
  cfg->rc_buf_optimal_sz = c[15];
  cfg->rc_min_quantizer = c[16];
  cfg->rc_max_quantizer = c[17];
  cfg->g_profile = c[18];
  cfg->g_threads = c[19];
  cfg->g_lag_in_frames = 0;
  cfg->g_pass = VPX_RC_ONE_PASS;
  cfg->rc_resize_allowed = 0;
  cfg->ts_number_layers = c[28];
  cfg->ts_periodicity = c[29];
  for (i = 0; i < 5; i++) {
    cfg->ts_target_bitrate[i] = c[30 + i];
    cfg->ts_rate_decimator[i] = c[35 + i];
  }
  for (i = 0; i < 16; i++) cfg->ts_layer_id[i] = c[40 + i];
}

/* Creates a libvpx VP8 encoder and applies the controls in the order the
 * Dart encoder mirrors. */
REF_EXPORT ref_vp8_enc *ref_vp8_enc_create(const int *c, int n) {
  ref_vp8_enc *e;
  vpx_codec_enc_cfg_t cfg;
  if (n < 56) return NULL;
  e = calloc(1, sizeof(*e));
  vpx_codec_enc_config_default(vpx_codec_vp8_cx(), &cfg, 0);
  apply_cfg(&cfg, c);
  if (vpx_codec_enc_init(&e->ctx, vpx_codec_vp8_cx(), &cfg, 0)) {
    free(e);
    return NULL;
  }
  vpx_codec_control(&e->ctx, VP8E_SET_CPUUSED, c[20]);
  vpx_codec_control(&e->ctx, VP8E_SET_NOISE_SENSITIVITY, c[21]);
  vpx_codec_control(&e->ctx, VP8E_SET_STATIC_THRESHOLD, c[22]);
  vpx_codec_control(&e->ctx, VP8E_SET_TOKEN_PARTITIONS, c[23]);
  vpx_codec_control(&e->ctx, VP8E_SET_MAX_INTRA_BITRATE_PCT, c[24]);
  vpx_codec_control(&e->ctx, VP8E_SET_SCREEN_CONTENT_MODE, c[25]);
  vpx_codec_control(&e->ctx, VP8E_SET_SHARPNESS, c[26]);
  vpx_codec_control(&e->ctx, VP8E_SET_GF_CBR_BOOST_PCT, c[27]);
  e->w = c[0];
  e->h = c[1];
  return e;
}

/* vpx_codec_enc_config_set with a new cfg array (same layout). */
REF_EXPORT int ref_vp8_enc_set_config(ref_vp8_enc *e, const int *c, int n) {
  vpx_codec_enc_cfg_t cfg = *e->ctx.config.enc;
  if (n < 56) return -1;
  apply_cfg(&cfg, c);
  return vpx_codec_enc_config_set(&e->ctx, &cfg);
}

/* Encodes one I420 frame (realtime deadline) with VP8_EFLAG_* flags; a
 * layer_id >= 0 is set with VP8E_SET_TEMPORAL_LAYER_ID first. Writes the
 * frame packets back to back into out. Returns bytes written (0 if
 * dropped) or -1. */
REF_EXPORT int ref_vp8_enc_encode(ref_vp8_enc *e, unsigned char *y,
                                  unsigned char *u, unsigned char *v,
                                  int ystride, int uvstride, long long pts,
                                  int duration, int flags, int layer_id,
                                  unsigned char *out, int cap) {
  vpx_codec_iter_t it = NULL;
  const vpx_codec_cx_pkt_t *pkt;
  int n = 0;
  vpx_img_wrap(&e->img, VPX_IMG_FMT_I420, e->w, e->h, 1, y);
  e->img.planes[0] = y;
  e->img.planes[1] = u;
  e->img.planes[2] = v;
  e->img.stride[0] = ystride;
  e->img.stride[1] = e->img.stride[2] = uvstride;
  if (layer_id >= 0)
    vpx_codec_control(&e->ctx, VP8E_SET_TEMPORAL_LAYER_ID, layer_id);
  if (vpx_codec_encode(&e->ctx, &e->img, pts, duration, flags,
                       VPX_DL_REALTIME))
    return -1;
  while ((pkt = vpx_codec_get_cx_data(&e->ctx, &it)) != NULL) {
    int sz;
    if (pkt->kind != VPX_CODEC_CX_FRAME_PKT) continue;
    sz = (int)pkt->data.frame.sz;
    if (n + sz > cap) return -1;
    memcpy(out + n, pkt->data.frame.buf, sz);
    n += sz;
  }
  return n;
}

REF_EXPORT void ref_vp8_enc_destroy(ref_vp8_enc *e) {
  vpx_codec_destroy(&e->ctx);
  free(e);
}

/* Internal state, in the layout of Vp8Encoder.debugInfo. */
REF_EXPORT int ref_vp8_enc_info(ref_vp8_enc *e, int *o) {
  VP8_COMP *cpi = enc_cpi(e);
  VP8_COMMON *cm = &cpi->common;
  int n = 0;
  o[n++] = cm->last_frame_type;
  o[n++] = cm->base_qindex;
  o[n++] = cm->filter_level;
  o[n++] = cpi->this_frame_target;
  o[n++] = cpi->projected_frame_size;
  o[n++] = (int)cpi->buffer_level;
  o[n++] = (int)cpi->bits_off_target;
  o[n++] = cpi->active_worst_quality;
  o[n++] = cpi->active_best_quality;
  o[n++] = (int)(cpi->rate_correction_factor * 1000000);
  o[n++] = (int)(cpi->key_frame_rate_correction_factor * 1000000);
  o[n++] = cpi->Speed;
  o[n++] = (int)cm->current_video_frame;
  o[n++] = (int)cpi->frames_since_key;
  o[n++] = cpi->mb.e_mbd.segmentation_enabled;
  o[n++] = cpi->prob_skip_false;
  o[n++] = cpi->prob_intra_coded;
  o[n++] = cpi->prob_last_coded;
  o[n++] = cpi->prob_gf_coded;
  o[n++] = cm->lst_fb_idx;
  o[n++] = cm->gld_fb_idx;
  o[n++] = cm->alt_fb_idx;
  o[n++] = (int)cpi->current_layer;
  o[n++] = cpi->per_frame_bandwidth;
  o[n++] = cpi->av_per_frame_bandwidth;
  o[n++] = cpi->ni_av_qi;
  o[n++] = cpi->avg_frame_qindex;
  o[n++] = cpi->cyclic_refresh_mode_index;
  o[n++] = cpi->zeromv_count;
  o[n++] = cpi->frames_till_gf_update_due;
  o[n++] = cpi->gf_active_count;
  o[n++] = cm->sharpness_level;
  o[n++] = cpi->decimation_factor;
  o[n++] = cpi->mb.skip_true_count;
  o[n++] = cpi->mb.errorperbit;
  o[n++] = cpi->RDMULT;
  o[n++] = (int)(cpi->framerate * 1000);
  o[n++] = cpi->closest_reference_frame;
  o[n++] = cpi->ref_frame_flags;
  o[n++] = (int)cpi->temporal_pattern_counter;
  o[n++] = (int)(cpi->gf_rate_correction_factor * 1000000);
  o[n++] = cm->y2dc_delta_q;
  o[n++] = cm->uvdc_delta_q;
  o[n++] = cpi->last_skip_false_probs[0];
  return n;
}

/* Mode info, 8 ints per macroblock: mode, uv mode, reference, mv row,
 * mv col, skip, segment, partitioning. Returns the count or -1. */
REF_EXPORT int ref_vp8_enc_mode_info(ref_vp8_enc *e, int *o, int cap) {
  VP8_COMMON *cm = &enc_cpi(e)->common;
  int r, c, n = 0;
  if (cm->mb_rows * cm->mb_cols * 8 > cap) return -1;
  for (r = 0; r < cm->mb_rows; r++) {
    for (c = 0; c < cm->mb_cols; c++) {
      const MB_MODE_INFO *m = &cm->mi[r * cm->mode_info_stride + c].mbmi;
      o[n++] = m->mode;
      o[n++] = m->uv_mode;
      o[n++] = m->ref_frame;
      o[n++] = m->mv.as_mv.row;
      o[n++] = m->mv.as_mv.col;
      o[n++] = m->mb_skip_coeff;
      o[n++] = m->segment_id;
      o[n++] = m->partitioning;
    }
  }
  return n;
}

/* The last encoded frame (cm->frame_to_show), cropped I420. */
REF_EXPORT int ref_vp8_enc_recon(ref_vp8_enc *e, unsigned char *out, int cap) {
  VP8_COMMON *cm = &enc_cpi(e)->common;
  const YV12_BUFFER_CONFIG *f = cm->frame_to_show;
  int w = cm->Width, h = cm->Height, cw = (w + 1) / 2, ch = (h + 1) / 2;
  int r, n = 0;
  if (!f || w * h + 2 * cw * ch > cap) return -1;
  for (r = 0; r < h; r++, n += w) memcpy(out + n, f->y_buffer + r * f->y_stride, w);
  for (r = 0; r < ch; r++, n += cw)
    memcpy(out + n, f->u_buffer + r * f->uv_stride, cw);
  for (r = 0; r < ch; r++, n += cw)
    memcpy(out + n, f->v_buffer + r * f->uv_stride, cw);
  return n;
}
