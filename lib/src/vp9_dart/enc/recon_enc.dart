part of '../encoder.dart';

final Uint8List _encLeftCol = Uint8List(32);
final Uint8List _encAboveData = Uint8List(64 + 16);
const int _encAboveRow = 16;
const int _needLeft = 1 << 1, _needAbove = 1 << 2, _needAboveRight = 1 << 3;

/// MV of the last [_averageSplitMv] call.
int _splitMvRow = 0, _splitMvCol = 0;

int _roundMvCompQ4(int v) => (v < 0 ? v - 2 : v + 2) ~/ 4;
int _roundMvCompQ2(int v) => (v < 0 ? v - 1 : v + 1) ~/ 2;

/// average_split_mvs.
void _averageSplitMv(int ssX, int ssY, ModeInfo mi, int ref, int block) {
  final b = mi.bmiMv;
  int row(int k) => b[k * 4 + ref * 2];
  int col(int k) => b[k * 4 + ref * 2 + 1];
  final ssIdx = ((ssX > 0 ? 1 : 0) << 1) | (ssY > 0 ? 1 : 0);
  switch (ssIdx) {
    case 0:
      _splitMvRow = row(block);
      _splitMvCol = col(block);
    case 1:
      _splitMvRow = _roundMvCompQ2(row(block) + row(block + 2));
      _splitMvCol = _roundMvCompQ2(col(block) + col(block + 2));
    case 2:
      _splitMvRow = _roundMvCompQ2(row(block) + row(block + 1));
      _splitMvCol = _roundMvCompQ2(col(block) + col(block + 1));
    default:
      _splitMvRow = _roundMvCompQ4(row(0) + row(1) + row(2) + row(3));
      _splitMvCol = _roundMvCompQ4(col(0) + col(1) + col(2) + col(3));
  }
  _splitMvRow = _splitMvRow.toSigned(16);
  _splitMvCol = _splitMvCol.toSigned(16);
}

/// inter_predictor (unscaled): sf->predict[subpel_x != 0][subpel_y != 0][ref].
void _encInterPredictor(
    Uint8List src,
    int srcOff,
    int srcStride,
    Uint8List dst,
    int dstOff,
    int dstStride,
    int subpelX,
    int subpelY,
    int w,
    int h,
    int ref,
    InterpKernels kernel) {
  final avg = ref != 0;
  if (subpelX != 0 && subpelY != 0) {
    (avg ? vpxConvolve8Avg : vpxConvolve8)(src, srcOff, srcStride, dst, dstOff,
        dstStride, kernel, subpelX, 16, subpelY, 16, w, h);
  } else if (subpelX != 0) {
    (avg ? vpxConvolve8AvgHoriz : vpxConvolve8Horiz)(src, srcOff, srcStride,
        dst, dstOff, dstStride, kernel, subpelX, 16, subpelY, 16, w, h);
  } else if (subpelY != 0) {
    (avg ? vpxConvolve8AvgVert : vpxConvolve8Vert)(src, srcOff, srcStride, dst,
        dstOff, dstStride, kernel, subpelX, 16, subpelY, 16, w, h);
  } else {
    (avg ? vpxConvolveAvg : vpxConvolveCopy)(src, srcOff, srcStride, dst,
        dstOff, dstStride, kernel, subpelX, 16, subpelY, 16, w, h);
  }
}

/// Encoder-side prediction: vp9/common/vp9_reconinter.c
/// (build_inter_predictors*) and vp9_reconintra.c (vp9_predict_intra_block
/// with distinct reference and destination buffers).
extension _ReconEnc on _Enc {
  /// build_inter_predictors_for_planes.
  void _buildInterPredictorsSb(
      int miRow, int miCol, int bsize, int planeFrom, int planeTo) {
    final mi = x.mi;
    for (var plane = planeFrom; plane <= planeTo; ++plane) {
      final pd = x.planes[plane];
      final planeBsize = _planeBsize(bsize, pd.ssX, pd.ssY);
      final n4w = num4x4BlocksWideLookup[planeBsize];
      final n4h = num4x4BlocksHighLookup[planeBsize];
      final bw = 4 * n4w, bh = 4 * n4h;
      if (mi.sbType < block8x8) {
        var i = 0;
        for (var y = 0; y < n4h; ++y) {
          for (var xx = 0; xx < n4w; ++xx) {
            _buildInterPredictors(plane, i++, bw, bh, 4 * xx, 4 * y, 4, 4);
          }
        }
      } else {
        _buildInterPredictors(plane, 0, bw, bh, 0, 0, bw, bh);
      }
    }
  }

