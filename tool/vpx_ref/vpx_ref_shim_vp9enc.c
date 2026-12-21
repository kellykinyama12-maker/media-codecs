/* vpx_ref_shim_vp9enc.c - test-only VP9 encoder exports for the libvpx
 * reference DLL: a flat encode entry point and accessors for the encoder's
 * internal state, for the Dart cross-check tests (test/vp9/). Kept apart
 * from the other shims because the encoder's and decoder's private
 * vpx_codec_alg_priv definitions clash.
 */
#include <stddef.h>
#include <stdlib.h>
#include <string.h>
#include "vpx/vpx_encoder.h"
#include "vpx/vp8cx.h"

#include "vp9/common/vp9_onyxc_int.h"
#include "vp9/encoder/vp9_encoder.h"
#include "vp9/encoder/vp9_aq_cyclicrefresh.h"
#include "vp9_rtcd.h"
#include "vp9/common/vp9_scan.h"
#include "vpx_dsp_rtcd.h"

#define REF_EXPORT __declspec(dllexport)

/* Mirrors the private structs of vp9/vp9_cx_iface.c up to `cpi`. */
typedef struct {
  int cpu_used;
  unsigned int enable_auto_alt_ref;
  unsigned int noise_sensitivity;
  unsigned int sharpness;
  unsigned int static_thresh;
  unsigned int tile_columns;
  unsigned int tile_rows;
  unsigned int enable_tpl_model;
  unsigned int enable_keyframe_filtering;
  unsigned int arnr_max_frames;
  unsigned int arnr_strength;
  unsigned int min_gf_interval;
  unsigned int max_gf_interval;
  vp8e_tuning tuning;
  unsigned int cq_level;
  unsigned int rc_max_intra_bitrate_pct;
  unsigned int rc_max_inter_bitrate_pct;
  unsigned int gf_cbr_boost_pct;
  unsigned int lossless;
  unsigned int target_level;
  unsigned int frame_parallel_decoding_mode;
  AQ_MODE aq_mode;
  int alt_ref_aq;
  unsigned int frame_periodic_boost;
  vpx_bit_depth_t bit_depth;
  vp9e_tune_content content;
  vpx_color_space_t color_space;
  vpx_color_range_t color_range;
  int render_width;
  int render_height;
  unsigned int row_mt;
  unsigned int motion_vector_unit_test;
  int delta_q_uv;
} shim_extracfg;

typedef struct {
  vpx_codec_priv_t base;
  vpx_codec_enc_cfg_t cfg;
  shim_extracfg extra_cfg;
  vpx_codec_pts_t pts_offset;
  unsigned char pts_offset_initialized;
  VP9EncoderConfig oxcf;
  VP9_COMP *cpi;
} shim_alg_priv;

typedef struct {
  vpx_codec_ctx_t ctx;
  vpx_image_t img;
  int w, h;
} ref_vp9_enc;

static VP9_COMP *enc_cpi(ref_vp9_enc *e) {
  return ((shim_alg_priv *)e->ctx.priv)->cpi;
}

/* Creates a libvpx VP9 encoder (one pass, single thread, no lag). cfg:
 * 0 width, 1 height, 2 timebase num, 3 timebase den, 4 kbps,
 * 5 end usage (0 VBR, 1 CBR), 6 kf mode (0 auto, 1 disabled),
 * 7 kf_max_dist, 8 kf_min_dist, 9 cpu_used, 10 aq_mode, 11 min_q, 12 max_q,
 * 13 undershoot %, 14 overshoot %, 15 buf ms, 16 initial buf ms,
 * 17 optimal buf ms, 18 dropframe thresh, 19 log2 tile columns,
 * 20 frame parallel decoding, 21 error resilient,
 * 22 max intra bitrate %, 23 noise sensitivity, 24 sharpness,
 * 25 static thresh, 26 tune content. */
