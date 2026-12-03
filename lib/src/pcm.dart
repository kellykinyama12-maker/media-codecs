// Uncompressed / companded PCM audio codecs (pure Dart, no native shim).
//
// - Linear PCM (L16): raw 16-bit samples packed to/from bytes.
// - G.711: 8-bit mu-law / A-law companding (2:1), the classic telephony PCM.
//
// These need no external library, so they are always available.

import 'dart:typed_data';

/// Packs/unpacks linear 16-bit PCM (L16) samples to raw bytes.
class PcmEncoder {
  PcmEncoder({this.endian = Endian.little});

  /// Byte order of the packed samples (little-endian by default).
  final Endian endian;

  /// Packs [pcm] into 2 bytes per sample.
  Uint8List encode(Int16List pcm) {
    final bytes = Uint8List(pcm.length * 2);
    final bd = ByteData.sublistView(bytes);
    for (var i = 0; i < pcm.length; i++) {
      bd.setInt16(i * 2, pcm[i], endian);
    }
    return bytes;
  }

  void close() {}
}

/// Unpacks linear 16-bit PCM (L16) bytes back to samples.
class PcmDecoder {
  PcmDecoder({this.endian = Endian.little});

  /// Byte order of the packed samples (little-endian by default).
  final Endian endian;

  /// Unpacks [bytes] (an even length) into one sample per 2 bytes.
  Int16List decode(Uint8List bytes) {
    if (bytes.length.isOdd) {
      throw ArgumentError('L16 PCM needs an even number of bytes');
    }
    final out = Int16List(bytes.length ~/ 2);
    final bd = ByteData.sublistView(bytes);
    for (var i = 0; i < out.length; i++) {
      out[i] = bd.getInt16(i * 2, endian);
    }
    return out;
  }

  void close() {}
}

/// G.711 companding law: mu-law (North America/Japan) or A-law (Europe).
enum G711Law { uLaw, aLaw }

const int _quantMask = 0x0F;
const int _segMask = 0x70;
const int _segShift = 4;
const int _bias = 0x84;
const int _ulawClip = 8159;

const List<int> _segAend = [
  0x1F, 0x3F, 0x7F, 0xFF, 0x1FF, 0x3FF, 0x7FF, 0xFFF,
];
const List<int> _segUend = [
  0x3F, 0x7F, 0xFF, 0x1FF, 0x3FF, 0x7FF, 0xFFF, 0x1FFF,
];

int _segmentSearch(int value, List<int> ends) {
  for (var i = 0; i < ends.length; i++) {
    if (value <= ends[i]) return i;
  }
  return ends.length;
}

int _linearToUlaw(int pcm) {
  pcm >>= 2;
  int mask;
  if (pcm < 0) {
    pcm = -pcm;
    mask = 0x7F;
  } else {
    mask = 0xFF;
  }
  if (pcm > _ulawClip) pcm = _ulawClip;
  pcm += _bias >> 2;
  final seg = _segmentSearch(pcm, _segUend);
  if (seg >= 8) return 0x7F ^ mask;
  final uval = (seg << 4) | ((pcm >> (seg + 1)) & _quantMask);
  return uval ^ mask;
}

int _ulawToLinear(int uval) {
  uval = ~uval & 0xFF;
  var t = ((uval & _quantMask) << 3) + _bias;
  t <<= (uval & _segMask) >> _segShift;
  return (uval & 0x80) != 0 ? (_bias - t) : (t - _bias);
}

int _linearToAlaw(int pcm) {
  pcm >>= 3;
  int mask;
  if (pcm >= 0) {
    mask = 0xD5;
  } else {
    mask = 0x55;
    pcm = -pcm - 1;
  }
  final seg = _segmentSearch(pcm, _segAend);
  if (seg >= 8) return 0x7F ^ mask;
  var aval = seg << _segShift;
  if (seg < 2) {
    aval |= (pcm >> 1) & _quantMask;
  } else {
    aval |= (pcm >> seg) & _quantMask;
  }
  return aval ^ mask;
}

int _alawToLinear(int aval) {
  aval ^= 0x55;
  var t = (aval & _quantMask) << 4;
  final seg = (aval & _segMask) >> _segShift;
  switch (seg) {
    case 0:
      t += 8;
      break;
    case 1:
      t += 0x108;
      break;
    default:
      t += 0x108;
      t <<= seg - 1;
  }
  return (aval & 0x80) != 0 ? t : -t;
}

/// Encodes linear 16-bit PCM to 8-bit G.711 (mu-law or A-law).
class G711Encoder {
  G711Encoder({this.law = G711Law.uLaw});

  final G711Law law;

  /// Companding one byte per input sample.
  Uint8List encode(Int16List pcm) {
    final out = Uint8List(pcm.length);
    if (law == G711Law.uLaw) {
      for (var i = 0; i < pcm.length; i++) {
        out[i] = _linearToUlaw(pcm[i]);
      }
    } else {
      for (var i = 0; i < pcm.length; i++) {
        out[i] = _linearToAlaw(pcm[i]);
      }
    }
    return out;
  }

  void close() {}
}

/// Decodes 8-bit G.711 (mu-law or A-law) back to linear 16-bit PCM.
class G711Decoder {
  G711Decoder({this.law = G711Law.uLaw});

  final G711Law law;

  /// Expanding one sample per input byte.
  Int16List decode(Uint8List data) {
    final out = Int16List(data.length);
    if (law == G711Law.uLaw) {
      for (var i = 0; i < data.length; i++) {
        out[i] = _ulawToLinear(data[i]);
      }
    } else {
      for (var i = 0; i < data.length; i++) {
        out[i] = _alawToLinear(data[i]);
      }
    }
    return out;
  }

  void close() {}
}
