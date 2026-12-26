import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'package:audio_metadata_reader/audio_metadata_reader.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart' show listEquals, setEquals;
import 'package:path/path.dart' as p;
import 'music_source.dart';

Future<String> digest(File f) async =>
    (await sha256.bind(f.openRead()).first).toString();

final _delimiters = RegExp(
  r'[;\x00]|\s+(?:feat(?:uring)?|ft)\.?\s+',
  caseSensitive: false,
);
List<String> artistNames(Iterable<String> input, {bool split = false}) {
  final seen = <String>{};
  return List.unmodifiable(
    input
        .expand((s) => split ? s.split(_delimiters) : [s])
        .map((s) => s.trim().replaceAll(RegExp(r'\s+'), ' '))
        .where((s) => s.isNotEmpty && seen.add(s.toLowerCase())),
  );
}

List<String> tagNames(Iterable<String> values) => artistNames(
  values.map((s) => s.trim().replaceFirst(RegExp(r'^#+\s*'), '')),
);

enum LabelKind {
  artist('artists', 'Artists', 'Edited', 'Pending'),
  tag('tags', 'Tags', 'TagsEdited', 'TagsPending');

  const LabelKind(this.route, this.field, this.edited, this.pending);
  final String route, field, edited, pending;
  List<String> names(Song song) => this == artist ? song.artists : song.tags;
  bool isEdited(Song song) => this == artist ? song.edited : song.tagsEdited;
}

/// Each file has its own checksum; the track ID always identifies the audio.
enum Attachment {
  cover('Cover', 'Обложка', 8 << 20),
  video('Video', 'Видео', 1 << 30);

  const Attachment(this.field, this.label, this.limit);
  final String field, label;
  final int limit;
  File? file(Song? song) => this == cover ? song?.cover : song?.video;
  File path(File audio, String id) => this == cover
      ? File('${audio.path}.cover')
      : File('${audio.parent.path}/$id.video.mkv');
}

class AttachmentInfo {
  final String hash;
  final int size;
  const AttachmentInfo(this.hash, this.size);

  static AttachmentInfo? parse(Map data, Attachment kind) {
    final hash = data['${kind.field}Hash'], size = data['${kind.field}Size'];
    if (hash == null && size == null) return null;
    if (hash is! String ||
        !RegExp(r'^[0-9a-f]{64}$').hasMatch(hash) ||
        size is! int ||
        size <= 0 ||
        size > kind.limit) {
      throw FormatException('${kind.label}: неверные данные файла');
    }
    return AttachmentInfo(hash, size);
  }

  Map<String, dynamic> fields(Attachment kind) => {
    '${kind.field}Hash': hash,
    '${kind.field}Size': size,
  };
}

class Song {
  final String id, name, title, album;
  final List<String> artists;
  final bool edited;
  final List<String> tags;
  final bool tagsEdited;
  String get artist => artists.join(' • ');
  final File? file, cover, video;
  final int? size;
  final Map<Attachment, AttachmentInfo> attachments;

  Iterable<Attachment> missing(Song? local) => attachments.keys.where(
    (kind) =>
        kind.file(local) == null ||
        kind == Attachment.cover &&
            local?.attachments[kind]?.hash != attachments[kind]!.hash,
  );
  bool needsTransfer(Song? local) => local == null || missing(local).isNotEmpty;
  int? transferSize(Song? local) {
    final audioBytes = local == null ? size : 0;
    if (audioBytes == null) return null;
    return missing(
      local,
    ).fold<int>(audioBytes, (n, kind) => n + attachments[kind]!.size);
  }

