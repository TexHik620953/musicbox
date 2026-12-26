import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:musicbox/archive.dart';
import 'package:musicbox/downloads.dart';
import 'package:musicbox/music_links.dart';

const spotifyId = '7yCF65vpc7sUwPjftI0iFb';
const youtubeId = 'TADxdahPBUA';
const imageUrl = 'https://image-cdn-fa.spotifycdn.com/image/abc123';
const images = [
  {'url': imageUrl, 'maxWidth': 640},
  {'url': 'https://i.scdn.co/image/small', 'maxWidth': 64},
  {'url': 'https://evil.example/image/x', 'maxWidth': 4096},
];
const trackData = {
  'type': 'track',
  'title': 'Happy Nation',
  'subtitle': 'Ace of Base',
  'uri': 'spotify:track:$spotifyId',
};

String page(Map entity) =>
    '''<script id="__NEXT_DATA__">
{"props":{"pageProps":{"state":{"data":{"entity":${jsonEncode(entity)}}}}}}
</script>''';

void main() {
  final link = MusicLink.parse(
    'https://open.spotify.com/playlist/5bvtjp7cDcIi4hVXXMyoAW',
  );
  final youtube = MusicLink.parse('https://youtu.be/$youtubeId');
  final png = File('assets/musicbox.png').readAsBytesSync();

  test(
    'Spotify playlist uses individual track art even with a YouTube recording',
    () async {
      final result = await link.resolve(
        fetch: (_) async => page({
          'type': 'playlist',
          'visualIdentity': {
            'image': [
              {'url': 'https://i.scdn.co/image/mosaic'},
            ],
          },
          'trackList': [trackData],
        }),
      );
      final track = result.tracks.single.withRecording(
        const Recording(youtubeId, 'Test', 'Channel', 255),
      );
      final requests = <Uri>[];
      final artwork = Artwork(
        fetch: (url) async {
          requests.add(url);
          return page({
            ...trackData,
            'visualIdentity': {'image': images},
          });
        },
        image: (url) async {
          requests.add(url);
          return png;
        },
      );
      expect(await artwork.load(link, track), png);
      expect(requests.map((url) => '$url'), [
        'https://open.spotify.com/embed/track/$spotifyId',
        imageUrl,
      ]);
    },
  );

  test(
    'Spotify track and album already provide artwork, with no second lookup',
    () async {
      for (final type in ['album', 'track']) {
        final source = MusicLink.parse(
          'https://open.spotify.com/$type/$spotifyId',
        );
        final result = await source.resolve(
          fetch: (_) async => page({
            ...trackData,
            'type': type,
            'coverArt': {'sources': images},
            if (type == 'album') 'trackList': [trackData],
          }),
        );
        expect(result.tracks.single.spotifyCover.toString(), imageUrl);
      }
    },
  );

  test(
    'YouTube uses the selected video and falls back when maxres is unavailable',
    () async {
      final requests = <Uri>[];
      final artwork = Artwork(
        image: (url) async {
          requests.add(url);
          if (url.path.endsWith('maxresdefault.jpg')) {
            throw const HttpException('404');
          }
          return png;
        },
      );
      final link = MusicLink.parse(
        'https://youtube.com/watch?v=12345678901&list=PLabc',
      );
      expect(
        await artwork.load(link, LinkedTrack('Test', [], videoId: youtubeId)),
        png,
      );
      expect(requests.map((url) => '$url'), [
        'https://i.ytimg.com/vi/$youtubeId/maxresdefault.jpg',
        'https://i.ytimg.com/vi/$youtubeId/hqdefault.jpg',
      ]);
    },
  );

  test(
    'missing or invalid art leaves audio intact; cover retry survives restart',
    () async {
      final dir = await Directory.systemTemp.createTemp('mb-cover');
      addTearDown(() => dir.delete(recursive: true));
      final archive = Archive(dir);
      addTearDown(archive.http.close);
      final audio = await File('${dir.path}/test.mp3').writeAsBytes([1, 2, 3]);
      final track = LinkedTrack('Test', ['Test artist']);
      int calls = 0;
      final queue = DownloadQueue(
        archive,
        artwork: Artwork(
          image: (url) async {
            expect(url.host, 'i.ytimg.com');
            return ++calls <= 2 ? Uint8List.fromList([1, 2, 3]) : png;
          },
        ),
      );
      addTearDown(queue.dispose);
      queue.enqueueImport('Test', [
        ImportEntry(
          track,
          link: youtube,
          file: audio,
          filename: 'test.mp3',
          playlist: 'Videos',
        ),
      ]);
      await queue.idle;
      expect(queue.batches.single.ready, 1);
      final song = archive.local.values.single;
      expect(song.cover, isNull);
      expect(
        queue.batches.single.items.single.coverStatus,
        'Обложка недоступна',
      );
      final entry = ImportEntry(
        track,
        link: youtube,
        match: song,
        coverOnly: true,
      );
      for (var n = 0; n < 2; n++) {
        queue.enqueueImport('Cover', [entry]);
        await queue.idle;
        expect(queue.batches.last.ready, 1);
      }
      expect(calls, 3);
      final reopened = Archive(dir);
      addTearDown(reopened.http.close);
      await reopened.load();
      final saved = reopened.local.values.single;
      expect(await saved.cover!.readAsBytes(), png);
      expect(await digest(saved.file!), song.id);
      expect(saved.tags, contains('YouTube'));
      expect(reopened.playlists['Videos'], {song.id});
      expect(dir.listSync().where((f) => f.path.endsWith('.part')), isEmpty);
    },
  );

  if (Platform.environment['MUSICBOX_ONLINE_TEST'] == '1') {
    test('live YouTube preview without browser or audio download', () async {
      final data = await const Artwork().load(
        youtube,
        LinkedTrack('Happy Nation', []),
      );
      expect(data, isNotNull);
      stdout.writeln('YouTube thumbnail: ${data!.length} bytes');
    });
  }
}
