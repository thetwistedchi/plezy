import 'dart:ui' show Size;

import 'package:flutter_test/flutter_test.dart';
import 'package:plezy/services/browser/extension_popup_size.dart';

void main() {
  const room = Size(1200, 900);

  test('reads the report, refuses anything else', () {
    final size = ExtensionPopupSize.parse('370,564,15,1.5')!;
    expect([size.width, size.height, size.scrollbar, size.scale], [370, 564, 15, 1.5]);
    for (final bad in ['', '370,564', '370,x,0,1', '370,564,0,0', '-1,2,0,1', 'NaN,1,0,1', '1,2,3,4,5']) {
      expect(ExtensionPopupSize.parse(bad), isNull);
    }
  });

  test('takes the size of the content', () {
    expect(const ExtensionPopupSize(370, 564, scrollbar: 15, scale: 1.5).fit(room, 1.5), const Size(370, 564));
    expect(const ExtensionPopupSize(600, 430).fit(room, 1), const Size(600, 430));
    // Never a fraction of a screen pixel too small.
    expect(const ExtensionPopupSize(371, 201, scale: 1.25).fit(room, 1.25), const Size(371.2, 201.6));
  });

  test('stays within Chrome\'s limits and the room, with space for the scrollbar', () {
    expect(const ExtensionPopupSize(320, 2400, scrollbar: 15).fit(room, 1), const Size(335, 600));
    expect(const ExtensionPopupSize(1000, 300).fit(room, 1), const Size(800, 300));
    expect(const ExtensionPopupSize(370, 564, scrollbar: 15).fit(const Size(300, 400), 1), const Size(300, 400));
    expect(const ExtensionPopupSize(370, 564, scrollbar: 15).fit(const Size(900, 400), 1), const Size(385, 400));
  });

  test('an app drawn at another scale than the page', () {
    expect(const ExtensionPopupSize(300, 200, scale: 1.5).fit(room, 3), const Size(150, 100));
  });
}
