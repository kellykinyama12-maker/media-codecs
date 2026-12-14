// FFI access to the test-only libopus reference DLL built by
// tool/opus_ref/build_opus_ref.ps1 (fixed-point libopus with all internal
// symbols exported). Cross-check tests compare each ported Dart function with
// its C original through this; they skip when the DLL has not been built.

import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';
import 'package:path/path.dart' as p;

/// Skip reason when the reference DLL is unavailable, or null when loaded.
final String? opusRefSkip = OpusRef.instance == null
    ? 'libopus reference DLL not built (run tool/opus_ref/build_opus_ref.ps1)'
    : null;

/// The reference DLL. Only valid when [opusRefSkip] is null.
OpusRef get ref => OpusRef.instance!;

class OpusRef {
  OpusRef._(this.lib);

  final DynamicLibrary lib;

  static final OpusRef? instance = _load();

  static OpusRef? _load() {
    final name = Platform.isWindows
        ? 'opus_ref.dll'
        : (Platform.isMacOS ? 'libopus_ref.dylib' : 'libopus_ref.so');
    final path = p.join(Directory.current.path, '.opus-ref', name);
    if (!File(path).existsSync()) return null;
    return OpusRef._(DynamicLibrary.open(path));
  }

  late final int ecCtxSize = lib
      .lookupFunction<Int32 Function(), int Function()>('ref_ec_ctx_size')();
  late final int Function(Pointer<Void>) ecTell = lib
      .lookupFunction<
        Int32 Function(Pointer<Void>),
        int Function(Pointer<Void>)
      >('ref_ec_tell');
  late final int Function(Pointer<Void>) ecTellFrac = lib
      .lookupFunction<
        Uint32 Function(Pointer<Void>),
        int Function(Pointer<Void>)
      >('ec_tell_frac');
  late final int Function(Pointer<Void>) ecRng = lib
      .lookupFunction<
        Uint32 Function(Pointer<Void>),
        int Function(Pointer<Void>)
      >('ref_ec_rng');
  late final int Function(Pointer<Void>) ecError = lib
      .lookupFunction<
        Int32 Function(Pointer<Void>),
        int Function(Pointer<Void>)
      >('ref_ec_error');
}

/// Scoped native allocations for one test; freed by [free].
class NativeScope {
  final _ptrs = <Pointer>[];

  Pointer<T> alloc<T extends NativeType>(int bytes) {
    final ptr = calloc<Uint8>(bytes).cast<T>();
    _ptrs.add(ptr);
    return ptr;
  }

  Pointer<Uint8> bytes(List<int> data) {
    final ptr = alloc<Uint8>(data.isEmpty ? 1 : data.length);
    ptr.asTypedList(data.length).setAll(0, data);
    return ptr;
  }

  Pointer<Int16> int16s(List<int> data) {
    final ptr = alloc<Int16>(2 * (data.isEmpty ? 1 : data.length));
    ptr.asTypedList(data.length).setAll(0, data);
    return ptr;
  }

  Pointer<Int32> int32s(List<int> data) {
    final ptr = alloc<Int32>(4 * (data.isEmpty ? 1 : data.length));
    ptr.asTypedList(data.length).setAll(0, data);
    return ptr;
  }

  Uint8List copyBytes(Pointer<Uint8> ptr, int n) =>
      Uint8List.fromList(ptr.asTypedList(n));

  void free() {
    for (final ptr in _ptrs) {
      calloc.free(ptr);
    }
    _ptrs.clear();
  }
}
