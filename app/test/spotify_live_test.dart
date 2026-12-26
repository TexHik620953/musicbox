import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:musicbox/archive.dart';
import 'package:musicbox/downloads.dart';
import 'package:musicbox/lyrics.dart';
import 'package:musicbox/music_links.dart';
import 'bundle.dart';

void main() {
  final url = Platform.environment['MUSICBOX_SPOTIFY_TEST_URL'];
  if (url == null) return;
  test(
    'live public playlist and full recordings in a temporary library',
    () async {
      final link = MusicLink.parse(url);
      final result = await link.resolve();
      final count =
          int.tryParse(
            Platform.environment['MUSICBOX_SPOTIFY_TEST_COUNT'] ?? '',
          ) ??
          1;
      final dir = await Directory.systemTemp.createTemp('mb-source-check');
      addTearDown(() => dir.delete(recursive: true));
      final archive = Archive(dir);
      addTearDown(archive.http.close);
      final queue = DownloadQueue(archive);
      addTearDown(queue.dispose);
      final tool = bundle.tool('yt-dlp');
      final playlist = result.name ?? Archive.favorites;
      final withLyrics =
          Platform.environment['MUSICBOX_SPOTIFY_TEST_LYRICS'] == '1';
      var sawProgress = false;
      queue.addListener(() {
        if (queue.current?.state == DownloadState.receiving &&
            (queue.current?.received ?? 0) > 0) {
          sawProgress = true;
        }
      });
      queue.enqueueImport(playlist, [
        for (final track in result.tracks.take(count))
          ImportEntry(
            track,
            link: link,
            playlist: playlist,
            downloadLyrics: withLyrics,
            executable: tool,
            createDownload: () => AudioDownload(logDirectory: dir),
          ),
      ]);
      await queue.idle;
      final batch = queue.batches.single;
      stdout.writeln(
        '${result.tracks.length} entries; ${batch.ready}/${batch.items.length} saved, progress=$sawProgress',
      );
      for (final item in batch.items) {
        if (!item.ready) {
          stdout.writeln('${item.title}: ${item.error}');
          continue;
        }
        final track = item.entry!.track;
        final song = archive.local[item.song!.id]!;
        expect(song.tags, containsAll(['Spotify', item.source!]));
        expect(song.title, track.title);
        expect(song.artists, track.artists);
        final probe = await Process.run(bundle.tool('ffprobe'), [
          '-v',
          'error',
          '-show_entries',
          'format=duration',
          '-of',
          'default=noprint_wrappers=1:nokey=1',
          song.file!.path,
        ]);
        expect(probe.exitCode, 0);
        final seconds = double.parse((probe.stdout as String).trim());
        stdout.writeln(
          '${song.title}: ${item.source} $seconds s, ${song.size} bytes',
        );
        expect(seconds, closeTo(track.seconds!, 8));
        expect(song.cover, isNotNull, reason: item.coverStatus);
        stdout.writeln(
          '${item.coverStatus}: ${await song.cover!.length()} bytes',
        );
        if (withLyrics) {
          expect(await audioSeconds(song.file!.path), closeTo(seconds, 1));
          final lrc = lyricsFile(song);
          expect(await lrc.exists(), isTrue, reason: item.lyricsStatus);
          final parsed = Lyrics.parse(await lrc.readAsString());
          expect(parsed.times, isNotEmpty);
          stdout.writeln(
            '${item.lyricsStatus}: ${parsed.times.length} timestamps',
          );
        }
      }
      expect(batch.items.first.error, isNull);
      expect(sawProgress, isTrue);
      final reopened = Archive(dir);
      addTearDown(reopened.http.close);
      await reopened.load();
      expect(reopened.local.keys.toSet(), archive.local.keys.toSet());
      for (final song in reopened.local.values) {
        expect(await song.cover!.exists(), isTrue);
      }
      expect(reopened.playlists[playlist], archive.local.keys.toSet());
    },
    timeout: const Timeout(Duration(minutes: 10)),
  );
}
