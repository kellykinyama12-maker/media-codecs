// Loop filter masks and frame filtering: port of libvpx 1.16.0
// vp9/common/vp9_loopfilter.c (8-bit; vp9_loop_filter_frame_init,
// vp9_build_mask, vp9_adjust_mask, vp9_filter_block_plane_{ss00,ss11,
// non420} and loop_filter_rows).

import 'dart:typed_data';

import 'common.dart';
import 'dsp/loopfilter.dart';
import 'tables.g.dart';

const int _tx4x4 = 0, _tx8x8 = 1, _tx16x16 = 2, _tx32x32 = 3;

int _clamp(int v, int lo, int hi) => v < lo ? lo : (v > hi ? hi : v);

/// vp9_loop_filter_frame_init.
void loopFilterFrameInit(Vp9Common cm, int defaultFiltLvl) {
  final lf = cm.lf;
  final seg = cm.seg;
  final scale = 1 << (defaultFiltLvl >> 5);
  if (lf.lastSharpnessLevel != lf.sharpnessLevel) {
    lf.updateSharpness(lf.sharpnessLevel);
    lf.lastSharpnessLevel = lf.sharpnessLevel;
  }
  for (var segId = 0; segId < maxSegments; segId++) {
    var lvlSeg = defaultFiltLvl;
    if (seg.active(segId, segLvlAltLf)) {
      final data = seg.data(segId, segLvlAltLf);
      lvlSeg = _clamp(
          seg.absDelta == segmentAbsData ? data : defaultFiltLvl + data,
          0,
          maxLoopFilter);
    }
    final b = segId * 8;
    if (!lf.modeRefDeltaEnabled) {
      lf.lvl.fillRange(b, b + 8, lvlSeg);
    } else {
      final intraLvl = lvlSeg + lf.refDeltas[intraFrame] * scale;
      lf.lvl[b] = _clamp(intraLvl, 0, maxLoopFilter);
      for (var ref = lastFrame; ref < 4; ++ref) {
        for (var mode = 0; mode < 2; ++mode) {
          final interLvl =
              lvlSeg + lf.refDeltas[ref] * scale + lf.modeDeltas[mode] * scale;
          lf.lvl[b + ref * 2 + mode] = _clamp(interLvl, 0, maxLoopFilter);
        }
      }
    }
  }
}

/// vp9_build_mask: adds the block's edges to its superblock's mask.
void buildMask(
    Vp9Common cm, ModeInfo mi, int miRow, int miCol, int bw, int bh) {
  final blockSize = mi.sbType;
  final txSizeY = mi.txSize;
  final lf = cm.lf;
  final filterLevel = lf.filterLevelOf(mi);
  final txSizeUv = uvTxsizeLookup[blockSize * 16 + txSizeY * 4 + 3];
  final lfm = cm.lfm[(miRow >> 3) * cm.lfmStride + (miCol >> 3)];
  final rowInSb = miRow & 7, colInSb = miCol & 7;
  final shiftY = colInSb + (rowInSb << 3);
  final shiftUv = (colInSb >> 1) + ((rowInSb >> 1) << 2);
  final buildUv = firstBlockIn16x16[rowInSb * 8 + colInSb] != 0;

  if (filterLevel == 0) return;
  var index = shiftY;
  for (var i = 0; i < bh; i++) {
    lfm.lflY.fillRange(index, index + bw, filterLevel);
    index += 8;
  }

  lfm.aboveY[txSizeY] |= abovePredictionMask[blockSize] << shiftY;
  lfm.leftY[txSizeY] |= leftPredictionMask[blockSize] << shiftY;
  if (buildUv) {
    lfm.aboveUv[txSizeUv] = (lfm.aboveUv[txSizeUv] |
            (abovePredictionMaskUv[blockSize] << shiftUv)) &
        0xffff;
    lfm.leftUv[txSizeUv] =
        (lfm.leftUv[txSizeUv] | (leftPredictionMaskUv[blockSize] << shiftUv)) &
            0xffff;
  }

  if (mi.skip != 0 && mi.isInter) return;

  lfm.aboveY[txSizeY] |=
      (sizeMask[blockSize] & above64x64TxformMask[txSizeY]) << shiftY;
  lfm.leftY[txSizeY] |=
      (sizeMask[blockSize] & left64x64TxformMask[txSizeY]) << shiftY;
  if (buildUv) {
    lfm.aboveUv[txSizeUv] = (lfm.aboveUv[txSizeUv] |
            ((sizeMaskUv[blockSize] & above64x64TxformMaskUv[txSizeUv]) <<
                shiftUv)) &
        0xffff;
    lfm.leftUv[txSizeUv] = (lfm.leftUv[txSizeUv] |
            ((sizeMaskUv[blockSize] & left64x64TxformMaskUv[txSizeUv]) <<
                shiftUv)) &
        0xffff;
  }
  if (txSizeY == _tx4x4) lfm.int4x4Y |= sizeMask[blockSize] << shiftY;
  if (buildUv && txSizeUv == _tx4x4) {
    lfm.int4x4Uv =
        (lfm.int4x4Uv | ((sizeMaskUv[blockSize] & 0xffff) << shiftUv)) & 0xffff;
  }
}

