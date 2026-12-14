// FFI access to the test-only libvpx reference DLL built by
// tool/vpx_ref/build_vpx_ref.py (libvpx 1.16.0 VP8, generic C, every
// internal symbol exported), plus shared helpers for the VP8 cross-check
// tests. They skip when the DLL has not been built.

import 'dart:ffi';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:ffi/ffi.dart';
import 'package:media_codecs/src/vp8_dart/decoder.dart';
import 'package:path/path.dart' as p;

typedef VPtr = Pointer<Void>;

/// Skip reason when the reference DLL is unavailable, or null when loaded.
final String? vpxRefSkip = VpxRef.instance == null
    ? 'libvpx reference DLL not built (run tool/vpx_ref/build_vpx_ref.py)'
    : null;

VpxRef get vref => VpxRef.instance!;

/// Directory of the official VP8 test vectors, or null if not fetched.
final String? vectorsDir = () {
  final d = p.join(Directory.current.path, '.vpx-ref', 'vectors');
  return File(p.join(d, 'vp80-00-comprehensive-001.ivf')).existsSync()
      ? d
      : null;
}();

class VpxRef {
  VpxRef._(this.lib);

  final DynamicLibrary lib;

  static final VpxRef? instance = () {
    final path = p.join(Directory.current.path, '.vpx-ref', 'vpx_ref.dll');
    return File(path).existsSync() ? VpxRef._(DynamicLibrary.open(path)) : null;
  }();

  late final VPtr Function() _decCreate = lib
      .lookupFunction<VPtr Function(), VPtr Function()>('ref_dec_create');
  late final int Function(VPtr, Pointer<Uint8>, int, Pointer<Uint8>, int,
          Pointer<Int32>, Pointer<Int32>) _decDecode =
      lib.lookupFunction<
          Int32 Function(VPtr, Pointer<Uint8>, Int32, Pointer<Uint8>, Int32,
              Pointer<Int32>, Pointer<Int32>),
          int Function(VPtr, Pointer<Uint8>, int, Pointer<Uint8>, int,
              Pointer<Int32>, Pointer<Int32>)>('ref_dec_decode');
  late final void Function(VPtr) _decDestroy = lib
      .lookupFunction<Void Function(VPtr), void Function(VPtr)>(
          'ref_dec_destroy');
  late final VPtr Function(int, int, int, int, int, int, int, int, int, int,
          int, int, int, int) _encCreate =
      lib.lookupFunction<
          VPtr Function(Int32, Int32, Int32, Int32, Int32, Int32, Int32,
              Int32, Int32, Int32, Int32, Int32, Int32, Int32),
          VPtr Function(int, int, int, int, int, int, int, int, int, int, int,
              int, int, int)>('ref_enc_create');
  late final int Function(VPtr, Pointer<Uint8>, int, int, int, Pointer<Uint8>,
          int) _encEncode =
      lib.lookupFunction<
          Int32 Function(VPtr, Pointer<Uint8>, Int64, Int32, Int32,
              Pointer<Uint8>, Int32),
          int Function(VPtr, Pointer<Uint8>, int, int, int, Pointer<Uint8>,
              int)>('ref_enc_encode');
  late final void Function(VPtr) _encDestroy = lib
      .lookupFunction<Void Function(VPtr), void Function(VPtr)>(
          'ref_enc_destroy');
}

/// libvpx's VP8 decoder.
class RefDecoder {
  RefDecoder() : _h = vref._decCreate();

  final VPtr _h;
  static const _cap = 4096 * 4096 * 3 ~/ 2;
  final Pointer<Uint8> _out = calloc<Uint8>(_cap);
  final Pointer<Int32> _w = calloc<Int32>(), _hh = calloc<Int32>();
  Pointer<Uint8> _in = calloc<Uint8>(1);
  int _inCap = 1;

