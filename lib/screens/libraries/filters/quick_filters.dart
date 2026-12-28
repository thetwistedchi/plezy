import 'dart:convert';

import 'package:flutter/widgets.dart';
import 'package:material_symbols_icons/symbols.dart';

import '../../../i18n/strings.g.dart';
import '../../../media/library_filter_selection.dart';
import '../../../media/library_query.dart';
import '../../../media/media_filter.dart';
import '../../../services/retrowave/json_store.dart';
import '../../../utils/app_logger.dart';

/// Texts for the fork's library filter additions, English and German. Kept
/// out of the slang files so the fork stays easy to rebase onto upstream.
class FilterStrings {
  FilterStrings._();

  static bool get _de => LocaleSettings.currentLocale == AppLocale.de;
  static String _t(String en, String de) => _de ? de : en;

  static String get showAll => _t('Show all', 'Alle anzeigen');
  static String get unwatched => _t('Unwatched', 'Ungesehen');
  static String get uhd => '4K';
  static String get hdr => 'HDR';
  static String audio(String code) => _t('Audio: $code', 'Ton: $code');
  static String get audioAny => _t('Audio', 'Ton');
  static String get anyLanguage => _t('Any language', 'Alle Sprachen');
  static String get recent => _t('Added recently', 'Neu hinzugefügt');
  static String get saved => _t('Filter sets', 'Filter-Sets');
  static String get quickFilters => _t('Quick filters', 'Schnellfilter');
  static String get activeFilters => _t('Active filters (tap to remove)', 'Aktive Filter (tippen zum Entfernen)');
  static String get more => _t('More', 'Mehr');
  static String get saveCurrent => _t('Save current filters…', 'Aktuelle Filter speichern…');
  static String get deleteSaved => _t('Delete a saved set…', 'Gespeichertes Set löschen…');
  static String deleteNamed(String name) => _t('Delete "$name"', '"$name" löschen');
  static String get homeRows => _t('Show sets on Home…', 'Sets auf der Startseite zeigen…');
  static String get nameTitle => _t('Save filter set', 'Filter-Set speichern');
  static String get nameLabel => _t('Name', 'Name');
  static String get noSaved =>
      _t('No saved sets yet. Pick filters, then save them here.', 'Noch keine Sets. Filter wählen und hier speichern.');
  static String get nothingToSave =>
      _t('Choose a filter or sort first.', 'Erst einen Filter oder eine Sortierung wählen.');
  static String savedAs(String name) => _t('Saved "$name"', '"$name" gespeichert');
  static String get surprise => _t('Surprise me', 'Überrasch mich');
  static String get surpriseEmpty => _t('Nothing matches these filters.', 'Nichts passt zu diesen Filtern.');
  static String removeFilter(String label) => _t('Remove $label', '$label entfernen');
}

enum QuickFilterKind { unwatched, uhd, hdr, audio, recent }

/// One toggle in the quick filter row, resolved against the fields this
/// library's server actually offers. It always maps to a plain clause the
/// regular filter editor can show and edit too.
class QuickFilter {
  final QuickFilterKind kind;
  final MediaFilter field;
  final LibraryFilterOperator op;
  final String value;

  /// Display name of [value] for value-list fields, so the filter summary
  /// can name it instead of counting it.
  final String? valueTitle;
  final String label;

  /// For the audio chooser: every language the library has (value id and
  /// title), the app's language first. Empty for plain toggles.
  final List<({String id, String title})> choices;

  const QuickFilter({
    required this.kind,
    required this.field,
    required this.op,
    required this.value,
    required this.label,
    this.valueTitle,
    this.choices = const [],
  });

  bool get isChooser => choices.isNotEmpty;

  /// The chooser's selected value id, if this field has exactly one.
  String? selectedChoice(List<LibraryFilter> selected) {
    final own = selected.clausesFor(field.filter);
    if (own.length != 1 || own.first.op != LibraryFilterOperator.is_ || own.first.values.length != 1) return null;
    return own.first.values.first;
  }

  /// Chip label: the chosen language, or plain "Audio".
  String labelFor(List<LibraryFilter> selected) {
    if (!isChooser) return label;
    final id = selectedChoice(selected);
    if (id == null) return selected.clausesFor(field.filter).isEmpty ? FilterStrings.audioAny : label;
    final title = choices.where((c) => c.id == id).firstOrNull?.title ?? id;
    return FilterStrings.audio(title);
  }

