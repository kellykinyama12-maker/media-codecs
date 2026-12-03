// g722.cc — ITU-T G.722 sub-band ADPCM wideband audio codec.
//
// Self-contained (no external library): G.722 is a compact, fully specified
// ITU algorithm, so unlike Opus/VPX/openh264 it is always available. Operates
// on 16 kHz 16-bit PCM and emits one byte per two input samples at 64 kbps
// (56/48 kbps also supported). Based on the ITU-T G.722 reference algorithm.

#include "mediacodecs_ffi.h"

#include <cstdlib>
#include <cstring>

namespace {

// --- Quantization / scaling tables (ITU-T G.722) -----------------------------

const int16_t qmf_coeffs_fwd[12] = {
    3, -11, 12, 32, -210, 951, 3876, -805, 362, -156, 53, -11,
};
const int16_t qmf_coeffs_rev[12] = {
    -11, 53, -156, 362, -805, 3876, 951, -210, 32, 12, -11, 3,
};
const int16_t qm2[4] = {-7408, -1616, 7408, 1616};
const int16_t qm4[16] = {
    0,     -20456, -12896, -8968, -6288, -4240, -2584, -1200,
    20456, 12896,  8968,   6288,  4240,  2584,  1200,  0,
};
const int16_t qm5[32] = {
    -280,  -280,  -23352, -17560, -14120, -11664, -9752, -8184,
    -6864, -5712, -4696,  -3784,  -2960,  -2208,  -1520, -880,
    23352, 17560, 14120,  11664,  9752,   8184,   6864,  5712,
    4696,  3784,  2960,   2208,   1520,   880,    280,   -280,
};
const int16_t qm6[64] = {
    -136,   -136,   -136,   -136,   -24808, -21904, -19008, -16704,
    -14984, -13512, -12280, -11192, -10232, -9360,  -8576,  -7856,
    -7192,  -6576,  -6000,  -5456,  -4944,  -4464,  -4008,  -3576,
    -3168,  -2776,  -2400,  -2032,  -1688,  -1360,  -1040,  -728,
    24808,  21904,  19008,  16704,  14984,  13512,  12280,  11192,
    10232,  9360,   8576,   7856,   7192,   6576,   6000,   5456,
    4944,   4464,   4008,   3576,   3168,   2776,   2400,   2032,
    1688,   1360,   1040,   728,    432,    136,    -432,   -136,
};
const int16_t q6[32] = {
    0,    35,   72,   110,  150,  190,  233,  276,  323,  370,  422,
    473,  530,  587,  650,  714,  786,  858,  940,  1023, 1121, 1219,
    1339, 1458, 1612, 1765, 1980, 2195, 2557, 2919, 0,    0,
};
const int16_t iln[32] = {
    0,  63, 62, 31, 30, 29, 28, 27, 26, 25, 24, 23, 22, 21, 20, 19,
    18, 17, 16, 15, 14, 13, 12, 11, 10, 9,  8,  7,  6,  5,  4,  0,
};
const int16_t ilp[32] = {
    0,  61, 60, 59, 58, 57, 56, 55, 54, 53, 52, 51, 50, 49, 48, 47,
    46, 45, 44, 43, 42, 41, 40, 39, 38, 37, 36, 35, 34, 33, 32, 0,
};
const int16_t ihn[3] = {0, 1, 0};
const int16_t ihp[3] = {0, 3, 2};
const int16_t wl[8] = {-60, -30, 58, 172, 334, 538, 1198, 3042};
const int16_t rl42[16] = {0, 7, 6, 5, 4, 3, 2, 1, 7, 6, 5, 4, 3, 2, 1, 0};
const int16_t wh[3] = {0, -214, 798};
const int16_t rh2[4] = {2, 1, 2, 1};
const int16_t ilb[32] = {
    2048, 2093, 2139, 2186, 2233, 2282, 2332, 2383, 2435, 2489, 2543,
    2599, 2656, 2714, 2774, 2834, 2896, 2960, 3025, 3091, 3158, 3228,
    3298, 3371, 3444, 3520, 3597, 3676, 3756, 3838, 3922, 4008,
};

// --- Saturating 16-bit arithmetic --------------------------------------------

inline int16_t saturate16(int32_t v) {
  if (v > 32767) return 32767;
  if (v < -32768) return -32768;
  return static_cast<int16_t>(v);
}

inline int16_t saturate15(int32_t v) {
  if (v > 16383) return 16383;
  if (v < -16384) return -16384;
  return static_cast<int16_t>(v);
}

inline int16_t sat_add16(int16_t a, int16_t b) {
  return saturate16(static_cast<int32_t>(a) + b);
}

inline int16_t sat_sub16(int16_t a, int16_t b) {
  return saturate16(static_cast<int32_t>(a) - b);
}

// Per-band adaptive predictor state.
struct Band {
  int16_t nb;
  int16_t det;
  int16_t s;
  int16_t sz;
  int16_t r;
  int16_t p[2];
  int16_t a[2];
  int16_t b[6];
  int16_t d[7];
};

// Dot product over a 12-tap circular buffer starting at `pos`.
inline int32_t circular_dot(const int16_t buf[12], const int16_t coef[12],
                            int pos) {
  int32_t sum = 0;
  for (int i = 0; i < 12; i++) {
    sum += static_cast<int32_t>(buf[pos]) * coef[i];
    if (++pos >= 12) pos = 0;
  }
  return sum;
}

// Adaptive predictor update, shared by both sub-bands and both directions.
void block4(Band* s, int16_t dx) {
  int16_t wd1;
  int16_t wd2;
  int16_t wd3;
  int16_t sp;
  int16_t r;
  int16_t p;
  int16_t ap[2];
  int32_t wd32;
  int32_t sz;

  // RECONS / PARREC
  r = sat_add16(s->s, dx);
  p = sat_add16(s->sz, dx);

  // UPPOL2
  wd1 = saturate16(static_cast<int32_t>(s->a[0]) << 2);
  wd32 = ((p ^ s->p[0]) & 0x8000) ? wd1 : -wd1;
  if (wd32 > 32767) wd32 = 32767;
  wd3 = static_cast<int16_t>((((p ^ s->p[1]) & 0x8000) ? -128 : 128) +
                             (wd32 >> 7) +
                             ((static_cast<int32_t>(s->a[1]) * 32512) >> 15));
  if (wd3 > 12288) {
    wd3 = 12288;
  } else if (wd3 < -12288) {
    wd3 = -12288;
  }
  ap[1] = wd3;

  // UPPOL1
  wd1 = ((p ^ s->p[0]) & 0x8000) ? -192 : 192;
  wd2 = static_cast<int16_t>((static_cast<int32_t>(s->a[0]) * 32640) >> 15);
  ap[0] = sat_add16(wd1, wd2);
  wd3 = sat_sub16(15360, ap[1]);
  if (ap[0] > wd3) {
    ap[0] = wd3;
  } else if (ap[0] < -wd3) {
    ap[0] = -wd3;
  }

  // FILTEP
  wd1 = sat_add16(r, r);
  wd1 = static_cast<int16_t>((static_cast<int32_t>(ap[0]) * wd1) >> 15);
  wd2 = sat_add16(s->r, s->r);
  wd2 = static_cast<int16_t>((static_cast<int32_t>(ap[1]) * wd2) >> 15);
  sp = sat_add16(wd1, wd2);
  s->r = r;
  s->a[1] = ap[1];
  s->a[0] = ap[0];
  s->p[1] = s->p[0];
  s->p[0] = p;

  // UPZERO / DELAYA / FILTEZ
  wd1 = (dx == 0) ? 0 : 128;
  s->d[0] = dx;
  sz = 0;
  for (int i = 5; i >= 0; i--) {
    wd2 = ((s->d[i + 1] ^ dx) & 0x8000) ? -wd1 : wd1;
    wd3 = static_cast<int16_t>((static_cast<int32_t>(s->b[i]) * 32640) >> 15);
    s->b[i] = sat_add16(wd2, wd3);
    wd3 = sat_add16(s->d[i], s->d[i]);
    sz += (static_cast<int32_t>(s->b[i]) * wd3) >> 15;
    s->d[i + 1] = s->d[i];
  }
  s->sz = saturate16(sz);

  // PREDIC
  s->s = sat_add16(sp, s->sz);
}

}  // namespace

