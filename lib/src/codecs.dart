// Build-time codec availability (which native libraries were linked).

import 'package:ffi/ffi.dart';

import 'ffi/bindings.dart';

/// Native library version/build string (lists compiled-in codecs).
String codecsVersion() => codecBindings().version().toDartString();

/// Whether Opus is available: always true on native platforms, where both
/// the encoder and decoder are pure Dart.
bool get haveOpus => true;

/// Whether the VP8/VP9 video codec is available in this build.
bool get haveVpx => codecBindings().haveVpx() != 0;

/// Whether the H.264 video codec is available in this build.
bool get haveH264 => codecBindings().haveH264() != 0;

/// Whether the G.722 audio codec is available (always true; self-contained).
bool get haveG722 => codecBindings().haveG722() != 0;
