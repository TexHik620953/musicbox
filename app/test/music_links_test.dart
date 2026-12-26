import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:musicbox/archive.dart';
import 'package:musicbox/design.dart';
import 'package:musicbox/download_failure.dart';
import 'package:musicbox/downloads.dart';
import 'package:musicbox/download_manager.dart';
import 'package:musicbox/import_dialog.dart';
import 'package:musicbox/media_runtime.dart';
import 'package:musicbox/music_links.dart';

const spotify =
    'https://open.spotify.com/intl-de/playlist/37i9dQZF1DXcBWIGoYBM5M?si=foo';
const yandex = 'https://music.yandex.ru/users/yamusic-daily/playlists/1036';
const youtube = 'https://youtu.be/dQw4w9WgXcQ?si=ignore';
const watchList =
    'https://www.youtube.com/watch?v=2TOW_R44k8Y&list=PLMyinIwCouAY';
const listUrl = 'https://www.youtube.com/playlist?list=PLMyinIwCouAY';
String playlistPage() {
  final items = [
    for (final (id, title) in [
      ('2TOW_R44k8Y', 'North'),
      ('jU1pIS2mCtQ', 'Birds'),
      ('OxHEErnkvIM', 'Sun'),
    ])
      {
        'playlistVideoRenderer': {
          'videoId': id,
          'title': {
            'runs': [
              {'text': title},
            ],
          },
          'shortBylineText': {
            'runs': [
              {'text': 'Nova'},
            ],
          },
        },
      },
  ];
  final section = {
    'itemSectionRenderer': {'contents': items},
  };
  final tab = {
    'tabRenderer': {
      'content': {
        'sectionListRenderer': {
          'contents': [section],
        },
      },
    },
  };
  final data = {
    'metadata': {
      'playlistMetadataRenderer': {'title': 'wh40k'},
    },
    'contents': {
      'twoColumnBrowseResultsRenderer': {
        'tabs': [tab],
      },
    },
  };
  return '<script>var ytInitialData = ${jsonEncode(data)};</script>';
}

const soundcloud = 'https://soundcloud.com/forss/flickermood';
const track = {
  'title': 'Север',
  'artists': [
    {'name': 'Nova'},
  ],
};
final playlist = jsonEncode({
  'result': {
    'title': 'Ночь',
    'tracks': [
      {'track': track},
      {
        'track': {'title': 'Восток'},
      },
    ],
  },
});

class _Catalog extends Archive {
  _Catalog() : super(Directory.systemTemp);
  final pending = Completer<void>();
  bool pause = false;
  final additions = <String>[];
  @override
  Future<Stream<List<int>>> openDownload(
    Song song,
    HttpClient client,
    void Function(int) onLength,
  ) async => const Stream.empty();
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

  @override
  Future<Song> addSourceTag(Song song, Service source) async {
    final map = local.containsKey(song.id) ? local : remote;
    return map[song.id] = song.withLabels(
      LabelKind.tag,
      tagNames([...song.tags, source.tag]),
      true,
    );
  }

  @override
  Future<void> addToPlaylist(String name, List<Song> songs) async {
    additions.add(songs.single.title);
    if (pause) {
      await pending.future;
      if (songs.single.title == 'North') {
        throw const FormatException('Ошибка теста');
      }
    }
    playlists.putIfAbsent(name, () => {}).addAll(songs.map((s) => s.id));
  }
}

class _Blocked extends AudioDownload {
  final attempts = <String>[];
  final browsers = <YouTubeBrowser>[];

  @override
  Future<Song> downloadAudio(
    MusicLink link,
    LinkedTrack track,
    Archive archive, {
    String executable = 'yt-dlp',
  }) async {
    attempts.add(track.title);
    browsers.add(browser);
    throw DownloadFailure(DownloadIssue.verification);
  }
}

