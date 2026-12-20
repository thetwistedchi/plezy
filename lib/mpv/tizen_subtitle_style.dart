import 'package:flutter/material.dart';

import '../services/settings_service.dart';

/// Resolved caption styling for the Flutter-drawn Tizen subtitle renderer.
///
/// Maps Plezy's persisted subtitle styling preferences (`subtitle_font_size`,
/// `subtitle_position`, `subtitle_background_opacity`, colors, border, weight,
/// style) to concrete Flutter rendering properties.
@immutable
class TizenSubtitleStyle {
  /// Baseline mpv/settings font size representing 100% scale.
  static const double defaultFontSize = 38.0;

  /// Scale range exposed by the in-player subtitle size control.
  static const int minScalePercent = 50;
  static const int maxScalePercent = 200;

  final double fontSize;
  final String textColor;
  final double borderSize;
  final String borderColor;
  final String bgColor;
  final int bgOpacity;
  final int subtitlePosition;
  final bool bold;
  final bool italic;

  const TizenSubtitleStyle({
    this.fontSize = defaultFontSize,
    this.textColor = '#FFFFFF',
    this.borderSize = 3.0,
    this.borderColor = '#000000',
    this.bgColor = '#000000',
    this.bgOpacity = 0,
    this.subtitlePosition = 100,
    this.bold = false,
    this.italic = false,
  });

  factory TizenSubtitleStyle.fromSettings(SettingsService? settings) {
    if (settings == null) return const TizenSubtitleStyle();
    return TizenSubtitleStyle(
      fontSize: settings.read(SettingsService.subtitleFontSize).toDouble(),
      textColor: settings.read(SettingsService.subtitleTextColor),
      borderSize: settings.read(SettingsService.subtitleBorderSize).toDouble(),
      borderColor: settings.read(SettingsService.subtitleBorderColor),
      bgColor: settings.read(SettingsService.subtitleBackgroundColor),
      bgOpacity: settings.read(SettingsService.subtitleBackgroundOpacity),
      subtitlePosition: settings.read(SettingsService.subtitlePosition),
      bold: settings.read(SettingsService.subtitleBold),
      italic: settings.read(SettingsService.subtitleItalic),
    );
  }

  /// Convert a persisted `subtitle_font_size` (10..80, default 38) to a
  /// percentage of default size.
  static int fontSizeToPercent(num fontSize) => ((fontSize / defaultFontSize) * 100).round();

  /// Convert a percentage (e.g. 50..200) back to a persisted
  /// `subtitle_font_size` clamped to the setting's valid bounds (10..80).
  static int percentToFontSize(int percent) => ((percent / 100.0) * defaultFontSize).round().clamp(10, 80);

  /// Snap a persisted font size to the nearest 10% step within [minScalePercent]..[maxScalePercent].
  static int fontSizeToSliderPercent(num fontSize) {
    final snapped = ((fontSize / defaultFontSize) * 10).round() * 10;
    return snapped.clamp(minScalePercent, maxScalePercent);
  }

  /// Logical pixel font size for a given viewport height.
  ///
  /// At [defaultFontSize] (38), matches the original Tizen baseline (`height * 0.045`).
  double resolveFontSize(double viewportHeight) {
    final clamped = fontSize.clamp(10.0, 80.0);
    final scale = clamped / defaultFontSize;
    return viewportHeight * 0.045 * scale;
  }

  /// Parse a `#RRGGBB` hex string with a safe fallback.
  static Color parseHexColor(String raw, Color fallback) {
    final trimmed = raw.trim();
    if (!RegExp(r'^#[0-9a-fA-F]{6}$').hasMatch(trimmed)) return fallback;
    final rgb = int.tryParse(trimmed.substring(1), radix: 16);
    if (rgb == null) return fallback;
    return Color(0xFF000000 | rgb);
  }

  Color resolveTextColor() => parseHexColor(textColor, Colors.white);

  Color resolveBorderColor() => parseHexColor(borderColor, Colors.black);

  /// Background box color, or `null` when [bgOpacity] is 0.
  Color? resolveBackgroundColor() {
    final clamped = bgOpacity.clamp(0, 100);
    if (clamped <= 0) return null;
    final base = parseHexColor(bgColor, Colors.black);
    return base.withValues(alpha: clamped / 100.0);
  }

  /// Text outline/shadow list matching [borderSize] and [borderColor].
  List<Shadow> resolveShadows() {
    final clamped = borderSize.clamp(0.0, 5.0);
    if (clamped <= 0) return const [];
    final color = resolveBorderColor();
    final d = clamped * 0.7;
    final blur = clamped * 0.8;
    return [
      Shadow(offset: Offset(-d, -d), blurRadius: blur, color: color),
      Shadow(offset: Offset(d, -d), blurRadius: blur, color: color),
      Shadow(offset: Offset(-d, d), blurRadius: blur, color: color),
      Shadow(offset: Offset(d, d), blurRadius: blur, color: color),
      Shadow(offset: Offset(0, d), blurRadius: blur * 1.5, color: color),
    ];
  }

  /// Vertical placement mapping `subtitlePosition` (0..150, default 100).
  ///
  /// * `0` -> top of viewport with 6% safe margin (`Alignment.topCenter`)
  /// * `50` -> vertically centered (`Alignment.center`)
  /// * `100` -> default bottom with 6% bottom margin (`Alignment.bottomCenter`)
  /// * `101..150` -> lower than default, shrinking bottom margin from 6% to 1%
  ({Alignment alignment, EdgeInsets padding}) resolvePlacement(double viewportHeight) {
    final pos = subtitlePosition.clamp(0, 150);
    const horizontalPad = 48.0;
    final defaultVertical = viewportHeight * 0.06;

    if (pos <= 100) {
      final alignY = -1.0 + 2.0 * (pos / 100.0);
      return (
        alignment: Alignment(0.0, alignY),
        padding: EdgeInsets.fromLTRB(horizontalPad, defaultVertical, horizontalPad, defaultVertical),
      );
    }

    final extraDown = (pos - 100) / 50.0;
    final bottomPad = viewportHeight * (0.06 - extraDown * 0.05);
    return (
      alignment: Alignment.bottomCenter,
      padding: EdgeInsets.fromLTRB(horizontalPad, defaultVertical, horizontalPad, bottomPad),
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is TizenSubtitleStyle &&
          other.fontSize == fontSize &&
          other.textColor == textColor &&
          other.borderSize == borderSize &&
          other.borderColor == borderColor &&
          other.bgColor == bgColor &&
          other.bgOpacity == bgOpacity &&
          other.subtitlePosition == subtitlePosition &&
          other.bold == bold &&
          other.italic == italic;

  @override
  int get hashCode =>
      Object.hash(fontSize, textColor, borderSize, borderColor, bgColor, bgOpacity, subtitlePosition, bold, italic);
}