const int _leftBorder = 0x1111111111111111;
const int _aboveBorder = 0x000000ff000000ff;
const int _leftBorderUv = 0x1111;
const int _aboveBorderUv = 0x000f;

/// vp9_adjust_mask.
void _adjustMask(Vp9Common cm, int miRow, int miCol, LoopFilterMask lfm) {
  lfm.leftY[_tx16x16] |= lfm.leftY[_tx32x32];
  lfm.aboveY[_tx16x16] |= lfm.aboveY[_tx32x32];
  lfm.leftUv[_tx16x16] |= lfm.leftUv[_tx32x32];
  lfm.aboveUv[_tx16x16] |= lfm.aboveUv[_tx32x32];

  lfm.leftY[_tx8x8] |= lfm.leftY[_tx4x4] & _leftBorder;
  lfm.leftY[_tx4x4] &= ~_leftBorder;
  lfm.aboveY[_tx8x8] |= lfm.aboveY[_tx4x4] & _aboveBorder;
  lfm.aboveY[_tx4x4] &= ~_aboveBorder;
  lfm.leftUv[_tx8x8] |= lfm.leftUv[_tx4x4] & _leftBorderUv;
  lfm.leftUv[_tx4x4] &= ~_leftBorderUv & 0xffff;
  lfm.aboveUv[_tx8x8] |= lfm.aboveUv[_tx4x4] & _aboveBorderUv;
  lfm.aboveUv[_tx4x4] &= ~_aboveBorderUv & 0xffff;

  if (miRow + miBlockSize > cm.miRows) {
    final rows = cm.miRows - miRow;
    final maskY = (1 << (rows << 3)) - 1;
    final maskUv = ((1 << (((rows + 1) >> 1) << 2)) - 1) & 0xffff;
    for (var i = 0; i < _tx32x32; i++) {
      lfm.leftY[i] &= maskY;
      lfm.aboveY[i] &= maskY;
      lfm.leftUv[i] &= maskUv;
      lfm.aboveUv[i] &= maskUv;
    }
    lfm.int4x4Y &= maskY;
    lfm.int4x4Uv &= maskUv;
    if (rows == 1) {
      lfm.aboveUv[_tx8x8] |= lfm.aboveUv[_tx16x16];
      lfm.aboveUv[_tx16x16] = 0;
    }
    if (rows == 5) {
      lfm.aboveUv[_tx8x8] |= lfm.aboveUv[_tx16x16] & 0xff00;
      lfm.aboveUv[_tx16x16] &= ~(lfm.aboveUv[_tx16x16] & 0xff00) & 0xffff;
    }
  }

  if (miCol + miBlockSize > cm.miCols) {
    final columns = cm.miCols - miCol;
    final maskY = ((1 << columns) - 1) * 0x0101010101010101;
    final maskUv = (((1 << ((columns + 1) >> 1)) - 1) * 0x1111) & 0xffff;
    final maskUvInt = (((1 << (columns >> 1)) - 1) * 0x1111) & 0xffff;
    for (var i = 0; i < _tx32x32; i++) {
      lfm.leftY[i] &= maskY;
      lfm.aboveY[i] &= maskY;
      lfm.leftUv[i] &= maskUv;
      lfm.aboveUv[i] &= maskUv;
    }
    lfm.int4x4Y &= maskY;
    lfm.int4x4Uv &= maskUvInt;
    if (columns == 1) {
      lfm.leftUv[_tx8x8] |= lfm.leftUv[_tx16x16];
      lfm.leftUv[_tx16x16] = 0;
    }
    if (columns == 5) {
      lfm.leftUv[_tx8x8] |= lfm.leftUv[_tx16x16] & 0xcccc;
      lfm.leftUv[_tx16x16] &= ~(lfm.leftUv[_tx16x16] & 0xcccc) & 0xffff;
    }
  }
  if (miCol == 0) {
    for (var i = 0; i < _tx32x32; i++) {
      lfm.leftY[i] &= 0xfefefefefefefefe;
      lfm.leftUv[i] &= 0xeeee;
    }
  }
}

