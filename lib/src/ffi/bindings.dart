// Low-level FFI bindings for the mediacodecs_ffi C ABI.

import 'dart:ffi';

import 'package:ffi/ffi.dart';

import 'loader.dart';

// Build info
typedef _VersionC = Pointer<Utf8> Function();
typedef _HaveC = Int32 Function();
typedef _HaveD = int Function();

// Opus
typedef _OpusEncCreateC = Pointer<Void> Function(Int32, Int32, Int32);
typedef _OpusEncCreateD = Pointer<Void> Function(int, int, int);
typedef _OpusEncodeC =
    Int32 Function(Pointer<Void>, Pointer<Int16>, Int32, Pointer<Uint8>, Int32);
typedef _OpusEncodeD =
    int Function(Pointer<Void>, Pointer<Int16>, int, Pointer<Uint8>, int);
typedef _OpusDecCreateC = Pointer<Void> Function(Int32, Int32);
typedef _OpusDecCreateD = Pointer<Void> Function(int, int);
typedef _OpusDecodeC =
    Int32 Function(Pointer<Void>, Pointer<Uint8>, Int32, Pointer<Int16>, Int32);
typedef _OpusDecodeD =
    int Function(Pointer<Void>, Pointer<Uint8>, int, Pointer<Int16>, int);
typedef _DestroyC = Void Function(Pointer<Void>);
typedef _DestroyD = void Function(Pointer<Void>);

// G.722
typedef _G722CreateC = Pointer<Void> Function(Int32, Int32);
typedef _G722CreateD = Pointer<Void> Function(int, int);
typedef _G722EncodeC =
    Int32 Function(Pointer<Void>, Pointer<Int16>, Int32, Pointer<Uint8>, Int32);
typedef _G722EncodeD =
    int Function(Pointer<Void>, Pointer<Int16>, int, Pointer<Uint8>, int);
typedef _G722DecodeC =
    Int32 Function(Pointer<Void>, Pointer<Uint8>, Int32, Pointer<Int16>, Int32);
typedef _G722DecodeD =
    int Function(Pointer<Void>, Pointer<Uint8>, int, Pointer<Int16>, int);

// VPX
typedef _VpxEncCreateC =
    Pointer<Void> Function(Int32, Int32, Int32, Int32, Int32);
typedef _VpxEncCreateD = Pointer<Void> Function(int, int, int, int, int);
typedef _VpxEncodeC =
    Int32 Function(Pointer<Void>, Pointer<Uint8>, Int32, Pointer<Uint8>, Int32,
        Pointer<Int32>);
typedef _VpxEncodeD =
    int Function(Pointer<Void>, Pointer<Uint8>, int, Pointer<Uint8>, int,
        Pointer<Int32>);
typedef _VpxDecCreateC = Pointer<Void> Function(Int32);
typedef _VpxDecCreateD = Pointer<Void> Function(int);
typedef _VideoDecodeC =
    Int32 Function(Pointer<Void>, Pointer<Uint8>, Int32, Pointer<Uint8>, Int32,
        Pointer<Int32>, Pointer<Int32>);
typedef _VideoDecodeD =
    int Function(Pointer<Void>, Pointer<Uint8>, int, Pointer<Uint8>, int,
        Pointer<Int32>, Pointer<Int32>);

// H.264
typedef _H264EncCreateC = Pointer<Void> Function(Int32, Int32, Int32, Int32);
typedef _H264EncCreateD = Pointer<Void> Function(int, int, int, int);
typedef _H264EncodeC =
    Int32 Function(Pointer<Void>, Pointer<Uint8>, Int32, Pointer<Uint8>, Int32);
typedef _H264EncodeD =
    int Function(Pointer<Void>, Pointer<Uint8>, int, Pointer<Uint8>, int);
typedef _H264DecCreateC = Pointer<Void> Function();
typedef _H264DecCreateD = Pointer<Void> Function();

