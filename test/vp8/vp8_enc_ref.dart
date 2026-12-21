// FFI access to libvpx's VP8 encoder in the test-only reference DLL (see
// tool/vpx_ref/vpx_ref_shim_vp8enc.c) and a frame-by-frame comparison of
// the Dart real-time encoder against it.

import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';
import 'package:media_codecs/src/vp8_dart/decoder.dart';
import 'package:media_codecs/src/vp8_dart/encoder.dart';
import 'package:media_codecs/src/vp8_dart/temporal_layers.dart';
import 'package:path/path.dart' as p;

import '../vp9/vp9_enc_ref.dart' show SourceFrame;
import 'vpx_ref.dart' show VpxRef, VPtr, ivfFrames, vectorsDir;

export '../vp9/vp9_enc_ref.dart'
    show SourceFrame, syntheticSource, vectorSource;

final class _Fns {
  _Fns(DynamicLibrary lib)
      : create = lib.lookupFunction<VPtr Function(Pointer<Int32>, Int32),
            VPtr Function(Pointer<Int32>, int)>('ref_vp8_enc_create'),
        setConfig = lib.lookupFunction<
            Int32 Function(VPtr, Pointer<Int32>, Int32),
            int Function(VPtr, Pointer<Int32>, int)>('ref_vp8_enc_set_config'),
        encode = lib.lookupFunction<
            Int32 Function(
                VPtr,
                Pointer<Uint8>,
                Pointer<Uint8>,
                Pointer<Uint8>,
                Int32,
                Int32,
                Int64,
                Int32,
                Int32,
                Int32,
                Pointer<Uint8>,
                Int32),
            int Function(VPtr, Pointer<Uint8>, Pointer<Uint8>, Pointer<Uint8>,
                int, int, int, int, int, int, Pointer<Uint8>, int)>(
          'ref_vp8_enc_encode',
        ),
        destroy = lib.lookupFunction<Void Function(VPtr), void Function(VPtr)>(
            'ref_vp8_enc_destroy'),
        info = lib.lookupFunction<Int32 Function(VPtr, Pointer<Int32>),
            int Function(VPtr, Pointer<Int32>)>('ref_vp8_enc_info'),
        modeInfo = lib.lookupFunction<
            Int32 Function(VPtr, Pointer<Int32>, Int32),
            int Function(VPtr, Pointer<Int32>, int)>('ref_vp8_enc_mode_info'),
        recon = lib.lookupFunction<Int32 Function(VPtr, Pointer<Uint8>, Int32),
            int Function(VPtr, Pointer<Uint8>, int)>('ref_vp8_enc_recon');

  final VPtr Function(Pointer<Int32>, int) create;
  final int Function(VPtr, Pointer<Int32>, int) setConfig;
  final int Function(VPtr, Pointer<Uint8>, Pointer<Uint8>, Pointer<Uint8>, int,
      int, int, int, int, int, Pointer<Uint8>, int) encode;
  final void Function(VPtr) destroy;
  final int Function(VPtr, Pointer<Int32>) info;
  final int Function(VPtr, Pointer<Int32>, int) modeInfo;
  final int Function(VPtr, Pointer<Uint8>, int) recon;

  static final _Fns instance = _Fns(VpxRef.instance!.lib);
}

Pointer<Int32> _ints(List<int> c) {
  final buf = calloc<Int32>(c.length);
  buf.asTypedList(c.length).setAll(0, c);
  return buf;
}

