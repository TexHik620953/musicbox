import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:math';
import 'package:ffi/ffi.dart';
import 'package:flutter/foundation.dart' show setEquals;
import 'package:path/path.dart' as p;
import 'archive.dart';

String sizeLabel(int bytes) {
  var value = bytes.toDouble();
  for (final unit in ['Б', 'КиБ', 'МиБ', 'ГиБ', 'ТиБ']) {
    if (value < 1024 || unit == 'ТиБ') {
      return '${value.toStringAsFixed(unit == 'Б' || value >= 100 ? 0 : 1).replaceAll('.', ',')} $unit';
    }
    value /= 1024;
  }
  throw StateError('size');
}

Future<int?> freeBytes(Directory dir) async {
  if (Platform.isWindows) {
    final query = DynamicLibrary.open('kernel32.dll')
        .lookupFunction<
          Int32 Function(
            Pointer<Utf16>,
            Pointer<Uint64>,
            Pointer<Uint64>,
            Pointer<Uint64>,
          ),
          int Function(
            Pointer<Utf16>,
            Pointer<Uint64>,
            Pointer<Uint64>,
            Pointer<Uint64>,
          )
        >('GetDiskFreeSpaceExW');
    return using((arena) {
      final free = arena<Uint64>();
      final path = dir.path.toNativeUtf16(allocator: arena);
      return query(path, free, nullptr, nullptr) == 0 ? null : free.value;
    });
  }
  if (Platform.isLinux) {
    try {
      final result = await Process.run('/usr/bin/df', [
        '-B1',
        '--output=avail',
        '--',
        dir.path,
      ]);
      if (result.exitCode == 0) {
        return int.tryParse(
          (result.stdout as String).trim().split('\n').last.trim(),
        );
      }
    } on ProcessException {
      // Free space is optional on systems without GNU coreutils.
    }
  }
  return null;
}

final _audio = RegExp(
  r'^[0-9a-f]{64}\.(mp3|flac|wav|ogg|opus|m4a|aac|alac|aiff)$',
  caseSensitive: false,
);
final _metadata = RegExp(r'^[0-9a-f]{64}\.(json|lrc)$');
final _video = RegExp(r'^[0-9a-f]{64}\.video\.mkv$');
bool _managed(String name) =>
    name == 'playlists.json' ||
    name == 'auto-lyrics.enabled' ||
    name == Archive.sourceMarker ||
    _audio.hasMatch(name) ||
    _video.hasMatch(name) ||
    _metadata.hasMatch(name) ||
    (name.endsWith('.cover') && _audio.hasMatch(p.withoutExtension(name)));

Future<Map<String, FileStat>> _inventory(Directory dir) async {
  final files = <String, FileStat>{};
  await for (final entry in dir.list(followLinks: false)) {
    final name = p.basename(entry.path);
    if (!_managed(name)) continue;
    if (entry is! File) throw FormatException('Ожидался обычный файл: $name');
    final stat = await entry.stat();
    if (stat.type != FileSystemEntityType.file) {
      throw FileSystemException('Файл недоступен', entry.path);
    }
    files[name] = stat;
  }
  return files;
}

class StorageUsage {
  final int audio, artwork, other, video;
  final int? free;
  int get total => audio + artwork + other + video;
  const StorageUsage(
    this.audio,
    this.artwork,
    this.other,
    this.free, {
    this.video = 0,
  });

  static Future<StorageUsage> read(Directory dir) async {
    int audio = 0, artwork = 0, other = 0, video = 0;
    for (final entry in (await _inventory(dir)).entries) {
      if (_audio.hasMatch(entry.key)) {
        audio += entry.value.size;
      } else if (_video.hasMatch(entry.key)) {
        video += entry.value.size;
      } else if (entry.key.endsWith('.cover')) {
        artwork += entry.value.size;
      } else {
        other += entry.value.size;
      }
    }
    return StorageUsage(
      audio,
      artwork,
      other,
      await freeBytes(dir),
      video: video,
    );
  }
}

class LibraryStorage {
  final Directory support;
  LibraryStorage(this.support);
  File get _hiddenLyrics => File(p.join(support.path, 'lyrics-panel.hidden'));
  bool get lyricsPanelVisible => !_hiddenLyrics.existsSync();
  set lyricsPanelVisible(bool visible) {
    if (visible) {
      if (_hiddenLyrics.existsSync()) _hiddenLyrics.deleteSync();
    } else {
      _hiddenLyrics.createSync();
    }
  }

  File get _config => File(p.join(support.path, 'library-location.json'));
  Directory get original => Directory(p.join(support.path, 'tracks'));
  File _marker(Directory dir) => File(p.join(dir.path, '.musicbox-id'));
  Future<StorageUsage> usage(Directory dir) => StorageUsage.read(dir);