/// Typed view over every mediacodecs_ffi symbol.
class CodecBindings {
  CodecBindings(DynamicLibrary lib)
    : version = lib.lookupFunction<_VersionC, _VersionC>('mc_version'),
      haveOpus = lib.lookupFunction<_HaveC, _HaveD>('mc_have_opus'),
      haveVpx = lib.lookupFunction<_HaveC, _HaveD>('mc_have_vpx'),
      haveH264 = lib.lookupFunction<_HaveC, _HaveD>('mc_have_h264'),
      haveG722 = lib.lookupFunction<_HaveC, _HaveD>('mc_have_g722'),
      opusEncCreate = lib.lookupFunction<_OpusEncCreateC, _OpusEncCreateD>(
          'mc_opus_encoder_create'),
      opusEncode =
          lib.lookupFunction<_OpusEncodeC, _OpusEncodeD>('mc_opus_encode'),
      opusEncDestroy =
          lib.lookupFunction<_DestroyC, _DestroyD>('mc_opus_encoder_destroy'),
      opusDecCreate = lib.lookupFunction<_OpusDecCreateC, _OpusDecCreateD>(
          'mc_opus_decoder_create'),
      opusDecode =
          lib.lookupFunction<_OpusDecodeC, _OpusDecodeD>('mc_opus_decode'),
      opusDecDestroy =
          lib.lookupFunction<_DestroyC, _DestroyD>('mc_opus_decoder_destroy'),
      g722EncCreate = lib.lookupFunction<_G722CreateC, _G722CreateD>(
          'mc_g722_encoder_create'),
      g722Encode =
          lib.lookupFunction<_G722EncodeC, _G722EncodeD>('mc_g722_encode'),
      g722EncDestroy =
          lib.lookupFunction<_DestroyC, _DestroyD>('mc_g722_encoder_destroy'),
      g722DecCreate = lib.lookupFunction<_G722CreateC, _G722CreateD>(
          'mc_g722_decoder_create'),
      g722Decode =
          lib.lookupFunction<_G722DecodeC, _G722DecodeD>('mc_g722_decode'),
      g722DecDestroy =
          lib.lookupFunction<_DestroyC, _DestroyD>('mc_g722_decoder_destroy'),
      vpxEncCreate = lib.lookupFunction<_VpxEncCreateC, _VpxEncCreateD>(
          'mc_vpx_encoder_create'),
      vpxEncode =
          lib.lookupFunction<_VpxEncodeC, _VpxEncodeD>('mc_vpx_encode'),
      vpxEncDestroy =
          lib.lookupFunction<_DestroyC, _DestroyD>('mc_vpx_encoder_destroy'),
      vpxDecCreate = lib.lookupFunction<_VpxDecCreateC, _VpxDecCreateD>(
          'mc_vpx_decoder_create'),
      vpxDecode =
          lib.lookupFunction<_VideoDecodeC, _VideoDecodeD>('mc_vpx_decode'),
      vpxDecDestroy =
          lib.lookupFunction<_DestroyC, _DestroyD>('mc_vpx_decoder_destroy'),
      h264EncCreate = lib.lookupFunction<_H264EncCreateC, _H264EncCreateD>(
          'mc_h264_encoder_create'),
      h264Encode =
          lib.lookupFunction<_H264EncodeC, _H264EncodeD>('mc_h264_encode'),
      h264EncDestroy =
          lib.lookupFunction<_DestroyC, _DestroyD>('mc_h264_encoder_destroy'),
      h264DecCreate = lib.lookupFunction<_H264DecCreateC, _H264DecCreateD>(
          'mc_h264_decoder_create'),
      h264Decode =
          lib.lookupFunction<_VideoDecodeC, _VideoDecodeD>('mc_h264_decode'),
      h264DecDestroy =
          lib.lookupFunction<_DestroyC, _DestroyD>('mc_h264_decoder_destroy');

  final Pointer<Utf8> Function() version;
  final int Function() haveOpus;
  final int Function() haveVpx;
  final int Function() haveH264;
  final int Function() haveG722;

  final Pointer<Void> Function(int, int, int) opusEncCreate;
  final int Function(Pointer<Void>, Pointer<Int16>, int, Pointer<Uint8>, int)
  opusEncode;
  final void Function(Pointer<Void>) opusEncDestroy;
  final Pointer<Void> Function(int, int) opusDecCreate;
  final int Function(Pointer<Void>, Pointer<Uint8>, int, Pointer<Int16>, int)
  opusDecode;
  final void Function(Pointer<Void>) opusDecDestroy;

  final Pointer<Void> Function(int, int) g722EncCreate;
  final int Function(Pointer<Void>, Pointer<Int16>, int, Pointer<Uint8>, int)
  g722Encode;
  final void Function(Pointer<Void>) g722EncDestroy;
  final Pointer<Void> Function(int, int) g722DecCreate;
  final int Function(Pointer<Void>, Pointer<Uint8>, int, Pointer<Int16>, int)
  g722Decode;
  final void Function(Pointer<Void>) g722DecDestroy;

  final Pointer<Void> Function(int, int, int, int, int) vpxEncCreate;
  final int Function(
      Pointer<Void>, Pointer<Uint8>, int, Pointer<Uint8>, int, Pointer<Int32>)
  vpxEncode;
  final void Function(Pointer<Void>) vpxEncDestroy;
  final Pointer<Void> Function(int) vpxDecCreate;
  final int Function(Pointer<Void>, Pointer<Uint8>, int, Pointer<Uint8>, int,
      Pointer<Int32>, Pointer<Int32>)
  vpxDecode;
  final void Function(Pointer<Void>) vpxDecDestroy;

  final Pointer<Void> Function(int, int, int, int) h264EncCreate;
  final int Function(Pointer<Void>, Pointer<Uint8>, int, Pointer<Uint8>, int)
  h264Encode;
  final void Function(Pointer<Void>) h264EncDestroy;
  final Pointer<Void> Function() h264DecCreate;
  final int Function(Pointer<Void>, Pointer<Uint8>, int, Pointer<Uint8>, int,
      Pointer<Int32>, Pointer<Int32>)
  h264Decode;
  final void Function(Pointer<Void>) h264DecDestroy;
}

CodecBindings? _cached;

/// Shared [CodecBindings] over the opened native library.
CodecBindings codecBindings() => _cached ??= CodecBindings(mediaCodecsLibrary());
