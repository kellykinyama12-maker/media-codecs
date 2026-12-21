// Intra and inter prediction for the decoder: ports of libvpx 1.16.0
// vp9/common/vp9_reconintra.c (build_intra_predictors, 8-bit),
// vp9/common/vp9_reconinter.{h,c} (inter_predictor, average_split_mvs,
// clamp_mv_to_umv_border_sb) and the MC parts of
// vp9/decoder/vp9_decodeframe.c (build_mc_border, extend_and_predict,
// dec_build_inter_predictors, dec_build_inter_predictors_sb).

import 'dart:typed_data';

import 'common.dart';
import 'dsp/convolve.dart';
import 'dsp/intrapred.dart';
import 'tables.g.dart';

// ---------------------------------------------------------------------------
// Intra.

final Uint8List _leftCol = Uint8List(32);
final Uint8List _aboveData = Uint8List(64 + 16);
const int _aboveRow = 16;

const int _needLeft = 1 << 1, _needAbove = 1 << 2, _needAboveRight = 1 << 3;

/// vp9_predict_intra_block (+ build_intra_predictors): predicts the
/// transform block at (aoff, loff) (4x4 units) in place in [buf].
void predictIntraBlock(
    TileState xd,
    FrameBuffer cur,
    int plane,
    int bwlIn,
    int txSize,
    int mode,
    Uint8List buf,
    int dst,
    int stride,
    int aoff,
    int loff) {
  final bw = 1 << bwlIn;
  final txw = 1 << txSize;
  final upAvailable = loff != 0 || xd.aboveMi != null;
  final leftAvailable = aoff != 0 || xd.leftMi != null;
  final rightAvailable = (aoff + txw) < bw;
  final x = aoff * 4, y = loff * 4;
  final bs = 4 << txSize;
  final ssX = plane == 0 ? 0 : cur.subsamplingX;
  final ssY = plane == 0 ? 0 : cur.subsamplingY;
  final frameWidth = plane == 0 ? cur.yWidth : cur.uvWidth;
  final frameHeight = plane == 0 ? cur.yHeight : cur.uvHeight;
  final x0 = (-xd.mbToLeftEdge >> (3 + ssX)) + x;
  final y0 = (-xd.mbToTopEdge >> (3 + ssY)) + y;
  final ext = extendModes[mode];
  final left = _leftCol;
  final above = _aboveData;
  Uint8List aboveBuf = above;
  var aboveOff = _aboveRow;

  if ((ext & _needLeft) != 0) {
    if (leftAvailable) {
      if (xd.mbToBottomEdge < 0 && y0 + bs > frameHeight) {
        final extendBottom = frameHeight - y0;
        var i = 0;
        for (; i < extendBottom; ++i) {
          left[i] = buf[dst + i * stride - 1];
        }
        for (; i < bs; ++i) {
          left[i] = buf[dst + (extendBottom - 1) * stride - 1];
        }
      } else {
        for (var i = 0; i < bs; ++i) {
          left[i] = buf[dst + i * stride - 1];
        }
      }
    } else {
      left.fillRange(0, bs, 129);
    }
  }

  if ((ext & _needAbove) != 0) {
    if (upAvailable) {
      final aboveRef = dst - stride;
      if (xd.mbToRightEdge < 0) {
        if (x0 + bs <= frameWidth) {
          above.setRange(_aboveRow, _aboveRow + bs, buf, aboveRef);
        } else if (x0 <= frameWidth) {
          final r = frameWidth - x0;
          above.setRange(_aboveRow, _aboveRow + r, buf, aboveRef);
          above.fillRange(
              _aboveRow + r, _aboveRow + bs, above[_aboveRow + r - 1]);
        }
      } else {
        if (bs == 4 && rightAvailable && leftAvailable) {
          aboveBuf = buf;
          aboveOff = aboveRef;
        } else {
          above.setRange(_aboveRow, _aboveRow + bs, buf, aboveRef);
        }
      }
      if (!identical(aboveBuf, buf)) {
        above[_aboveRow - 1] = leftAvailable ? buf[aboveRef - 1] : 129;
      }
    } else {
      above.fillRange(_aboveRow, _aboveRow + bs, 127);
      above[_aboveRow - 1] = 127;
    }
  }

  if ((ext & _needAboveRight) != 0) {
    if (upAvailable) {
      final aboveRef = dst - stride;
      if (xd.mbToRightEdge < 0) {
        if (x0 + 2 * bs <= frameWidth) {
          if (rightAvailable && bs == 4) {
            above.setRange(_aboveRow, _aboveRow + 2 * bs, buf, aboveRef);
          } else {
            above.setRange(_aboveRow, _aboveRow + bs, buf, aboveRef);
            above.fillRange(
                _aboveRow + bs, _aboveRow + 2 * bs, above[_aboveRow + bs - 1]);
          }
        } else if (x0 + bs <= frameWidth) {
          final r = frameWidth - x0;
          if (rightAvailable && bs == 4) {
            above.setRange(_aboveRow, _aboveRow + r, buf, aboveRef);
            above.fillRange(
                _aboveRow + r, _aboveRow + 2 * bs, above[_aboveRow + r - 1]);
          } else {
            above.setRange(_aboveRow, _aboveRow + bs, buf, aboveRef);
            above.fillRange(
                _aboveRow + bs, _aboveRow + 2 * bs, above[_aboveRow + bs - 1]);
          }
        } else if (x0 <= frameWidth) {
          final r = frameWidth - x0;
          above.setRange(_aboveRow, _aboveRow + r, buf, aboveRef);
          above.fillRange(
              _aboveRow + r, _aboveRow + 2 * bs, above[_aboveRow + r - 1]);
        }
        above[_aboveRow - 1] = leftAvailable ? buf[aboveRef - 1] : 129;
      } else {
        if (bs == 4 && rightAvailable && leftAvailable) {
          aboveBuf = buf;
          aboveOff = aboveRef;
        } else {
          above.setRange(_aboveRow, _aboveRow + bs, buf, aboveRef);
          if (bs == 4 && rightAvailable) {
            above.setRange(
                _aboveRow + bs, _aboveRow + 2 * bs, buf, aboveRef + bs);
          } else {
            above.fillRange(
                _aboveRow + bs, _aboveRow + 2 * bs, above[_aboveRow + bs - 1]);
          }
          above[_aboveRow - 1] = leftAvailable ? buf[aboveRef - 1] : 129;
        }
      }
    } else {
      above.fillRange(_aboveRow, _aboveRow + 2 * bs, 127);
      above[_aboveRow - 1] = 127;
    }
  }

  if (mode == dcPred) {
    dcPredTable[leftAvailable ? 1 : 0][upAvailable ? 1 : 0]
        [txSize](buf, dst, stride, aboveBuf, aboveOff, left, 0);
  } else {
    intraPredTable[mode][txSize](buf, dst, stride, aboveBuf, aboveOff, left, 0);
  }
}

