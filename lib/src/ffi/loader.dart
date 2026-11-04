// Locates and opens the native mediacodecs_ffi shared library.

import 'dart:ffi';
import 'dart:io';

import 'package:path/path.dart' as p;

/// Thrown when the native mediacodecs_ffi library cannot be located or opened.
class NativeLibraryNotFoundError extends Error {
  NativeLibraryNotFoundError(this.message);
  final String message;
  @override
  String toString() => 'NativeLibraryNotFoundError: $message';
}

String get _libFileName {
  if (Platform.isWindows) return 'mediacodecs_ffi.dll';
  if (Platform.isMacOS) return 'libmediacodecs_ffi.dylib';
  return 'libmediacodecs_ffi.so';
}

Iterable<String> _searchDirs() sync* {
  final override = Platform.environment['MEDIACODECS_FFI_PATH'];
  if (override != null && override.isNotEmpty) yield override;

  final root = _packageRoot();
  if (root != null) {
    final base = p.join(root, 'native', 'mediacodecs_ffi', 'build');
    yield base;
    yield p.join(base, 'Release');
    yield p.join(base, 'Debug');
  }
  yield p.dirname(Platform.resolvedExecutable);
}

String? _packageRoot() {
  var dir = Directory.current;
  for (var i = 0; i < 8; i++) {
    if (File(p.join(dir.path, 'pubspec.yaml')).existsSync()) return dir.path;
    final parent = dir.parent;
    if (parent.path == dir.path) break;
    dir = parent;
  }
  return null;
}

DynamicLibrary _open() {
  final tried = <String>[];
  for (final dir in _searchDirs()) {
    final candidate = p.join(dir, _libFileName);
    tried.add(candidate);
    if (File(candidate).existsSync()) return DynamicLibrary.open(candidate);
  }
  try {
    return DynamicLibrary.open(_libFileName);
  } on ArgumentError {
    throw NativeLibraryNotFoundError(
      'Could not find $_libFileName. Tried:\n  ${tried.join('\n  ')}\n'
      'Build it with CMake (see native/mediacodecs_ffi/CMakeLists.txt) or set '
      'MEDIACODECS_FFI_PATH to the directory containing the library.',
    );
  }
}

DynamicLibrary? _cached;

/// Opens the native library once and caches the handle.
DynamicLibrary mediaCodecsLibrary() => _cached ??= _open();