struct mc_g722_encoder {
  int bits_per_sample;  // 6 (48k), 7 (56k) or 8 (64k)
  int16_t x[12];
  int16_t y[12];
  int ptr;
  Band band[2];
};

struct mc_g722_decoder {
  int bits_per_sample;
  int16_t x[12];
  int16_t y[12];
  int ptr;
  Band band[2];
};

static int bits_for_bitrate(int32_t bitrate) {
  if (bitrate == 48000) return 6;
  if (bitrate == 56000) return 7;
  return 8;  // 64000 (default)
}

extern "C" {

mc_g722_encoder* mc_g722_encoder_create(int32_t sample_rate, int32_t bitrate) {
  if (sample_rate != 16000) return nullptr;
  auto* s = new mc_g722_encoder();
  memset(s, 0, sizeof(*s));
  s->bits_per_sample = bits_for_bitrate(bitrate);
  s->band[0].det = 32;
  s->band[1].det = 8;
  return s;
}

int32_t mc_g722_encode(mc_g722_encoder* s, const int16_t* pcm, int32_t samples,
                       uint8_t* out, int32_t out_cap) {
  if (!s || samples < 0) return -1;
  // Two 16 kHz samples collapse to one code byte via the QMF.
  if (out_cap < samples / 2) return -1;

  int32_t bytes = 0;
  for (int32_t j = 0; j + 1 < samples;) {
    // Transmit QMF: split into low/high 8 kHz sub-bands.
    s->x[s->ptr] = pcm[j++];
    s->y[s->ptr] = pcm[j++];
    if (++s->ptr >= 12) s->ptr = 0;
    const int32_t sumodd = circular_dot(s->x, qmf_coeffs_fwd, s->ptr);
    const int32_t sumeven = circular_dot(s->y, qmf_coeffs_rev, s->ptr);
    const int16_t xlow = static_cast<int16_t>((sumeven + sumodd) >> 14);
    const int16_t xhigh = static_cast<int16_t>((sumeven - sumodd) >> 14);

    // --- Low sub-band ADPCM ---
    const int16_t el = sat_sub16(xlow, s->band[0].s);
    int wd = (el >= 0) ? el : ~el;
    int i;
    for (i = 1; i < 30; i++) {
      const int wd1 = (static_cast<int32_t>(q6[i]) * s->band[0].det) >> 12;
      if (wd < wd1) break;
    }
    const int ilow = (el < 0) ? iln[i] : ilp[i];

    const int ril = ilow >> 2;
    int16_t wd2 = qm4[ril];
    const int16_t dlow =
        static_cast<int16_t>((static_cast<int32_t>(s->band[0].det) * wd2) >> 15);

    const int il4 = rl42[ril];
    wd = (static_cast<int32_t>(s->band[0].nb) * 127) >> 7;
    s->band[0].nb = static_cast<int16_t>(wd + wl[il4]);
    if (s->band[0].nb < 0) {
      s->band[0].nb = 0;
    } else if (s->band[0].nb > 18432) {
      s->band[0].nb = 18432;
    }
    int wd1 = (s->band[0].nb >> 6) & 31;
    wd2 = 8 - (s->band[0].nb >> 11);
    int wd3 = (wd2 < 0) ? (ilb[wd1] << -wd2) : (ilb[wd1] >> wd2);
    s->band[0].det = static_cast<int16_t>(wd3 << 2);
    block4(&s->band[0], dlow);

    // --- High sub-band ADPCM ---
    const int16_t eh = sat_sub16(xhigh, s->band[1].s);
    wd = (eh >= 0) ? eh : ~eh;
    wd1 = (564 * s->band[1].det) >> 12;
    const int mih = (wd >= wd1) ? 2 : 1;
    const int ihigh = (eh < 0) ? ihn[mih] : ihp[mih];

    wd2 = qm2[ihigh];
    const int16_t dhigh =
        static_cast<int16_t>((static_cast<int32_t>(s->band[1].det) * wd2) >> 15);

    const int ih2 = rh2[ihigh];
    wd = (static_cast<int32_t>(s->band[1].nb) * 127) >> 7;
    s->band[1].nb = static_cast<int16_t>(wd + wh[ih2]);
    if (s->band[1].nb < 0) {
      s->band[1].nb = 0;
    } else if (s->band[1].nb > 22528) {
      s->band[1].nb = 22528;
    }
    wd1 = (s->band[1].nb >> 6) & 31;
    wd2 = 10 - (s->band[1].nb >> 11);
    wd3 = (wd2 < 0) ? (ilb[wd1] << -wd2) : (ilb[wd1] >> wd2);
    s->band[1].det = static_cast<int16_t>(wd3 << 2);
    block4(&s->band[1], dhigh);

    const int code = ((ihigh << 6) | ilow) >> (8 - s->bits_per_sample);
    out[bytes++] = static_cast<uint8_t>(code);
  }
  return bytes;
}

void mc_g722_encoder_destroy(mc_g722_encoder* s) { delete s; }

mc_g722_decoder* mc_g722_decoder_create(int32_t sample_rate, int32_t bitrate) {
  if (sample_rate != 16000) return nullptr;
  auto* s = new mc_g722_decoder();
  memset(s, 0, sizeof(*s));
  s->bits_per_sample = bits_for_bitrate(bitrate);
  s->band[0].det = 32;
  s->band[1].det = 8;
  return s;
}

int32_t mc_g722_decode(mc_g722_decoder* s, const uint8_t* data, int32_t len,
                       int16_t* pcm_out, int32_t max_samples) {
  if (!s || len < 0) return -1;
  // Each code byte expands to two 16 kHz samples.
  if (max_samples < len * 2) return -1;

  int32_t outlen = 0;
  for (int32_t j = 0; j < len;) {
    const int code = data[j++];

    int wd1;
    int ihigh;
    int16_t wd2;
    switch (s->bits_per_sample) {
      default:
      case 8:
        wd1 = code & 0x3F;
        ihigh = (code >> 6) & 0x03;
        wd2 = qm6[wd1];
        wd1 >>= 2;
        break;
      case 7:
        wd1 = code & 0x1F;
        ihigh = (code >> 5) & 0x03;
        wd2 = qm5[wd1];
        wd1 >>= 1;
        break;
      case 6:
        wd1 = code & 0x0F;
        ihigh = (code >> 4) & 0x03;
        wd2 = qm4[wd1];
        break;
    }

    // --- Low sub-band ---
    int32_t wd2l = (static_cast<int32_t>(s->band[0].det) * wd2) >> 15;
    const int rlow = saturate15(s->band[0].s + wd2l);

    wd2 = qm4[wd1];
    const int16_t dlow =
        static_cast<int16_t>((static_cast<int32_t>(s->band[0].det) * wd2) >> 15);

    const int il4 = rl42[wd1];
    int wd = (static_cast<int32_t>(s->band[0].nb) * 127) >> 7;
    wd += wl[il4];
    if (wd < 0) {
      wd = 0;
    } else if (wd > 18432) {
      wd = 18432;
    }
    s->band[0].nb = static_cast<int16_t>(wd);
    int wd1s = (s->band[0].nb >> 6) & 31;
    int wd2s = 8 - (s->band[0].nb >> 11);
    int wd3 = (wd2s < 0) ? (ilb[wd1s] << -wd2s) : (ilb[wd1s] >> wd2s);
    s->band[0].det = static_cast<int16_t>(wd3 << 2);
    block4(&s->band[0], dlow);

    // --- High sub-band ---
    wd2 = qm2[ihigh];
    const int16_t dhigh =
        static_cast<int16_t>((static_cast<int32_t>(s->band[1].det) * wd2) >> 15);
    const int rhigh = saturate15(dhigh + s->band[1].s);

    const int ih2 = rh2[ihigh];
    wd = (static_cast<int32_t>(s->band[1].nb) * 127) >> 7;
    wd += wh[ih2];
    if (wd < 0) {
      wd = 0;
    } else if (wd > 22528) {
      wd = 22528;
    }
    s->band[1].nb = static_cast<int16_t>(wd);
    wd1s = (s->band[1].nb >> 6) & 31;
    wd2s = 10 - (s->band[1].nb >> 11);
    wd3 = (wd2s < 0) ? (ilb[wd1s] << -wd2s) : (ilb[wd1s] >> wd2s);
    s->band[1].det = static_cast<int16_t>(wd3 << 2);
    block4(&s->band[1], dhigh);

    // Receive QMF: recombine the two sub-bands into 16 kHz PCM.
    s->x[s->ptr] = static_cast<int16_t>(rlow + rhigh);
    s->y[s->ptr] = static_cast<int16_t>(rlow - rhigh);
    if (++s->ptr >= 12) s->ptr = 0;
    pcm_out[outlen++] =
        saturate16(circular_dot(s->y, qmf_coeffs_rev, s->ptr) >> 11);
    pcm_out[outlen++] =
        saturate16(circular_dot(s->x, qmf_coeffs_fwd, s->ptr) >> 11);
  }
  return outlen;
}

void mc_g722_decoder_destroy(mc_g722_decoder* s) { delete s; }

int32_t mc_have_g722(void) { return 1; }

}  // extern "C"
