// h264.cc — H.264 encode/decode (openh264). Stub when HAVE_OPENH264 is unset.
//
// Video buffers are tightly packed I420. Encoded output is Annex-B.

#include "mediacodecs_ffi.h"

#ifdef HAVE_OPENH264

#include <wels/codec_api.h>
#include <wels/codec_app_def.h>

#include <cstring>

struct mc_h264_encoder {
  ISVCEncoder* enc;
  int width;
  int height;
};
struct mc_h264_decoder {
  ISVCDecoder* dec;
};

extern "C" {

mc_h264_encoder* mc_h264_encoder_create(int32_t width, int32_t height,
                                        int32_t fps, int32_t bitrate) {
  ISVCEncoder* e = nullptr;
  if (WelsCreateSVCEncoder(&e) != 0 || !e) return nullptr;

  SEncParamBase p;
  memset(&p, 0, sizeof(p));
  p.iUsageType = CAMERA_VIDEO_REAL_TIME;
  p.iPicWidth = width;
  p.iPicHeight = height;
  p.iTargetBitrate = bitrate > 0 ? bitrate : 2000000;
  p.fMaxFrameRate = fps > 0 ? fps : 30;
  if (e->Initialize(&p) != 0) {
    WelsDestroySVCEncoder(e);
    return nullptr;
  }
  int fmt = videoFormatI420;
  e->SetOption(ENCODER_OPTION_DATAFORMAT, &fmt);
  return new mc_h264_encoder{e, width, height};
}

int32_t mc_h264_encode(mc_h264_encoder* enc, const uint8_t* i420,
                       int32_t /*i420_len*/, uint8_t* out, int32_t out_cap) {
  if (!enc) return -1;
  const int w = enc->width;
  const int h = enc->height;
  const int cw = (w + 1) / 2;
  const int ch = (h + 1) / 2;

  SSourcePicture pic;
  memset(&pic, 0, sizeof(pic));
  pic.iColorFormat = videoFormatI420;
  pic.iPicWidth = w;
  pic.iPicHeight = h;
  pic.iStride[0] = w;
  pic.iStride[1] = cw;
  pic.iStride[2] = cw;
  pic.pData[0] = const_cast<unsigned char*>(i420);
  pic.pData[1] = const_cast<unsigned char*>(i420) + w * h;
  pic.pData[2] = const_cast<unsigned char*>(i420) + w * h + cw * ch;

  SFrameBSInfo info;
  memset(&info, 0, sizeof(info));
  if (enc->enc->EncodeFrame(&pic, &info) != cmResultSuccess) return -1;
  if (info.eFrameType == videoFrameTypeSkip ||
      info.eFrameType == videoFrameTypeInvalid) {
    return 0;
  }

  int32_t written = 0;
  for (int l = 0; l < info.iLayerNum; l++) {
    const SLayerBSInfo& li = info.sLayerInfo[l];
    int32_t layerSize = 0;
    for (int n = 0; n < li.iNalCount; n++) layerSize += li.pNalLengthInByte[n];
    if (written + layerSize <= out_cap) {
      memcpy(out + written, li.pBsBuf, layerSize);
      written += layerSize;
    }
  }
  return written;
}

void mc_h264_encoder_destroy(mc_h264_encoder* enc) {
  if (enc) {
    enc->enc->Uninitialize();
    WelsDestroySVCEncoder(enc->enc);
    delete enc;
  }
}

mc_h264_decoder* mc_h264_decoder_create(void) {
  ISVCDecoder* d = nullptr;
  if (WelsCreateDecoder(&d) != 0 || !d) return nullptr;
  SDecodingParam p;
  memset(&p, 0, sizeof(p));
  p.sVideoProperty.eVideoBsType = VIDEO_BITSTREAM_AVC;
  if (d->Initialize(&p) != 0) {
    WelsDestroyDecoder(d);
    return nullptr;
  }
  return new mc_h264_decoder{d};
}

int32_t mc_h264_decode(mc_h264_decoder* dec, const uint8_t* data, int32_t len,
                       uint8_t* i420_out, int32_t out_cap, int32_t* width,
                       int32_t* height) {
  if (!dec) return -1;
  unsigned char* planes[3] = {nullptr, nullptr, nullptr};
  SBufferInfo info;
  memset(&info, 0, sizeof(info));
  const DECODING_STATE st =
      dec->dec->DecodeFrameNoDelay(data, len, planes, &info);
  if (st != dsErrorFree) return -1;
  if (info.iBufferStatus != 1) return 0;  // no frame emitted yet

  const int w = info.UsrData.sSystemBuffer.iWidth;
  const int h = info.UsrData.sSystemBuffer.iHeight;
  const int sy = info.UsrData.sSystemBuffer.iStride[0];
  const int sc = info.UsrData.sSystemBuffer.iStride[1];
  const int cw = (w + 1) / 2;
  const int ch = (h + 1) / 2;
  const int need = w * h + 2 * cw * ch;
  if (need > out_cap) return -1;

  int o = 0;
  for (int y = 0; y < h; y++) {
    memcpy(i420_out + o, planes[0] + y * sy, w);
    o += w;
  }
  for (int y = 0; y < ch; y++) {
    memcpy(i420_out + o, planes[1] + y * sc, cw);
    o += cw;
  }
  for (int y = 0; y < ch; y++) {
    memcpy(i420_out + o, planes[2] + y * sc, cw);
    o += cw;
  }
  if (width) *width = w;
  if (height) *height = h;
  return need;
}

void mc_h264_decoder_destroy(mc_h264_decoder* dec) {
  if (dec) {
    dec->dec->Uninitialize();
    WelsDestroyDecoder(dec->dec);
    delete dec;
  }
}

int32_t mc_have_h264(void) { return 1; }

}  // extern "C"

#else  // --- stub -----------------------------------------------------------

struct mc_h264_encoder {};
struct mc_h264_decoder {};

extern "C" {
mc_h264_encoder* mc_h264_encoder_create(int32_t, int32_t, int32_t, int32_t) {
  return nullptr;
}
int32_t mc_h264_encode(mc_h264_encoder*, const uint8_t*, int32_t, uint8_t*,
                       int32_t) {
  return -1;
}
void mc_h264_encoder_destroy(mc_h264_encoder*) {}
mc_h264_decoder* mc_h264_decoder_create(void) { return nullptr; }
int32_t mc_h264_decode(mc_h264_decoder*, const uint8_t*, int32_t, uint8_t*,
                       int32_t, int32_t*, int32_t*) {
  return -1;
}
void mc_h264_decoder_destroy(mc_h264_decoder*) {}
int32_t mc_have_h264(void) { return 0; }
}  // extern "C"

#endif