  Song(
    this.id,
    this.name,
    this.title,
    this.artists, [
    this.file,
    this.album = '',
    this.cover,
    this.edited = false,
    this.tags = const [],
    this.tagsEdited = false,
    this.size,
    this.video,
    this.attachments = const {},
  ]);
  factory Song.parse(Map m, [File? file]) {
    final String id = m['ID'], name = m['Name'];
    if (!RegExp(r'^[a-f0-9]{64}$').hasMatch(id) ||
        !RegExp(
          r'\.(mp3|flac|wav|ogg|opus|m4a|aac|alac|aiff)$',
          caseSensitive: false,
        ).hasMatch(name)) {
      throw const FormatException('Неподдерживаемый файл');
    }
    return Song(
      id,
      name,
      m['Title'] ?? name,
      m['Artists'] is List
          ? artistNames(List<String>.from(m['Artists']))
          : artistNames([m['Artist'] ?? ''], split: true),
      file,
      m['Album'] ?? '',
      file != null && m['Cover'] == true ? File('${file.path}.cover') : null,
      m['Edited'] == true,
      tagNames(List<String>.from(m['Tags'] ?? const [])),
      m['TagsEdited'] == true,
      m['Size'] is int && m['Size'] >= 0 ? m['Size'] : null,
      file != null && m['Video'] == true
          ? File('${file.parent.path}/$id.video.mkv')
          : null,
      {
        for (final kind in Attachment.values)
          if (file == null || m[kind.field] == true)
            kind: ?AttachmentInfo.parse(m, kind),
      },
    );
  }
  Map<String, dynamic> toJson({bool includeAttachments = true}) => {
    'ID': id,
    'Name': name,
    'Title': title,
    'Artist': artists.join('; '),
    'Artists': artists,
    'Edited': edited,
    'Tags': tags,
    'TagsEdited': tagsEdited,
    'Cover': includeAttachments && cover != null,
    if (includeAttachments && video != null) 'Video': true,
    if (includeAttachments)
      for (final entry in attachments.entries) ...entry.value.fields(entry.key),
    'Album': album,
    'Size': ?size,
  };
  Song withLabels(LabelKind kind, List<String> names, bool edited) =>
      Song.parse({...toJson(), kind.field: names, kind.edited: edited}, file);
}

enum LibraryView {
  tracks('Треки', 'Трек, исполнитель, тег или альбом', ''),
  artists('Исполнители', 'Найти исполнителя', 'Неизвестный исполнитель'),
  tags('Теги', 'Найти тег', 'Без тегов'),
  albums('Альбомы', 'Найти альбом', 'Неизвестный альбом');

  const LibraryView(this.title, this.hint, this.emptyLabel);
  final String title, hint, emptyLabel;
}

class SongGroup {
  final String name;
  final tracks = <Song>[];
  final LibraryView view;
  SongGroup(this.name, this.view);
  String get label => name.isEmpty ? view.emptyLabel : name;
}

Map<String, SongGroup> groupSongs(Iterable<Song> songs, LibraryView view) {
  final groups = <String, SongGroup>{};
  if (view == LibraryView.tracks) {
    return groups;
  }
  for (final song in songs) {
    final values = switch (view) {
      LibraryView.artists => song.artists,
      LibraryView.tags => song.tags,
      LibraryView.albums => [song.album],
      LibraryView.tracks => const <String>[],
    };
    for (final name in values.isEmpty ? [''] : values) {
      groups
          .putIfAbsent(name.toLowerCase(), () => SongGroup(name, view))
          .tracks
          .add(song);
    }
  }
  return groups;
}

Future<void> _writeTags(File file, Map<String, dynamic> tags) async {
  final tmp = File('${file.path}.part');
  await tmp.writeAsString(jsonEncode(tags), flush: true);
  await tmp.rename(file.path);
}

// audio_metadata_reader currently truncates some text fields at the first NUL.
// For standard, uncompressed ID3v2.4 text frames keep every value.
List<String> _id3Values(File path, String field) {
  final file = path.openSync();
  int size(List<int> bytes) => bytes.fold(0, (n, b) => (n << 7) | b);
  try {
    final header = file.readSync(10);
    if (header.length != 10 ||
        !listEquals(header.take(4).toList(), [73, 68, 51, 4]) ||
        header[5] & 0xc0 != 0) {
      return [];
    }
    final end = 10 + size(header.sublist(6));
    while (file.positionSync() + 10 <= end) {
      final frame = file.readSync(10);
      if (frame.length < 10 || frame.first == 0) {
        break;
      }
      final length = size(frame.sublist(4, 8));
      if (length < 1 || file.positionSync() + length > end) {
        break;
      }
      if (String.fromCharCodes(frame.take(4)) != field) {
        file.setPositionSync(file.positionSync() + length);
        continue;
      }
      if (frame[9] != 0 || length > 65536) {
        break;
      }
      final bytes = file.readSync(length);
      if (bytes.length != length) {
        break;
      }
      final text = switch (bytes[0]) {
        0 => latin1.decode(bytes.sublist(1)),
        3 => utf8.decode(bytes.sublist(1), allowMalformed: true),
        _ => '',
      };
      return text.split('\x00').where((s) => s.isNotEmpty).toList();
    }
    return [];
  } finally {
    file.closeSync();
  }
}

