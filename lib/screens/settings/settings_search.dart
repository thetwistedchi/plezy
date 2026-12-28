import 'package:flutter/material.dart';

import '../../i18n/retro_strings.dart';
import '../../i18n/strings.g.dart';
import '../../services/browser/browser_native.dart';
import '../browser/browser_settings_screen.dart';
import '../youtube/youtube_strings.dart';
import 'appearance_settings_screen.dart';
import 'audio_player_settings_screen.dart';
import 'general_settings_screen.dart';
import 'playback_settings_screen.dart';
import 'services_settings_screen.dart';

part 'settings_search_index.g.dart';

/// Fork: the settings pages the search box looks through.
enum SettingsSearchScreen {
  general,
  appearance,
  playback,
  audio,
  services,
  browser;

  String get label => switch (this) {
    general => t.settings.general,
    appearance => t.settings.appearance,
    playback => t.settings.videoPlayback,
    audio => RetroStrings.audioSettings,
    services => t.settings.services,
    browser => RetroStrings.browserSettings,
  };

  bool get available => this != browser || BrowserNative.isSupported;

  Widget build() => switch (this) {
    general => const GeneralSettingsScreen(),
    appearance => const AppearanceSettingsScreen(),
    playback => const PlaybackSettingsScreen(),
    audio => const AudioPlayerSettingsScreen(),
    services => const ServicesSettingsScreen(),
    browser => const BrowserSettingsScreen(),
  };
}

/// One setting: its page, name and description (read in the current
/// language when searched).
class SettingsSearchEntry {
  const SettingsSearchEntry(this.screen, this._title, this._subtitle);

  final SettingsSearchScreen screen;
  final String Function() _title;
  final String Function()? _subtitle;

  String get title => _title();
  String? get subtitle => _subtitle?.call();
}

/// Fork: finds settings by words of their name, description or page.
/// Every word of [query] must appear; name matches come first.
abstract final class SettingsSearch {
  static List<SettingsSearchEntry> find(String query) {
    final words = _fold(query).split(RegExp(r'\s+')).where((w) => w.isNotEmpty).toList();
    if (words.isEmpty) return const [];
    final scored = <(int, SettingsSearchEntry)>[];
    final seen = <String>{};
    for (final e in _generatedEntries) {
      if (!e.screen.available) continue;
      final title = _fold(e.title);
      final text = '$title ${_fold(e.subtitle ?? '')} ${_fold(e.screen.label)}';
      if (!words.every(text.contains)) continue;
      // The same setting listed twice (a page header and its tile).
      if (!seen.add('${e.screen.name}|$title')) continue;
      final score = words.every(title.contains) ? (title.startsWith(words.first) ? 0 : 1) : 2;
      scored.add((score, e));
    }
    scored.sort((a, b) => a.$1.compareTo(b.$1));
    return [for (final (_, e) in scored) e];
  }

  /// Lower case, umlauts and accents folded ("Ü" finds "u", "ue" too).
  static String _fold(String text) {
    var s = text.toLowerCase();
    const map = {
      'ä': 'a',
      'ö': 'o',
      'ü': 'u',
      'ß': 'ss',
      'é': 'e',
      'è': 'e',
      'á': 'a',
      'à': 'a',
      'ó': 'o',
      'í': 'i',
      'ñ': 'n',
    };
    map.forEach((from, to) => s = s.replaceAll(from, to));
    return s.replaceAll('ae', 'a').replaceAll('oe', 'o').replaceAll('ue', 'u');
  }
}
