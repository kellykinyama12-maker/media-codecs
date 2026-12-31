// FFI access to libvpx's VP9 encoder in the test-only reference DLL (see
// tool/vpx_ref/vpx_ref_shim_vp9enc.c), test-source helpers and a
// frame-by-frame comparison of the Dart encoder against libvpx.

import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';
import 'package:media_codecs/src/vp9_dart/decoder.dart';
import 'package:media_codecs/src/vp9_dart/encoder.dart';
import 'package:path/path.dart' as p;

import '../vp8/vpx_ref.dart' show VpxRef, VPtr, ivfFrames;
import 'vp9_ref.dart' show vp9VectorsDir;

final class _EncFns {
  _EncFns(DynamicLibrary lib)
      : create = lib.lookupFunction<VPtr Function(Pointer<Int32>, Int32),
            VPtr Function(Pointer<Int32>, int)>('ref_vp9_enc_create'),
        encode = lib.lookupFunction<
            Int32 Function(VPtr, Pointer<Uint8>, Pointer<Uint8>, Pointer<Uint8>,
                Int32, Int32, Int64, Int32, Int32, Pointer<Uint8>, Int32),
            int Function(VPtr, Pointer<Uint8>, Pointer<Uint8>, Pointer<Uint8>,
                int, int, int, int, int, Pointer<Uint8>, int)>(
          'ref_vp9_enc_encode',
        ),
        setBitrate = lib.lookupFunction<Int32 Function(VPtr, Int32),
            int Function(VPtr, int)>('ref_vp9_enc_set_bitrate'),
        destroy = lib.lookupFunction<Void Function(VPtr), void Function(VPtr)>(
            'ref_vp9_enc_destroy'),
        info = lib.lookupFunction<Int32 Function(VPtr, Pointer<Int32>),
            int Function(VPtr, Pointer<Int32>)>('ref_vp9_enc_info'),
        modeInfo = lib.lookupFunction<
            Int32 Function(VPtr, Pointer<Int32>, Int32),
            int Function(VPtr, Pointer<Int32>, int)>('ref_vp9_enc_mode_info'),
        recon = lib.lookupFunction<Int32 Function(VPtr, Pointer<Uint8>, Int32),
            int Function(VPtr, Pointer<Uint8>, int)>('ref_vp9_enc_recon'),
        frameContext = lib.lookupFunction<
            Int32 Function(VPtr, Int32, Pointer<Uint8>),
            int Function(
                VPtr, int, Pointer<Uint8>)>('ref_vp9_enc_frame_context'),
        speedFeatures = lib.lookupFunction<Int32 Function(VPtr, Pointer<Int32>),
            int Function(VPtr, Pointer<Int32>)>('ref_vp9_enc_speed_features');

  final VPtr Function(Pointer<Int32>, int) create;
  final int Function(VPtr, Pointer<Uint8>, Pointer<Uint8>, Pointer<Uint8>, int,
      int, int, int, int, Pointer<Uint8>, int) encode;
  final int Function(VPtr, int) setBitrate;
  final void Function(VPtr) destroy;
  final int Function(VPtr, Pointer<Int32>) info;
  final int Function(VPtr, Pointer<Int32>, int) modeInfo;
  final int Function(VPtr, Pointer<Uint8>, int) recon;
  final int Function(VPtr, int, Pointer<Uint8>) frameContext;
  final int Function(VPtr, Pointer<Int32>) speedFeatures;

  static final _EncFns instance = _EncFns(VpxRef.instance!.lib);
}

/// libvpx's VP9 encoder (real-time deadline) with the configuration of a
/// [Vp9EncoderConfig].
final class RefVp9Encoder {
  RefVp9Encoder(Vp9EncoderConfig config)
      : width = config.width,
        height = config.height {
    final c = config.toShimConfig();
    final buf = calloc<Int32>(c.length);
    buf.asTypedList(c.length).setAll(0, c);
    _h = _EncFns.instance.create(buf, c.length);
    calloc.free(buf);
    if (_h == nullptr) throw StateError('libvpx VP9 encoder init failed');
    final cw = (width + 1) >> 1, ch = (height + 1) >> 1;
    _y = calloc<Uint8>(width * height);
    _u = calloc<Uint8>(cw * ch);
    _v = calloc<Uint8>(cw * ch);
  }

  final int width, height;
  late final VPtr _h;
  late final Pointer<Uint8> _y, _u, _v;
  static const _cap = 1 << 24;
  final Pointer<Uint8> _out = calloc<Uint8>(_cap);