// Read tags off the UI isolate. Missing or unsupported tags must not prevent import.
Future<(Song, Service?)> _indexSong(
  Song song,
  File path, {
  Map<String, dynamic>? previous,
  bool catalogMetadata = false,
}) async {
  final meta = File('${path.parent.path}/${song.id}.json');
  final record = <String, dynamic>{
    ...?previous,
    ...song.toJson(includeAttachments: false),
    'Cover': false,
    'Size': await path.length(),
  };
  final (tags, source) = await Isolate.run(() {
    Service? source;
    try {
      final data = readMetadata(path, getImage: true);
      final pic = data.pictures.firstOrNull?.bytes;
      if (pic != null &&
          pic.isNotEmpty &&
          pic.length <= Attachment.cover.limit) {
        File('${path.path}.cover').writeAsBytesSync(pic);
        record['Cover'] = true;
        record.addAll(
          AttachmentInfo(
            sha256.convert(pic).toString(),
            pic.length,
          ).fields(Attachment.cover),
        );
      }
      for (final entry in {'Title': data.title, 'Album': data.album}.entries) {
        if (entry.key == 'Title' && catalogMetadata) continue;
        if (entry.value?.trim().isNotEmpty == true) {
          record[entry.key] = entry.value!.trim();
        }
      }
      final raw = readAllMetadata(path, getImage: false);
      if (!song.tagsEdited) {
        final frames = raw is Mp3Metadata
            ? _id3Values(path, 'TCON')
            : <String>[];
        final genres = frames.length > 1 ? frames : data.genres;
        final names = tagNames(
          genres.expand((s) => s.split(RegExp(r'[;\x00]'))),
        );
        if (names.length > song.tags.length) {
          record['Tags'] = names;
        }
        source = Service.fromMetadata(raw);
      }
      if (!song.edited) {
        final frames = raw is Mp3Metadata
            ? _id3Values(path, 'TPE1')
            : <String>[];
        final values = switch (raw) {
          VorbisMetadata v => v.artist,
          Mp3Metadata m => [
            if (frames.isNotEmpty)
              ...frames
            else
              m.leadPerformer ?? data.artist ?? '',
            ...data.performers,
          ],
          _ => [data.artist ?? ''],
        };
        final names = artistNames(values, split: true);
        if (names.isNotEmpty && names.length >= song.artists.length) {
          record['Artists'] = names;
          record['Artist'] = names.join('; ');
        }
      }
    } catch (_) {
      /* Keep the catalog or filename fallback. */
    }
    return (record, source);
  });
  await _writeTags(meta, tags);
  return (Song.parse(tags, path), source);
}

bool _validLabels(List<String> names) =>
    names.length <= 100 && utf8.encode(jsonEncode(names)).length <= 16384;

class Archive {
  Directory _dir;
  Directory get dir => _dir;
  final local = <String, Song>{}, remote = <String, Song>{};
  final _pending = <(String, LabelKind)>{};
  final _sourceAdds = <String, List<String>>{};
  static const sourceMarker = '.source-tags-v1';
  final http = HttpClient()..connectionTimeout = const Duration(seconds: 10);
  Uri? server;
  String token = '';
  Archive(this._dir);

  // Keep the active network connection and the device hub on the same archive.
  void useVerifiedCopy(Archive copy) {
    _dir = copy.dir;
    local
      ..clear()
      ..addAll(copy.local);
  }

  static const favorites = 'Избранное';
  final playlists = <String, Set<String>>{};
  Map<String, Set<String>> _baseline = {};
  String? _origin;
  bool isFavorite(Song song) =>
      playlists[favorites]?.contains(song.id) ?? false;
  File get listsFile => File('${dir.path}/playlists.json');
  Future<void> toggle(String name, Song song) async {
    final ids = playlists.putIfAbsent(name, () => <String>{});
    if (!ids.add(song.id)) {
      ids.remove(song.id);
    }
    if (ids.isEmpty) {
      playlists.remove(name);
    }
    await _savePlaylists();
  }

  Future<void> addToPlaylist(String name, List<Song> songs) async {
    playlists
        .putIfAbsent(name, () => <String>{})
        .addAll(songs.map((s) => s.id));
    await _savePlaylists();
  }

  /// Merge in source order, preserving local membership and unrelated lists.
  Future<void> mergePlaylists(Map<String, Set<String>> incoming) async {
    final next = {...playlists};
    var changed = false;
    for (final entry in incoming.entries) {
      final before = playlists[entry.key] ?? const <String>{};
      final merged = {...before, ...entry.value.where(local.containsKey)};
      if (merged.length > before.length) {
        next[entry.key] = merged;
        changed = true;
      }
    }
    if (!changed) return;
    await _savePlaylists(next);
    playlists.addAll(next);
  }

