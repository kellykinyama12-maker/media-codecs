// Generic VP8 tree-encoding helper: inverse of `treeDecode` in `tree.dart`.
// Walks the tree to find the leaf with value `target`, then emits each
// branch bit at `probs[node >> 1]`.

import 'bool_encoder.dart';

void treeEncode(BoolEncoder bc, List<int> tree, List<int> probs, int target) {
  final path = <_PathStep>[];
  if (!_findPath(tree, 0, target, path)) {
    throw ArgumentError(
        'treeEncode: value $target not found in tree of length ${tree.length}');
  }
  for (final s in path) {
    bc.writeBool(s.bit, probs[s.node >> 1]);
  }
}

class _PathStep {
  _PathStep(this.node, this.bit);
  final int node;
  final int bit;
}

bool _findPath(List<int> tree, int node, int target, List<_PathStep> path) {
  for (var bit = 0; bit < 2; bit++) {
    final t = tree[node + bit];
    path.add(_PathStep(node, bit));
    if (t <= 0) {
      if (-t == target) return true;
    } else {
      if (_findPath(tree, t, target, path)) return true;
    }
    path.removeLast();
  }
  return false;
}
