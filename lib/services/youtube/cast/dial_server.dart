import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/services.dart';

import '../../../utils/app_logger.dart';

/// Fork: lets the YouTube apps on the same network find the cast screen
/// (DIAL, as smart TVs do it): answers their search (SSDP on
/// 239.255.255.250:1900) with a small web server that describes the screen
/// and takes the phone's "launch YouTube" with its pairing code.
class DialServer {
  DialServer({
    required this.uuid,
    required this.friendlyName,
    required this.onLaunch,
    required this.isRunning,
    this.screenData,
  });

  /// This device's DIAL id (stable, so phones recognize it again).
  final String uuid;
  String friendlyName;

  /// A phone asked to connect with [pairingCode]; true when linked.
  final Future<bool> Function(String pairingCode) onLaunch;

  /// Whether the cast screen is ready (the app is "running" to DIAL).
  final bool Function() isRunning;

  /// The screen's details for the phones (screen id, lounge token, device
  /// id), as smart TVs give them: phones on the network then know the
  /// screen without a launch. Null or incomplete: not given (a partial set
  /// makes the phones drop the connection).
  final Map<String, String>? Function()? screenData;

  static const _screenKeys = ['screenId', 'loungeToken', 'deviceId'];

  static const _group = '239.255.255.250';
  static const _ssdpPort = 1900;
  static const _preferredHttpPort = 45901;
  static const _maxBody = 4096;
  static const _searchTargets = [
    'urn:dial-multiscreen-org:service:dial:1',
    'urn:dial-multiscreen-org:device:dial:1',
    'upnp:rootdevice',
  ];
  static const _input = MethodChannel('com.plezy.retrowave/input');

  HttpServer? _http;
  RawDatagramSocket? _udp;
  Timer? _announceTimer;
  final _bootId = DateTime.now().millisecondsSinceEpoch ~/ 1000 % 100000;
  final _random = Random();
  List<InternetAddress> _addresses = const [];
  DateTime _addressesAt = DateTime.fromMillisecondsSinceEpoch(0);
  bool _launching = false;
  final Set<String> _gaveDetails = {};
  final List<DateTime> _launches = [];

  bool get isListening => _udp != null && _http != null;
  int? get httpPort => _http?.port;

  Future<void> start() async {
    if (_http != null) return;
    try {
      _http = await _bindHttp();
      _http!.listen((r) => unawaited(_handle(r)), onError: (Object e) => appLogger.d('YouTube cast: web server error', error: e));
    } catch (e) {
      appLogger.w('YouTube cast: network discovery off (no web server)', error: e);
      return;
    }
    await _setMulticastLock(true);
    try {
      final udp = await RawDatagramSocket.bind(
        InternetAddress.anyIPv4,
        _ssdpPort,
        reuseAddress: true,
        // Not on Windows (no SO_REUSEPORT there; reuseAddress shares it).
        reusePort: !Platform.isWindows,
      );
      _udp = udp;
      await _refreshAddresses(force: true);
      if (await _join(udp) == 0) udp.joinMulticast(InternetAddress(_group));
      udp.listen((event) {
        if (event != RawSocketEvent.read) return;
        Datagram? d;
        while ((d = udp.receive()) != null) {
          _onDatagram(d!);
        }
      });
      _announce(alive: true);
      // Announced again well within the 30-minute lifetime; networks that
      // came up meanwhile (Wi-Fi back) are joined too.
      _announceTimer = Timer.periodic(const Duration(minutes: 5), (_) async {
        final socket = _udp;
        if (socket == null) return;
        await _join(socket);
        await _refreshAddresses(force: true);
        _announce(alive: true);
      });
      appLogger.i('YouTube cast: discoverable on the network (port ${_http!.port})');
    } catch (e) {
      appLogger.w('YouTube cast: network discovery off (SSDP not available)', error: e);
      _udp?.close();
      _udp = null;
    }
  }

