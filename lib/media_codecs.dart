/// media_codecs — shared Opus / VP8 / VP9 / H.264 encode & decode for the
/// zteams stack, exposed to Dart via FFI over a native shim
/// (libopus / libvpx / openh264).
///
/// Build the native library with codec libs present to enable a codec (see
/// [codecsVersion], [haveOpus], [haveVpx], [haveH264]); otherwise construction
/// throws.
library;

export 'src/codecs.dart' show codecsVersion, haveOpus, haveVpx, haveH264;
export 'src/ffi/loader.dart' show NativeLibraryNotFoundError;
export 'src/h264.dart' show H264Encoder, H264Decoder;
export 'src/opus.dart' show OpusEncoder, OpusDecoder;
export 'src/video_frame.dart' show I420Frame;
export 'src/vpx.dart' show VpxCodec, VpxEncoder, VpxDecoder, EncodedFrame;
