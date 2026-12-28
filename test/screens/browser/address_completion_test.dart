import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:plezy/screens/browser/address_completion.dart';

void main() {
  const first = 'https://www.netflix.com/watch/1';
  const second = 'https://www.netflix.com/search';
  late TextEditingController field;
  late AddressCompletion completion;

  setUp(() {
    field = TextEditingController()
      ..value = const TextEditingValue(text: 'netfl', selection: TextSelection.collapsed(offset: 3));
    completion = AddressCompletion(field);
  });

  test('the mouse shows an address from its start, and leaving brings the typed text back', () {
    expect(completion.show(first, byMouse: true), true);
    expect(field.text, first);
    expect(field.selection.baseOffset, 0);
    expect(completion.isMouse, true);
    completion.show(second, byMouse: true);
    expect(field.text, second);
    completion.restore();
    expect(field.text, 'netfl');
    expect(field.selection.baseOffset, 3);
    expect(completion.isShown, false);
  });

  test('picked with the arrow keys, the address can be edited', () {
    completion.show(first, byMouse: true);
    completion.show(second, byMouse: false);
    expect(completion.isMouse, false);
    expect(field.selection.baseOffset, second.length);
    field.value = const TextEditingValue(text: '$second?q=a');
    expect(completion.isShown, false);
    // Edited since: nothing to bring back.
    completion.restore();
    expect(field.text, '$second?q=a');
  });

  test('a half-composed word is left alone by the mouse', () {
    field.value = const TextEditingValue(text: 'netfl', composing: TextRange(start: 0, end: 5));
    expect(completion.show(first, byMouse: true), false);
    expect(field.text, 'netfl');
    expect(completion.show(first, byMouse: false), true);
  });
}
