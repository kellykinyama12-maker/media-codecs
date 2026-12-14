// Multi-core NEW-motion search for the VP8 encoder.
//
// The encoder's per-MB mode decision is sequential (NEAREST/NEAR come from
// already-decided neighbours), but its most expensive part, the LAST-frame
// NEW-motion search (integer search + sub-pel refinement), can run for all
// macroblocks at once if it is seeded from the previous frame's MV at the
// same position instead of from the current neighbours. That is what a
// [MotionField] holds; [Vp8Encoder.encodeFrame] uses it in place of its own
// search. The bitstream stays valid; decisions differ slightly from the
// sequential search.
//
// [MotionWorkerPool] splits the MB rows between the calling isolate and
// worker isolates. Pixels, seeds and results live in native memory shared by
// address, so nothing is copied between isolates.

import 'dart:async';
import 'dart:ffi';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';

import '../mv.dart';
import '../ref_frame.dart';
import 'encode_inter_mb.dart';
import 'frame_writer.dart' show quantizerTablesForQi;
import 'motion_search.dart';
import 'precoded_mbs.dart';

/// NEW-motion search settings (see [Vp8Encoder.motionSearchParams]).
final class MotionSearchParams {
  const MotionSearchParams({
    required this.searchRange,
    required this.diamond,
    required this.subPel,
    required this.fastSubPel,
    required this.mvRateBias,
  });

  final int searchRange;
  final bool diamond;
  final bool subPel;
  final bool fastSubPel;
  final int mvRateBias;

  int get _flags => (diamond ? 1 : 0) | (subPel ? 2 : 0) | (fastSubPel ? 4 : 0);

  static MotionSearchParams _fromFlags(int range, int flags, int bias) =>
      MotionSearchParams(
        searchRange: range,
        diamond: flags & 1 != 0,
        subPel: flags & 2 != 0,
        fastSubPel: flags & 4 != 0,
        mvRateBias: bias,
      );
}

/// Precomputed LAST-reference NEW-motion results for one frame: the best
/// MV (1/8 pel) and its SAD for every MB, searched against [ref].
final class MotionField {
  MotionField(this.ref, this.data);

  /// The reference the search ran against; [Vp8Encoder.encodeFrame] only
  /// uses the field if this is its current LAST reference.
  final RefFrame ref;

  /// row, col, sad per MB in raster order.
  final Int32List data;

  MotionSearchResult resultAt(int mbIndex) => MotionSearchResult(
        mv: Mv(data[3 * mbIndex], data[3 * mbIndex + 1]),
        sad: data[3 * mbIndex + 2],
      );
}

/// Searches MB rows [rowStart, rowEnd) and writes row, col, sad per MB into
/// [out] (raster MB index * 3). [seeds] holds a seed MV (row, col) per MB.
void searchMotionRows({
  required Uint8List srcY,
  required int srcYStride,
  required RefFrame ref,
  required int rowStart,
  required int rowEnd,
  required Int32List seeds,
  required MotionSearchParams params,
  required Int32List out,
}) {
  motionSearchNewFrame();
  final mbCols = (ref.width + 15) >> 4;
  final range = params.searchRange;
  for (var r = rowStart; r < rowEnd; r++) {
    for (var c = 0; c < mbCols; c++) {
      final i = r * mbCols + c;
      final sr = seeds[2 * i], sc = seeds[2 * i + 1];
      final hasSeed = sr != 0 || sc != 0;
      final MotionSearchResult integer;
      if (range == 0) {
        integer = MotionSearchResult(
          mv: Mv(0, 0),
          sad: sad16x16At(
              srcY: srcY, srcYStride: srcYStride, ref: ref, mbRow: r, mbCol: c),
        );
      } else if (params.diamond) {
        integer = diamondIntegerMotionSearch(
          srcY: srcY,
          srcYStride: srcYStride,
          ref: ref,
          mbRow: r,
          mbCol: c,
          searchRange: range,
          mvRateBias: params.mvRateBias,
          seedMv: hasSeed ? Mv(sr, sc) : null,
        );
      } else if (hasSeed) {
        integer = naiveIntegerMotionSearchSeeded(
          srcY: srcY,
          srcYStride: srcYStride,
          ref: ref,
          mbRow: r,
          mbCol: c,
          centerMv: Mv(sr, sc),
          searchRange: range,
          mvRateBias: params.mvRateBias,
        );
      } else {
        integer = naiveIntegerMotionSearch(
          srcY: srcY,
          srcYStride: srcYStride,
          ref: ref,
          mbRow: r,
          mbCol: c,
          searchRange: range,
          mvRateBias: params.mvRateBias,
        );
      }
      final best = params.subPel && range > 0
          ? subPelRefineSearch(
              srcY: srcY,
              srcYStride: srcYStride,
              ref: ref,
              mbRow: r,
              mbCol: c,
              integerMv: integer.mv,
              fast: params.fastSubPel,
            )
          : integer;
      out[3 * i] = best.mv.row;
      out[3 * i + 1] = best.mv.col;
      out[3 * i + 2] = best.sad;
    }
  }
}