  /// Encodes one I420 frame (tightly packed planes).
  Uint8List encode(Uint8List y, Uint8List u, Uint8List v,
      {required int pts, int duration = 1, bool forceKeyframe = false}) {
    final cw = (width + 1) >> 1;
    _y.asTypedList(y.length).setAll(0, y);
    _u.asTypedList(u.length).setAll(0, u);
    _v.asTypedList(v.length).setAll(0, v);
    final n = _EncFns.instance.encode(_h, _y, _u, _v, width, cw, pts, duration,
        forceKeyframe ? 1 : 0, _out, _cap);
    if (n < 0) throw StateError('libvpx encode failed');
    return Uint8List.fromList(_out.asTypedList(n));
  }

  void setBitrate(int kbps) => _EncFns.instance.setBitrate(_h, kbps);

  List<int> info() {
    final buf = calloc<Int32>(128);
    try {
      final n = _EncFns.instance.info(_h, buf);
      return List<int>.of(buf.asTypedList(n));
    } finally {
      calloc.free(buf);
    }
  }

  Int32List modeInfo() {
    const cap = 1 << 22;
    final buf = calloc<Int32>(cap);
    try {
      final n = _EncFns.instance.modeInfo(_h, buf, cap);
      return Int32List.fromList(buf.asTypedList(n < 0 ? 0 : n));
    } finally {
      calloc.free(buf);
    }
  }

  Uint8List recon() {
    final n = _EncFns.instance.recon(_h, _out, _cap);
    return Uint8List.fromList(_out.asTypedList(n < 0 ? 0 : n));
  }

  Uint8List frameContext(int which) {
    final buf = calloc<Uint8>(4096);
    try {
      final n = _EncFns.instance.frameContext(_h, which, buf);
      return Uint8List.fromList(buf.asTypedList(n));
    } finally {
      calloc.free(buf);
    }
  }

  List<int> speedFeatures() {
    final buf = calloc<Int32>(64);
    try {
      final n = _EncFns.instance.speedFeatures(_h, buf);
      return List<int>.of(buf.asTypedList(n));
    } finally {
      calloc.free(buf);
    }
  }

  void close() {
    _EncFns.instance.destroy(_h);
    calloc
      ..free(_y)
      ..free(_u)
      ..free(_v)
      ..free(_out);
  }
}

/// An I420 source frame (tightly packed planes).
final class SourceFrame {
  SourceFrame(this.y, this.u, this.v);

  final Uint8List y, u, v;
}

/// Frames of a test vector decoded by the Dart decoder, cropped/padded to
/// [width] x [height] (edge replication) and limited to [count].
List<SourceFrame> vectorSource(String name, int width, int height, int count) {
  final data = File(p.join(vp9VectorsDir!, name)).readAsBytesSync();
  final dec = Vp9Decoder();
  final out = <SourceFrame>[];
  for (final pkt in ivfFrames(data)) {
    for (final f in dec.decode(pkt)) {
      out.add(_resize(f.y, f.width, f.height, f.u, f.v, f.chromaWidth,
          f.chromaHeight, width, height));
      if (out.length == count) return out;
    }
  }
  return out;
}

SourceFrame _resize(Uint8List y, int w, int h, Uint8List u, Uint8List v, int cw,
    int ch, int width, int height) {
  Uint8List plane(Uint8List s, int sw, int sh, int dw, int dh) {
    final d = Uint8List(dw * dh);
    for (var r = 0; r < dh; r++) {
      final sr = r < sh ? r : sh - 1;
      for (var c = 0; c < dw; c++) {
        d[r * dw + c] = s[sr * sw + (c < sw ? c : sw - 1)];
      }
    }
    return d;
  }

  final dcw = (width + 1) >> 1, dch = (height + 1) >> 1;
  return SourceFrame(plane(y, w, h, width, height), plane(u, cw, ch, dcw, dch),
      plane(v, cw, ch, dcw, dch));
}

