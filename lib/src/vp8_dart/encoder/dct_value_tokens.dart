// Per-coefficient-value token & extra-bits lookup tables.
//
// Direct port of the (commented-out) generator in `vp8/encoder/tokenize.c`
// that produces `dct_value_tokens[]` and (optionally) `dct_value_cost[]`.
// Indexed by *signed* coefficient value in [-kDctMaxValue, +kDctMaxValue);
// add `kDctMaxValue` to the value to get the array index.
//
// `extra` encodes: bit 0 = sign (1 for negative, 0 for non-negative),
// bits 1.. = magnitude bits relative to the token's `baseVal` (only set
// for cat1..6).

import 'dart:typed_data';

import 'token_tables.dart';

/// Lookup: `dctTokenForValue[v + kDctMaxValue]` is the token id (0..11) used
/// to code DCT coefficient `v`.
final Uint8List dctTokenForValue = _buildTokens();

/// Companion to [dctTokenForValue]: the `Extra` field libvpx packs into the
/// token-stream record. Indexed identically.
final Int16List dctExtraForValue = _buildExtras();

Uint8List _buildTokens() {
  final out = Uint8List(2 * kDctMaxValue);
  for (var i = -kDctMaxValue; i < kDctMaxValue; i++) {
    final int a = i.abs();
    int token;
    if (a > 4) {
      // Walk extra-bits table from token 5 upward, picking the largest token
      // whose baseVal is <= a.
      var j = 5;
      while (j < 11 && kExtraBits[j].baseVal <= a) {
        j++;
      }
      token = j - 1;
    } else {
      token = a; // ZERO/ONE/TWO/THREE/FOUR
    }
    out[i + kDctMaxValue] = token;
  }
  return out;
}

Int16List _buildExtras() {
  final out = Int16List(2 * kDctMaxValue);
  // Match libvpx's loop exactly: sign=1 initially, flips to 0 at i==0.
  var sign = 1;
  for (var i = -kDctMaxValue; i < kDctMaxValue; i++) {
    if (i == 0) sign = 0;
    final int a = sign != 0 ? -i : i;
    var eb = sign;
    if (a > 4) {
      var j = 5;
      while (j < 11 && kExtraBits[j].baseVal <= a) {
        j++;
      }
      final token = j - 1;
      eb |= (a - kExtraBits[token].baseVal) << 1;
    }
    out[i + kDctMaxValue] = eb;
  }
  return out;
}
