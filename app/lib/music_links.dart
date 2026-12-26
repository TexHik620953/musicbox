import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';
import 'dart:ui' as ui;
import 'package:audio_metadata_reader/audio_metadata_reader.dart';
import 'archive.dart';
import 'public_api.dart';
import 'media_runtime.dart';
import 'download_failure.dart';
import 'music_source.dart';
import 'youtube_browser.dart';
import 'package:path_provider/path_provider.dart';
export 'music_source.dart' show Service;
export 'youtube_browser.dart';

part 'youtube_playlist.dart';
part 'audio_search.dart';
part 'artwork.dart';

class LinkedTrack {
  final String title;
  final List<String> artists;
  final String? videoId;
  final String? spotifyId;
  final Uri? spotifyCover;
  final int? seconds;
  final Recording? recording;
  LinkedTrack(
    this.title,
    this.artists, {
    this.videoId,
    this.spotifyId,
    this.spotifyCover,
    this.seconds,
    this.recording,
  });
  LinkedTrack withRecording(Recording? value) => LinkedTrack(
    title,
    artists,
    recording: value,
    seconds: seconds,
    videoId: videoId,
    spotifyId: spotifyId,
    spotifyCover: spotifyCover,
  );
}

String _key(String input) =>
    input.trim().toLowerCase().replaceAll(RegExp(r'\s+'), ' ');

// A title alone or two editions of the same recording require a human choice.
List<Song?> matchTracks(List<LinkedTrack> tracks, Iterable<Song> library) {
  final index = <(String, String), List<Song>>{};
  for (final song in library) {
    for (final artist in song.artists) {
      (index[(_key(song.title), _key(artist))] ??= []).add(song);
    }
  }
  return tracks.map((track) {
    if (track.artists.isEmpty) {
      return null;
    }
    final matches = index[(_key(track.title), _key(track.artists.first))];
    return matches?.length == 1 ? matches!.single : null;
  }).toList();
}

class MusicLink {
  final Service service;
  final Uri metadata;
  final Uri? audioSource;
  final Uri? playlist;
  bool get needsRecording =>
      service == Service.spotify || service == Service.yandex;
  MusicLink._(this.service, this.metadata, [this.audioSource, this.playlist]);
  factory MusicLink.parse(String raw) {
    const invalid = FormatException(
      'Вставьте полную HTTPS-ссылку на поддерживаемый трек, альбом или плейлист.',
    );
    final link = Uri.tryParse(raw.trim());
    if (link == null ||
        link.scheme != 'https' ||
        link.userInfo.isNotEmpty ||
        link.port != 443 ||
        raw.length > 2048) {
      throw invalid;
    }
    final path = link.path.replaceFirst(RegExp(r'/$'), '');
    switch (link.host) {
      case 'open.spotify.com':
        final m = RegExp(
          r'^/(?:intl-[a-z]{2}/)?(track|album|playlist)/([A-Za-z0-9]{22})$',
        ).firstMatch(path);
        if (m == null) {
          throw invalid;
        }
        return MusicLink._(
          Service.spotify,
          Uri.https('open.spotify.com', '/embed/${m[1]}/${m[2]}'),
        );
      case 'music.yandex.ru':
      case 'music.yandex.com':
      case 'music.yandex.kz':
      case 'music.yandex.by':
        final track = RegExp(r'^/(?:album/\d+/)?track/(\d+)$').firstMatch(path);
        final album = RegExp(r'^/album/(\d+)$').firstMatch(path);
        final playlist = RegExp(
          r'^/users/([\w.-]+)/playlists/(\d+)$',
        ).firstMatch(path);
        final uuid = RegExp(
          r'^/playlists/(ps\.[a-fA-F0-9-]+)$',
        ).firstMatch(path);
        final route = track != null
            ? '/tracks/${track[1]}'
            : album != null
            ? '/albums/${album[1]}/with-tracks'
            : playlist != null
            ? '/users/${playlist[1]}/playlists/${playlist[2]}'
            : uuid != null
            ? '/playlist/${uuid[1]}'
            : throw invalid;
        return MusicLink._(
          Service.yandex,
          Uri.https('api.music.yandex.net', route),
        );
      case 'youtube.com':
      case 'www.youtube.com':
      case 'music.youtube.com':
      case 'm.youtube.com':
      case 'youtu.be':
        final list = link.queryParameters['list'];
        if (list != null && !RegExp(r'^[\w-]{2,128}$').hasMatch(list)) {
          throw invalid;
        }
        final playlistUrl = list == null
            ? null
            : Uri.https('www.youtube.com', '/playlist', {'list': list});
        if (path == '/playlist' &&
            link.host != 'youtu.be' &&
            playlistUrl != null) {
          return MusicLink._(Service.youtube, playlistUrl, null, playlistUrl);
        }
        final id = link.host == 'youtu.be'
            ? path.replaceFirst('/', '')
            : path == '/watch'
            ? link.queryParameters['v']
            : RegExp(r'^/shorts/([\w-]+)$').firstMatch(path)?[1];
        if (id == null || !RegExp(r'^[\w-]{11}$').hasMatch(id)) {
          throw invalid;
        }
        final source = Uri.https('www.youtube.com', '/watch', {'v': id});
        return MusicLink._(
          Service.youtube,
          Uri.https('www.youtube.com', '/oembed', {
            'url': '$source',
            'format': 'json',
          }),
          source,
          playlistUrl,
        );
      case 'soundcloud.com':
      case 'www.soundcloud.com':
      case 'm.soundcloud.com':
        if (!RegExp(r'^/[\w-]+/[\w-]+$').hasMatch(path)) {
          throw invalid;
        }
        final source = Uri.https('soundcloud.com', path);
        return MusicLink._(
          Service.soundcloud,
          Uri.https('soundcloud.com', '/oembed', {
            'format': 'json',
            'url': '$source',
          }),
          source,
        );
      default:
        throw invalid;
    }
  }

