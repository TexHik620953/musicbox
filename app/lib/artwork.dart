part of 'music_links.dart';

Map? _spotifyEntity(String page) {
  final data = RegExp(
    r'<script id="__NEXT_DATA__"[^>]*>(.*?)</script>',
    dotAll: true,
  ).firstMatch(page)?[1];
  if (data == null) return null;
  Object? entity = jsonDecode(data);
  for (final field in ['props', 'pageProps', 'state', 'data', 'entity']) {
    if (entity is! Map) return null;
    entity = entity[field];
  }
  return entity is Map ? entity : null;
}

String? _spotifyTrackId(Map row) => RegExp(
  r'^spotify:track:([A-Za-z0-9]{22})$',
).firstMatch('${row['uri']}')?[1];

bool _isSpotifyArt(Uri url) =>
    url.scheme == 'https' &&
    url.port == 443 &&
    url.userInfo.isEmpty &&
    (url.host == 'i.scdn.co' || url.host.endsWith('.spotifycdn.com')) &&
    RegExp(r'^/image/[a-zA-Z0-9]+$').hasMatch(url.path);

Uri? _spotifyImage(Map row) {
  final identity = row['visualIdentity'], cover = row['coverArt'];
  Uri? best;
  num width = -1;
  for (final images in [
    if (identity is Map) identity['image'],
    if (cover is Map) cover['sources'],
  ]) {
    if (images is! List) continue;
    for (final image in images.whereType<Map>()) {
      final size = image['maxWidth'] ?? image['width'] ?? 0;
      if (size is! num || size <= width || image['url'] is! String) continue;
      final url = Uri.tryParse(image['url']);
      if (url == null || !_isSpotifyArt(url)) continue;
      best = url;
      width = size;
    }
  }
  return best;
}

/// Only resolve artwork after audio has been saved. A playlist mosaic is
/// unrelated to any particular recording; look up its Spotify track instead.
class Artwork {
  final FetchText fetch;
  final FetchBytes image;
  const Artwork({this.fetch = publicText, this.image = publicBytes});

  static String? _video(MusicLink link, LinkedTrack track) {
    final id =
        track.videoId ??
        track.recording?.id ??
        (link.service == Service.youtube
            ? link.audioSource?.queryParameters['v']
            : null);
    return id != null && _videoId.hasMatch(id) ? id : null;
  }

  static bool available(MusicLink link, LinkedTrack track) =>
      track.spotifyCover != null ||
      track.spotifyId != null ||
      _video(link, track) != null;

  Future<Uri?> _spotify(LinkedTrack track) async {
    if (track.spotifyCover != null) return track.spotifyCover;
    final id = track.spotifyId;
    if (id == null || !RegExp(r'^[A-Za-z0-9]{22}$').hasMatch(id)) return null;
    final page = await fetch(Uri.https('open.spotify.com', '/embed/track/$id'));
    final row = _spotifyEntity(page);
    return row != null && _spotifyTrackId(row) == id
        ? _spotifyImage(row)
        : null;
  }

  Future<Uint8List?> _read(Uri url) async {
    final bytes = await image(url);
    if (bytes.isEmpty || bytes.length > 8 << 20) return null;
    final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
    try {
      final descriptor = await ui.ImageDescriptor.encoded(buffer);
      try {
        if (descriptor.width * descriptor.height > 4096 * 4096) return null;
        final codec = await descriptor.instantiateCodec(
          targetWidth: 1,
          targetHeight: 1,
        );
        try {
          (await codec.getNextFrame()).image.dispose();
          return bytes;
        } finally {
          codec.dispose();
        }
      } finally {
        descriptor.dispose();
      }
    } finally {
      buffer.dispose();
    }
  }

  Future<Uint8List?> load(MusicLink link, LinkedTrack track) async {
    if (link.service == Service.spotify) {
      try {
        final url = await _spotify(track);
        if (url != null && _isSpotifyArt(url)) {
          final bytes = await _read(url);
          if (bytes != null) return bytes;
        }
      } on Exception {
        // A YouTube recording can still supply a thumbnail.
      }
    }
    final video = _video(link, track);
    if (video != null) {
      for (final size in ['maxresdefault', 'hqdefault']) {
        try {
          final bytes = await _read(
            Uri.https('i.ytimg.com', '/vi/$video/$size.jpg'),
          );
          if (bytes != null) return bytes;
        } on Exception {
          // Older videos often have no max-resolution thumbnail.
        }
      }
    }
    return null;
  }
}