  /// The shown frame as packed I420, null if none is shown; throws
  /// [StateError] when libvpx rejects the frame.
  I420? decode(Uint8List data) {
    if (data.length > _inCap) {
      calloc.free(_in);
      _inCap = data.length;
      _in = calloc<Uint8>(_inCap);
    }
    _in.asTypedList(data.length).setAll(0, data);
    final n = vref._decDecode(_h, _in, data.length, _out, _cap, _w, _hh);
    if (n < 0) throw StateError('libvpx rejected the frame');
    if (n == 0) return null;
    return I420(_w.value, _hh.value, Uint8List.fromList(_out.asTypedList(n)));
  }

  void close() {
    vref._decDestroy(_h);
    calloc
      ..free(_out)
      ..free(_w)
      ..free(_hh)
      ..free(_in);
  }
}

/// libvpx's VP8 encoder.
class RefEncoder {
  RefEncoder({
    required this.width,
    required this.height,
    int fps = 30,
    int kbps = 500,
    int rcMode = 0,
    int kfMax = 999,
    bool errorResilient = false,
    int partitions = 0,
    int cpuUsed = 4,
    int noiseSensitivity = 0,
    int sharpness = 0,
    int minQ = 4,
    int maxQ = 56,
    int lag = 0,
    this.realtime = true,
  }) : _h = vref._encCreate(width, height, fps, kbps, rcMode, kfMax,
            errorResilient ? 1 : 0, partitions, cpuUsed, noiseSensitivity,
            sharpness, minQ, maxQ, lag) {
    if (_h == nullptr) throw StateError('libvpx encoder init failed');
  }

  final int width, height;
  final bool realtime;
  final VPtr _h;
  late final int _frameSize = I420.sizeFor(width, height);
  late final Pointer<Uint8> _img = calloc<Uint8>(_frameSize);
  static const _cap = 8 << 20;
  final Pointer<Uint8> _out = calloc<Uint8>(_cap);
  var _pts = 0;

  /// Encodes [frame] (null flushes); returns the compressed frames.
  List<Uint8List> encode(Uint8List? frame, {bool forceKey = false}) {
    if (frame != null) _img.asTypedList(_frameSize).setAll(0, frame);
    final n = vref._encEncode(_h, frame == null ? nullptr : _img, _pts++,
        forceKey ? 1 : 0, realtime ? 1 : 0, _out, _cap);
    if (n < 0) throw StateError('libvpx encode failed');
    final out = <Uint8List>[];
    final bytes = _out.asTypedList(n);
    for (var o = 0; o < n;) {
      final sz = bytes[o] | bytes[o + 1] << 8 | bytes[o + 2] << 16 |
          bytes[o + 3] << 24;
      out.add(Uint8List.fromList(bytes.sublist(o + 4, o + 4 + sz)));
      o += 4 + sz;
    }
    return out;
  }

  void close() {
    _encDestroy();
    calloc
      ..free(_img)
      ..free(_out);
  }

  void _encDestroy() => vref._encDestroy(_h);
}

/// A packed (no stride padding) I420 picture.
class I420 {
  I420(this.width, this.height, this.data);

  final int width, height;
  final Uint8List data;

  static int sizeFor(int w, int h) => w * h + 2 * ((w + 1) ~/ 2) * ((h + 1) ~/ 2);

  /// Crops the dart_vp8 decoder's strided planes.
  factory I420.fromDecoded(DecodedFrame f) => I420.fromPlanes(
      f.width, f.height, f.y, f.yStride, f.u, f.v, f.uvStride);

  factory I420.fromPlanes(int w, int h, Uint8List y, int yStride, Uint8List u,
      Uint8List v, int uvStride) {
    final cw = (w + 1) ~/ 2, ch = (h + 1) ~/ 2;
    final out = Uint8List(sizeFor(w, h));
    var o = 0;
    for (var r = 0; r < h; r++, o += w) {
      out.setRange(o, o + w, y, r * yStride);
    }
    for (final pl in [u, v]) {
      for (var r = 0; r < ch; r++, o += cw) {
        out.setRange(o, o + cw, pl, r * uvStride);
      }
    }
    return I420(w, h, out);
  }