/// filter_selectively_vert_row2.
void _filterSelectivelyVertRow2(
    int subsamplingFactor,
    Uint8List s,
    int off,
    int pitch,
    int mask16x16,
    int mask8x8,
    int mask4x4,
    int mask4x4Int,
    LoopFilterParams lf,
    Uint8List lfl,
    int lflOff) {
  final dualMaskCutoff = subsamplingFactor != 0 ? 0xff : 0xffff;
  final lflForward = subsamplingFactor != 0 ? 4 : 8;
  final dualOne = 1 | (1 << lflForward);
  final mblim = lf.mblim, lim = lf.lim, hev = lf.hevThr;
  var s0 = off;
  for (var mask = (mask16x16 | mask8x8 | mask4x4 | mask4x4Int) & dualMaskCutoff;
      mask != 0;
      mask = (mask & ~dualOne) >> 1) {
    if ((mask & dualOne) != 0) {
      final l0 = lfl[lflOff], l1 = lfl[lflOff + lflForward];
      final s1 = s0 + 8 * pitch;
      if ((mask16x16 & dualOne) != 0) {
        if ((mask16x16 & dualOne) == dualOne) {
          vpxLpfVertical16Dual(s, s0, pitch, mblim[l0], lim[l0], hev[l0]);
        } else {
          final second = (mask16x16 & 1) == 0;
          final l = second ? l1 : l0;
          vpxLpfVertical16(
              s, second ? s1 : s0, pitch, mblim[l], lim[l], hev[l]);
        }
      }
      if ((mask8x8 & dualOne) != 0) {
        if ((mask8x8 & dualOne) == dualOne) {
          vpxLpfVertical8Dual(s, s0, pitch, mblim[l0], lim[l0], hev[l0],
              mblim[l1], lim[l1], hev[l1]);
        } else {
          final second = (mask8x8 & 1) == 0;
          final l = second ? l1 : l0;
          vpxLpfVertical8(s, second ? s1 : s0, pitch, mblim[l], lim[l], hev[l]);
        }
      }
      if ((mask4x4 & dualOne) != 0) {
        if ((mask4x4 & dualOne) == dualOne) {
          vpxLpfVertical4Dual(s, s0, pitch, mblim[l0], lim[l0], hev[l0],
              mblim[l1], lim[l1], hev[l1]);
        } else {
          final second = (mask4x4 & 1) == 0;
          final l = second ? l1 : l0;
          vpxLpfVertical4(s, second ? s1 : s0, pitch, mblim[l], lim[l], hev[l]);
        }
      }
      if ((mask4x4Int & dualOne) != 0) {
        if ((mask4x4Int & dualOne) == dualOne) {
          vpxLpfVertical4Dual(s, s0 + 4, pitch, mblim[l0], lim[l0], hev[l0],
              mblim[l1], lim[l1], hev[l1]);
        } else {
          final second = (mask4x4Int & 1) == 0;
          final l = second ? l1 : l0;
          vpxLpfVertical4(
              s, (second ? s1 : s0) + 4, pitch, mblim[l], lim[l], hev[l]);
        }
      }
    }
    s0 += 8;
    lflOff += 1;
    mask16x16 >>= 1;
    mask8x8 >>= 1;
    mask4x4 >>= 1;
    mask4x4Int >>= 1;
  }
}

