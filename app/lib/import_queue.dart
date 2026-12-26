part of 'downloads.dart';

/// A confirmed choice, independent of the dialog that created it.
class ImportEntry {
  final LinkedTrack track;
  final MusicLink? link;
  final String? playlist;
  final Song? match;
  final File? file;
  final String? filename;
  final bool forceAudio;
  final bool downloadLyrics;
  final bool keepVideo;
  final bool coverOnly;
  final String executable;
  final AudioDownload Function() createDownload;

  ImportEntry(
    this.track, {
    this.link,
    this.playlist,
    this.match,
    this.file,
    this.filename,
    this.forceAudio = false,
    this.downloadLyrics = false,
    this.keepVideo = true,
    this.coverOnly = false,
    this.executable = 'yt-dlp',
    this.createDownload = AudioDownload.new,
  });

  String get description => [
    ...track.artists,
    track.title,
    if (track.videoId != null)
      'https://www.youtube.com/watch?v=${track.videoId}'
    else if (track.recording != null)
      '${track.recording!.url}'
    else if (link?.audioSource != null)
      '${link!.audioSource}',
  ].join(' — ');
}

extension ImportQueue on DownloadQueue {
  void replaceRecording(
    DownloadBatch batch,
    DownloadItem item,
    ImportEntry entry, {
    YouTubeBrowser browser = YouTubeBrowser.none,
  }) {
    if (_disposed ||
        !batch.finished ||
        !item.retryable ||
        !batches.contains(batch)) {
      return;
    }
    final index = batch.items.indexOf(item);
    if (index < 0) return;
    batch.items[index] = DownloadItem._import(entry);
    _retry(batch, [batch.items[index]], browser: browser);
  }

  void enqueueImport(
    String name,
    List<ImportEntry> entries, {
    YouTubeBrowser browser = YouTubeBrowser.none,
  }) {
    if (_disposed || entries.isEmpty) return;
    batches.add(
      DownloadBatch._(
        name,
        [
          for (final entry in entries)
            DownloadItem._import(entry).._browser = browser,
        ],
        const {},
        null,
        archive.server,
        null,
      ),
    );
    _start();
  }

  Future<void> _importTrack(
    DownloadBatch batch,
    DownloadItem item,
    ImportEntry request,
  ) async {
    final link = request.link;
    var track = request.track;
    final file = request.file;
    if (request.coverOnly) {
      final local = archive.local[request.match?.id];
      if (local == null) {
        throw const FormatException('Трека больше нет на устройстве');
      }
      item.source = link!.service.tag;
      item.song = await _cover(item, link, track, local);
      if (item.song!.cover == null) {
        throw const FormatException('Обложка недоступна');
      }
      return;
    }
    // Another batch may have saved the same track since preview.
    final match =
        item.song ??
        request.match ??
        (file == null && !request.forceAudio && track.recording == null
            ? matchTracks([track], archive.local.values).single
            : null);
    Song song;
    if (match != null) {
      final local = archive.local[match.id];
      item.source = local == null ? 'Домашний архив' : 'На устройстве';
      if (local == null || match.missing(local).isNotEmpty) {
        await _transfer(batch, item, match);
      }
      song = archive.local[match.id]!;
    } else if (file != null) {
      item.source = 'Файл';
      item.state = DownloadState.verifying;
      _notify();
      song = await archive.import(
        file,
        request.filename!,
        title: link == null ? null : track.title,
        artists: track.artists,
        source: link?.service,
      );
      item.received = song.size ?? 0;
    } else {
      (song, track) = await _external(batch, item, request, link!);
    }
    item.song = song;
    item.state = DownloadState.verifying;
    _notify();
    if (link != null) song = await archive.addSourceTag(song, link.service);
    if (request.playlist != null) {
      await archive.addToPlaylist(request.playlist!, [song]);
    }
    if (link != null) song = await _cover(item, link, track, song);
    item.song = song;
    if (!_disposed &&
        request.downloadLyrics &&
        link?.service == Service.spotify) {
      item.state = DownloadState.lyrics;
      speed = 0;
      _notify();
      item.lyricsStatus = await _importLyrics(batch, track, song);
    }
  }

  Future<Song> _cover(
    DownloadItem item,
    MusicLink link,
    LinkedTrack track,
    Song song,
  ) async {
    if (_disposed ||
        song.file == null ||
        song.cover != null ||
        !Artwork.available(link, track)) {
      return song;
    }
    item.state = DownloadState.cover;
    speed = 0;
    _notify();
    try {
      final bytes = await artwork
          .load(link, track)
          .timeout(const Duration(seconds: 9));
      if (!_disposed && bytes != null) {
        song = await archive.saveCover(song, bytes);
      }
    } on Exception {
      // Artwork is optional, including when the library runs out of space.
    }
    if (item.entry?.coverOnly != true) {
      item.coverStatus = song.cover == null
          ? 'Обложка недоступна'
          : 'Обложка сохранена';
    }
    return song;
  }

