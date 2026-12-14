@TestOn('vm')
library;

import 'dart:io';
import 'dart:typed_data';

import 'package:media_codecs/src/vp8_dart/decoder.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import 'vpx_ref.dart';

/// The 62 official VP8 test vectors: the pure-Dart decoder and the libvpx
/// reference build must both reproduce every shown frame's published MD5.
void main() {
  final dir = vectorsDir;
  final skip = vpxRefSkip ??
      (dir == null
          ? 'VP8 vectors not fetched (run tool/vpx_ref/fetch_vp8_vectors.py)'
          : null);
  final names = dir == null
      ? <String>[]
      : (Directory(dir)
              .listSync()
              .map((e) => p.basename(e.path))
              .where((n) => n.endsWith('.ivf'))
              .toList()
            ..sort());

  test('all 62 vectors present', skip: skip, () {
    expect(names, hasLength(62));
  });

  for (final name in names) {
    test(name, skip: skip, () {
      final frames = ivfFrames(File(p.join(dir!, name)).readAsBytesSync());
      final want = File(p.join(dir, '$name.md5'))
          .readAsLinesSync()
          .where((l) => l.trim().isNotEmpty)
          .map((l) => l.split(RegExp(r'\s+')).first)
          .toList();
      final dDec = Vp8Decoder();
      final cDec = RefDecoder();
      try {
        final dMd5 = <String>[], cMd5 = <String>[];
        for (var i = 0; i < frames.length; i++) {
          final d = dDec.decodeBytes(Uint8List.fromList(frames[i]));
          final c = cDec.decode(frames[i]);
          if (d.isShown) dMd5.add(I420.fromDecoded(d).md5Hex);
          if (c != null) cMd5.add(c.md5Hex);
        }
        expect(cMd5, want, reason: 'libvpx reference build');
        expect(dMd5, want, reason: 'pure-Dart decoder');
      } finally {
        cDec.close();
      }
    });
  }
}
