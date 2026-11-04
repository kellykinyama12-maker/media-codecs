// opus.cc — Opus audio encode/decode (libopus). Stub when HAVE_OPUS is unset.

#include "mediacodecs_ffi.h"

#ifdef HAVE_OPUS

#include <opus.h>

struct mc_opus_encoder {
  OpusEncoder* enc;
  int channels;
};
struct mc_opus_decoder {
  OpusDecoder* dec;
  int channels;
};

extern "C" {

mc_opus_encoder* mc_opus_encoder_create(int32_t sample_rate, int32_t channels,
                                        int32_t bitrate) {
  int err = 0;
  OpusEncoder* e =
      opus_encoder_create(sample_rate, channels, OPUS_APPLICATION_AUDIO, &err);
  if (err != OPUS_OK || !e) return nullptr;
  opus_encoder_ctl(e, OPUS_SET_BITRATE(bitrate > 0 ? bitrate : 64000));
  return new mc_opus_encoder{e, channels};
}

int32_t mc_opus_encode(mc_opus_encoder* enc, const int16_t* pcm, int32_t frames,
                       uint8_t* out, int32_t out_cap) {
  if (!enc) return -1;
  const int n = opus_encode(enc->enc, pcm, frames, out, out_cap);
  return n < 0 ? -1 : n;
}

void mc_opus_encoder_destroy(mc_opus_encoder* enc) {
  if (enc) {
    opus_encoder_destroy(enc->enc);
    delete enc;
  }
}

mc_opus_decoder* mc_opus_decoder_create(int32_t sample_rate, int32_t channels) {
  int err = 0;
  OpusDecoder* d = opus_decoder_create(sample_rate, channels, &err);
  if (err != OPUS_OK || !d) return nullptr;
  return new mc_opus_decoder{d, channels};
}

int32_t mc_opus_decode(mc_opus_decoder* dec, const uint8_t* data, int32_t len,
                       int16_t* pcm_out, int32_t max_frames) {
  if (!dec) return -1;
  const int n = opus_decode(dec->dec, data, len, pcm_out, max_frames, 0);
  return n < 0 ? -1 : n;
}

void mc_opus_decoder_destroy(mc_opus_decoder* dec) {
  if (dec) {
    opus_decoder_destroy(dec->dec);
    delete dec;
  }
}

int32_t mc_have_opus(void) { return 1; }

}  // extern "C"

#else  // --- stub -----------------------------------------------------------

struct mc_opus_encoder {};
struct mc_opus_decoder {};

extern "C" {
mc_opus_encoder* mc_opus_encoder_create(int32_t, int32_t, int32_t) {
  return nullptr;
}
int32_t mc_opus_encode(mc_opus_encoder*, const int16_t*, int32_t, uint8_t*,
                       int32_t) {
  return -1;
}
void mc_opus_encoder_destroy(mc_opus_encoder*) {}
mc_opus_decoder* mc_opus_decoder_create(int32_t, int32_t) { return nullptr; }
int32_t mc_opus_decode(mc_opus_decoder*, const uint8_t*, int32_t, int16_t*,
                       int32_t) {
  return -1;
}
void mc_opus_decoder_destroy(mc_opus_decoder*) {}
int32_t mc_have_opus(void) { return 0; }
}  // extern "C"

#endif
