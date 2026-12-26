import 'dart:async';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'archive.dart';
import 'peer.dart';
import 'download_failure.dart';
import 'lyrics.dart';
import 'music_links.dart';
import 'public_api.dart';

part 'import_queue.dart';

enum DownloadState {
  queued('В очереди'),
  searching('Поиск записи'),
  receiving('Загрузка'),
  verifying('Проверка файла'),
  cover('Загрузка обложки'),
  lyrics('Поиск текста в LRCLIB'),
  done('Скачано'),
  local('На устройстве'),
  cancelled('Отменено'),
  failed('Ошибка');

  const DownloadState(this.label);
  final String label;
}

class DownloadItem {
  Song? song;
  final ImportEntry? entry;
  String get title => entry?.track.title ?? song!.title;
  String get artist => entry?.track.artists.join(' • ') ?? song!.artist;
  String? source;
  DownloadState state;
  int received = 0;
  int? total;
  String? error;
  String? lyricsStatus;
  String? coverStatus;
  String? videoStatus;
  YouTubeBrowser _browser = YouTubeBrowser.none;
  String? usedBrowser;
  bool needsVerification = false;
  bool browserError = false;
  DownloadItem(Song source, Song? local)
    : entry = null,
      song = source,
      total = source.transferSize(local),
      state = source.needsTransfer(local)
          ? DownloadState.queued
          : DownloadState.local;
  DownloadItem._import(ImportEntry request)
    : entry = request,
      state = DownloadState.queued;

  bool get cancellable =>
      state == DownloadState.queued ||
      state == DownloadState.receiving ||
      state == DownloadState.searching;
  bool get retryable =>
      state == DownloadState.failed || state == DownloadState.cancelled;
  bool get ready => state == DownloadState.done || state == DownloadState.local;
  double? get progress => ready
      ? 1
      : (total ?? 0) > 0
      ? (received / total!).clamp(0, 1)
      : null;
}

class DownloadBatch {
  final String name;
  final List<DownloadItem> items;
  final Map<String, Set<String>> playlists;
  final Peer Function()? _connect;
  final Uri? _server;
  final String? deviceId;
  final _blocked = <Service, FormatException>{};
  bool verificationShown = false;
  Iterable<DownloadItem> get verificationItems => items.where(
    (item) => item.state == DownloadState.failed && item.needsVerification,
  );
  bool _lyricsOffline = false;
  bool get importing => items.first.entry != null;
  String? playlistError;
  bool finished = false;
  int _cursor = 0;
  DownloadBatch._(
    this.name,
    this.items,
    this.playlists,
    this._connect,
    this._server,
    this.deviceId,
  );

  int get ready => items.where((i) => i.ready).length;
  int get failed => items.where((i) => i.state == DownloadState.failed).length;
  int get cancelled =>
      items.where((i) => i.state == DownloadState.cancelled).length;
  int get bytes => items.fold(0, (sum, i) => sum + i.received);
  int? get size {
    var sum = 0;
    for (final item in items) {
      if (item.state == DownloadState.local) continue;
      if (item.total == null) return null;
      sum += item.total!;
    }
    return sum;
  }

  double get progress {
    final total = size;
    if (total != null && total > 0) return (bytes / total).clamp(0, 1);
    return items.fold<double>(0, (sum, i) => sum + (i.progress ?? 0)) /
        items.length;
  }
}

