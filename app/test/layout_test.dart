import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit/media_kit.dart';
import 'package:musicbox/archive.dart';
import 'package:musicbox/main.dart';
import 'package:musicbox/design.dart';
import 'package:musicbox/downloads.dart';
import 'package:musicbox/import_dialog.dart';
import 'package:musicbox/lyrics.dart';
import 'package:musicbox/music_links.dart';
import 'package:musicbox/playback.dart';
import 'package:musicbox/storage.dart';
import 'bundle.dart';

class _PreviewEngine extends PlatformPlayer {
  _PreviewEngine() : super(configuration: const PlayerConfiguration()) {
    state = state.copyWith(
      playing: true,
      duration: const Duration(seconds: 247),
      position: const Duration(seconds: 93),
    );
  }

  @override
  Future<void> seek(Duration duration) async {
    state = state.copyWith(position: duration);
    positionController.add(duration);
  }
}

class _PreviewDeck extends Playback {
  _PreviewDeck() : super(fail);
  @override
  final player = Player(platformPlayer: _PreviewEngine());
  @override
  Future<void> start(Song selected, Iterable<Song> visible) async {
    fail('Unexpected playback request for ${selected.title}');
  }

  void showSongs(Iterable<Song> songs, {Lyrics? text}) {
    queue = songs.toList();
    current = queue.first;
    lyrics = text;
    volume.set(68);
    notifyListeners();
  }
}

class _PreviewStorage extends LibraryStorage {
  _PreviewStorage() : super(Directory.systemTemp.createTempSync('mb-preview-'));
  @override
  Future<StorageUsage> usage(Directory dir) async =>
      const StorageUsage(104857600, 4300800, 30720, 80530636800);
}

class _Preview extends Archive {
  _Preview() : super(Directory('/home/alex/Music/MusicBox'));
  @override
  Future<void> load() async {}
  final release = Completer<void>();
  @override
  Future<void> sync() async {}
  @override
  Future<Stream<List<int>>> openDownload(
    Song song,
    HttpClient client,
    void Function(int) onLength,
  ) async {
    onLength(song.size!);
    return _bytes(song.size!);
  }

  Stream<List<int>> _bytes(int size) async* {
    yield Uint8List(size ~/ 2);
    await release.future;
    yield Uint8List(size ~/ 2);
  }

  @override
  Future<void> store(
    Song song,
    Stream<List<int>> bytes, {
    void Function()? onVerify,
    bool catalogMetadata = false,
  }) async {
    await bytes.drain<void>();
    onVerify?.call();
    local[song.id] = Song.parse(song.toJson(), audio(song));
  }
}

