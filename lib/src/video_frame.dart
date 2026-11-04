// Shared I420 video frame type for codec input/output.

import 'dart:typed_data';

/// A planar I420 video frame (Y plane then U, V half-resolution planes).
class I420Frame {
  I420Frame({required this.width, required this.height, required this.data});

  final int width;
  final int height;
  final Uint8List data;

  /// Byte length of a tightly packed I420 frame of [width] x [height].
  static int sizeFor(int width, int height) {
    final cw = (width + 1) ~/ 2;
    final ch = (height + 1) ~/ 2;
    return width * height + 2 * cw * ch;
  }
}
