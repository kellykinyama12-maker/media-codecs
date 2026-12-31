/* vpx_ref_shim_vp9.c - test-only VP9 exports for the libvpx reference DLL:
 * a flat decode entry point and accessors for the decoder's internal state,
 * for the Dart cross-check tests (test/vp9/). Kept apart from
 * vpx_ref_shim.c because VP8 and VP9 internal headers clash.
 */
#include <stddef.h>
#include <stdlib.h>
#include <string.h>
#include "vpx/vpx_decoder.h"
#include "vpx/vp8dx.h"

#define REF_EXPORT __declspec(dllexport)

#include "vp9/common/vp9_onyxc_int.h"
#include "vp9/decoder/vp9_decoder.h"
#include "vp9/vp9_dx_iface.h"

/* ---- VP9 decoder ------------------------------------------------------ */

REF_EXPORT vpx_codec_ctx_t *ref_vp9_dec_create(void) {
  vpx_codec_ctx_t *c = calloc(1, sizeof(*c));
  vpx_codec_dec_cfg_t cfg = {1, 0, 0};
  if (vpx_codec_dec_init(c, vpx_codec_vp9_dx(), &cfg, 0)) {
    free(c);
    return NULL;
  }
  return c;
}

/* Decodes one VP9 frame (a superframe may hold several, at most one shown);
 * copies the shown image's cropped planes (8-bit) to out. Chroma planes are
 * ((d_w + xs) >> xs) x ((d_h + ys) >> ys). Returns bytes written, 0 if no
 * frame is shown, -1 on error, -2 if the image is not 8-bit. */
REF_EXPORT int ref_vp9_dec_decode(vpx_codec_ctx_t *c, const unsigned char *data,
                                  int len, unsigned char *out, int cap, int *w,
                                  int *h, int *xs, int *ys) {
  vpx_codec_iter_t it = NULL;
  vpx_image_t *img;
  int p, n = 0;
  if (vpx_codec_decode(c, data, (unsigned)len, NULL, 0)) return -1;
  img = vpx_codec_get_frame(c, &it);
  if (!img) return 0;
  if (img->fmt & VPX_IMG_FMT_HIGHBITDEPTH) return -2;
  *w = img->d_w;
  *h = img->d_h;
  *xs = img->x_chroma_shift;
  *ys = img->y_chroma_shift;
  for (p = 0; p < 3; p++) {
    int pw = p ? (img->d_w + img->x_chroma_shift) >> img->x_chroma_shift
               : img->d_w;
    int ph = p ? (img->d_h + img->y_chroma_shift) >> img->y_chroma_shift
               : img->d_h;
    int y;
    for (y = 0; y < ph; y++) {
      if (n + pw > cap) return -1;
      memcpy(out + n, img->planes[p] + y * img->stride[p], pw);
      n += pw;
    }
  }
  return n;
}

/* ---- VP9 decoder internals (for debugging the Dart port) -------------- */


static VP9_COMMON *vp9_cm(vpx_codec_ctx_t *c) {
  return &((vpx_codec_alg_priv_t *)c->priv)->pbi->common;
}

/* Header and state of the most recently decoded frame, into out[0..63]:
 * 0 frame_type, 1 show_frame, 2 intra_only, 3 width, 4 height,
 * 5 base_qindex, 6 y_dc_delta_q, 7 uv_dc_delta_q, 8 uv_ac_delta_q,
 * 9 lf.filter_level, 10 lf.sharpness_level, 11 tx_mode, 12 interp_filter,
 * 13 reference_mode, 14 allow_high_precision_mv, 15 refresh_frame_context,
 * 16 frame_parallel_decoding_mode, 17 frame_context_idx,
 * 18 log2_tile_cols, 19 log2_tile_rows, 20 seg.enabled, 21 seg.update_map,
 * 22 seg.temporal_update, 23 error_resilient_mode, 24 show_existing_frame,
 * 25 mi_rows, 26 mi_cols, 27 subsampling_x, 28 subsampling_y,
 * 29 lf.mode_ref_delta_enabled, 30..33 lf.ref_deltas, 34..35 lf.mode_deltas,
 * 36 profile, 37 bit_depth, 38 use_prev_frame_mvs, 39 reset_frame_context,
 * 40..42 ref_frame_sign_bias[LAST..ALTREF], 43..50 ref_frame_map[0..7],
 * 51 new_fb_idx, 52 current_video_frame. Returns the count written. */
