import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import '../../../utils/app_logger.dart';

/// Fork: one message on YouTube's cast channel ("lounge"): its running
/// number, its name and its arguments.
class LoungeMessage {
  LoungeMessage(this.aid, this.name, this.args);

  final int aid;
  final String name;
  final List<Object?> args;

  /// The first argument as a map (commands carry their fields in one).
  Map<String, Object?> get payload {
    final first = args.isEmpty ? null : args.first;
    if (first is! Map) return const {};
    return {for (final e in first.entries) '${e.key}': e.value};
  }

  /// A field of [payload] as text ('' when missing).
  String text(String key) {
    final v = payload[key];
    return v == null ? '' : '$v';
  }

  @override
  String toString() => '$name#$aid';
}

/// Fork: a message to send: its name and its fields (all sent as text).
class LoungeOutgoing {
  const LoungeOutgoing(this.name, [this.fields = const {}]);

  final String name;
  final Map<String, String> fields;

  @override
  String toString() => name;
}

/// Fork: splits what the channel sends into messages. The channel sends
/// "length, newline, JSON array" chunks; the arrays are found by their
/// brackets (strings respected), so a length counted differently (UTF-16
/// against code points) can't throw the reading off.
class LoungeChunkParser {
  String _pending = '';

  List<LoungeMessage> feed(String data) {
    _pending += data;
    final out = <LoungeMessage>[];
    var pos = 0;
    while (true) {
      final open = _pending.indexOf('[', pos);
      if (open < 0) {
        _pending = '';
        break;
      }
      final end = _matchingBracket(_pending, open);
      if (end < 0) {
        _pending = _pending.substring(open);
        // A broken stream must not grow without end.
        if (_pending.length > 4 * 1024 * 1024) _pending = '';
        break;
      }
      out.addAll(_decode(_pending.substring(open, end + 1)));
      pos = end + 1;
    }
    return out;
  }

  static int _matchingBracket(String s, int open) {
    var depth = 0;
    var inString = false;
    var escaped = false;
    for (var i = open; i < s.length; i++) {
      final c = s.codeUnitAt(i);
      if (inString) {
        if (escaped) {
          escaped = false;
        } else if (c == 0x5C) {
          escaped = true;
        } else if (c == 0x22) {
          inString = false;
        }
        continue;
      }
      if (c == 0x22) {
        inString = true;
      } else if (c == 0x5B) {
        depth++;
      } else if (c == 0x5D) {
        depth--;
        if (depth == 0) return i;
      }
    }
    return -1;
  }

  static List<LoungeMessage> _decode(String chunk) {
    try {
      final list = jsonDecode(chunk);
      if (list is! List) return const [];
      final out = <LoungeMessage>[];
      for (final entry in list) {
        if (entry is! List || entry.length < 2) continue;
        final aid = entry[0];
        final body = entry[1];
        if (aid is! num || body is! List || body.isEmpty) continue;
        out.add(LoungeMessage(aid.toInt(), '${body.first}', body.sublist(1)));
      }
      return out;
    } catch (e) {
      appLogger.d('YouTube cast: unreadable chunk (${chunk.length} chars)', error: e);
      return const [];
    }
  }
}

/// Fork: the receiver's stored identity (kept on the device, not in backups).
abstract class LoungeIdentity {
  String? get screenId;

  /// The secret YouTube gave with the screen id; required by now on every
  /// call for the screen.
  String? get screenIdSecret;
  Future<void> setScreen(String id, String? secret);

  /// The receiver's own device id on the channel.
  String get deviceId;
}

enum LoungeState { stopped, connecting, online, failed }

/// Fork: the YouTube account the screen connects as (the TV sign-in), so
/// that the phones of the same account know it as theirs.
abstract class LoungeAccount {
  /// A valid access token; null when signed out.
  Future<String?> accessToken();

  /// The account's id on the channel; null when unknown.
  Future<String?> obfuscatedGaiaId();
}

