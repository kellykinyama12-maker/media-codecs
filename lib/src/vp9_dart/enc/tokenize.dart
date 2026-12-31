part of '../encoder.dart';

// Tokens (vp9_entropy.h).
const int _zeroToken = 0, _oneToken = 1, _category6Token = 10;
const int _eobToken = 11, _eosbToken = 127;
const int _cat6MinVal = 67;

/// TOKENEXTRA storage: the coefficient-probability context (an offset into
/// `cm.fc`), the token and its extra bits.
final class _TokenList {
  Int32List _ctx = Int32List(1 << 14);
  Int16List _token = Int16List(1 << 14);
  Int32List _extra = Int32List(1 << 14);
  int length = 0;

  int ctx(int i) => _ctx[i];
  int token(int i) => _token[i];
  int extra(int i) => _extra[i];

  void clear() => length = 0;

  void _grow() {
    final n = _ctx.length * 2;
    _ctx = Int32List(n)..setAll(0, _ctx);
    _token = Int16List(n)..setAll(0, _token);
    _extra = Int32List(n)..setAll(0, _extra);
  }

  void add(int ctx, int token, int extra) {
    if (length == _ctx.length) _grow();
    _ctx[length] = ctx;
    _token[length] = token;
    _extra[length] = extra;
    length++;
  }

  void addEosb() => add(0, _eosbToken, 0);

  /// Rewinds to [len] (dry-run / re-encode).
  void truncate(int len) => length = len;
}

/// Token, extra of the last [_getTokenExtra] call.
int _tokenOut = 0, _extraOut = 0;

const List<int> _catBase = [5, 7, 11, 19, 35, 67];

/// vp9_get_token_extra.
void _getTokenExtra(int v) {
  if (v >= _cat6MinVal || v <= -_cat6MinVal) {
    _tokenOut = _category6Token;
    _extraOut = v >= _cat6MinVal
        ? 2 * v - 2 * _cat6MinVal
        : -2 * v - 2 * _cat6MinVal + 1;
    return;
  }
  final a = v < 0 ? -v : v;
  final sign = v < 0 ? 1 : 0;
  if (a <= 4) {
    _tokenOut = a;
    _extraOut = a == 0 ? 0 : sign;
    return;
  }
  var t = 5;
  while (t < 9 && a >= _catBase[t - 4]) {
    t++;
  }
  _tokenOut = t;
  _extraOut = ((a - _catBase[t - 5]) << 1) | sign;
}

/// Tokenization of the coefficients: vp9/encoder/vp9_tokenize.c.
extension _Tokenize on _Enc {
  /// get_entropy_context.
  int _entropyContext(int txSize, int a, int l) {
    final n = 1 << txSize;
    var above = 0, left = 0;
    for (var i = 0; i < n; i++) {
      above |= aboveContext[a + i];
      left |= leftContext[l + i];
    }
    return (above != 0 ? 1 : 0) + (left != 0 ? 1 : 0);
  }

  /// vp9_set_contexts.
  void _setContexts(
      int plane, int planeBsize, int txSize, bool hasEob, int aoff, int loff) {
    final pd = x.planes[plane];
    final a = pd.aboveCtx + aoff;
    final l = pd.leftCtx + loff;
    final n = 1 << txSize;
    final v = hasEob ? 1 : 0;
    if (hasEob && x.mbToRightEdge < 0) {
      final blocksWide = num4x4BlocksWideLookup[planeBsize] +
          (x.mbToRightEdge >> (5 + pd.ssX));
      var aboveContexts = n;
      if (aboveContexts + aoff > blocksWide) aboveContexts = blocksWide - aoff;
      for (var i = 0; i < aboveContexts; ++i) {
        aboveContext[a + i] = v;
      }
      for (var i = aboveContexts; i < n; ++i) {
        aboveContext[a + i] = 0;
      }
    } else {
      aboveContext.fillRange(a, a + n, v);
    }
    if (hasEob && x.mbToBottomEdge < 0) {
      final blocksHigh = num4x4BlocksHighLookup[planeBsize] +
          (x.mbToBottomEdge >> (5 + pd.ssY));
      var leftContexts = n;
      if (leftContexts + loff > blocksHigh) leftContexts = blocksHigh - loff;
      for (var i = 0; i < leftContexts; ++i) {
        leftContext[l + i] = v;
      }
      for (var i = leftContexts; i < n; ++i) {
        leftContext[l + i] = 0;
      }
    } else {
      leftContext.fillRange(l, l + n, v);
    }
  }

