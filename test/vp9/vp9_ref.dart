// FFI access to the VP9 decoder in the test-only libvpx reference DLL (see
// tool/vpx_ref/), plus helpers for the VP9 cross-check tests. Tests skip
// when the DLL or the vectors are missing.

import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:ffi/ffi.dart';
import 'package:path/path.dart' as p;

import '../vp8/vpx_ref.dart' show VpxRef, VPtr, vpxRefSkip;

export '../vp8/vpx_ref.dart' show ivfFrames, vpxRefSkip;

/// Directory of the official VP9 test vectors, or null if not fetched.
final String? vp9VectorsDir = () {
  final d = p.join(Directory.current.path, '.vpx-ref', 'vp9-vectors');
  return File(p.join(d, 'vp90-2-00-quantizer-00.ivf.md5')).existsSync()
      ? d
      : null;
}();

/// Skip reason for tests needing the DLL and the VP9 vectors.
final String? vp9Skip = vpxRefSkip ??
    (vp9VectorsDir == null
        ? 'VP9 vectors not fetched (run tool/vpx_ref/fetch_vp9_vectors.py)'
        : null);

final class _Vp9Fns {
  _Vp9Fns(DynamicLibrary lib)
      : create = lib.lookupFunction<VPtr Function(), VPtr Function()>(
            'ref_vp9_dec_create'),
        decode = lib.lookupFunction<
            Int32 Function(VPtr, Pointer<Uint8>, Int32, Pointer<Uint8>, Int32,
                Pointer<Int32>, Pointer<Int32>, Pointer<Int32>, Pointer<Int32>),
            int Function(
                VPtr,
                Pointer<Uint8>,
                int,
                Pointer<Uint8>,
                int,
                Pointer<Int32>,
                Pointer<Int32>,
                Pointer<Int32>,
                Pointer<Int32>)>('ref_vp9_dec_decode'),
        destroy = lib.lookupFunction<Void Function(VPtr), void Function(VPtr)>(
            'ref_dec_destroy');

  final VPtr Function() create;
  final int Function(VPtr, Pointer<Uint8>, int, Pointer<Uint8>, int,
      Pointer<Int32>, Pointer<Int32>, Pointer<Int32>, Pointer<Int32>) decode;
  final void Function(VPtr) destroy;

  static final _Vp9Fns instance = _Vp9Fns(VpxRef.instance!.lib);
}

/// A decoded 8-bit picture: cropped Y, U, V planes packed back to back.
/// Chroma planes are `((width + xs) >> xs) x ((height + ys) >> ys)`.
final class Vp9Image {
  Vp9Image(this.width, this.height, this.xs, this.ys, this.data);

  final int width, height, xs, ys;
  final Uint8List data;

  String get md5Hex => md5.convert(data).toString();
}

/// libvpx's VP9 decoder.
final class RefVp9Decoder {
  RefVp9Decoder() : _h = _Vp9Fns.instance.create() {
    if (_h == nullptr) throw StateError('libvpx VP9 decoder init failed');
  }

  final VPtr _h;
  static const _cap = 8192 * 8192 * 3;
  final Pointer<Uint8> _out = calloc<Uint8>(_cap);
  final Pointer<Int32> _dims = calloc<Int32>(4);
  Pointer<Uint8> _in = calloc<Uint8>(1);
  int _inCap = 1;

  /// The shown frame, null if none is shown; throws [StateError] when
  /// libvpx rejects the data.
  Vp9Image? decode(Uint8List data) {
    if (data.length > _inCap) {
      calloc.free(_in);
      _inCap = data.length;
      _in = calloc<Uint8>(_inCap);
    }
    _in.asTypedList(data.length).setAll(0, data);
    final n = _Vp9Fns.instance.decode(_h, _in, data.length, _out, _cap, _dims,
        _dims + 1, _dims + 2, _dims + 3);
    if (n == -2) throw StateError('not an 8-bit stream');
    if (n < 0) throw StateError('libvpx rejected the frame');
    if (n == 0) return null;
    return Vp9Image(_dims[0], _dims[1], _dims[2], _dims[3],
        Uint8List.fromList(_out.asTypedList(n)));
  }

  void close() {
    _Vp9Fns.instance.destroy(_h);
    calloc
      ..free(_out)
      ..free(_dims)
      ..free(_in);
  }
}

/// Names (`*.ivf`) of the fetched VP9 vectors, sorted.
List<String> vp9VectorNames() {
  final dir = vp9VectorsDir;
  if (dir == null) return const [];
  return Directory(dir)
      .listSync()
      .map((e) => p.basename(e.path))
      .where((n) => n.endsWith('.ivf'))
      .toList()
    ..sort();
}

/// Published per-shown-frame MD5s of vector [name].
List<String> vp9ExpectedMd5(String name) =>
    File(p.join(vp9VectorsDir!, '$name.md5'))
        .readAsLinesSync()
        .where((l) => l.trim().isNotEmpty)
        .map((l) => l.split(RegExp(r'\s+')).first)
        .toList();