  Future<void> stop() async {
    _announceTimer?.cancel();
    _announceTimer = null;
    if (_udp != null) {
      _announce(alive: false);
      // Let the goodbyes leave before the socket closes.
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
    _udp?.close();
    _udp = null;
    await _http?.close(force: true);
    _http = null;
    await _setMulticastLock(false);
  }

  Future<HttpServer> _bindHttp() async {
    try {
      return await HttpServer.bind(InternetAddress.anyIPv4, _preferredHttpPort);
    } catch (_) {
      return HttpServer.bind(InternetAddress.anyIPv4, 0);
    }
  }

  /// Joins the SSDP group on every network; already joined ones throw and
  /// are skipped.
  Future<int> _join(RawDatagramSocket udp) async {
    var joined = 0;
    for (final iface in await _interfaces()) {
      try {
        udp.joinMulticast(InternetAddress(_group), iface);
        joined++;
      } catch (_) {}
    }
    return joined;
  }

  // Android drops multicast on Wi-Fi without this lock (no effect elsewhere).
  Future<void> _setMulticastLock(bool on) async {
    if (!Platform.isAndroid) return;
    try {
      await _input.invokeMethod<void>('castMulticast', {'on': on});
    } catch (e) {
      appLogger.d('YouTube cast: multicast lock', error: e);
    }
  }

  // ---- SSDP ----

  Future<List<NetworkInterface>> _interfaces() async {
    try {
      return await NetworkInterface.list(type: InternetAddressType.IPv4);
    } catch (_) {
      return const [];
    }
  }

  Future<void> _refreshAddresses({bool force = false}) async {
    if (!force && DateTime.now().difference(_addressesAt) < const Duration(seconds: 30)) return;
    _addressesAt = DateTime.now();
    _addresses = [
      for (final iface in await _interfaces())
        for (final a in iface.addresses)
          if (a.type == InternetAddressType.IPv4 && !a.isLoopback) a,
    ];
  }

  /// The own address on the sender's network (most leading bits in common).
  InternetAddress? _addressFor(InternetAddress remote) {
    if (_addresses.isEmpty) return null;
    final r = remote.rawAddress;
    InternetAddress? best;
    var bestBits = -1;
    for (final a in _addresses) {
      final bits = _commonBits(a.rawAddress, r);
      if (bits > bestBits) {
        bestBits = bits;
        best = a;
      }
    }
    return best;
  }

  static int _commonBits(List<int> a, List<int> b) {
    var bits = 0;
    for (var i = 0; i < min(a.length, b.length); i++) {
      final x = a[i] ^ b[i];
      if (x == 0) {
        bits += 8;
        continue;
      }
      var mask = 0x80;
      while (mask > 0 && (x & mask) == 0) {
        bits++;
        mask >>= 1;
      }
      break;
    }
    return bits;
  }

  void _onDatagram(Datagram d) {
    if (d.data.length > 2048) return;
    final String text;
    try {
      text = latin1.decode(d.data);
    } catch (_) {
      return;
    }
    if (!text.startsWith('M-SEARCH')) return;
    final headers = _headers(text);
    if (!(headers['man'] ?? '').contains('ssdp:discover')) return;
    final st = headers['st'] ?? '';
    final List<String> targets;
    if (st == 'ssdp:all') {
      targets = [..._searchTargets, 'uuid:$uuid'];
    } else if (_searchTargets.contains(st) || st == 'uuid:$uuid') {
      targets = [st];
    } else {
      return;
    }
    // A short random wait, as the search asks (MX), so answers spread.
    final mx = int.tryParse(headers['mx'] ?? '') ?? 1;
    final delay = Duration(milliseconds: _random.nextInt(max(1, min(mx, 2)) * 250));
    Timer(delay, () => unawaited(_reply(d.address, d.port, targets)));
  }

  Future<void> _reply(InternetAddress to, int port, List<String> targets) async {
    final udp = _udp;
    final http = _http;
    if (udp == null || http == null) return;
    await _refreshAddresses();
    final own = _addressFor(to);
    if (own == null) return;
    for (final st in targets) {
      final message = [
        'HTTP/1.1 200 OK',
        'CACHE-CONTROL: max-age=1800',
        'DATE: ${HttpDate.format(DateTime.now())}',
        'EXT:',
        'LOCATION: http://${own.address}:${http.port}/ssdp/device-desc.xml',
        'SERVER: $_serverName',
        'ST: $st',
        'USN: ${_usn(st)}',
        'BOOTID.UPNP.ORG: $_bootId',
        'CONFIGID.UPNP.ORG: 1',
        '',
        '',
      ].join('\r\n');
      try {
        udp.send(latin1.encode(message), to, port);
      } catch (e) {
        appLogger.d('YouTube cast: search answer not sent', error: e);
      }
    }
  }

  void _announce({required bool alive}) {
    final udp = _udp;
    final http = _http;
    if (udp == null || http == null) return;
    for (final own in _addresses) {
      for (final nt in [..._searchTargets, 'uuid:$uuid']) {
        final message = [
          'NOTIFY * HTTP/1.1',
          'HOST: $_group:$_ssdpPort',
          if (alive) 'CACHE-CONTROL: max-age=1800',
          if (alive) 'LOCATION: http://${own.address}:${http.port}/ssdp/device-desc.xml',
          'NT: $nt',
          'NTS: ${alive ? 'ssdp:alive' : 'ssdp:byebye'}',
          if (alive) 'SERVER: $_serverName',
          'USN: ${_usn(nt)}',
          'BOOTID.UPNP.ORG: $_bootId',
          'CONFIGID.UPNP.ORG: 1',
          '',
          '',
        ].join('\r\n');
        try {
          udp.send(latin1.encode(message), InternetAddress(_group), _ssdpPort);
        } catch (_) {}
      }
      // One announcement is enough where the system picks the network.
      break;
    }
  }

  String _usn(String st) => st == 'uuid:$uuid' ? st : 'uuid:$uuid::$st';

  static final String _serverName = '${Platform.operatingSystem}/1.0 UPnP/1.1 Plezy/1.0';

  static Map<String, String> _headers(String text) {
    final out = <String, String>{};
    for (final line in const LineSplitter().convert(text).skip(1)) {
      final i = line.indexOf(':');
      if (i <= 0) continue;
      out[line.substring(0, i).trim().toLowerCase()] = line.substring(i + 1).trim();
    }
    return out;
  }

  // ---- Web server ----

  static bool _isLocal(InternetAddress a) {
    if (a.isLoopback || a.isLinkLocal) return true;
    final b = a.rawAddress;
    if (a.type == InternetAddressType.IPv4 && b.length == 4) {
      return b[0] == 10 ||
          (b[0] == 172 && b[1] >= 16 && b[1] < 32) ||
          (b[0] == 192 && b[1] == 168) ||
          (b[0] == 100 && b[1] >= 64 && b[1] < 128);
    }
    // IPv6 unique local (fc00::/7).
    return b.isNotEmpty && (b[0] & 0xFE) == 0xFC;
  }

  Future<void> _handle(HttpRequest request) async {
    final response = request.response;
    try {
      final remote = request.connectionInfo?.remoteAddress;
      if (remote == null || !_isLocal(remote)) {
        response.statusCode = HttpStatus.forbidden;
        return;
      }
      // Some clients join the app URL with an extra slash.
      final path = request.uri.path.replaceAll(RegExp('/+'), '/');
      final base = _baseUrl(request);
      switch ((request.method, path)) {
        case ('GET', '/ssdp/device-desc.xml'):
          response.headers
            ..contentType = ContentType('application', 'xml', charset: 'utf-8')
            ..set('Application-URL', '$base/apps/', preserveHeaderCase: true)
            ..set('Access-Control-Expose-Headers', 'Location, Application-URL', preserveHeaderCase: true);
          response.write(_deviceDescription(base));
        case ('GET', '/apps' || '/apps/'):
          response.statusCode = HttpStatus.noContent;
        case ('GET', '/apps/YouTube'):
          response.headers.contentType = ContentType('application', 'xml', charset: 'utf-8');
          response.write(_appDescription(remote));
        case ('POST', '/apps/YouTube'):
          await _launch(request, response, base);
        case ('DELETE', '/apps/YouTube/run'):
          response.statusCode = HttpStatus.methodNotAllowed;
        case ('POST', '/apps/YouTube/dial_data'):
          response.statusCode = HttpStatus.notImplemented;
        default:
          response.statusCode = HttpStatus.notFound;
      }
    } catch (e) {
      appLogger.d('YouTube cast: web request failed', error: e);
      try {
        response.statusCode = HttpStatus.internalServerError;
      } catch (_) {}
    } finally {
      try {
        await response.close();
      } catch (_) {}
    }
  }

  String _baseUrl(HttpRequest request) {
    final port = _http?.port ?? request.connectionInfo?.localPort;
    var host = request.headers.host;
    if (host == null || host.isEmpty) {
      final remote = request.connectionInfo?.remoteAddress;
      host = remote == null ? null : _addressFor(remote)?.address;
    }
    return 'http://${host ?? '127.0.0.1'}:$port';
  }

  /// [response] is closed by [_handle].
  Future<void> _launch(HttpRequest request, HttpResponse response, String base) async {
    final bytes = <int>[];
    await for (final chunk in request) {
      bytes.addAll(chunk);
      if (bytes.length > _maxBody) {
        response.statusCode = HttpStatus.requestEntityTooLarge;
        return;
      }
    }
    final body = utf8.decode(bytes, allowMalformed: true).trim();
    Map<String, String> data;
    try {
      data = body.isEmpty ? const {} : Uri.splitQueryString(body);
    } catch (_) {
      data = const {};
    }
    final code = (data['pairingCode'] ?? '').trim();
    final theme = data['theme'] ?? 'cl';
    final wasRunning = isRunning();
    if (code.isEmpty) {
      // Only "start the app": it runs already (or is about to).
      response.statusCode = wasRunning ? HttpStatus.ok : HttpStatus.created;
      response.headers.set('Location', '$base/apps/YouTube/run', preserveHeaderCase: true);
      return;
    }
    // This screen is for YouTube, not YouTube Music (theme "m").
    if (theme != 'cl' || code.length > 64) {
      response.statusCode = HttpStatus.badRequest;
      return;
    }
    // Some protection against a flood of requests from the network.
    final now = DateTime.now();
    _launches.removeWhere((t) => now.difference(t) > const Duration(minutes: 1));
    if (_launching || _launches.length >= 10) {
      response.statusCode = HttpStatus.serviceUnavailable;
      return;
    }
    _launches.add(now);
    _launching = true;
    try {
      appLogger.i('YouTube cast: phone on the network connecting (${request.connectionInfo?.remoteAddress.address})');
      final ok = await onLaunch(code).timeout(const Duration(seconds: 20), onTimeout: () => false);
      if (!ok) {
        response.statusCode = HttpStatus.serviceUnavailable;
        return;
      }
      response.statusCode = wasRunning ? HttpStatus.ok : HttpStatus.created;
      response.headers.set('Location', '$base/apps/YouTube/run', preserveHeaderCase: true);
    } finally {
      _launching = false;
    }
  }

  static String _xml(String s) => const HtmlEscape(HtmlEscapeMode.element).convert(s);

  String _deviceDescription(String base) =>
      '''
<?xml version="1.0"?>
<root xmlns="urn:schemas-upnp-org:device-1-0">
  <specVersion><major>1</major><minor>0</minor></specVersion>
  <URLBase>$base</URLBase>
  <device>
    <deviceType>urn:dial-multiscreen-org:device:dial:1</deviceType>
    <friendlyName>${_xml(friendlyName)}</friendlyName>
    <manufacturer>Plezy</manufacturer>
    <modelName>Plezy Retrowave</modelName>
    <UDN>uuid:$uuid</UDN>
    <serviceList>
      <service>
        <serviceType>urn:dial-multiscreen-org:service:dial:1</serviceType>
        <serviceId>urn:dial-multiscreen-org:serviceId:dial</serviceId>
        <controlURL>/ssdp/notfound</controlURL>
        <eventSubURL>/ssdp/notfound</eventSubURL>
        <SCPDURL>/ssdp/notfound</SCPDURL>
      </service>
    </serviceList>
  </device>
</root>
''';

  String _appDescription(InternetAddress remote) {
    final running = isRunning();
    final data = running ? screenData?.call() : null;
    if (data != null && _screenKeys.every((k) => (data[k] ?? '').isNotEmpty)) {
      if (_gaveDetails.add(remote.address)) {
        appLogger.i('YouTube cast: screen details read by a phone on the network (${remote.address})');
      }
      final fields = data.entries
          .where((e) => e.value.isNotEmpty)
          .map((e) => '    <${e.key}>${_xml(e.value)}</${e.key}>')
          .join('\n');
      return '''
<?xml version="1.0" encoding="UTF-8"?>
<service xmlns="urn:dial-multiscreen-org:schemas:dial" dialVer="2.1">
  <name>YouTube</name>
  <options allowStop="false"/>
  <state>running</state>
  <link rel="run" href="run"/>
  <additionalData>
$fields
  </additionalData>
</service>
''';
    }
    return '''
<?xml version="1.0" encoding="UTF-8"?>
<service xmlns="urn:dial-multiscreen-org:schemas:dial" dialVer="1.7">
  <name>YouTube</name>
  <options allowStop="false"/>
  <state>${running ? 'running' : 'stopped'}</state>
  ${running ? '<link rel="run" href="run"/>' : ''}
</service>
''';
  }
}
