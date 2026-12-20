import 'dart:async';
import 'dart:convert';
import 'dart:io';

/// Development-only log forwarding for TVs whose system log is locked.
///
/// Off unless the build passes `--dart-define=REMOTE_LOG_URL=http://<lan-host>:<port>/log`.
/// Lines are already redacted by [LogRedactionManager] before they get here.
/// Batches every 500 ms; drops lines rather than blocking when the host is
/// unreachable.
class RemoteLogSink {
  static const String url = String.fromEnvironment('REMOTE_LOG_URL');
  static bool get enabled => url.isNotEmpty;

  static final List<String> _pending = [];
  static Timer? _timer;
  static HttpClient? _client;

  static void add(String line) {
    if (!enabled) return;
    _pending.add(line);
    if (_pending.length > 2000) _pending.removeRange(0, _pending.length - 2000);
    _timer ??= Timer(const Duration(milliseconds: 500), _flush);
  }

  static Future<void> _flush() async {
    _timer = null;
    if (_pending.isEmpty) return;
    final body = _pending.join('\n');
    _pending.clear();
    try {
      final client = _client ??= (HttpClient()..connectionTimeout = const Duration(seconds: 2));
      final req = await client.postUrl(Uri.parse(url));
      req.headers.contentType = ContentType.text;
      req.add(utf8.encode(body));
      await (await req.close()).drain<void>();
    } catch (_) {
      // Best effort only.
    }
  }
}
