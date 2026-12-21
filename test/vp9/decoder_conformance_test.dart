@TestOn('vm')
library;

import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:media_codecs/src/vp9_dart/decoder.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import 'vp9_ref.dart';

/// The pure-Dart decoder must reproduce every shown frame's published MD5
/// of the official 8-bit VP9 test vectors (only the vectors are needed, not
/// the reference DLL).
void main() {
  final dir = vp9VectorsDir;
  final names = vp9VectorNames();

  for (final name in names) {
    test(name,
        skip: dir == null ? 'VP9 vectors not fetched' : null,
        timeout: const Timeout(Duration(minutes: 5)), () {
      final frames = ivfFrames(File(p.join(dir!, name)).readAsBytesSync());
      final want = vp9ExpectedMd5(name);
      final dec = Vp9Decoder();
      final got = <String>[];
      for (final f in frames) {
        for (final img in dec.decode(f)) {
          got.add(md5.convert(img.toBytes()).toString());
        }
      }
      expect(got, want);
    });
  }
}
