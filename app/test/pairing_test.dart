import 'dart:io';
import 'dart:async';
import 'package:flutter_test/flutter_test.dart';
import 'package:musicbox/archive.dart';
import 'package:musicbox/downloads.dart';
import 'package:musicbox/peer.dart';

void main() {
  test('archive QR requires a separate HTTPS address and a device token', () {
    final key = 'a' * 43;
    expect(archiveInvite('musicbox-archive://music.example.org:48200#$key'), (
      origin: 'https://music.example.org:48200',
      key: key,
    ));
    expect(
      () => archiveInvite('musicbox-archive://user@music.example.org#$key'),
      throwsFormatException,
    );
    expect(
      () => archiveInvite('musicbox-pair://music.example.org#$key'),
      throwsFormatException,
    );
  });
  test(
    'multicast discovers two devices without sharing credentials',
    () async {
      Future<DeviceHub> start() async {
        final hub = DeviceHub(
          Archive(Directory.systemTemp),
          (_) async => false,
          read: () async => null,
          write: (_) async {},
        );
        addTearDown(hub.dispose);
        await hub.start(InternetAddress.loopbackIPv4);
        expect(hub.warning, isNull);
        return hub;
      }

      final a = await start();
      final found = Completer<void>();
      a.addListener(() {
        if (a.nearby.isNotEmpty && !found.isCompleted) {
          found.complete();
        }
      });
      final b = await start();
      await found.future.timeout(const Duration(seconds: 6));
      expect(a.nearby[b.self!.id]?.port, b.self!.port);
      expect(a.trusted, isEmpty);
      expect(() => a.connect(b.self!.id), throwsFormatException);
      await a.stop();
      expect(a.nearby, isEmpty);
    },
    skip: !Platform.isLinux,
  );
  test(
    'pair by QR payload, consent, single use, mutual access, restart and revoke',
    () async {
      final root = await Directory.systemTemp.createTemp('musicbox-pair');
      addTearDown(() => root.delete(recursive: true));
      final a = Archive(await root.createTemp('a')),
          b = Archive(await root.createTemp('b'));
      for (final archive in [a, b]) {
        await archive.import(
          await File('${archive.dir.path}/tone.wav').writeAsString('test'),
          'tone.wav',
        );
        addTearDown(() => archive.http.close(force: true));
      }
      final store = <Archive, String>{};
      var allow = false;
      Future<DeviceHub> start(Archive archive) async {
        final hub = DeviceHub(
          archive,
          (_) async => allow,
          read: () async => store[archive],
          write: (v) async {
            store[archive] = v;
          },
        );
        addTearDown(hub.dispose);
        await hub.start(InternetAddress.loopbackIPv4, advertise: false);
        return hub;
      }

      final first = await start(a), second = await start(b);
      final track = a.local.values.single;
      final png = await File('assets/musicbox.png').readAsBytes();
      await a.saveCover(track, png);
      await a.saveVideo(track, (temp) => temp.writeAsString('clip'));
      await b.editTags(b.local.values.single, ['Мои теги']);
      await a.addToPlaylist('На телефоне', [track]);
      a.playlists['Только на сервере'] = {'e' * 64};
      a.playlists['На телефоне']!.add('e' * 64);
      final code = first.invitation();
      await expectLater(second.pair(code), throwsA(isA<HttpException>()));
      expect(first.trusted, isEmpty);
      allow = true;
      await second.pair(code);
      await expectLater(second.pair(code), throwsA(isA<HttpException>()));
      final client = second.connect(first.self!.id);
      addTearDown(client.close);
      final catalog = await client.preview();
      expect(catalog.songs.single.name, 'tone.wav');
      expect(catalog.songs.single.size, 4);
      final offered = catalog.songs.single;
      expect(offered.video, isNull);
      expect(offered.cover, isNull);
      expect(offered.transferSize(b.local[track.id]), png.length + 4);
      final queue = DownloadQueue(b);
      addTearDown(queue.dispose);
      // No audio endpoint is available. Both devices already had the track.
      await track.file!.delete();
      queue.enqueue(
        'Телефон',
        catalog,
        connect: () => second.connect(first.self!.id),
      );
      await queue.idle;
      expect(queue.batches.single.items.single.error, isNull);
      expect(queue.batches.single.bytes, png.length + 4);
      final saved = b.local[track.id]!;
      expect(await saved.file!.readAsString(), 'test');
      expect(await saved.cover!.readAsBytes(), png);
      expect(await saved.video!.readAsString(), 'clip');
      expect(saved.tags, ['Мои теги']);
      expect(b.playlists['На телефоне'], {track.id});
      queue.enqueue(
        'Повтор',
        catalog,
        connect: () => fail('duplicate transfer'),
      );
      await queue.idle;
      expect(queue.batches.last.items.single.state, DownloadState.local);
      expect(catalog.playlists, {
        'На телефоне': {track.id},
      });
      final id = second.self!.id;
      await second.stop();
      final restarted = await start(b);
      expect(restarted.self!.id, id);
      first.nearby[id] = restarted.self!;
      final reverse = first.connect(id);
      addTearDown(reverse.close);
      expect((await reverse.preview()).songs, isNotEmpty);
      await first.forget(id);
      final revoked = restarted.connect(first.self!.id);
      addTearDown(revoked.close);
      await expectLater(revoked.preview(), throwsA(isA<HttpException>()));
    },
  );
}
