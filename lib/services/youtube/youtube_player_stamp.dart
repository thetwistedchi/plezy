import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import '../../utils/app_logger.dart';

/// Fork: the "signature timestamp" of YouTube's current player. Since 2026
/// YouTube answers the TV app's player request with "The page needs to be
/// reloaded" when it doesn't name the player the app would be running.
///
/// It is a number in the player's script. The TV player's has eight digits:
/// the usual five and `001`.
abstract final class YouTubePlayerStamp {
  static const _kStamp = 'youtube_player_stamp';
  static const _timeout = Duration(seconds: 30);

  /// How long a stamp is used without asking which player is current. A
  /// refused request ([read] with renew) asks earlier.
  static const _keep = Duration(hours: 24);
  static const _keepWhenRefused = Duration(minutes: 10);

  static Future<int?>? _running;

  /// The stamp, or null when it can't be read (then the request goes out
  /// without one).
  static Future<int?> read(http.Client client, {bool renew = false}) =>
      _running ??= _read(client, renew: renew).whenComplete(() => _running = null);

  static Future<int?> _read(http.Client client, {required bool renew}) async {
    final prefs = await SharedPreferences.getInstance();
    // "player id|stamp|when it was checked (ms)"
    final kept = prefs.getString(_kStamp)?.split('|') ?? const [];
    final keptStamp = kept.length == 3 ? int.tryParse(kept[1]) : null;
    if (keptStamp != null) {
      final age = DateTime.now().difference(DateTime.fromMillisecondsSinceEpoch(int.tryParse(kept[2]) ?? 0));
      if (!age.isNegative && age < (renew ? _keepWhenRefused : _keep)) return keptStamp;
    }
    try {
      final page = await client.get(Uri.parse('https://www.youtube.com/iframe_api')).timeout(_timeout);
      final id = playerIdIn(page.body);
      if (id == null) {
        appLogger.w('YouTube player stamp: no player named (HTTP ${page.statusCode})');
        return keptStamp;
      }
      // The script is large; a player that is known already isn't read again.
      final stamp = id == kept.firstOrNull && keptStamp != null ? keptStamp : await _stampOf(client, id);
      if (stamp == null) {
        appLogger.w('YouTube player stamp: none in player $id');
        return keptStamp;
      }
      if (stamp != keptStamp) appLogger.i('YouTube player stamp: $stamp (player $id)');
      await prefs.setString(_kStamp, '$id|$stamp|${DateTime.now().millisecondsSinceEpoch}');
      return stamp;
    } catch (e) {
      appLogger.w('YouTube player stamp not read', error: e);
      return keptStamp;
    }
  }

  static Future<int?> _stampOf(http.Client client, String id) async {
    // The TV player's own script, else the web player's of the same version.
    for (final path in const ['tv-player-ias-tcl.vflset/tv-player-ias-tcl.js', 'player_ias.vflset/en_US/base.js']) {
      final request = http.Request('GET', Uri.parse('https://www.youtube.com/s/player/$id/$path'));
      final response = await client.send(request).timeout(_timeout);
      if (response.statusCode != 200) {
        await response.stream.listen((_) {}).cancel();
        continue;
      }
      // Only as far as needed: the script has a few megabytes.
      var tail = '';
      await for (final chunk in response.stream.timeout(_timeout)) {
        final text = tail + latin1.decode(chunk);
        final stamp = stampIn(text);
        if (stamp != null) return stamp;
        tail = text.length > 64 ? text.substring(text.length - 64) : text;
      }
    }
    return null;
  }

  /// The version of the player [page] loads.
  static String? playerIdIn(String page) =>
      RegExp(r'/s/player/([\w-]{8,})/').firstMatch(page.replaceAll(r'\/', '/'))?.group(1);

  /// The stamp in (a piece of) a player's script, as the TV player has it.
  static int? stampIn(String script) {
    final digits = RegExp(r'(?:signatureTimestamp|sts)\s*:\s*(\d{8}|\d{5})\D').firstMatch(script)?.group(1);
    if (digits == null) return null;
    return int.parse(digits.length == 8 ? digits : '${digits}001');
  }
}
