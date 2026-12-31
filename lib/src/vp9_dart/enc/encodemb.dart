part of '../encoder.dart';

/// vp9_scan_orders[tx_size][tx_type] (scan, neighbors).
final List<List<Int16List>> _scanTab = [
  [scan0_0, scan0_1, scan0_2, scan0_3],
  [scan1_0, scan1_1, scan1_2, scan1_3],
  [scan2_0, scan2_1, scan2_2, scan2_3],
  [scan3_0, scan3_1, scan3_2, scan3_3],
];
final List<List<Int16List>> _nbTab = [
  [neighbors0_0, neighbors0_1, neighbors0_2, neighbors0_3],
  [neighbors1_0, neighbors1_1, neighbors1_2, neighbors1_3],
  [neighbors2_0, neighbors2_1, neighbors2_2, neighbors2_3],
  [neighbors3_0, neighbors3_1, neighbors3_2, neighbors3_3],
];

/// get_uv_tx_size.
int _uvTxSize(ModeInfo mi, int ssX, int ssY) {
  if (mi.sbType < block8x8) return tx4x4;
  return uvTxsizeLookup[((mi.sbType * 4 + mi.txSize) * 2 + ssX) * 2 + ssY];
}

/// Transform/quantization of residual blocks: vp9/encoder/vp9_encodemb.c.
extension _EncodeMb on _Enc {
  /// The transform size of [plane] for the current block.
  int _planeTxSize(int plane) {
    final pd = x.planes[plane];
    return plane != 0 ? _uvTxSize(x.mi, pd.ssX, pd.ssY) : x.mi.txSize;
  }

  /// vp9_foreach_transformed_block_in_plane.
  void _foreachTransformedBlockInPlane(
      int bsize,
      int plane,
      void Function(int plane, int block, int row, int col, int planeBsize,
              int txSize)
          visit) {
    final pd = x.planes[plane];
    final txSize = _planeTxSize(plane);
    final planeBsize = _planeBsize(bsize, pd.ssX, pd.ssY);
    final n4w = num4x4BlocksWideLookup[planeBsize];
    final n4h = num4x4BlocksHighLookup[planeBsize];
    final step = 1 << (txSize << 1);
    final maxW =
        n4w + (x.mbToRightEdge >= 0 ? 0 : x.mbToRightEdge >> (5 + pd.ssX));
    final maxH =
        n4h + (x.mbToBottomEdge >= 0 ? 0 : x.mbToBottomEdge >> (5 + pd.ssY));
    final extraStep = ((n4w - maxW) >> txSize) * step;
    var i = 0;
    for (var r = 0; r < maxH; r += 1 << txSize) {
      for (var c = 0; c < maxW; c += 1 << txSize) {
        visit(plane, i, r, c, planeBsize, txSize);
        i += step;
      }
      i += extraStep;
    }
  }

  /// vp9_subtract_plane.
  void _subtractPlane(int bsize, int plane) {
    final p = x.planes[plane];
    final planeBsize = _planeBsize(bsize, p.ssX, p.ssY);
    final bw = 4 * num4x4BlocksWideLookup[planeBsize];
    final bh = 4 * num4x4BlocksHighLookup[planeBsize];
    vpxSubtractBlock(bh, bw, p.srcDiff, 0, bw, p.src.buf, p.src.off,
        p.src.stride, p.dst.buf, p.dst.off, p.dst.stride);
  }

  /// vp9_xform_quant_fp.
  void _xformQuantFp(
      int plane, int block, int row, int col, int planeBsize, int txSize) {
    final p = x.planes[plane];
    final scan = _scanTab[txSize][0];
    final off = block * 16;
    final diffStride = 4 * num4x4BlocksWideLookup[planeBsize];
    final srcDiff = 4 * (row * diffStride + col);
    switch (txSize) {
      case tx32x32:
        vpxFdct32x32(p.srcDiff, srcDiff, diffStride, p.coeff, off,
            rd: x.useLp32x32fdct != 0);
        p.eobs[block] = vp9QuantizeFp32x32(
            p.coeff, off, 1024, p.q, p.qcoeff, off, p.dqcoeff, off, scan);
      case tx16x16:
        vpxFdct16x16(p.srcDiff, srcDiff, diffStride, p.coeff, off);
        p.eobs[block] = vp9QuantizeFp(
            p.coeff, off, 256, p.q, p.qcoeff, off, p.dqcoeff, off, scan);
      case tx8x8:
        vpxFdct8x8(p.srcDiff, srcDiff, diffStride, p.coeff, off);
        p.eobs[block] = vp9QuantizeFp(
            p.coeff, off, 64, p.q, p.qcoeff, off, p.dqcoeff, off, scan);
      default:
        _fwdTxfm4x4(p.srcDiff, srcDiff, diffStride, p.coeff, off);
        p.eobs[block] = vp9QuantizeFp(
            p.coeff, off, 16, p.q, p.qcoeff, off, p.dqcoeff, off, scan);
    }
  }

