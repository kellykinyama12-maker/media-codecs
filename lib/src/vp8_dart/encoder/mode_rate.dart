// Phase 64 foundation: theoretical bit-rate cost of tree-coded tokens.
// Mirrors libvpx's `vp8_cost_tree` / `vp8_cost_token` semantics
// (vp8/encoder/treewriter.c). Cost units are 1/256 of a bit, matching
// [boolBitCost] from mv_cost.dart and libvpx's `vp8_prob_cost[]` scale.
//
// A tree is encoded the same way as in [treeDecode] (lib/src/tree.dart):
// each internal node at index `i` occupies two consecutive entries
// `[left, right]`, where the bit read at the node selects between them
// using probability `probs[i >> 1]`. A nonpositive entry `-leaf` is a
// terminal whose decoded value is `leaf`.
//
// This module is foundational only — no wiring. Phase 65+ will use it
// to score `{ZEROMV, NEAREST, NEAR, NEW, SPLIT}`, Y-mode, UV-mode, and
// per-block B-mode signalling inside RD mode decisions.

import 'mv_cost.dart' show boolBitCost;

/// Theoretical bit-rate cost of writing [value] through [tree] under
/// [probs]. Cost is returned in 1/256 bit units (see [costScale] in
/// mv_cost.dart). Mirrors libvpx's `vp8_cost_token`.
///
/// Throws [ArgumentError] if [value] is not reachable from any leaf
/// of [tree].
int treeBitCost(List<int> tree, List<int> probs, int value) {
  final cost = _walk(tree, probs, value, 0);
  if (cost < 0) {
    throw ArgumentError(
        'treeBitCost: leaf $value not found in tree of length ${tree.length}');
  }
  return cost;
}

/// Returns the accumulated cost (>= 0) of reaching leaf `-value` from
/// node index `i`, or -1 if the leaf is not in this subtree. Cost is
/// in 1/256 bit units.
int _walk(List<int> tree, List<int> probs, int value, int i) {
  final p = probs[i >> 1];
  // Left branch (bit 0).
  final left = tree[i];
  if (left <= 0) {
    if (-left == value) return boolBitCost(0, p);
  } else {
    final sub = _walk(tree, probs, value, left);
    if (sub >= 0) return boolBitCost(0, p) + sub;
  }
  // Right branch (bit 1).
  final right = tree[i + 1];
  if (right <= 0) {
    if (-right == value) return boolBitCost(1, p);
  } else {
    final sub = _walk(tree, probs, value, right);
    if (sub >= 0) return boolBitCost(1, p) + sub;
  }
  return -1;
}