class _TokenExpired implements Exception {
  const _TokenExpired();
}

class _ScreenRejected implements Exception {
  const _ScreenRejected(this.why);

  final String why;

  @override
  String toString() => 'screen not accepted: $why';
}

enum _PollEnd { ended, sessionGone, tokenExpired, rebuild }

/// Fork: Plezy as a cast screen for the YouTube apps (the "lounge" API the
/// YouTube TV apps use; unofficial, the same calls as the open-source
/// yt-cast-receiver): a screen id, a lounge token, and a long-poll channel
/// that brings the phones' commands. Reconnects by itself: a dropped poll is
/// reopened at once, an expired session or token is renewed, and network
/// errors back off (4 s up to a minute).
class LoungeSession {
  LoungeSession({
    required this.identity,
    required this.screenName,
    required this.deviceInfo,
    required this.onMessages,
    required this.capabilities,
    this.onOnline,
    this.account,
    this.screenApp = 'plezy',
  });

  static const _host = 'www.youtube.com';

  final LoungeIdentity identity;
  String screenName;
  final String screenApp;

  /// What the phones see of this screen (brand, model, os).
  final Map<String, Object?> deviceInfo;
  final void Function(List<LoungeMessage> messages) onMessages;

  /// What the screen offers the phones ('dpa': their remote's d-pad).
  final String capabilities;

  /// A new session is up (after a start or a reconnect).
  final VoidCallback? onOnline;

  /// Connects as this account when signed in (an attempt: not documented
  /// by YouTube; without it when YouTube refuses).
  final LoungeAccount? account;

  /// The account's id the session runs with; null without the account.
  String? _gaia;
  bool _accountRefused = false;

  /// Whether the session runs as the signed-in account.
  bool get withAccount => _gaia != null;

  // As YouTube's own TV app when connected as the account.
  String get _app => _gaia != null ? 'lb-v4' : screenApp;

  final state = ValueNotifier<LoungeState>(LoungeState.stopped);
  String? lastError;

  final http.Client _client = http.Client();
  final _random = Random();
  int _generation = 0;
  bool get _running => state.value != LoungeState.stopped;

  String? _token;
  DateTime? _tokenExpiry;
  Timer? _tokenTimer;
  String? _sid;
  String? _gsession;
  int _rid = 0;
  int _aid = 0;
  int _ofs = 0;
  bool _rebuild = false;
  http.Client? _pollClient;
  Timer? _watchdog;

  final List<LoungeOutgoing> _queue = [];
  Timer? _flushTimer;
  bool _sending = false;

  String? get loungeToken => _token;
  String? get screenId => identity.screenId;

  void start() {
    if (_running) return;
    state.value = LoungeState.connecting;
    final gen = ++_generation;
    unawaited(_run(gen));
  }

  /// Ends the channel (the phones are told this screen left).
  Future<void> stop() async {
    if (!_running) return;
    final online = state.value == LoungeState.online && _sid != null;
    if (online) {
      try {
        await _post([const LoungeOutgoing('loungeScreenDisconnected')]).timeout(const Duration(seconds: 2));
      } catch (_) {}
    }
    _generation++;
    state.value = LoungeState.stopped;
    _tokenTimer?.cancel();
    _watchdog?.cancel();
    _flushTimer?.cancel();
    _queue.clear();
    _pollClient?.close();
    _pollClient = null;
    _sid = null;
    _gsession = null;
  }

  /// Renews the session (after a name change, or to recover).
  void restart() {
    if (!_running) return;
    _rebuild = true;
    _pollClient?.close();
  }

  /// The screen id changed (all phones unlinked): the token goes with it.
  void forgetToken() {
    _token = null;
    _tokenExpiry = null;
  }

  bool _alive(int gen) => gen == _generation && _running;

