// Command-line front end for vp9_diff.dart:
//   dart run test/vp9/vp9_diff_cli.dart [vector-name-substring ...]
// Prints the first libvpx/Dart difference per matching vector.

import 'vp9_diff.dart';
import 'vp9_ref.dart';

void main(List<String> args) {
  if (vp9Skip != null) {
    print(vp9Skip);
    return;
  }
  var ok = 0, bad = 0;
  for (final name in vp9VectorNames()) {
    if (args.isNotEmpty && !args.any(name.contains)) continue;
    final sw = Stopwatch()..start();
    String? d;
    try {
      d = diffVector(name);
    } catch (e) {
      d = 'exception $e';
    }
    if (d == null) {
      ok++;
      print('OK   $name (${sw.elapsedMilliseconds} ms)');
    } else {
      bad++;
      print('DIFF $name: $d');
    }
  }
  print('$ok ok, $bad differ');
}
