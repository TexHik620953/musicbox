import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:musicbox/archive.dart';
import 'package:musicbox/playback.dart';
import 'bundle.dart';
import 'package:media_kit/media_kit.dart';

void main() {
  test(
    'old Opus downloads gain the PURL source once without changing audio',
    () async {
      final root = await Directory.systemTemp.createTemp('musicbox-legacy');
      addTearDown(() => root.delete(recursive: true));
      final file = File('${root.path}/old.opus');
      final result = await Process.run(bundle.tool('ffmpeg'), [
        '-loglevel',
        'error',
        '-f',
        'lavfi',
        '-i',
        'sine=duration=0.2',
        '-metadata',
        'purl=https://www.youtube.com/watch?v=2TOW_R44k8Y',
        '-metadata',
        'genre=Rock',
        file.path,
      ]);
      expect(result.exitCode, 0, reason: result.stderr.toString());
      final id = await digest(file);
      final folder = await root.createTemp('tracks');
      final old = Song.parse({
        'ID': id,
        'Name': 'old.opus',
        'Title': 'Old',
        'Tags': ['Rock'],
      });
      final archive = Archive(folder);
      addTearDown(archive.http.close);
      await file.copy(archive.audio(old).path);
      await File(
        '${folder.path}/$id.json',
      ).writeAsString(jsonEncode(old.toJson()));
      await archive.load();
      expect(archive.local[id]!.tags, ['Rock', 'YouTube']);
      expect(await digest(archive.audio(old)), id);
      await archive.editTags(archive.local[id]!, ['Rock']);
      final restarted = Archive(folder);
      addTearDown(restarted.http.close);
      await restarted.load();
      expect(restarted.local[id]!.tags, ['Rock']);
      final fresh = Archive(await root.createTemp('fresh'));
      addTearDown(fresh.http.close);
      expect((await fresh.import(file, 'new.opus')).tags, ['Rock', 'YouTube']);
    },
    skip: Platform.environment['MUSICBOX_NATIVE_TEST'] != '1',
  );
  test(
    'native playback, metadata and queue',
    () async {
      final root = await Directory.systemTemp.createTemp('musicbox-player');
      addTearDown(() => root.delete(recursive: true));
      final a = Archive(await root.createTemp('catalog'));
      void generate(String name, String title, String artist) {
        final result = Process.runSync(bundle.tool('ffmpeg'), [
          '-loglevel',
          'error',
          '-f',
          'lavfi',
          '-i',
          'sine=duration=3',
          '-metadata',
          'title=$title',
          '-metadata',
          'album=Test',
          '-metadata',
          'artist=$artist',
          '${root.path}/$name',
        ]);
        expect(result.exitCode, 0, reason: result.stderr.toString());
      }

      generate('mb-duet.flac', 'Duet', 'Alpha');
      expect(
        Process.runSync('metaflac', [
          '--set-tag=ARTIST=Beta',
          '--set-tag=ARTIST=ALPHA',
          '--set-tag=GENRE=Rock',
          '--set-tag=GENRE=Indie',
          '${root.path}/mb-duet.flac',
        ]).exitCode,
        0,
      );
      generate('mb-solo.mp3', 'Second', 'Alpha;Beta');
      final mp3 = File('${root.path}/mb-solo.mp3');
      final bytes = await mp3.readAsBytes();
      final offset = String.fromCharCodes(bytes).indexOf('Alpha;Beta');
      expect(offset, greaterThan(0));
      bytes[offset + 5] = 0;
      await mp3.writeAsBytes(bytes);
      for (final name in ['mb-duet.flac', 'mb-solo.mp3']) {
        await a.import(File('${root.path}/$name'), name);
      }
      final duet = a.local.values.first;
      expect(duet.artists, ['Alpha', 'Beta']);
      expect(duet.tags, ['Rock', 'Indie']);
      expect(duet.album, 'Test');
      final errors = <String>[];
      int requests = 0;
      final deck = Playback(
        errors.add,
        fetch: (url) async {
          requests++;
          expect(url.queryParameters, {
            'track_name': 'Duet',
            'artist_name': 'Alpha',
          });
          return '[{"trackName":"Duet","artistName":"Alpha","duration":3,"syncedLyrics":"[00:01]Timing"}]';
        },
        createPlayer: () async {
          final player = Player(
            configuration: const PlayerConfiguration(muted: true),
          );
          await (player.platform as NativePlayer).setProperty('ao', 'null');
          return player;
        },
      );
      addTearDown(deck.dispose);
      MediaKit.ensureInitialized(libmpv: bundle.audioEngine);
      await deck.volume.set(64);
      await deck.start(duet, a.local.values);
      final player = deck.player;
      await player.stream.position
          .firstWhere((p) => p.inMilliseconds > 50)
          .timeout(const Duration(seconds: 5));
      expect(deck.queue.length, 2);
      expect(player.state.volume, 64);
      for (final expected in [0, 64]) {
        final changed = player.stream.volume.firstWhere((v) => v == expected);
        await deck.volume.toggle();
        await changed.timeout(const Duration(seconds: 3));
        expect(player.state.volume, expected);
      }
      expect(requests, 0);
      await deck.setAutoLyrics(true);
      await player.pause();
      final ready = Completer<void>();
      deck.addListener(() {
        if (deck.lyrics != null && !ready.isCompleted) {
          ready.complete();
        }
      });
      await ready.future.timeout(const Duration(seconds: 5));
      expect(requests, 1);
      expect(deck.lyrics!.at(const Duration(seconds: 1)), 'Timing');
      await deck.setAutoLyrics(false);
      await player.play();
      await player.next();
      await player.stream.position
          .firstWhere((p) => deck.index == 1 && p.inMilliseconds > 100)
          .timeout(const Duration(seconds: 5));
      expect(deck.current!.title, 'Second');
      expect(deck.current!.artists, ['Alpha', 'Beta']);
      await player.setShuffle(true);
      await player.setPlaylistMode(PlaylistMode.loop);
      expect(player.state.shuffle, isTrue);
      expect(deck.queue.length, 2);
      expect(errors, isEmpty);
      await deck.clearQueue();
      expect(deck.queue, isEmpty);
      expect(deck.current, isNull);
      generate('from-video.opus', 'Stream', 'Nova');
      final opus = await a.import(
        File('${root.path}/from-video.opus'),
        'from-video.opus',
      );
      await deck.start(opus, [opus]);
      await player.stream.position
          .firstWhere(
            (p) => deck.current?.id == opus.id && p.inMilliseconds > 50,
          )
          .timeout(const Duration(seconds: 5));
      expect(errors, isEmpty);

      // An existing LRC has the same basename as the audio. Only MusicBox
      // should read it; the audio-only build of mpv cannot load subtitles.
      generate('with-lyrics.m4a', 'Lyrics', 'Nova');
      final track = await a.import(
        File('${root.path}/with-lyrics.m4a'),
        'with-lyrics.m4a',
      );
      await deck.saveLyrics(track, '[00:00.00]Начало\n[00:01.00]Припев');
      final loaded = Completer<void>();
      deck.addListener(() {
        if (deck.current?.id == track.id &&
            deck.lyrics != null &&
            !loaded.isCompleted) {
          loaded.complete();
        }
      });
      await deck.start(track, [track]);
      await player.stream.position
          .firstWhere(
            (p) => deck.current?.id == track.id && p.inMilliseconds > 200,
          )
          .timeout(const Duration(seconds: 5));
      await loaded.future.timeout(const Duration(seconds: 3));
      expect(deck.lyrics!.at(const Duration(seconds: 1)), 'Припев');
      await deck.start(duet, [duet, track, opus]);
      await player.stream.position
          .firstWhere(
            (p) => deck.current?.id == duet.id && p.inMilliseconds > 50,
          )
          .timeout(const Duration(seconds: 5));
      await deck.removeFromQueue(track.id);
      await a.deleteLocal(track);
      expect(deck.current!.id, duet.id);
      expect(deck.queue.map((s) => s.id), [duet.id, opus.id]);
      await deck.removeFromQueue(duet.id);
      await a.deleteLocal(duet);
      expect(deck.current!.id, opus.id);
      expect(deck.queue.single.id, opus.id);
      await deck.removeFromQueue(opus.id);
      await a.deleteLocal(opus);
      expect(deck.current, isNull);
      expect(deck.queue, isEmpty);
      expect(deck.lyrics, isNull);
      expect(player.state.playing, isFalse);
      expect(errors, isEmpty);
    },
    skip: Platform.environment['MUSICBOX_NATIVE_TEST'] != '1',
  );
}