/// libvpx's VP8 encoder (real-time deadline) with the configuration of a
/// [Vp8EncoderConfig].
final class RefVp8Encoder {
  RefVp8Encoder(Vp8EncoderConfig config)
      : width = config.width,
        height = config.height {
    final c = config.toShimConfig();
    final buf = _ints(c);
    _h = _Fns.instance.create(buf, c.length);
    calloc.free(buf);
    if (_h == nullptr) throw StateError('libvpx VP8 encoder init failed');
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

  /// Encodes one I420 frame (tightly packed planes); [layerId] < 0 leaves
  /// the temporal layer id alone.
  Uint8List encode(Uint8List y, Uint8List u, Uint8List v,
      {required int pts, int duration = 1, int flags = 0, int layerId = -1}) {
    final cw = (width + 1) >> 1;
    _y.asTypedList(y.length).setAll(0, y);
    _u.asTypedList(u.length).setAll(0, u);
    _v.asTypedList(v.length).setAll(0, v);
    final n = _Fns.instance.encode(
        _h, _y, _u, _v, width, cw, pts, duration, flags, layerId, _out, _cap);
    if (n < 0) throw StateError('libvpx encode failed');
    return Uint8List.fromList(_out.asTypedList(n));
  }

  void setConfig(Vp8EncoderConfig config) {
    final c = config.toShimConfig();
    final buf = _ints(c);
    final r = _Fns.instance.setConfig(_h, buf, c.length);
    calloc.free(buf);
    if (r != 0) throw StateError('libvpx config set failed ($r)');
  }

  List<int> info() {
    final buf = calloc<Int32>(128);
    try {
      final n = _Fns.instance.info(_h, buf);
      return List<int>.of(buf.asTypedList(n));
    } finally {
      calloc.free(buf);
    }
  }

  Int32List modeInfo() {
    const cap = 1 << 22;
    final buf = calloc<Int32>(cap);
    try {
      final n = _Fns.instance.modeInfo(_h, buf, cap);
      return Int32List.fromList(buf.asTypedList(n < 0 ? 0 : n));
    } finally {
      calloc.free(buf);
    }
  }

  Uint8List recon() {
    final n = _Fns.instance.recon(_h, _out, _cap);
    return Uint8List.fromList(_out.asTypedList(n < 0 ? 0 : n));
  }

  void close() {
    _Fns.instance.destroy(_h);
    calloc
      ..free(_y)
      ..free(_u)
      ..free(_v)
      ..free(_out);
  }
}

/// Frames of an official VP8 test vector decoded by the Dart decoder,
/// cropped / padded to [width] x [height] and limited to [count].
List<SourceFrame> vp8VectorSource(
    String name, int width, int height, int count) {
  final data = File(p.join(vectorsDir!, name)).readAsBytesSync();
  final dec = Vp8Decoder();
  final out = <SourceFrame>[];
  for (final pkt in ivfFrames(data)) {
    final f = dec.decodeBytes(pkt);
    if (!f.isShown) continue;
    final cw = (f.width + 1) >> 1, ch = (f.height + 1) >> 1;
    Uint8List plane(Uint8List s, int ss, int sw, int sh, int dw, int dh) {
      final d = Uint8List(dw * dh);
      for (var r = 0; r < dh; r++) {
        final sr = r < sh ? r : sh - 1;
        for (var c = 0; c < dw; c++) {
          d[r * dw + c] = s[sr * ss + (c < sw ? c : sw - 1)];
        }
      }
      return d;
    }

    final dcw = (width + 1) >> 1, dch = (height + 1) >> 1;
    out.add(SourceFrame(
        plane(f.y, f.yStride, f.width, f.height, width, height),
        plane(f.u, f.uvStride, cw, ch, dcw, dch),
        plane(f.v, f.uvStride, cw, ch, dcw, dch)));
    if (out.length == count) break;
  }
  return out;
}

/// Encodes [frames] with libvpx and the Dart encoder; returns null when
/// every packet matches, otherwise a description of the first difference.
///
/// Frames in [forceKeyframes] are forced key frames; before frame `i` the
/// target bitrate changes to `bitrateChanges[i]` kbit/s (split over the
/// temporal layers as WebRTC does). With [webrtcLayers] the per-frame
/// flags and layer ids follow WebRTC's pattern for the configured number
/// of temporal layers. [duration] is the frame duration in time-base units.
/// With [checkDecoder] the Dart decoder must reproduce the reconstruction.
String? diffEncode(Vp8EncoderConfig config, List<SourceFrame> frames,
    {bool verbose = false,
    Set<int> forceKeyframes = const {},
    Map<int, int> bitrateChanges = const {},
    bool webrtcLayers = false,
    int duration = 1,
    bool checkDecoder = false}) {
  final ref = RefVp8Encoder(config);
  final enc = Vp8Encoder(config);
  final dec = checkDecoder ? Vp8Decoder() : null;
  final tl = webrtcLayers ? Vp8TemporalLayers(config.tsNumberLayers) : null;
  var cfg = config.copy();
  try {
    for (var i = 0; i < frames.length; i++) {
      final f = frames[i];
      final kbps = bitrateChanges[i];
      if (kbps != null) {
        cfg = cfg.copy()..targetBitrateKbps = kbps;
        if (cfg.tsNumberLayers > 1) {
          cfg.tsTargetBitrate = tl != null
              ? tl.layerBitrates(kbps)
              : [
                  for (final b in cfg.tsTargetBitrate)
                    b * kbps ~/ config.targetBitrateKbps
                ];
        }
        ref.setConfig(cfg);
        enc.setConfig(cfg);
      }
      final key = forceKeyframes.contains(i);
      var flags = key ? Vp8EncodeFlags.forceKeyframe : 0;
      var layer = -1;
      if (tl != null) {
        final lf = tl.next(keyframe: key);
        flags = lf.flags;
        if (config.tsNumberLayers > 1) layer = lf.layerId;
      }
      final pts = i * duration;
      final a = ref.encode(f.y, f.u, f.v,
          pts: pts, duration: duration, flags: flags, layerId: layer);
      final b = enc.encode(f.y, f.u, f.v,
          pts: pts,
          duration: duration,
          flags: flags,
          temporalLayerId: layer < 0 ? null : layer);
      tl?.onEncoded(
          dropped: b.isEmpty, keyframe: b.isNotEmpty && b[0] & 1 == 0);
      final ia = ref.info(), ib = enc.debugInfo();
      if (verbose) {
        print('frame $i: ${a.length} / ${b.length} bytes, q ${ia[1]} / '
            '${ib[1]}, layer ${ia[22]}');
      }
      // libvpx skips the loop filter of frames that update no reference
      // buffer, so their reconstruction is not what a decoder shows.
      const noUpd = Vp8EncodeFlags.noUpdateLast |
          Vp8EncodeFlags.noUpdateGolden |
          Vp8EncodeFlags.noUpdateAltref;
      if (dec != null && b.isNotEmpty) {
        final out = dec.decodeBytes(b);
        final rb = enc.debugRecon();
        final w = config.width, h = config.height;
        final cw = (w + 1) >> 1, ch = (h + 1) >> 1;
        final got = Uint8List(rb.length);
        var o = 0;
        for (var r = 0; r < h; r++, o += w) {
          got.setRange(o, o + w, out.y, r * out.yStride);
        }
        for (final pl in [out.u, out.v]) {
          for (var r = 0; r < ch; r++, o += cw) {
            got.setRange(o, o + cw, pl, r * out.uvStride);
          }
        }
        if ((flags & noUpd) != noUpd && !_same(got, rb)) {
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
          final mi = k ~/ 8;
          final cols = (config.width + 15) >> 4;
          sb.write('; mb ${mi ~/ cols},${mi % cols} field ${k % 8}: '
              '${ma.sublist(mi * 8, mi * 8 + 8)} vs '
              '${mb.sublist(mi * 8, mi * 8 + 8)}');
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