  /// [selected] with the chooser set to [id] (null clears the field).
  List<LibraryFilter> choose(List<LibraryFilter> selected, String? id) => selected.withField(
    field.filter,
    id == null
        ? const []
        : [
            LibraryFilter(field: field.filter, op: LibraryFilterOperator.is_, values: [id]),
          ],
  );

  IconData get icon => switch (kind) {
    QuickFilterKind.unwatched => Symbols.visibility_off_rounded,
    QuickFilterKind.uhd => Symbols.four_k_rounded,
    QuickFilterKind.hdr => Symbols.hdr_on_rounded,
    QuickFilterKind.audio => Symbols.translate_rounded,
    QuickFilterKind.recent => Symbols.new_releases_rounded,
  };

  bool isActive(List<LibraryFilter> selected) => isChooser
      ? selected.any((c) => c.field == field.filter)
      : selected.any((c) => c.field == field.filter && c.op == op && c.values.contains(value));

  /// [selected] with this toggle flipped. Turning it on replaces whatever
  /// else was set on the same field, since two clauses on one field AND and
  /// would usually match nothing.
  List<LibraryFilter> toggle(List<LibraryFilter> selected) {
    if (!isActive(selected)) {
      return selected.withField(field.filter, [
        LibraryFilter(field: field.filter, op: op, values: [value]),
      ]);
    }
    final remaining = <LibraryFilter>[];
    for (final clause in selected.clausesFor(field.filter)) {
      if (clause.op != op || !clause.values.contains(value)) {
        remaining.add(clause);
        continue;
      }
      final values = clause.values.where((v) => v != value).toList();
      if (values.isNotEmpty) remaining.add(clause.copyWith(values: values));
    }
    return selected.withField(field.filter, remaining);
  }
}

String _bareField(MediaFilter f) => f.filter.split('.').last;

/// First field whose name matches one of [names], preferring fields of the
/// browsed type over cross-type ones (`episode.resolution`).
MediaFilter? _findField(List<MediaFilter> filters, List<String> names, {bool Function(MediaFilter)? where}) {
  MediaFilter? qualified;
  for (final f in filters) {
    if (!names.contains(_bareField(f))) continue;
    if (where != null && !where(f)) continue;
    if (!f.filter.contains('.')) return f;
    qualified ??= f;
  }
  return qualified;
}

/// ISO codes and names a server may use for the app's language.
const Map<String, List<String>> _languageAliases = {
  'de': ['de', 'deu', 'ger', 'german', 'deutsch'],
  'en': ['en', 'eng', 'english'],
  'fr': ['fr', 'fra', 'fre', 'french', 'français', 'francais'],
  'es': ['es', 'spa', 'spanish', 'español', 'espanol'],
  'it': ['it', 'ita', 'italian', 'italiano'],
  'nl': ['nl', 'nld', 'dut', 'dutch', 'nederlands'],
  'pl': ['pl', 'pol', 'polish', 'polski'],
  'pt': ['pt', 'por', 'portuguese', 'português', 'portugues'],
  'ru': ['ru', 'rus', 'russian', 'русский'],
  'sv': ['sv', 'swe', 'swedish', 'svenska'],
  'da': ['da', 'dan', 'danish', 'dansk'],
  'nb': ['nb', 'no', 'nor', 'nob', 'norwegian', 'norsk'],
  'tr': ['tr', 'tur', 'turkish', 'türkçe'],
  'hu': ['hu', 'hun', 'hungarian', 'magyar'],
  'bg': ['bg', 'bul', 'bulgarian'],
  'ja': ['ja', 'jpn', 'japanese', '日本語'],
  'ko': ['ko', 'kor', 'korean', '한국어'],
  'zh': ['zh', 'zho', 'chi', 'chinese', '中文'],
};

/// Builds the quick filters this library supports. Value-list fields need
/// their values to know whether a match exists, so those are fetched through
/// [valuesOf]; a chip whose field or value is missing is left out.
/// Resolved quick filters per library for this session, so reopening a
/// library does not fetch the resolution and language lists again.
final Map<String, List<QuickFilter>> _quickFiltersByLibrary = {};

Future<List<QuickFilter>> resolveQuickFilters(
  List<MediaFilter> filters,
  Future<List<MediaFilterValue>> Function(MediaFilter field) valuesOf, {
  String? cacheKey,
}) async {
  final lang = LocaleSettings.currentLocale.languageCode;
  final key = cacheKey == null ? null : '$cacheKey:$lang:${filters.length}';
  final cached = key == null ? null : _quickFiltersByLibrary[key];
  if (cached != null) return cached;
  final result = await _resolveQuickFilters(filters, valuesOf, lang);
  if (key != null) {
    if (_quickFiltersByLibrary.length > 50) _quickFiltersByLibrary.clear();
    _quickFiltersByLibrary[key] = result;
  }
  return result;
}

