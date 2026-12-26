import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:musicbox/archive.dart';
import 'package:musicbox/clip_player.dart';
import 'package:musicbox/media_runtime.dart';
import 'package:musicbox/music_links.dart';
import 'package:musicbox/peer.dart';
import 'bundle.dart';

// Exercise the actual packaged yt-dlp and FFmpeg with a synthetic video.
// Use a loopback URL or a local yt-dlp manifest instead of contacting YouTube.
class _LocalSource extends MediaRuntime {
  final String url;
  File? manifest;
  final calls = <List<String>>[];
  _LocalSource(this.url) : super(bundle.root);

  @override
  Future<Process> start(
    String executable,
    List<String> arguments, {
    String? workingDirectory,
  }) {
    expect(arguments.last, 'https://www.youtube.com/watch?v=12345678901');
    calls.add(arguments);
    final info = manifest;
    return super.start(executable, [
      ...arguments.take(arguments.length - 2),
      if (info != null) ...['--load-info-json', info.path] else ...['--', url],
    ], workingDirectory: workingDirectory);
  }
}

Future<void> _probe(File file, String type) async {
  final result = await Process.run(bundle.tool('ffprobe'), [
    '-v',
    'error',
    '-show_entries',
    'stream=codec_type:format=duration',
    '-of',
    'json',
    file.path,
  ]);
  expect(result.exitCode, 0, reason: result.stderr.toString());
  final data = jsonDecode(result.stdout);
  expect(data['streams'], [
    {'codec_type': type},
  ]);
  expect(double.parse(data['format']['duration']), closeTo(4, .15));
}

void main() {
  test(
    'YouTube saves independent streams; desktop frames follow a seek and audio-only stays optional',
    () async {
      final root = await Directory.systemTemp.createTemp('mb-clip-');
      addTearDown(() => root.delete(recursive: true));
      final movie = File('${root.path}/original.mp4');
      final generate = await Process.run(bundle.tool('ffmpeg'), [
        '-v',
        'error',
        '-f',
        'lavfi',
        '-i',
        'testsrc2=size=320x180:rate=25',
        '-f',
        'lavfi',
        '-i',
        'sine=duration=4',
        '-shortest',
        '-c:v',
        'mpeg4',
        '-c:a',
        'aac',
        movie.path,
      ]);
      expect(generate.exitCode, 0, reason: generate.stderr.toString());
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      final videoFile = File('${root.path}/video.mp4');
      final audioFile = File('${root.path}/audio.m4a');
      final split = await Process.run(bundle.tool('ffmpeg'), [
        '-v',
        'error',
        '-i',
        movie.path,
        '-an',
        '-c',
        'copy',
        videoFile.path,
        '-vn',
        '-c',
        'copy',
        audioFile.path,
      ]);
      expect(split.exitCode, 0, reason: split.stderr.toString());
      final files = {
        '/original.mp4': await movie.readAsBytes(),
        '/video.mp4': await videoFile.readAsBytes(),
        '/audio.m4a': await audioFile.readAsBytes(),
      };
      server.listen((req) {
        final bytes = files[req.uri.path]!;
        req.response.headers.contentType = ContentType('video', 'mp4');
        req.response.contentLength = bytes.length;
        req.response.add(bytes);
        req.response.close();
      });
      final base = 'http://127.0.0.1:${server.port}';
      final runtime = _LocalSource('$base/original.mp4');
      final manifest = await File('${root.path}/dash.json').writeAsString(
        jsonEncode({
          'id': '12345678901',
          'title': 'Demo',
          'extractor': 'generic',
          'extractor_key': 'Generic',
          'webpage_url': runtime.url,
          'formats': [
            {
              'url': '$base/video.mp4',
              'format_id': '137',
              'vcodec': 'mp4v',
              'height': 180,
              'acodec': 'none',
              'ext': 'mp4',
            },
            {
              'url': '$base/audio.m4a',
              'format_id': '140',
              'vcodec': 'none',
              'acodec': 'mp4a',
              'ext': 'm4a',
            },
          ],
        }),
      );
      final link = MusicLink.parse('https://youtu.be/12345678901');
      for (final (video, dash) in [
        (true, false),
        (false, false),
        (true, true),
      ]) {
        runtime.manifest = dash ? manifest : null;
        final progress = <int>[];
        final archive = Archive(await root.createTemp('library'));
        addTearDown(archive.http.close);
        final task = AudioDownload(runtime: runtime, logDirectory: root)
          ..keepVideo = video
          ..onProgress = (bytes, _) => progress.add(bytes);
        final song = await task.downloadAudio(
          link,
          LinkedTrack('Тест', ['Artist']),
          archive,
        );
        await _probe(song.file!, 'audio');
        expect(song.tags, contains('YouTube'));
        expect(runtime.calls.last.contains('--keep-video'), video);
        if (dash) {
          expect(
            progress.last,
            files['/video.mp4']!.length + files['/audio.m4a']!.length,
          );
        }
        if (!video) {
          expect(song.video, isNull);
          continue;
        }
        await _probe(song.video!, 'video');
        await archive.editTags(song, ['clip']);
        final reopened = Archive(archive.dir);
        addTearDown(reopened.http.close);
        await reopened.load();
        final clip = reopened.local.values.single.video!;
        expect(clip.path, song.video!.path);
        if (dash) {
          final phone = Archive(await root.createTemp('phone'));
          addTearDown(phone.http.close);
          await phone.import(song.file!, song.name);
          final png = await File('assets/musicbox.png').readAsBytes();
          await reopened.saveCover(reopened.local[song.id]!, png);
          final share = await Share.start(
            InternetAddress.loopbackIPv4,
            reopened.local.values.toList(),
          );
          addTearDown(share.close);
          final peer = Peer(share.invitation);
          addTearDown(peer.close);
          await peer.receive(phone, (await peer.preview()).songs, null);
          final received = phone.local[song.id]!;
          await _probe(received.video!, 'video');
          expect(await digest(received.video!), await digest(clip));
          expect(await received.cover!.readAsBytes(), png);
        }
        final frames = await clipFrames(runtime, clip, 0).take(2).toList();
        expect(frames, hasLength(2));
        expect(frames.first.length, 512 * 288 * 4);
        final later = await clipFrames(runtime, clip, 2500).first;
        expect(later, isNot(equals(frames.first)));
        expect(await digest(song.file!), song.id);
        expect(
          archive.dir.listSync().where((f) => f.path.endsWith('.part')),
          isEmpty,
        );
      }
    },
    skip: Platform.environment['MUSICBOX_NATIVE_TEST'] != '1',
    timeout: const Timeout(Duration(minutes: 1)),
  );
}