  // A missing text or an offline lyrics service must never undo an audio import.
  Future<String> _importLyrics(
    DownloadBatch batch,
    LinkedTrack track,
    Song song,
  ) async {
    const missing = 'Нет подходящего текста';
    const offline = 'LRCLIB недоступен';
    final artist = track.artists.firstOrNull;
    if (song.file == null || artist == null || artist.isEmpty) return missing;
    try {
      if (await lyricsFile(song).exists()) return 'Текст уже есть';
      if (batch._lyricsOffline) return offline;
      final seconds = await audioSeconds(song.file!.path);
      if (_disposed || seconds == null || seconds <= 0) return missing;
      // A selected alternative can have a different timeline to Spotify.
      final text = await matchingLyrics(
        track.title,
        artist,
        Duration(seconds: seconds),
        fetch: fetchLyrics,
      ).timeout(const Duration(seconds: 6));
      if (text == null || _disposed) return missing;
      final parsed = await storeLyrics(song, text, ifMissing: () => !_disposed);
      if (parsed == null) return 'Текст уже есть';
      if (!_disposed) onLyricsSaved?.call(song, parsed);
      return 'Текст сохранён · LRCLIB';
    } on FileSystemException {
      return 'Не удалось сохранить текст';
    } on FormatException {
      return missing;
    } on Exception {
      batch._lyricsOffline = true;
      return offline;
    }
  }

  Future<(Song, LinkedTrack)> _external(
    DownloadBatch batch,
    DownloadItem item,
    ImportEntry request,
    MusicLink link,
  ) async {
    final track = request.track;
    final sources = track.recording != null
        ? [track.recording!.service]
        : link.needsRecording
        ? [Service.soundcloud, Service.youtube]
        : [link.service];
    FormatException? failure;
    for (final source in sources) {
      _check(item);
      final browser = source == Service.youtube
          ? item._browser
          : YouTubeBrowser.none;
      if (browser != YouTubeBrowser.none) item.usedBrowser = browser.label;
      final reason = batch._blocked[source];
      if (reason != null) {
        if (source == Service.youtube) _markYouTubeIssue(item, reason);
        if (failure == null) {
          item.source = source.tag;
          failure = FormatException('Отложено: ${reason.message}');
        }
        continue;
      }
      final task = request.createDownload()
        ..browser = browser
        ..keepVideo = request.keepVideo && link.service == Service.youtube;
      _disconnect = task.cancel;
      var selected = track;
      item.source = source.tag;
      item.received = 0;
      item.total = null;
      speed = 0;
      try {
        if (link.needsRecording && track.recording == null) {
          item.state = DownloadState.searching;
          _notify();
          final results = await task.search(
            track,
            source,
            executable: request.executable,
          );
          _check(item);
          final best = results.where((c) => c.score(track) > 0).firstOrNull;
          if (best == null) continue;
          selected = track.withRecording(best);
        }
        item.state = DownloadState.receiving;
        _notify();
        final timer = Stopwatch()..start();
        int previous = 0;
        task.onProgress = (bytes, total) {
          if (current != item || item.state != DownloadState.receiving) return;
          final first = item.received == 0 && bytes > 0;
          item.received = bytes;
          item.total = total;
          if (timer.elapsedMilliseconds >= 200) {
            speed =
                (bytes - previous).clamp(0, bytes) *
                1000 ~/
                timer.elapsedMilliseconds;
            timer.reset();
            previous = bytes;
            _notify();
          } else if (first) {
            _notify();
          }
        };
        task.onSaving = () {
          _check(item);
          item.state = DownloadState.verifying;
          _notify();
        };
        final saved = await task.downloadAudio(
          link,
          selected,
          archive,
          executable: request.executable,
        );
        item.received = saved.size ?? item.received;
        if (task.keepVideo) {
          item.videoStatus = saved.video == null
              ? 'Видео недоступно · сохранено аудио'
              : 'С видео';
          if (saved.video != null) {
            item.received += (await saved.video!.stat()).size;
          }
        }
        return (saved, selected);
      } on FormatException catch (e) {
        _check(item);
        if (item.state == DownloadState.verifying) rethrow;
        failure = e;
        if (e is MissingDownloader ||
            e is DownloadFailure && e.issue == DownloadIssue.space) {
          for (final provider in Service.values) {
            batch._blocked[provider] = e;
          }
          rethrow;
        }
        if (e is DownloadFailure && e.issue.pause) {
          if (source == Service.youtube) _markYouTubeIssue(item, e);
          batch._blocked[source] = e;
        }
      } finally {
        _disconnect = null;
        task.onProgress = null;
        task.onSaving = null;
      }
    }
    throw failure ??
        const FormatException(
          'Нет точного совпадения. Выберите запись вручную.',
        );
  }

  void _markYouTubeIssue(DownloadItem item, FormatException error) {
    if (error is! DownloadFailure) return;
    item.browserError = error.issue == DownloadIssue.browser;
    item.needsVerification =
        item.browserError || error.issue == DownloadIssue.verification;
  }
}