  Future<LinkedCollection> resolve({
    FetchText fetch = publicText,
    bool videoOnly = false,
    YouTubeBrowser browser = YouTubeBrowser.none,
    String executable = 'yt-dlp',
  }) async {
    if (playlist != null && (!videoOnly || audioSource == null)) {
      return _youtubePlaylist(playlist!, fetch, executable, browser);
    }
    final body = await fetch(metadata);
    const unavailable = FormatException(
      'Сервис не вернул открытый список треков.',
    );
    final tracks = <LinkedTrack>[];
    String? name;
    Uri? albumCover;
    void add(Map item) {
      final title = item['title'];
      if (title is! String || title.trim().isEmpty) {
        return;
      }
      final artists = item['artists'];
      final names = artists is List
          ? artists.whereType<Map>().map((a) => a['name']).whereType<String>()
          : (item['subtitle'] as String? ?? '').split(RegExp(r',\s+'));
      final duration = service == Service.yandex
          ? item['durationMs']
          : item['duration'];
      tracks.add(
        LinkedTrack(
          title.trim(),
          artistNames(names),
          spotifyId: service == Service.spotify ? _spotifyTrackId(item) : null,
          spotifyCover: service == Service.spotify
              ? _spotifyImage(item) ?? albumCover
              : null,
          seconds: duration is num && duration > 0
              ? (duration / 1000).round()
              : null,
        ),
      );
    }

    switch (service) {
      case Service.spotify:
        final entity = _spotifyEntity(body);
        if (entity == null) throw unavailable;
        if (entity['trackList'] is List) {
          name = entity['title'];
          if (entity['type'] == 'album') albumCover = _spotifyImage(entity);
          (entity['trackList'] as List).whereType<Map>().forEach(add);
        } else if (entity['type'] == 'track') {
          add(entity);
        }
      case Service.yandex:
        final result = jsonDecode(body)['result'];
        if (result is List) {
          result.whereType<Map>().forEach(add);
        }
        if (result is Map) {
          name = result['title'];
          if (result['volumes'] is List) {
            for (final volume
                in (result['volumes'] as List).whereType<List>()) {
              volume.whereType<Map>().forEach(add);
            }
          } else if (result['tracks'] is List) {
            for (final row in (result['tracks'] as List).whereType<Map>()) {
              if (row['track'] is Map) {
                add(row['track']);
              }
            }
          }
        }
      case Service.youtube:
      case Service.soundcloud:
        final data = jsonDecode(body);
        String title = data['title'] ?? '';
        String artist = data['author_name'] ?? '';
        if (service == Service.soundcloud && title.contains(' by ')) {
          final split = title.lastIndexOf(' by ');
          artist = title.substring(split + 4);
          title = title.substring(0, split);
        }
        if (title.contains(' - ')) {
          final split = title.indexOf(' - ');
          artist = title.substring(0, split);
          title = title.substring(split + 3);
        }
        title = title.replaceFirst(
          RegExp(
            r'\s*[\[(]official (?:music )?(?:video|audio)[\])].*$',
            caseSensitive: false,
          ),
          '',
        );
        add({'title': title, 'subtitle': artist});
    }
    if (tracks.isEmpty) {
      throw unavailable;
    }
    return LinkedCollection(name, tracks);
  }
}