  Map<String, List<String>> _serialize(Map<String, Set<String>> lists) =>
      lists.map((name, ids) => MapEntry(name, ids.toList()));
  Map<String, Set<String>> _parseLists(Map lists) =>
      lists.map((name, ids) => MapEntry(name as String, Set<String>.from(ids)));
  Future<void> _savePlaylists([
    Map<String, Set<String>>? next,
    Map<String, Set<String>>? baseline,
  ]) => _writeTags(listsFile, {
    'version': 2,
    'lists': _serialize(next ?? playlists),
    'base': _serialize(baseline ?? _baseline),
    'origin': _origin,
  });

  /// Delete only MusicBox-managed files in this library, never an import
  /// source or a path supplied by another device.
  Future<void> deleteLocal(Song song) async {
    final id = song.id;
    final current = local[id];
    if (current == null ||
        current.id != id ||
        current.file == null ||
        current.file!.path != song.file?.path) {
      throw const FormatException('Трека больше нет на устройстве.');
    }
    // Reuse the catalog's validation of the content ID and audio extension.
    final path = audio(Song.parse(current.toJson()));
    if (path.path != current.file!.path) {
      throw const FormatException('Файл находится вне библиотеки MusicBox.');
    }
    final audioName = p.basename(path.path);
    final names = {
      audioName,
      '$audioName.part',
      '$audioName.cover',
      '$audioName.cover.part',
      '$audioName.cover.bak',
      '$id.video.mkv',
      '$id.video.mkv.part',
      '$id.json',
      '$id.json.part',
      '$id.lrc',
    };
    final lyricTemp = RegExp(
      '^$id'
      r'\.lrc\.\d+\.part$',
    );
    final files = <File>[];
    await for (final entry in dir.list(followLinks: false)) {
      final name = p.basename(entry.path);
      if (!names.contains(name) && !lyricTemp.hasMatch(name)) continue;
      if (entry is! File) {
        throw FormatException('Ожидался обычный файл: $name');
      }
      files.add(entry);
    }

    Map<String, Set<String>> withoutTrack(Map<String, Set<String>> lists) => {
      for (final entry in lists.entries)
        if (entry.value.any((value) => value != id))
          entry.key: entry.value.difference({id}),
    };
    // Remove the ID from both snapshots. Otherwise syncPlaylists would
    // interpret a local file deletion as an edit to shared playlists.
    final next = withoutTrack(playlists);
    final base = withoutTrack(_baseline);
    final staging = await dir.createTemp('.remove-');
    final moved = <File, File>{};
    try {
      for (final original in files) {
        moved[original] = await original.rename(
          p.join(staging.path, p.basename(original.path)),
        );
      }
      if (!mapEqualsSets(next, playlists) || !mapEqualsSets(base, _baseline)) {
        await _savePlaylists(next, base);
      }
    } on FileSystemException {
      // A locked file or a failed playlist write must leave the song usable.
      for (final entry in moved.entries.toList().reversed) {
        await entry.value.rename(entry.key.path);
      }
      await staging.delete();
      rethrow;
    }
    playlists
      ..clear()
      ..addAll(next);
    _baseline = base;
    _pending.removeWhere((key) => key.$1 == id);
    _sourceAdds.remove(id);
    local.remove(id);
    for (final file in moved.values) {
      await file.delete();
    }
    await staging.delete();
  }

  Future<void> syncPlaylists() async {
    if (server == null) {
      return;
    }
    final origin = server!.origin;
    final base = _origin == origin ? _baseline : <String, Set<String>>{};
    Map<String, List<String>> difference(
      Map<String, Set<String>> left,
      Map<String, Set<String>> right,
    ) {
      final result = <String, List<String>>{};
      for (final entry in left.entries) {
        final ids = entry.value.difference(
          right[entry.key] ?? const <String>{},
        );
        if (ids.isNotEmpty) {
          result[entry.key] = ids.toList();
        }
      }
      return result;
    }

    final response = await request(
      '/playlists',
      body: {
        'add': difference(playlists, base),
        'remove': difference(base, playlists),
      },
    );
    final merged = _parseLists(
      jsonDecode(await utf8.decoder.bind(response).join()),
    );
    if (_origin == origin &&
        mapEqualsSets(merged, playlists) &&
        mapEqualsSets(merged, base)) {
      return;
    }
    _origin = origin;
    _baseline = merged;
    playlists
      ..clear()
      ..addAll(merged.map((name, ids) => MapEntry(name, ids.toSet())));
    await _savePlaylists();
  }

  bool mapEqualsSets(Map<String, Set<String>> a, Map<String, Set<String>> b) =>
      a.length == b.length &&
      a.entries.every((e) => setEquals(e.value, b[e.key]));

