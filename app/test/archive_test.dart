import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:musicbox/archive.dart';
import 'package:musicbox/android_services.dart';
import 'package:musicbox/music_source.dart';

void main() {
  test(
    'source tags preserve genres and edits, deduplicate and can be removed',
    () async {
      final root = await Directory.systemTemp.createTemp('mb-sources-');
      addTearDown(() => root.delete(recursive: true));
      final archive = Archive(await root.createTemp('tracks'));
      addTearDown(archive.http.close);
      final audio = await File(
        '${root.path}/sample.mp3',
      ).writeAsString('audio');
      final original = await archive.import(audio, 'sample.mp3');
      expect(original.tags, isEmpty);
      await archive.editTags(original, ['Jazz', 'youtube']);
      for (final source in [...Service.values, Service.spotify]) {
        await archive.import(audio, 'same.mp3', source: source);
      }
      final copy = Archive(archive.dir);
      addTearDown(copy.http.close);
      await copy.load();
      final song = copy.local.values.single;
      expect(song.tags, [
        'Jazz',
        'youtube',
        'Spotify',
        'Яндекс Музыка',
        'SoundCloud',
      ]);
      await copy.editTags(song, []);
      final reopened = Archive(archive.dir);
      addTearDown(reopened.http.close);
      await reopened.load();
      expect(reopened.local.values.single.tags, isEmpty);
      expect(
        Service.fromPageUrl('https://youtube.com.fake/watch?v=2TOW_R44k8Y'),
        isNull,
      );
    },
  );
  test(
    'two clients share one server and keep independent offline files',
    () async {
      final root = await Directory.systemTemp.createTemp('musicbox');
      addTearDown(() => root.delete(recursive: true));
      final socket = await ServerSocket.bind('127.0.0.1', 0);
      final addr = '127.0.0.1:${socket.port}';
      await socket.close();
      final config = await File('${root.path}/config.yaml').writeAsString(
        'listen: $addr\ndata: ${root.path}/db\nlibrary: ${root.path}/music\n',
      );
      final token = 'a' * 32;
      final server = await Process.start(
        Platform.environment['MUSICBOX_SERVER'] ?? '../musicbox-server',
        ['--config', config.path],
        environment: {'MUSICBOX_TOKEN': token},
      );
      addTearDown(() async {
        server.kill();
        await server.exitCode;
      });
      final a = Archive(await root.createTemp('a')),
          b = Archive(await root.createTemp('b'));
      for (final client in [a, b]) {
        client.server = Uri.parse('http://$addr');
        client.token = token;
        addTearDown(() => client.http.close(force: true));
      }
      final file = await File(
        '${root.path}/demo.mp3',
      ).writeAsString('test audio');
      await a.import(file, 'demo.mp3');
      for (int i = 0; ; i++) {
        try {
          await uploadMissing(a, stillEnabled: () async => false);
          break;
        } on SocketException {
          if (i > 30) {
            rethrow;
          }
          await Future<void>.delayed(const Duration(milliseconds: 50));
        }
      }
      await b.sync();
      expect(b.remote, isEmpty);
      await uploadMissing(a);
      await uploadMissing(a);
      await a.sync();
      expect(a.remote.length, 1);
      await a.editArtists(a.local.values.single, [' Alpha ', 'Beta', 'ALPHA']);
      await a.editTags(a.local.values.single, ['#Рок', ' в   дорогу ', 'рок']);
      await a.toggle(Archive.favorites, a.local.values.single);
      await a.syncPlaylists();
      await b.sync();
      expect(b.remote.values.single.artists, ['Alpha', 'Beta']);
      expect(b.remote.values.single.tags, ['Рок', 'в дорогу']);
      expect(b.isFavorite(b.remote.values.single), isTrue);
      await b.toggle(Archive.favorites, b.remote.values.single);
      await b.syncPlaylists();
      await a.syncPlaylists();
      expect(a.playlists, isEmpty);
      expect(b.local, isEmpty);
      await b.download(b.remote.values.single);
      await b.addSourceTag(b.local.values.single, Service.spotify);
      await a.editTags(a.local.values.single, ['Рок', 'Новая метка']);
      await b.sync();
      expect(b.local.values.single.tags, ['Рок', 'Новая метка', 'Spotify']);
      await a.sync();
      expect(a.local.values.single.tags, ['Рок', 'Новая метка', 'Spotify']);
      await file.delete();
      await b.toggle('В дорогу', b.local.values.single);
      final offline = Archive(b.dir);
      await offline.load();
      expect(offline.local.values.single.artists, ['Alpha', 'Beta']);
      expect(
        offline.playlists['В дорогу'],
        contains(offline.local.keys.single),
      );
      expect(
        await offline.local.values.single.file!.readAsString(),
        'test audio',
      );
      await offline.editArtists(offline.local.values.single, ['Gamma', 'Beta']);
      await offline.editTags(offline.local.values.single, [
        'Электроника',
        'Танцы',
      ]);
      final resumed = Archive(b.dir)
        ..server = b.server
        ..token = token;
      addTearDown(() => resumed.http.close(force: true));
      await resumed.load();
      await resumed.sync();
      expect(resumed.remote.values.single.artists, ['Gamma', 'Beta']);
      expect(resumed.remote.values.single.tags, ['Электроника', 'Танцы']);
      await a.syncPlaylists();
      expect(a.playlists['В дорогу'], contains(resumed.local.keys.single));
      // Both devices edit the same list before seeing each other's change.
      final next = Song.parse({'ID': 'f' * 64, 'Name': 'new.mp3'});
      await a.toggle('В дорогу', next);
      await resumed.toggle('В дорогу', resumed.local.values.single);
      await a.syncPlaylists();
      await resumed.syncPlaylists();
      await a.syncPlaylists();
      expect(a.playlists['В дорогу'], {next.id});
      expect(resumed.playlists['В дорогу'], {next.id});
      await a.dir.delete(recursive: true);
      await resumed.editTags(resumed.local.values.single, []);
      await resumed.sync();
      expect(resumed.local.values.single.tags, isEmpty);
      expect(resumed.remote.values.single.tags, isEmpty);
      expect(resumed.remote.values.single.artists, ['Gamma', 'Beta']);
    },
  );
  test('legacy artist tag, collaborations and aliases', () {
    expect(
      artistNames(['AC/DC; A feat. B; b; Earth, Wind & Fire'], split: true),
      ['AC/DC', 'A', 'B', 'Earth, Wind & Fire'],
    );
    final duet = Song.parse({
      'Name': 'a.mp3',
      'ID': '0' * 64,
      'Artist': 'Рома ft. Ира',
    });
    final solo = Song.parse({
      'Name': 'b.mp3',
      'ID': '1' * 64,
      'Artists': ['ИРА'],
    });
    final unknown = Song.parse({'Name': 'c.mp3', 'ID': '2' * 64});
    final groups = groupSongs([duet, solo, unknown], LibraryView.artists);
    expect(groups['ира']!.tracks, [duet, solo]);
    expect(groups['рома']!.tracks, [duet]);
    expect(groups['']!.tracks, [unknown]);
  });
  test('tags are distinct from artists, case insensitive, many-to-many', () {
    final first = Song.parse({
      'Name': 'a.mp3',
      'ID': '0' * 64,
      'Tags': ['Echo', 'Live', 'LIVE'],
      'Artists': ['Echo'],
    });
    final second = Song.parse({
      'Name': 'b.mp3',
      'ID': '1' * 64,
      'Tags': ['echo'],
    });
    final third = Song.parse({'Name': 'c.mp3', 'ID': '2' * 64});
    final all = [first, second, third];
    final groups = groupSongs(all, LibraryView.tags);
    expect(groups['echo']!.tracks, [first, second]);
    expect(groups['live']!.tracks, [first]);
    expect(groups['']!.tracks, [third]);
    expect(groupSongs(all, LibraryView.artists)['echo']!.tracks, [first]);
  });
}
