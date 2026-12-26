part of 'peer.dart';

const _network = MethodChannel('musicbox/lan');
const _vault = FlutterSecureStorage();
const _account = 'musicbox.devices.v1';
const _port = 48201;
final _group = InternetAddress('239.255.48.201');
final _fingerprint = RegExp(r'^[a-f0-9]{64}$');
final _token = RegExp(r'^[\w-]{43}=$');
({String origin, String key}) archiveInvite(String code) {
  final link = Uri.tryParse(code.trim());
  if (link == null ||
      link.scheme != 'musicbox-archive' ||
      link.host.isEmpty ||
      link.userInfo.isNotEmpty ||
      link.hasQuery ||
      link.path.isNotEmpty ||
      !RegExp(r'^[\w-]{43}$').hasMatch(link.fragment)) {
    throw const FormatException('Нужен QR-код домашнего архива');
  }
  return (origin: link.replace(scheme: 'https').origin, key: link.fragment);
}

String _secret() {
  final random = Random.secure();
  return base64Url.encode(List.generate(32, (_) => random.nextInt(256)));
}

class Endpoint {
  final String id, name, host;
  final int port;
  final DateTime seen;
  Endpoint(this.id, this.name, this.host, this.port) : seen = DateTime.now();
  String get shortId => id.substring(0, 10).toUpperCase();
  String link(String key) => 'musicbox://$host:$port/$id#$key';
  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    'port': port,
    'host': host,
  };
  static Endpoint parse(Map data, String host) {
    final ip = InternetAddress.tryParse(host);
    if (ip == null ||
        !_lan(ip) ||
        data['id'] is! String ||
        !_fingerprint.hasMatch(data['id']) ||
        data['name'] is! String ||
        (data['name'] as String).length > 64 ||
        data['port'] is! int ||
        data['port'] < 1 ||
        data['port'] > 65535) {
      throw const FormatException('Неверный адрес устройства');
    }
    return Endpoint(data['id'], data['name'], host, data['port']);
  }
}

class _Trust {
  final Endpoint device;
  final String incoming, outgoing;
  _Trust(this.device, this.incoming, this.outgoing);
  Map<String, dynamic> toJson() => {
    ...device.toJson(),
    'in': incoming,
    'out': outgoing,
  };
}

/// Public announcements carry no tokens. Trust comes only from scanning or
/// copying a single-use invitation and confirming the other device's ID.
class DeviceHub extends ChangeNotifier {
  final Archive archive;
  final Future<bool> Function(Endpoint) approve;
  final Future<String?> Function() load;
  final Future<void> Function(String) save;
  DeviceHub(
    this.archive,
    this.approve, {
    Future<String?> Function()? read,
    Future<void> Function(String)? write,
  }) : load = read ?? (() => _vault.read(key: _account)),
       save = write ?? ((v) => _vault.write(key: _account, value: v));
  final _trusted = <String, _Trust>{};
  final nearby = <String, Endpoint>{};
  final archives = <String, DateTime>{};
  Iterable<Endpoint> get trusted =>
      _trusted.values.map((e) => nearby[e.device.id] ?? e.device);
  bool knows(String id) => _trusted.containsKey(id);
  Endpoint? self;
  HttpServer? _server;
  RawDatagramSocket? _udp;
  Timer? _timer;
  bool _closed = false, _pairing = false;
  String? _nonce;
  DateTime _expires = DateTime.now();
  String? warning;
  bool get enabled => self != null;
  bool _started = false;
  String? _key, _cert, _id;
  String get deviceName => 'MusicBox · ${Platform.operatingSystem}';
  Future<void> _persist() => save(
    jsonEncode({
      'key': _key,
      'cert': _cert,
      'id': _id,
      'peers': _trusted.values.toList(),
    }),
  );
  void _changed() {
    if (!_closed) {
      notifyListeners();
    }
  }

