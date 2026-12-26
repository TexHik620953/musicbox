part of 'music_links.dart';

final _videoId = RegExp(r'^[\w-]{11}$');
const _playlistError = FormatException(
  'Не удалось открыть плейлист YouTube. Убедитесь, что он доступен по ссылке.',
);

// Flat extraction follows YouTube pagination without downloading media.
Future<LinkedCollection> _youtubePlaylist(
  Uri url,
  FetchText fetch,
  String executable,
  YouTubeBrowser browser,
) async {
  if (executable.isNotEmpty &&
      (Platform.isLinux || Platform.isWindows || Platform.isAndroid)) {
    try {
      final List<String> lines;
      int status = 0;
      if (Platform.isAndroid) {
        lines = const LineSplitter().convert(await AndroidTransfer().run(url));
      } else {
        final process = await MediaRuntime.packaged.start(executable, [
          '--ignore-config',
          ...browser.options,
          '--encoding',
          'utf-8',
          '--flat-playlist',
          '--yes-playlist',
          '--skip-download',
          '--socket-timeout',
          '12',
          '--retries',
          '1',
          '--playlist-end',
          '1001',
          '--print',
          '%(.{id,title,channel,availability,playlist_title,playlist_count})j',
          '--',
          '$url',
        ]);
        final timeout = Timer(
          const Duration(seconds: 60),
          () => process.kill(),
        );
        try {
          final output = process.stdout
              .transform(utf8.decoder)
              .transform(const LineSplitter())
              .toList();
          final errors = process.stderr
              .transform(const Utf8Decoder(allowMalformed: true))
              .join();
          status = await process.exitCode;
          final issue = DownloadIssue.classify(await errors);
          lines = await output;
          if (status != 0 &&
              (issue == DownloadIssue.browser ||
                  issue == DownloadIssue.verification && lines.isEmpty)) {
            throw DownloadFailure(issue);
          }
        } finally {
          timeout.cancel();
        }
      }
      if (lines.isNotEmpty) {
        final rows = lines.map(jsonDecode).whereType<Map>().toList();
        if (rows.isNotEmpty) {
          final expected = rows.first['playlist_count'];
          return _collection(
            rows.first['playlist_title'],
            rows.take(1000),
            partial:
                status != 0 ||
                rows.length > 1000 ||
                expected is int && expected > rows.length,
          );
        }
      }
    } on DownloadFailure catch (e) {
      if (e.issue == DownloadIssue.browser ||
          e.issue == DownloadIssue.verification &&
              browser != YouTubeBrowser.none) {
        rethrow;
      }
      // Try the public page when the browser option is off.
    } on ProcessException {
      // Public playlist metadata is still useful for local library matching.
    } on FormatException {
      // Older yt-dlp releases may not support the JSON projection.
    }
  }
  return _publicPlaylist(await fetch(url));
}

LinkedCollection _collection(
  Object? name,
  Iterable<Map> entries, {
  required bool partial,
}) {
  final tracks = <LinkedTrack>[];
  final seen = <String>{};
  for (final entry in entries) {
    final id = entry['id'], title = entry['title'], channel = entry['channel'];
    if (id is! String ||
        !_videoId.hasMatch(id) ||
        title is! String ||
        title.trim().isEmpty ||
        ['[Private video]', '[Deleted video]'].contains(title) ||
        [
          'private',
          'subscriber_only',
          'premium_only',
          'needs_auth',
        ].contains(entry['availability'])) {
      partial = true;
      continue;
    }
    if (!seen.add(id)) {
      continue;
    }
    tracks.add(
      LinkedTrack(
        title.trim(),
        channel is String ? [channel.trim()] : [],
        videoId: id,
      ),
    );
  }
  if (tracks.isEmpty) {
    throw _playlistError;
  }
  return LinkedCollection(
    name is String && name.trim().isNotEmpty ? name.trim() : 'YouTube',
    tracks,
    notice: partial
        ? 'Получена часть плейлиста. Доступно треков: ${tracks.length}.'
        : null,
  );
}

// Fallback: read only the playlist's item sections, never recommended videos.
LinkedCollection _publicPlaylist(String html) {
  dynamic first(Object? list) => list is List ? list.firstOrNull : null;
  const marker = 'var ytInitialData = ';
  final start = html.indexOf(marker);
  final end = html.indexOf(';</script>', start < 0 ? 0 : start);
  if (start < 0 || end < 0) {
    throw _playlistError;
  }
  final page = jsonDecode(html.substring(start + marker.length, end));
  final name = page['metadata']?['playlistMetadataRenderer']?['title'];
  final tabs = page['contents']?['twoColumnBrowseResultsRenderer']?['tabs'];
  final entries = <Map>[];
  if (tabs is! List) {
    throw _playlistError;
  }
  void readItems(List items) {
    for (final item in items.whereType<Map>()) {
      final videos = item['playlistVideoListRenderer']?['contents'];
      if (videos is List) {
        readItems(videos);
        continue;
      }
      final video = item['playlistVideoRenderer'];
      if (video is Map && video['isPlayable'] != false) {
        entries.add({
          'id': video['videoId'],
          'title': first(video['title']?['runs'])?['text'],
          'channel': first(video['shortBylineText']?['runs'])?['text'],
        });
      }
      final lockup = item['lockupViewModel'];
      if (lockup?['contentType'] != 'LOCKUP_CONTENT_TYPE_VIDEO') {
        continue;
      }
      final info = lockup['metadata']?['lockupMetadataViewModel'];
      final rows =
          info?['metadata']?['contentMetadataViewModel']?['metadataRows'];
      entries.add({
        'id': lockup['contentId'],
        'title': info?['title']?['content'],
        'channel': first(first(rows)?['metadataParts'])?['text']?['content'],
      });
    }
  }

  for (final tab in tabs) {
    final sections =
        tab['tabRenderer']?['content']?['sectionListRenderer']?['contents'];
    if (sections is! List) {
      continue;
    }
    for (final section in sections) {
      final items = section['itemSectionRenderer']?['contents'];
      if (items is List) {
        readItems(items);
      }
    }
    if (entries.isNotEmpty) {
      break;
    }
  }
  return _collection(name, entries, partial: entries.length >= 100);
}