/// Codes the inter MBs of MB rows [rowStart, rowEnd) that [plan] marks
/// (LAST reference + MV) into [out]: reconstruction, coefficients and EOBs.
/// [ref] needs Y, U and V. Source strides are those of [InterFramePlan].
void codeInterRows({
  required InterFramePlan plan,
  required RefFrame ref,
  required int rowStart,
  required int rowEnd,
  required PrecodedMbs out,
}) {
  final mbCols = (ref.width + 15) >> 4;
  final yStride = mbCols * 16, uvStride = mbCols * 8;
  final q = quantizerTablesForQi(plan.qi);
  final p = plan.plan;
  for (var r = rowStart; r < rowEnd; r++) {
    for (var c = 0; c < mbCols; c++) {
      final i = r * mbCols + c;
      if (p[3 * i] == 0) continue;
      final srcUvOff = r * 8 * plan.srcUvStride + c * 8;
      final e = encodeInterMb16x16(
        mv: Mv(p[3 * i + 1], p[3 * i + 2]),
        ref: ref,
        srcY: plan.srcY,
        srcYOff: r * 16 * plan.srcYStride + c * 16,
        srcYStride: plan.srcYStride,
        srcU: plan.srcU,
        srcUOff: srcUvOff,
        srcUStride: plan.srcUvStride,
        srcV: plan.srcV,
        srcVOff: srcUvOff,
        srcVStride: plan.srcUvStride,
        dstY: out.reconY,
        dstYOff: r * 16 * yStride + c * 16,
        dstYStride: yStride,
        dstU: out.reconU,
        dstUOff: r * 8 * uvStride + c * 8,
        dstV: out.reconV,
        dstVOff: r * 8 * uvStride + c * 8,
        dstUvStride: uvStride,
        mbCol: c,
        mbRow: r,
        qTables: q,
      );
      out.qcoeff.setRange(400 * i, 400 * i + 400, e.qcoeff);
      out.eobs.setRange(25 * i, 25 * i + 25, e.eobs);
    }
  }
}

/// Runs per-frame encoder work across the calling isolate and
/// `threads - 1` worker isolates: [search] (NEW-motion search) and [code]
/// (inter MB coding). Work is split into MB row bands. Frames, results and
/// scratch live in native memory shared by address. Call [close] when done.
final class MotionWorkerPool {
  MotionWorkerPool._(this.width, this.height)
      : _mbCols = (width + 15) >> 4,
        _mbRows = (height + 15) >> 4 {
    final (yLen, uvLen) = _refPlaneLengths(width, height);
    _refYLen = yLen;
    _refUvLen = uvLen;
    final mbCount = _mbCols * _mbRows;
    _srcY = _alloc(width * height);
    _srcU = _alloc(_cw * _ch);
    _srcV = _alloc(_cw * _ch);
    _refY = _alloc(_refYLen);
    _refU = _alloc(_refUvLen);
    _refV = _alloc(_refUvLen);
    _seeds = _alloc(8 * mbCount).cast();
    _out = _alloc(12 * mbCount).cast();
    _plan = _alloc(12 * mbCount).cast();
    _reconY = _alloc(_mbCols * 16 * _mbRows * 16);
    _reconU = _alloc(_mbCols * 8 * _mbRows * 8);
    _reconV = _alloc(_mbCols * 8 * _mbRows * 8);
    _qcoeff = _alloc(800 * mbCount).cast();
    _eobs = _alloc(25 * mbCount);
    _mirrorLen = mirrorPlaneLength(_refYLen);
    _mirror = [for (var k = 0; k < 4; k++) _alloc(4 * _mirrorLen).cast()];
    _claim = _alloc(4).cast();
    _replies.listen((m) {
      if (m is SendPort) {
        _hello.removeAt(0).complete(m);
      } else {
        _pending.remove(m as int)?.complete();
      }
    });
  }