/// filter_selectively_horiz.
void _filterSelectivelyHoriz(
    Uint8List s,
    int off,
    int pitch,
    int mask16x16,
    int mask8x8,
    int mask4x4,
    int mask4x4Int,
    LoopFilterParams lf,
    Uint8List lfl,
    int lflOff) {
  final mblim = lf.mblim, lim = lf.lim, hev = lf.hevThr;
  int count;
  for (var mask = mask16x16 | mask8x8 | mask4x4 | mask4x4Int;
      mask != 0;
      mask >>= count) {
    count = 1;
    if ((mask & 1) != 0) {
      final l = lfl[lflOff];
      if ((mask16x16 & 1) != 0) {
        if ((mask16x16 & 3) == 3) {
          vpxLpfHorizontal16Dual(s, off, pitch, mblim[l], lim[l], hev[l]);
          count = 2;
        } else {
          vpxLpfHorizontal16(s, off, pitch, mblim[l], lim[l], hev[l]);
        }
      } else if ((mask8x8 & 1) != 0) {
        if ((mask8x8 & 3) == 3) {
          final n = lfl[lflOff + 1];
          vpxLpfHorizontal8Dual(s, off, pitch, mblim[l], lim[l], hev[l],
              mblim[n], lim[n], hev[n]);
          if ((mask4x4Int & 3) == 3) {
            vpxLpfHorizontal4Dual(s, off + 4 * pitch, pitch, mblim[l], lim[l],
                hev[l], mblim[n], lim[n], hev[n]);
          } else if ((mask4x4Int & 1) != 0) {
            vpxLpfHorizontal4(
                s, off + 4 * pitch, pitch, mblim[l], lim[l], hev[l]);
          } else if ((mask4x4Int & 2) != 0) {
            vpxLpfHorizontal4(
                s, off + 8 + 4 * pitch, pitch, mblim[n], lim[n], hev[n]);
          }
          count = 2;
        } else {
          vpxLpfHorizontal8(s, off, pitch, mblim[l], lim[l], hev[l]);
          if ((mask4x4Int & 1) != 0) {
            vpxLpfHorizontal4(
                s, off + 4 * pitch, pitch, mblim[l], lim[l], hev[l]);
          }
        }
      } else if ((mask4x4 & 1) != 0) {
        if ((mask4x4 & 3) == 3) {
          final n = lfl[lflOff + 1];
          vpxLpfHorizontal4Dual(s, off, pitch, mblim[l], lim[l], hev[l],
              mblim[n], lim[n], hev[n]);
          if ((mask4x4Int & 3) == 3) {
            vpxLpfHorizontal4Dual(s, off + 4 * pitch, pitch, mblim[l], lim[l],
                hev[l], mblim[n], lim[n], hev[n]);
          } else if ((mask4x4Int & 1) != 0) {
            vpxLpfHorizontal4(
                s, off + 4 * pitch, pitch, mblim[l], lim[l], hev[l]);
          } else if ((mask4x4Int & 2) != 0) {
            vpxLpfHorizontal4(
                s, off + 8 + 4 * pitch, pitch, mblim[n], lim[n], hev[n]);
          }
          count = 2;
        } else {
          vpxLpfHorizontal4(s, off, pitch, mblim[l], lim[l], hev[l]);
          if ((mask4x4Int & 1) != 0) {
            vpxLpfHorizontal4(
                s, off + 4 * pitch, pitch, mblim[l], lim[l], hev[l]);
          }
        }
      } else {
        vpxLpfHorizontal4(s, off + 4 * pitch, pitch, mblim[l], lim[l], hev[l]);
      }
    }
    off += 8 * count;
    lflOff += count;
    mask16x16 >>= count;
    mask8x8 >>= count;
    mask4x4 >>= count;
    mask4x4Int >>= count;
  }
}

