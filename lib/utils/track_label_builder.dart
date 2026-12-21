import '../i18n/strings.g.dart';

import 'codec_utils.dart';
import 'language_codes.dart';
import 'track_language_hints.dart';

export 'track_language_hints.dart' show isUndeterminedLanguage;

/// Two-part track label: [primary] carries the human-readable name (language
/// first when known), [secondary] the de-emphasized technical detail.
///
/// Sheet rows render the parts on two lines; single-line contexts (track
/// cycling toasts) use [joined].
class TrackLabel {
  final String primary;

  /// Technical detail line. Null when there is none — never an empty string.
  final String? secondary;

  const TrackLabel(this.primary, [this.secondary]);

  String get joined => secondary == null ? primary : '$primary · $secondary';

  @override
  bool operator ==(Object other) => other is TrackLabel && other.primary == primary && other.secondary == secondary;

  @override
  int get hashCode => Object.hash(primary, secondary);

  @override
  String toString() => 'TrackLabel($primary, $secondary)';
}

/// Resolves the display name for a track's language.
///
/// A mappable ISO code wins ([languageCode] is the reliable field on server
/// streams, [language] carries the container code on mpv tracks). When neither
/// maps, a server-provided display name ("Filipino") beats an unmappable code,
/// and bare codes keep the legacy uppercase rendering ("und" → "UND").
String? resolveTrackLanguageDisplay({String? language, String? languageCode}) {
  // Fork: "und", "Unknown" and the like count as no language at all.
  final code = _unlessUndetermined(cleanTrackMetadataValue(languageCode));
  final lang = _unlessUndetermined(cleanTrackMetadataValue(language));
  if (isMultipleLanguages(code) || isMultipleLanguages(lang)) return t.videoControls.languageMultiple;

  final display = _displayNameIfMapped(code) ?? _displayNameIfMapped(lang);
  if (display != null) return display;

  final fallback = lang ?? code;
  if (fallback == null) return null;
  return _looksLikeLanguageCode(fallback) ? fallback.toUpperCase() : fallback;
}

String? _unlessUndetermined(String? value) => isUndeterminedLanguage(value) ? null : value;

String? _unlessUnknownTitle(String? value) => isUnknownPlaceholderTitle(value) ? null : value;

/// Fork: the language a track goes by for labels and the automatic choice
/// when its tag is missing: its tag, else what its name or file name says,
/// else the language detected from its content.
String? effectiveTrackLanguage({String? language, String? title, String? uri, String? detectedLanguage}) {
  final tagged = _unlessUndetermined(cleanTrackMetadataValue(language));
  if (tagged != null) return tagged;
  return languageFromTrackTitle(_unlessUnknownTitle(cleanTrackMetadataValue(title)))?.code ??
      languageFromFileName(uri) ??
      _unlessUndetermined(detectedLanguage);
}

String? _displayNameIfMapped(String? value) {
  if (value == null) return null;
  final base = value.split(RegExp('[-_]')).first;
  if (LanguageCodes.getLanguageName(base) == null) return null;
  return LanguageCodes.getDisplayName(value.replaceAll('_', '-'));
}

final _languageCodePattern = RegExp(r'^[A-Za-z]{2,3}([-_][A-Za-z0-9]{2,8})?$');

bool _looksLikeLanguageCode(String value) => _languageCodePattern.hasMatch(value);

String? cleanTrackMetadataValue(String? value) {
  if (value == null) return null;
  var cleaned = value.trim();
  if (cleaned.isEmpty) return null;

  final prefixed = RegExp(r'^(?:title|lang|language)\s*=\s*(.*)$', caseSensitive: false).firstMatch(cleaned);
  if (prefixed != null) {
    cleaned = prefixed.group(1)?.trim() ?? '';
  }

  if ((cleaned.startsWith('"') && cleaned.endsWith('"')) || (cleaned.startsWith("'") && cleaned.endsWith("'"))) {
    cleaned = cleaned.substring(1, cleaned.length - 1).trim();
  }

  return cleaned.isEmpty ? null : cleaned;
}

String? cleanSubtitleTitle(String? title, {String? codec}) {
  var cleaned = cleanTrackMetadataValue(title);
  if (cleaned == null) return null;

  final codecAliases = _subtitleCodecAliases(codec);
  if (codecAliases.isEmpty) return cleaned;

  final parts = cleaned.split(RegExp(r'\s+-\s+'));
  while (parts.isNotEmpty && codecAliases.contains(_metadataToken(parts.last))) {
    parts.removeLast();
  }
  cleaned = parts.join(' - ').trim();

  return cleaned.isEmpty ? null : cleaned;
}

Set<String> _subtitleCodecAliases(String? codec) {
  final aliases = <String>{
    'SUBRIP',
    'SRT',
    'WEBVTT',
    'VTT',
    'ASS',
    'SSA',
    'PGS',
    'PGSSUB',
    'HDMV_PGS_SUBTITLE',
    'DVD',
    'DVDSUB',
    'DVD_SUBTITLE',
    'DVB_SUB',
    'DVB_SUBTITLE',
  };
  if (codec != null && codec.isNotEmpty) {
    aliases.add(_metadataToken(codec));
    aliases.add(_metadataToken(CodecUtils.formatSubtitleCodec(codec)));
    aliases.add(_metadataToken(CodecUtils.getSubtitleExtension(codec)));
  }
  return aliases;
}

String _metadataToken(String value) => value.trim().toUpperCase().replaceAll(RegExp(r'[^A-Z0-9]+'), '_');