  String get md5Hex => md5.convert(data).toString();

  /// Y-plane PSNR of [other] against this picture.
  double psnrY(I420 other) {
    var se = 0;
    for (var i = 0; i < width * height; i++) {
      final d = data[i] - other.data[i];
      se += d * d;
    }
    if (se == 0) return 99;
    return 10 * log(255 * 255 * width * height / se) / ln10;
  }

  /// First differing (plane, x, y), for failure messages.
  String firstDiff(I420 other) {
    final cw = (width + 1) ~/ 2;
    for (var i = 0; i < data.length; i++) {
      if (data[i] != other.data[i]) {
        if (i < width * height) return 'Y(${i % width},${i ~/ width})';
        final c = i - width * height;
        final plane = c < cw * ((height + 1) ~/ 2) ? 'U' : 'V';
        final k = c % (cw * ((height + 1) ~/ 2));
        return '$plane(${k % cw},${k ~/ cw})';
      }
    }
    return 'none';
  }
}

/// Deterministic synthetic test video: a textured background panning at a
/// varying speed, moving and resizing shapes, noise, brightness ramps,
/// colour shifts, and scene cuts every [cutEvery] frames.
class TestVideo {
  TestVideo(this.width, this.height, {int seed = 1, this.cutEvery = 45})
      : _r = Random(seed),
        _seed = seed;

  final int width, height, cutEvery;
  final Random _r;
  final int _seed;
  var _t = 0;

  Uint8List next() {
    final t = _t++;
    final scene = t ~/ cutEvery + _seed;
    final out = Uint8List(I420.sizeFor(width, height));
    final dx = (t * (1 + scene % 3) * 1.7).round(), dy = (t * 0.6).round();
    final bright = 20 * sin(t / 9);
    for (var y = 0; y < height; y++) {
      for (var x = 0; x < width; x++) {
        final u = x + dx, v = y + dy;
        var s = 128 +
            50 * sin(u / (7 + scene % 5)) * cos(v / (11 + scene % 7)) +
            30 * ((u ~/ 8 + v ~/ 8 + scene) & 1) +
            bright +
            (_r.nextInt(9) - 4);
        // a moving disc and a moving bar
        final cx = width * (0.5 + 0.35 * sin(t / 13 + scene));
        final cy = height * (0.5 + 0.35 * cos(t / 17));
        final rad = 4 + (min(width, height) / 5) * (0.6 + 0.4 * sin(t / 7));
        if ((x - cx) * (x - cx) + (y - cy) * (y - cy) < rad * rad) {
          s = 230 - (x - cx).abs();
        }
        if ((x + t * 3) % (width + 20) < 6) s = 20;
        out[y * width + x] = s.round().clamp(0, 255);
      }
    }
    final cw = (width + 1) ~/ 2, ch = (height + 1) ~/ 2;
    var o = width * height;
    for (var pl = 0; pl < 2; pl++) {
      for (var y = 0; y < ch; y++) {
        for (var x = 0; x < cw; x++) {
          final s = 128 +
              40 * sin((x + dx ~/ 2) / (5 + pl * 3 + scene % 4) + t / 20) +
              (_r.nextInt(5) - 2);
          out[o++] = s.round().clamp(0, 255);
        }
      }
    }
    return out;
  }
}

/// Parses an IVF file into its frame payloads.
List<Uint8List> ivfFrames(Uint8List f) {
  final bd = ByteData.sublistView(f);
  final hdr = bd.getUint16(6, Endian.little);
  final out = <Uint8List>[];
  for (var o = hdr; o + 12 <= f.length;) {
    final sz = bd.getUint32(o, Endian.little);
    out.add(Uint8List.sublistView(f, o + 12, o + 12 + sz));
    o += 12 + sz;
  }
  return out;
}
