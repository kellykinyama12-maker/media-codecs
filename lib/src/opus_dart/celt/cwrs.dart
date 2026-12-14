// Pure-Dart port of libopus celt/cwrs.c (v1.5.2, !SMALL_FOOTPRINT): PVQ
// pulse-vector codewords.
//
// Copyright (c) 2007-2008 CSIRO, 2007-2009 Xiph.Org Foundation,
// 2007-2009 Timothy B. Terriberry. Written by Timothy B. Terriberry and
// Jean-Marc Valin. BSD 3-clause licence: LICENSES/opus.txt.

import 'dart:typed_data';

import 'entcode.dart';
import 'tables_cwrs.dart';

/// Start offsets of each row in [pvqUData] (C `CELT_PVQ_U_ROW`).
const List<int> _row = [
  0, 176, 351, 525, 698, 870, 1041, 1131, 1178, 1207, 1226, 1240, 1248, //
  1254, 1257,
];

/// C `CELT_PVQ_U(n, k)`.
@pragma('vm:prefer-inline')
int _u(int n, int k) => n < k ? pvqUData[_row[n] + k] : pvqUData[_row[k] + n];

/// C `CELT_PVQ_V(n, k)`: number of PVQ codewords of [n] dims, [k] pulses.
@pragma('vm:prefer-inline')
int pvqV(int n, int k) => _u(n, k) + _u(n, k + 1);

int _icwrs(int n, Int32List y, int yOff) {
  assert(n >= 2);
  var j = n - 1;
  var i = y[yOff + j] < 0 ? 1 : 0;
  var k = y[yOff + j].abs();
  do {
    j--;
    i += _u(n - j, k);
    k += y[yOff + j].abs();
    if (y[yOff + j] < 0) i += _u(n - j, k + 1);
  } while (j > 0);
  return i & 0xFFFFFFFF;
}

/// C `encode_pulses`.
void encodePulses(Int32List y, int yOff, int n, int k, EcEnc enc) {
  assert(k > 0);
  enc.uint(_icwrs(n, y, yOff), pvqV(n, k));
}

int _cwrsi(int n, int k, int i, Int32List y, int yOff) {
  assert(k > 0);
  assert(n > 1);
  var yy = 0;
  int p, s, k0, val;
  while (n > 2) {
    if (k >= n) {
      final row = _row[n];
      p = pvqUData[row + k + 1];
      s = i >= p ? -1 : 0;
      i -= p & s;
      k0 = k;
      final q = pvqUData[row + n];
      if (q > i) {
        k = n;
        do {
          p = pvqUData[_row[--k] + n];
        } while (p > i);
      } else {
        for (p = pvqUData[row + k]; p > i; p = pvqUData[row + k]) {
          k--;
        }
      }
      i -= p;
      val = (k0 - k + s) ^ s;
      y[yOff++] = val;
      yy += val * val;
    } else {
      p = pvqUData[_row[k] + n];
      final q = pvqUData[_row[k + 1] + n];
      if (p <= i && i < q) {
        i -= p;
        y[yOff++] = 0;
      } else {
        s = i >= q ? -1 : 0;
        i -= q & s;
        k0 = k;
        do {
          p = pvqUData[_row[--k] + n];
        } while (p > i);
        i -= p;
        val = (k0 - k + s) ^ s;
        y[yOff++] = val;
        yy += val * val;
      }
    }
    n--;
  }
  p = 2 * k + 1;
  s = i >= p ? -1 : 0;
  i -= p & s;
  k0 = k;
  k = (i + 1) >> 1;
  if (k != 0) i -= 2 * k - 1;
  val = (k0 - k + s) ^ s;
  y[yOff++] = val;
  yy += val * val;
  s = -i;
  val = (k + s) ^ s;
  y[yOff] = val;
  yy += val * val;
  return yy;
}

/// C `decode_pulses`: decodes [n] values with [k] pulses into [y] from
/// [yOff]; returns the squared norm.
int decodePulses(Int32List y, int yOff, int n, int k, EcDec dec) =>
    _cwrsi(n, k, dec.uint(pvqV(n, k)), y, yOff);