// ---------------------------------------------------------------------------
// Inter.

/// inter_predictor: sf->predict[subpel_x != 0][subpel_y != 0][ref].
void _interPredictor(
    Uint8List src,
    int srcOff,
    int srcStride,
    Uint8List dst,
    int dstOff,
    int dstStride,
    int subpelX,
    int subpelY,
    ScaleFactors sf,
    int w,
    int h,
    int ref,
    InterpKernels kernel,
    int xs,
    int ys) {
  final avg = ref != 0;
  final hasX = subpelX != 0, hasY = subpelY != 0;
  void Function(Uint8List, int, int, Uint8List, int, int, InterpKernels, int,
      int, int, int, int, int) fn;
  if (sf.xStepQ4 == 16 && sf.yStepQ4 == 16) {
    if (hasX && hasY) {
      fn = avg ? vpxConvolve8Avg : vpxConvolve8;
    } else if (hasX) {
      fn = avg ? vpxConvolve8AvgHoriz : vpxConvolve8Horiz;
    } else if (hasY) {
      fn = avg ? vpxConvolve8AvgVert : vpxConvolve8Vert;
    } else {
      if (avg) {
        vpxConvolveAvg(src, srcOff, srcStride, dst, dstOff, dstStride, kernel,
            subpelX, xs, subpelY, ys, w, h);
      } else {
        vpxConvolveCopy(src, srcOff, srcStride, dst, dstOff, dstStride, kernel,
            subpelX, xs, subpelY, ys, w, h);
      }
      return;
    }
  } else if (hasX && hasY) {
    fn = avg ? vpxScaledAvg2d : vpxScaled2d;
  } else if (sf.xStepQ4 == 16) {
    // y scaled only.
    if (hasX) {
      fn = avg ? vpxScaledAvg2d : vpxScaled2d;
    } else {
      fn = avg ? vpxScaledAvgVert : vpxScaledVert;
    }
  } else if (sf.yStepQ4 == 16) {
    // x scaled only.
    if (hasY) {
      fn = avg ? vpxScaledAvg2d : vpxScaled2d;
    } else {
      fn = avg ? vpxScaledAvgHoriz : vpxScaledHoriz;
    }
  } else {
    fn = avg ? vpxScaledAvg2d : vpxScaled2d;
  }
  fn(src, srcOff, srcStride, dst, dstOff, dstStride, kernel, subpelX, xs,
      subpelY, ys, w, h);
}

