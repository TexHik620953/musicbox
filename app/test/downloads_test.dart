import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:musicbox/archive.dart';
import 'package:musicbox/design.dart';
import 'package:musicbox/download_manager.dart';
import 'package:musicbox/downloads.dart';
import 'package:musicbox/peer.dart';
import 'package:musicbox/transfer_picker.dart';

// Widget tests install a 400 stub. Only the loopback integration tests use IO.
class _Loopback extends HttpOverrides {}

void loopbackTest(String name, Future<void> Function() body) =>
    test(name, () => HttpOverrides.runWithHttpOverrides(body, _Loopback()));

Song song(String name, List<String> tags) => Song.parse({
  'ID': sha256.convert(utf8.encode(name)).toString(),
  'Name': '$name.mp3',
  'Title': name,
  'Artists': ['Alpha', if (name == 'Blue') 'Beta'],
  'Tags': tags,
  'Size': name.length,
});

void main() {
  final red = song('Red', ['Live']),
      blue = song('Blue', ['Live', 'Jazz']),
      other = song('Other', ['Jazz']);
  final all = TransferCatalog(
    [red, blue, other, red],
    playlists: {
      'Дорога': {blue.id, red.id, 'hidden'},
      'Вечер': {blue.id, other.id},
      'Пусто': {'hidden'},
    },
  );

  test(
    'legacy and restricted invitations do not leak unrelated memberships',
    () {
      final legacy = TransferCatalog.parse({
        'songs': [red.toJson()],
        'playlist': 'Рок',
      });
      expect(legacy.playlists, {
        'Рок': {red.id},
      });
      final restricted = all.subset({red.id}, {'Дорога'});
      expect(restricted.songs, [red]);
      expect(restricted.playlists, {
        'Дорога': {red.id},
      });
      expect(jsonEncode(restricted), isNot(contains(blue.id)));
      expect(jsonEncode(restricted), isNot(contains('Вечер')));
      expect(all.songs.length, 3);
    },
  );

  loopbackTest(
    'TLS queue copies playlist order, merges local files and skips repeats',
    () async {
      final root = await Directory.systemTemp.createTemp('mb-transfers-');
      addTearDown(() => root.delete(recursive: true));
      final a = Archive(await root.createTemp('from'));
      final b = Archive(await root.createTemp('to'));
      addTearDown(a.http.close);
      addTearDown(b.http.close);
      for (final track in [red, blue, other]) {
        await a.store(track, Stream.value(utf8.encode(track.title)));
        if (track != blue) {
          await b.store(track, Stream.value(utf8.encode(track.title)));
        }
      }
      await b.addToPlaylist('Дорога', [other]);
      final share = await Share.start(
        InternetAddress.loopbackIPv4,
        [a.local[red.id]!, a.local[blue.id]!],
        playlists: {
          'Дорога': {blue.id, red.id, other.id},
          'Отдельный': {red.id},
          'Не передавать': {other.id},
        },
      );
      addTearDown(share.close);
      final client = Peer(share.invitation);
      addTearDown(client.close);
      final data = await client.preview();
      expect(data.playlists.keys, ['Дорога', 'Отдельный']);
      final queue = DownloadQueue(b);
      addTearDown(queue.dispose);
      var requests = 0;
      Peer connect() {
        requests++;
        return Peer(share.invitation);
      }

      queue.enqueue('Сеть', data, connect: connect);
      queue.enqueue('Повтор', data, connect: connect);
      await queue.idle;
      expect(requests, 1);
      expect(queue.batches.first.bytes, blue.size);
      expect(queue.batches.first.progress, 1);
      expect(
        queue.batches.last.items.every((i) => i.state == DownloadState.local),
        isTrue,
      );
      final reopened = Archive(b.dir);
      addTearDown(reopened.http.close);
      await reopened.load();
      expect(reopened.local.length, 3);
      expect(reopened.playlists['Дорога']!.toList(), [
        other.id,
        blue.id,
        red.id,
      ]);
      expect(reopened.playlists['Отдельный'], {red.id});
      expect(reopened.local[blue.id]!.tags, ['Live', 'Jazz']);
    },
  );

  loopbackTest(
    'repair old covers and missing clips, retry just the damaged file',
    () async {
      final root = await Directory.systemTemp.createTemp('mb-repair-');
      addTearDown(() => root.delete(recursive: true));
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      final requests = <String>[];
      final png = await File('assets/musicbox.png').readAsBytes();
      final video = utf8.encode('clip');
      final source = Song.parse({
        ...red.toJson(),
        'CoverHash': sha256.convert(png).toString(),
        'CoverSize': png.length,
        'VideoHash': sha256.convert(video).toString(),
        'VideoSize': video.length,
      });
      server.listen((req) async {
        final kind = req.uri.pathSegments.last;
        requests.add(kind);
        final bytes = kind == 'cover' ? png : video;
        req.response.add(
          requests.length == 1 ? List.filled(bytes.length, 0) : bytes,
        );
        await req.response.close();
      });
      final archive = Archive(root)
        ..server = Uri.parse('http://127.0.0.1:${server.port}');
      addTearDown(archive.http.close);
      await archive.store(red, Stream.value(utf8.encode('Red')));
      await archive.saveCover(archive.local[red.id]!, [1, 2, 3]);
      final queue = DownloadQueue(archive);
      addTearDown(queue.dispose);
      queue.enqueue('Архив', TransferCatalog([source]));
      final batch = queue.batches.single;
      await queue.idle;
      expect(batch.failed, 1);
      expect(batch.items.single.error, contains('SHA-256'));
      expect(await archive.local[red.id]!.cover!.readAsBytes(), [1, 2, 3]);
      expect(await archive.local[red.id]!.video!.readAsBytes(), video);
      queue.retry(batch);
      await queue.idle;
      expect(batch.ready, 1);
      expect(await archive.local[red.id]!.cover!.readAsBytes(), png);
      expect(await archive.local[red.id]!.video!.readAsBytes(), video);
      expect(
        root.listSync().where(
          (f) => f.path.endsWith('.part') || f.path.endsWith('.bak'),
        ),
        isEmpty,
      );
      await archive.local[red.id]!.video!.delete();
      final reopened = Archive(root)..server = archive.server;
      addTearDown(reopened.http.close);
      await reopened.load();
      expect(source.transferSize(reopened.local[red.id]), video.length);
      await reopened.download(source);
      await reopened.download(source);
      expect(requests, ['cover', 'video', 'cover', 'video']);
      expect(await reopened.local[red.id]!.file!.readAsString(), 'Red');
    },
  );

  loopbackTest(
    'archive queue verifies bytes, continues on failure, retries only missing files',
    () async {
      final root = await Directory.systemTemp.createTemp('mb-retries-');
      addTearDown(() => root.delete(recursive: true));
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      final requests = <String>[];
      server.listen((req) async {
        final id = req.uri.pathSegments.last;
        requests.add(id);
        req.response.write(
          requests.length == 1
              ? 'bad'
              : all.songs.singleWhere((s) => s.id == id).title,
        );
        await req.response.close();
      });
      final archive = Archive(root)
        ..server = Uri.parse('http://127.0.0.1:${server.port}');
      addTearDown(archive.http.close);
      final queue = DownloadQueue(archive);
      addTearDown(queue.dispose);
      queue.enqueue('Архив', all);
      final batch = queue.batches.single;
      queue.togglePause();
      queue.cancel(batch, batch.items.last);
      expect(queue.paused, isTrue);
      queue.togglePause();
      await queue.idle;
      expect(batch.items.first.error, contains('SHA-256'));
      expect(batch.cancelled, 1);
      expect(batch.failed, 1);
      expect(archive.local.keys, [blue.id]);
      expect(archive.playlists['Дорога'], {blue.id});
      expect(root.listSync().any((f) => f.path.endsWith('.part')), isFalse);
      queue.retry(batch);
      await queue.idle;
      expect(requests, [red.id, blue.id, red.id, other.id]);
      expect(batch.ready, 3);
      expect(batch.progress, 1);
      expect(archive.playlists, all.playlists);
      queue.clearFinished();
      expect(queue.batches, isEmpty);
    },
  );

  loopbackTest(
    'pause and cancel a live response without keeping a partial file',
    () async {
      final root = await Directory.systemTemp.createTemp('mb-cancel-');
      addTearDown(() => root.delete(recursive: true));
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      final next = Completer<void>();
      server.listen((req) async {
        req.response.bufferOutput = false;
        req.response.contentLength = 196608;
        req.response.add(List.filled(65536, 42));
        await req.response.flush();
        await next.future;
        req.response.add(List.filled(131072, 43));
        await req.response.close();
      });
      final archive = Archive(root)
        ..server = Uri.parse('http://127.0.0.1:${server.port}');
      addTearDown(archive.http.close);
      final queue = DownloadQueue(archive);
      addTearDown(queue.dispose);
      final opened = Completer<void>();
      queue.addListener(() {
        if ((queue.current?.received ?? 0) > 0 && !opened.isCompleted) {
          opened.complete();
        }
      });
      queue.enqueue('Трек', TransferCatalog([red]));
      await opened.future.timeout(
        const Duration(seconds: 3),
        onTimeout: () => fail('No progress'),
      );
      expect(queue.current!.progress, inInclusiveRange(0.000001, 1 / 3));
      queue.togglePause();
      next.complete();
      queue.cancel(queue.batches.single);
      await queue.idle.timeout(
        const Duration(seconds: 3),
        onTimeout: () => fail('Cancellation stalled'),
      );
      expect(queue.batches.single.cancelled, 1);
      expect(archive.local, isEmpty);
      expect(root.listSync(), isEmpty);
    },
  );

  testWidgets('phone can sync only extras when all audio is local', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 640);
    addTearDown(tester.view.reset);
    final archive = Archive(Directory.systemTemp)..local[red.id] = red;
    addTearDown(archive.http.close);
    final offered = Song.parse({
      ...red.toJson(),
      'VideoHash': 'a' * 64,
      'VideoSize': 1024,
      'CoverHash': 'b' * 64,
      'CoverSize': 32,
    });
    await tester.pumpWidget(
      MaterialApp(
        theme: musicTheme(),
        home: Scaffold(
          body: TransferPicker(
            'Телефон',
            TransferCatalog([offered]),
            archive,
            TransferMode.device,
          ),
        ),
      ),
    );
    await tester.tap(find.text('Полная синхронизация'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Догрузить: 1'), findsOneWidget);
    expect(find.textContaining('Обновить обложку'), findsOneWidget);
    expect(find.textContaining('Догрузить видео'), findsOneWidget);
    expect(
      tester
          .widget<FilledButton>(find.widgetWithText(FilledButton, 'Скачать'))
          .onPressed,
      isNotNull,
    );
  });

  for (final width in [320.0, 1080.0]) {
    testWidgets('select full library or combine playlist with tag at $width', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = Size(width, 720);
      addTearDown(tester.view.reset);
      final archive = Archive(Directory.systemTemp)..local[red.id] = red;
      addTearDown(archive.http.close);
      TransferCatalog? selection;
      await tester.pumpWidget(
        MaterialApp(
          theme: musicTheme(),
          home: Builder(
            builder: (ctx) => Scaffold(
              body: TextButton(
                onPressed: () async {
                  selection = await pickTransfer(
                    ctx,
                    'Телефон',
                    all,
                    archive,
                    TransferMode.device,
                  );
                },
                child: const Text('Открыть'),
              ),
            ),
          ),
        ),
      );
      Future<void> tap(String text) async {
        await tester.ensureVisible(find.text(text));
        await tester.pumpAndSettle();
        await tester.tap(find.text(text));
        await tester.pumpAndSettle();
      }

      await tap('Открыть');
      await tap('Полная синхронизация');
      expect(find.textContaining('Новых: 2'), findsOneWidget);
      await tap('Скачать');
      expect(selection!.playlists, all.playlists);
      await tap('Открыть');
      await tap('Плейлисты');
      await tap('Дорога');
      await tap('Теги');
      await tap('Jazz');
      expect(find.text('Выбрано: 3 из 3'), findsOneWidget);
      await tap('Скачать');
      expect(selection!.songs.length, 3);
      expect(selection!.playlists.keys, ['Дорога']);
      await tap('Открыть');
      await tester.enterText(find.byType(TextField), 'beta');
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Выбрать найденные'));
      await tester.pumpAndSettle();
      await tap('Скачать');
      expect(selection!.songs, [blue]);
      expect(selection!.playlists, isEmpty);
    });
  }

  testWidgets(
    'minimizing manager keeps queued tracks, pause and cancellation',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(320, 480);
      addTearDown(tester.view.reset);
      final archive = Archive(Directory.systemTemp);
      addTearDown(archive.http.close);
      final queue = DownloadQueue(archive);
      addTearDown(queue.dispose);
      queue.enqueue('Архив', TransferCatalog([red, blue]));
      queue.togglePause();
      await tester.pumpWidget(
        MaterialApp(
          theme: musicTheme(),
          home: Builder(
            builder: (ctx) => Scaffold(
              body: TextButton(
                onPressed: () => showDownloads(ctx, queue),
                child: const Text('Открыть'),
              ),
            ),
          ),
        ),
      );
      for (final open in [true, false]) {
        await tester.tap(find.text('Открыть'));
        await tester.pumpAndSettle();
        expect(find.byTooltip('Продолжить'), findsOneWidget);
        if (open) {
          await tester.tap(find.byTooltip('Свернуть'));
          await tester.pumpAndSettle();
          expect(queue.active, isTrue);
        }
      }
      await tester.tap(find.byTooltip('Отменить подборку'));
      await tester.pumpAndSettle();
      expect(queue.active, isFalse);
      expect(queue.batches.single.cancelled, 2);
      expect(find.byTooltip('Повторить незавершённые'), findsOneWidget);
      await tester.tap(find.byTooltip('Очистить завершённые'));
      await tester.pumpAndSettle();
      expect(find.text('Очередь загрузок пуста'), findsOneWidget);
    },
  );
}