  /// build_inter_predictors (unscaled references).
  void _buildInterPredictors(
      int plane, int block, int bw, int bh, int x0, int y0, int w, int h) {
    final pd = x.planes[plane];
    final mi = x.mi;
    final isCompound = mi.hasSecondRef;
    final kernel = vp9FilterKernels[mi.interpFilter];
    for (var ref = 0; ref < 1 + _b(isCompound); ++ref) {
      final preBuf = pd.pre[ref];
      final dstBuf = pd.dst;
      final dst = dstBuf.off + dstBuf.stride * y0 + x0;
      int mvRow, mvCol;
      if (mi.sbType < block8x8) {
        _averageSplitMv(pd.ssX, pd.ssY, mi, ref, block);
        mvRow = _splitMvRow;
        mvCol = _splitMvCol;
      } else {
        mvRow = mi.mv[2 * ref];
        mvCol = mi.mv[2 * ref + 1];
      }
      // clamp_mv_to_umv_border_sb.
      final spelLeft = (_interpExtend + bw) << 4;
      final spelRight = spelLeft - 16;
      final spelTop = (_interpExtend + bh) << 4;
      final spelBottom = spelTop - 16;
      final qRow = _clampI(
          (mvRow * (1 << (1 - pd.ssY))).toSigned(16),
          x.mbToTopEdge * (1 << (1 - pd.ssY)) - spelTop,
          x.mbToBottomEdge * (1 << (1 - pd.ssY)) + spelBottom);
      final qCol = _clampI(
          (mvCol * (1 << (1 - pd.ssX))).toSigned(16),
          x.mbToLeftEdge * (1 << (1 - pd.ssX)) - spelLeft,
          x.mbToRightEdge * (1 << (1 - pd.ssX)) + spelRight);
      final subpelX = qCol & 15;
      final subpelY = qRow & 15;
      final pre = preBuf.off +
          y0 * preBuf.stride +
          x0 +
          (qRow >> 4) * preBuf.stride +
          (qCol >> 4);
      _encInterPredictor(preBuf.buf, pre, preBuf.stride, dstBuf.buf, dst,
          dstBuf.stride, subpelX, subpelY, w, h, ref, kernel);
    }
  }

