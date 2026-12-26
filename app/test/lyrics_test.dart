import 'dart:io';
import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:musicbox/lyrics.dart';
import 'package:musicbox/archive.dart';
import 'package:musicbox/playback.dart';

void main() {
  test(
    'LRCLIB skips invalid and plain text, sorts by length and checks identity',
    () async {
      const duration = Duration(seconds: 180);
      final options = await findLyrics(
        'June',
        'A & B',
        duration,
        fetch: (uri) async {
          expect(uri.queryParameters, {
            'artist_name': 'A & B',
            'track_name': 'June',
          });
          return jsonEncode([
            for (final n in [220, 181])
              {
                'trackName': 'June',
                'artistName': 'A & B',
                'duration': n,
                'syncedLyrics': '[00:01]Line',
              },
            {
              'trackName': 'June',
              'artistName': 'A & B',
              'syncedLyrics': 'missing timestamps',
            },
            {
              'trackName': 'June',
              'artistName': 'A & B',
              'plainLyrics': 'no sync',
            },
          ]);
        },
      );
      expect(options.map((o) => o.seconds), [181, 220]);
      expect(options.first.matches('June', 'A & B', duration), isTrue);
      expect(options.first.matches('June', 'B', duration), isFalse);
      expect(options.last.matches('June', 'A & B', duration), isFalse);
    },
  );
  test(
    'local LRC wins and a late result never replaces a different song',
    () async {
      final dir = await Directory.systemTemp.createTemp('mb-lrc');
      addTearDown(() => dir.delete(recursive: true));
      final song = Song('a' * 64, 'a.mp3', 'A', [
        'Singer',
      ], File('${dir.path}/a.mp3'));
      final deck = Playback(fail)..current = song;
      addTearDown(deck.dispose);
      expect(deck.autoLyrics, isFalse);
      await deck.saveLyrics(song, '[00:01]First');
      await deck.setAutoLyrics(true);
      await deck.saveLyrics(song, '[00:01]Second', automatic: true);
      expect(deck.lyrics!.at(const Duration(seconds: 2)), 'First');
      final next = Playback(fail)..loadPreferences(dir);
      addTearDown(next.dispose);
      expect(next.autoLyrics, isTrue);
      deck.current = null;
      await deck.saveLyrics(song, '[00:01]Other');
      expect(deck.lyrics!.at(const Duration(seconds: 2)), 'First');
      expect(
        await File('${dir.path}/${song.id}.lrc').readAsString(),
        '[00:01]Other',
      );
    },
  );
  test('multiple stamps, offset, silence and backwards seek', () {
    final lyrics = Lyrics.parse(
      '[offset:+100]\n[00:01.20][01:01.2]Припев\n[00:02.005]\n',
    );
    String at(int ms) => lyrics.at(Duration(milliseconds: ms));
    expect(at(1099), '');
    expect(at(1100), 'Припев');
    expect(at(1905), '');
    expect(at(61100), 'Припев');
    expect(at(0), '');
  });
}
