import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

/// Fork: a Chrome extension package (.crx): a signed header, then a zip.
class CrxFile {
  const CrxFile._(this.zip, this.publicKey);

  /// The zip with the extension's files.
  final Uint8List zip;

  /// The key the extension's id is made from, as its manifest holds it
  /// (Base64). Null for a plain zip.
  final String? publicKey;

  /// The extension id that belongs to [publicKey].
  String? get id {
    final key = publicKey;
    if (key == null) return null;
    return [
      for (final byte in sha256.convert(base64.decode(key)).bytes.take(16)) ...[
        String.fromCharCode(0x61 + (byte >> 4)),
        String.fromCharCode(0x61 + (byte & 15)),
      ],
    ].join();
  }

  /// Reads a .crx (version 2 or 3) or a plain .zip; null for anything else.
  static CrxFile? parse(List<int> data) {
    final bytes = data is Uint8List ? data : Uint8List.fromList(data);
    if (bytes.length < 16) return null;
    if (bytes[0] == 0x50 && bytes[1] == 0x4B) return CrxFile._(bytes, null);
    if (latin1.decode(Uint8List.sublistView(bytes, 0, 4)) != 'Cr24') return null;
    final numbers = ByteData.sublistView(bytes);
    int u32(int at) => numbers.getUint32(at, Endian.little);
    if (u32(4) == 3) {
      final start = 12 + u32(8);
      if (start >= bytes.length) return null;
      String? key;
      try {
        key = _keyOf(Uint8List.sublistView(bytes, 12, start));
      } catch (_) {
        // A header this reader doesn't know: the files are still fine.
      }
      return CrxFile._(Uint8List.sublistView(bytes, start), key);
    }
    final start = 16 + u32(8) + u32(12);
    if (start >= bytes.length) return null;
    return CrxFile._(Uint8List.sublistView(bytes, start), base64.encode(bytes.sublist(16, 16 + u32(8))));
  }

  /// The header (a protocol buffer) lists every key the package is signed
  /// with, the store's included, and names the id: the key of that id.
  static String? _keyOf(Uint8List header) {
    final keys = <Uint8List>[];
    Uint8List? id;
    for (final (field, value) in _fields(header)) {
      if (field == 2 || field == 3) {
        for (final (part, key) in _fields(value)) {
          if (part == 1) keys.add(key);
        }
      } else if (field == 10000) {
        for (final (part, raw) in _fields(value)) {
          if (part == 1) id = raw;
        }
      }
    }
    if (id == null) return null;
    for (final key in keys) {
      final hash = sha256.convert(key).bytes;
      var same = id.length == 16;
      for (var i = 0; same && i < 16; i++) {
        same = hash[i] == id[i];
      }
      if (same) return base64.encode(key);
    }
    return null;
  }

  /// The length-delimited fields of a protocol buffer (all this header has).
  static Iterable<(int, Uint8List)> _fields(Uint8List data) sync* {
    var at = 0;
    int varint() {
      var value = 0;
      for (var shift = 0; ; shift += 7) {
        final byte = data[at++];
        value |= (byte & 0x7F) << shift;
        if (byte < 0x80) return value;
      }
    }

    while (at < data.length) {
      final tag = varint();
      if (tag & 7 != 2) return;
      final length = varint();
      yield (tag >> 3, Uint8List.sublistView(data, at, at + length));
      at += length;
    }
  }
}
