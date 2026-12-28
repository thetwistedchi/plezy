import 'dart:math' as math;
import 'dart:ui' show Size;

/// Fork: the size an extension's popup needs for its content, in the page's
/// own pixels, as reported by the page (kPopupSizeScript).
class ExtensionPopupSize {
  const ExtensionPopupSize(this.width, this.height, {this.scrollbar = 0, this.scale = 1});

  final double width;
  final double height;

  /// Width of the page's scrollbar while it shows one.
  final double scrollbar;

  /// Screen pixels per page pixel.
  final double scale;

  /// Chrome's limits for these windows.
  static const double maxWidth = 800;
  static const double maxHeight = 600;

  /// Reads "width,height,scrollbar,scale"; null for anything else.
  static ExtensionPopupSize? parse(String text) {
    final values = [for (final part in text.split(',')) double.tryParse(part)];
    if (values.length != 4 || values.any((v) => v == null || !v.isFinite || v < 0) || values[3] == 0) return null;
    return ExtensionPopupSize(values[0]!, values[1]!, scrollbar: values[2]!, scale: values[3]!);
  }

  /// Too small to show: the page has no content yet.
  bool get isEmpty => width < 50 || height < 40;

  /// The size to show it at within [room], in the app's pixels ([pixelRatio]
  /// screen pixels each). Where the height doesn't fit, the page scrolls and
  /// its scrollbar gets room of its own.
  Size fit(Size room, double pixelRatio) {
    final unit = scale / pixelRatio;
    final widest = math.min(room.width, maxWidth * unit);
    final highest = math.min(room.height, maxHeight * unit);
    // Whole screen pixels, rounded up: a fraction less and the page scrolls.
    double shown(double length) => (length * scale - 0.01).ceilToDouble() / pixelRatio;
    final scrolls = shown(height) > highest + 0.5;
    return Size(
      shown(width + (scrolls ? scrollbar : 0)).clamp(math.min(48, widest), widest),
      shown(height).clamp(math.min(48, highest), highest),
    );
  }
}