  /// Starts a pool using [threads] cores in total ([threads] >= 2).
  static Future<MotionWorkerPool> start({
    required int width,
    required int height,
    required int threads,
  }) async {
    if (threads < 2) throw ArgumentError.value(threads, 'threads', '< 2');
    final pool = MotionWorkerPool._(width, height);
    try {
      for (var i = 0; i < threads - 1; i++) {
        final port = Completer<SendPort>();
        pool._hello.add(port);
        pool._workers.add(await Isolate.spawn(
            _workerMain, pool._replies.sendPort,
            debugName: 'vp8-worker-$i'));
        pool._ports.add(await port.future);
      }
    } catch (_) {
      pool.close();
      rethrow;
    }
    return pool;
  }

  final int width;
  final int height;
  final int _mbCols;
  final int _mbRows;
  int get _cw => width >> 1;
  int get _ch => height >> 1;
  late final int _refYLen, _refUvLen;
  final ReceivePort _replies = ReceivePort();
  final List<Completer<SendPort>> _hello = [];
  final List<Isolate> _workers = [];
  final List<SendPort> _ports = [];
  final Map<int, Completer<void>> _pending = {};
  final List<Pointer<Uint8>> _allocs = [];
  late final Pointer<Uint8> _srcY, _srcU, _srcV, _refY, _refU, _refV;
  late final Pointer<Uint8> _reconY, _reconU, _reconV, _eobs;
  late final Pointer<Int32> _seeds, _out, _plan;
  late final Pointer<Int16> _qcoeff;
  late final int _mirrorLen;
  late final List<Pointer<Float>> _mirror;
  late final Pointer<Int32> _claim;
  int _nextJob = 0;
  bool _closed = false;

  Pointer<Uint8> _alloc(int n) {
    final p = calloc<Uint8>(n);
    _allocs.add(p);
    return p;
  }

  /// Total cores used (workers plus the calling isolate).
  int get threads => _workers.length + 1;

  // Sends `op` to every worker and has all isolates, this one included,
  // claim chunks of `[0, units)` (see [_claimChunks]) until done.
  Future<void> _run(List<int> op, void Function(int, int) local, int units,
      int chunks) async {
    _claim.value = 0;
    final jobs = <Future<void>>[];
    for (var w = 0; w < _workers.length; w++) {
      final id = _nextJob++;
      final done = Completer<void>();
      _pending[id] = done;
      jobs.add(done.future);
      _ports[w].send(<int>[id, ...op, _claim.address, units, chunks]);
    }
    _claimChunks(_claim, units, chunks, local);
    await Future.wait(jobs);
  }

  // About three row chunks per isolate, so faster isolates take more.
  int get _rowChunks => _mbRows < 3 * threads ? _mbRows : 3 * threads;

  /// Searches the frame [srcY] (tightly packed, [width] x [height]) against
  /// [ref] with [seeds] (null: no seeds). Not reentrant.
  Future<MotionField> search({
    required Uint8List srcY,
    required RefFrame ref,
    required Int32List? seeds,
    required MotionSearchParams params,
  }) async {
    if (_closed) throw StateError('MotionWorkerPool is closed');
    final mbCount = _mbCols * _mbRows;
    _srcY.asTypedList(width * height).setRange(0, width * height, srcY);
    _refY.asTypedList(_refYLen).setAll(0, ref.y);
    final seedView = _seeds.asTypedList(2 * mbCount);
    if (seeds != null) {
      seedView.setAll(0, seeds);
    } else {
      seedView.fillRange(0, seedView.length, 0);
    }
    final out = _out.asTypedList(3 * mbCount);
    // Float mirrors of the reference, built once in shared memory with each
    // isolate converting a slice, then used by every isolate's search (and
    // by the encoder's own pass on this isolate).
    final planes = [for (final p in _mirror) p.asTypedList(_mirrorLen)];
    final refY = _refY.asTypedList(_refYLen);
    await _run(
      [2, _refY.address, _refYLen, for (final p in _mirror) p.address],
      (from, to) => fillMirrorRows(refY, planes, from, to),
      _mirrorLen,
      2 * threads,
    );
    useSharedMirror(ref, planes);
    await _run(
      [
        0,
        _srcY.address,
        width,
        height,
        _refY.address,
        _refYLen,
        _seeds.address,
        _out.address,
        params.searchRange,
        params._flags,
        params.mvRateBias,
        for (final p in _mirror) p.address,
      ],
      (r0, r1) => searchMotionRows(
        srcY: srcY,
        srcYStride: width,
        ref: ref,
        rowStart: r0,
        rowEnd: r1,
        seeds: seedView,
        params: params,
        out: out,
      ),
      _mbRows,
      _rowChunks,
    );
    return MotionField(ref, Int32List.fromList(out));
  }