  Future<void> _run(int gen) async {
    var failures = 0;
    while (_alive(gen)) {
      try {
        await _ensureToken();
        if (!_alive(gen)) return;
        await _bind();
        if (!_alive(gen)) return;
        lastError = null;
        state.value = LoungeState.online;
        appLogger.i('YouTube cast: ready as "$screenName"');
        onOnline?.call();
        _scheduleFlush();
        final boundAt = DateTime.now();
        final end = await _pollUntilBroken(gen);
        if (end == _PollEnd.tokenExpired) _token = null;
        // A session that ends right after it began, again and again: wait.
        if (end != _PollEnd.rebuild && DateTime.now().difference(boundAt) < const Duration(seconds: 10)) {
          failures++;
          if (failures >= 3) await _backoff(failures, 'the session keeps ending');
        } else {
          failures = 0;
        }
      } on _TokenExpired {
        _token = null;
        failures++;
        if (failures >= 2) await _backoff(failures, 'the token was not accepted');
      } catch (e) {
        if (!_alive(gen)) return;
        failures++;
        lastError = '$e';
        if (failures >= 2) state.value = LoungeState.failed;
        await _backoff(failures, e);
      }
    }
  }

  Future<void> _backoff(int failures, Object why) async {
    final wait = Duration(seconds: min(60, 2 << min(failures, 5)));
    appLogger.w('YouTube cast: connection failed ($failures), again in ${wait.inSeconds} s', error: why);
    await Future<void>.delayed(wait);
  }

  // ---- Screen id and token ----

  Future<void> _ensureToken() async {
    final expiry = _tokenExpiry;
    if (_token != null && expiry != null && expiry.isAfter(DateTime.now().add(const Duration(hours: 1)))) return;
    // A screen from before the secrets (YouTube refuses those now): a new one.
    final stored = identity.screenIdSecret == null ? null : identity.screenId;
    var id = stored != null ? (id: stored, secret: identity.screenIdSecret) : await _newScreenId();
    Map<String, Object?> screen;
    try {
      screen = await _tokenFor(id.id);
    } on _ScreenRejected catch (e) {
      // A stored id YouTube no longer knows (not a network error): a new
      // one; phones linked with the TV code link again.
      if (stored == null) rethrow;
      appLogger.w('YouTube cast: stored screen not accepted, using a new one', error: e);
      id = await _newScreenId();
      screen = await _tokenFor(id.id);
    }
    if (identity.screenId != id.id || identity.screenIdSecret != id.secret) {
      await identity.setScreen(id.id, id.secret);
    }
    _token = '${screen['loungeToken']}';
    final expiration = (screen['expiration'] as num?)?.toInt();
    _tokenExpiry = expiration != null
        ? DateTime.fromMillisecondsSinceEpoch(expiration)
        : DateTime.now().add(const Duration(days: 13));
    final refreshMs = (screen['refreshIntervalInMillis'] as num?)?.toInt() ?? 0;
    var refresh = refreshMs > 0 ? Duration(milliseconds: refreshMs) : _tokenExpiry!.difference(DateTime.now());
    // Timers that far out are clamped; a day at most, the token is good
    // for longer anyway.
    if (refresh > const Duration(days: 1)) refresh = const Duration(days: 1);
    if (refresh < const Duration(minutes: 5)) refresh = const Duration(minutes: 5);
    _tokenTimer?.cancel();
    _tokenTimer = Timer(refresh, () {
      final expiry = _tokenExpiry;
      if (expiry != null && expiry.isAfter(DateTime.now().add(const Duration(days: 2)))) {
        // Still good for days: look again tomorrow.
        _tokenTimer = Timer(const Duration(days: 1), _renewToken);
        return;
      }
      _renewToken();
    });
  }

  void _renewToken() {
    _token = null;
    restart();
  }

