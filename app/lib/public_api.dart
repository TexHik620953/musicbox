import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

typedef FetchText = Future<String> Function(Uri url);
typedef FetchBytes = Future<Uint8List> Function(Uri url);

Future<String> publicText(Uri url) async => utf8.decode(await publicBytes(url));

// A separate client keeps the home archive credential out of public requests.
Future<Uint8List> publicBytes(Uri url) async {
  final http = HttpClient()
    ..userAgent = 'MusicBox/1.0'
    ..connectionTimeout = const Duration(seconds: 8);
  Future<Uint8List> fetch() async {
    var target = url;
    late HttpClientResponse response;
    for (var hop = 0; ; hop++) {
      final request = await http.getUrl(target);
      request.followRedirects = false;
      response = await request.close();
      if (!response.isRedirect ||
          hop >= 3 ||
          url.host != 'www.youtube.com' ||
          url.path != '/playlist') {
        break;
      }
      final location = response.headers.value(HttpHeaders.locationHeader);
      if (location == null) {
        break;
      }
      final next = target.resolve(location);
      // Only follow YouTube's own consent redirect and return to the same list.
      if (next.userInfo.isNotEmpty ||
          !(next.origin == 'https://consent.youtube.com' && next.path == '/m' ||
              next.origin == url.origin &&
                  next.path == url.path &&
                  next.queryParameters['list'] ==
                      url.queryParameters['list'])) {
        break;
      }
      await response.drain<void>();
      target = next;
    }
    if (response.statusCode != 200) {
      throw HttpException('${url.host}: HTTP ${response.statusCode}');
    }
    final buffer = BytesBuilder(copy: false);
    await for (final bytes in response) {
      if (buffer.length + bytes.length > 8 << 20) {
        throw const FormatException('Слишком большой ответ сервиса');
      }
      buffer.add(bytes);
    }
    return buffer.takeBytes();
  }

  Future<Uint8List> withRetry() async {
    try {
      return await fetch();
    } on SocketException {
      // Only retry transport failures. Never repeat a rate-limited HTTP request.
      return fetch();
    }
  }

  try {
    return await withRetry().timeout(const Duration(seconds: 22));
  } finally {
    http.close(force: true);
  }
}
