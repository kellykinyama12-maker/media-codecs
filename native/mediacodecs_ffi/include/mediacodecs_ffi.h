// mediacodecs_ffi.h — flat C ABI over libopus / libvpx / openh264.
//
// All codec calls are synchronous (encode/decode one unit per call), so no
// Dart async bridge is needed. When a backing library is not linked, its
// availability query returns 0 and its create functions return NULL.
//
// Pixel format for video codecs is planar I420 (Y plane w*h, then U and V
// planes each ceil(w/2)*ceil(h/2)). Audio is interleaved 16-bit PCM.

#ifndef MEDIACODECS_FFI_H
#define MEDIACODECS_FFI_H

#include <stdint.h>

#if defined(_WIN32)
#define MC_EXPORT __declspec(dllexport)
#else
#define MC_EXPORT __attribute__((visibility("default")))
#endif

#ifdef __cplusplus
extern "C" {
#endif

// --- Build info --------------------------------------------------------------

// Short version/build string (which codec libs are compiled in).
MC_EXPORT const char* mc_version(void);

// 1 if the corresponding library is linked into this build, else 0.
// G.722 is self-contained, so mc_have_g722 is always 1.
MC_EXPORT int32_t mc_have_opus(void);
MC_EXPORT int32_t mc_have_vpx(void);
MC_EXPORT int32_t mc_have_h264(void);
MC_EXPORT int32_t mc_have_g722(void);

// --- Opus (audio) ------------------------------------------------------------

typedef struct mc_opus_encoder mc_opus_encoder;
typedef struct mc_opus_decoder mc_opus_decoder;

MC_EXPORT mc_opus_encoder* mc_opus_encoder_create(int32_t sample_rate,
                                                  int32_t channels,
                                                  int32_t bitrate);
// Encodes `frames` interleaved PCM16 samples-per-channel into one Opus packet.
// Returns packet bytes written to `out`, or -1 on error.
MC_EXPORT int32_t mc_opus_encode(mc_opus_encoder* enc, const int16_t* pcm,
                                 int32_t frames, uint8_t* out, int32_t out_cap);
MC_EXPORT void mc_opus_encoder_destroy(mc_opus_encoder* enc);

MC_EXPORT mc_opus_decoder* mc_opus_decoder_create(int32_t sample_rate,
                                                  int32_t channels);
// Decodes one Opus packet into interleaved PCM16. Returns frames
// (samples-per-channel) written, or -1 on error.
MC_EXPORT int32_t mc_opus_decode(mc_opus_decoder* dec, const uint8_t* data,
                                 int32_t len, int16_t* pcm_out,
                                 int32_t max_frames);
MC_EXPORT void mc_opus_decoder_destroy(mc_opus_decoder* dec);

// --- G.722 (wideband audio, self-contained) ----------------------------------

typedef struct mc_g722_encoder mc_g722_encoder;
typedef struct mc_g722_decoder mc_g722_decoder;

// Operates on 16 kHz PCM16. `bitrate` is 64000 (default), 56000 or 48000.
MC_EXPORT mc_g722_encoder* mc_g722_encoder_create(int32_t sample_rate,
                                                  int32_t bitrate);
// Encodes `samples` of 16 kHz PCM16; two input samples produce one output
// byte. Returns bytes written to `out` (samples/2), or -1 on error.
MC_EXPORT int32_t mc_g722_encode(mc_g722_encoder* enc, const int16_t* pcm,
                                 int32_t samples, uint8_t* out,
                                 int32_t out_cap);
MC_EXPORT void mc_g722_encoder_destroy(mc_g722_encoder* enc);

MC_EXPORT mc_g722_decoder* mc_g722_decoder_create(int32_t sample_rate,
                                                  int32_t bitrate);
// Decodes `len` G.722 bytes into 16 kHz PCM16; each byte yields two samples.
// Returns samples written (len*2), or -1 on error.
MC_EXPORT int32_t mc_g722_decode(mc_g722_decoder* dec, const uint8_t* data,
                                 int32_t len, int16_t* pcm_out,
                                 int32_t max_samples);
MC_EXPORT void mc_g722_decoder_destroy(mc_g722_decoder* dec);

// --- VPX (VP8 / VP9, video) --------------------------------------------------

typedef struct mc_vpx_encoder mc_vpx_encoder;
typedef struct mc_vpx_decoder mc_vpx_decoder;

// `codec` selects the format: 8 = VP8, 9 = VP9.
MC_EXPORT mc_vpx_encoder* mc_vpx_encoder_create(int32_t codec, int32_t width,
                                                int32_t height, int32_t fps,
                                                int32_t bitrate);
// Encodes one I420 frame. `keyframe` (nullable) is set to 1 for a key frame.
// Returns compressed bytes written to `out`, 0 if none emitted, or -1 on error.
MC_EXPORT int32_t mc_vpx_encode(mc_vpx_encoder* enc, const uint8_t* i420,
                                int32_t i420_len, uint8_t* out, int32_t out_cap,
                                int32_t* keyframe);
MC_EXPORT void mc_vpx_encoder_destroy(mc_vpx_encoder* enc);

MC_EXPORT mc_vpx_decoder* mc_vpx_decoder_create(int32_t codec);
// Decodes one compressed frame into I420. Sets `width`/`height` (nullable).
// Returns I420 bytes written, 0 if none, or -1 on error.
MC_EXPORT int32_t mc_vpx_decode(mc_vpx_decoder* dec, const uint8_t* data,
                                int32_t len, uint8_t* i420_out, int32_t out_cap,
                                int32_t* width, int32_t* height);
MC_EXPORT void mc_vpx_decoder_destroy(mc_vpx_decoder* dec);

// --- H.264 (openh264, video) -------------------------------------------------

typedef struct mc_h264_encoder mc_h264_encoder;
typedef struct mc_h264_decoder mc_h264_decoder;

MC_EXPORT mc_h264_encoder* mc_h264_encoder_create(int32_t width, int32_t height,
                                                  int32_t fps, int32_t bitrate);
// Encodes one I420 frame to Annex-B H.264. Returns bytes written, 0 if none,
// or -1 on error.
MC_EXPORT int32_t mc_h264_encode(mc_h264_encoder* enc, const uint8_t* i420,
                                 int32_t i420_len, uint8_t* out,
                                 int32_t out_cap);
MC_EXPORT void mc_h264_encoder_destroy(mc_h264_encoder* enc);

MC_EXPORT mc_h264_decoder* mc_h264_decoder_create(void);
// Decodes Annex-B H.264 into I420. Sets `width`/`height` (nullable). Returns
// I420 bytes written, 0 if none yet, or -1 on error.
MC_EXPORT int32_t mc_h264_decode(mc_h264_decoder* dec, const uint8_t* data,
                                 int32_t len, uint8_t* i420_out, int32_t out_cap,
                                 int32_t* width, int32_t* height);
MC_EXPORT void mc_h264_decoder_destroy(mc_h264_decoder* dec);

#ifdef __cplusplus
}  // extern "C"
#endif

#endif  // MEDIACODECS_FFI_H
