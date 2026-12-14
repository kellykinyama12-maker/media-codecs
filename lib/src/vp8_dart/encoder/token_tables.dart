// Constants needed by the VP8 token tokenizer and packer.
//
// Sources (libvpx):
//   * vp8/common/entropy.{c,h}            (kCoefBands, kCoefTree, kCoefEncodings,
//                                          kExtraBits, kPcat*, kCat*, token defs)
//   * vp8/common/blockd.c                 (kBlock2Above, kBlock2Left)
//
// Token tree nodes 0..10 (DCT_EOB_TOKEN = 11):
//   ZERO_TOKEN=0, ONE_TOKEN=1, TWO_TOKEN=2, THREE_TOKEN=3, FOUR_TOKEN=4,
//   DCT_VAL_CATEGORY1=5..6 (values 5..6, 7..10),
//   DCT_VAL_CATEGORY3..6   (7..10),
//   DCT_EOB_TOKEN=11.

/// Maximum absolute value any quantized DCT coefficient can take in VP8.
const int kDctMaxValue = 2048;

/// VP8 token names.
const int kZeroToken = 0;
const int kOneToken = 1;
const int kTwoToken = 2;
const int kThreeToken = 3;
const int kFourToken = 4;
const int kDctValCategory1 = 5;
const int kDctValCategory2 = 6;
const int kDctValCategory3 = 7;
const int kDctValCategory4 = 8;
const int kDctValCategory5 = 9;
const int kDctValCategory6 = 10;
const int kDctEobToken = 11;

const int kMaxEntropyTokens = 12;

/// Coefficient-band lookup for zigzag position 0..15.
const List<int> kCoefBands = <int>[
  0,
  1,
  2,
  3,
  6,
  4,
  5,
  6,
  6,
  6,
  6,
  6,
  6,
  6,
  6,
  7,
];

/// Previous-token equivalence class used as the *next* coefficient's
/// context selector.
const List<int> kPrevTokenClass = <int>[
  0,
  1,
  2,
  2,
  2,
  2,
  2,
  2,
  2,
  2,
  2,
  0,
];

/// The 22-entry token tree from RFC 6386 / libvpx `vp8_coef_tree`. Negative
/// entries are token leaves (negated index into the 12-token alphabet);
/// positive entries are children offsets.
const List<int> kCoefTree = <int>[
  -kDctEobToken, 2, // 0  EOB
  -kZeroToken, 4, // 1  ZERO
  -kOneToken, 6, // 2  ONE
  8, 12, // 3  LOW_VAL
  -kTwoToken, 10, // 4  TWO
  -kThreeToken, -kFourToken, // 5  THREE
  14, 16, // 6  HIGH_LOW
  -kDctValCategory1, -kDctValCategory2, // 7  CAT_ONE
  18, 20, // 8  CAT_THREEFOUR
  -kDctValCategory3, -kDctValCategory4, // 9  CAT_THREE
  -kDctValCategory5, -kDctValCategory6, // 10 CAT_FIVE
];

/// Tree-encoded value & length per token. `value` is the path bits in MSB-first
/// order; `length` is the number of bits.
class TokenEncoding {
  const TokenEncoding(this.value, this.length);
  final int value;
  final int length;
}

const List<TokenEncoding> kCoefEncodings = <TokenEncoding>[
  TokenEncoding(2, 2), // ZERO
  TokenEncoding(6, 3), // ONE
  TokenEncoding(28, 5), // TWO
  TokenEncoding(58, 6), // THREE
  TokenEncoding(59, 6), // FOUR
  TokenEncoding(60, 6), // CAT1
  TokenEncoding(61, 6), // CAT2
  TokenEncoding(124, 7), // CAT3
  TokenEncoding(125, 7), // CAT4
  TokenEncoding(126, 7), // CAT5
  TokenEncoding(127, 7), // CAT6
  TokenEncoding(0, 1), // EOB
];

// Extra-bit probabilities (decoder also has these, but inlined; we expose them
// here so encoder doesn't need to import the decoder).
const List<int> kPcat1 = <int>[159];
const List<int> kPcat2 = <int>[165, 145];
const List<int> kPcat3 = <int>[173, 148, 140];
const List<int> kPcat4 = <int>[176, 155, 140, 135];
const List<int> kPcat5 = <int>[180, 157, 141, 134, 130];
const List<int> kPcat6 = <int>[
  254,
  254,
  243,
  230,
  196,
  177,
  153,
  140,
  133,
  130,
  129,
];

/// Per-token extra-bits descriptor. `tree` is empty/`null` for tokens 0..4
/// (which have no magnitude extra bits); for cat1..6 it is the bit-tree
/// used to write `len` magnitude bits MSB-first. `baseVal` is the smallest
/// absolute value coded by this token.
class ExtraBitSpec {
  const ExtraBitSpec({this.tree, this.prob, this.len = 0, this.baseVal = 0});
  final List<int>? tree;
  final List<int>? prob;
  final int len;
  final int baseVal;
}

// Bit-trees for cat1..6 (length 2*N, terminator-style; only used to advance
// the tree-index — we walk the same skeleton as `vp8_coef_tree` does for the
// main tree but with `tree[i+bb]` shaped like libvpx's `init_bit_tree`).
const List<int> _cat1Tree = <int>[0, 0];
const List<int> _cat2Tree = <int>[2, 2, 0, 0];
const List<int> _cat3Tree = <int>[2, 2, 4, 4, 0, 0];
const List<int> _cat4Tree = <int>[2, 2, 4, 4, 6, 6, 0, 0];
const List<int> _cat5Tree = <int>[2, 2, 4, 4, 6, 6, 8, 8, 0, 0];
const List<int> _cat6Tree = <int>[
  2,
  2,
  4,
  4,
  6,
  6,
  8,
  8,
  10,
  10,
  12,
  12,
  14,
  14,
  16,
  16,
  18,
  18,
  20,
  20,
  0,
  0,
];

const List<ExtraBitSpec> kExtraBits = <ExtraBitSpec>[
  ExtraBitSpec(baseVal: 0), // ZERO
  ExtraBitSpec(baseVal: 1), // ONE
  ExtraBitSpec(baseVal: 2), // TWO
  ExtraBitSpec(baseVal: 3), // THREE
  ExtraBitSpec(baseVal: 4), // FOUR
  ExtraBitSpec(tree: _cat1Tree, prob: kPcat1, len: 1, baseVal: 5),
  ExtraBitSpec(tree: _cat2Tree, prob: kPcat2, len: 2, baseVal: 7),
  ExtraBitSpec(tree: _cat3Tree, prob: kPcat3, len: 3, baseVal: 11),
  ExtraBitSpec(tree: _cat4Tree, prob: kPcat4, len: 4, baseVal: 19),
  ExtraBitSpec(tree: _cat5Tree, prob: kPcat5, len: 5, baseVal: 35),
  ExtraBitSpec(tree: _cat6Tree, prob: kPcat6, len: 11, baseVal: 67),
  ExtraBitSpec(baseVal: 0), // EOB
];

/// Per-block above-context entry index (length 25: 16 Y + 4 U + 4 V + 1 Y2).
const List<int> kBlock2Above = <int>[
  0, 1, 2, 3, 0, 1, 2, 3, 0, 1, 2, 3, 0, 1, 2, 3, // Y
  4, 5, 4, 5, // U
  6, 7, 6, 7, // V
  8, // Y2
];

/// Per-block left-context entry index.
const List<int> kBlock2Left = <int>[
  0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2, 3, 3, 3, 3, // Y
  4, 4, 5, 5, // U
  6, 6, 7, 7, // V
  8, // Y2
];
