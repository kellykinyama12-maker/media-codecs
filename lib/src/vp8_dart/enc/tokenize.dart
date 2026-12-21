part of '../encoder.dart';

// Tokenization: port of vp8/encoder/tokenize.c.

const int _dctEobToken = 11;
const int _dctMaxValue = 2048;

extension _Tokenize on _Enc {
  void _putToken(int ctx, int token, int extra, int skipEob) {
    final t = tokCount++;
    tokCtx[t] = ctx;
    tokToken[t] = token;
    tokExtra[t] = extra;
    tokSkipEob[t] = skipEob;
  }

  static int _ctxIndex(int type, int band, int pt) =>
      ((type * 8 + band) * 3 + pt) * 11;

  static int _countIndex(int type, int band, int pt, int token) =>
      ((type * 8 + band) * 3 + pt) * 12 + token;

  /// Tokenizes block [b] of plane [type] starting at coefficient [first].
  void _tokenizeBlock(int b, int type, int first, int a, int l) {
    final ac = aboveContext, lc = leftContext;
    final aIdx = aboveContextBase + a;
    var pt = ac[aIdx] + lc[l];
    final eob = eobs[b];
    final q = qcoeff, qo = b * 16;
    var c = first;
    if (c >= eob) {
      _putToken(_ctxIndex(type, c, pt), _dctEobToken, 0, 0);
      coefCounts[_countIndex(type, c, pt, _dctEobToken)]++;
      ac[aIdx] = 0;
      lc[l] = 0;
      return;
    }
    var v = q[qo + c];
    var k = (v + _dctMaxValue) * 2;
    var token = _dctValueTokens[k];
    _putToken(_ctxIndex(type, c, pt), token, _dctValueTokens[k + 1], 0);
    coefCounts[_countIndex(type, c, pt, token)]++;
    pt = _prevTokenClass[token];
    c++;
    for (; c < eob; ++c) {
      final band = _coefBands[c];
      v = q[qo + _zigzag[c]];
      k = (v + _dctMaxValue) * 2;
      token = _dctValueTokens[k];
      _putToken(_ctxIndex(type, band, pt), token, _dctValueTokens[k + 1],
          pt == 0 ? 1 : 0);
      coefCounts[_countIndex(type, band, pt, token)]++;
      pt = _prevTokenClass[token];
    }
    if (c < 16) {
      final band = _coefBands[c];
      _putToken(_ctxIndex(type, band, pt), _dctEobToken, 0, 0);
      coefCounts[_countIndex(type, band, pt, _dctEobToken)]++;
    }
    ac[aIdx] = 1;
    lc[l] = 1;
  }

  bool _mbIsSkippable(bool hasY2) {
    var i = 0;
    if (hasY2) {
      for (; i < 16; ++i) {
        if (eobs[i] >= 2) return false;
      }
    }
    for (; i < 24 + (hasY2 ? 1 : 0); ++i) {
      if (eobs[i] != 0) return false;
    }
    return true;
  }

  /// vp8_tokenize_mb.
  void tokenizeMb() {
    final mode = miMode[miIdx];
    final hasY2 = mode != _bPred && mode != _splitMv;
    final skippable = _mbIsSkippable(hasY2);
    miMbSkipCoeff[miIdx] = skippable ? 1 : 0;
    if (skippable) {
      if (mbNoCoeffSkip == 0) {
        stuffMb();
      } else {
        fixContexts();
        skipTrueCount++;
      }
      return;
    }
    var planeType = 3;
    if (hasY2) {
      _tokenizeBlock(24, 1, 0, 8, 8);
      planeType = 0;
    }
    for (var b = 0; b < 16; ++b) {
      _tokenizeBlock(b, planeType, planeType != 0 ? 0 : 1, _block2above[b],
          _block2left[b]);
    }
    for (var b = 16; b < 24; ++b) {
      _tokenizeBlock(b, 2, 0, _block2above[b], _block2left[b]);
    }
  }

  void _stuffBlock(int type, int band, int a, int l) {
    final aIdx = aboveContextBase + a;
    final pt = aboveContext[aIdx] + leftContext[l];
    _putToken(_ctxIndex(type, band, pt), _dctEobToken, 0, 0);
    coefCounts[_countIndex(type, band, pt, _dctEobToken)]++;
    aboveContext[aIdx] = 0;
    leftContext[l] = 0;
  }

  /// vp8_stuff_mb.
  void stuffMb() {
    final mode = miMode[miIdx];
    var planeType = 3;
    if (mode != _bPred && mode != _splitMv) {
      _stuffBlock(1, 0, 8, 8);
      planeType = 0;
    }
    for (var b = 0; b < 16; ++b) {
      _stuffBlock(
          planeType, planeType != 0 ? 0 : 1, _block2above[b], _block2left[b]);
    }
    for (var b = 16; b < 24; ++b) {
      _stuffBlock(2, 0, _block2above[b], _block2left[b]);
    }
  }

  /// vp8_fix_contexts.
  void fixContexts() {
    final mode = miMode[miIdx];
    final n = (mode != _bPred && mode != _splitMv) ? 9 : 8;
    for (var i = 0; i < n; ++i) {
      aboveContext[aboveContextBase + i] = 0;
      leftContext[i] = 0;
    }
  }
}