  Future<void> start(InternetAddress address, {bool advertise = true}) async {
    if (_started || _closed) {
      return;
    }
    if (!_lan(address)) {
      throw const FormatException('Нужна локальная сеть IPv4');
    }
    _started = true;
    try {
      final saved = await load();
      if (saved == null) {
        final identity = await Isolate.run(_identity);
        _key = identity.key;
        _cert = identity.cert;
        _id = identity.fingerprint;
        _trusted.clear();
        await _persist();
      } else {
        final data = jsonDecode(saved);
        _key = data['key'];
        _cert = data['cert'];
        _id = data['id'];
        _trusted.clear();
        for (final item in data['peers']) {
          final endpoint = Endpoint.parse(item, item['host']);
          _trusted[endpoint.id] = _Trust(endpoint, item['in'], item['out']);
        }
      }
      if (!_started || _closed) {
        return;
      }
      final context = SecurityContext()
        ..useCertificateChainBytes(utf8.encode(_cert!))
        ..usePrivateKeyBytes(utf8.encode(_key!));
      final server = await HttpServer.bindSecure(address, 0, context);
      if (!_started || _closed) {
        await server.close(force: true);
        return;
      }
      _server = server;
      server.idleTimeout = const Duration(seconds: 30);
      server.listen(_serve, onError: (_) {});
      self = Endpoint(_id!, deviceName, address.address, server.port);
      warning = null;
      if (advertise) {
        try {
          await _discover(address);
        } catch (_) {
          warning = 'Поиск в сети недоступен. Подключение через QR работает.';
        }
      }
      _changed();
    } catch (_) {
      await stop();
      rethrow;
    }
  }

  String invitation() {
    _nonce = _secret();
    _expires = DateTime.now().add(const Duration(minutes: 2));
    return self!.link(_nonce!).replaceFirst('musicbox://', 'musicbox-pair://');
  }

  void invalidate() {
    _nonce = null;
  }

  Future<void> _remember(_Trust entry) async {
    final previous = _trusted[entry.device.id];
    _trusted[entry.device.id] = entry;
    try {
      await _persist();
    } catch (_) {
      if (previous == null) {
        _trusted.remove(entry.device.id);
      } else {
        _trusted[entry.device.id] = previous;
      }
      rethrow;
    }
    nearby[entry.device.id] = entry.device;
    _changed();
  }

  Future<void> forget(String id) async {
    final old = _trusted.remove(id);
    try {
      await _persist();
    } catch (_) {
      if (old != null) {
        _trusted[id] = old;
      }
      rethrow;
    }
    _changed();
  }

  Peer connect(String id) {
    final peer = _trusted[id];
    if (peer == null || !enabled) {
      throw const FormatException('Устройство не сопряжено');
    }
    return Peer((nearby[id] ?? peer.device).link(peer.outgoing));
  }

  Future<void> pair(String qr) async {
    final me = self;
    if (me == null) {
      throw const FormatException('Нужно приглашение для сопряжения');
    }
    final uri = peerInvitation(qr, pairing: true);
    final id = uri.pathSegments.single;
    if (id == me.id) {
      throw const FormatException('Это устройство уже открыто');
    }
    final client = Peer._fromLink(uri);
    final grant = _secret();
    try {
      final res = await client._get(
        '/pair',
        pair: {...me.toJson(), 'grant': grant},
      );
      final data = jsonDecode(await utf8.decoder.bind(res).join());
      final other = Endpoint.parse(data, uri.host);
      if (other.id != id ||
          other.port != uri.port ||
          !_token.hasMatch(data['grant']) ||
          me != self) {
        throw const FormatException('Сопряжение отменено');
      }
      await _remember(_Trust(other, grant, data['grant']));
    } finally {
      client.close();
    }
  }

  Future<void> _pairRequest(HttpRequest req) async {
    final res = req.response, me = self;
    if (_pairing ||
        me == null ||
        _nonce == null ||
        DateTime.now().isAfter(_expires) ||
        req.headers.value('authorization') != 'Bearer $_nonce') {
      res.statusCode = 403;
      return;
    }
    _pairing = true;
    final nonce = _nonce;
    try {
      final buf = BytesBuilder();
      await for (final chunk in req.timeout(const Duration(seconds: 5))) {
        if (buf.length + chunk.length > 2048) {
          res.statusCode = 413;
          return;
        }
        buf.add(chunk);
      }
      final data = jsonDecode(utf8.decode(buf.takeBytes()));
      final endpoint = Endpoint.parse(
        data,
        req.connectionInfo!.remoteAddress.address,
      );
      if (endpoint.id == me.id ||
          !_token.hasMatch(data['grant']) ||
          _nonce != nonce) {
        res.statusCode = 400;
        return;
      }
      if (!await approve(
            endpoint,
          ).timeout(const Duration(seconds: 60), onTimeout: () => false) ||
          me != self ||
          nonce != _nonce ||
          DateTime.now().isAfter(_expires)) {
        res.statusCode = 403;
        return;
      }
      invalidate();
      final grant = _secret();
      await _remember(_Trust(endpoint, grant, data['grant']));
      res.headers.contentType = ContentType.json;
      res.write(jsonEncode({...me.toJson(), 'grant': grant}));
    } finally {
      _pairing = false;
    }
  }