/// Synthetic moving content: a textured pattern panning by (dx, dy) per
/// frame with a moving square and some noise.
List<SourceFrame> syntheticSource(int width, int height, int count,
    {int seed = 1}) {
  final out = <SourceFrame>[];
  var s = seed;
  int rnd() {
    s = (s * 1103515245 + 12345) & 0x7fffffff;
    return s >> 16;
  }

  final cw = (width + 1) >> 1, ch = (height + 1) >> 1;
  for (var f = 0; f < count; f++) {
    final y = Uint8List(width * height);
    final u = Uint8List(cw * ch), v = Uint8List(cw * ch);
    final ox = f * 2, oy = f;
    final sx = (f * 5) % (width + 32) - 16, sy = (f * 3) % (height + 32) - 16;
    for (var r = 0; r < height; r++) {
      for (var c = 0; c < width; c++) {
        final xx = c + ox, yy = r + oy;
        var val = 128 +
            (((xx >> 3) ^ (yy >> 3)) & 1) * 40 +
            ((xx * 7 + yy * 3) & 31) -
            40;
        if (c >= sx && c < sx + 24 && r >= sy && r < sy + 24) val = 230;
        val += (rnd() & 7) - 3;
        y[r * width + c] = val < 0 ? 0 : (val > 255 ? 255 : val);
      }
    }
    for (var r = 0; r < ch; r++) {
      for (var c = 0; c < cw; c++) {
        u[r * cw + c] = 128 + ((c + ox ~/ 2) & 15) - 8;
        v[r * cw + c] = 128 + ((r + oy ~/ 2) & 15) - 8;
      }
    }
    out.add(SourceFrame(y, u, v));
  }
  return out;
}

/// Encodes [frames] with libvpx and the Dart encoder; returns null when
/// every packet matches, otherwise a description of the first difference.
///
/// Frames in [forceKeyframes] are coded as forced key frames; before frame
/// `i` the target bitrate changes to `bitrateChanges[i]` kbit/s. With
/// [checkDecoder] every Dart packet is also decoded by [Vp9Decoder] and the
/// output compared with the encoder's reconstruction.
String? diffEncode(Vp9EncoderConfig config, List<SourceFrame> frames,
    {bool verbose = false,
    Set<int> forceKeyframes = const {},
    Map<int, int> bitrateChanges = const {},
    bool checkDecoder = false}) {
  final ref = RefVp9Encoder(config);
  final enc = Vp9Encoder(config);
  final dec = checkDecoder ? Vp9Decoder() : null;
  try {
    for (var i = 0; i < frames.length; i++) {
      final f = frames[i];
      final kbps = bitrateChanges[i];
      if (kbps != null) {
        ref.setBitrate(kbps);
        enc.setBitrate(kbps);
      }
      final key = forceKeyframes.contains(i);
      final a = ref.encode(f.y, f.u, f.v, pts: i, forceKeyframe: key);
      final b = enc.encode(f.y, f.u, f.v, pts: i, forceKeyframe: key);
      final ia = ref.info(), ib = enc.debugInfo();
      if (verbose) {
        print('frame $i: ${a.length} / ${b.length} bytes, q ${ia[1]} / '
            '${ib[1]}');
      }
      if (dec != null && b.isNotEmpty) {
        final out = dec.decode(b);
        final rb = enc.debugRecon();
        if (out.length != 1 ||
            !_same(Uint8List.fromList([...out[0].y, ...out[0].u, ...out[0].v]),
                rb)) {
          return 'frame $i: decoder output differs from the reconstruction';
        }
      }
      if (_same(a, b)) continue;
      final sb = StringBuffer('frame $i: packet ${a.length} vs ${b.length}');
      for (var k = 0; k < ia.length && k < ib.length; k++) {
        if (ia[k] != ib[k]) sb.write('; info[$k] ${ia[k]} vs ${ib[k]}');
      }
      final ma = ref.modeInfo(), mb = enc.debugModeInfo();
      for (var k = 0; k < ma.length && k < mb.length; k++) {
        if (ma[k] != mb[k]) {
          final mi = k ~/ 16;
          final cols = (config.width + 7) >> 3;
          sb.write('; mode info mi ${mi ~/ cols},${mi % cols} field ${k % 16}: '
              '${ma.sublist(mi * 16, mi * 16 + 16)} vs '
              '${mb.sublist(mi * 16, mi * 16 + 16)}');
          break;
        }
      }
      final ra = ref.recon(), rb = enc.debugRecon();
      for (var k = 0; k < ra.length && k < rb.length; k++) {
        if (ra[k] != rb[k]) {
          sb.write('; recon differs at byte $k (${ra[k]} vs ${rb[k]})');
          break;
        }
      }
      final n = a.length < b.length ? a.length : b.length;
      for (var k = 0; k < n; k++) {
        if (a[k] != b[k]) {
          sb.write('; first packet byte diff at $k');
          break;
        }
      }
      return sb.toString();
    }
    return null;
  } finally {
    ref.close();
  }
}

bool _same(Uint8List a, Uint8List b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}