  /// vp9_xform_quant.
  void _xformQuant(
      int plane, int block, int row, int col, int planeBsize, int txSize) {
    final p = x.planes[plane];
    final scan = _scanTab[txSize][0];
    final off = block * 16;
    final diffStride = 4 * num4x4BlocksWideLookup[planeBsize];
    final srcDiff = 4 * (row * diffStride + col);
    switch (txSize) {
      case tx32x32:
        vpxFdct32x32(p.srcDiff, srcDiff, diffStride, p.coeff, off,
            rd: x.useLp32x32fdct != 0);
        p.eobs[block] = vpxQuantizeB32x32(
            p.coeff, off, p.q, p.qcoeff, off, p.dqcoeff, off, scan);
      case tx16x16:
        vpxFdct16x16(p.srcDiff, srcDiff, diffStride, p.coeff, off);
        p.eobs[block] = vpxQuantizeB(
            p.coeff, off, 256, p.q, p.qcoeff, off, p.dqcoeff, off, scan);
      case tx8x8:
        vpxFdct8x8(p.srcDiff, srcDiff, diffStride, p.coeff, off);
        p.eobs[block] = vpxQuantizeB(
            p.coeff, off, 64, p.q, p.qcoeff, off, p.dqcoeff, off, scan);
      default:
        _fwdTxfm4x4(p.srcDiff, srcDiff, diffStride, p.coeff, off);
        p.eobs[block] = vpxQuantizeB(
            p.coeff, off, 16, p.q, p.qcoeff, off, p.dqcoeff, off, scan);
    }
  }

  /// x->fwd_txfm4x4.
  void _fwdTxfm4x4(
      Int16List input, int inOff, int stride, Int16List out, int outOff) {
    if (x.lossless) {
      vp9Fwht4x4(input, inOff, stride, out, outOff);
    } else {
      vpxFdct4x4(input, inOff, stride, out, outOff);
    }
  }

  /// x->inv_txfm_add.
  void _invTxfm4x4Add(Int16List input, int inOff, Uint8List dst, int dstOff,
      int stride, int eob) {
    if (x.lossless) {
      vp9Iwht4x4Add(input, inOff, dst, dstOff, stride, eob);
    } else {
      vp9Idct4x4Add(input, inOff, dst, dstOff, stride, eob);
    }
  }

  /// encode_block (no trellis optimization).
  void _encodeBlock(
      int plane, int block, int row, int col, int planeBsize, int txSize) {
    final p = x.planes[plane];
    final dst = p.dst.off + 4 * row * p.dst.stride + 4 * col;
    if (x.skipRecode == 0) {
      if (x.quantFp != 0) {
        if (x.skipTxfm[0] == _skipTxfmAcDc && plane == 0) {
          p.eobs[block] = 0;
          return;
        }
        _xformQuantFp(plane, block, row, col, planeBsize, txSize);
      } else {
        if (maxTxsizeLookup[planeBsize] == txSize) {
          final idx = (plane << 2) + (block >> (txSize << 1));
          if (x.skipTxfm[idx] == _skipTxfmNone) {
            _xformQuant(plane, block, row, col, planeBsize, txSize);
          } else if (x.skipTxfm[idx] == _skipTxfmAcOnly) {
            throw UnsupportedError('vp9_xform_quant_dc');
          } else {
            p.eobs[block] = 0;
            return;
          }
        } else {
          _xformQuant(plane, block, row, col, planeBsize, txSize);
        }
      }
    }
    final eob = p.eobs[block];
    if (eob != 0) x.mi.skip = 0;
    if (x.skipEncode != 0 || eob == 0) return;
    final off = block * 16;
    final buf = p.dst.buf, stride = p.dst.stride;
    switch (txSize) {
      case tx32x32:
        vp9Idct32x32Add(p.dqcoeff, off, buf, dst, stride, eob);
      case tx16x16:
        vp9Idct16x16Add(p.dqcoeff, off, buf, dst, stride, eob);
      case tx8x8:
        vp9Idct8x8Add(p.dqcoeff, off, buf, dst, stride, eob);
      default:
        _invTxfm4x4Add(p.dqcoeff, off, buf, dst, stride, eob);
    }
  }

  /// vp9_encode_sb.
  void _encodeSb(int bsize, int miRow, int miCol, bool outputEnabled) {
    x.mi.skip = 1;
    if (x.skip != 0) return;
    for (var plane = 0; plane < 3; ++plane) {
      if (x.skipRecode == 0) _subtractPlane(bsize, plane);
      _foreachTransformedBlockInPlane(bsize, plane, _encodeBlock);
    }
  }