/// filter_selectively_vert.
void _filterSelectivelyVert(
    Uint8List s,
    int off,
    int pitch,
    int mask16x16,
    int mask8x8,
    int mask4x4,
    int mask4x4Int,
    LoopFilterParams lf,
    Uint8List lfl,
    int lflOff) {
  final mblim = lf.mblim, lim = lf.lim, hev = lf.hevThr;
  for (var mask = mask16x16 | mask8x8 | mask4x4 | mask4x4Int;
      mask != 0;
      mask >>= 1) {
    final l = lfl[lflOff];
    if ((mask & 1) != 0) {
      if ((mask16x16 & 1) != 0) {
        vpxLpfVertical16(s, off, pitch, mblim[l], lim[l], hev[l]);
      } else if ((mask8x8 & 1) != 0) {
        vpxLpfVertical8(s, off, pitch, mblim[l], lim[l], hev[l]);
      } else if ((mask4x4 & 1) != 0) {
        vpxLpfVertical4(s, off, pitch, mblim[l], lim[l], hev[l]);
      }
    }
    if ((mask4x4Int & 1) != 0) {
      vpxLpfVertical4(s, off + 4, pitch, mblim[l], lim[l], hev[l]);
    }
    off += 8;
    lflOff += 1;
    mask16x16 >>= 1;
    mask8x8 >>= 1;
    mask4x4 >>= 1;
    mask4x4Int >>= 1;
  }
}

/// vp9_filter_block_plane_ss00.
void _filterBlockPlaneSs00(Vp9Common cm, Uint8List buf, int dst0, int stride,
    int miRow, LoopFilterMask lfm) {
  final lf = cm.lf;
  var dst = dst0;
  var m16 = lfm.leftY[_tx16x16];
  var m8 = lfm.leftY[_tx8x8];
  var m4 = lfm.leftY[_tx4x4];
  var m4i = lfm.int4x4Y;
  for (var r = 0; r < miBlockSize && miRow + r < cm.miRows; r += 2) {
    _filterSelectivelyVertRow2(
        0,
        buf,
        dst,
        stride,
        m16 & 0xffffffff,
        m8 & 0xffffffff,
        m4 & 0xffffffff,
        m4i & 0xffffffff,
        lf,
        lfm.lflY,
        r << 3);
    dst += 16 * stride;
    m16 >>>= 16;
    m8 >>>= 16;
    m4 >>>= 16;
    m4i >>>= 16;
  }
  dst = dst0;
  m16 = lfm.aboveY[_tx16x16];
  m8 = lfm.aboveY[_tx8x8];
  m4 = lfm.aboveY[_tx4x4];
  m4i = lfm.int4x4Y;
  for (var r = 0; r < miBlockSize && miRow + r < cm.miRows; r++) {
    int m16r, m8r, m4r;
    if (miRow + r == 0) {
      m16r = m8r = m4r = 0;
    } else {
      m16r = m16 & 0xff;
      m8r = m8 & 0xff;
      m4r = m4 & 0xff;
    }
    _filterSelectivelyHoriz(
        buf, dst, stride, m16r, m8r, m4r, m4i & 0xff, lf, lfm.lflY, r << 3);
    dst += 8 * stride;
    m16 >>>= 8;
    m8 >>>= 8;
    m4 >>>= 8;
    m4i >>>= 8;
  }
}

final Uint8List _lflUv = Uint8List(16);