/// Whether a track title declares the stream forced ("FR Forced [ASS]",
/// "French (Forced)"). Whole-token match, so "unforced" does not qualify.
/// Plex itself treats such streams as forced even when the API flag is false.
bool titleSaysForced(String? value) => _metadataToken(value ?? '').split('_').contains('FORCED');

class TrackLabelBuilder {
  TrackLabelBuilder._();

  static TrackLabel audioLabel({
    String? title,

    /// ISO code guessed from the track's content; used only when the track
    /// itself carries no usable language and marked as detected in the label.
    String? detectedLanguage,
    String? language,
    String? languageCode,
    String? codec,

    /// mpv's `codec-profile`; see [CodecUtils.formatAudioCodec].
    String? codecProfile,
    int? channels,
    String? displayTitle,
    required int index,
  }) {
    final tech = <String>[];
    if (codec != null && codec.isNotEmpty) tech.add(CodecUtils.formatAudioCodec(codec, profile: codecProfile));
    final channelsLabel = CodecUtils.formatAudioChannels(channels);
    if (channelsLabel != null) tech.add(channelsLabel);

    return _compose(
      languageDisplay: resolveTrackLanguageDisplay(language: language, languageCode: languageCode),
      fileLanguage: null,
      detectedLanguage: detectedLanguage,
      title: _unlessUnknownTitle(cleanTrackMetadataValue(title)),
      displayTitle: _unlessUnknownTitle(cleanTrackMetadataValue(displayTitle)),
      rawLanguageValues: [language, languageCode],
      techParts: tech,
      fallbackLabel: (n) => t.audioTracks.track(n: n),
      index: index,
    );
  }

  static TrackLabel subtitleLabel({
    String? title,

    /// See [audioLabel].
    String? detectedLanguage,

    /// External file location; its name may state the language.
    String? uri,
    String? language,
    String? languageCode,
    String? codec,
    bool forced = false,
    String? displayTitle,
    required int index,
  }) {
    final cleanedTitle = _unlessUnknownTitle(cleanSubtitleTitle(title, codec: codec));
    return _compose(
      languageDisplay: resolveTrackLanguageDisplay(language: language, languageCode: languageCode),
      fileLanguage: languageFromFileName(uri),
      detectedLanguage: detectedLanguage,
      title: cleanedTitle,
      displayTitle: _unlessUnknownTitle(cleanSubtitleTitle(displayTitle, codec: codec)),
      rawLanguageValues: [language, languageCode],
      techParts: [if (codec != null && codec.isNotEmpty) CodecUtils.formatSubtitleCodec(codec)],
      fallbackLabel: (n) => t.videoControls.subtitleTrack(n: n),
      index: index,
      forced: forced || titleSaysForced(cleanedTitle),
    );
  }

  /// Primary ladder: language tag → language named in the title → language in
  /// the file name → detected language → title → displayTitle → codec summary
  /// → localized fallback. The title joins the secondary line only when a
  /// language took the primary slot and the title says more than the
  /// language/forced flag already do.
  static TrackLabel _compose({
    required String? languageDisplay,
    required String? fileLanguage,
    required String? detectedLanguage,
    required String? title,
    required String? displayTitle,
    required List<String?> rawLanguageValues,
    required List<String> techParts,
    required String Function(int number) fallbackLabel,
    required int index,
    bool forced = false,
  }) {
    String primary;
    String? secondaryTitle;
    var tech = techParts;
    // Fork: untagged tracks often say their language in the name or file name;
    // only content detection is marked as a guess.
    String? hintedDisplay;
    String? detectedDisplay;
    if (languageDisplay == null) {
      final fromTitle = languageFromTrackTitle(title);
      if (fromTitle != null) {
        hintedDisplay = resolveTrackLanguageDisplay(language: fromTitle.code);
        title = fromTitle.rest.isEmpty ? null : fromTitle.rest;
      } else if (fileLanguage != null) {
        hintedDisplay = resolveTrackLanguageDisplay(language: fileLanguage);
      } else {
        detectedDisplay = resolveTrackLanguageDisplay(language: detectedLanguage);
      }
    }
    final shownLanguage = languageDisplay ?? hintedDisplay ?? detectedDisplay;
    if (shownLanguage != null) {
      primary = shownLanguage;
      if (detectedDisplay != null) tech = [t.videoControls.languageDetected, ...techParts];
      if (title != null &&
          _metadataToken(title) != 'FORCED' &&
          !_restatesLanguage(title, shownLanguage, rawLanguageValues)) {
        secondaryTitle = title;
      }
    } else if (title != null) {
      primary = title;
    } else if (displayTitle != null) {
      primary = displayTitle;
    } else if (techParts.isNotEmpty) {
      // No language and no name: the codec is the most telling part, the
      // track number keeps otherwise identical rows apart.
      primary = techParts.join(' · ');
      tech = [fallbackLabel(index + 1)];
    } else {
      primary = fallbackLabel(index + 1);
    }

    if (forced && !titleSaysForced(primary)) {
      primary = t.videoControls.forcedTrack(label: primary);
    }

    final secondaryParts = [?secondaryTitle, ...tech];
    return TrackLabel(primary, secondaryParts.isEmpty ? null : secondaryParts.join(' · '));
  }

  static bool _restatesLanguage(String title, String languageDisplay, List<String?> rawLanguageValues) {
    final normalized = title.trim().toLowerCase();
    if (normalized == languageDisplay.trim().toLowerCase()) return true;
    for (final raw in rawLanguageValues) {
      final cleaned = cleanTrackMetadataValue(raw);
      if (cleaned != null && normalized == cleaned.toLowerCase()) return true;
    }
    return false;
  }
}
