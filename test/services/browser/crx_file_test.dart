import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:plezy/services/browser/crx_file.dart';

void main() {
  final zip = [0x50, 0x4B, 3, 4, ...List.filled(20, 7)];
  final store = List.generate(300, (i) => i & 0xFF);
  final own = List.generate(294, (i) => (i * 7) & 0xFF);

  List<int> varint(int value) => [for (; value > 0x7F; value >>= 7) (value & 0x7F) | 0x80, value];
  List<int> field(int number, List<int> data) => [...varint(number << 3 | 2), ...varint(data.length), ...data];
  List<int> u32(int value) => Uint8List(4)..buffer.asByteData().setUint32(0, value, Endian.little);

  test('CRX3: the zip, and the key its id is made from', () {
    final header = [
      ...field(2, [...field(1, store), ...field(2, List.filled(256, 1))]),
      ...field(2, [...field(1, own), ...field(2, List.filled(256, 2))]),
      ...field(10000, field(1, sha256.convert(own).bytes.sublist(0, 16))),
    ];
    final file = CrxFile.parse([...ascii.encode('Cr24'), ...u32(3), ...u32(header.length), ...header, ...zip]);
    expect(file?.zip, zip);
    expect(file?.publicKey, base64.encode(own));
    final hash = sha256.convert(own).bytes;
    expect(file?.id?.length, 32);
    expect(file?.id?.codeUnitAt(0), 0x61 + (hash[0] >> 4));
    expect(file?.id?.codeUnitAt(31), 0x61 + (hash[15] & 15));
  });

  test('CRX2 and plain zip', () {
    final crx2 = [...ascii.encode('Cr24'), ...u32(2), ...u32(own.length), ...u32(4), ...own, 9, 9, 9, 9, ...zip];
    expect(CrxFile.parse(crx2)?.zip, zip);
    expect(CrxFile.parse(crx2)?.publicKey, base64.encode(own));
    expect(CrxFile.parse(zip)?.zip, zip);
    expect(CrxFile.parse(zip)?.publicKey, isNull);
  });

  test('an unreadable header keeps the files, anything else is refused', () {
    final odd = [...ascii.encode('Cr24'), ...u32(3), ...u32(3), 0x12, 0xFF, 0x01, ...zip];
    expect(CrxFile.parse(odd)?.zip, zip);
    expect(CrxFile.parse(odd)?.publicKey, isNull);
    expect(CrxFile.parse(utf8.encode('<html>not an extension</html>')), isNull);
    expect(CrxFile.parse(const []), isNull);
  });
}