class LinkedCollection {
  final String? name;
  final List<LinkedTrack> tracks;
  final String? notice;
  LinkedCollection(this.name, this.tracks, {this.notice});
}

class MissingDownloader extends FormatException {
  const MissingDownloader()
    : super(
        'Не удалось запустить загрузчик. Проверьте целостность папки MusicBox.',
      );
}

class AudioDownload {
  YouTubeBrowser browser = YouTubeBrowser.none;
  bool keepVideo = true;
  // Explicit selection is needed because -x alone requests audio-only formats.
  static const videoFormat =
      'bv[height<=720][vcodec^=avc1]+ba/bv[height<=720]+ba/b[height<=?720]/ba';
  final MediaRuntime runtime;
  final Directory? logDirectory;
  AudioDownload({this.logDirectory, MediaRuntime? runtime})
    : runtime = runtime ?? MediaRuntime.packaged;
  Process? _process;
  AndroidTransfer? _android;
  int _completedBytes = 0, _streamBytes = 0;
  String? _format;
  bool _cancelled = false;
  void Function(int received, int? total)? onProgress;
  void Function()? onSaving;
  bool get cancelled => _cancelled;
  void cancel() {
    _cancelled = true;
    _process?.kill();
    if (_android != null) {
      unawaited(_android!.cancel());
    }
  }

  Future<List<Recording>> search(
    LinkedTrack track,
    Service service, {
    String executable = 'yt-dlp',
  }) => _search(this, track, executable, service);

  Future<Song> downloadAudio(
    MusicLink link,
    LinkedTrack track,
    Archive archive, {
    String executable = 'yt-dlp',
  }) async {
    final id = track.videoId;
    final source = link.needsRecording
        ? track.recording?.url
        : link.service == Service.youtube && id != null && _videoId.hasMatch(id)
        ? Uri.https('www.youtube.com', '/watch', {'v': id})
        : link.audioSource;
    if (source == null ||
        !(Platform.isLinux || Platform.isWindows || Platform.isAndroid)) {
      throw const FormatException('Загрузка недоступна для этого источника');
    }
    final base = Platform.isAndroid
        ? await getTemporaryDirectory()
        : Directory.systemTemp;
    final dir = await base.createTemp('musicbox-audio-');
    final video = keepVideo && link.service == Service.youtube;
    _format = null;
    _completedBytes = _streamBytes = 0;
    try {
      if (Platform.isAndroid) {
        _android = AndroidTransfer();
        if (!_cancelled) {
          await _android!.run(
            source,
            folder: dir,
            videoFormat: video ? videoFormat : null,
            onProgress: _readProgress,
          );
        }
      } else {
        final proc = await runtime.start(executable, [
          '--ignore-config',
          if (source.host == 'www.youtube.com') ...browser.options,
          '--no-playlist',
          '--newline',
          '--progress',
          '--progress-template',
          'download:MB:%(progress.downloaded_bytes)s:%(progress.total_bytes)s:%(progress.total_bytes_estimate)s:%(info.format_id)s',
          '--max-filesize',
          '1G',
          '--socket-timeout',
          '15',
          '--retries',
          '2',
          if (video) ...[
            '-f',
            videoFormat,
            '--merge-output-format',
            'mkv',
            '--keep-video',
          ],
          '-x',
          '--embed-metadata',
          '-o',
          'track.%(ext)s',
          '--',
          '$source',
        ], workingDirectory: dir.path);
        _process = proc;
        if (_cancelled) {
          proc.kill();
        }
        final output = proc.stdout
            .transform(const Utf8Decoder(allowMalformed: true))
            .transform(const LineSplitter())
            .forEach(_readProgress);
        final errors = proc.stderr
            .transform(const Utf8Decoder(allowMalformed: true))
            .fold<String>('', (tail, chunk) {
              final text = tail + chunk;
              return text.length <= 8192
                  ? text
                  : text.substring(text.length - 8192);
            });
        bool timedOut = false;
        final status = await proc.exitCode.timeout(
          const Duration(minutes: 10),
          onTimeout: () async {
            timedOut = true;
            proc.kill(ProcessSignal.sigkill);
            return proc.exitCode;
          },
        );
        await output;
        final diagnostic = await errors;
        if (!_cancelled && (timedOut || status != 0)) {
          throw DownloadFailure(
            timedOut
                ? DownloadIssue.timeout
                : DownloadIssue.classify(diagnostic),
          );
        }
      }
      if (_cancelled) {
        throw const FormatException('Загрузка отменена');
      }
      final files = await dir
          .list(followLinks: false)
          .where(
            (f) =>
                f is File &&
                RegExp(
                  r'^track\.(mp3|opus|ogg|aac|flac|wav|m4a)$',
                ).hasMatch(f.uri.pathSegments.last),
          )
          .toList();
      if (files.length != 1 || await (files.single as File).length() == 0) {
        throw DownloadFailure(DownloadIssue.output);
      }
      final file = files.single as File;
      final expected = track.recording?.seconds;
      if (expected != null) {
        final actual = await audioSeconds(file.path);
        if (actual != null && (actual - expected).abs() > 8) {
          throw const FormatException(
            'Длительность записи отличается от заявленной. Выберите другую версию.',
          );
        }
      }
      final safeTitle = track.title
          .replaceAll(RegExp(r'[\x00-\x1f\\/:*?"<>|]'), ' ')
          .trim();
      final name =
          '${safeTitle.isEmpty ? 'track' : String.fromCharCodes(safeTitle.runes.take(100))}.${file.path.split('.').last}';
      if (_cancelled) throw const FormatException('Загрузка отменена');
      onSaving?.call();
      final song = await archive.import(
        file,
        name,
        title: track.title,
        artists: track.artists,
        source: link.service,
        catalogMetadata: link.needsRecording,
      );
      if (video && song.video == null) {
        // --keep-video can also leave separate DASH streams (track.fNNN.*).
        // Use the complete source whose audio yt-dlp extracted for this song.
        try {
          for (final ext in ['mkv', 'mp4', 'webm']) {
            final input = File('${dir.path}/track.$ext');
            if (await input.exists()) {
              return await archive.saveVideo(
                song,
                (output) => _splitVideo(input, output),
              );
            }
          }
        } on Exception {
          // Keep playable audio when video is unavailable or the disk is full.
        }
      }
      return link.needsRecording
          ? archive.addSourceTag(song, track.recording!.service)
          : song;
    } on DownloadFailure catch (e) {
      if (!_cancelled) {
        await logDownloadFailure(source, e.issue, directory: logDirectory);
      }
      rethrow;
    } on ProcessException {
      throw const MissingDownloader();
    } finally {
      _process = null;
      _android = null;
      await dir.delete(recursive: true);
    }
  }