/// twd->extend_and_predict_buf.
final Uint8List _mcBuf = Uint8List(80 * 2 * 80 * 2);

/// build_mc_border: [src] at [srcOrigin] is pixel (0, 0) of the plane.
void _buildMcBorder(Uint8List src, int srcOrigin, int srcStride, Uint8List dst,
    int dstStride, int x, int y, int bW, int bH, int w, int h) {
  var refRow = srcOrigin;
  if (y >= h) {
    refRow += (h - 1) * srcStride;
  } else if (y > 0) {
    refRow += y * srcStride;
  }
  var d = 0;
  do {
    var right = 0;
    var left = x < 0 ? -x : 0;
    if (left > bW) left = bW;
    if (x + bW > w) right = x + bW - w;
    if (right > bW) right = bW;
    final copy = bW - left - right;
    if (left != 0) dst.fillRange(d, d + left, src[refRow]);
    if (copy != 0) {
      dst.setRange(d + left, d + left + copy, src, refRow + x + left);
    }
    if (right != 0) {
      dst.fillRange(
          d + left + copy, d + left + copy + right, src[refRow + w - 1]);
    }
    d += dstStride;
    ++y;
    if (y > 0 && y < h) refRow += srcStride;
  } while (--bH > 0);
}

/// Per-block inputs to [decBuildInterPredictorsSb] (MV as row, col).
final Int32List _mv = Int32List(2);

int _roundQ4(int v) => (v < 0 ? v - 2 : v + 2) ~/ 4;
int _roundQ2(int v) => (v < 0 ? v - 1 : v + 1) ~/ 2;

/// average_split_mvs into [_mv].
void _averageSplitMvs(int ssX, int ssY, ModeInfo mi, int ref, int block) {
  final b = mi.bmiMv;
  final ssIdx = ((ssX > 0 ? 1 : 0) << 1) | (ssY > 0 ? 1 : 0);
  int row(int k) => b[k * 4 + ref * 2];
  int col(int k) => b[k * 4 + ref * 2 + 1];
  switch (ssIdx) {
    case 0:
      _mv[0] = row(block);
      _mv[1] = col(block);
    case 1:
      _mv[0] = _roundQ2(row(block) + row(block + 2));
      _mv[1] = _roundQ2(col(block) + col(block + 2));
    case 2:
      _mv[0] = _roundQ2(row(block) + row(block + 1));
      _mv[1] = _roundQ2(col(block) + col(block + 1));
    default:
      _mv[0] = _roundQ4(row(0) + row(1) + row(2) + row(3));
      _mv[1] = _roundQ4(col(0) + col(1) + col(2) + col(3));
  }
  _mv[0] = _mv[0].toSigned(16);
  _mv[1] = _mv[1].toSigned(16);
}

