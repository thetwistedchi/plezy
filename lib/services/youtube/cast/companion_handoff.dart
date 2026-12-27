import 'dart:async';
import 'dart:convert';

import '../../../utils/app_logger.dart';

/// Fork: what the phones need to connect to this screen.
class HandoffScreen {
  const HandoffScreen({
    required this.discoveryDeviceId,
    required this.screenId,
    required this.loungeToken,
    required this.brand,
  });

  final String discoveryDeviceId;
  final String screenId;
  final String loungeToken;
  final String brand;
}

/// Fork: tells YouTube that this screen plays for the signed-in account, so
/// the YouTube app on a phone with the same account connects to it when
/// opened (YouTube's "auto connect" hand-off, as its TV app does it:
/// /mdx/handoff). An attempt: the request's details aren't documented. The
/// names YouTube accepts are found from its answers (it names fields it
/// doesn't know) and kept for the app run.
class CompanionHandoff {
  CompanionHandoff({required this.call});

  /// An InnerTube request as the TV app (or the web client), signed in:
  /// status and body (null: signed out or no answer).
  final Future<({int status, String body})?> Function(String endpoint, Map<String, dynamic> body, {bool web}) call;

  static const _autoconnect = 'HANDOFF_FEATURE_TYPE_LR_AUTOCONNECT';

  /// Where the screen goes in the request (the comments' hand-off names it
  /// "lrCommentsData"; this one's name is not known, tried in this order).
  static const _fieldCandidates = ['lrAutoconnectData', 'autoconnectData', 'lrAutoConnectData', 'autoConnectData'];

  // Found once per app run.
  static String? _field;
  static int _candidate = 0;
  static Set<String> _dropped = {};
  static bool _gaveUp = false;
  static bool _checked = false;

  String? _actionId;
  bool _offered = false;
  bool _busy = false;
  DateTime _lastTry = DateTime.fromMillisecondsSinceEpoch(0);

  /// The player's state: a video playing (no phone connected) offers the
  /// screen once; the player closing withdraws the offer.
  void update({required bool playing, required bool open, required bool phoneConnected, HandoffScreen? screen}) {
    if (!open) {
      if (_offered || _actionId != null) unawaited(withdraw());
      return;
    }
    if (!playing || phoneConnected || screen == null || _offered || _busy || _gaveUp) return;
    if (DateTime.now().difference(_lastTry) < const Duration(minutes: 1)) return;
    unawaited(_offer(screen));
  }

  /// The screen stopped (cast off, app closing): the offer is withdrawn.
  Future<void> withdraw() async {
    final id = _actionId;
    _actionId = null;
    _offered = false;
    if (id == null || id.isEmpty) return;
    final r = await call('mdx/handoff', {
      'handoffParams': {
        'actionId': id,
        'callType': 'HANDOFF_CALL_TYPE_MARK_ACTION_STATE',
        'actionType': _autoconnect,
        'actionState': 'HANDOFF_ACTION_STATE_CANCELED',
      },
    });
    appLogger.d('YouTube cast: auto connect offer withdrawn (HTTP ${r?.status})');
  }

