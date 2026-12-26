import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';
import 'package:basic_utils/basic_utils.dart';
import 'package:crypto/crypto.dart';
import 'archive.dart';
import 'package:flutter/foundation.dart' show ChangeNotifier;
import 'package:flutter/services.dart' show MethodChannel;
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
part 'pairing.dart';

// One short-lived, read-only share. The receiving device never sends its library.
({String key, String cert, String fingerprint}) _identity() {
  final pair = CryptoUtils.generateEcKeyPair();
  final private = pair.privateKey as ECPrivateKey;
  final csr = X509Utils.generateEccCsrPem(
    {'CN': 'MusicBox'},
    private,
    pair.publicKey as ECPublicKey,
  );
  final cert = X509Utils.generateSelfSignedCertificate(private, csr, 3650);
  final der = base64.decode(
    cert
        .split('\n')
        .where((s) => !s.startsWith('---'))
        .join()
        .replaceAll(RegExp(r'\s'), ''),
  );
  return (
    key: CryptoUtils.encodeEcPrivateKeyToPem(private),
    cert: cert,
    fingerprint: sha256.convert(der).toString(),
  );
}

bool _lan(InternetAddress address) {
  final b = address.rawAddress;
  return address.type == InternetAddressType.IPv4 &&
      (address.isLoopback ||
          b[0] == 10 ||
          b[0] == 192 && b[1] == 168 ||
          b[0] == 172 && b[1] >= 16 && b[1] <= 31);
}

Future<List<InternetAddress>> lanAddresses() async =>
    (await NetworkInterface.list(
      type: InternetAddressType.IPv4,
    )).expand((nic) => nic.addresses).where(_lan).toList();

/// A snapshot restricted to the selected tracks and their companion files.
class TransferCatalog {
  final List<Song> songs;
  final Map<String, Set<String>> playlists;
  final String? playlist; // Single-playlist invitations from earlier versions.
  TransferCatalog._(this.songs, this.playlists, this.playlist);

  factory TransferCatalog(
    Iterable<Song> songs, {
    Map<String, Set<String>> playlists = const {},
    String? playlist,
  }) {
    final byId = {for (final s in songs) s.id: s};
    final lists = <String, Set<String>>{};
    for (final entry in playlists.entries) {
      final ids = entry.value.where(byId.containsKey).toSet();
      if (ids.isNotEmpty && entry.key.trim().isNotEmpty) lists[entry.key] = ids;
    }
    if (playlist != null && playlist.trim().isNotEmpty && byId.isNotEmpty) {
      lists.putIfAbsent(playlist, () => byId.keys.toSet());
    }
    return TransferCatalog._(byId.values.toList(), lists, playlist);
  }

  TransferCatalog subset(Set<String> ids, Set<String> names) => TransferCatalog(
    songs.where((s) => ids.contains(s.id)),
    playlists: {for (final name in names) name: playlists[name]!},
  );

  Map<String, dynamic> toJson() => {
    'songs': songs,
    'playlists': playlists.map((name, ids) => MapEntry(name, ids.toList())),
    'playlist': playlist,
  };

  factory TransferCatalog.parse(Map data) {
    final lists = <String, Set<String>>{};
    final raw = data['playlists'] ?? const {};
    final single = data['playlist'];
    bool validName(Object? name) =>
        name is String &&
        name.trim().isNotEmpty &&
        utf8.encode(name).length <= 1024;
    if (raw is! Map || (single != null && !validName(single))) {
      throw const FormatException('Неверный список плейлистов');
    }
    for (final entry in raw.entries) {
      if (!validName(entry.key) || entry.value is! List) {
        throw const FormatException('Неверный плейлист');
      }
      lists[entry.key] = (entry.value as List).whereType<String>().toSet();
    }
    return TransferCatalog(
      (data['songs'] as List).map((s) => Song.parse(s)),
      playlist: single,
      playlists: lists,
    );
  }
}

class Share {
  final HttpServer _server;
  final String invitation;
  late final Timer _timeout;
  Share._(this._server, this.invitation) {
    _timeout = Timer(const Duration(minutes: 15), close);
  }
  Future<void> close() async {
    _timeout.cancel();
    await _server.close(force: true);
  }