int _clamp(int v, int lo, int hi) => v < lo ? lo : (v > hi ? hi : v);

/// dec_build_inter_predictors.
void _decBuildInterPredictors(
    TileState xd,
    int plane,
    int ssX,
    int ssY,
    int bw,
    int bh,
    int x,
    int y,
    int w,
    int h,
    int miX,
    int miY,
    InterpKernels kernel,
    ScaleFactors sf,
    Uint8List dstBuf,
    int dstBase,
    int dstStride,
    int mvRow,
    int mvCol,
    FrameBuffer refBuf,
    bool isScaled,
    int ref) {
  final dst = dstBase + dstStride * y + x;
  final frameWidth = refBuf.cropWidth(plane);
  final frameHeight = refBuf.cropHeight(plane);
  final refFrame = refBuf.planes[plane];
  final refOrigin = refBuf.planeOffset[plane];
  final bufStride = refBuf.stride(plane);
  int x0, y0, x016, y016, xs, ys, smvRow, smvCol;

  if (isScaled) {
    // clamp_mv_to_umv_border_sb
    final spelLeft = (4 + bw) << 4;
    final spelRight = spelLeft - 16;
    final spelTop = (4 + bh) << 4;
    final spelBottom = spelTop - 16;
    final qRow = _clamp(
        (mvRow * (1 << (1 - ssY))).toSigned(16),
        xd.mbToTopEdge * (1 << (1 - ssY)) - spelTop,
        xd.mbToBottomEdge * (1 << (1 - ssY)) + spelBottom);
    final qCol = _clamp(
        (mvCol * (1 << (1 - ssX))).toSigned(16),
        xd.mbToLeftEdge * (1 << (1 - ssX)) - spelLeft,
        xd.mbToRightEdge * (1 << (1 - ssX)) + spelRight);
    final xStart = -xd.mbToLeftEdge >> (3 + ssX);
    final yStart = -xd.mbToTopEdge >> (3 + ssY);
    x016 = sf.scaleValueX((xStart + x) << 4);
    y016 = sf.scaleValueY((yStart + y) << 4);
    x0 = sf.scaleValueX(xStart + x);
    y0 = sf.scaleValueY(yStart + y);
    // vp9_scale_mv
    final xOffQ4 = sf.scaledX((miX + x) << 4) & 15;
    final yOffQ4 = sf.scaledY((miY + y) << 4) & 15;
    smvRow = sf.scaledY(qRow) + yOffQ4;
    smvCol = sf.scaledX(qCol) + xOffQ4;
    xs = sf.xStepQ4;
    ys = sf.yStepQ4;
  } else {
    x0 = (-xd.mbToLeftEdge >> (3 + ssX)) + x;
    y0 = (-xd.mbToTopEdge >> (3 + ssY)) + y;
    x016 = x0 << 4;
    y016 = y0 << 4;
    smvRow = mvRow * (1 << (1 - ssY));
    smvCol = mvCol * (1 << (1 - ssX));
    xs = ys = 16;
  }
  final subpelX = smvCol & 15;
  final subpelY = smvRow & 15;
  x0 += smvCol >> 4;
  y0 += smvRow >> 4;
  x016 += smvCol;
  y016 += smvRow;
  final bufPtr = refOrigin + y0 * bufStride + x0;

  if (isScaled ||
      smvCol != 0 ||
      smvRow != 0 ||
      (frameWidth & 7) != 0 ||
      (frameHeight & 7) != 0) {
    var y1 = ((y016 + (h - 1) * ys) >> 4) + 1;
    var x1 = ((x016 + (w - 1) * xs) >> 4) + 1;
    var xPad = 0, yPad = 0;
    if (subpelX != 0 || sf.xStepQ4 != 16) {
      x0 -= 4 - 1;
      x1 += 4;
      xPad = 1;
    }
    if (subpelY != 0 || sf.yStepQ4 != 16) {
      y0 -= 4 - 1;
      y1 += 4;
      yPad = 1;
    }
    if (x0 < 0 ||
        x0 > frameWidth - 1 ||
        x1 < 0 ||
        x1 > frameWidth - 1 ||
        y0 < 0 ||
        y0 > frameHeight - 1 ||
        y1 < 0 ||
        y1 > frameHeight - 1) {
      final bW = x1 - x0 + 1;
      final bH = y1 - y0 + 1;
      final borderOffset = yPad * 3 * bW + xPad * 3;
      if (bW * bH > _mcBuf.length) vp9Error('Motion vector out of range');
      _buildMcBorder(refFrame, refOrigin, bufStride, _mcBuf, bW, x0, y0, bW, bH,
          frameWidth, frameHeight);
      _interPredictor(_mcBuf, borderOffset, bW, dstBuf, dst, dstStride, subpelX,
          subpelY, sf, w, h, ref, kernel, xs, ys);
      return;
    }
  }
  _interPredictor(refFrame, bufPtr, bufStride, dstBuf,
      dst, dstStride, subpelX, subpelY, sf, w, h, ref, kernel, xs, ys);
}