Future<List<QuickFilter>> _resolveQuickFilters(
  List<MediaFilter> filters,
  Future<List<MediaFilterValue>> Function(MediaFilter field) valuesOf,
  String lang,
) async {
  final result = <QuickFilter>[];

  final unwatched = _findField(filters, const ['unwatched', 'unwatchedLeaves'], where: (f) => f.isBoolean);
  if (unwatched != null) {
    result.add(
      QuickFilter(
        kind: QuickFilterKind.unwatched,
        field: unwatched,
        op: LibraryFilterOperator.is_,
        value: '1',
        label: FilterStrings.unwatched,
      ),
    );
  }

  Future<MediaFilterValue?> matchValue(MediaFilter field, bool Function(String id, String title) test) async {
    try {
      for (final v in await valuesOf(field)) {
        final id = libraryFilterValueId(v.key, _bareField(field)).toLowerCase();
        if (test(id, v.title.toLowerCase().trim())) return v;
      }
    } catch (e) {
      appLogger.d('Quick filter values for ${field.filter} unavailable', error: e);
    }
    return null;
  }

  final resolution = _findField(filters, const ['resolution'], where: (f) => f.hasValueList);
  if (resolution != null) {
    final v = await matchValue(resolution, (id, title) => id == '4k' || title == '4k' || title.startsWith('4k '));
    if (v != null) {
      result.add(
        QuickFilter(
          kind: QuickFilterKind.uhd,
          field: resolution,
          op: LibraryFilterOperator.is_,
          value: libraryFilterValueId(v.key, _bareField(resolution)),
          valueTitle: v.title,
          label: FilterStrings.uhd,
        ),
      );
    }
  }

  final hdr = _findField(filters, const ['hdr'], where: (f) => f.isBoolean);
  if (hdr != null) {
    result.add(
      QuickFilter(
        kind: QuickFilterKind.hdr,
        field: hdr,
        op: LibraryFilterOperator.is_,
        value: '1',
        label: FilterStrings.hdr,
      ),
    );
  }

  // Audio: a chooser of every language the library has.
  final audio = _findField(filters, const ['audioLanguage'], where: (f) => f.hasValueList);
  if (audio != null) {
    List<MediaFilterValue> values = const [];
    try {
      values = await valuesOf(audio);
    } catch (e) {
      appLogger.d('Quick filter values for ${audio.filter} unavailable', error: e);
    }
    // Fork: the server can list one language under several codes (for
    // example "ger" and "deu"); those merge into one entry matching any of
    // them (a comma means "or" in the filter value).
    final idsByTitle = <String, List<String>>{};
    final titles = <String, String>{};
    for (final v in values) {
      final title = v.title.trim();
      if (title.isEmpty) continue;
      final key = title.toLowerCase();
      titles.putIfAbsent(key, () => title);
      final id = libraryFilterValueId(v.key, _bareField(audio));
      final ids = idsByTitle.putIfAbsent(key, () => []);
      if (!ids.contains(id)) ids.add(id);
    }
    final choices = [for (final entry in idsByTitle.entries) (id: entry.value.join(','), title: titles[entry.key]!)];
    // German first, then English, then the rest alphabetically.
    final german = _languageAliases['de']!;
    final english = _languageAliases['en']!;
    int rank(({String id, String title}) c) {
      final id = c.id.toLowerCase();
      final title = c.title.toLowerCase();
      if (german.contains(id) || german.contains(title)) return 0;
      if (english.contains(id) || english.contains(title)) return 1;
      return 2;
    }

    choices.sort((a, b) {
      final byRank = rank(a) - rank(b);
      return byRank != 0 ? byRank : a.title.toLowerCase().compareTo(b.title.toLowerCase());
    });
    if (choices.isNotEmpty) {
      result.add(
        QuickFilter(
          kind: QuickFilterKind.audio,
          field: audio,
          op: LibraryFilterOperator.is_,
          value: choices.first.id,
          label: FilterStrings.audioAny,
          choices: choices,
        ),
      );
    }
  }

  final added = _findField(filters, const [
    'addedAt',
  ], where: (f) => f.editorKind == FilterEditorKind.date && f.operators.contains(LibraryFilterOperator.atLeast));
  if (added != null) {
    result.add(
      QuickFilter(
        kind: QuickFilterKind.recent,
        field: added,
        op: LibraryFilterOperator.atLeast,
        value: '-30d',
        label: FilterStrings.recent,
      ),
    );
  }

  return result;
}

