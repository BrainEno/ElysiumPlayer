import 'dart:convert';
import 'dart:typed_data';

class BencodeDecodeResult {
  final Object? value;
  final Uint8List? rawInfoBytes;

  const BencodeDecodeResult({required this.value, this.rawInfoBytes});
}

/// Pure-Dart Bencode encoder/decoder supporting standard BitTorrent `.torrent`
/// metadata structures while preserving the exact raw byte slice of the
/// top-level `info` dictionary for accurate SHA-1 `infoHash` calculation.
class BencodeCodec {
  const BencodeCodec();

  static BencodeDecodeResult decodeWithInfoSlice(Uint8List bytes) {
    final reader = _BencodeReader(bytes);
    final value = reader.readValue(captureTopLevelInfo: true);
    return BencodeDecodeResult(value: value, rawInfoBytes: reader.rawInfoBytes);
  }

  static Object? decode(Uint8List bytes) => decodeWithInfoSlice(bytes).value;

  static Uint8List encode(Object value) {
    final buffer = BytesBuilder(copy: false);
    _writeValue(value, buffer);
    return buffer.takeBytes();
  }

  static void _writeValue(Object value, BytesBuilder out) {
    if (value is int) {
      out.add(ascii.encode('i${value}e'));
      return;
    }
    if (value is String) {
      final raw = utf8.encode(value);
      out.add(ascii.encode('${raw.length}:'));
      out.add(raw);
      return;
    }
    if (value is Uint8List) {
      out.add(ascii.encode('${value.length}:'));
      out.add(value);
      return;
    }
    if (value is List<int>) {
      out.add(ascii.encode('${value.length}:'));
      out.add(value);
      return;
    }
    if (value is List) {
      out.addByte(0x6c); // 'l'
      for (final item in value) {
        if (item == null) {
          throw const FormatException('Bencode lists cannot contain null');
        }
        _writeValue(item, out);
      }
      out.addByte(0x65); // 'e'
      return;
    }
    if (value is Map) {
      out.addByte(0x64); // 'd'
      final entries =
          value.entries
              .map(
                (entry) => MapEntry<Uint8List, Object>(
                  Uint8List.fromList(utf8.encode(entry.key.toString())),
                  entry.value as Object,
                ),
              )
              .toList(growable: false)
            ..sort((a, b) => _compareBytes(a.key, b.key));
      for (final entry in entries) {
        out.add(ascii.encode('${entry.key.length}:'));
        out.add(entry.key);
        _writeValue(entry.value, out);
      }
      out.addByte(0x65); // 'e'
      return;
    }
    throw FormatException(
      'Unsupported Bencode value type: ${value.runtimeType}',
    );
  }

  static int _compareBytes(Uint8List a, Uint8List b) {
    final len = a.length < b.length ? a.length : b.length;
    for (var i = 0; i < len; i++) {
      final diff = a[i] - b[i];
      if (diff != 0) return diff;
    }
    return a.length - b.length;
  }
}

class _BencodeReader {
  final Uint8List _bytes;
  int _offset = 0;
  Uint8List? rawInfoBytes;

  _BencodeReader(this._bytes);

  Object readValue({bool captureTopLevelInfo = false}) {
    if (_offset >= _bytes.length) {
      throw const FormatException('Unexpected end of Bencode stream');
    }
    final byte = _bytes[_offset];
    if (byte == 0x69) {
      // 'i'
      return _readInt();
    }
    if (byte == 0x6c) {
      // 'l'
      return _readList();
    }
    if (byte == 0x64) {
      // 'd'
      return _readDict(captureTopLevelInfo: captureTopLevelInfo);
    }
    if (byte >= 0x30 && byte <= 0x39) {
      return _readBytes();
    }
    throw FormatException(
      'Invalid Bencode token 0x${byte.toRadixString(16)} at offset $_offset',
    );
  }

  int _readInt() {
    _offset++; // skip 'i'
    final start = _offset;
    while (_offset < _bytes.length && _bytes[_offset] != 0x65) {
      _offset++;
    }
    if (_offset >= _bytes.length) {
      throw const FormatException('Unterminated Bencode integer');
    }
    final text = ascii.decode(_bytes.sublist(start, _offset));
    _offset++; // skip 'e'
    final parsed = int.tryParse(text);
    if (parsed == null) {
      throw FormatException('Invalid Bencode integer: $text');
    }
    return parsed;
  }

  Uint8List _readBytes() {
    final start = _offset;
    while (_offset < _bytes.length && _bytes[_offset] != 0x3a) {
      _offset++;
    }
    if (_offset >= _bytes.length) {
      throw const FormatException('Unterminated Bencode byte-string length');
    }
    final lenText = ascii.decode(_bytes.sublist(start, _offset));
    final length = int.tryParse(lenText);
    if (length == null || length < 0) {
      throw FormatException('Invalid Bencode byte-string length: $lenText');
    }
    _offset++; // skip ':'
    if (_offset + length > _bytes.length) {
      throw const FormatException('Bencode byte-string exceeds input length');
    }
    final slice = Uint8List.sublistView(_bytes, _offset, _offset + length);
    _offset += length;
    return Uint8List.fromList(slice);
  }

  List<Object> _readList() {
    _offset++; // skip 'l'
    final list = <Object>[];
    while (_offset < _bytes.length && _bytes[_offset] != 0x65) {
      list.add(readValue());
    }
    if (_offset >= _bytes.length) {
      throw const FormatException('Unterminated Bencode list');
    }
    _offset++; // skip 'e'
    return list;
  }

  Map<String, Object> _readDict({required bool captureTopLevelInfo}) {
    _offset++; // skip 'd'
    final map = <String, Object>{};
    while (_offset < _bytes.length && _bytes[_offset] != 0x65) {
      final keyBytes = _readBytes();
      final key = utf8.decode(keyBytes, allowMalformed: true);
      final valueStart = _offset;
      final value = readValue();
      if (captureTopLevelInfo && key == 'info') {
        rawInfoBytes = Uint8List.fromList(
          Uint8List.sublistView(_bytes, valueStart, _offset),
        );
      }
      map[key] = value;
    }
    if (_offset >= _bytes.length) {
      throw const FormatException('Unterminated Bencode dictionary');
    }
    _offset++; // skip 'e'
    return map;
  }
}