  Future<void> _splitVideo(File input, File output) async {
    final process = await runtime.ffmpeg([
      '-nostdin',
      '-v',
      'error',
      '-y',
      '-protocol_whitelist',
      'file',
      '-i',
      input.path,
      '-map',
      '0:V:0',
      '-an',
      '-c:v',
      'copy',
      '-map_metadata',
      '-1',
      '-map_chapters',
      '-1',
      '-f',
      'matroska',
      output.path,
    ]);
    _process = process;
    final timer = Timer(
      const Duration(minutes: 2),
      () => process.kill(ProcessSignal.sigkill),
    );
    try {
      await Future.wait([
        process.stdout.drain<void>(),
        process.stderr.drain<void>(),
      ]);
      if (await process.exitCode != 0 || _cancelled) {
        throw DownloadFailure(DownloadIssue.conversion);
      }
    } finally {
      timer.cancel();
      _process = null;
    }
  }

  void _readProgress(String line) {
    if (!line.startsWith('MB:') || _cancelled) return;
    final fields = line.split(':');
    if (fields.length < 4) return;
    final bytes = int.tryParse(fields[1]);
    final size = int.tryParse(fields[2]) ?? int.tryParse(fields[3]);
    if (bytes == null || bytes < 0) return;
    // A DASH download starts counting from zero again for the second stream.
    if (fields.length >= 5 && fields[4] != _format) {
      _completedBytes += _streamBytes;
      _format = fields[4];
    }
    _streamBytes = bytes;
    onProgress?.call(
      _completedBytes + bytes,
      size == null ? null : _completedBytes + size,
    );
  }
}

// Keep the extractor process and its callbacks out of the isolate closure.
Future<int?> audioSeconds(String path) => Isolate.run(() {
  try {
    final file = File(path);
    if (path.toLowerCase().endsWith('.m4a')) {
      final input = file.openSync();
      try {
        if (MP4Parser.canUserParser(input)) {
          final parser = MP4Parser();
          try {
            parser.parse(input);
          } catch (_) {
            // Some M4A tags fail after the movie header was read. Its
            // duration is still usable for matching recordings and lyrics.
          }
          return parser.tags.duration?.inSeconds;
        }
      } finally {
        input.closeSync();
      }
    }
    return readMetadata(file, getImage: false).duration?.inSeconds;
  } catch (_) {
    return null;
  }
});