  File audio(Song s) => File('${dir.path}/${s.id}.${s.name.split('.').last}');

  // v1.0.0 recorded presence only. Cache checksums on first open, preserving
  // pending offline edits. Background uploads must never rewrite this JSON.
  Future<void> _checkAttachments(
    Map<String, dynamic> data,
    Song song,
    File audio, {
    File? metadata,
  }) async {
    var changed = false;
    for (final kind in Attachment.values) {
      if (data[kind.field] != true) continue;
      final file = kind.path(audio, song.id);
      final stat = await file.stat();
      if (stat.type != FileSystemEntityType.file ||
          stat.size <= 0 ||
          stat.size > kind.limit ||
          await FileSystemEntity.isLink(file.path)) {
        data[kind.field] = false;
        data.remove('${kind.field}Hash');
        data.remove('${kind.field}Size');
      } else if (song.attachments[kind]?.size != stat.size) {
        try {
          final hash = await Isolate.run(() => digest(file));
          data.addAll(AttachmentInfo(hash, stat.size).fields(kind));
          changed = true;
        } on FileSystemException {
          data[kind.field] = false;
        }
      }
    }
    if (changed && metadata != null) {
      try {
        await _writeTags(metadata, data);
      } on FileSystemException {
        // Read-only libraries can still be shared.
      }
    }
  }

  // Files can disappear while the app is open, e.g. on removable storage.
  // Recheck the advertised files before deciding that a sync has no work.
  Future<void> checkLocalFiles(Iterable<Song> offered) async {
    for (final source in offered) {
      final song = local[source.id];
      if (song == null || song.file == null || source.attachments.isEmpty) {
        continue;
      }
      final data = song.toJson();
      await _checkAttachments(data, song, song.file!);
      if (local[source.id] == song &&
          Attachment.values.any(
            (kind) =>
                (kind.file(song) != null) != (data[kind.field] == true) ||
                song.attachments[kind]?.hash != data['${kind.field}Hash'],
          )) {
        local[source.id] = Song.parse(data, song.file);
      }
    }
  }

  Future<void> load() async {
    if (await listsFile.exists()) {
      final Map lists = jsonDecode(await listsFile.readAsString());
      if (lists['version'] == 2) {
        _baseline = _parseLists(lists['base']);
        _origin = lists['origin'];
        playlists.addAll(_parseLists(lists['lists']));
      } else {
        playlists.addAll(_parseLists(lists));
      }
    }
    await for (final f in dir.list()) {
      if (f is File &&
          !f.path.endsWith('playlists.json') &&
          f.path.endsWith('.json')) {
        final m = jsonDecode(await f.readAsString());
        final song = Song.parse(m);
        final path = audio(song);
        final stat = await path.stat();
        if (stat.type == FileSystemEntityType.file) {
          m['Size'] = stat.size;
          await _checkAttachments(m, song, path, metadata: f);
          for (final kind in LabelKind.values) {
            if (m[kind.pending] == true) {
              _pending.add((song.id, kind));
            }
          }
          if (m['SourceTagsPending'] is List && m['TagsPending'] == true) {
            _sourceAdds[song.id] = List<String>.from(m['SourceTagsPending']);
          }
          if (m.containsKey('Cover') &&
              m.containsKey('Artists') &&
              m.containsKey('Tags')) {
            local[song.id] = Song.parse(m, path);
          } else {
            await _index(song, path, previous: m);
          }
        }
      }
    }
    final marker = File('${dir.path}/$sourceMarker');
    if (!await marker.exists()) {
      final paths = {
        for (final s in local.values)
          if (!s.tagsEdited &&
              RegExp(
                r'\.(opus|ogg|flac|mp3)$',
                caseSensitive: false,
              ).hasMatch(s.name))
            s.id: s.file!.path,
      };
      try {
        if (paths.isNotEmpty) {
          final found = await Isolate.run(() => legacySources(paths));
          for (final entry in found.entries) {
            await addSourceTag(local[entry.key]!, entry.value);
          }
        }
        await marker.create();
      } on FileSystemException {
        // A read-only library can still be played. Retry on its next open.
      }
    }
  }

  Future<void> _index(
    Song song,
    File path, {
    Map<String, dynamic>? previous,
    bool catalogMetadata = false,
  }) async {
    final (indexed, source) = await _indexSong(
      song,
      path,
      previous: previous,
      catalogMetadata: catalogMetadata,
    );
    local[song.id] = indexed;
    if (source != null) await addSourceTag(indexed, source);
  }