void main() {
  final out = Platform.environment['MUSICBOX_SCREENSHOT_DIR'];
  for (final width in [390, 1320]) {
    testWidgets('navigation and library at $width', (tester) async {
      final capture = GlobalKey();
      tester.view.physicalSize = Size(
        width.toDouble(),
        width == 390 ? 820 : 760,
      );
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      var theme = musicTheme();
      if (out != null) {
        await tester.runAsync(() async {
          for (final entry in {
            'Noto': '/usr/share/fonts/noto/NotoSans-Regular.ttf',
            'MaterialIcons':
                'build/flutter_assets/fonts/MaterialIcons-Regular.otf',
          }.entries) {
            final font = File(entry.value);
            if (!font.existsSync()) {
              continue;
            }
            final loader = FontLoader(entry.key)
              ..addFont(
                Future.value(ByteData.sublistView(font.readAsBytesSync())),
              );
            await loader.load();
          }
        });
        theme = theme.copyWith(
          textTheme: theme.textTheme.apply(fontFamily: 'Noto'),
        );
      }
      Future<void> screenshot(String name) async {
        if (out == null) {
          return;
        }
        await tester.runAsync(() async {
          final target =
              capture.currentContext!.findRenderObject()
                  as RenderRepaintBoundary;
          final image = await target.toImage();
          final data = await image.toByteData(format: ui.ImageByteFormat.png);
          await File(
            '$out/$name-$width.png',
          ).writeAsBytes(data!.buffer.asUint8List());
          image.dispose();
        });
      }

      final archive = _Preview();
      final deck = _PreviewDeck();
      final storage = width == 390 ? null : _PreviewStorage();
      if (storage != null) {
        addTearDown(() => storage.support.deleteSync(recursive: true));
      }
      addTearDown(deck.player.dispose);
      await tester.pumpWidget(
        RepaintBoundary(
          key: capture,
          child: MaterialApp(
            debugShowCheckedModeBanner: false,
            theme: theme,
            home: Library(
              archive,
              storage: storage,
              createPlayback: (_, {volumeFile}) => deck,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Ваша коллекция'), findsOneWidget);
      await screenshot('library');
      await tester.tap(find.byIcon(Icons.devices_rounded).first);
      await tester.pumpAndSettle();
      expect(find.text('Обмен в локальной сети'), findsOneWidget);
      final cards = find.byType(Card);
      final mouse = await tester.createGesture(
        kind: ui.PointerDeviceKind.mouse,
      );
      await mouse.addPointer(location: Offset.zero);
      await mouse.moveTo(tester.getCenter(cards.first));
      await tester.pumpAndSettle();
      final surface = find
          .descendant(of: cards.first, matching: find.byType(Material))
          .first;
      expect(tester.widget<Material>(surface).clipBehavior, Clip.antiAlias);
      expect(
        tester.getTopLeft(cards.at(1)).dy -
            tester.getBottomLeft(cards.first).dy,
        greaterThanOrEqualTo(12),
      );
      await screenshot('devices');
      await mouse.removePointer();
      await tester.tap(find.byTooltip('Домашний архив'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      final fields = find.byType(TextFormField);
      expect(fields, findsNWidgets(2));
      expect(
        tester.getTopLeft(find.text('Ключ архива')).dy -
            tester.getBottomLeft(fields.first).dy,
        greaterThanOrEqualTo(16),
      );
      await screenshot('archive');
      await tester.tap(find.text('Подключить'));
      await tester.pump();
      expect(find.text('Введите ключ архива'), findsOneWidget);
      await tester.tap(find.text('Отмена'));
      await tester.pumpAndSettle();
      final tracks = [
        'Lumen',
        'Moonlit Water',
        'Rhythm of the City',
        'Snowfall',
        'Sunrise',
        'Waves',
      ];
      for (final (i, title) in tracks.indexed) {
        final song = Song.parse({
          'ID': ('${i}a') * 32,
          'Name': '$title.flac',
          'Title': title,
          'Size': (4 + i) << 20,
          'Artists': ['Nova', if (i.isEven) 'Юг'],
          'Tags': [
            i.isOdd ? 'Jazz' : 'Indie',
            if (i == 0) 'YouTube' else 'В дорогу',
          ],
        });
        archive.local[song.id] = Song.parse(song.toJson(), archive.audio(song));
      }
      archive.playlists['Вечер'] = archive.local.keys.take(3).toSet();
      archive.playlists['В дороге'] = archive.local.keys.skip(2).toSet();
      await tester.tap(find.byIcon(Icons.queue_music_rounded).first);
      await tester.pumpAndSettle();
      expect(
        tester.getTopLeft(cards.at(1)).dy -
            tester.getBottomLeft(cards.first).dy,
        greaterThanOrEqualTo(12),
      );
      await screenshot('playlists');
      await tester.tap(find.byIcon(Icons.library_music_rounded).first);
      await tester.pumpAndSettle();
      expect(find.text('Lumen'), findsOneWidget);
      await screenshot('tracks');
      await tester.tap(find.text('Настройки'));
      await tester.pumpAndSettle();
      expect(find.text('Автопоиск текста'), findsOneWidget);
      await screenshot('preferences');
      if (width == 390) {
        expect(find.textContaining('Папка библиотеки и перенос'), findsNothing);
      } else {
        await tester.tap(find.text('Хранилище'));
        await tester.pumpAndSettle();
        expect(find.text('Перенести библиотеку'), findsOneWidget);
        expect(find.text('Свободно на диске: 75,0 ГиБ'), findsOneWidget);
        await screenshot('settings');
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();
        expect(find.text('Перенести библиотеку'), findsNothing);
      }
      await tester.tap(find.byIcon(Icons.library_music_rounded).first);
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Обмен по сети'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Отправить по сети'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Теги').last);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Jazz').last);
      await tester.pumpAndSettle();
      expect(find.text('Выбрано: 3 из 6'), findsOneWidget);
      await screenshot('transfer');
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Обмен по сети'));
      await tester.pumpAndSettle();
      expect(find.text('Принять по сети'), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(find.text('Принять по сети'), findsNothing);
      archive.server = Uri.parse('https://music.example.org');
      for (final (i, title) in [
        'Violet Sky',
        'Evening Light',
        'Night Train',
      ].indexed) {
        final track = Song.parse({
          'ID': '${i + 7}' * 64,
          'Name': '$title.flac',
          'Title': title,
          'Artists': ['Nova'],
          'Tags': ['Jazz'],
          'Size': (6 + i) << 20,
        });
        archive.remote[track.id] = track;
      }
      await tester.tap(find.byTooltip('Обмен по сети'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Скачать из архива'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Полная синхронизация'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Скачать'));
      await tester.pumpAndSettle();
      expect(find.textContaining('50%'), findsOneWidget);
      await screenshot('downloads');
      await tester.tap(find.byTooltip('Пауза'));
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Загрузки'));
      await tester.pumpAndSettle();
      archive.release.complete();
      await tester.tap(find.byTooltip('Продолжить'));
      await tester.pumpAndSettle();
      expect(find.textContaining('Готово · 3 из 3'), findsOneWidget);
      await tester.tap(find.byTooltip('Свернуть'));
      await tester.pumpAndSettle();
      archive.server = null;
      archive.local.removeWhere((id, _) => archive.remote.containsKey(id));
      archive.remote.clear();
      await tester.tap(
        width == 390 ? find.byTooltip('Импорт') : find.text('Импорт'),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.text('Файлы с устройства'), findsOneWidget);
      await screenshot('import');
      await tester.tap(find.byType(TextField).last);
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(find.text('Файлы с устройства'), findsNothing);
      final previewQueue = DownloadQueue(archive);
      addTearDown(previewQueue.dispose);
      showDialog<String>(
        context: tester.element(find.byType(Library)),
        builder: (_) => ImportPreview(
          previewQueue,
          MusicLink.parse(
            'https://open.spotify.com/playlist/5bvtjp7cDcIi4hVXXMyoAW',
          ),
          LinkedCollection('D', [
            LinkedTrack('Happy Nation', ['Ace of Base'], seconds: 255),
            LinkedTrack('Ich will', ['Rammstein'], seconds: 217),
            LinkedTrack('Game Over - Y.G.I.O.', ['MiatriSs'], seconds: 262),
            LinkedTrack('Pretty Waste', ['BONES UK'], seconds: 170),
            LinkedTrack('Instruments of Cyanide', ['Dagames'], seconds: 333),
          ]),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Скачать · 5'), findsOneWidget);
      await screenshot('spotify');
      await tester.tap(find.byType(Switch));
      await tester.pumpAndSettle();
      expect(find.text('Скачать · 0'), findsOneWidget);
      await tester.tap(find.text('Назад'));
      await tester.pumpAndSettle();
      if (Platform.isLinux || Platform.isWindows) {
        final link = MusicLink.parse(
          'https://www.youtube.com/watch?v=2TOW_R44k8Y&list=PLMyinIwCouAY',
        );
        final result =
            out != null && Platform.environment['MUSICBOX_ONLINE_TEST'] == '1'
            ? (await tester.runAsync(
                () => link.resolve(executable: bundle.tool('yt-dlp')),
              ))!
            : LinkedCollection('Playlist', [
                for (final (i, title) in tracks.indexed)
                  LinkedTrack(
                    '$title — Live at the concert hall',
                    ['Band'],
                    videoId: '$i'.padLeft(11, 'a'),
                  ),
              ]);
        showDialog<String>(
          context: tester.element(find.byType(Library)),
          builder: (_) => ImportPreview(previewQueue, link, result),
        );
        await tester.pumpAndSettle();
        expect(find.text('Скачать · ${result.tracks.length}'), findsOneWidget);
        await screenshot('youtube');
        await tester.tap(find.text('Назад'));
        await tester.pumpAndSettle();
      }
      final lyrics = Lyrics.parse('''
[00:05]До рассвета далеко
[00:20]Мы выходим налегке
[00:35]В лужах дрогнули созвездия
[00:48]И растаяли в реке
[01:04]Над домами тихо светит
[01:16]Одинокая звезда
[01:28]Город зажигает окна
[01:35]Я запомню их цвета
[01:42]И по тонкой нитке света
[01:50]Провожу тебя домой
[02:05]До последнего трамвая
[02:20]Этот город только мой
[02:35]И когда за крышами домов проснётся утро, мы увидим, как над рекой снова поднимается солнце
''');
      deck.showSongs(archive.local.values, text: lyrics);
      await tester.pumpAndSettle();
      expect(find.byType(PlayerSheet), findsNothing);
      expect(tester.getSize(find.byType(PlayerBar)).width, width.toDouble());
      await screenshot('player');
      final panel = find.byType(LyricsPanel);
      if (storage != null) {
        final line = find.text('Город зажигает окна');
        expect(tester.getRect(panel).right, width.toDouble());
        expect(
          tester.getRect(panel).left,
          greaterThanOrEqualTo(tester.getRect(find.byType(TextField)).right),
        );
        expect(
          tester.widget<Text>(line).style!.color,
          theme.colorScheme.primary,
        );
        await tester.tap(find.text('Я запомню их цвета'));
        await tester.pumpAndSettle();
        expect(deck.player.state.position.inSeconds, 95);
        await tester.tap(find.byTooltip('Отключить автопрокрутку'));
        await tester.pumpAndSettle();
        final before = tester.getTopLeft(line);
        await deck.player.seek(Duration.zero);
        await tester.pumpAndSettle();
        expect(tester.getTopLeft(line), before);
        await tester.tap(find.byTooltip('Включить автопрокрутку'));
        await tester.pumpAndSettle();
        expect(find.text('До рассвета далеко').hitTestable(), findsOneWidget);
        await tester.enterText(find.byType(TextField), 'Snowfall');
        await tester.pumpAndSettle();
        expect(find.text('Snowfall'), findsNWidgets(2));
        expect(find.text('До рассвета далеко').hitTestable(), findsOneWidget);
        await tester.tap(find.text('Настройки'));
        await tester.pumpAndSettle();
        expect(find.text('Громкость плеера'), findsOneWidget);
        expect(panel, findsOneWidget);
        deck.showSongs(archive.local.values.skip(1));
        await tester.pumpAndSettle();
        expect(
          find.descendant(of: panel, matching: find.text('Moonlit Water')),
          findsOneWidget,
        );
        expect(find.text('До рассвета далеко'), findsNothing);
        expect(find.text('LRCLIB'), findsOneWidget);
        await tester.tap(find.byTooltip('Скрыть панель текста'));
        await tester.pumpAndSettle();
        expect(panel, findsNothing);
        expect(LibraryStorage(storage.support).lyricsPanelVisible, isFalse);
        deck.showSongs(archive.local.values, text: lyrics);
        await tester.pumpAndSettle();
        expect(panel, findsNothing);
        await tester.tap(find.byTooltip('Показать текст песни'));
        await tester.pumpAndSettle();
        expect(LibraryStorage(storage.support).lyricsPanelVisible, isTrue);
        await tester.tap(find.byIcon(Icons.library_music_rounded).first);
        await deck.player.seek(const Duration(seconds: 93));
        await tester.pumpAndSettle();
        for (final w in [980, 840, 760, 759, 1320]) {
          tester.view.physicalSize = Size(w.toDouble(), w == 760 ? 480 : 760);
          await tester.pumpAndSettle();
          expect(panel, w >= 760 ? findsOneWidget : findsNothing);
          if (w >= 760) expect(line.hitTestable(), findsOneWidget);
        }
        await deck.player.seek(const Duration(seconds: 155));
        await tester.pumpAndSettle();
        final last = find.textContaining('И когда за крышами');
        expect(last.hitTestable(), findsOneWidget);
        expect(tester.widget<Text>(last).maxLines, isNull);
      } else {
        expect(panel, findsNothing);
      }
      await tester.tap(
        find.descendant(
          of: find.byType(PlayerBar),
          matching: find.text('Lumen'),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(PlayerSheet), findsOneWidget);
      await tester.tap(find.text('Текст'));
      await tester.pumpAndSettle();
      await tester.tap(
        find.descendant(
          of: find.byType(PlayerSheet),
          matching: find.byTooltip('Автопоиск текста'),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
      expect(find.byType(PlayerSheet), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(find.byType(PlayerSheet), findsNothing);
      expect(find.byType(PlayerBar), findsOneWidget);
      tester.view.physicalSize = const Size(380, 480);
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('YouTube').first);
      await tester.pumpAndSettle();
      await tester.tap(find.text('YouTube').first);
      await tester.pumpAndSettle();
      expect(find.byIcon(Icons.arrow_back), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    });
  }
}
