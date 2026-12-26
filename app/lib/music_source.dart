import 'dart:io';
import 'package:audio_metadata_reader/audio_metadata_reader.dart';

enum Service {
  spotify('Spotify'),
  yandex('Яндекс Музыка'),
  youtube('YouTube'),
  soundcloud('SoundCloud');

  const Service(this.tag);
  final String tag;

  // yt-dlp writes the original page URL to PURL. Descriptions and artist
  // comments can contain unrelated links, so never infer a source from them.
  static Service? fromPageUrl(String value) {
    final url = Uri.tryParse(value.trim());
    if (url == null ||
        url.scheme != 'https' ||
        url.userInfo.isNotEmpty ||
        url.port != 443 ||
        url.path.length < 2) {
      return null;
    }
    return switch (url.host) {
      'youtube.com' ||
      'www.youtube.com' ||
      'music.youtube.com' ||
      'm.youtube.com' ||
      'youtu.be' => youtube,
      'soundcloud.com' ||
      'www.soundcloud.com' ||
      'm.soundcloud.com' => soundcloud,
      'open.spotify.com' => spotify,
      'music.yandex.ru' ||
      'music.yandex.kz' ||
      'music.yandex.by' ||
      'music.yandex.com' => yandex,
      _ => null,
    };
  }

  static Service? fromMetadata(Object raw) {
    final fields = switch (raw) {
      VorbisMetadata v => v.unknowns,
      Mp3Metadata m => m.customMetadata,
      _ => null,
    };
    final url = fields?['PURL'] ?? fields?['purl'];
    return url == null ? null : fromPageUrl(url);
  }
}

// One pass over pre-existing downloads on a worker isolate.
Map<String, Service> legacySources(Map<String, String> paths) {
  final result = <String, Service>{};
  for (final entry in paths.entries) {
    try {
      final tags = readAllMetadata(File(entry.value), getImage: false);
      final service = Service.fromMetadata(tags);
      if (service != null) result[entry.key] = service;
    } catch (_) {
      // An unreadable metadata block does not prevent opening the library.
    }
  }
  return result;
}