  /// Codes the planned inter MBs of [plan] across the cores. The returned
  /// buffers are reused by the next call. Returns null if [plan]'s source
  /// is not tightly packed. Not reentrant.
  Future<PrecodedMbs?> code(InterFramePlan plan) async {
    if (_closed) throw StateError('MotionWorkerPool is closed');
    if (plan.srcYStride != width || plan.srcUvStride != _cw) return null;
    final mbCount = _mbCols * _mbRows;
    _srcY.asTypedList(width * height).setRange(0, width * height, plan.srcY);
    _srcU.asTypedList(_cw * _ch).setRange(0, _cw * _ch, plan.srcU);
    _srcV.asTypedList(_cw * _ch).setRange(0, _cw * _ch, plan.srcV);
    _refY.asTypedList(_refYLen).setAll(0, plan.ref.y);
    _refU.asTypedList(_refUvLen).setAll(0, plan.ref.u);
    _refV.asTypedList(_refUvLen).setAll(0, plan.ref.v);
    _plan.asTypedList(3 * mbCount).setAll(0, plan.plan);
    final out = _precodedView();
    await _run(
      [
        1,
        width,
        height,
        _srcY.address,
        _srcU.address,
        _srcV.address,
        _refY.address,
        _refU.address,
        _refV.address,
        _plan.address,
        _reconY.address,
        _reconU.address,
        _reconV.address,
        _qcoeff.address,
        _eobs.address,
        plan.qi,
      ],
      (r0, r1) => codeInterRows(
        plan: plan,
        ref: plan.ref,
        rowStart: r0,
        rowEnd: r1,
        out: out,
      ),
      _mbRows,
      _rowChunks,
    );
    return out;
  }

  PrecodedMbs _precodedView() {
    final mbCount = _mbCols * _mbRows;
    return PrecodedMbs(
      plan: _plan.asTypedList(3 * mbCount),
      reconY: _reconY.asTypedList(_mbCols * 16 * _mbRows * 16),
      reconU: _reconU.asTypedList(_mbCols * 8 * _mbRows * 8),
      reconV: _reconV.asTypedList(_mbCols * 8 * _mbRows * 8),
      qcoeff: _qcoeff.asTypedList(400 * mbCount),
      eobs: _eobs.asTypedList(25 * mbCount),
    );
  }

  /// Stops the workers and frees the shared buffers. Must not be called
  /// while a [search] or [code] is in flight.
  void close() {
    if (_closed) return;
    _closed = true;
    for (final w in _workers) {
      w.kill(priority: Isolate.immediate);
    }
    _replies.close();
    for (final p in _allocs) {
      calloc.free(p);
    }
  }
}

/// Claims chunks of `[0, units)` (split into [chunks] even parts) from the
/// shared counter [claim] and runs [work] on each until none are left.
///
/// The counter is a plain shared Int32, read and written without atomics.
/// Concurrent claimers may both take the same chunk (harmless: work is
/// deterministic and writes the same results to the same place), but no
/// chunk is ever skipped, because the counter only reaches k + 1 when its
/// writer has claimed chunk k. The caller waits for every claimer to finish.
void _claimChunks(
    Pointer<Int32> claim, int units, int chunks, void Function(int, int) work) {
  while (true) {
    final k = claim.value;
    if (k >= chunks) return;
    claim.value = k + 1;
    work((units * k) ~/ chunks, (units * (k + 1)) ~/ chunks);
  }
}