/// One writer at a time. Sources are reopened for each file, so cancellation
/// cannot kill other requests and retries can use a device's new LAN address.
class DownloadQueue extends ChangeNotifier {
  final Archive archive;
  final VoidCallback? onLibraryChanged;
  final FetchText fetchLyrics;
  final Artwork artwork;
  final void Function(Song, Lyrics)? onLyricsSaved;
  final List<DownloadBatch> batches = [];
  DownloadQueue(
    this.archive, {
    this.onLibraryChanged,
    this.fetchLyrics = publicText,
    this.artwork = const Artwork(),
    this.onLyricsSaved,
  });
  DownloadItem? current;
  int speed = 0;
  bool _running = false, _disposed = false;
  Completer<void>? _pause, _idle;
  VoidCallback? _disconnect;
  bool get active => _running;
  bool get paused => _pause != null;
  bool get pauseAfterTrack =>
      paused && current?.entry != null && current?.entry?.match == null;
  Future<void> get idle => _idle?.future ?? Future.value();
  DownloadBatch? get pending => batches.where((b) => !b.finished).firstOrNull;
  bool get hasErrors =>
      batches.any((b) => b.playlistError != null || b.failed > 0);

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  void enqueue(
    String name,
    TransferCatalog selection, {
    Peer Function()? connect,
    String? deviceId,
  }) {
    if (_disposed || selection.songs.isEmpty) return;
    final items = [
      for (final song in selection.songs)
        DownloadItem(song, archive.local[song.id]),
    ];
    batches.add(
      DownloadBatch._(
        name,
        items,
        selection.playlists,
        connect,
        archive.server,
        deviceId,
      ),
    );
    _start();
  }

  void _start() {
    if (!_running) {
      _running = true;
      _idle = Completer<void>();
      scheduleMicrotask(_drain);
    }
    _notify();
  }

  void togglePause() {
    if (!active) return;
    if (paused) {
      _resume();
    } else {
      _pause = Completer<void>();
      speed = 0;
    }
    _notify();
  }

  void _resume() {
    _pause?.complete();
    _pause = null;
  }

  void cancel(DownloadBatch batch, [DownloadItem? only]) {
    for (final item in only == null ? batch.items : [only]) {
      if (!item.cancellable) continue;
      item.state = DownloadState.cancelled;
      item._browser = YouTubeBrowser.none;
      if (item == current) _disconnect?.call();
    }
    // Wake the reader even if it is waiting on a paused chunk.
    if (paused) {
      _resume();
      if (batches.any(
        (b) => !b.finished && b.items.any((i) => i.cancellable),
      )) {
        _pause = Completer<void>();
      }
    }
    _notify();
  }

  void retry(DownloadBatch batch, [DownloadItem? only]) =>
      _retry(batch, only == null ? batch.items : [only]);

  void retryYouTube(DownloadBatch batch, {required YouTubeBrowser browser}) =>
      _retry(batch, batch.verificationItems.toList(), browser: browser);

  void _retry(
    DownloadBatch batch,
    List<DownloadItem> items, {
    YouTubeBrowser browser = YouTubeBrowser.none,
  }) {
    if (_disposed ||
        !batch.finished ||
        !batches.contains(batch) ||
        items.isEmpty) {
      return;
    }
    // Keep the currently running batch first when retrying an older one.
    batches.remove(batch);
    batches.add(batch);
    for (final item in items) {
      if (item.retryable) {
        item._browser = browser;
        item.usedBrowser = null;
        item.needsVerification = false;
        item.browserError = false;
        item.state = DownloadState.queued;
        item.error = null;
        item.received = 0;
      }
    }
    batch.finished = false;
    batch._blocked.clear();
    batch._lyricsOffline = false;
    batch.playlistError = null;
    batch._cursor = 0;
    _start();
  }

  void clearFinished() {
    batches.removeWhere(
      (batch) =>
          batch.finished && batch.failed == 0 && batch.playlistError == null,
    );
    _notify();
  }

  void remove(DownloadBatch batch) {
    if (batch.finished) batches.remove(batch);
    _notify();
  }

  Future<void> _drain() async {
    try {
      while (!_disposed) {
        final batch = pending;
        if (batch == null) break;
        while (!_disposed && batch._cursor < batch.items.length) {
          final item = batch.items[batch._cursor];
          if (item.state == DownloadState.queued && paused) {
            await _pause!.future;
            continue;
          }
          batch._cursor++;
          if (item.state != DownloadState.queued) continue;
          if (item.entry == null &&
              !item.song!.needsTransfer(archive.local[item.song!.id])) {
            item.state = DownloadState.local;
            continue;
          }
          await _download(batch, item);
        }
        if (_disposed) break;
        try {
          if (batch.playlists.isNotEmpty) {
            // Even if a clip fails, a verified audio file can be played.
            final ready = batch.items
                .where((i) => archive.local.containsKey(i.song!.id))
                .map((i) => i.song!.id)
                .toSet();
            await archive.mergePlaylists(
              batch.playlists.map(
                (name, ids) =>
                    MapEntry(name, ids.where(ready.contains).toSet()),
              ),
            );
          }
        } catch (_) {
          batch.playlistError =
              'Не удалось сохранить плейлисты. Проверьте место на диске.';
        }
        batch.finished = true;
        _notify();
      }
    } finally {
      _resume();
      _running = false;
      _idle?.complete();
      _notify();
      if (!_disposed) onLibraryChanged?.call();
    }
  }