  /// reset_skip_context.
  void _resetSkipContext(int bsize) {
    for (var i = 0; i < 3; i++) {
      final pd = x.planes[i];
      final planeBsize = _planeBsize(bsize, pd.ssX, pd.ssY);
      aboveContext.fillRange(
          pd.aboveCtx, pd.aboveCtx + num4x4BlocksWideLookup[planeBsize], 0);
      leftContext.fillRange(
          pd.leftCtx, pd.leftCtx + num4x4BlocksHighLookup[planeBsize], 0);
    }
  }

  /// tokenize_b.
  void _tokenizeB(
      int plane, int block, int row, int col, int planeBsize, int txSize) {
    final p = x.planes[plane];
    final mi = x.mi;
    final eob = p.eobs[block];
    final type = plane == 0 ? 0 : 1;
    final qOff = block * 16;
    final qcoeff = p.qcoeff;
    final ref = mi.isInter ? 1 : 0;
    // [tx][type][ref] bases.
    final ttr = (txSize * 2 + type) * 2 + ref;
    final countsBase = ttr * 6 * 6 * 12;
    final probsBase = fcCoefProbs + ttr * 6 * 6 * 3;
    final eobBranch = cm.counts.eobBranch;
    final eobBase = ttr * 6 * 6;
    final band = txSize == tx4x4 ? coefbandTrans4x4 : coefbandTrans8x8plus;
    final txEob = 16 << (txSize << 1);
    var pt = _entropyContext(txSize, p.aboveCtx + col, p.leftCtx + row);
    Int16List scan, nb;
    if (mi.isInter || type != 0 || x.lossless) {
      scan = _scanTab[txSize][0];
      nb = _nbTab[txSize][0];
    } else {
      final t = intraModeToTxTypeLookup[mi.yMode(block)];
      scan = _scanTab[txSize][t];
      nb = _nbTab[txSize][t];
    }
    final cache = _tokenCache;
    final counts = coefCountsFull;
    var c = 0;
    while (c < eob) {
      var v = qcoeff[qOff + scan[c]];
      eobBranch[eobBase + band[c] * 6 + pt]++;
      while (v == 0) {
        final bc = band[c] * 6 + pt;
        tokens.add(probsBase + bc * 3, _zeroToken, 0);
        counts[countsBase + bc * 12 + _zeroToken]++;
        cache[scan[c]] = 0;
        ++c;
        pt = (1 + cache[nb[2 * c]] + cache[nb[2 * c + 1]]) >> 1;
        v = qcoeff[qOff + scan[c]];
      }
      _getTokenExtra(v);
      final bc = band[c] * 6 + pt;
      tokens.add(probsBase + bc * 3, _tokenOut, _extraOut);
      counts[countsBase + bc * 12 + _tokenOut]++;
      cache[scan[c]] = ptEnergyClass[_tokenOut];
      ++c;
      pt = (1 + cache[nb[2 * c]] + cache[nb[2 * c + 1]]) >> 1;
    }
    if (c < txEob) {
      final bc = band[c] * 6 + pt;
      eobBranch[eobBase + bc]++;
      tokens.add(probsBase + bc * 3, _eobToken, 0);
      counts[countsBase + bc * 12 + _eobToken]++;
    }
    _setContexts(plane, planeBsize, txSize, c > 0, col, row);
  }

  /// set_entropy_context_b.
  void _setEntropyContextB(
      int plane, int block, int row, int col, int planeBsize, int txSize) {
    _setContexts(
        plane, planeBsize, txSize, x.planes[plane].eobs[block] > 0, col, row);
  }

  /// vp9_tokenize_sb.
  void _tokenizeSb(bool dryRun, bool segSkip, int bsize) {
    final mi = x.mi;
    final ctx = _skipContext(x);
    if (mi.skip != 0) {
      if (!dryRun && !segSkip) cm.counts.skip[ctx * 2 + 1]++;
      _resetSkipContext(bsize);
      return;
    }
    if (!dryRun) {
      cm.counts.skip[ctx * 2]++;
      for (var plane = 0; plane < 3; ++plane) {
        _foreachTransformedBlockInPlane(bsize, plane, _tokenizeB);
      }
    } else {
      for (var plane = 0; plane < 3; ++plane) {
        _foreachTransformedBlockInPlane(bsize, plane, _setEntropyContextB);
      }
    }
  }
}

final Uint8List _tokenCache = Uint8List(32 * 32);
