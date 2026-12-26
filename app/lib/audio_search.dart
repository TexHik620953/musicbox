part of 'music_links.dart';

String _words(String value) => _key(
  value.toLowerCase().replaceAll(RegExp(r'[^\p{L}\p{N}]+', unicode: true), ' '),
);

class Recording {
  final String id, title, channel;
  final int seconds;
  const Recording(this.id, this.title, this.channel, this.seconds);
  Service get service =>
      id.startsWith('https://') ? Service.soundcloud : Service.youtube;
  Uri get url {
    if (_videoId.hasMatch(id)) {
      return Uri.https('www.youtube.com', '/watch', {'v': id});
    }
    final link = MusicLink.parse(id);
    if (link.service != Service.soundcloud) {
      throw const FormatException('Неверный источник');
    }
    return link.audioSource!;
  }

  // Compare whole names. Never silently substitute a cover, live performance,
  // remix or a short clip merely because it ranks first in search.
  int score(LinkedTrack track) {
    final duration = track.seconds;
    if (duration == null ||
        track.artists.isEmpty ||
        (duration - seconds).abs() > 6) {
      return 0;
    }
    final artist = _words(track.artists.first);
    final name = _words(track.title);
    if (artist.isEmpty || name.isEmpty) return 0;
    final owner = _words(
      channel,
    ).replaceFirst(RegExp(r' (topic|official|vevo)$'), '');
    final direct =
        owner == artist ||
        owner == '${artist}music' ||
        owner == '${artist}vevo';
    var label = _words(title);
    final qualified = label.startsWith('$artist ');
    if (qualified) label = label.substring(artist.length + 1);
    if (!direct && !qualified && label != '$name $artist') return 0;
    if (label != name && label != '$name $artist') {
      if (!label.startsWith('$name ')) return 0;
      const extra = {
        'audio',
        'official',
        'music',
        'video',
        'lyrics',
        'lyric',
        'hd',
        'hq',
        'enhanced',
        'remastered',
        'original',
        'sub',
        'español',
      };
      if (!label.substring(name.length + 1).split(' ').every(extra.contains)) {
        return 0;
      }
    }
    return (direct ? 100 : 50) +
        (label == name ? 8 : 0) -
        (duration - seconds).abs();
  }
}

List<Recording> recordingResults(
  LinkedTrack track,
  String output, {
  bool soundcloud = false,
}) {
  final choices = <String, Recording>{};
  for (final line in const LineSplitter().convert(output).take(20)) {
    if (!line.startsWith('{')) continue;
    final Map row;
    try {
      final data = jsonDecode(line);
      if (data is! Map) continue;
      row = data;
    } on FormatException {
      continue;
    }
    final id = row[soundcloud ? 'webpage_url' : 'id'],
        title = row['title'],
        channel = row[soundcloud ? 'uploader' : 'channel'],
        duration = row['duration'];
    if (id is! String ||
        (soundcloud
            ? !RegExp(r'^https://soundcloud\.com/[\w-]+/[\w-]+$').hasMatch(id)
            : !_videoId.hasMatch(id)) ||
        title is! String ||
        duration is! num ||
        duration <= 0 ||
        (duration <= 31 && (track.seconds ?? 0) > 40) ||
        duration > 86400 ||
        ['is_live', 'is_upcoming'].contains(row['live_status']) ||
        ![null, 'public', 'unlisted'].contains(row['availability'])) {
      continue;
    }
    choices[id] = Recording(
      id,
      title,
      channel is String ? channel : '',
      duration.round(),
    );
  }
  return choices.values.toList()
    ..sort((a, b) => b.score(track).compareTo(a.score(track)));
}

Future<List<Recording>> _search(
  AudioDownload job,
  LinkedTrack track,
  String executable,
  Service service,
) async {
  final sc = service == Service.soundcloud;
  final artist = track.artists.firstOrNull ?? '';
  final choices = <String, Recording>{};
  for (final raw
      in sc
          ? ['$artist ${track.title}']
          : ['$artist ${track.title} audio', '$artist - ${track.title}']) {
    if (job.cancelled) throw const FormatException('Поиск отменён');
    final query = String.fromCharCodes(
      raw.replaceAll(RegExp(r'[\x00-\x1f\x7f]'), ' ').runes.take(220),
    );
    final String output;
    if (Platform.isAndroid) {
      job._android = AndroidTransfer();
      output = await job._android!.search(query, soundcloud: sc);
    } else {
      try {
        final process = await MediaRuntime.packaged.start(executable, [
          '--ignore-config',
          if (!sc) ..._youtubeOptions(job.firefox),
          '--encoding',
          'utf-8',
          '--flat-playlist',
          '--skip-download',
          '--socket-timeout',
          '12',
          '--retries',
          '1',
          '--print',
          '%(.{id,title,channel,duration,availability,live_status,uploader,webpage_url})j',
          '--',
          '${sc ? 'scsearch10' : 'ytsearch12'}:$query',
        ]);
        job._process = process;
        if (job.cancelled) process.kill();
        final stdout = process.stdout.transform(utf8.decoder).join();
        final stderr = process.stderr
            .transform(const Utf8Decoder(allowMalformed: true))
            .join();
        final status = await process.exitCode.timeout(
          const Duration(seconds: 40),
          onTimeout: () {
            process.kill(ProcessSignal.sigkill);
            return -1;
          },
        );
        output = await stdout;
        final errors = await stderr;
        if (status != 0) {
          throw DownloadFailure(
            status == -1
                ? DownloadIssue.timeout
                : DownloadIssue.classify(errors),
          );
        }
      } on ProcessException {
        throw const MissingDownloader();
      } finally {
        job._process = null;
      }
    }
    for (final candidate in recordingResults(track, output, soundcloud: sc)) {
      choices[candidate.id] = candidate;
    }
    if (choices.values.any((c) => c.score(track) > 0) ||
        track.seconds == null) {
      break;
    }
  }
  return choices.values.toList()
    ..sort((a, b) => b.score(track).compareTo(a.score(track)));
}
