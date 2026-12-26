import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:musicbox/archive.dart';
import 'package:musicbox/design.dart';
import 'package:musicbox/download_failure.dart';
import 'package:musicbox/download_manager.dart';
import 'package:musicbox/downloads.dart';
import 'package:musicbox/import_dialog.dart';
import 'package:musicbox/lyrics.dart';
import 'package:musicbox/music_links.dart';
import 'package:musicbox/playback.dart';
import 'bundle.dart';

const spotifyUrl =
    'https://open.spotify.com/playlist/5bvtjp7cDcIi4hVXXMyoAW?si=657e6f22a2684acd';
const page = '''<script id="__NEXT_DATA__" type="application/json">
{"props":{"pageProps":{"state":{"data":{"entity":{"title":"D","trackList":[
{"title":"Happy Nation","subtitle":"Ace of Base","duration":255413,"audioPreview":{"url":"https://example.org/30s.mp3"}},
{"title":"Ich will","subtitle":"Rammstein","duration":217106,"audioPreview":null}
]}}}}}}</script>''';
const recording = Recording(
  'https://soundcloud.com/aceofbaseofficial/04-ace-of-base-happy-nation',
  'Ace of Base - Happy Nation',
  'Ace of Base (Official)',
  255,
);
const video = Recording('WbEBhpSY65w', 'Ich will', 'Rammstein Official', 218);

class _Library extends Archive {
  _Library() : super(Directory.systemTemp);
  @override
  Future<Song> addSourceTag(Song song, Service source) async => song;
  @override
  Future<void> addToPlaylist(String name, List<Song> songs) async {
    (playlists[name] ??= {}).addAll(songs.map((s) => s.id));
  }
}

class _Task extends AudioDownload {
  final List<Service> queries = [];
  final downloads = <Recording>[];
  Completer<void>? waiting;
  bool blockVideo = false;
  @override
  Future<List<Recording>> search(
    LinkedTrack track,
    Service service, {
    String executable = 'yt-dlp',
  }) async {
    queries.add(service);
    await waiting?.future;
    if (service == Service.youtube && blockVideo) {
      throw DownloadFailure(DownloadIssue.verification);
    }
    return service == Service.soundcloud ? [recording] : [video];
  }

  @override
  Future<Song> downloadAudio(
    MusicLink link,
    LinkedTrack track,
    Archive archive, {
    String executable = 'yt-dlp',
  }) async {
    final choice = track.recording!;
    downloads.add(choice);
    onProgress?.call(50, 100);
    onSaving?.call();
    final id = (choice == video ? 'a' : 'b') * 64;
    return archive.local[id] = Song(
      id,
      'test.mp3',
      track.title,
      track.artists,
      File('test.mp3'),
    );
  }
}

