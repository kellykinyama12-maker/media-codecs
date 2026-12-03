// Native (FFI) codec exports — used on platforms where `dart:ffi` is available
// (Dart VM / AOT). The web build substitutes `native_stub.dart` instead.

export '../codecs.dart'
    show codecsVersion, haveOpus, haveVpx, haveH264, haveG722;
export '../ffi/loader.dart' show NativeLibraryNotFoundError;
export '../g722.dart' show G722Encoder, G722Decoder;
export '../h264.dart' show H264Encoder, H264Decoder;
export '../opus.dart' show OpusEncoder, OpusDecoder;
export '../vpx.dart' show VpxCodec, VpxEncoder, VpxDecoder, EncodedFrame;
