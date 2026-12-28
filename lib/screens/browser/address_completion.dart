import 'package:flutter/widgets.dart';

/// Fork: shows a suggestion's address in the address bar in place of what was
/// typed, and brings that back.
class AddressCompletion {
  AddressCompletion(this._field);

  final TextEditingController _field;
  TextEditingValue? _typed;
  String? _shown;
  bool _byMouse = false;

  /// A suggestion stands in the field, not edited since.
  bool get isShown => _typed != null && _field.text == _shown;

  /// Shown because the mouse is over it. Typing then goes on with the typed
  /// text; picked with the arrow keys, the address itself is edited, as in
  /// other browsers.
  bool get isMouse => isShown && _byMouse;

  /// False when it stays with the typed text: the mouse doesn't interrupt a
  /// half-composed word (East Asian input).
  bool show(String url, {required bool byMouse}) {
    if (byMouse && !isShown && _field.value.isComposingRangeValid) return false;
    if (!isShown) _typed = _field.value;
    _shown = url;
    _byMouse = byMouse;
    // The start of a long address says more than its end; the cursor decides
    // which part is seen.
    _field.value = TextEditingValue(
      text: url,
      selection: TextSelection.collapsed(offset: byMouse ? 0 : url.length),
    );
    return true;
  }

  /// Back to what was typed, cursor included.
  void restore() {
    final typed = _typed;
    final shown = isShown;
    forget();
    if (shown && typed != null) _field.value = typed;
  }

  void forget() {
    _typed = null;
    _shown = null;
  }
}
