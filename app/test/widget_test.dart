import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:musicbox/archive.dart';
import 'package:musicbox/main.dart';

void main() {
  testWidgets(
    'phone confirms local deletion, cancel and server-only track are safe',
    (tester) async {
      tester.view.physicalSize = const Size(320, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final archive = MemoryArchive();
      final song = Song.parse({
        'ID': 'a' * 64,
        'Name': 'demo.mp3',
        'Title': 'Тест',
        'Artists': ['Группа'],
      });
      archive.remote[song.id] = song;
      archive.local[song.id] = Song.parse({
        ...song.toJson(),
        'Video': true,
      }, archive.audio(song));
      await tester.pumpWidget(MaterialApp(home: Library(archive)));
      await tester.pumpAndSettle();
      Future<void> openMenu() async {
        await tester.tap(find.byTooltip('Действия с треком'));
        await tester.pumpAndSettle();
      }

      Future<void> confirm(String button) async {
        await openMenu();
        await tester.tap(find.text('Удалить с устройства'));
        await tester.pumpAndSettle();
        expect(find.textContaining('аудио, видео'), findsOneWidget);
        expect(find.textContaining('В домашнем архиве'), findsOneWidget);
        await tester.tap(find.text(button));
        await tester.pumpAndSettle();
      }

      await confirm('Отмена');
      expect(archive.local, hasLength(1));
      await confirm('Удалить');
      expect(archive.local, isEmpty);
      expect(archive.remote.values.single, song);
      await openMenu();
      expect(find.text('Удалить с устройства'), findsNothing);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'Receive accepts pasted pairing and archive codes with explicit confirmation',
    (tester) async {
      final archive = MemoryArchive();
      await tester.pumpWidget(MaterialApp(home: Library(archive)));
      await tester.pumpAndSettle();
      Future<void> paste(String code) async {
        await tester.tap(find.byTooltip('Обмен по сети'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Принять по сети'));
        await tester.pumpAndSettle();
        await tester.enterText(find.byType(TextField).last, code);
        await tester.tap(find.text('Далее'));
        await tester.pumpAndSettle();
      }

      final path = '192.168.0.15:32123/${'a' * 64}';
      final key = 'b' * 43;
      await paste(' musicbox-pair://$path#$key= ');
      expect(find.text('Это код сопряжения'), findsOneWidget);
      expect(find.text('Включить обмен'), findsOneWidget);
      await tester.tap(find.text('Отмена'));
      await tester.pumpAndSettle();
      await paste('musicbox-archive://example.org:48200#$key');
      expect(find.text('https://example.org:48200'), findsOneWidget);
      expect(archive.server, isNull);
      await tester.tap(find.text('Отмена'));
      await tester.pumpAndSettle();
      await paste('musicbox://$path#short');
      expect(find.textContaining('Неполный код доступа'), findsOneWidget);
      expect(find.textContaining('FormatException'), findsNothing);
      expect(archive.server, isNull);
      await tester.pumpWidget(const SizedBox());
    },
  );
  testWidgets('download a tag skips local files and unrelated tracks', (
    tester,
  ) async {
    final archive = MemoryArchive();
    for (final name in ['a', 'b', 'c']) {
      final song = Song.parse({
        'ID': name * 64,
        'Name': '$name.mp3',
        'Tags': [name == 'c' ? 'Other' : 'Live'],
      });
      archive.remote[song.id] = song;
      if (name == 'a') {
        await archive.download(song);
      }
    }
    await tester.pumpWidget(MaterialApp(home: Library(archive)));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Теги'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Live'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Скачать подборку'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.textContaining('Будет скачано треков: 1'), findsOneWidget);
    await tester.tap(find.text('Скачать'));
    await tester.pumpAndSettle();
    expect(archive.local.keys, unorderedEquals(['a' * 64, 'b' * 64]));
    expect(find.textContaining('Готово · 1 из 1'), findsOneWidget);
    await tester.tap(find.byTooltip('Свернуть'));
    await tester.pumpAndSettle();
    expect(find.byTooltip('Скачать подборку'), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });
  testWidgets('phone width and server dialog', (tester) async {
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final archive = MemoryArchive();
    await tester.pumpWidget(MaterialApp(home: Library(archive)));
    await tester.pumpAndSettle();
    expect(find.text('Треки'), findsOneWidget);
    expect(
      tester
          .widget<PopupMenuButton<String>>(find.byType(PopupMenuButton<String>))
          .enabled,
      isTrue,
    );
    await tester.tap(find.byTooltip('Домашний архив'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('Подключить'), findsOneWidget);
    await tester.tap(find.text('Отмена'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Настройки'));
    await tester.pumpAndSettle();
    expect(find.text('Громкость плеера'), findsOneWidget);
    expect(find.text('Хранилище'), findsOneWidget);
    await tester.ensureVisible(find.text('Загрузки'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Загрузки'));
    await tester.pumpAndSettle();
    expect(find.text('Очередь загрузок пуста'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });
  testWidgets('tag badges and tag browser open the same collection', (
    tester,
  ) async {
    final archive = MemoryArchive();
    final song = Song.parse({
      'ID': 'a' * 64,
      'Name': 'Duet.flac',
      'Artists': ['Alpha'],
      'Album': 'North',
      'Tags': ['Live', 'Jazz'],
    });
    archive.remote[song.id] = song;
    await tester.pumpWidget(MaterialApp(home: Library(archive)));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Live'));
    await tester.pumpAndSettle();
    expect(find.byIcon(Icons.arrow_back), findsOneWidget);
    await tester.tap(find.byIcon(Icons.arrow_back));
    await tester.pumpAndSettle();
    expect(find.text('Треков: 1'), findsNWidgets(2));
    await tester.tap(find.text('Jazz'));
    await tester.pumpAndSettle();
    expect(find.text('Duet.flac'), findsOneWidget);
    await tester.tap(find.text('Альбомы'));
    await tester.pumpAndSettle();
    expect(find.text('North'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });
  testWidgets('one duet is listed for both artists', (tester) async {
    final archive = MemoryArchive();
    final duet = Song.parse({
      'ID': 'a' * 64,
      'Name': 'Duet.mp3',
      'Artists': ['Alpha', 'Beta', 'ALPHA'],
    });
    archive.remote[duet.id] = duet;
    await tester.pumpWidget(MaterialApp(home: Library(archive)));
    await tester.pumpAndSettle();
    expect(find.text('Duet.mp3'), findsOneWidget);
    await tester.tap(find.text('Исполнители'));
    await tester.pumpAndSettle();
    for (final name in ['Alpha', 'Beta']) {
      await tester.tap(find.text(name));
      await tester.pumpAndSettle();
      expect(find.text('Duet.mp3'), findsOneWidget);
      await tester.tap(find.byIcon(Icons.arrow_back));
      await tester.pumpAndSettle();
    }
    await tester.pumpWidget(const SizedBox());
  });
  testWidgets('edit multiple tags without changing the artist', (tester) async {
    final archive = MemoryArchive();
    final song = Song.parse({
      'ID': 'a' * 64,
      'Name': 'Tune.mp3',
      'Artists': ['Alpha'],
      'Tags': ['Old'],
    });
    archive.remote[song.id] = song;
    await tester.pumpWidget(MaterialApp(home: Library(archive)));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Действия с треком'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Изменить теги'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    await tester.tap(find.text('Old').last);
    await tester.pump();
    await tester.enterText(find.byType(TextField).last, 'Live, #Jazz, LIVE');
    await tester.tap(find.text('Сохранить'));
    await tester.pumpAndSettle();
    expect(archive.remote[song.id]!.tags, ['Live', 'Jazz']);
    expect(find.text('Alpha'), findsOneWidget);
    expect(find.text('Old'), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });
}

class MemoryArchive extends Archive {
  MemoryArchive() : super(Directory.systemTemp);
  @override
  Future<void> deleteLocal(Song song) async {
    local.remove(song.id);
  }

  @override
  Future<void> load() async {}
  @override
  Future<Stream<List<int>>> openDownload(
    Song song,
    HttpClient client,
    void Function(int) onLength,
  ) async {
    return const Stream.empty();
  }

  @override
  Future<void> store(
    Song song,
    Stream<List<int>> bytes, {
    void Function()? onVerify,
    bool catalogMetadata = false,
  }) async {
    await bytes.drain();
    onVerify?.call();
    local[song.id] = Song.parse(song.toJson(), audio(song));
  }

  @override
  Future<void> editTags(Song song, List<String> input) async {
    remote[song.id] = song.withLabels(LabelKind.tag, input, true);
  }
}
