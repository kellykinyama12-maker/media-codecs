// Pure-Dart port of libopus celt/laplace.c (v1.5.2).
//
// Copyright (c) 2007 CSIRO, 2007-2009 Xiph.Org Foundation
// Written by Jean-Marc Valin. BSD 3-clause licence: LICENSES/opus.txt.

import 'entcode.dart';

const int _minP = 1; // LAPLACE_MINP
const int _logMinP = 0; // LAPLACE_LOG_MINP
const int _nMin = 16; // LAPLACE_NMIN

int _getFreq1(int fs0, int decay) {
  final ft = 32768 - _minP * (2 * _nMin) - fs0;
  return (ft * (16384 - decay)) >> 15;
}

/// C `ec_laplace_encode`. Returns the value actually coded (C writes it back
/// through `int *value` when it had to be clamped).
int ecLaplaceEncode(EcEnc enc, int value, int fs, int decay) {
  var fl = 0;
  var val = value;
  if (val != 0) {
    final s = val < 0 ? -1 : 0;
    val = (val + s) ^ s;
    fl = fs;
    fs = _getFreq1(fs, decay);
    var i = 1;
    for (; fs > 0 && i < val; i++) {
      fs *= 2;
      fl += fs + 2 * _minP;
      fs = (fs * decay) >> 15;
    }
    if (fs == 0) {
      var ndiMax = (32768 - fl + _minP - 1) >> _logMinP;
      ndiMax = (ndiMax - s) >> 1;
      final di = val - i < ndiMax - 1 ? val - i : ndiMax - 1;
      fl += (2 * di + 1 + s) * _minP;
      fs = _minP < 32768 - fl ? _minP : 32768 - fl;
      value = (i + di + s) ^ s;
    } else {
      fs += _minP;
      fl += fs & ~s;
    }
    assert(fl + fs <= 32768);
    assert(fs > 0);
  }
  enc.encodeBin(fl, fl + fs, 15);
  return value;
}

/// C `ec_laplace_decode`.
int ecLaplaceDecode(EcDec dec, int fs, int decay) {
  var val = 0;
  final fm = dec.decodeBin(15);
  var fl = 0;
  if (fm >= fs) {
    val++;
    fl = fs;
    fs = _getFreq1(fs, decay) + _minP;
    while (fs > _minP && fm >= fl + 2 * fs) {
      fs *= 2;
      fl += fs;
      fs = ((fs - 2 * _minP) * decay) >> 15;
      fs += _minP;
      val++;
    }
    if (fs <= _minP) {
      final di = (fm - fl) >> (_logMinP + 1);
      val += di;
      fl += 2 * di * _minP;
    }
    if (fm < fl + fs) {
      val = -val;
    } else {
      fl += fs;
    }
  }
  assert(fl < 32768);
  assert(fs > 0);
  assert(fl <= fm);
  dec.update(fl, fl + fs < 32768 ? fl + fs : 32768, 32768);
  return val;
}

List<int> _p0Icdf(int decay) {
  final icdf = List<int>.filled(8, 0);
  icdf[0] = decay > 7 ? decay : 7;
  for (var i = 1; i < 7; i++) {
    final v = (icdf[i - 1] * decay) >> 15;
    icdf[i] = v > 7 - i ? v : 7 - i;
  }
  return icdf;
}

/// C `ec_laplace_encode_p0`.
void ecLaplaceEncodeP0(EcEnc enc, int value, int p0, int decay) {
  final s0 = 32768 - p0;
  final signIcdf = [s0, s0 ~/ 2, 0];
  final s = value == 0 ? 0 : (value > 0 ? 1 : 2);
  enc.icdf(s, signIcdf, 15);
  value = value.abs();
  if (value != 0) {
    final icdf = _p0Icdf(decay);
    value--;
    do {
      enc.icdf(value < 7 ? value : 7, icdf, 15);
      value -= 7;
    } while (value >= 0);
  }
}

/// C `ec_laplace_decode_p0`.
int ecLaplaceDecodeP0(EcDec dec, int p0, int decay) {
  final s0 = 32768 - p0;
  final signIcdf = [s0, s0 ~/ 2, 0];
  var s = dec.icdf(signIcdf, 15);
  if (s == 2) s = -1;
  if (s == 0) return 0;
  final icdf = _p0Icdf(decay);
  var value = 1;
  int v;
  do {
    v = dec.icdf(icdf, 15);
    value += v;
  } while (v == 7);
  return s * value;
}