REF_EXPORT ref_vp9_enc *ref_vp9_enc_create(const int *c, int n) {
  ref_vp9_enc *e = calloc(1, sizeof(*e));
  vpx_codec_enc_cfg_t cfg;
  if (n < 27) return NULL;
  vpx_codec_enc_config_default(vpx_codec_vp9_cx(), &cfg, 0);
  cfg.g_w = c[0];
  cfg.g_h = c[1];
  cfg.g_timebase.num = c[2];
  cfg.g_timebase.den = c[3];
  cfg.rc_target_bitrate = c[4];
  cfg.rc_end_usage = c[5] == 1 ? VPX_CBR : VPX_VBR;
  cfg.kf_mode = c[6] ? VPX_KF_DISABLED : VPX_KF_AUTO;
  cfg.kf_max_dist = c[7];
  cfg.kf_min_dist = c[8];
  cfg.rc_min_quantizer = c[11];
  cfg.rc_max_quantizer = c[12];
  cfg.rc_undershoot_pct = c[13];
  cfg.rc_overshoot_pct = c[14];
  cfg.rc_buf_sz = c[15];
  cfg.rc_buf_initial_sz = c[16];
  cfg.rc_buf_optimal_sz = c[17];
  cfg.rc_dropframe_thresh = c[18];
  cfg.g_error_resilient = c[21];
  cfg.g_lag_in_frames = 0;
  cfg.g_threads = 1;
  cfg.g_pass = VPX_RC_ONE_PASS;
  if (vpx_codec_enc_init(&e->ctx, vpx_codec_vp9_cx(), &cfg, 0)) {
    free(e);
    return NULL;
  }
  vpx_codec_control(&e->ctx, VP8E_SET_CPUUSED, c[9]);
  vpx_codec_control(&e->ctx, VP9E_SET_AQ_MODE, c[10]);
  vpx_codec_control(&e->ctx, VP9E_SET_TILE_COLUMNS, c[19]);
  vpx_codec_control(&e->ctx, VP9E_SET_FRAME_PARALLEL_DECODING, c[20]);
  vpx_codec_control(&e->ctx, VP8E_SET_MAX_INTRA_BITRATE_PCT, c[22]);
  vpx_codec_control(&e->ctx, VP9E_SET_NOISE_SENSITIVITY, c[23]);
  vpx_codec_control(&e->ctx, VP8E_SET_SHARPNESS, c[24]);
  vpx_codec_control(&e->ctx, VP8E_SET_STATIC_THRESHOLD, c[25]);
  vpx_codec_control(&e->ctx, VP9E_SET_TUNE_CONTENT, c[26]);
  e->w = c[0];
  e->h = c[1];
  return e;
}

/* Changes the target bitrate (kbps). Returns 0 on success. */
REF_EXPORT int ref_vp9_enc_set_bitrate(ref_vp9_enc *e, int kbps) {
  vpx_codec_enc_cfg_t cfg = *e->ctx.config.enc;
  cfg.rc_target_bitrate = kbps;
  return vpx_codec_enc_config_set(&e->ctx, &cfg);
}

/* Encodes one I420 frame (realtime deadline). Writes the frame packets
 * back to back into out. Returns bytes written (0 if dropped) or -1. */
