// VP8 boolean (arithmetic) encoder.
//
// Direct port of `vp8/encoder/boolhuff.{c,h}`. The output of this coder is
// bit-exact with libvpx's `vp8_encode_bool` / `vp8_encode_value` sequence:
// fed the same (bit, prob) pairs the resulting byte stream is identical,
// and is consumed correctly by `Vp8Reader` (the decoder side of the same
// algorithm).
//
// Usage:
//   final bc = BoolEncoder();
//   bc.writeBool(bit, prob);
//   bc.writeLiteral(value, nbits);   // MSB first, prob=128
//   final bytes = bc.finish();       // call exactly once

import 'dart:typed_data';

/// Lookup for `range` normalization shift after each bit. `kNorm[r]` is the
/// number of leading zeros of `r` in the bottom 8 bits, i.e. how many lefts
/// are required to bring `r` back into [128,255].
const List<int> kNorm = <int>[
  0,
  7,
  6,
  6,
  5,
  5,
  5,
  5,
  4,
  4,
  4,
  4,
  4,
  4,
  4,
  4,
  3,
  3,
  3,
  3,
  3,
  3,
  3,
  3,
  3,
  3,
  3,
  3,
  3,
  3,
  3,
  3,
  2,
  2,
  2,
  2,
  2,
  2,
  2,
  2,
  2,
  2,
  2,
  2,
  2,
  2,
  2,
  2,
  2,
  2,
  2,
  2,
  2,
  2,
  2,
  2,
  2,
  2,
  2,
  2,
  2,
  2,
  2,
  2,
  1,
  1,
  1,
  1,
  1,
  1,
  1,
  1,
  1,
  1,
  1,
  1,
  1,
  1,
  1,
  1,
  1,
  1,
  1,
  1,
  1,
  1,
  1,
  1,
  1,
  1,
  1,
  1,
  1,
  1,
  1,
  1,
  1,
  1,
  1,
  1,
  1,
  1,
  1,
  1,
  1,
  1,
  1,
  1,
  1,
  1,
  1,
  1,
  1,
  1,
  1,
  1,
  1,
  1,
  1,
  1,
  1,
  1,
  1,
  1,
  1,
  1,
  1,
  1,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
];

/// Per-bit cost in 1/256ths of a bit, indexed by the *false-branch*
/// probability. Mirrors libvpx's `vp8_prob_cost[]` (cost of writing a 0 with
/// prob p; cost of writing a 1 is `vp8_prob_cost[255 - p]`).
const List<int> kProbCost = <int>[
  2047,
  2047,
  1791,
  1641,
  1535,
  1452,
  1385,
  1328,
  1279,
  1235,
  1196,
  1161,
  1129,
  1099,
  1072,
  1046,
  1023,
  1000,
  979,
  959,
  940,
  922,
  905,
  889,
  873,
  858,
  843,
  829,
  816,
  803,
  790,
  778,
  767,
  755,
  744,
  733,
  723,
  713,
  703,
  693,
  684,
  675,
  666,
  657,
  649,
  641,
  633,
  625,
  617,
  609,
  602,
  594,
  587,
  580,
  573,
  567,
  560,
  553,
  547,
  541,
  534,
  528,
  522,
  516,
  511,
  505,
  499,
  494,
  488,
  483,
  477,
  472,
  467,
  462,
  457,
  452,
  447,
  442,
  437,
  433,
  428,
  424,
  419,
  415,
  410,
  406,
  401,
  397,
  393,
  389,
  385,
  381,
  377,
  373,
  369,
  365,
  361,
  357,
  353,
  349,
  346,
  342,
  338,
  335,
  331,
  328,
  324,
  321,
  317,
  314,
  311,
  307,
  304,
  301,
  297,
  294,
  291,
  288,
  285,
  281,
  278,
  275,
  272,
  269,
  266,
  263,
  260,
  257,
  255,
  252,
  249,
  246,
  243,
  240,
  238,
  235,
  232,
  229,
  227,
  224,
  221,
  219,
  216,
  214,
  211,
  208,
  206,
  203,
  201,
  198,
  196,
  194,
  191,
  189,
  186,
  184,
  181,
  179,
  177,
  174,
  172,
  170,
  168,
  165,
  163,
  161,
  159,
  156,
  154,
  152,
  150,
  148,
  145,
  143,
  141,
  139,
  137,
  135,
  133,
  131,
  129,
  127,
  125,
  123,
  121,
  119,
  117,
  115,
  113,
  111,
  109,
  107,
  105,
  103,
  101,
  99,
  97,
  95,
  93,
  92,
  90,
  88,
  86,
  84,
  82,
  81,
  79,
  77,
  75,
  73,
  72,
  70,
  68,
  66,
  65,
  63,
  61,
  60,
  58,
  56,
  55,
  53,
  51,
  50,
  48,
  46,
  45,
  43,
  41,
  40,
  38,
  37,
  35,
  33,
  32,
  30,
  29,
  27,
  25,
  24,
  22,
  21,
  19,
  18,
  16,
  15,
  13,
  12,
  10,
  9,
  7,
  6,
  4,
  3,
  1,
  1,
];