  /// A new screen: its id and its secret (the answer is JSON with both;
  /// a bare id, as it was before, still works).
  Future<({String id, String? secret})> _newScreenId() async {
    final r = await _client
        .get(Uri.https(_host, '/api/lounge/pairing/generate_screen_id', {'enable_screen_id_secret_generation': 'true'}))
        .timeout(_requestTimeout);
    final body = r.body.trim();
    if (r.statusCode != 200 || body.isEmpty) throw http.ClientException('screen id: HTTP ${r.statusCode}');
    String? id;
    String? secret;
    if (body.startsWith('{')) {
      final json = jsonDecode(body);
      if (json is Map) {
        id = json['screenId']?.toString();
        secret = json['screenIdSecret']?.toString();
      }
    } else if (body.length <= 200 && !body.contains(RegExp(r'\s'))) {
      id = body;
    }
    if (id == null || id.isEmpty) throw http.ClientException('screen id: none in the answer');
    appLogger.i('YouTube cast: new screen id${secret == null ? ' (without a secret)' : ''}');
    return (id: id, secret: secret == null || secret.isEmpty ? null : secret);
  }

  /// The screen's secret for a call (none for a screen without one).
  Map<String, String> _secret() {
    final secret = identity.screenIdSecret;
    if (secret == null) return const {};
    return {'screenIdSecret': secret, 'enforce_screen_id_secret_validation': 'true'};
  }

  Future<Map<String, Object?>> _tokenFor(String screenId) async {
    final r = await _client
        .post(Uri.https(_host, '/api/lounge/pairing/get_lounge_token_batch'), body: {'screen_ids': screenId})
        .timeout(_requestTimeout);
    if (r.statusCode >= 400 && r.statusCode < 500) throw _ScreenRejected('HTTP ${r.statusCode}');
    if (r.statusCode != 200) throw http.ClientException('lounge token: HTTP ${r.statusCode}');
    final json = jsonDecode(r.body);
    final screens = json is Map ? json['screens'] : null;
    final first = screens is List && screens.isNotEmpty ? screens.first : null;
    if (first is! Map || first['loungeToken'] == null) throw const _ScreenRejected('no token in the answer');
    return {for (final e in first.entries) '${e.key}': e.value};
  }

  static const _requestTimeout = Duration(seconds: 20);

  static bool _probed = false;

  /// Fork: looks once at what the lounge tells about this screen, with and
  /// without the account's sign-in (to find what marks a screen as signed in
  /// for the phones' companion connection). Only logged: field names, and
  /// values that are flags, numbers or short words.
  Future<void> _probeScreenRecord() async {
    final id = identity.screenId;
    final token = _token;
    if (id == null || token == null) return;
    try {
      final auth = await _authHeaders();
      for (final signedIn in [false, true]) {
        final headers = signedIn ? auth : const <String, String>{};
        final batch = await _client
            .post(
              Uri.https(_host, '/api/lounge/pairing/get_lounge_token_batch'),
              headers: headers,
              body: {'screen_ids': id, ..._secret()},
            )
            .timeout(_requestTimeout);
        final availability = await _client
            .post(
              Uri.https(_host, '/api/lounge/pairing/get_screen_availability'),
              headers: headers,
              body: {'lounge_token': token},
            )
            .timeout(_requestTimeout);
        final who = signedIn ? 'with' : 'without';
        appLogger.i(
          'YouTube cast: screen record ($who the account): HTTP ${batch.statusCode} ${_outline(batch.body)}',
        );
        appLogger.i(
          'YouTube cast: screen availability ($who the account): '
          'HTTP ${availability.statusCode} ${_outline(availability.body)}',
        );
      }
    } catch (e) {
      appLogger.d('YouTube cast: screen record failed', error: e);
    }
  }