// Sizes of a RefFrame's Y and U/V planes (see ref_frame.dart).
(int, int) _refPlaneLengths(int width, int height) {
  final w = (width + 15) & ~15, h = (height + 15) & ~15;
  return (
    (w + 2 * yBorder) * (h + 2 * yBorder),
    ((w >> 1) + 2 * uvBorder) * ((h >> 1) + 2 * uvBorder),
  );
}

void _workerMain(SendPort replies) {
  final commands = ReceivePort();
  replies.send(commands.sendPort);
  commands.listen((m) {
    final a = m as List<int>;
    final claim = Pointer<Int32>.fromAddress(a[a.length - 3]);
    final units = a[a.length - 2], chunks = a[a.length - 1];
    late final void Function(int, int) work;
    if (a[1] == 2) {
      final y = Pointer<Uint8>.fromAddress(a[2]).asTypedList(a[3]);
      final len = mirrorPlaneLength(a[3]);
      final planes = [
        for (var k = 0; k < 4; k++)
          Pointer<Float>.fromAddress(a[4 + k]).asTypedList(len)
      ];
      work = (from, to) => fillMirrorRows(y, planes, from, to);
    } else if (a[1] == 0) {
      final width = a[3], height = a[4];
      final mbCount = ((width + 15) >> 4) * ((height + 15) >> 4);
      final ref = RefFrame.view(
        width: width,
        height: height,
        y: Pointer<Uint8>.fromAddress(a[5]).asTypedList(a[6]),
      );
      final len = mirrorPlaneLength(a[6]);
      useSharedMirror(ref, [
        for (var k = 0; k < 4; k++)
          Pointer<Float>.fromAddress(a[12 + k]).asTypedList(len)
      ]);
      final srcY = Pointer<Uint8>.fromAddress(a[2]).asTypedList(width * height);
      final seeds = Pointer<Int32>.fromAddress(a[7]).asTypedList(2 * mbCount);
      final params = MotionSearchParams._fromFlags(a[9], a[10], a[11]);
      final out = Pointer<Int32>.fromAddress(a[8]).asTypedList(3 * mbCount);
      work = (r0, r1) => searchMotionRows(
            srcY: srcY,
            srcYStride: width,
            ref: ref,
            rowStart: r0,
            rowEnd: r1,
            seeds: seeds,
            params: params,
            out: out,
          );
    } else {
      final width = a[2], height = a[3];
      final mbCols = (width + 15) >> 4, mbRows = (height + 15) >> 4;
      final mbCount = mbCols * mbRows;
      final cw = width >> 1, ch = height >> 1;
      final (yLen, uvLen) = _refPlaneLengths(width, height);
      Uint8List u8(int addr, int n) =>
          Pointer<Uint8>.fromAddress(addr).asTypedList(n);
      final ref = RefFrame.view(
        width: width,
        height: height,
        y: u8(a[7], yLen),
        u: u8(a[8], uvLen),
        v: u8(a[9], uvLen),
      );
      final plan = InterFramePlan(
        ref: ref,
        qi: a[16],
        srcY: u8(a[4], width * height),
        srcYStride: width,
        srcU: u8(a[5], cw * ch),
        srcV: u8(a[6], cw * ch),
        srcUvStride: cw,
        plan: Pointer<Int32>.fromAddress(a[10]).asTypedList(3 * mbCount),
      );
      final out = PrecodedMbs(
        plan: plan.plan,
        reconY: u8(a[11], mbCols * 16 * mbRows * 16),
        reconU: u8(a[12], mbCols * 8 * mbRows * 8),
        reconV: u8(a[13], mbCols * 8 * mbRows * 8),
        qcoeff: Pointer<Int16>.fromAddress(a[14]).asTypedList(400 * mbCount),
        eobs: u8(a[15], 25 * mbCount),
      );
      work = (r0, r1) => codeInterRows(
          plan: plan, ref: ref, rowStart: r0, rowEnd: r1, out: out);
    }
    _claimChunks(claim, units, chunks, work);
    replies.send(a[0]);
  });
}
