/// Fork: updates of extensions from the Chrome Web Store. The browser engine
/// has none of its own, so Plezy asks the store itself.
library;

/// The store's address for [id]: with [check] an answer about a newer version
/// than [version], else the package. [engine] is the browser's version, as
/// some extensions need a recent one.
Uri extensionStoreUri(String id, {required String engine, String? version, bool check = false}) {
  final x = ['id=$id', if (check && version != null) 'v=$version', 'uc'].join('&');
  return Uri.parse(
    'https://clients2.google.com/service/update2/crx?response=${check ? 'updatecheck' : 'redirect'}'
    '&prodversion=${Uri.encodeQueryComponent(engine)}'
    '&acceptformat=crx2,crx3&x=${Uri.encodeQueryComponent(x)}',
  );
}

/// The version the store offers, from its answer; null when there is none.
String? offeredVersion(String xml) {
  for (final tag in RegExp(r'<updatecheck\b[^>]*>').allMatches(xml)) {
    final text = tag[0]!;
    if (!RegExp(r'''\bstatus=["']ok["']''').hasMatch(text)) continue;
    final version = RegExp(r'''\bversion=["']([0-9]+(?:\.[0-9]+)*)["']''').firstMatch(text)?[1];
    if (version != null) return version;
  }
  return null;
}

/// Whether version [a] is newer than [b] ("1.10" after "1.9").
bool isNewerVersion(String a, String b) {
  List<int> parts(String v) => [for (final p in v.split('.')) int.tryParse(p) ?? 0];
  final x = parts(a);
  final y = parts(b);
  for (var i = 0; i < x.length || i < y.length; i++) {
    final left = i < x.length ? x[i] : 0;
    final right = i < y.length ? y[i] : 0;
    if (left != right) return left > right;
  }
  return false;
}

/// Permissions no browser asks about.
const _silent = {
  'activeTab',
  'alarms',
  'contextMenus',
  'cookies',
  'declarativeNetRequestWithHostAccess',
  'gcm',
  'identity',
  'idle',
  'offscreen',
  'power',
  'scripting',
  'sidePanel',
  'storage',
  'unlimitedStorage',
  'webRequest',
  'webRequestAuthProvider',
};

const _everywhere = {'<all_urls>', '*://*/*', '*://*/'};

bool _isSites(String permission) => permission == '<all_urls>' || permission.contains('://');

Set<String> _permissions(Map<Object?, Object?> manifest) {
  Iterable<String> texts(Object? value) => value is List ? value.whereType<String>() : const [];
  final scripts = manifest['content_scripts'];
  return {
    ...texts(manifest['permissions']),
    ...texts(manifest['host_permissions']),
    if (scripts is List)
      for (final script in scripts.whereType<Map<Object?, Object?>>()) ...texts(script['matches']),
  };
}

/// What [updated] may do that [installed] may not: these need the user's yes
/// before an update, as in other browsers.
List<String> addedPermissions(Map<Object?, Object?> installed, Map<Object?, Object?> updated) {
  final had = _permissions(installed);
  // "https://*/*" also covers every single https site.
  bool allSites(String scheme) =>
      had.any((p) => _everywhere.contains(p) || p == '$scheme://*/*' || p == '$scheme://*/');
  return [
    for (final p in _permissions(updated))
      if (!had.contains(p) && !_silent.contains(p))
        if (!_isSites(p) ||
            !(_everywhere.contains(p) || p.startsWith('*://')
                ? allSites('http') && allSites('https')
                : allSites(p.split('://').first)))
          p,
  ];
}