  /// A JSON answer's shape for the log: names, flags, numbers and short
  /// words; other text only by its length (no ids or tokens).
  static String _outline(String body) {
    Object? json;
    try {
      json = jsonDecode(body);
    } catch (_) {
      return '(not JSON, ${body.length} characters)';
    }
    String walk(Object? v, int depth) {
      if (v is Map) {
        if (depth > 3) return '{...}';
        return '{${v.entries.map((e) => '${e.key}: ${walk(e.value, depth + 1)}').join(', ')}}';
      }
      if (v is List) {
        if (v.isEmpty) return '[]';
        return '[${walk(v.first, depth + 1)}${v.length > 1 ? ', +${v.length - 1}' : ''}]';
      }
      if (v is bool || v is num || v == null) return '$v';
      final text = '$v';
      final word = text.length <= 16 && RegExp(r'^[A-Za-z_ ]+$').hasMatch(text);
      return word ? '"$text"' : '(text ${text.length})';
    }

    final out = walk(json, 0);
    return out.length > 1500 ? '${out.substring(0, 1500)}...' : out;
  }

  // ---- Channel ----

  String _zx() {
    const chars = 'abcdefghijklmnopqrstuvwxyz0123456789';
    return String.fromCharCodes(List.generate(12, (_) => chars.codeUnitAt(_random.nextInt(chars.length))));
  }

  Map<String, String> _common() => {
    'device': 'LOUNGE_SCREEN',
    'id': identity.deviceId,
    'obfuscatedGaiaId': _gaia ?? '',
    'name': screenName,
    'app': _app,
    'theme': 'cl',
    'capabilities': capabilities,
    'cst': 'm',
    'mdxVersion': '2',
    'loungeIdToken': _token ?? '',
    'VER': '8',
    'v': '2',
    'zx': _zx(),
    't': '1',
    ..._secret(),
  };

  Uri _bindUri(Map<String, String> params) => Uri.https(_host, '/api/lounge/bc/bind', params);

  /// The account's sign-in on the channel's requests (none without it).
  Future<Map<String, String>> _authHeaders() async {
    if (_gaia == null) return const {};
    final token = await account?.accessToken();
    return token == null ? const {} : {'Authorization': 'Bearer $token'};
  }

  /// Takes the account for the next session, when signed in and not refused.
  Future<void> _takeAccount() async {
    _gaia = null;
    final source = account;
    if (source == null || _accountRefused) return;
    try {
      final token = await source.accessToken();
      if (token == null) return;
      final gaia = await source.obfuscatedGaiaId();
      if (gaia == null || gaia.isEmpty) {
        appLogger.d('YouTube cast: account id unknown, screen without the account');
        return;
      }
      _gaia = gaia;
    } catch (e) {
      appLogger.d('YouTube cast: account not available', error: e);
    }
  }

  /// A new session: the channel names it (SID, gsessionid) and sends the
  /// lounge's state (which phones are there).
  Future<void> _bind() async {
    _sid = null;
    _gsession = null;
    _ofs = 0;
    _aid = 0;
    _rebuild = false;
    _rid = 41000 + _random.nextInt(9000);
    await _takeAccount();
    final uri = _bindUri({..._common(), 'deviceInfo': jsonEncode(deviceInfo), 'RID': '${_rid++}', 'CVER': '1'});
    final r = await _client
        .post(uri, headers: await _authHeaders(), body: {'count': '0'})
        .timeout(_requestTimeout);
    final code = r.statusCode;
    if (_gaia != null && (code == 400 || code == 401 || code == 403)) {
      // Maybe the channel doesn't take the account: once more without it.
      _accountRefused = true;
      try {
        await _bind();
      } catch (_) {
        // Fails without the account too: not the account's doing.
        _accountRefused = false;
        rethrow;
      }
      appLogger.i('YouTube cast: session as the account refused (HTTP $code), on without the account');
      return;
    }
    if (_gaia != null) {
      appLogger.i('YouTube cast: session as the signed-in account');
      if (!_probed) {
        _probed = true;
        unawaited(_probeScreenRecord());
      }
    }
    if (r.statusCode == 401) throw const _TokenExpired();
    if (r.statusCode != 200) {
      final text = r.body.replaceAll(RegExp(r'\s+'), ' ').trim();
      throw http.ClientException(
        'session: HTTP ${r.statusCode}${text.isEmpty ? '' : ': ${text.length > 200 ? text.substring(0, 200) : text}'}',
      );
    }
    _handle(LoungeChunkParser().feed(r.body));
    if (_sid == null || _gsession == null) throw http.ClientException('session: no session id in answer');
  }

