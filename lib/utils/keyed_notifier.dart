import 'dart:async';

import 'package:flutter/foundation.dart';

/// Fork: a [ChangeNotifier] for caches shown on many posters at once. It
/// bundles changes (one notification per [bundle] at most) and remembers
/// which keys changed, so [listenableFor] wakes only the widgets whose key
/// was among them instead of every poster on screen.
mixin KeyedNotifier on ChangeNotifier {
  Set<String>? _pendingKeys = <String>{};
  Set<String>? _lastKeys;
  Timer? _bundleTimer;
  final Map<String, Map<VoidCallback, VoidCallback>> _filtered = {};

  Duration get bundle => const Duration(milliseconds: 300);

  /// [key] changed (notified with the next bundle).
  void markChanged(String key) {
    _pendingKeys?.add(key);
    _schedule();
  }

  /// Everything may have changed (e.g. the cache was loaded).
  void markAllChanged() {
    _pendingKeys = null;
    _schedule();
  }

  void _schedule() {
    _bundleTimer ??= Timer(bundle, () {
      _bundleTimer = null;
      _lastKeys = _pendingKeys;
      _pendingKeys = <String>{};
      notifyListeners();
    });
  }

  /// A [Listenable] that fires only when [key] was in the bundle.
  Listenable listenableFor(String key) => _KeyListenable(this, key);

  bool _concerns(String key) {
    final keys = _lastKeys;
    return keys == null || keys.contains(key);
  }

  @override
  void dispose() {
    _bundleTimer?.cancel();
    super.dispose();
  }
}

class _KeyListenable implements Listenable {
  const _KeyListenable(this._owner, this._key);

  final KeyedNotifier _owner;
  final String _key;

  @override
  void addListener(VoidCallback listener) {
    void filtered() {
      if (_owner._concerns(_key)) listener();
    }

    // Kept by the owner, so any instance for this key can remove it (a
    // widget may hold a newer, equal instance by then).
    (_owner._filtered[_key] ??= {})[listener] = filtered;
    _owner.addListener(filtered);
  }

  @override
  void removeListener(VoidCallback listener) {
    final forKey = _owner._filtered[_key];
    final filtered = forKey?.remove(listener);
    if (forKey != null && forKey.isEmpty) _owner._filtered.remove(_key);
    if (filtered != null) _owner.removeListener(filtered);
  }

  @override
  bool operator ==(Object other) =>
      other is _KeyListenable && identical(other._owner, _owner) && other._key == _key;

  @override
  int get hashCode => Object.hash(identityHashCode(_owner), _key);
}
