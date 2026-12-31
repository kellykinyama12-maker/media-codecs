@TestOn('vm')
library;

import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import 'vp9_ref.dart';

/// The official 8-bit VP9 test vectors: the libvpx reference build must
/// reproduce every shown frame's published MD5. The pure-Dart decoder is
/// checked against the same MD5s in decoder_conformance_test.dart.
void main() {
  final names = vp9VectorNames();

  for (final name in names) {
    test(name, skip: vp9Skip, () {
      final frames =
          ivfFrames(File(p.join(vp9VectorsDir!, name)).readAsBytesSync());
      final want = vp9ExpectedMd5(name);
      final ref = RefVp9Decoder();
      try {
        final got = <String>[];
        for (final f in frames) {
          final img = ref.decode(f);
          if (img != null) got.add(img.md5Hex);
        }
        expect(got, want, reason: 'libvpx reference build');
      } finally {
        ref.close();
      }
    });
  }
}