  Future<void> _download(DownloadBatch batch, DownloadItem item) async {
    current = item;
    item.state = DownloadState.receiving;
    speed = 0;
    _notify();
    try {
      _check(item);
      if (item.entry != null) {
        await _importTrack(batch, item, item.entry!);
      } else {
        await _transfer(batch, item, item.song!);
      }
      item.state = DownloadState.done;
      item.total = item.received;
    } catch (error) {
      if (item.state != DownloadState.cancelled) {
        item.state = DownloadState.failed;
        item.error = switch (error) {
          FileSystemException() => 'Проверьте место на диске и доступ к папке',
          HandshakeException() => 'Не удалось проверить сертификат устройства',
          HttpException() =>
            'Файл недоступен. Проверьте доступ или срок действия ссылки',
          FormatException() => error.message,
          SocketException() =>
            'Нет связи с источником. Проверьте сеть и повторите загрузку',
          _ => 'Не удалось обработать запись. Повторите загрузку.',
        };
      }
    } finally {
      item._browser = YouTubeBrowser.none;
      _disconnect?.call();
      _disconnect = null;
      current = null;
      speed = 0;
      _notify();
    }
  }

  Future<void> _transfer(
    DownloadBatch batch,
    DownloadItem item,
    Song song,
  ) async {
    void setLength(int n) => item.total =
        n +
        song.attachments.values.fold<int>(0, (sum, info) => sum + info.size);
    late final Future<Stream<List<int>>> Function(Attachment?) open;
    final connect = batch._connect;
    if (connect != null) {
      final peer = connect();
      _disconnect = peer.close;
      open = (kind) => kind == null
          ? peer.track(song, setLength)
          : peer.attachment(song, kind);
    } else {
      if (archive.server != batch._server) {
        throw const FormatException('Подключите исходный домашний архив');
      }
      final client = HttpClient()
        ..connectionTimeout = const Duration(seconds: 10);
      _disconnect = () => client.close(force: true);
      open = (kind) => kind == null
          ? archive.openDownload(song, client, setLength)
          : archive.openAttachment(song, kind, client);
    }
    item.total = song.transferSize(archive.local[song.id]);
    await archive.receiveSong(
      song,
      (kind) async {
        _check(item);
        item.state = DownloadState.receiving;
        if (kind != null) {
          item.source = kind.label;
          item.total =
              item.received + song.transferSize(archive.local[song.id])!;
        }
        _notify();
        _check(item);
        return _meter(item, await open(kind));
      },
      onSaved: (kind) {
        item.source = null;
        if (kind == Attachment.cover) item.coverStatus = 'Обложка сохранена';
        if (kind == Attachment.video) item.videoStatus = 'С видео';
      },
      onVerify: () {
        _check(item);
        item.state = DownloadState.verifying;
        _notify();
      },
    );
  }

  void _check(DownloadItem item) {
    if (_disposed || item.state == DownloadState.cancelled) {
      throw const HttpException('Загрузка отменена');
    }
  }

  Stream<List<int>> _meter(DownloadItem item, Stream<List<int>> data) async* {
    final watch = Stopwatch()..start();
    var previous = item.received;
    await for (final chunk in data) {
      _check(item);
      while (paused) {
        await _pause!.future;
        _check(item);
        watch.reset();
        previous = item.received;
      }
      final first = item.received == 0;
      item.received += chunk.length;
      if (watch.elapsedMilliseconds >= 200) {
        speed = (item.received - previous) * 1000 ~/ watch.elapsedMilliseconds;
        previous = item.received;
        watch.reset();
        _notify();
      } else if (first) {
        _notify();
      }
      yield chunk;
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _resume();
    _disconnect?.call();
    super.dispose();
  }
}