  Future<_PollEnd> _pollUntilBroken(int gen) async {
    var quickEnds = 0;
    while (_alive(gen)) {
      if (_rebuild) return _PollEnd.rebuild;
      final opened = DateTime.now();
      final end = await _pollOnce();
      if (!_alive(gen)) return _PollEnd.ended;
      if (end != _PollEnd.ended) {
        appLogger.d('YouTube cast: channel ${end.name}, renewing the session');
        return end;
      }
      // A poll that ends right away again and again: slow down.
      if (DateTime.now().difference(opened) < const Duration(seconds: 2)) {
        quickEnds++;
        if (quickEnds >= 5) {
          await Future<void>.delayed(Duration(seconds: min(30, quickEnds)));
          if (quickEnds >= 10) throw http.ClientException('channel keeps closing');
        }
      } else {
        quickEnds = 0;
      }
    }
    return _PollEnd.ended;
  }

  /// One long poll: the channel keeps it open and streams messages until it
  /// ends it (every few minutes) or the connection drops.
  Future<_PollEnd> _pollOnce() async {
    final client = http.Client();
    _pollClient = client;
    try {
      final uri = _bindUri({
        ..._common(),
        'RID': 'rpc',
        'SID': _sid ?? '',
        'CI': '0',
        'AID': '$_aid',
        'gsessionid': _gsession ?? '',
        'TYPE': 'xmlhttp',
      });
      final request = http.Request('GET', uri)..headers.addAll(await _authHeaders());
      final response = await client.send(request).timeout(_requestTimeout);
      final code = response.statusCode;
      if (code == 401) return _PollEnd.tokenExpired;
      if (code == 400 || code == 404 || code == 410) {
        unawaited(response.stream.drain<void>().catchError((_) {}));
        return _PollEnd.sessionGone;
      }
      if (code != 200) throw http.ClientException('channel: HTTP $code');
      final parser = LoungeChunkParser();
      final done = Completer<void>();
      void arm() {
        _watchdog?.cancel();
        // Silence for this long means a dead connection (the channel sends
        // something every few minutes at least).
        _watchdog = Timer(const Duration(minutes: 5), client.close);
      }

      arm();
      final sub = response.stream
          .transform(utf8.decoder)
          .listen(
            (text) {
              arm();
              _handle(parser.feed(text));
            },
            onError: (Object e) {
              if (!done.isCompleted) done.complete();
            },
            onDone: () {
              if (!done.isCompleted) done.complete();
            },
            cancelOnError: true,
          );
      await done.future;
      await sub.cancel();
      return _rebuild ? _PollEnd.rebuild : _PollEnd.ended;
    } on Exception {
      // Closed on purpose for a new session: no error.
      if (_rebuild) return _PollEnd.rebuild;
      rethrow;
    } finally {
      _watchdog?.cancel();
      if (identical(_pollClient, client)) _pollClient = null;
      client.close();
    }
  }

  void _handle(List<LoungeMessage> messages) {
    if (messages.isEmpty) return;
    final forward = <LoungeMessage>[];
    for (final m in messages) {
      if (m.aid > _aid) _aid = m.aid;
      switch (m.name) {
        case 'c':
          if (m.args.isNotEmpty) _sid = '${m.args.first}';
        case 'S':
          if (m.args.isNotEmpty) _gsession = '${m.args.first}';
        case 'noop':
          break;
        default:
          forward.add(m);
      }
    }
    if (forward.isEmpty) return;
    try {
      onMessages(forward);
    } catch (e, st) {
      appLogger.w('YouTube cast: message handling failed', error: e, stackTrace: st);
    }
  }

  // ---- Sending ----