  Future<void> _serve(HttpRequest req) async {
    final res = req.response;
    try {
      if (req.uri.path == '/pair' && req.method == 'POST') {
        await _pairRequest(req);
        return;
      }
      final auth = req.headers.value('authorization');
      if (req.method != 'GET' ||
          !_trusted.values.any((p) => auth == 'Bearer ${p.incoming}')) {
        res.statusCode = 403;
        return;
      }
      if (req.uri.path == '/share') {
        res.headers.contentType = ContentType.json;
        res.write(
          jsonEncode(
            TransferCatalog(archive.local.values, playlists: archive.playlists),
          ),
        );
      } else {
        final match = RegExp(
          r'^/tracks/([0-9a-f]{64})(?:/(cover|video))?$',
        ).firstMatch(req.uri.path);
        final song = match == null ? null : archive.local[match[1]];
        final file = switch (match?[2]) {
          'cover' => song?.cover,
          'video' => song?.video,
          _ => song?.file,
        };
        if (file == null) {
          res.statusCode = 404;
          return;
        }
        res.contentLength = await file.length();
        await res.addStream(file.openRead());
      }
    } catch (_) {
      try {
        res.statusCode = 400;
      } catch (_) {}
    } finally {
      try {
        await res.close();
      } catch (_) {}
    }
  }

  Future<void> _discover(InternetAddress address) async {
    final interfaces = await NetworkInterface.list(
      type: InternetAddressType.IPv4,
      includeLoopback: address.isLoopback,
    );
    final nic = interfaces.firstWhere((e) => e.addresses.contains(address));
    if (Platform.isAndroid) {
      await _network.invokeMethod('listen', true);
    }
    final socket = await RawDatagramSocket.bind(
      InternetAddress.anyIPv4,
      _port,
      reuseAddress: true,
    );
    if (!enabled) {
      socket.close();
      return;
    }
    _udp = socket;
    // IP_MULTICAST_IF is 9 on Winsock, 32 on Linux and Android.
    socket.setRawOption(
      RawSocketOption(
        RawSocketOption.levelIPv4,
        Platform.isWindows ? 9 : 32,
        address.rawAddress,
      ),
    );
    socket
      ..multicastHops = 1
      ..joinMulticast(_group, nic);
    socket.listen((event) {
      if (event != RawSocketEvent.read) {
        return;
      }
      final packet = socket.receive();
      if (packet == null || packet.data.length > 768) {
        return;
      }
      try {
        final data = jsonDecode(utf8.decode(packet.data));
        if (data['musicbox'] != 1) {
          return;
        }
        if (data['archive'] is String) {
          final url = Uri.parse(data['archive']);
          if (!_lan(packet.address) ||
              url.scheme != 'https' ||
              url.host.isEmpty ||
              url.origin != data['archive']) {
            return;
          }
          final fresh = !archives.containsKey(url.origin);
          if (fresh && archives.length >= 16) {
            return;
          }
          archives[url.origin] = DateTime.now();
          if (fresh) {
            _changed();
          }
          return;
        }
        final device = Endpoint.parse(data, packet.address.address);
        if (device.id == _id ||
            nearby.length >= 64 && !nearby.containsKey(device.id)) {
          return;
        }
        final old = nearby[device.id];
        nearby[device.id] = device;
        if (old == null || old.port != device.port || old.host != device.host) {
          _changed();
        }
      } catch (_) {
        /* Ignore malformed LAN traffic. */
      }
    }, onError: (_) {});
    void announce() {
      if (self == null) {
        return;
      }
      final count = nearby.length + archives.length;
      archives.removeWhere(
        (_, seen) => DateTime.now().difference(seen).inSeconds >= 15,
      );
      nearby.removeWhere(
        (_, p) => DateTime.now().difference(p.seen).inSeconds >= 15,
      );
      if (count != nearby.length + archives.length) {
        _changed();
      }
      try {
        socket.send(
          utf8.encode(jsonEncode({'musicbox': 1, ...self!.toJson()})),
          _group,
          _port,
        );
      } on SocketException {
        /* network change */
      }
    }

    announce();
    _timer = Timer.periodic(const Duration(seconds: 4), (_) => announce());
  }

  Future<void> stop() async {
    _started = false;
    invalidate();
    _timer?.cancel();
    _udp?.close();
    _udp = null;
    final server = _server;
    _server = null;
    self = null;
    nearby.clear();
    archives.clear();
    _changed();
    await server?.close(force: true);
    if (Platform.isAndroid) {
      try {
        await _network.invokeMethod('listen', false);
      } catch (_) {}
    }
  }

  @override
  void dispose() {
    _closed = true;
    unawaited(stop());
    super.dispose();
  }
}