/// Cost in 1/256ths of a bit of writing `bit` with probability `prob`
/// of seeing a 0.
int boolCost(int bit, int prob) =>
    bit == 0 ? kProbCost[prob] : kProbCost[255 - prob];

/// Cost in 1/256ths of a bit of writing `nbits` of [value] as literal bits.
int literalCost(int nbits) => nbits * kProbCost[128];

class BoolEncoder {
  // Use a growing Uint8List rather than a fixed source buffer (the libvpx C
  // path requires the caller to pre-size the buffer; in Dart we just grow).
  Uint8List _buf;
  int _pos = 0;

  int _lowvalue = 0;
  int _range = 255;
  int _count = -24;

  BoolEncoder([int initialCapacity = 4096])
      : _buf = Uint8List(initialCapacity < 16 ? 16 : initialCapacity);

  /// Number of bytes written so far (excluding the trailing flush bits).
  int get bytesWritten => _pos;

  void _grow(int need) {
    var cap = _buf.length;
    while (cap < need) {
      cap *= 2;
    }
    final nb = Uint8List(cap);
    nb.setRange(0, _pos, _buf);
    _buf = nb;
  }

  void _emit(int byte) {
    if (_pos + 1 > _buf.length) _grow(_pos + 1);
    _buf[_pos++] = byte & 0xff;
  }

  /// Encode a single boolean [bit] (0 or 1) using [probability] (0..255) of 0.
  void writeBool(int bit, int probability) {
    final split = 1 + (((_range - 1) * probability) >> 8);
    var range = split;
    var lowvalue = _lowvalue;

    if (bit != 0) {
      lowvalue += split;
      range = _range - split;
    }

    var shift = kNorm[range];
    range <<= shift;
    var count = _count + shift;

    if (count >= 0) {
      final offset = shift - count;

      // Carry propagation: if MSB of (lowvalue << (offset-1)) is set, ripple
      // 0xff bytes back to byte before the last and increment.
      if (((lowvalue << (offset - 1)) & 0x80000000) != 0) {
        var x = _pos - 1;
        while (x >= 0 && _buf[x] == 0xff) {
          _buf[x] = 0;
          x--;
        }
        // x can become -1 only if the caller is writing into a coder that
        // started with no carry-absorbing byte; libvpx prepends a sentinel
        // implicitly via `pos>=1`. We mirror that — the first non-0xff byte
        // exists because the first emitted byte cannot itself be 0xff after
        // a carry (one of the first 8 written bits is 0).
        _buf[x] = (_buf[x] + 1) & 0xff;
      }

      _emit((lowvalue >> (24 - offset)) & 0xff);

      // Mask `lowvalue` to 24 bits after we shift up by `offset`.
      lowvalue = ((lowvalue << offset) & 0xffffff);
      shift = count;
      count -= 8;
    }

    lowvalue = (lowvalue << shift) & 0xffffffff;

    _count = count;
    _lowvalue = lowvalue;
    _range = range;
  }

  /// Encode the low [nbits] of [value], MSB first, each with probability 128.
  void writeLiteral(int value, int nbits) {
    for (var bit = nbits - 1; bit >= 0; bit--) {
      writeBool((value >> bit) & 1, 128);
    }
  }

  /// Flush remaining state and return the encoded byte stream. Must only be
  /// called once.
  Uint8List finish() {
    // libvpx flushes by writing 32 zero bits at prob 128.
    for (var i = 0; i < 32; i++) {
      writeBool(0, 128);
    }
    return Uint8List.sublistView(_buf, 0, _pos);
  }
}