void main() {
  testWidgets('Android downloader classifies the same verification response', (
    tester,
  ) async {
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(AndroidTransfer.channel, (call) async {
      expect(call.method, 'audio');
      throw PlatformException(
        code: 'download',
        details: 'ERROR: Sign in to confirm you’re not a bot.',
      );
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(AndroidTransfer.channel, null),
    );
    await expectLater(
      AndroidTransfer().run(Uri.parse(youtube), folder: Directory.systemTemp),
      throwsA(
        isA<DownloadFailure>().having(
          (e) => e.issue,
          'issue',
          DownloadIssue.verification,
        ),
      ),
    );
  });
  test('diagnostics distinguish request limits from per-track failures', () {
    expect(
      DownloadIssue.classify('Could not copy Chrome cookie database.'),
      DownloadIssue.browser,
    );
    expect(
      DownloadIssue.classify('could not find edge cookies database'),
      DownloadIssue.browser,
    );
    expect(
      DownloadIssue.classify(
        'could not find firefox cookies database in /home/test',
      ),
      DownloadIssue.browser,
    );
    expect(
      DownloadIssue.classify('HTTP Error 429: Too Many Requests'),
      DownloadIssue.limited,
    );
    expect(
      DownloadIssue.classify('Sign in to confirm your age'),
      DownloadIssue.age,
    );
    expect(
      DownloadIssue.classify('Private video. Sign in'),
      DownloadIssue.restricted,
    );
    expect(
      DownloadIssue.classify('HTTP Error 403: Forbidden'),
      DownloadIssue.forbidden,
    );
    expect(DownloadIssue.classify('read timed out'), DownloadIssue.timeout);
    expect(
      DownloadIssue.classify('No space left on device'),
      DownloadIssue.space,
    );
    expect(DownloadIssue.classify('other'), DownloadIssue.unknown);
    expect(DownloadIssue.limited.pause, isTrue);
    expect(DownloadIssue.restricted.pause, isFalse);
  });

  test(
    'extractor stderr yields a safe error and a minimal local log',
    () async {
      final dir = await Directory.systemTemp.createTemp('mb-download-errors-');
      addTearDown(() => dir.delete(recursive: true));
      final archive = Archive(dir);
      addTearDown(() => archive.http.close());
      final tool = await File('${dir.path}/mock-downloader').writeAsString(
        r'''#!/bin/sh
head -c 65536 /dev/zero >&2
echo "ERROR: [youtube] 8FtLdNQNa3M: Sign in to confirm you’re not a bot. See https://example.com/?secret" >&2
exit 1
''',
      );
      expect((await Process.run('chmod', ['+x', tool.path])).exitCode, 0);
      await expectLater(
        AudioDownload(logDirectory: dir).downloadAudio(
          MusicLink.parse(watchList),
          LinkedTrack('Title', ['Artist'], videoId: '8FtLdNQNa3M'),
          archive,
          executable: tool.path,
        ),
        throwsA(
          isA<DownloadFailure>()
              .having((e) => e.issue, 'issue', DownloadIssue.verification)
              .having((e) => e.message, 'message', isNot(contains('secret'))),
        ),
      );
      final log = File('${dir.path}/downloads.log');
      expect(
        await log.readAsString(),
        matches(r'^\S+Z www\.youtube\.com 8FtLdNQNa3M verification\n$'),
      );
      expect(archive.local, isEmpty);
    },
    skip: !Platform.isLinux,
  );

  testWidgets(
    'reopening wh40k selects just four missing tracks and follows the destination',
    (tester) async {
      final archive = _Catalog();
      final tracks = [
        for (var i = 1; i <= 12; i++)
          LinkedTrack('Track $i', ['Artist'], videoId: '$i'.padLeft(11, '0')),
      ];
      for (final i in [1, 2, 3, 4, 5, 7, 8, 10]) {
        final song = Song('$i'.padLeft(64, '0'), 'song.opus', 'Track $i', [
          'Artist',
        ], File('song.opus'));
        archive.local[song.id] = song;
        archive.playlists.putIfAbsent('wh40k', () => {}).add(song.id);
      }
      await tester.pumpWidget(
        MaterialApp(
          home: ImportPreview(
            DownloadQueue(archive),
            MusicLink.parse(watchList),
            LinkedCollection('wh40k', tracks),
          ),
        ),
      );
      expect(find.text('Скачать · 4'), findsOneWidget);
      expect(
        tester
            .widget<SwitchListTile>(
              find.widgetWithText(SwitchListTile, 'Только аудио'),
            )
            .value,
        isFalse,
      );
      expect(find.text('Догрузить обложки · 8'), findsOneWidget);
      expect(find.textContaining('Уже в плейлисте'), findsWidgets);
      await tester.enterText(find.byType(TextField), 'New');
      await tester.pumpAndSettle();
      expect(find.text('Скачать · 12'), findsOneWidget);
      expect(find.textContaining('Догрузить обложки'), findsNothing);
      await tester.enterText(find.byType(TextField), ' wh40k ');
      await tester.pumpAndSettle();
      expect(find.text('Скачать · 4'), findsOneWidget);
      expect(archive.additions, isEmpty);
    },
  );

  testWidgets('verification defers only YouTube requests until manual retry', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(360, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final archive = _Catalog();
    final local = Song('a' * 64, 'song.mp3', 'Birds', [
      'Nova',
    ], File('song.mp3'));
    archive.local[local.id] = local;
    final link = MusicLink.parse(watchList);
    final result = await link.resolve(
      executable: '',
      fetch: (_) async => playlistPage(),
    );
    final task = _Blocked();
    final queue = DownloadQueue(archive);
    addTearDown(queue.dispose);
    await tester.pumpWidget(
      MaterialApp(
        theme: musicTheme(),
        home: Scaffold(
          body: Builder(
            builder: (ctx) => TextButton(
              onPressed: () async {
                await showDialog<String>(
                  context: ctx,
                  builder: (_) => ImportPreview(
                    queue,
                    link,
                    result,
                    createDownload: () => task,
                  ),
                );
                if (ctx.mounted) await showDownloads(ctx, queue);
              },
              child: const Text('Импорт'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Импорт'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Скачать · 3'));
    await tester.pumpAndSettle();
    expect(task.attempts, ['North']);
    expect(archive.additions, ['Birds']);
    expect(archive.local[local.id]!.tags, ['YouTube']);
    expect(
      queue.batches.single.items.first.error,
      DownloadIssue.verification.message,
    );
    expect(find.text('YouTube просит войти'), findsOneWidget);
    expect(find.textContaining('ещё 1'), findsOneWidget);
    await tester.tap(find.text('Без браузера'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Google Chrome').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Повторить'));
    await tester.pumpAndSettle();
    expect(task.browsers, [YouTubeBrowser.none, YouTubeBrowser.chrome]);
    expect(find.text('YouTube просит войти'), findsNothing);
    expect(find.text('Скопировать недостающие · 2'), findsOneWidget);
    await tester.tap(find.byTooltip('Повторить незавершённые'));
    await tester.pumpAndSettle();
    expect(task.attempts, ['North', 'North', 'North']);
    expect(task.browsers, [
      YouTubeBrowser.none,
      YouTubeBrowser.chrome,
      YouTubeBrowser.none,
    ]);
    expect(archive.additions, ['Birds']);
  });
  test(
    'Browser option reaches only explicitly selected YouTube jobs',
    () async {
      final dir = await Directory.systemTemp.createTemp('mb-browser-options');
      addTearDown(() => dir.delete(recursive: true));
      final archive = Archive(dir);
      addTearDown(archive.http.close);
      final tool = await File('${dir.path}/mock').writeAsString(r'''#!/bin/sh
printf '%s\n' "$@" > "$0.args"
case "$*" in
  *--yes-playlist*) echo '{"id":"2TOW_R44k8Y","title":"North"}' ;;
  *--skip-download*) ;;
  *) echo 'test' > track.mp3 ;;
esac
''');
      expect((await Process.run('chmod', ['+x', tool.path])).exitCode, 0);
      Future<void> check(String? option) async {
        final args = await File('${tool.path}.args').readAsLines();
        expect(args.contains('--cookies-from-browser'), option != null);
        if (option != null) {
          expect(args[args.indexOf('--cookies-from-browser') + 1], option);
        }
        expect(args, isNot(contains('--cookies')));
      }

      final playlist = MusicLink.parse(listUrl);
      await playlist.resolve(executable: tool.path);
      await check(null);
      final track = (await playlist.resolve(
        executable: tool.path,
        browser: YouTubeBrowser.firefox,
      )).tracks.single;
      await check('firefox');
      final job = AudioDownload()..browser = YouTubeBrowser.chrome;
      for (final service in [Service.youtube, Service.soundcloud]) {
        await job.search(track, service, executable: tool.path);
        await check(service == Service.youtube ? 'chrome' : null);
      }
      final folder = '${dir.path}/Yandex Browser/Profile 1';
      job.browser = YouTubeBrowser.yandex(folder);
      await job.downloadAudio(playlist, track, archive, executable: tool.path);
      await check('chromium:$folder');
      await job.downloadAudio(
        MusicLink.parse('https://soundcloud.com/user/music'),
        track,
        archive,
        executable: tool.path,
      );
      await check(null);
    },
    skip: !Platform.isLinux,
  );
  test(
    'Browser presets use only supported desktop options and local profile folders',
    () {
      expect(YouTubeBrowser.none.options, isEmpty);
      expect(YouTubeBrowser.choices.skip(1).map((b) => b.options.last), [
        'firefox',
        'chrome',
        'edge',
        'chromium',
        'brave',
        'opera',
        'vivaldi',
        'whale',
      ]);
      for (final path in [
        'Default',
        'Profile 1',
        Directory.systemTemp.path,
        '${Directory.systemTemp.path}/Default::other',
      ]) {
        expect(() => YouTubeBrowser.yandex(path), throwsFormatException);
      }
    },
  );
  test(
    'playlist links keep list, watch links allow single-video opt-out',
    () async {
      for (final url in [
        watchList,
        listUrl,
        'https://youtu.be/2TOW_R44k8Y?list=PLMyinIwCouAY&index=1',
        'https://music.youtube.com/playlist?list=PLMyinIwCouAY&si=test',
      ]) {
        final parsed = MusicLink.parse(url);
        expect(parsed.playlist.toString(), listUrl);
        final result = await parsed.resolve(
          executable: '',
          fetch: (uri) async {
            expect(uri.toString(), listUrl);
            return playlistPage();
          },
        );
        expect(result.tracks.map((s) => s.videoId), [
          '2TOW_R44k8Y',
          'jU1pIS2mCtQ',
          'OxHEErnkvIM',
        ]);
      }
      final video = await MusicLink.parse(watchList).resolve(
        videoOnly: true,
        fetch: (uri) async {
          expect(uri.path, '/oembed');
          return '{"title":"One"}';
        },
      );
      expect(video.tracks.single.title, 'One');
      expect(
        () => MusicLink.parse('https://youtube.com/playlist?list=abc%2Fdef'),
        throwsFormatException,
      );
      await expectLater(
        MusicLink.parse(
          watchList,
        ).resolve(executable: '', fetch: (_) async => 'unavailable'),
        throwsFormatException,
      );
    },
  );
  test(
    'flat playlist downloads distinct videos, filters unavailable entries and keeps order',
    () async {
      final dir = await Directory.systemTemp.createTemp('mb-playlist-');
      addTearDown(() => dir.delete(recursive: true));
      final archive = Archive(dir);
      addTearDown(() => archive.http.close());
      final tool = await File('${dir.path}/mock-downloader').writeAsString(
        r'''#!/bin/sh
for arg in "$@"; do last="$arg"; done
case "$last" in
  'https://www.youtube.com/playlist?list=PLMyinIwCouAY')
    echo '{"id":"2TOW_R44k8Y","title":"North","channel":"Nova","playlist_title":"wh40k"}'
    echo '{"id":"jU1pIS2mCtQ","title":"Birds","availability":"private"}'
    echo '{"id":"OxHEErnkvIM","title":"Sun","channel":"Nova"}'
    echo '{"id":"OxHEErnkvIM","title":"Duplicate"}'
    ;;
  'https://www.youtube.com/watch?v=2TOW_R44k8Y'|'https://www.youtube.com/watch?v=OxHEErnkvIM')
    case " $* " in
      *" --keep-video "*) ;;
      *) exit 2 ;;
    esac
    echo "$last" > track.mp3 ;;
  *) exit 1 ;;
esac
''',
      );
      expect((await Process.run('chmod', ['+x', tool.path])).exitCode, 0);
      final link = MusicLink.parse(watchList);
      final result = await link.resolve(
        executable: tool.path,
        fetch: (_) async => fail('unexpected fallback'),
      );
      expect(result.name, 'wh40k');
      expect(result.notice, isNotNull);
      expect(result.tracks.map((s) => s.title), ['North', 'Sun']);
      final task = AudioDownload();
      for (final track in result.tracks) {
        final song = await task.downloadAudio(
          link,
          track,
          archive,
          executable: tool.path,
        );
        expect(song.tags, ['YouTube']);
        expect(
          (await song.file!.readAsString()).trim(),
          'https://www.youtube.com/watch?v=${track.videoId}',
        );
      }
      expect(archive.local.length, 2);
    },
    skip: !Platform.isLinux,
  );

  testWidgets(
    'YouTube selection skips unchecked songs and reuses local files',
    (tester) async {
      final archive = _Catalog()..pause = true;
      final queue = DownloadQueue(archive);
      addTearDown(queue.dispose);
      for (final (i, title) in ['North', 'Birds', 'Sun'].indexed) {
        final song = Song('$i' * 64, 'test.mp3', title, [
          'Nova',
        ], File('test.mp3'));
        archive.local[song.id] = song;
      }
      await tester.pumpWidget(
        MaterialApp(
          theme: musicTheme(),
          home: Scaffold(
            body: Builder(
              builder: (ctx) => TextButton(
                onPressed: () => showDialog<String>(
                  context: ctx,
                  builder: (_) => ImportDialog(
                    queue,
                    executable: '',
                    fetch: (_) async => playlistPage(),
                  ),
                ),
                child: const Text('Открыть'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Открыть'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), watchList);
      await tester.pumpAndSettle();
      expect(find.text('Только этот ролик'), findsOneWidget);
      await tester.tap(find.text('Проверить'));
      await tester.pumpAndSettle();
      expect(find.text('Скачать · 3'), findsOneWidget);
      await tester.tap(find.text('Только аудио'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Снять все'));
      await tester.pumpAndSettle();
      expect(find.text('Скачать · 0'), findsOneWidget);
      await tester.tap(find.text('Выбрать все'));
      await tester.pumpAndSettle();
      await tester.tap(
        find.descendant(
          of: find.widgetWithText(ListTile, 'Birds'),
          matching: find.byType(Checkbox),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Скачать · 2'));
      await tester.pump();
      expect(queue.active, isTrue);
      expect(queue.batches.single.items.length, 2);
      expect(
        queue.batches.single.items.every((item) => !item.entry!.keepVideo),
        isTrue,
      );
      archive.pending.complete();
      await tester.pumpAndSettle();
      expect(archive.playlists['wh40k']!.toList(), ['2' * 64]);
      expect(queue.batches.single.items.first.error, 'Ошибка теста');
      archive.pause = false;
      queue.retry(queue.batches.single);
      await tester.pumpAndSettle();
      expect(archive.additions, ['North', 'Sun', 'North']);
      expect(archive.playlists['wh40k'], {'0' * 64, '2' * 64});
    },
    skip: !Platform.isLinux && !Platform.isWindows,
  );
  test(
    'desktop downloader stages one file and cleans up after import',
    () async {
      final dir = await Directory.systemTemp.createTemp('mb-import-test-');
      addTearDown(() => dir.delete(recursive: true));
      final archive = Archive(dir);
      addTearDown(() => archive.http.close());
      final tool = await File('${dir.path}/mock-downloader').writeAsString(
        r'''#!/bin/sh
for arg in "$@"; do last="$arg"; done
test "$last" = 'https://soundcloud.com/forss/flickermood' || exit 1
pwd > track.mp3
''',
      );
      expect((await Process.run('chmod', ['+x', tool.path])).exitCode, 0);
      final song = await AudioDownload().downloadAudio(
        MusicLink.parse(soundcloud),
        LinkedTrack('Music', ['Nova']),
        archive,
        executable: tool.path,
      );
      expect(song.title, 'Music');
      expect(song.tags, ['SoundCloud']);
      expect(song.artists, ['Nova']);
      expect(
        await Directory((await song.file!.readAsString()).trim()).exists(),
        isFalse,
      );
      expect(archive.local.length, 1);
    },
    skip: !Platform.isLinux,
  );
  test(
    'rejects unrelated hosts, private and malformed links, drops tracking parameters',
    () {
      for (final url in [
        'https://youtu.be',
        'http://soundcloud.com/a/b',
        'https://music.yandex.ru.fake/track/1',
        'https://user@open.spotify.com/track/11dFghVXANMlKmJXsNCbNl',
        'file:///tmp/test',
        'https://youtube.com/watch?v=--version',
        'https://soundcloud.com/a/sets/b',
      ]) {
        expect(() => MusicLink.parse(url), throwsFormatException);
      }
      expect(
        MusicLink.parse(youtube).audioSource.toString(),
        'https://www.youtube.com/watch?v=dQw4w9WgXcQ',
      );
      expect(
        MusicLink.parse(spotify).metadata.toString(),
        'https://open.spotify.com/embed/playlist/37i9dQZF1DXcBWIGoYBM5M',
      );
      expect(MusicLink.parse(yandex).audioSource, isNull);
    },
  );
  test('public catalogs and oEmbed track metadata', () async {
    final data = jsonEncode({
      'props': {
        'pageProps': {
          'state': {
            'data': {
              'entity': {
                'title': 'Вечер',
                'trackList': [
                  {'title': 'Июнь', 'subtitle': 'Nova,\u00a0Юг'},
                ],
              },
            },
          },
        },
      },
    });
    final result = await MusicLink.parse(spotify).resolve(
      fetch: (_) async =>
          '<script id="__NEXT_DATA__" type="application/json">$data</script>',
    );
    expect(result.name, 'Вечер');
    expect(result.tracks.single.artists, ['Nova', 'Юг']);
    final ya = await MusicLink.parse(
      yandex,
    ).resolve(fetch: (_) async => playlist);
    expect(ya.tracks.first.artists, ['Nova']);
    final album = await MusicLink.parse('https://music.yandex.ru/album/100')
        .resolve(
          fetch: (_) async => jsonEncode({
            'result': {
              'volumes': [
                [track],
                [track],
              ],
            },
          }),
        );
    expect(album.tracks.length, 2);
    final yt = await MusicLink.parse(
      youtube,
    ).resolve(fetch: (_) async => '{"title":"Nova - Live (Official Video)"}');
    expect(yt.tracks.single.title, 'Live');
    final sc = await MusicLink.parse(
      soundcloud,
    ).resolve(fetch: (_) async => '{"title":"Live by Nova"}');
    expect(sc.tracks.single.artists, ['Nova']);
    expect(
      MusicLink.parse(spotify).resolve(fetch: (_) async => '<html></html>'),
      throwsFormatException,
    );
  });
  test('automatic matching needs an unambiguous artist and title', () {
    final track = LinkedTrack('Север', ['Nova']);
    final a = Song('a' * 64, 'one.mp3', ' СЕВЕР ', ['Юг', 'nova']);
    final b = Song('b' * 64, 'two.mp3', 'Север', ['Nova']);
    expect(matchTracks([track], [a]), [a]);
    expect(matchTracks([track], [a, b]), [null]);
    expect(matchTracks([LinkedTrack('Север', [])], [a]), [null]);
  });
  test(
    'file import keeps link metadata as fallback and preserves duplicates',
    () async {
      final dir = await Directory.systemTemp.createTemp('mb-link-');
      addTearDown(() => dir.delete(recursive: true));
      final a = Archive(dir);
      addTearDown(() => a.http.close());
      final file = await File(
        '${dir.path}/raw.mp3',
      ).writeAsString('no embedded tags');
      final song = await a.import(
        file,
        'song.mp3',
        title: 'Link',
        artists: ['Nova'],
      );
      final again = await a.import(file, 'other.mp3', title: 'Other');
      expect(again.title, 'Link');
      expect(song.artists, ['Nova']);
      expect(a.local.length, 1);
    },
  );
  testWidgets(
    'preview selects archive matches and saves only after confirmation',
    (tester) async {
      tester.view.physicalSize = const Size(360, 720);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final archive = _Catalog();
      final song = Song('a' * 64, 'song.flac', 'Север', ['Nova']);
      archive.remote[song.id] = song;
      await tester.pumpWidget(
        MaterialApp(
          theme: musicTheme(),
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => showDialog<String>(
                  context: context,
                  builder: (_) => ImportDialog(
                    DownloadQueue(archive),
                    fetch: (_) async => playlist,
                  ),
                ),
                child: const Text('Открыть'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Открыть'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), yandex);
      await tester.tap(find.text('Проверить'));
      await tester.pumpAndSettle();
      expect(find.text('Скачать · 1'), findsOneWidget);
      expect(archive.playlists, isEmpty);
      await tester.tap(find.text('Скачать · 1'));
      await tester.pumpAndSettle();
      expect(archive.playlists['Ночь'], {song.id});
      expect(archive.local[song.id]!.tags, ['Яндекс Музыка']);
      expect(find.text('Импорт музыки'), findsNothing);
    },
  );
}