/// A named filter selection plus sort, saved per library.
class SavedFilterSet {
  final String name;
  final List<LibraryFilter> filters;
  final String? sortKey;
  final bool descending;

  /// Fork: shown as a row on Home.
  final bool onHome;

  const SavedFilterSet({
    required this.name,
    required this.filters,
    this.sortKey,
    this.descending = false,
    this.onHome = false,
  });

  SavedFilterSet withOnHome(bool value) =>
      SavedFilterSet(name: name, filters: filters, sortKey: sortKey, descending: descending, onHome: value);

  Map<String, Object?> toJson() => {
    'name': name,
    'filters': encodeLibraryFilterSelection(filters),
    'sort': ?sortKey,
    'desc': descending,
    if (onHome) 'home': true,
  };

  static SavedFilterSet? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final name = raw['name'];
    if (name is! String || name.isEmpty) return null;
    final filters = raw['filters'];
    return SavedFilterSet(
      name: name,
      filters: filters is String ? decodeLibraryFilterSelection(filters) : const [],
      sortKey: raw['sort'] as String?,
      descending: raw['desc'] == true,
      onHome: raw['home'] == true,
    );
  }
}

/// Saved filter sets, one list per library.
abstract final class SavedFilterSets {
  static String _key(String libraryKey) => 'retro_saved_filter_sets_$libraryKey';

  static Future<List<SavedFilterSet>> load(String libraryKey) async {
    // In a file of its own (moved over from the shared preferences on first
    // read), so saving a set doesn't rewrite every setting.
    final raw = await JsonStore.read(_key(libraryKey));
    if (raw == null || raw.isEmpty) return const [];
    try {
      final decoded = json.decode(raw);
      if (decoded is! List) return const [];
      return decoded.map(SavedFilterSet.fromJson).whereType<SavedFilterSet>().toList();
    } catch (e) {
      appLogger.w('Saved filter sets unreadable for $libraryKey', error: e);
      return const [];
    }
  }

  static Future<void> save(String libraryKey, List<SavedFilterSet> sets) async {
    if (sets.isEmpty) {
      await JsonStore.delete(_key(libraryKey));
      return;
    }
    await JsonStore.write(_key(libraryKey), json.encode(sets.map((s) => s.toJson()).toList()));
  }

  /// Adds [set], replacing one with the same name (case-insensitive; a
  /// replaced set keeps its Home row).
  static Future<void> upsert(String libraryKey, SavedFilterSet set) async {
    final sets = [...await load(libraryKey)];
    final old = sets.where((s) => s.name.toLowerCase() == set.name.toLowerCase()).firstOrNull;
    sets.removeWhere((s) => s.name.toLowerCase() == set.name.toLowerCase());
    sets.add(old?.onHome == true ? set.withOnHome(true) : set);
    await save(libraryKey, sets);
  }

  /// Fork: shows [name] as a Home row, or not.
  static Future<void> setOnHome(String libraryKey, String name, bool onHome) async {
    final sets = [for (final s in await load(libraryKey)) s.name == name ? s.withOnHome(onHome) : s];
    await save(libraryKey, sets);
  }

  static Future<void> remove(String libraryKey, String name) async {
    final sets = [...await load(libraryKey)]..removeWhere((s) => s.name == name);
    await save(libraryKey, sets);
  }
}

/// Fork: "Show all" on a Recently added row. Opens the row's library in
/// Libraries › Browse with the Added recently filter and newest first.
abstract final class LibraryJump {
  /// Set by the main screen: switches to Libraries on that library.
  static void Function(String libraryGlobalKey)? openLibrary;

  static String? _pendingRecent;

  /// Bumps when a jump is requested, so a Browse tab already showing that
  /// library applies it too.
  static final ValueNotifier<int> revision = ValueNotifier(0);

  static bool get canOpen => openLibrary != null;

  static void showRecentlyAdded(String libraryGlobalKey) {
    final open = openLibrary;
    if (open == null) return;
    _pendingRecent = libraryGlobalKey;
    open(libraryGlobalKey);
    revision.value++;
  }

  static bool hasPendingRecent(String libraryGlobalKey) => _pendingRecent == libraryGlobalKey;

  /// Hands the pending request to [libraryGlobalKey]'s Browse tab, once.
  static bool takePendingRecent(String libraryGlobalKey) {
    if (_pendingRecent != libraryGlobalKey) return false;
    _pendingRecent = null;
    return true;
  }
}
