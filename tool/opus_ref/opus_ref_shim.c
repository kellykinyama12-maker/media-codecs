/* opus_ref_shim.c - test-only exports for the libopus reference DLL.
 *
 * Exposes things the Dart cross-check tests need that libopus keeps as
 * static/inline (or struct layouts), so Dart ports can be compared with C.
 */
#include <stddef.h>
#include "entcode.h"
#include "entenc.h"
#include "entdec.h"
#include "mathops.h"
#include "modes.h"
#include "rate.h"

#define REF_EXPORT __declspec(dllexport)

REF_EXPORT int ref_ec_ctx_size(void) { return (int)sizeof(ec_ctx); }
REF_EXPORT int ref_ec_tell(ec_ctx *c) { return ec_tell(c); }
REF_EXPORT unsigned ref_ec_rng(ec_ctx *c) { return c->rng; }
REF_EXPORT int ref_ec_error(ec_ctx *c) { return c->error; }
REF_EXPORT unsigned ref_ec_range_bytes(ec_ctx *c) { return ec_range_bytes(c); }

/* celt/mathops.h static inlines */
REF_EXPORT int ref_celt_log2(opus_val32 x) { return celt_log2(x); }
REF_EXPORT opus_val32 ref_celt_exp2(opus_val16 x) { return celt_exp2(x); }
REF_EXPORT int ref_celt_atan2p(opus_val16 y, opus_val16 x) {
  return celt_atan2p(y, x);
}

/* celt/rate.h static inlines */
REF_EXPORT int ref_bits2pulses(const CELTMode *m, int band, int LM, int bits) {
  return bits2pulses(m, band, LM, bits);
}
REF_EXPORT int ref_pulses2bits(const CELTMode *m, int band, int LM,
                               int pulses) {
  return pulses2bits(m, band, LM, pulses);
}

/* CELTMode internals */
REF_EXPORT const mdct_lookup *ref_mode_mdct(const CELTMode *m) {
  return &m->mdct;
}
REF_EXPORT const kiss_fft_state *ref_mode_kfft(const CELTMode *m, int i) {
  return m->mdct.kfft[i];
}

/* CELT encoder/decoder ctl wrappers (the ctls are variadic). */
#include "celt.h"
REF_EXPORT int ref_celt_encoder_ctl_set(CELTEncoder *st, int request, int value) {
  return opus_custom_encoder_ctl(st, request, value);
}
REF_EXPORT int ref_celt_decoder_ctl_set(CELTDecoder *st, int request, int value) {
  return opus_custom_decoder_ctl(st, request, value);
}
REF_EXPORT int ref_celt_encoder_set_silk_info(CELTEncoder *st, int signalType, int offset) {
  SILKInfo info;
  info.signalType = signalType;
  info.offset = offset;
  return opus_custom_encoder_ctl(st, CELT_SET_SILK_INFO(&info));
}
/* Hybrid-style CELT encode: pre-fills the range coder with `nPre` raw
   symbols (uniform over 256) before handing it to celt_encode_with_ec. */
REF_EXPORT int ref_celt_encode_prefixed(CELTEncoder *st, const opus_int16 *pcm, int frameSize,
    unsigned char *buf, int nbBytes, const unsigned char *pre, int nPre) {
  ec_enc enc;
  int i;
  ec_enc_init(&enc, buf, nbBytes);
  for (i = 0; i < nPre; i++) ec_enc_uint(&enc, pre[i], 256);
  return celt_encode_with_ec(st, pcm, frameSize, NULL, nbBytes, &enc);
}
REF_EXPORT unsigned ref_celt_encoder_rng(CELTEncoder *st) {
  opus_uint32 r = 0;
  opus_custom_encoder_ctl(st, OPUS_GET_FINAL_RANGE(&r));
  return r;
}
REF_EXPORT unsigned ref_celt_decoder_rng(CELTDecoder *st) {
  opus_uint32 r = 0;
  opus_custom_decoder_ctl(st, OPUS_GET_FINAL_RANGE(&r));
  return r;
}

/* Opus encoder/decoder ctl wrappers (variadic in C). */
#include "opus.h"
REF_EXPORT int ref_opus_encoder_ctl_set(OpusEncoder *st, int request, int value) {
  return opus_encoder_ctl(st, request, value);
}
REF_EXPORT int ref_opus_decoder_ctl_set(OpusDecoder *st, int request, int value) {
  return opus_decoder_ctl(st, request, value);
}
REF_EXPORT int ref_opus_decoder_ctl_get(OpusDecoder *st, int request) {
  opus_int32 v = 0;
  opus_decoder_ctl(st, request, &v);
  return v;
}

/* SILK noise shaping quantisers (silk_NSQ_c / silk_NSQ_del_dec_c) take the
   whole encoder state; this wrapper fills only the fields they read. */
#include <stdlib.h>
#include "main.h"
REF_EXPORT int ref_silk_nsq_state_size(void) { return (int)sizeof(silk_nsq_state); }
REF_EXPORT int ref_silk_encoder_state_size(void) { return (int)sizeof(silk_encoder_state); }
REF_EXPORT void ref_silk_nsq(int delDec, silk_nsq_state *NSQ, int fs_kHz,
    int nb_subfr, int frame_length, int subfr_length, int ltp_mem_length,
    int predictLPCOrder, int shapingLPCOrder, int warping_Q16,
    int nStatesDelayedDecision, int signalType, int quantOffsetType,
    int NLSFInterpCoef_Q2, int *seed, const opus_int16 *x16,
    opus_int8 *pulses, const opus_int16 *PredCoef_Q12,
    const opus_int16 *LTPCoef_Q14, const opus_int16 *AR_Q13,
    const int *HarmShapeGain_Q14, const int *Tilt_Q14,
    const opus_int32 *LF_shp_Q14, const opus_int32 *Gains_Q16,
    const int *pitchL, int Lambda_Q10, int LTP_scale_Q14) {
  silk_encoder_state *enc = (silk_encoder_state *)calloc(1, sizeof(silk_encoder_state));
  SideInfoIndices idx;
  memset(&idx, 0, sizeof(idx));
  enc->fs_kHz = fs_kHz;
  enc->nb_subfr = nb_subfr;
  enc->frame_length = frame_length;
  enc->subfr_length = subfr_length;
  enc->ltp_mem_length = ltp_mem_length;
  enc->predictLPCOrder = predictLPCOrder;
  enc->shapingLPCOrder = shapingLPCOrder;
  enc->warping_Q16 = warping_Q16;
  enc->nStatesDelayedDecision = nStatesDelayedDecision;
  enc->arch = 0;
  idx.signalType = (opus_int8)signalType;
  idx.quantOffsetType = (opus_int8)quantOffsetType;
  idx.NLSFInterpCoef_Q2 = (opus_int8)NLSFInterpCoef_Q2;
  idx.Seed = (opus_int8)*seed;
  if (delDec) {
    silk_NSQ_del_dec_c(enc, NSQ, &idx, x16, pulses, PredCoef_Q12, LTPCoef_Q14,
        AR_Q13, HarmShapeGain_Q14, Tilt_Q14, LF_shp_Q14, Gains_Q16, pitchL,
        Lambda_Q10, LTP_scale_Q14);
  } else {
    silk_NSQ_c(enc, NSQ, &idx, x16, pulses, PredCoef_Q12, LTPCoef_Q14,
        AR_Q13, HarmShapeGain_Q14, Tilt_Q14, LF_shp_Q14, Gains_Q16, pitchL,
        Lambda_Q10, LTP_scale_Q14);
  }
  *seed = idx.Seed;
  free(enc);
}
