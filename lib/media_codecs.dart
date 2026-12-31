/// media_codecs — shared Opus / G.722 / G.711 / PCM / VP8 / VP9 / H.264
/// encode & decode for the zteams stack.
///
/// The pure-Dart codecs (G.711, linear PCM, and `G722EncoderDart` /
/// `G722DecoderDart`) work on every platform, including web. Opus
/// ([OpusEncoder], [OpusDecoder]) is pure Dart too (a bit-exact port of
/// libopus 1.5.2), available on every Dart native platform (VM / AOT)
/// without the native library, and so are VP8 and VP9 decoding
/// ([Vp8DecoderDart], [Vp9DecoderDart], byte-exact with libvpx, which
/// [VpxDecoder] falls back to when libvpx is missing) and the real-time
/// [Vp8EncoderDart] and [Vp9EncoderDart] (ports of libvpx's real-time
/// encoders, packet-identical to libvpx; [VpxEncoder] falls back to them).
/// The native-backed codecs (VP8/VP9, H.264, and
/// the native `G722Encoder` / `G722Decoder`) run via FFI over a native shim
/// (libvpx / openh264); on platforms without `dart:ffi` (e.g. web) these and
/// Opus are replaced by stubs that throw if used (Flutter web uses the
/// browser's codecs through the JS API instead).
/// Query availability with [codecsVersion], [haveOpus], [haveVpx],
/// [haveH264], [haveG722].
library;

// Pure-Dart, web-safe codecs (always available).
export 'src/comfort_noise.dart' show ComfortNoiseEncoder, ComfortNoiseDecoder;
export 'src/g722_dart.dart' show G722EncoderDart, G722DecoderDart;
export 'src/pcm.dart'
    show PcmEncoder, PcmDecoder, G711Encoder, G711Decoder, G711Law;
export 'src/red.dart' show RedEncoder, RedDecoder, RedBlock;
export 'src/video_frame.dart' show I420Frame;

// Native (FFI) codecs on the Dart VM / AOT; a web stub that throws on use is
// substituted when `dart:ffi` is unavailable.
export 'src/native/native_stub.dart'
    if (dart.library.ffi) 'src/native/native_io.dart';