/// dec_build_inter_predictors_sb.
void decBuildInterPredictorsSb(
    Vp9Common cm, TileState xd, ModeInfo mi, int miRow, int miCol) {
  final miX = miCol * miSize;
  final miY = miRow * miSize;
  final kernel = vp9FilterKernels[mi.interpFilter];
  final cur = cm.curFrame;
  final isCompound = mi.hasSecondRef;
  for (var ref = 0; ref < 1 + (isCompound ? 1 : 0); ++ref) {
    final frame = ref == 0 ? mi.ref0 : mi.ref1;
    final sf = cm.frameRefSf[frame - lastFrame];
    final idx = cm.frameRefIdx[frame - lastFrame];
    if (idx < 0) vp9Error('Invalid reference frame');
    final refBuf = cm.frameBufs[idx];
    if (!sf.isValid) vp9Error('Reference frame has invalid dimensions');
    final isScaled = sf.isScaled;
    for (var plane = 0; plane < 3; ++plane) {
      final ssX = plane == 0 ? 0 : cm.subsamplingX;
      final ssY = plane == 0 ? 0 : cm.subsamplingY;
      final n4w = xd.n4W[plane], n4h = xd.n4H[plane];
      final dstBuf = cur.planes[plane];
      final dstBase = xd.dstOff[plane];
      final dstStride = cur.stride(plane);
      if (mi.sbType < block8x8) {
        var i = 0;
        for (var y = 0; y < n4h; ++y) {
          for (var x = 0; x < n4w; ++x) {
            _averageSplitMvs(ssX, ssY, mi, ref, i++);
            _decBuildInterPredictors(
                xd,
                plane,
                ssX,
                ssY,
                4 * n4w,
                4 * n4h,
                4 * x,
                4 * y,
                4,
                4,
                miX,
                miY,
                kernel,
                sf,
                dstBuf,
                dstBase,
                dstStride,
                _mv[0],
                _mv[1],
                refBuf,
                isScaled,
                ref);
          }
        }
      } else {
        _decBuildInterPredictors(
            xd,
            plane,
            ssX,
            ssY,
            4 * n4w,
            4 * n4h,
            0,
            0,
            4 * n4w,
            4 * n4h,
            miX,
            miY,
            kernel,
            sf,
            dstBuf,
            dstBase,
            dstStride,
            mi.mv[2 * ref],
            mi.mv[2 * ref + 1],
            refBuf,
            isScaled,
            ref);
      }
    }
  }
}