void main() {
  final link = MusicLink.parse(spotifyUrl);
  late DownloadQueue queue;
  late _Task task;
  late List<LinkedTrack> tracks;
  ImportEntry request(LinkedTrack t) =>
      ImportEntry(t, link: link, playlist: 'D', createDownload: () => task);
  setUp(() async {
    queue = DownloadQueue(
      _Library(),
      artwork: Artwork(
        image: (_) async => throw const HttpException('offline'),
      ),
    );
    task = _Task();
    tracks = (await link.resolve(fetch: (_) async => page)).tracks;
  });
  tearDown(() {
    queue.dispose();
    queue.archive.http.close();
  });

  test('Spotify duration, full recording ranking and safe search results', () {
    expect(tracks.map((t) => t.seconds), [255, 217]);
    expect(recording.score(tracks.first), greaterThan(0));
    expect(video.score(tracks.last), greaterThan(0));
    for (final other in [
      const Recording('WbEBhpSY65w', 'Ich will', 'Other', 217),
      const Recording('WbEBhpSY65w', 'Ich will (Live)', 'Rammstein', 217),
      const Recording(
        'WbEBhpSY65w',
        'Rammstein - Ich will (instrumental)',
        'Other',
        217,
      ),
      const Recording('WbEBhpSY65w', 'Ich will', 'Rammstein', 247),
    ]) {
      expect(other.score(tracks.last), 0);
    }
    final choices = recordingResults(tracks.first, '''
{"webpage_url":"https://example.org/user/song","duration":255,"title":"Happy Nation"}
{"webpage_url":"https://soundcloud.com/user/song","duration":30,"title":"Happy Nation"}
{"webpage_url":"${recording.id}","duration":255.459,"title":"Happy Nation","uploader":"Ace of Base"}
''', soundcloud: true);
    expect(choices.single.url, recording.url);
  });

  test(
    'Spotify imports opt into timed lyrics, keep manual edits and survive an offline provider',
    () async {
      final root = await Directory.systemTemp.createTemp('mb-import-lyrics');
      addTearDown(() => root.delete(recursive: true));
      final archive = Archive(await root.createTemp('library'));
      addTearDown(archive.http.close);
      final audio = File('${root.path}/sample.m4a');
      final generated = await Process.run(bundle.tool('ffmpeg'), [
        '-loglevel',
        'error',
        '-f',
        'lavfi',
        '-i',
        'sine=duration=4',
        audio.path,
      ]);
      expect(generated.exitCode, 0, reason: generated.stderr.toString());
      // Broken trailing metadata must not discard the valid movie duration.
      await audio.writeAsBytes([
        0,
        0,
        0,
        4,
        117,
        100,
        116,
        97,
      ], mode: FileMode.append);
      expect(await audioSeconds(audio.path), 4);
      final deck = Playback(fail);
      addTearDown(deck.dispose);
      int calls = 0;
      final transfers = DownloadQueue(
        archive,
        onLyricsSaved: deck.showSavedLyrics,
        fetchLyrics: (url) async {
          calls++;
          expect(url.host, 'lrclib.net');
          expect(url.queryParameters, {
            'track_name': 'Happy Nation',
            'artist_name': 'Ace of Base',
          });
          if (calls == 2) throw const SocketException('offline');
          return '''[
            {"trackName":"Happy Nation","artistName":"Ace of Base","duration":255,"syncedLyrics":"[00:00]Wrong duration"},
            {"trackName":"Happy Nation","artistName":"Ace of Base","duration":4,"syncedLyrics":"[00:01]Test"}
          ]''';
        },
      );
      addTearDown(transfers.dispose);
      Future<DownloadItem> runImport({bool lyrics = true}) async {
        transfers.enqueueImport('Spotify', [
          ImportEntry(
            tracks.first,
            link: link,
            playlist: 'D',
            file: audio,
            filename: 'sample.m4a',
            downloadLyrics: lyrics,
          ),
        ]);
        await transfers.idle;
        final item = transfers.batches.last.items.single;
        expect(item.ready, isTrue, reason: item.error);
        return item;
      }

      final original = await runImport(lyrics: false);
      expect(calls, 0);
      final song = original.song!;
      deck.current = song;
      final file = lyricsFile(song);
      expect(await file.exists(), isFalse);
      expect((await runImport()).lyricsStatus, contains('LRCLIB'));
      expect(await file.readAsString(), '[00:01]Test');
      expect(deck.lyrics!.at(const Duration(seconds: 1)), 'Test');
      expect(deck.autoLyrics, isFalse);
      await deck.saveLyrics(song, '[00:01]Manual');
      await runImport();
      expect(await file.readAsString(), '[00:01]Manual');
      expect(calls, 1);
      await file.delete();
      expect((await runImport()).lyricsStatus, 'LRCLIB недоступен');
      expect(await file.exists(), isFalse);
      expect(archive.playlists['D'], {song.id});
    },
    skip: Platform.environment['MUSICBOX_NATIVE_TEST'] != '1',
  );

  test(
    'device files and manual replacements share storage and the import queue',
    () async {
      final dir = await Directory.systemTemp.createTemp('mb-import-');
      addTearDown(() => dir.delete(recursive: true));
      final archive = Archive(dir);
      addTearDown(archive.http.close);
      final transfers = DownloadQueue(archive);
      addTearDown(transfers.dispose);
      final file = await File(
        '${dir.path}/source.mp3',
      ).writeAsBytes([1, 2, 3, 4]);
      transfers.enqueueImport('Файлы с устройства', [
        ImportEntry(
          LinkedTrack('source.mp3', []),
          file: file,
          filename: 'source.mp3',
        ),
      ]);
      transfers.enqueueImport('Spotify · D', [
        ImportEntry(
          tracks.first,
          link: link,
          playlist: 'D',
          file: file,
          filename: 'source.mp3',
        ),
      ]);
      await transfers.idle;
      expect(transfers.batches.map((b) => b.ready), [1, 1]);
      final song = archive.local.values.single;
      expect(song.tags, contains('Spotify'));
      expect(archive.playlists['D'], {song.id});
      expect(await song.file!.readAsBytes(), await file.readAsBytes());
    },
  );

  test(
    'YouTube challenge defers that source only and retry skips saved recordings',
    () async {
      task.blockVideo = true;
      queue.enqueueImport('D', [
        request(tracks.last),
        request(tracks.first),
        request(tracks.last),
      ]);
      await queue.idle;
      final batch = queue.batches.single;
      expect(batch.ready, 1);
      expect(batch.failed, 2);
      expect(task.queries.where((s) => s == Service.youtube), hasLength(1));
      expect(task.downloads, [recording]);
      task.blockVideo = false;
      queue.retry(batch);
      await queue.idle;
      expect(batch.ready, 3);
      expect(queue.archive.playlists['D'], hasLength(2));
      expect(task.downloads, [recording, video]);
      expect(task.keepVideo, isFalse);
      expect(batch.items.every((item) => item.videoStatus == null), isTrue);
    },
  );

  test(
    'cancel during search never saves a track or continues to the next provider',
    () async {
      final started = Completer<void>();
      task.waiting = Completer<void>();
      queue.addListener(() {
        if (queue.current?.state == DownloadState.searching &&
            !started.isCompleted) {
          started.complete();
        }
      });
      queue.enqueueImport('D', [request(tracks.last)]);
      await started.future;
      queue.cancel(queue.batches.single);
      task.waiting!.complete();
      await queue.idle;
      expect(task.cancelled, isTrue);
      expect(task.queries, [Service.soundcloud]);
      expect(queue.batches.single.cancelled, 1);
      expect(queue.archive.playlists, isEmpty);
    },
  );

  testWidgets('paste switches source and keeps separate link drafts', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: musicTheme(),
        home: ImportDialog(queue, fetch: (_) async => page),
      ),
    );
    final field = find.byType(TextField);
    await tester.enterText(field, spotifyUrl);
    await tester.pumpAndSettle();
    expect(find.textContaining('Поиск аудио'), findsOneWidget);
    await tester.tap(find.text('Без браузера'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Firefox').last);
    await tester.pumpAndSettle();
    expect(find.textContaining('последнего активного'), findsOneWidget);
    await tester.tap(find.text('YouTube'));
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(field).controller!.text, isEmpty);
    await tester.tap(find.text('Spotify'));
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(field).controller!.text, spotifyUrl);
    expect(find.text('Без браузера'), findsOneWidget);
    expect(find.textContaining('последнего активного'), findsNothing);
    await tester.tap(find.text('Проверить'));
    await tester.pumpAndSettle();
    expect(find.text('Скачать · 2'), findsOneWidget);
    final lyrics = find.byType(CheckboxListTile);
    expect(tester.widget<CheckboxListTile>(lyrics).value, isFalse);
    await tester.ensureVisible(lyrics);
    await tester.tap(lyrics);
    await tester.pumpAndSettle();
    expect(tester.widget<CheckboxListTile>(lyrics).value, isTrue);
  });

  testWidgets(
    'cancelling experimental Yandex selection clears browser access',
    (tester) async {
      await tester.pumpWidget(MaterialApp(home: ImportDialog(queue)));
      await tester.enterText(find.byType(TextField), spotifyUrl);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Без браузера'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Google Chrome').last);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Google Chrome'));
      await tester.pumpAndSettle();
      final yandex = find.text('Яндекс Браузер (эксп.)').last;
      await tester.ensureVisible(yandex);
      await tester.pumpAndSettle();
      await tester.tap(yandex);
      await tester.pumpAndSettle();
      expect(find.textContaining('browser://version'), findsOneWidget);
      await tester.tap(find.text('Отмена'));
      await tester.pumpAndSettle();
      expect(find.text('Без браузера'), findsOneWidget);
      expect(find.textContaining('последнего активного'), findsNothing);
      expect(queue.batches, isEmpty);
    },
  );

  testWidgets(
    'minimize during search, pause between tracks and select recording for a failed row',
    (tester) async {
      tester.view.physicalSize = const Size(390, 820);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MaterialApp(
          theme: musicTheme(),
          home: Scaffold(
            body: Builder(
              builder: (ctx) => TextButton(
                onPressed: () => showDownloads(ctx, queue),
                child: const Text('Открыть'),
              ),
            ),
          ),
        ),
      );
      task.waiting = Completer<void>();
      queue.enqueueImport('D', [request(tracks.first), request(tracks.last)]);
      await tester.tap(find.text('Открыть'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await tester.tap(find.byTooltip('Пауза'));
      await tester.pumpAndSettle();
      expect(find.text('Пауза после текущего трека'), findsOneWidget);
      await tester.tap(find.byTooltip('Свернуть'));
      await tester.pumpAndSettle();
      task.waiting!.complete();
      await tester.pumpAndSettle();
      expect(queue.active, isTrue);
      expect(queue.batches.single.ready, 1);
      task.blockVideo = true;
      queue.togglePause();
      await tester.pumpAndSettle();
      expect(queue.batches.single.failed, 1);
      task.blockVideo = false;
      await tester.tap(find.text('Открыть'));
      await tester.pumpAndSettle();
      expect(find.text('YouTube просит войти'), findsOneWidget);
      await tester.tap(find.text('Выбрать запись'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Найти на YouTube'));
      await tester.pumpAndSettle();
      await tester.tap(find.textContaining('Rammstein Official'));
      await tester.pumpAndSettle();
      expect(queue.batches.single.ready, 2);
      expect(task.downloads, [recording, video]);
    },
  );
}