  Future<void> store(
    Song s,
    Stream<List<int>> bytes, {
    void Function()? onVerify,
    bool catalogMetadata = false,
  }) async {
    final path = audio(s);
    final tmp = File('${path.path}.part');
    try {
      final sink = tmp.openWrite();
      try {
        await sink.addStream(bytes);
      } finally {
        await sink.close();
      }
      onVerify?.call();
      if (await digest(tmp) != s.id) {
        throw const FormatException('Ошибка проверки SHA-256');
      }
      await tmp.rename(path.path);
      await _index(s, path, catalogMetadata: catalogMetadata);
    } finally {
      if (await tmp.exists()) {
        await tmp.delete();
      }
    }
  }

  Future<Song> import(
    File file,
    String name, {
    String? title,
    List<String>? artists,
    Service? source,
    bool catalogMetadata = false,
  }) async {
    final id = await digest(file);
    if (!local.containsKey(id)) {
      await store(
        Song.parse({
          'ID': id,
          'Name': name,
          'Title': title,
          'Artists': artists,
          'Edited': catalogMetadata && artists != null && artists.isNotEmpty,
        }),
        file.openRead(),
        catalogMetadata: catalogMetadata,
      );
    }
    final song = local[id]!;
    return source == null ? song : await addSourceTag(song, source);
  }

  Future<Song> addSourceTag(Song song, Service source) async {
    final id = song.id;
    final current = local[id] ?? remote[id] ?? song;
    final tags = tagNames([...current.tags, source.tag]);
    if (tags.length == current.tags.length || !_validLabels(tags)) {
      return current;
    }
    if (local.containsKey(id)) {
      // Keep an offline addition distinct from a user's replacement of all tags.
      final manual =
          _pending.contains((id, LabelKind.tag)) &&
          !_sourceAdds.containsKey(id);
      await _saveLocalLabels(
        id,
        LabelKind.tag,
        tags,
        true,
        pending: true,
        additions: manual ? null : [...?_sourceAdds[id], source.tag],
      );
    } else if (server != null && remote.containsKey(id)) {
      await editTags(current, tags);
    }
    return local[id] ?? remote[id] ?? current;
  }

  Future<Song> saveCover(Song song, List<int> bytes) => _saveAttachment(
    song,
    Attachment.cover,
    (temp) => temp.writeAsBytes(bytes, flush: true),
  );

  Future<Song> saveVideo(Song song, Future<void> Function(File) write) =>
      _saveAttachment(song, Attachment.video, write);

  Future<Song> _saveAttachment(
    Song song,
    Attachment kind,
    Future<void> Function(File) write, {
    AttachmentInfo? expected,
  }) async {
    final target = kind.path(song.file!, song.id);
    final replace =
        expected != null && kind == Attachment.cover && song.cover != null;
    final temp = File('${target.path}.part');
    try {
      await write(temp);
      final length = await temp.length();
      if (length == 0 ||
          length > kind.limit ||
          expected != null && length != expected.size) {
        throw FormatException('${kind.label}: неверный размер файла');
      }
      final info = AttachmentInfo(
        await Isolate.run(() => digest(temp)),
        length,
      );
      if (expected != null && expected.hash != info.hash) {
        throw FormatException('${kind.label}: ошибка проверки SHA-256');
      }
      final current = local[song.id];
      if (current == null ||
          current.file?.path != song.file?.path ||
          !replace && (kind.file(current) != null || target.existsSync())) {
        return current ?? song;
      }
      // Only a verified cover from an explicitly selected source can replace
      // a local file. Keep a rollback copy until the catalog is committed.
      final backup = File('${target.path}.bak');
      if (replace) await target.copy(backup.path);
      final updated = Song.parse({
        ...current.toJson(),
        kind.field: true,
        ...info.fields(kind),
      }, current.file);
      try {
        await temp.rename(target.path);
        await _writeLocalSong(updated);
      } on FileSystemException {
        if (replace) {
          await backup.rename(target.path);
        } else if (await target.exists()) {
          await target.delete();
        }
        rethrow;
      }
      local[song.id] = updated;
      if (replace) await backup.delete();
      return updated;
    } finally {
      if (await temp.exists()) await temp.delete();
    }
  }

  Future<void> storeAttachment(
    Song source,
    Attachment kind,
    Stream<List<int>> bytes, {
    void Function()? onVerify,
  }) async {
    final expected = source.attachments[kind]!;
    final saved = await _saveAttachment(local[source.id]!, kind, (temp) async {
      var received = 0;
      final sink = temp.openWrite();
      try {
        await sink.addStream(
          bytes.map((chunk) {
            received += chunk.length;
            if (received > expected.size) {
              throw FormatException('${kind.label}: превышен размер файла');
            }
            return chunk;
          }),
        );
      } finally {
        await sink.close();
      }
      onVerify?.call();
    }, expected: expected);
    if (kind.file(saved) == null) {
      throw FormatException('${kind.label}: не удалось сохранить файл');
    }
  }

