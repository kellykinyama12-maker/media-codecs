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
import 'motion_search.dart';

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

/// Runs [searchMotionRows] for a whole frame across the calling isolate and
/// `threads - 1` worker isolates. Call [close] when done.
final class MotionWorkerPool {
  MotionWorkerPool._(this.width, this.height)
      : _mbCols = (width + 15) >> 4,
        _mbRows = (height + 15) >> 4,
        _refLen = RefFrame(width: width, height: height).y.length {
    _src = calloc<Uint8>(width * height);
    _ref = calloc<Uint8>(_refLen);
    _seeds = calloc<Int32>(2 * _mbCols * _mbRows);
    _out = calloc<Int32>(3 * _mbCols * _mbRows);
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
            debugName: 'vp8-motion-$i'));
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
  final int _refLen;
  final ReceivePort _replies = ReceivePort();
  final List<Completer<SendPort>> _hello = [];
  final List<Isolate> _workers = [];
  final List<SendPort> _ports = [];
  final Map<int, Completer<void>> _pending = {};
  late final Pointer<Uint8> _src;
  late final Pointer<Uint8> _ref;
  late final Pointer<Int32> _seeds;
  late final Pointer<Int32> _out;
  int _nextJob = 0;
  bool _closed = false;

  /// Total cores used (workers plus the calling isolate).
  int get threads => _workers.length + 1;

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
    _src.asTypedList(width * height).setRange(0, width * height, srcY);
    _ref.asTypedList(_refLen).setAll(0, ref.y);
    final seedView = _seeds.asTypedList(2 * mbCount);
    if (seeds != null) {
      seedView.setAll(0, seeds);
    } else {
      seedView.fillRange(0, seedView.length, 0);
    }
    final out = _out.asTypedList(3 * mbCount);

    // Even row bands; the calling isolate takes the first.
    final n = threads;
    int bandStart(int k) => (_mbRows * k) ~/ n;
    final jobs = <Future<void>>[];
    for (var w = 0; w < _workers.length; w++) {
      final id = _nextJob++;
      final done = Completer<void>();
      _pending[id] = done;
      jobs.add(done.future);
      _ports[w].send(<int>[
        id,
        _src.address,
        width,
        height,
        _ref.address,
        _refLen,
        _seeds.address,
        _out.address,
        bandStart(w + 1),
        bandStart(w + 2),
        params.searchRange,
        params._flags,
        params.mvRateBias,
      ]);
    }
    searchMotionRows(
      srcY: srcY,
      srcYStride: width,
      ref: ref,
      rowStart: 0,
      rowEnd: bandStart(1),
      seeds: seedView,
      params: params,
      out: out,
    );
    await Future.wait(jobs);
    return MotionField(ref, Int32List.fromList(out));
  }

  /// Stops the workers and frees the shared buffers. Must not be called
  /// while a [search] is in flight.
  void close() {
    if (_closed) return;
    _closed = true;
    for (final w in _workers) {
      w.kill(priority: Isolate.immediate);
    }
    _replies.close();
    calloc.free(_src);
    calloc.free(_ref);
    calloc.free(_seeds);
    calloc.free(_out);
  }
}

void _workerMain(SendPort replies) {
  final commands = ReceivePort();
  replies.send(commands.sendPort);
  commands.listen((m) {
    final a = m as List<int>;
    final width = a[2], height = a[3];
    final mbCount = ((width + 15) >> 4) * ((height + 15) >> 4);
    searchMotionRows(
      srcY: Pointer<Uint8>.fromAddress(a[1]).asTypedList(width * height),
      srcYStride: width,
      ref: RefFrame.lumaOnly(
        width: width,
        height: height,
        y: Pointer<Uint8>.fromAddress(a[4]).asTypedList(a[5]),
      ),
      rowStart: a[8],
      rowEnd: a[9],
      seeds: Pointer<Int32>.fromAddress(a[6]).asTypedList(2 * mbCount),
      params: MotionSearchParams._fromFlags(a[10], a[11], a[12]),
      out: Pointer<Int32>.fromAddress(a[7]).asTypedList(3 * mbCount),
    );
    replies.send(a[0]);
  });
}