REF_EXPORT int ref_vp9_enc_encode(ref_vp9_enc *e, unsigned char *y,
                                  unsigned char *u, unsigned char *v,
                                  int y_stride, int uv_stride, long long pts,
                                  int duration, int force_kf,
                                  unsigned char *out, int cap) {
  vpx_codec_iter_t it = NULL;
  const vpx_codec_cx_pkt_t *pkt;
  int n = 0;
  vpx_img_wrap(&e->img, VPX_IMG_FMT_I420, e->w, e->h, 1, y);
  e->img.planes[0] = y;
  e->img.planes[1] = u;
  e->img.planes[2] = v;
  e->img.stride[0] = y_stride;
  e->img.stride[1] = e->img.stride[2] = uv_stride;
  if (vpx_codec_encode(&e->ctx, &e->img, pts, duration,
                       force_kf ? VPX_EFLAG_FORCE_KF : 0, VPX_DL_REALTIME))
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

REF_EXPORT void ref_vp9_enc_destroy(ref_vp9_enc *e) {
  vpx_codec_destroy(&e->ctx);
  free(e);
}

/* ---- encoder internals (for debugging the Dart port) ------------------ */

/* State after the most recent encode, into out[0..63]:
 * 0 frame_type, 1 base_qindex, 2 lf.filter_level, 3 tx_mode,
 * 4 interp_filter, 5 seg.enabled, 6 rc.this_frame_target,
 * 7 rc.projected_frame_size, 8 rc.buffer_level (low 32 bits),
 * 9 rc.bits_off_target (low 32), 10 rc.avg_frame_qindex[KEY],
 * 11 rc.avg_frame_qindex[INTER], 12 rc.frames_to_key,
 * 13 rc.frames_since_key, 14 rc.avg_frame_bandwidth,
 * 15 rc.last_q[KEY], 16 rc.last_q[INTER], 17 rc.rate_correction_factors
 * [INTER_NORMAL] * 1e6, 18 [KF_STD] * 1e6, 19 rc.worst_quality,
 * 20 rc.best_quality, 21 sf.partition_search_type,
 * 22 cr.percent_refresh, 23 cr.sb_index, 24 cr.rdmult, 25 cr.qindex_delta[1],
 * 26 cr.qindex_delta[2], 27 allow_high_precision_mv, 28 reference_mode,
 * 29 cm.current_video_frame, 30 rc.high_source_sad, 31 rc.avg_source_sad
 * (low 32), 32 refresh_golden_frame, 33 rc.frames_till_gf_update_due,
 * 34 rc.baseline_gf_interval, 35 rc.rc_1_frame, 36 rc.rc_2_frame,
 * 37 rc.q_1_frame, 38 rc.q_2_frame, 39 framerate * 1000,
 * 40 cpi->rc.this_key_frame_forced, 41 rc.optimal_buffer_level (low 32),
 * 42 rc.maximum_buffer_size (low 32), 43 cr.actual_num_seg1_blocks,
 * 44 cr.actual_num_seg2_blocks, 45 refresh_frame_context,
 * 46 frame_context_idx, 47 cr.apply_cyclic_refresh, 48 rc.sb64_target_rate,
 * 49 rdmult (cpi->rd.RDMULT), 50 sf.use_nonrd_pick_mode,
 * 51 rc.last_frame_dropped, 52 frame_parallel_decoding_mode. */
REF_EXPORT int ref_vp9_enc_info(ref_vp9_enc *e, int *out) {
  VP9_COMP *cpi = enc_cpi(e);
  VP9_COMMON *cm = &cpi->common;
  RATE_CONTROL *rc = &cpi->rc;
  CYCLIC_REFRESH *cr = cpi->cyclic_refresh;
  int n = 0;
  out[n++] = cm->frame_type;
  out[n++] = cm->base_qindex;
  out[n++] = cm->lf.filter_level;
  out[n++] = cm->tx_mode;
  out[n++] = cm->interp_filter;
  out[n++] = cm->seg.enabled;
  out[n++] = rc->this_frame_target;
  out[n++] = rc->projected_frame_size;
  out[n++] = (int)rc->buffer_level;
  out[n++] = (int)rc->bits_off_target;
  out[n++] = rc->avg_frame_qindex[KEY_FRAME];
  out[n++] = rc->avg_frame_qindex[INTER_FRAME];
  out[n++] = rc->frames_to_key;
  out[n++] = rc->frames_since_key;
  out[n++] = rc->avg_frame_bandwidth;
  out[n++] = rc->last_q[KEY_FRAME];
  out[n++] = rc->last_q[INTER_FRAME];
  out[n++] = (int)(rc->rate_correction_factors[INTER_NORMAL] * 1e6);
  out[n++] = (int)(rc->rate_correction_factors[KF_STD] * 1e6);
  out[n++] = rc->worst_quality;
  out[n++] = rc->best_quality;
  out[n++] = cpi->sf.partition_search_type;
  out[n++] = cr ? cr->percent_refresh : 0;
  out[n++] = cr ? cr->sb_index : 0;
  out[n++] = cr ? cr->rdmult : 0;
  out[n++] = cr ? cr->qindex_delta[1] : 0;
  out[n++] = cr ? cr->qindex_delta[2] : 0;
  out[n++] = cm->allow_high_precision_mv;
  out[n++] = cm->reference_mode;
  out[n++] = (int)cm->current_video_frame;
  out[n++] = rc->high_source_sad;
  out[n++] = (int)rc->avg_source_sad;
  out[n++] = cpi->refresh_golden_frame;
  out[n++] = rc->frames_till_gf_update_due;
  out[n++] = rc->baseline_gf_interval;
  out[n++] = rc->rc_1_frame;
  out[n++] = rc->rc_2_frame;
  out[n++] = rc->q_1_frame;
  out[n++] = rc->q_2_frame;
  out[n++] = (int)(cpi->framerate * 1000);
  out[n++] = rc->this_key_frame_forced;
  out[n++] = (int)rc->optimal_buffer_level;
  out[n++] = (int)rc->maximum_buffer_size;
  out[n++] = cr ? cr->actual_num_seg1_blocks : 0;
  out[n++] = cr ? cr->actual_num_seg2_blocks : 0;
  out[n++] = cm->refresh_frame_context;
  out[n++] = (int)cm->frame_context_idx;
  out[n++] = cr ? cr->apply_cyclic_refresh : 0;
  out[n++] = rc->sb64_target_rate;
  out[n++] = cpi->rd.RDMULT;
  out[n++] = cpi->sf.use_nonrd_pick_mode;
  out[n++] = cpi->last_frame_dropped;
  out[n++] = cm->frame_parallel_decoding_mode;
  return n;
}

/* Mode info of the last encoded frame, 16 ints per mi (as
 * ref_vp9_mode_info in vpx_ref_shim_vp9.c). */
REF_EXPORT int ref_vp9_enc_mode_info(ref_vp9_enc *e, int *out, int cap) {
  VP9_COMMON *cm = &enc_cpi(e)->common;
  int r, col, n = 0;
  if (cap < cm->mi_rows * cm->mi_cols * 16) return -1;
  for (r = 0; r < cm->mi_rows; r++) {
    for (col = 0; col < cm->mi_cols; col++) {
      /* The frame's grid is prev_mi_grid_visible after the swap of a shown
       * frame. */
      const MODE_INFO *mi = cm->prev_mi_grid_visible[r * cm->mi_stride + col];
      int k;
      out[n++] = mi->sb_type;
      out[n++] = mi->mode;
      out[n++] = mi->uv_mode;
      out[n++] = mi->tx_size;
      out[n++] = mi->skip;
      out[n++] = mi->segment_id;
      out[n++] = mi->ref_frame[0];
      out[n++] = mi->ref_frame[1];
      out[n++] = mi->interp_filter;
      out[n++] = mi->mv[0].as_mv.row;
      out[n++] = mi->mv[0].as_mv.col;
      out[n++] = mi->mv[1].as_mv.row;
      out[n++] = mi->mv[1].as_mv.col;
      for (k = 1; k < 4; k++)
        out[n++] = mi->sb_type < BLOCK_8X8 ? mi->bmi[k].as_mode : -1;
    }
  }
  return n;
}

/* The reconstruction of the last encoded frame (after the loop filter),
 * cropped 8-bit planes back to back. */
REF_EXPORT int ref_vp9_enc_recon(ref_vp9_enc *e, unsigned char *out, int cap) {
  VP9_COMMON *cm = &enc_cpi(e)->common;
  const YV12_BUFFER_CONFIG *b = &cm->buffer_pool->frame_bufs[cm->new_fb_idx].buf;
  int p, y, n = 0;
  for (p = 0; p < 3; p++) {
    const unsigned char *src = p == 0 ? b->y_buffer : p == 1 ? b->u_buffer
                                                             : b->v_buffer;
    const int stride = p ? b->uv_stride : b->y_stride;
    const int pw = p ? b->uv_crop_width : b->y_crop_width;
    const int ph = p ? b->uv_crop_height : b->y_crop_height;
    for (y = 0; y < ph; y++) {
      if (n + pw > cap) return -1;
      memcpy(out + n, src + y * stride, pw);
      n += pw;
    }
  }
  return n;
}

/* The segmentation map of the last encoded frame (mi_rows x mi_cols) and
 * the cyclic refresh map. Returns the count per map. */
REF_EXPORT int ref_vp9_enc_seg_map(ref_vp9_enc *e, unsigned char *seg,
                                   signed char *cr_map, int cap) {
  VP9_COMP *cpi = enc_cpi(e);
  VP9_COMMON *cm = &cpi->common;
  const int n = cm->mi_rows * cm->mi_cols;
  if (cap < n) return -1;
  memcpy(seg, cpi->segmentation_map, n);
  if (cpi->cyclic_refresh && cpi->cyclic_refresh->map)
    memcpy(cr_map, cpi->cyclic_refresh->map, n);
  return n;
}

/* cm->fc (which < 0) or frame_contexts[which] as FRAME_CONTEXT bytes. */
REF_EXPORT int ref_vp9_enc_frame_context(ref_vp9_enc *e, int which,
                                         unsigned char *out) {
  VP9_COMMON *cm = &enc_cpi(e)->common;
  const FRAME_CONTEXT *fc = which < 0 ? cm->fc : &cm->frame_contexts[which];
  const int n = (int)offsetof(FRAME_CONTEXT, initialized);
  memcpy(out, fc, n);
  return n;
}

/* The speed features in effect, a selection into out. */
REF_EXPORT int ref_vp9_enc_speed_features(ref_vp9_enc *e, int *out) {
  VP9_COMP *cpi = enc_cpi(e);
  SPEED_FEATURES *sf = &cpi->sf;
  int n = 0;
  out[n++] = sf->partition_search_type;
  out[n++] = sf->mv.search_method;
  out[n++] = sf->mv.subpel_search_method;
  out[n++] = sf->mv.subpel_force_stop;
  out[n++] = sf->tx_size_search_method;
  out[n++] = sf->use_nonrd_pick_mode;
  out[n++] = sf->lpf_pick;
  out[n++] = sf->short_circuit_low_temp_var;
  out[n++] = sf->use_source_sad;
  out[n++] = sf->use_altref_onepass;
  out[n++] = sf->variance_part_thresh_mult;
  out[n++] = sf->cb_pred_filter_search;
  out[n++] = sf->use_compound_nonrd_pickmode;
  out[n++] = sf->nonrd_keyframe;
  out[n++] = sf->reuse_inter_pred_sby;
  out[n++] = sf->mv.reduce_first_step_size;
  out[n++] = sf->mv.fullpel_search_step_param;
  out[n++] = cpi->oxcf.speed;
  out[n++] = cpi->oxcf.mode;
  out[n++] = cpi->noise_estimate.enabled;
  out[n++] = cpi->use_skin_detection;
  out[n++] = cpi->compute_source_sad_onepass;
  return n;
}

/* ---- leaf-function wrappers ------------------------------------------- */

/* Runs a quantizer on n coefficients. which: 0 vp9_quantize_fp,
 * 1 vp9_quantize_fp_32x32, 2 vpx_quantize_b, 3 vpx_quantize_b_32x32.
 * params: 7 [dc, ac] pairs: zbin, round, quant, quant_shift, round_fp,
 * quant_fp, dequant. Returns the eob. */
REF_EXPORT int ref_vp9_quantize(int which, const tran_low_t *coeff, int n,
                                const int16_t *params, const int16_t *scan,
                                tran_low_t *qcoeff, tran_low_t *dqcoeff) {
  struct macroblock_plane p;
  ScanOrder so;
  int16_t prm[7][8];
  uint16_t eob = 0;
  int i, k;
  for (i = 0; i < 7; i++)
    for (k = 0; k < 8; k++) prm[i][k] = params[2 * i + (k > 0)];
  memset(&p, 0, sizeof(p));
  p.zbin = prm[0];
  p.round = prm[1];
  p.quant = prm[2];
  p.quant_shift = prm[3];
  p.round_fp = prm[4];
  p.quant_fp = prm[5];
  so.scan = scan;
  so.iscan = NULL;
  so.neighbors = NULL;
  switch (which) {
    case 0:
      vp9_quantize_fp_c(coeff, n, &p, qcoeff, dqcoeff, prm[6], &eob, &so);
      break;
    case 1:
      vp9_quantize_fp_32x32_c(coeff, n, &p, qcoeff, dqcoeff, prm[6], &eob,
                              &so);
      break;
    case 2:
      vpx_quantize_b_c(coeff, n, &p, qcoeff, dqcoeff, prm[6], &eob, &so);
      break;
    default:
      vpx_quantize_b_32x32_c(coeff, &p, qcoeff, dqcoeff, prm[6], &eob, &so);
      break;
  }
  return eob;
}