  Future<Directory> open({Directory? relocated}) async {
    if (!await _config.exists()) return original.create(recursive: true);
    final config = jsonDecode(await _config.readAsString()) as Map;
    final dir = relocated ?? Directory(config['path'] as String);
    final id = config['id'] as String;
    if (!p.isAbsolute(dir.path) ||
        !await _marker(dir).exists() ||
        await _marker(dir).readAsString() != id) {
      throw FileSystemException(
        'Библиотека недоступна или выбран другой диск',
        dir.path,
      );
    }
    if (relocated != null) await _save(dir, id);
    return dir;
  }

  Future<void> _save(Directory dir, String id) async {
    final temp = File('${_config.path}.part');
    await temp.writeAsString(
      jsonEncode({'path': dir.path, 'id': id}),
      flush: true,
    );
    await temp.rename(_config.path);
  }

  Future<PreviousLibrary> move(
    Archive archive,
    Directory folder, {
    required void Function(int done, int count) progress,
    bool Function()? cancelled,
  }) async {
    final source = Directory(await archive.dir.resolveSymbolicLinks());
    final target = Directory(await folder.resolveSymbolicLinks());
    if (p.equals(source.path, target.path) ||
        p.isWithin(source.path, target.path) ||
        p.isWithin(target.path, source.path) ||
        !await target.list().isEmpty) {
      throw const FormatException(
        'Выберите отдельную пустую папку вне текущей библиотеки.',
      );
    }
    final files = await _inventory(source);
    final previousId = await _config.exists()
        ? (jsonDecode(await _config.readAsString()) as Map)['id'] as String
        : null;
    if (previousId != null &&
        await _marker(source).readAsString() != previousId) {
      throw const FormatException('Исходная библиотека недоступна.');
    }
    final free = await freeBytes(target);
    if (free != null &&
        free < files.values.fold<int>(0, (n, f) => n + f.size)) {
      throw const FormatException('На выбранном диске недостаточно места.');
    }
    final copy = Archive(target);
    final created = <File>[];
    final hashes = <String, String>{};
    final random = Random.secure();
    final id = base64Url.encode(List.generate(24, (_) => random.nextInt(256)));
    void check() {
      if (cancelled?.call() == true) {
        throw const FormatException('Перенос отменён.');
      }
    }

    try {
      final marker = _marker(target);
      created.add(await marker.create(exclusive: true));
      await marker.writeAsString(id, flush: true);
      progress(0, files.length);
      for (final name in files.keys) {
        check();
        final from = File(p.join(source.path, name));
        final to = File(p.join(target.path, name));
        created.add(await to.create(exclusive: true));
        await from.copy(to.path);
        final hash = await digest(from);
        if (hash != await digest(to) ||
            (_audio.hasMatch(name) &&
                hash != p.basenameWithoutExtension(name))) {
          throw FormatException('Не удалось проверить файл $name');
        }
        hashes[name] = hash;
        progress(hashes.length, files.length);
      }
      check();
      await copy.load();
      final now = await _inventory(source);
      if (now.length != files.length ||
          files.entries.any(
            (e) =>
                now[e.key]?.modified != e.value.modified ||
                now[e.key]?.size != e.value.size,
          ) ||
          !setEquals(copy.local.keys.toSet(), archive.local.keys.toSet()) ||
          !archive.mapEqualsSets(copy.playlists, archive.playlists)) {
        throw const FormatException(
          'Библиотека изменилась или копия неполна. Повторите перенос.',
        );
      }
      check();
      await _save(target, id);
      archive.useVerifiedCopy(copy);
      return PreviousLibrary._(source, target, hashes, previousId);
    } catch (_) {
      for (final file in created.reversed) {
        try {
          await file.delete();
        } on FileSystemException {
          /* Leave inaccessible files intact. */
        }
      }
      rethrow;
    } finally {
      copy.http.close();
    }
  }
}

class PreviousLibrary {
  final Directory source, target;
  final Map<String, String> _hashes;
  final String? _previousId;
  PreviousLibrary._(this.source, this.target, this._hashes, this._previousId);

  Future<void> removeVerifiedFiles() async {
    if (await FileSystemEntity.identical(source.path, target.path)) {
      throw const FormatException('Папки совпадают.');
    }
    for (final entry in _hashes.entries) {
      final old = File(p.join(source.path, entry.key));
      final current = File(p.join(target.path, entry.key));
      for (final file in [old, current]) {
        if (await FileSystemEntity.type(file.path, followLinks: false) !=
                FileSystemEntityType.file ||
            await digest(file) != entry.value) {
          throw FormatException(
            'Файл изменился. Очистка остановлена: ${file.path}',
          );
        }
      }
      await old.delete();
    }
    final marker = File(p.join(source.path, '.musicbox-id'));
    if (_previousId != null && await marker.readAsString() == _previousId) {
      await marker.delete();
    }
  }
}