  Future<void> _offer(HandoffScreen screen) async {
    _busy = true;
    _lastTry = DateTime.now();
    try {
      // A few tries at most: one per name YouTube doesn't know.
      for (var attempt = 0; attempt < 8 && !_gaveUp; attempt++) {
        final field = _field ?? _fieldCandidates[_candidate];
        final device = <String, String>{
          'discoveryDeviceId': screen.discoveryDeviceId,
          'screenId': screen.screenId,
          'loungeToken': screen.loungeToken,
          'deviceBrand': screen.brand,
        }..removeWhere((k, v) => v.isEmpty || _dropped.contains(k));
        final r = await call('mdx/handoff', {
          'handoffParams': {
            'callType': 'HANDOFF_CALL_TYPE_INITIATE_ACTION',
            'actionType': _autoconnect,
            'featureData': {
              field: {'lrDevice': device},
            },
          },
        });
        if (r == null) return;
        if (r.status == 200) {
          _field = field;
          _offered = true;
          _actionId = _actionIdOf(r.body);
          appLogger.i(
            'YouTube cast: offered to phones with the same account (auto connect via "$field"'
            '${_dropped.isEmpty ? '' : ', without ${_dropped.join(', ')}'}${_actionId == null ? ', no action id' : ''})',
          );
          appLogger.d('YouTube cast: auto connect offer reply: ${_brief(r.body)}');
          if (!_checked) {
            _checked = true;
            unawaited(_check());
          }
          return;
        }
        final message = _errorOf(r.body);
        final unknown = _unknownNames(message);
        if (r.status == 400 && unknown.contains(field) && _field == null) {
          appLogger.d('YouTube cast: auto connect: YouTube doesn\'t know "$field"');
          if (++_candidate >= _fieldCandidates.length) {
            _gaveUp = true;
            appLogger.i('YouTube cast: auto connect not offered (no known place for the screen): $message');
          }
          continue;
        }
        final inDevice = unknown.where((n) => device.containsKey(n)).toSet();
        if (r.status == 400 && inDevice.isNotEmpty) {
          _dropped = {..._dropped, ...inDevice};
          appLogger.d('YouTube cast: auto connect: YouTube doesn\'t know ${inDevice.join(', ')}');
          continue;
        }
        // Another reason: told once, not tried again this app run.
        _gaveUp = true;
        appLogger.i('YouTube cast: auto connect not offered (HTTP ${r.status}, "$field"): $message');
        return;
      }
    } catch (e) {
      appLogger.d('YouTube cast: auto connect offer failed', error: e);
    } finally {
      _busy = false;
    }
  }

  /// Asks YouTube once what a phone opening the app would be told (its
  /// question on opening: pending hand-offs for the account), as the TV app
  /// and as the web client, and logs the answers: whether the offer reaches
  /// the phones.
  Future<void> _check() async {
    await Future<void>.delayed(const Duration(seconds: 3));
    for (final web in [false, true]) {
      try {
        final r = await call('mdx/handoff', {
          'handoffParams': {'callType': 5, 'actionType': 'HANDOFF_FEATURE_TYPE_UNKNOWN'},
        }, web: web);
        appLogger.i(
          'YouTube cast: auto connect check (${web ? 'web' : 'TV'}): '
          '${r == null ? 'no answer' : 'HTTP ${r.status} ${_brief(r.body)}'}',
        );
      } catch (e) {
        appLogger.d('YouTube cast: auto connect check failed', error: e);
      }
    }
  }

  /// A reply for the log: compact, tokens hidden, cut at 1500 characters.
  static String _brief(String body) {
    var text = body.replaceAll(RegExp(r'\s+'), ' ').trim();
    text = text.replaceAllMapped(
      RegExp(r'"([A-Za-z]*[Tt]oken[A-Za-z]*)"\s*:\s*"[^"]*"'),
      (m) => '"${m.group(1)}":"(hidden)"',
    );
    return text.length > 1500 ? '${text.substring(0, 1500)}...' : text;
  }

  static String? _actionIdOf(String body) {
    try {
      final json = jsonDecode(body);
      if (json is! Map) return null;
      final pair = json['actionStatePair'];
      if (pair is! Map) return null;
      final key = pair['actionLookupKey'];
      if (key is! Map) return null;
      final value = key['actionId'];
      return value is String && value.isNotEmpty ? value : null;
    } catch (_) {
      return null;
    }
  }

  static String _errorOf(String body) {
    try {
      final json = jsonDecode(body);
      final error = json is Map ? json['error'] : null;
      final message = error is Map ? error['message'] : null;
      if (message is String) return message.replaceAll(RegExp(r'\s+'), ' ').trim();
    } catch (_) {}
    final text = body.replaceAll(RegExp(r'\s+'), ' ').trim();
    return text.length > 300 ? '${text.substring(0, 300)}...' : text;
  }

  /// The fields YouTube says it doesn't know ('Unknown name "x" at ...').
  static Set<String> _unknownNames(String message) =>
      {for (final m in RegExp(r'Unknown name \\?"([A-Za-z0-9_]+)\\?"').allMatches(message)) m.group(1)!};
}