/// vp9_filter_block_plane_ss11.
void _filterBlockPlaneSs11(Vp9Common cm, Uint8List buf, int dst0, int stride,
    int miRow, LoopFilterMask lfm) {
  final lf = cm.lf;
  final lflUv = _lflUv..fillRange(0, 16, 0);
  var dst = dst0;
  var m16 = lfm.leftUv[_tx16x16];
  var m8 = lfm.leftUv[_tx8x8];
  var m4 = lfm.leftUv[_tx4x4];
  var m4i = lfm.int4x4Uv;
  for (var r = 0; r < miBlockSize && miRow + r < cm.miRows; r += 4) {
    for (var c = 0; c < (miBlockSize >> 1); c++) {
      lflUv[(r << 1) + c] = lfm.lflY[(r << 3) + (c << 1)];
      lflUv[((r + 2) << 1) + c] = lfm.lflY[((r + 2) << 3) + (c << 1)];
    }
    _filterSelectivelyVertRow2(
        1, buf, dst, stride, m16, m8, m4, m4i, lf, lflUv, r << 1);
    dst += 16 * stride;
    m16 >>= 8;
    m8 >>= 8;
    m4 >>= 8;
    m4i >>= 8;
  }
  dst = dst0;
  m16 = lfm.aboveUv[_tx16x16];
  m8 = lfm.aboveUv[_tx8x8];
  m4 = lfm.aboveUv[_tx4x4];
  m4i = lfm.int4x4Uv;
  for (var r = 0; r < miBlockSize && miRow + r < cm.miRows; r += 2) {
    final skipBorder4x4R = miRow + r == cm.miRows - 1;
    final m4iR = skipBorder4x4R ? 0 : (m4i & 0xf);
    int m16r, m8r, m4r;
    if (miRow + r == 0) {
      m16r = m8r = m4r = 0;
    } else {
      m16r = m16 & 0xf;
      m8r = m8 & 0xf;
      m4r = m4 & 0xf;
    }
    _filterSelectivelyHoriz(
        buf, dst, stride, m16r, m8r, m4r, m4iR, lf, lflUv, r << 1);
    dst += 8 * stride;
    m16 >>= 4;
    m8 >>= 4;
    m4 >>= 4;
    m4i >>= 4;
  }
}

final Uint32List _m16 = Uint32List(8), _m8 = Uint32List(8);
final Uint32List _m4 = Uint32List(8), _m4i = Uint32List(8);
final Uint8List _lfl = Uint8List(64);