  Future<HttpClientResponse> request(
    String route, {
    Song? upload,
    Attachment? attachment,
    Object? body,
    HttpClient? client,
  }) async {
    final base = server!;
    if (base.scheme != 'https' &&
        !(base.scheme == 'http' && ['127.0.0.1', '::1'].contains(base.host))) {
      throw const FormatException('Укажите HTTPS-адрес сервера');
    }
    final url = base.replace(
      path: route,
      queryParameters: upload == null
          ? {}
          : attachment == null
          ? {'name': upload.name}
          : {'sha256': upload.attachments[attachment]!.hash},
    );
    final req = await (client ?? http).openUrl(
      upload == null && body == null ? 'GET' : 'PUT',
      url,
    );
    req.followRedirects = false;
    req.headers.set('Authorization', 'Bearer $token');
    if (body != null) {
      req.headers.contentType = ContentType.json;
      req.add(utf8.encode(jsonEncode(body)));
    }
    if (upload != null) {
      final file = attachment == null ? upload.file! : attachment.file(upload)!;
      req.contentLength = await file.length();
      await req.addStream(file.openRead());
    }
    final res = await req.close();
    if (res.statusCode < 200 || res.statusCode >= 300) {
      await res.drain();
      throw HttpException('Сервер: ${res.statusCode}');
    }
    return res;
  }

  Future<void> _writeLocalSong(
    Song song, {
    LabelKind? changed,
    bool pending = false,
    List<String>? additions,
  }) => _writeTags(File('${dir.path}/${song.id}.json'), {
    ...song.toJson(),
    'SourceTagsPending': ?(changed == LabelKind.tag
        ? additions
        : _sourceAdds[song.id]),
    for (final k in LabelKind.values)
      k.pending: k == changed ? pending : _pending.contains((song.id, k)),
  });

  Future<void> _saveLocalLabels(
    String id,
    LabelKind kind,
    List<String> names,
    bool edited, {
    bool pending = false,
    List<String>? additions,
  }) async {
    final updated = local[id]!.withLabels(kind, names, edited);
    await _writeLocalSong(
      updated,
      changed: kind,
      pending: pending,
      additions: additions,
    );
    if (kind == LabelKind.tag) {
      if (additions == null) {
        _sourceAdds.remove(id);
      } else {
        _sourceAdds[id] = additions;
      }
    }
    if (pending) {
      _pending.add((id, kind));
    } else {
      _pending.remove((id, kind));
    }
    local[id] = updated;
  }

  Future<void> editArtists(Song song, List<String> input) =>
      editLabels(song.id, LabelKind.artist, input);
  Future<void> editTags(Song song, List<String> input) =>
      editLabels(song.id, LabelKind.tag, input);
  Future<void> editLabels(String id, LabelKind kind, List<String> input) async {
    final names = kind == LabelKind.tag ? tagNames(input) : artistNames(input);
    if (!_validLabels(names)) {
      throw const FormatException(
        'Слишком много значений: максимум 100 и 16 КиБ на список',
      );
    }
    if (local.containsKey(id)) {
      await _saveLocalLabels(id, kind, names, true, pending: true);
    }
    if (server != null && remote.containsKey(id)) {
      await _publishLabels(id, kind, names);
    }
  }

  Future<void> _publishLabels(
    String id,
    LabelKind kind,
    List<String> names,
  ) async {
    await (await request('/tracks/$id/${kind.route}', body: names)).drain();
    remote[id] = remote[id]!.withLabels(kind, names, true);
    if (local.containsKey(id) && _pending.contains((id, kind))) {
      await _saveLocalLabels(id, kind, names, true);
    }
  }

  Future<bool> refreshRemote() async {
    final response = await request('/tracks');
    final data = await utf8.decoder.bind(response).join();
    final songs = (jsonDecode(data) as List).map((m) => Song.parse(m)).toList();
    remote
      ..clear()
      ..addEntries(songs.map((s) => MapEntry(s.id, s)));
    return response.headers.value('x-musicbox-attachments') == '1';
  }

