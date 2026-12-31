@TestOn('vm')
library;

import 'package:test/test.dart';

import 'vp9_diff.dart';
import 'vp9_ref.dart';

/// Frame-by-frame comparison with libvpx's internal state (header fields,
/// entropy contexts after adaptation, mode info, sub-block MVs and the
/// loop-filtered reconstruction, including hidden frames) on a selection of
/// vectors covering the main coding tools. Run
/// `dart run test/vp9/vp9_diff_cli.dart [name ...]` for any vector.
void main() {
  const vectors = [
    'vp90-2-00-quantizer-00.ivf', // lossless
    'vp90-2-00-quantizer-33.ivf',
    'vp90-2-02-size-08x10.ivf',
    'vp90-2-03-deltaq.ivf',
    'vp90-2-05-resize.ivf', // reference scaling
    'vp90-2-08-tile-4x4.ivf',
    'vp90-2-09-lf_deltas.ivf',
    'vp90-2-10-show-existing-frame.ivf',
    'vp90-2-13-largescaling.ivf',
    'vp90-2-16-intra-only.ivf',
    'vp90-2-22-svc_1280x720_1.ivf',
    'vp91-2-04-yuv444.ivf',
    'vp91-2-04-yuv422.ivf',
    'vp91-2-04-yuv440.ivf',
  ];
  final available = vp9VectorNames().toSet();
  for (final name in vectors) {
    test(name,
        skip: vp9Skip ?? (available.contains(name) ? null : 'missing'),
        timeout: const Timeout(Duration(minutes: 5)), () {
      expect(diffVector(name), isNull);
    });
  }
}