  /// Sends [messages] in order (bundled with others sent right after).
  void send(List<LoungeOutgoing> messages) {
    if (!_running || messages.isEmpty) return;
    _queue.addAll(messages);
    // Nobody reads a backlog of states: keep the latest.
    if (_queue.length > 40) _queue.removeRange(0, _queue.length - 40);
    _scheduleFlush();
  }

  void _scheduleFlush() {
    if (_flushTimer?.isActive ?? false) return;
    _flushTimer = Timer(const Duration(milliseconds: 80), () => unawaited(_flush()));
  }

  Future<void> _flush() async {
    if (_sending || _queue.isEmpty || state.value != LoungeState.online || _sid == null) return;
    _sending = true;
    final batch = List<LoungeOutgoing>.of(_queue);
    _queue.clear();
    try {
      final code = await _post(batch);
      if (code == 400 || code == 404 || code == 410) {
        // The session ended under us: sent again on the new one.
        _queue.insertAll(0, batch);
        restart();
      } else if (code == 401) {
        _queue.insertAll(0, batch);
        _renewToken();
      } else if (code != 200) {
        appLogger.d('YouTube cast: sending ${batch.join(', ')}: HTTP $code');
      }
    } catch (e) {
      appLogger.d('YouTube cast: sending ${batch.join(', ')} failed', error: e);
    } finally {
      _sending = false;
      if (_queue.isNotEmpty && state.value == LoungeState.online) _scheduleFlush();
    }
  }

  Future<int> _post(List<LoungeOutgoing> batch) async {
    final uri = _bindUri({
      ..._common(),
      'deviceInfo': jsonEncode(deviceInfo),
      'SID': _sid ?? '',
      'RID': '${_rid++}',
      'AID': '$_aid',
      'gsessionid': _gsession ?? '',
    });
    final body = <String, String>{'count': '${batch.length}', 'ofs': '$_ofs'};
    for (var i = 0; i < batch.length; i++) {
      body['req${i}__sc'] = batch[i].name;
      for (final e in batch[i].fields.entries) {
        body['req${i}_${e.key}'] = e.value;
      }
    }
    final r = await _client.post(uri, headers: await _authHeaders(), body: body).timeout(_requestTimeout);
    if (r.statusCode == 200) _ofs += batch.length;
    return r.statusCode;
  }

  // ---- Linking ----

  /// The code to type into the YouTube app (Settings > Watch on TV > Link
  /// with TV code); good for a few minutes. Null while not connected.
  Future<String?> pairingCode() async {
    final token = _token;
    final screenId = identity.screenId;
    if (token == null || screenId == null) return null;
    final r = await _client
        .post(
          Uri.https(_host, '/api/lounge/pairing/get_pairing_code', {'ctx': 'pair'}),
          body: {
            'access_type': 'permanent',
            'app': _app,
            'lounge_token': token,
            'screen_id': screenId,
            ..._secret(),
            'screen_name': screenName,
            'device_id': identity.deviceId,
            'qr': '1',
          },
        )
        .timeout(_requestTimeout);
    final code = r.body.trim();
    if (r.statusCode != 200 || !RegExp(r'^\d{6,16}$').hasMatch(code)) {
      appLogger.w('YouTube cast: no pairing code (HTTP ${r.statusCode})');
      return null;
    }
    return code;
  }

  /// A phone found this screen on the network (DIAL) and sent its code.
  Future<bool> registerPairingCode(String code) async {
    final screenId = identity.screenId;
    if (screenId == null) return false;
    final r = await _client
        .post(
          Uri.https(_host, '/api/lounge/pairing/register_pairing_code'),
          body: {
            'access_type': 'permanent',
            'app': _app,
            'pairing_code': code,
            'screen_id': screenId,
            ..._secret(),
            'screen_name': screenName,
            'device_id': identity.deviceId,
          },
        )
        .timeout(_requestTimeout);
    if (r.statusCode != 200) appLogger.w('YouTube cast: phone on the network not linked (HTTP ${r.statusCode})');
    return r.statusCode == 200;
  }
}