  static Future<Share> start(
    InternetAddress address,
    List<Song> songs, {
    String? playlist,
    Map<String, Set<String>> playlists = const {},
  }) async {
    if (!_lan(address) || songs.isEmpty || songs.any((s) => s.file == null)) {
      throw ArgumentError('Нужны локальные файлы и адрес LAN');
    }
    final files = {
      for (final s in songs) ...{
        '/tracks/${s.id}': s.file!,
        for (final kind in s.attachments.keys)
          '/tracks/${s.id}/${kind.name}': ?kind.file(s),
      },
    };
    final catalog = TransferCatalog(
      songs,
      playlist: playlist,
      playlists: playlists,
    );
    final random = Random.secure();
    final token = base64Url.encode(
      List.generate(32, (_) => random.nextInt(256)),
    );
    final identity = await Isolate.run(_identity);
    final context = SecurityContext()
      ..useCertificateChainBytes(utf8.encode(identity.cert))
      ..usePrivateKeyBytes(utf8.encode(identity.key));
    final server = await HttpServer.bindSecure(address, 0, context);
    server.idleTimeout = const Duration(seconds: 30);
    final invite =
        'musicbox://${address.address}:${server.port}/${identity.fingerprint}#$token';
    server.listen((req) async {
      final res = req.response;
      try {
        if (req.method != 'GET' ||
            req.headers.value('authorization') != 'Bearer $token') {
          res.statusCode = 403;
        } else if (req.uri.path == '/share') {
          res.headers.contentType = ContentType.json;
          res.write(jsonEncode(catalog));
        } else if (files.containsKey(req.uri.path)) {
          final file = files[req.uri.path]!;
          res.contentLength = await file.length();
          await res.addStream(file.openRead());
        } else {
          res.statusCode = 404;
        }
      } on IOException {
        // A transfer can be cancelled on either device.
      } finally {
        try {
          await res.close();
        } on IOException {
          /* Disconnected. */
        }
      }
    });
    return Share._(server, invite);
  }
}

Uri peerInvitation(String input, {bool pairing = false}) {
  final link = Uri.tryParse(input.trim());
  final ip = link == null ? null : InternetAddress.tryParse(link.host);
  if (link == null ||
      link.scheme != (pairing ? 'musicbox-pair' : 'musicbox') ||
      ip == null ||
      !_lan(ip) ||
      !link.hasPort ||
      link.port < 1 ||
      link.port > 65535 ||
      link.hasQuery ||
      link.userInfo.isNotEmpty ||
      !RegExp(r'^/[a-f0-9]{64}$').hasMatch(link.path)) {
    throw const FormatException(
      'Не удалось прочитать адрес устройства. Проверьте QR-код или скопируйте ссылку целиком.',
    );
  }
  // Accept the URL-safe token with or without the trailing Base64 padding.
  final token = RegExp(r'^([\w-]{43})(?:=|%3[Dd])?$').firstMatch(link.fragment);
  if (token == null) {
    throw const FormatException(
      'Неполный код доступа. Покажите новый QR-код или скопируйте ссылку целиком.',
    );
  }
  return link.replace(fragment: '${token[1]}=');
}

class Peer {
  final HttpClient _http;
  final Uri _base;
  final String _key;
  Peer._(this._http, this._base, this._key);
  factory Peer(String invite) => Peer._fromLink(peerInvitation(invite));
  factory Peer._fromLink(Uri link) {
    final http = HttpClient(context: SecurityContext(withTrustedRoots: false))
      ..findProxy = ((_) => 'DIRECT')
      ..connectionTimeout = const Duration(seconds: 10)
      ..badCertificateCallback = (cert, host, port) =>
          host == link.host &&
          port == link.port &&
          sha256.convert(cert.der).toString() == link.path.substring(1);
    return Peer._(
      http,
      Uri(scheme: 'https', host: link.host, port: link.port),
      link.fragment,
    );
  }
  void close() => _http.close(force: true);
  Future<Stream<List<int>>> _get(
    String path, {
    Map<String, Object>? pair,
    void Function(int)? onLength,
  }) async {
    final req = await _http.openUrl(
      pair == null ? 'GET' : 'POST',
      _base.replace(path: path),
    );
    req.followRedirects = false;
    req.headers.set('authorization', 'Bearer $_key');
    if (pair != null) {
      req.headers.contentType = ContentType.json;
      req.add(utf8.encode(jsonEncode(pair)));
    }
    final res = await req.close().timeout(
      Duration(seconds: pair == null ? 15 : 75),
    );
    if (res.statusCode != 200) {
      await res.drain<void>();
      throw HttpException('Устройство: ${res.statusCode}');
    }
    if (res.contentLength >= 0) onLength?.call(res.contentLength);
    final limit = path == '/share'
        ? 16 << 20
        : pair != null
        ? 2048
        : 1 << 30;
    var read = 0;
    return res.timeout(const Duration(seconds: 30)).map((chunk) {
      read += chunk.length;
      if (read > limit) {
        throw const FormatException('Превышен размер передачи');
      }
      return chunk;
    });
  }

  Future<TransferCatalog> preview() async {
    final data = jsonDecode(
      await utf8.decoder.bind(await _get('/share')).join(),
    );
    return TransferCatalog.parse(data);
  }

  Future<Stream<List<int>>> track(Song song, void Function(int) onLength) =>
      _get('/tracks/${song.id}', onLength: onLength);

  Future<Stream<List<int>>> attachment(Song song, Attachment kind) =>
      _get('/tracks/${song.id}/${kind.name}');

  Future<void> receive(
    Archive archive,
    List<Song> songs,
    String? playlist,
  ) async {
    for (final song in songs) {
      await archive.receiveSong(
        song,
        (kind) =>
            kind == null ? _get('/tracks/${song.id}') : attachment(song, kind),
      );
    }
    if (playlist != null && playlist.trim().isNotEmpty) {
      await archive.addToPlaylist(playlist, songs);
    }
  }
}
