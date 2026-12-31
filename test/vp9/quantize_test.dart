@TestOn('vm')
library;

import 'dart:ffi';
import 'dart:math';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';
import 'package:media_codecs/src/vp9_dart/dsp/quantize.dart';
import 'package:media_codecs/src/vp9_dart/tables.g.dart';
import 'package:test/test.dart';

import '../vp8/vpx_ref.dart' show VpxRef, vpxRefSkip;

typedef _CQ = Int32 Function(Int32, Pointer<Int16>, Int32, Pointer<Int16>,
    Pointer<Int16>, Pointer<Int16>, Pointer<Int16>);
typedef _DQ = int Function(int, Pointer<Int16>, int, Pointer<Int16>,
    Pointer<Int16>, Pointer<Int16>, Pointer<Int16>);

void main() {
  final skip = vpxRefSkip;
  test('quantizers match libvpx', () {
    final q = VpxRef.instance!.lib.lookupFunction<_CQ, _DQ>('ref_vp9_quantize');
    final cCoeff = calloc<Int16>(1024), cQ = calloc<Int16>(1024);
    final cDq = calloc<Int16>(1024), cPrm = calloc<Int16>(14);
    final cScan = calloc<Int16>(1024);
    final coeff = Int16List(1030), qc = Int16List(1030), dq = Int16List(1030);
    final r = Random(5);
    final quants = Vp9Quants();
    final pq = PlaneQuant();
    final scans = [scan0_0, scan1_0, scan2_0, scan3_0, scan0_1, scan1_2];
    try {
      for (var sharp = 0; sharp < 8; sharp += 7) {
        quants.init(0, r.nextInt(3) - 1, r.nextInt(3) - 1, sharp);
        for (var it = 0; it < 4000; it++) {
          final which = r.nextInt(4);
          final is32 = which == 1 || which == 3;
          final scan = is32 ? scan3_0 : scans[r.nextInt(scans.length)];
          final n = scan.length;
          quants.setPlane(pq, r.nextInt(256), r.nextBool());
          final prm = [
            pq.zbin, pq.round, pq.quant, pq.quantShift, pq.roundFp, //
            pq.quantFp, pq.dequant,
          ];
          for (var i = 0; i < 7; i++) {
            cPrm[2 * i] = prm[i][0];
            cPrm[2 * i + 1] = prm[i][1];
          }
          for (var i = 0; i < n; i++) {
            cScan[i] = scan[i];
          }
          final mag = [8, 64, 600, 4000, 32767][r.nextInt(5)];
          final sparse = r.nextInt(3);
          for (var i = 0; i < n; i++) {
            var v = r.nextInt(2 * mag + 1) - mag;
            if (sparse > 0 && r.nextInt(4) != 0) v = 0;
            coeff[3 + i] = v;
            cCoeff[i] = v;
          }
          final ce = q(which, cCoeff, n, cPrm, cScan, cQ, cDq);
          int de;
          switch (which) {
            case 0:
              de = vp9QuantizeFp(coeff, 3, n, pq, qc, 5, dq, 2, scan);
            case 1:
              de = vp9QuantizeFp32x32(coeff, 3, n, pq, qc, 5, dq, 2, scan);
            case 2:
              de = vpxQuantizeB(coeff, 3, n, pq, qc, 5, dq, 2, scan);
            default:
              de = vpxQuantizeB32x32(coeff, 3, pq, qc, 5, dq, 2, scan);
          }
          expect(de, ce, reason: 'eob which=$which it=$it');
          for (var i = 0; i < n; i++) {
            if (qc[5 + i] != cQ[i] || dq[2 + i] != cDq[i]) {
              fail('which=$which it=$it i=$i q ${qc[5 + i]}/${cQ[i]} '
                  'dq ${dq[2 + i]}/${cDq[i]}');
            }
          }
        }
      }
    } finally {
      for (final p in [cCoeff, cQ, cDq, cPrm, cScan]) {
        calloc.free(p);
      }
    }
  }, skip: skip);
}