/// vp9_filter_block_plane_non420.
void _filterBlockPlaneNon420(Vp9Common cm, int plane, Uint8List buf, int dst0,
    int stride, int miRow, int miCol) {
  final ssX = cm.subsamplingX, ssY = cm.subsamplingY;
  final rowStep = 1 << ssY, colStep = 1 << ssX;
  final lf = cm.lf;
  final mask16x16 = _m16..fillRange(0, 8, 0);
  final mask8x8 = _m8..fillRange(0, 8, 0);
  final mask4x4 = _m4..fillRange(0, 8, 0);
  final mask4x4Int = _m4i..fillRange(0, 8, 0);
  final lfl = _lfl..fillRange(0, 64, 0);
  final grid = cm.miGrid;
  var dst = dst0;

  for (var r = 0; r < miBlockSize && miRow + r < cm.miRows; r += rowStep) {
    var m16c = 0, m8c = 0, m4c = 0;
    for (var c = 0; c < miBlockSize && miCol + c < cm.miCols; c += colStep) {
      final mi = grid[(miRow + r) * cm.miCols + miCol + c]!;
      final sbType = mi.sbType;
      final skipThis = mi.skip != 0 && mi.isInter;
      final blockEdgeLeft = num4x4BlocksWideLookup[sbType] > 1
          ? (c & (num8x8BlocksWideLookup[sbType] - 1)) == 0
          : true;
      final skipThisC = skipThis && !blockEdgeLeft;
      final blockEdgeAbove = num4x4BlocksHighLookup[sbType] > 1
          ? (r & (num8x8BlocksHighLookup[sbType] - 1)) == 0
          : true;
      final skipThisR = skipThis && !blockEdgeAbove;
      final txSize =
          uvTxsizeLookup[sbType * 16 + mi.txSize * 4 + ssX * 2 + ssY];
      final skipBorder4x4C = ssX != 0 && miCol + c == cm.miCols - 1;
      final skipBorder4x4R = ssY != 0 && miRow + r == cm.miRows - 1;
      final bit = 1 << (c >> ssX);

      final level = lf.filterLevelOf(mi);
      lfl[(r << 3) + (c >> ssX)] = level;
      if (level == 0) continue;

      if (txSize == _tx32x32) {
        if (!skipThisC && ((c >> ssX) & 3) == 0) {
          if (!skipBorder4x4C) {
            m16c |= bit;
          } else {
            m8c |= bit;
          }
        }
        if (!skipThisR && ((r >> ssY) & 3) == 0) {
          if (!skipBorder4x4R) {
            mask16x16[r] |= bit;
          } else {
            mask8x8[r] |= bit;
          }
        }
      } else if (txSize == _tx16x16) {
        if (!skipThisC && ((c >> ssX) & 1) == 0) {
          if (!skipBorder4x4C) {
            m16c |= bit;
          } else {
            m8c |= bit;
          }
        }
        if (!skipThisR && ((r >> ssY) & 1) == 0) {
          if (!skipBorder4x4R) {
            mask16x16[r] |= bit;
          } else {
            mask8x8[r] |= bit;
          }
        }
      } else {
        if (!skipThisC) {
          if (txSize == _tx8x8 || ((c >> ssX) & 3) == 0) {
            m8c |= bit;
          } else {
            m4c |= bit;
          }
        }
        if (!skipThisR) {
          if (txSize == _tx8x8 || ((r >> ssY) & 3) == 0) {
            mask8x8[r] |= bit;
          } else {
            mask4x4[r] |= bit;
          }
        }
        if (!skipThis && txSize < _tx8x8 && !skipBorder4x4C) {
          mask4x4Int[r] |= bit;
        }
      }
    }
    final borderMask = miCol == 0 ? ~1 : ~0;
    _filterSelectivelyVert(buf, dst, stride, m16c & borderMask,
        m8c & borderMask, m4c & borderMask, mask4x4Int[r], lf, lfl, r << 3);
    dst += 8 * stride;
  }

  dst = dst0;
  for (var r = 0; r < miBlockSize && miRow + r < cm.miRows; r += rowStep) {
    final skipBorder4x4R = ssY != 0 && miRow + r == cm.miRows - 1;
    final m4iR = skipBorder4x4R ? 0 : mask4x4Int[r];
    int m16r, m8r, m4r;
    if (miRow + r == 0) {
      m16r = m8r = m4r = 0;
    } else {
      m16r = mask16x16[r];
      m8r = mask8x8[r];
      m4r = mask4x4[r];
    }
    _filterSelectivelyHoriz(
        buf, dst, stride, m16r, m8r, m4r, m4iR, lf, lfl, r << 3);
    dst += 8 * stride;
  }
}

/// loop_filter_rows over the whole frame.
void loopFilterFrame(Vp9Common cm, FrameBuffer frame) {
  final ssX = cm.subsamplingX, ssY = cm.subsamplingY;
  final path = (ssX == 1 && ssY == 1)
      ? 0 // LF_PATH_420
      : (ssX == 0 && ssY == 0)
          ? 1 // LF_PATH_444
          : 2; // LF_PATH_SLOW
  for (var miRow = 0; miRow < cm.miRows; miRow += miBlockSize) {
    for (var miCol = 0; miCol < cm.miCols; miCol += miBlockSize) {
      final lfm = cm.lfm[(miRow >> 3) * cm.lfmStride + (miCol >> 3)];
      _adjustMask(cm, miRow, miCol, lfm);
      for (var plane = 0; plane < 3; ++plane) {
        final px = plane == 0 ? 0 : ssX, py = plane == 0 ? 0 : ssY;
        final stride = frame.stride(plane);
        final dst = frame.planeOffset[plane] +
            ((miSize * miRow) >> py) * stride +
            ((miSize * miCol) >> px);
        final buf = frame.planes[plane];
        if (plane == 0 || path == 1) {
          _filterBlockPlaneSs00(cm, buf, dst, stride, miRow, lfm);
        } else if (path == 0) {
          _filterBlockPlaneSs11(cm, buf, dst, stride, miRow, lfm);
        } else {
          _filterBlockPlaneNon420(cm, plane, buf, dst, stride, miRow, miCol);
        }
      }
    }
  }
}
