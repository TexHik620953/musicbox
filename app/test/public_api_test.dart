import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:musicbox/lyrics.dart';
import 'package:musicbox/music_links.dart';
import 'package:musicbox/public_api.dart';
import 'bundle.dart';

void main() {
  test('links keep the archive and external service origins separate', () {
    expect(
      MusicLink.parse(
        'https://music.yandex.ru/album/12/track/34?from=share',
      ).metadata.toString(),
      'https://api.music.yandex.net/tracks/34',
    );
    expect(
      MusicLink.parse('https://music.yandex.ru/playlists/ps.a-b').metadata.path,
      '/playlist/ps.a-b',
    );
  });
  if (Platform.environment['MUSICBOX_ONLINE_TEST'] != '1') {
    return;
  }
  for (final tool in [bundle.tool('yt-dlp'), '']) {
    test(
      'live YouTube watch playlist via ${tool.isEmpty ? 'page' : tool}',
      () async {
        final result =
            await MusicLink.parse(
              'https://www.youtube.com/watch?v=2TOW_R44k8Y&list=PLMyinIwCouAY',
            ).resolve(
              executable: tool,
              fetch: tool.isEmpty
                  ? publicText
                  : (_) => throw StateError('Expected bundled downloader'),
            );
        expect(result.tracks.length, greaterThan(1));
        expect(result.tracks.map((t) => t.videoId), contains('2TOW_R44k8Y'));
        expect(
          result.tracks.map((t) => t.videoId).toSet().length,
          result.tracks.length,
        );
      },
    );
  }
  for (final link in [
    'https://open.spotify.com/playlist/37i9dQZF1DXcBWIGoYBM5M',
    'https://music.yandex.ru/users/yamusic-daily/playlists/1036',
    'https://youtu.be/dQw4w9WgXcQ',
    'https://soundcloud.com/forss/flickermood',
  ]) {
    test('live public metadata ${Uri.parse(link).host}', () async {
      expect((await MusicLink.parse(link).resolve()).tracks, isNotEmpty);
    });
  }
  test('live LRCLIB', () async {
    expect(
      await findLyrics('Creep', 'Radiohead', const Duration(seconds: 239)),
      isNotEmpty,
    );
  });
}