  /// vp9_encode_block_intra (no trellis optimization).
  void _encodeBlockIntra(
      int plane, int block, int row, int col, int planeBsize, int txSize) {
    final mi = x.mi;
    final p = x.planes[plane];
    final off = block * 16;
    var txType = 0;
    int mode;
    Int16List scan;
    final bwl = bWidthLog2Lookup[planeBsize];
    final diffStride = 4 * (1 << bwl);
    final dstStride = p.dst.stride, srcStride = p.src.stride;
    final dst = p.dst.off + 4 * (row * dstStride + col);
    final src = p.src.off + 4 * (row * srcStride + col);
    final srcDiff = 4 * (row * diffStride + col);
    final isLumaIntra = plane == 0 && !x.lossless && !mi.isInter;
    if (txSize == tx4x4) {
      mode = plane == 0 ? mi.yMode(block) : mi.uvMode;
      if (isLumaIntra) txType = intraModeToTxTypeLookup[mi.yMode(block)];
      scan = _scanTab[tx4x4][txType];
    } else {
      mode = plane == 0 ? mi.mode : mi.uvMode;
      if (txSize == tx32x32) {
        scan = _scanTab[tx32x32][0];
      } else {
        if (isLumaIntra) txType = intraModeToTxTypeLookup[mi.mode];
        scan = _scanTab[txSize][txType];
      }
    }
    if (x.skipEncode != 0) {
      _predictIntraBlock(bwl, txSize, mode, p.src.buf, src, srcStride,
          p.dst.buf, dst, dstStride, col, row, plane);
    } else {
      _predictIntraBlock(bwl, txSize, mode, p.dst.buf, dst, dstStride,
          p.dst.buf, dst, dstStride, col, row, plane);
    }
    if (x.skipRecode == 0) {
      final n = (1 << txSize) << 2;
      vpxSubtractBlock(n, n, p.srcDiff, srcDiff, diffStride, p.src.buf, src,
          srcStride, p.dst.buf, dst, dstStride);
    }
    final buf = p.dst.buf;
    switch (txSize) {
      case tx32x32:
        if (x.skipRecode == 0) {
          vpxFdct32x32(p.srcDiff, srcDiff, diffStride, p.coeff, off,
              rd: x.useLp32x32fdct != 0);
          p.eobs[block] = vpxQuantizeB32x32(
              p.coeff, off, p.q, p.qcoeff, off, p.dqcoeff, off, scan);
        }
        if (x.skipEncode == 0 && p.eobs[block] != 0) {
          vp9Idct32x32Add(p.dqcoeff, off, buf, dst, dstStride, p.eobs[block]);
        }
      case tx16x16:
        if (x.skipRecode == 0) {
          vp9Fht16x16(p.srcDiff, srcDiff, diffStride, p.coeff, off, txType);
          p.eobs[block] = vpxQuantizeB(
              p.coeff, off, 256, p.q, p.qcoeff, off, p.dqcoeff, off, scan);
        }
        if (x.skipEncode == 0 && p.eobs[block] != 0) {
          vp9Iht16x16Add(
              p.dqcoeff, off, buf, dst, dstStride, p.eobs[block], txType);
        }
      case tx8x8:
        if (x.skipRecode == 0) {
          vp9Fht8x8(p.srcDiff, srcDiff, diffStride, p.coeff, off, txType);
          p.eobs[block] = vpxQuantizeB(
              p.coeff, off, 64, p.q, p.qcoeff, off, p.dqcoeff, off, scan);
        }
        if (x.skipEncode == 0 && p.eobs[block] != 0) {
          vp9Iht8x8Add(
              p.dqcoeff, off, buf, dst, dstStride, p.eobs[block], txType);
        }
      default:
        if (x.skipRecode == 0) {
          if (txType != 0) {
            vp9Fht4x4(p.srcDiff, srcDiff, diffStride, p.coeff, off, txType);
          } else {
            _fwdTxfm4x4(p.srcDiff, srcDiff, diffStride, p.coeff, off);
          }
          p.eobs[block] = vpxQuantizeB(
              p.coeff, off, 16, p.q, p.qcoeff, off, p.dqcoeff, off, scan);
        }
        if (x.skipEncode == 0 && p.eobs[block] != 0) {
          if (txType == 0) {
            _invTxfm4x4Add(p.dqcoeff, off, buf, dst, dstStride, p.eobs[block]);
          } else {
            vp9Iht4x4Add(
                p.dqcoeff, off, buf, dst, dstStride, p.eobs[block], txType);
          }
        }
    }
    if (p.eobs[block] != 0) mi.skip = 0;
  }

  /// vp9_encode_intra_block_plane (enable_trellis_opt has no effect: no
  /// coefficient optimization at real-time speeds).
  void _encodeIntraBlockPlane(int bsize, int plane, bool enableTrellisOpt) {
    _foreachTransformedBlockInPlane(bsize, plane, _encodeBlockIntra);
  }
}