  Future<bool> _pushFiles(
    Song song,
    bool supportsAttachments, {
    Future<bool> Function()? stillEnabled,
  }) async {
    final route = '/tracks/${song.id}';
    if (!remote.containsKey(song.id)) {
      if (stillEnabled != null && !await stillEnabled()) return false;
      await (await request(route, upload: song)).drain();
      remote[song.id] = Song.parse(song.toJson(includeAttachments: false));
    }
    if (supportsAttachments) {
      for (final entry in song.attachments.entries) {
        final kind = entry.key;
        final other = remote[song.id]!;
        if (other.attachments.containsKey(kind)) continue;
        final file = kind.file(song);
        if (file == null || !await file.exists()) continue;
        if (stillEnabled != null && !await stillEnabled()) return false;
        await (await request(
          '$route/${kind.name}',
          upload: song,
          attachment: kind,
        )).drain();
        remote[song.id] = Song.parse({
          ...other.toJson(),
          ...entry.value.fields(kind),
        });
      }
    }
    return true;
  }

  Future<void> uploadInBackground({
    Future<bool> Function()? stillEnabled,
  }) async {
    final supported = await refreshRemote();
    await for (final file in dir.list(followLinks: false)) {
      if (file is! File ||
          !RegExp(
            r'^[a-f0-9]{64}\.json$',
          ).hasMatch(file.uri.pathSegments.last)) {
        continue;
      }
      final data = jsonDecode(await file.readAsString());
      final song = Song.parse(data);
      final path = audio(song);
      if (!await path.exists()) continue;
      if (supported) await _checkAttachments(data, song, path);
      if (!await _pushFiles(
        Song.parse(data, path),
        supported,
        stillEnabled: stillEnabled,
      )) {
        return;
      }
    }
  }

  Future<void> sync() async {
    if (server == null) return;
    final supported = await refreshRemote();
    for (final s in local.values.toList()) {
      final other = remote[s.id];
      await _pushFiles(s, supported);
      for (final kind in LabelKind.values) {
        final edited = kind.isEdited(s);
        final additions = _sourceAdds[s.id];
        if (kind == LabelKind.tag &&
            additions != null &&
            other?.tagsEdited == true) {
          final merged = tagNames([...other!.tags, ...additions]);
          if (!_validLabels(merged) || listEquals(merged, other.tags)) {
            await _saveLocalLabels(s.id, kind, other.tags, true);
          } else {
            await _publishLabels(s.id, kind, merged);
          }
        } else if (_pending.contains((s.id, kind)) ||
            edited && (other == null || !kind.isEdited(other))) {
          await _publishLabels(s.id, kind, kind.names(s));
        } else if (other != null) {
          final names = kind.names(other);
          if (kind.isEdited(other) &&
              (!edited || !listEquals(kind.names(s), names))) {
            await _saveLocalLabels(s.id, kind, names, true);
          } else if (!edited && names.length > kind.names(s).length) {
            await _saveLocalLabels(s.id, kind, names, false);
          }
        }
      }
    }
    await syncPlaylists();
  }

  Future<Stream<List<int>>> openDownload(
    Song s,
    HttpClient client,
    void Function(int) onLength,
  ) async {
    final response = await request(
      '/tracks/${s.id}',
      client: client,
    ).timeout(const Duration(seconds: 30));
    if (response.contentLength >= 0) onLength(response.contentLength);
    return response.timeout(const Duration(seconds: 30));
  }

  Future<Stream<List<int>>> openAttachment(
    Song song,
    Attachment kind,
    HttpClient client,
  ) async {
    final response = await request(
      '/tracks/${song.id}/${kind.name}',
      client: client,
    ).timeout(const Duration(seconds: 30));
    return response.timeout(const Duration(seconds: 30));
  }

  // Re-evaluate after every transfer: the audio may contain its own artwork,
  // or an earlier attempt may have committed only part of the selection.
  Future<void> receiveSong(
    Song song,
    Future<Stream<List<int>>> Function(Attachment?) open, {
    void Function()? onVerify,
    void Function(Attachment)? onSaved,
  }) async {
    if (!local.containsKey(song.id)) {
      await store(song, await open(null), onVerify: onVerify);
    }
    Exception? failure;
    for (final kind in song.missing(local[song.id])) {
      try {
        await storeAttachment(song, kind, await open(kind), onVerify: onVerify);
        onSaved?.call(kind);
      } on Exception catch (error) {
        // A broken thumbnail must not prevent the video from arriving.
        failure ??= error;
      }
    }
    if (failure != null) throw failure;
  }

  Future<void> download(Song s) => receiveSong(
    s,
    (kind) => kind == null
        ? openDownload(s, http, (_) {})
        : openAttachment(s, kind, http),
  );
}
