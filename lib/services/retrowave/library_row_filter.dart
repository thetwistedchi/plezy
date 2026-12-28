import '../../i18n/retro_strings.dart';
import '../../media/media_hub.dart';
import '../../media/media_kind.dart';
import '../../media/media_library.dart';
import '../settings_service.dart';
import 'audio/audio_settings.dart';

/// Fork: rows of a library's Recommended page that are switched off, per
/// library type (movies, shows, music, podcasts, audiobooks, ...): the
/// server adds many ("More by …", "More in …", "Most played in …"), and one
/// switch covers every row of that kind, whatever artist or month it names.
///
/// Stored as "type|row", a tab, then a title to show in the list.
class LibraryRowFilter {
  LibraryRowFilter._();

  /// The library's type: its kind, and for music libraries what they hold.
  static String typeOf(MediaLibrary library) => library.kind == MediaKind.artist
      ? 'music:${AudioSettings.modeForLibrary(library.serverId, library.id).name}'
      : library.kind.id;

  /// The type of the library a Home row comes from, if known.
  static String? typeForHub(MediaHub hub, List<MediaLibrary> libraries) {
    final library = libraryForHub(hub, libraries);
    return library == null ? null : typeOf(library);
  }

  /// The library a row comes from, if known.
  static MediaLibrary? libraryForHub(MediaHub hub, List<MediaLibrary> libraries) {
    final libraryId = hub.libraryId ?? hub.items.firstOrNull?.libraryId;
    final serverId = hub.serverId ?? hub.items.firstOrNull?.serverId;
    if (libraryId == null || serverId == null) return null;
    return libraries.where((l) => l.id == libraryId && l.serverId == serverId).firstOrNull;
  }

  /// Fork: rows of audiobook, audio drama and podcast libraries say so
  /// instead of "Music" (the server calls every audio library music).
  static MediaHub retitled(MediaHub hub, MediaLibrary? library) {
    if (library == null || library.kind != MediaKind.artist) return hub;
    final mode = AudioSettings.modeForLibrary(library.serverId, library.id);
    if (!mode.isSpoken) return hub;
    final term = RetroStrings.audioRowTerm(mode);
    final title = hub.title
        .replaceAll(RegExp(r'\bMusic\b'), term)
        .replaceAll(RegExp(r'\bmusic\b'), term)
        .replaceAll(RegExp(r'\bMusik\b'), term);
    return title == hub.title ? hub : hub.copyWith(title: title);
  }

  /// The kind of row: its identifier with the numbers (ids, months) left out.
  static String rowOf(MediaHub hub) => (hub.identifier ?? hub.id).replaceAll(RegExp(r'\d+'), '#');

  static List<String> get _raw => SettingsService.instance.read(SettingsService.libraryHiddenRows);

  static String _key(String type, String row) => '$type|$row';

  static bool isHidden(String type, MediaHub hub) {
    final key = _key(type, rowOf(hub));
    return _raw.any((e) => e.split('\t').first == key);
  }

  static Future<void> setHidden(String type, MediaHub hub, bool hidden) {
    final key = _key(type, rowOf(hub));
    return SettingsService.instance.write(SettingsService.libraryHiddenRows, [
      for (final e in _raw)
        if (e.split('\t').first != key) e,
      if (hidden) '$key\t${hub.title}',
    ]);
  }

  /// The hidden rows of [type]: their stored title by row kind.
  static Map<String, String> hiddenOf(String type) => {
    for (final e in _raw)
      if (e.startsWith('$type|'))
        e.split('\t').first.substring(type.length + 1): e.contains('\t') ? e.split('\t')[1] : '',
  };

  static Future<void> unhide(String type, String row) =>
      SettingsService.instance.write(SettingsService.libraryHiddenRows, [
        for (final e in _raw)
          if (e.split('\t').first != _key(type, row)) e,
      ]);
}