REF_EXPORT int ref_vp9_frame_info(vpx_codec_ctx_t *c, int *out) {
  VP9_COMMON *cm = vp9_cm(c);
  int i, n = 0;
  out[n++] = cm->frame_type;
  out[n++] = cm->show_frame;
  out[n++] = cm->intra_only;
  out[n++] = cm->width;
  out[n++] = cm->height;
  out[n++] = cm->base_qindex;
  out[n++] = cm->y_dc_delta_q;
  out[n++] = cm->uv_dc_delta_q;
  out[n++] = cm->uv_ac_delta_q;
  out[n++] = cm->lf.filter_level;
  out[n++] = cm->lf.sharpness_level;
  out[n++] = cm->tx_mode;
  out[n++] = cm->interp_filter;
  out[n++] = cm->reference_mode;
  out[n++] = cm->allow_high_precision_mv;
  out[n++] = cm->refresh_frame_context;
  out[n++] = cm->frame_parallel_decoding_mode;
  out[n++] = (int)cm->frame_context_idx;
  out[n++] = cm->log2_tile_cols;
  out[n++] = cm->log2_tile_rows;
  out[n++] = cm->seg.enabled;
  out[n++] = cm->seg.update_map;
  out[n++] = cm->seg.temporal_update;
  out[n++] = cm->error_resilient_mode;
  out[n++] = cm->show_existing_frame;
  out[n++] = cm->mi_rows;
  out[n++] = cm->mi_cols;
  out[n++] = cm->subsampling_x;
  out[n++] = cm->subsampling_y;
  out[n++] = cm->lf.mode_ref_delta_enabled;
  for (i = 0; i < MAX_REF_LF_DELTAS; i++) out[n++] = cm->lf.ref_deltas[i];
  for (i = 0; i < MAX_MODE_LF_DELTAS; i++) out[n++] = cm->lf.mode_deltas[i];
  out[n++] = cm->profile;
  out[n++] = cm->bit_depth;
  out[n++] = cm->use_prev_frame_mvs;
  out[n++] = cm->reset_frame_context;
  for (i = LAST_FRAME; i <= ALTREF_FRAME; i++)
    out[n++] = cm->ref_frame_sign_bias[i];
  for (i = 0; i < REF_FRAMES; i++) out[n++] = cm->ref_frame_map[i];
  out[n++] = cm->new_fb_idx;
  out[n++] = (int)cm->current_video_frame;
  return n;
}

/* The current frame context (cm->fc: after the frame's compressed-header
 * updates and, if enabled, backward adaptation) as raw FRAME_CONTEXT bytes
 * up to `initialized`. With which >= 0, frame_contexts[which] instead.
 * Returns the byte count. */
REF_EXPORT int ref_vp9_frame_context(vpx_codec_ctx_t *c, int which,
                                     unsigned char *out) {
  VP9_COMMON *cm = vp9_cm(c);
  const FRAME_CONTEXT *fc = which < 0 ? cm->fc : &cm->frame_contexts[which];
  const int n = (int)offsetof(FRAME_CONTEXT, initialized);
  memcpy(out, fc, n);
  return n;
}

/* Mode info of the last decoded frame, 16 ints per 8x8 mi position in
 * raster order (mi_rows x mi_cols): sb_type, mode, uv_mode, tx_size, skip,
 * segment_id, ref_frame[0], ref_frame[1], interp_filter, mv[0].row,
 * mv[0].col, mv[1].row, mv[1].col, and for sub8x8 blocks the modes of
 * bmi[1..3] (else -1). Returns the int count, or -1 if cap is too small. */
REF_EXPORT int ref_vp9_mode_info(vpx_codec_ctx_t *c, int *out, int cap) {
  VP9_COMMON *cm = vp9_cm(c);
  int r, col, n = 0;
  if (cap < cm->mi_rows * cm->mi_cols * 16) return -1;
  for (r = 0; r < cm->mi_rows; r++) {
    for (col = 0; col < cm->mi_cols; col++) {
      const MODE_INFO *mi = cm->mi_grid_visible[r * cm->mi_stride + col];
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

/* The most recently decoded frame (cm->frame_to_show, shown or not), after
 * the loop filter: cropped 8-bit planes as in ref_vp9_dec_decode. */
REF_EXPORT int ref_vp9_last_frame(vpx_codec_ctx_t *c, unsigned char *out,
                                  int cap, int *w, int *h) {
  VP9_COMMON *cm = vp9_cm(c);
  const YV12_BUFFER_CONFIG *b = cm->frame_to_show;
  int p, y, n = 0;
  if (!b) return 0;
  *w = b->y_crop_width;
  *h = b->y_crop_height;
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

/* Sub-block motion vectors of the last decoded frame: 16 ints per mi in
 * raster order, bmi[b].as_mv[ref].{row,col} at 4 * b + 2 * ref. Returns the
 * int count, or -1 if cap is too small. */
REF_EXPORT int ref_vp9_bmi_mvs(vpx_codec_ctx_t *c, int *out, int cap) {
  VP9_COMMON *cm = vp9_cm(c);
  int r, col, n = 0;
  if (cap < cm->mi_rows * cm->mi_cols * 16) return -1;
  for (r = 0; r < cm->mi_rows; r++) {
    for (col = 0; col < cm->mi_cols; col++) {
      const MODE_INFO *mi = cm->mi_grid_visible[r * cm->mi_stride + col];
      int b, ref;
      for (b = 0; b < 4; b++)
        for (ref = 0; ref < 2; ref++) {
          out[n++] = mi->bmi[b].as_mv[ref].as_mv.row;
          out[n++] = mi->bmi[b].as_mv[ref].as_mv.col;
        }
    }
  }
  return n;
}
