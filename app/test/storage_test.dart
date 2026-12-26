import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:musicbox/archive.dart';
import 'package:musicbox/storage.dart';
import 'package:path/path.dart' as p;

void main() {
  late Directory root, source, target;
  late LibraryStorage storage;
  late Archive archive;
  late File audio;
  late String id;
  void progress(int done, int count) {}
  setUp(() async {
    root = await Directory.systemTemp.createTemp('musicbox-storage-');
    storage = LibraryStorage(root);
    source = await storage.open();
    target = await Directory(p.join(root.path, 'Новая папка')).create();
    archive = Archive(source);
    final track = await File(
      p.join(root.path, 'demo.mp3'),
    ).writeAsString('demo');
    id = await digest(track);
    audio = await track.copy(p.join(source.path, '$id.mp3'));
    await File('${audio.path}.cover').writeAsString('abc');
    await File(p.join(source.path, '$id.json')).writeAsString(
      jsonEncode({
        'ID': id,
        'Name': 'demo.mp3',
        'Title': 'A',
        'Artists': ['Ночь'],
        'Tags': ['Live'],
        'Cover': true,
      }),
    );
    await File(p.join(source.path, '$id.lrc')).writeAsString('[00:01]A');
    await File(p.join(source.path, 'auto-lyrics.enabled')).create();
    await archive.load();
    await archive.addToPlaylist('Дорога', archive.local.values.toList());
  });
  tearDown(() async {
    archive.http.close();
    await root.delete(recursive: true);
  });

  test(
    'verified move switches all paths, survives restart, keeps originals until confirmed',
    () async {
      final other = await File(
        p.join(source.path, 'memo.txt'),
      ).writeAsString('keep');
      final original = await archive.saveVideo(archive.local[id]!, (tmp) async {
        await tmp.writeAsString('video');
      });
      final usage = await storage.usage(source);
      expect(usage.audio, 4);
      expect(usage.video, 5);
      expect(usage.artwork, 3);
      expect(usage.other, greaterThan(8));
      final previous = await storage.move(archive, target, progress: progress);
      final saved = await storage.open();
      expect(await FileSystemEntity.identical(saved.path, target.path), isTrue);
      final song = archive.local[id]!;
      expect(song.file!.parent.path, saved.path);
      expect(await song.cover!.readAsString(), 'abc');
      expect(await song.video!.readAsString(), 'video');
      expect(
        await File(p.join(saved.path, '$id.lrc')).readAsString(),
        '[00:01]A',
      );
      expect(
        await File(p.join(saved.path, 'auto-lyrics.enabled')).exists(),
        isTrue,
      );
      final reopened = Archive(saved);
      addTearDown(reopened.http.close);
      await reopened.load();
      expect(reopened.playlists['Дорога'], {id});
      expect(reopened.local[id]!.tags, ['Live']);
      expect(await audio.exists(), isTrue);
      await previous.removeVerifiedFiles();
      expect(await audio.exists(), isFalse);
      expect(await original.video!.exists(), isFalse);
      expect(await other.readAsString(), 'keep');
      expect(await song.file!.readAsString(), 'demo');
      await archive.toggle('Дорога', song);
      expect(await archive.listsFile.exists(), isTrue);
      expect(
        await File(p.join(source.path, 'playlists.json')).exists(),
        isFalse,
      );
    },
  );

  test(
    'failed conversion and missing clip leave the original song playable',
    () async {
      final song = archive.local[id]!;
      await expectLater(
        archive.saveVideo(song, (temp) async {
          await temp.writeAsString('partial');
          throw const FormatException('broken clip');
        }),
        throwsFormatException,
      );
      expect(
        source.listSync().where((file) => file.path.endsWith('.part')),
        isEmpty,
      );
      expect(archive.local[id]!.video, isNull);
      final saved = await archive.saveVideo(song, (temp) async {
        await temp.writeAsString('clip');
      });
      await saved.video!.delete();
      final reopened = Archive(source);
      addTearDown(reopened.http.close);
      await reopened.load();
      expect(reopened.local[id]!.video, isNull);
      expect(await digest(reopened.local[id]!.file!), id);
    },
  );

  test('v1.0.0 clips and covers acquire hashes without losing edits', () async {
    final metadata = File(p.join(source.path, '$id.json'));
    final legacy = jsonDecode(await metadata.readAsString()) as Map;
    legacy.remove('CoverHash');
    legacy.remove('CoverSize');
    legacy['Video'] = true;
    legacy['TagsPending'] = true;
    await metadata.writeAsString(jsonEncode(legacy));
    final clip = await File(
      p.join(source.path, '$id.video.mkv'),
    ).writeAsString('video');
    final reopened = Archive(source);
    addTearDown(reopened.http.close);
    await reopened.load();
    final song = reopened.local[id]!;
    expect(song.attachments[Attachment.video]!.hash, await digest(clip));
    expect(song.attachments[Attachment.cover]!.hash, await digest(song.cover!));
    final record = jsonDecode(await metadata.readAsString());
    expect(record['TagsPending'], true);
    expect(record['VideoSize'], 5);
    expect(record['CoverSize'], 3);
  });

  test(
    'delete one local track with all companions, no unrelated files',
    () async {
      final song = archive.local[id]!;
      await archive.saveVideo(song, (file) => file.writeAsString('video'));
      await archive.editTags(song, ['edited']);
      await archive.toggle(Archive.favorites, song);
      final other = await archive.import(
        await File(p.join(root.path, 'other.mp3')).writeAsString('other'),
        'other.mp3',
      );
      await archive.addToPlaylist('Дорога', [other]);
      for (final suffix in [
        'mp3.part',
        'mp3.cover.bak',
        'mp3.cover.part',
        'video.mkv.part',
        'json.part',
        'lrc.10.part',
      ]) {
        await File(p.join(source.path, '$id.$suffix')).writeAsString('partial');
      }
      final unrelated = await File(
        p.join(source.path, '$id.notes'),
      ).writeAsString('keep');
      await archive.deleteLocal(song);
      expect(archive.local.keys, [other.id]);
      expect(archive.playlists, {
        'Дорога': {other.id},
      });
      expect(await File(p.join(root.path, 'demo.mp3')).readAsString(), 'demo');
      expect(await unrelated.readAsString(), 'keep');
      expect(
        source.listSync().where(
          (f) =>
              f.path != unrelated.path &&
              (f.path.contains(id) || f is Directory),
        ),
        isEmpty,
      );
      final reopened = Archive(source);
      addTearDown(reopened.http.close);
      await reopened.load();
      expect(reopened.local.keys, [other.id]);
      expect(reopened.playlists, archive.playlists);
      expect((await storage.usage(source)).video, 0);
      expect((await storage.usage(source)).artwork, 0);
      await expectLater(reopened.deleteLocal(song), throwsFormatException);
    },
  );

  test('delete rolls back files when playlist commit fails', () async {
    final song = await archive.saveVideo(
      archive.local[id]!,
      (file) => file.writeAsString('video'),
    );
    await Directory('${archive.listsFile.path}.part').create();
    await expectLater(
      archive.deleteLocal(song),
      throwsA(isA<FileSystemException>()),
    );
    expect(archive.local[id], song);
    expect(archive.playlists['Дорога'], {id});
    expect(await audio.readAsString(), 'demo');
    expect(await song.cover!.readAsString(), 'abc');
    expect(await song.video!.readAsString(), 'video');
    expect(
      await File(p.join(source.path, '$id.lrc')).readAsString(),
      '[00:01]A',
    );
    expect(await File(p.join(source.path, '$id.json')).exists(), isTrue);
  });

  test(
    'delete refuses a linked companion and leaves its target untouched',
    () async {
      final outside = await File(
        p.join(root.path, 'elsewhere'),
      ).writeAsString('private');
      await Link(p.join(source.path, '$id.video.mkv')).create(outside.path);
      await expectLater(
        archive.deleteLocal(archive.local[id]!),
        throwsFormatException,
      );
      expect(await outside.readAsString(), 'private');
      expect(await audio.exists(), isTrue);
    },
    skip: Platform.isWindows,
  );

  test('missing drive does not silently create a new library', () async {
    await storage.move(archive, target, progress: progress);
    final renamed = await target.rename(p.join(root.path, 'moved'));
    await expectLater(storage.open(), throwsA(isA<FileSystemException>()));
    expect(await target.exists(), isFalse);
    await target.create();
    await expectLater(storage.open(), throwsA(isA<FileSystemException>()));
    await storage.open(relocated: renamed);
    expect((await storage.open()).path, renamed.path);
  });

  test(
    'rejects nonempty or nested folders and preserves existing files',
    () async {
      final other = await File(
        p.join(target.path, 'memo'),
      ).writeAsString('keep');
      final nested = await source.createTemp();
      for (final folder in [source, nested, target]) {
        await expectLater(
          storage.move(archive, folder, progress: progress),
          throwsFormatException,
        );
      }
      expect(await other.readAsString(), 'keep');
      expect((await storage.open()).path, source.path);
    },
  );

  test(
    'cancel and failed verification roll back before changing path',
    () async {
      bool cancel = false;
      await expectLater(
        storage.move(
          archive,
          target,
          progress: (n, _) => cancel = n > 0,
          cancelled: () => cancel,
        ),
        throwsFormatException,
      );
      expect(await target.list().isEmpty, isTrue);
      await audio.writeAsString('damaged');
      await expectLater(
        storage.move(archive, target, progress: progress),
        throwsFormatException,
      );
      expect(await target.list().isEmpty, isTrue);
      expect((await storage.open()).path, source.path);
      expect(archive.dir.path, source.path);
      expect(await audio.readAsString(), 'damaged');
    },
  );

  test('cleanup never removes a changed original', () async {
    final previous = await storage.move(archive, target, progress: progress);
    await audio.writeAsString('changed');
    await expectLater(previous.removeVerifiedFiles(), throwsFormatException);
    expect(await audio.readAsString(), 'changed');
  });

  test(
    'the original location and subsequent destinations can be reused',
    () async {
      final first = await storage.move(archive, target, progress: progress);
      await first.removeVerifiedFiles();
      final second = await storage.move(archive, source, progress: progress);
      await second.removeVerifiedFiles();
      expect(await target.list().isEmpty, isTrue);
      expect(await audio.readAsString(), 'demo');
      expect(
        await FileSystemEntity.identical(
          (await storage.open()).path,
          source.path,
        ),
        isTrue,
      );
    },
  );
}