  /// vp9_predict_intra_block (+ build_intra_predictors): neighbours are read
  /// from [ref] and the prediction is written to [dst].
  void _predictIntraBlock(
      int bwlIn,
      int txSize,
      int mode,
      Uint8List ref,
      int refOff,
      int refStride,
      Uint8List dst,
      int dstOff,
      int dstStride,
      int aoff,
      int loff,
      int plane) {
    final bw = 1 << bwlIn;
    final txw = 1 << txSize;
    final upAvailable = loff != 0 || x.aboveMi != null;
    final leftAvailable = aoff != 0 || x.leftMi != null;
    final rightAvailable = (aoff + txw) < bw;
    final xx = aoff * 4, yy = loff * 4;
    final bs = 4 << txSize;
    final pd = x.planes[plane];
    final cur = x.curBuf!;
    final frameWidth = plane == 0 ? cur.yWidth : cur.uvWidth;
    final frameHeight = plane == 0 ? cur.yHeight : cur.uvHeight;
    final x0 = (-x.mbToLeftEdge >> (3 + pd.ssX)) + xx;
    final y0 = (-x.mbToTopEdge >> (3 + pd.ssY)) + yy;
    final ext = extendModes[mode];
    final left = _encLeftCol;
    final above = _encAboveData;
    Uint8List aboveBuf = above;
    var aboveOff = _encAboveRow;
    const ar = _encAboveRow;

    if ((ext & _needLeft) != 0) {
      if (leftAvailable) {
        if (x.mbToBottomEdge < 0) {
          if (y0 + bs <= frameHeight) {
            for (var i = 0; i < bs; ++i) {
              left[i] = ref[refOff + i * refStride - 1];
            }
          } else {
            final extendBottom = frameHeight - y0;
            var i = 0;
            for (; i < extendBottom; ++i) {
              left[i] = ref[refOff + i * refStride - 1];
            }
            for (; i < bs; ++i) {
              left[i] = ref[refOff + (extendBottom - 1) * refStride - 1];
            }
          }
        } else {
          for (var i = 0; i < bs; ++i) {
            left[i] = ref[refOff + i * refStride - 1];
          }
        }
      } else {
        left.fillRange(0, bs, 129);
      }
    }

    if ((ext & _needAbove) != 0) {
      if (upAvailable) {
        final aboveRef = refOff - refStride;
        if (x.mbToRightEdge < 0) {
          if (x0 + bs <= frameWidth) {
            above.setRange(ar, ar + bs, ref, aboveRef);
          } else if (x0 <= frameWidth) {
            final r = frameWidth - x0;
            above.setRange(ar, ar + r, ref, aboveRef);
            above.fillRange(ar + r, ar + bs, above[ar + r - 1]);
          }
        } else {
          if (bs == 4 && rightAvailable && leftAvailable) {
            aboveBuf = ref;
            aboveOff = aboveRef;
          } else {
            above.setRange(ar, ar + bs, ref, aboveRef);
          }
        }
        if (!identical(aboveBuf, ref)) {
          above[ar - 1] = leftAvailable ? ref[aboveRef - 1] : 129;
        }
      } else {
        above.fillRange(ar, ar + bs, 127);
        above[ar - 1] = 127;
      }
    }

    if ((ext & _needAboveRight) != 0) {
      if (upAvailable) {
        final aboveRef = refOff - refStride;
        if (x.mbToRightEdge < 0) {
          if (x0 + 2 * bs <= frameWidth) {
            if (rightAvailable && bs == 4) {
              above.setRange(ar, ar + 2 * bs, ref, aboveRef);
            } else {
              above.setRange(ar, ar + bs, ref, aboveRef);
              above.fillRange(ar + bs, ar + 2 * bs, above[ar + bs - 1]);
            }
          } else if (x0 + bs <= frameWidth) {
            final r = frameWidth - x0;
            if (rightAvailable && bs == 4) {
              above.setRange(ar, ar + r, ref, aboveRef);
              above.fillRange(ar + r, ar + 2 * bs, above[ar + r - 1]);
            } else {
              above.setRange(ar, ar + bs, ref, aboveRef);
              above.fillRange(ar + bs, ar + 2 * bs, above[ar + bs - 1]);
            }
          } else if (x0 <= frameWidth) {
            final r = frameWidth - x0;
            above.setRange(ar, ar + r, ref, aboveRef);
            above.fillRange(ar + r, ar + 2 * bs, above[ar + r - 1]);
          }
          above[ar - 1] = leftAvailable ? ref[aboveRef - 1] : 129;
        } else {
          if (bs == 4 && rightAvailable && leftAvailable) {
            aboveBuf = ref;
            aboveOff = aboveRef;
          } else {
            above.setRange(ar, ar + bs, ref, aboveRef);
            if (bs == 4 && rightAvailable) {
              above.setRange(ar + bs, ar + 2 * bs, ref, aboveRef + bs);
            } else {
              above.fillRange(ar + bs, ar + 2 * bs, above[ar + bs - 1]);
            }
            above[ar - 1] = leftAvailable ? ref[aboveRef - 1] : 129;
          }
        }
      } else {
        above.fillRange(ar, ar + 2 * bs, 127);
        above[ar - 1] = 127;
      }
    }

    if (mode == dcPred) {
      dcPredTable[leftAvailable ? 1 : 0][upAvailable ? 1 : 0]
          [txSize](dst, dstOff, dstStride, aboveBuf, aboveOff, left, 0);
    } else {
      intraPredTable[mode]
          [txSize](dst, dstOff, dstStride, aboveBuf, aboveOff, left, 0);
    }
  }
}
