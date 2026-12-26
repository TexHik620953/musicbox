import 'dart:convert';
import 'dart:io';
import 'archive.dart';
import 'public_api.dart';

class LyricMatch {
  final String title, artist, album, lrc;
  final int seconds;
  LyricMatch(this.title, this.artist, this.album, this.seconds, this.lrc);
  bool matches(String title, String artist, Duration duration) =>
      artist.isNotEmpty &&
      this.artist.toLowerCase() == artist.toLowerCase() &&
      this.title.toLowerCase() == title.toLowerCase() &&
      duration.inSeconds > 0 &&
      (seconds - duration.inSeconds).abs() <= 2;
}

Future<List<LyricMatch>> findLyrics(
  String title,
  String artist,
  Duration duration, {
  FetchText fetch = publicText,
}) async {
  final url = Uri.https('lrclib.net', '/api/search', {
    'track_name': title.trim(),
    if (artist.trim().isNotEmpty) 'artist_name': artist.trim(),
  });
  final rows = jsonDecode(await fetch(url));
  if (rows is! List) {
    throw const FormatException('Некорректный ответ LRCLIB');
  }
  final options = <LyricMatch>[];
  for (final row in rows.whereType<Map>()) {
    final lrc = row['syncedLyrics'];
    if (lrc is! String ||
        row['trackName'] is! String ||
        row['artistName'] is! String) {
      continue;
    }
    try {
      Lyrics.parse(lrc);
    } on FormatException {
      continue;
    }
    options.add(
      LyricMatch(
        row['trackName'],
        row['artistName'],
        row['albumName'] is String ? row['albumName'] : '',
        row['duration'] is num ? row['duration'].round() : 0,
        lrc,
      ),
    );
  }
  options.sort(
    (a, b) => (a.seconds - duration.inSeconds).abs().compareTo(
      (b.seconds - duration.inSeconds).abs(),
    ),
  );
  return options;
}

Future<String?> matchingLyrics(
  String title,
  String artist,
  Duration duration, {
  required FetchText fetch,
}) async {
  final hits = await findLyrics(title, artist, duration, fetch: fetch);
  return hits
      .where((hit) => hit.matches(title, artist, duration))
      .firstOrNull
      ?.lrc;
}

File lyricsFile(Song song) => File('${song.file!.parent.path}/${song.id}.lrc');

int _writeId = 0;

// Playback, import and a manual edit can finish in any order. Only a manual
// edit may replace an existing file. Keep the final check and rename together.
Future<Lyrics?> storeLyrics(
  Song song,
  String text, {
  bool Function()? ifMissing,
}) async {
  final parsed = Lyrics.parse(text);
  final file = lyricsFile(song);
  final temp = File('${file.path}.${_writeId++}.part');
  try {
    await temp.writeAsString(text, flush: true);
    if (ifMissing != null && (!ifMissing() || file.existsSync())) return null;
    temp.renameSync(file.path);
    return parsed;
  } finally {
    if (await temp.exists()) await temp.delete();
  }
}

class Lyrics {
  final Map<int, String> lines;
  final List<int> times;
  Lyrics._(this.lines) : times = lines.keys.toList()..sort();
  factory Lyrics.parse(String text) {
    final stamp = RegExp(r'\[(\d+):([0-5]\d)(?:[.:](\d{1,3}))?\]');
    final offset = int.parse(
      RegExp(
            r'\[offset:([+-]?\d+)\]',
            caseSensitive: false,
          ).firstMatch(text)?[1] ??
          '0',
    );
    final lines = <int, String>{};
    for (final row in text.split('\n')) {
      final words = row.replaceAll(stamp, '').trim();
      for (final match in stamp.allMatches(row)) {
        final ms =
            int.parse(match[1]!) * 60000 +
            int.parse(match[2]!) * 1000 +
            int.parse((match[3] ?? '').padRight(3, '0'));
        lines[ms - offset] = words;
      }
    }
    if (lines.isEmpty) {
      throw const FormatException('В LRC нет временных меток');
    }
    return Lyrics._(lines);
  }
  String at(Duration position) {
    final index = indexAt(position);
    return index < 0 ? '' : lines[times[index]]!;
  }

  int indexAt(Duration position) {
    int low = 0, high = times.length;
    while (low < high) {
      final mid = (low + high) ~/ 2;
      if (times[mid] <= position.inMilliseconds) {
        low = mid + 1;
      } else {
        high = mid;
      }
    }
    return low - 1;
  }
}
