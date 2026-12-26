import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:musicbox/archive.dart';
import 'package:musicbox/peer.dart';

void main() {
  test('invitation types and access data stay separate', () {
    final id = 'a' * 64;
    final key = 'b' * 43;
    final path = '192.168.0.15:32123/$id';
    for (final suffix in ['=', '%3D', '']) {
      final link = peerInvitation('  musicbox://$path#$key$suffix\n');
      expect(link.fragment, '$key=');
      expect(link.port, 32123);
      expect(link.pathSegments.single, id);
    }
    final pair = 'musicbox-pair://$path#$key=';
    expect(peerInvitation(pair, pairing: true).host, '192.168.0.15');
    for (final wrong in [
      pair,
      'musicbox://$path#abc',
      'musicbox://$path?other#$key=',
      'musicbox://192.168.0.15:0/$id#$key=',
      'musicbox://192.168.0.15:65536/$id#$key=',
      'musicbox://example.org:32123/$id#$key=',
      'musicbox://192.168.0.15:32123/invalid#$key=',
    ]) {
      expect(() => peerInvitation(wrong), throwsFormatException);
    }
  });
  test(
    'direct TLS share pins sender and imports only selected files',
    () async {
      final dir = await Directory.systemTemp.createTemp('musicbox-peer');
      addTearDown(() => dir.delete(recursive: true));
      final a = Archive(await dir.createTemp('a')),
          b = Archive(await dir.createTemp('b'));
      for (final name in ['one.mp3', 'two.mp3', 'private.mp3']) {
        await a.import(
          await File('${dir.path}/$name').writeAsString(name),
          name,
        );
      }
      await a.editTags(a.local.values.first, ['Дорога', 'Рок']);
      final png = await File('assets/musicbox.png').readAsBytes();
      for (final song in a.local.values.toList()) {
        await a.saveCover(song, png);
        await a.saveVideo(song, (file) => file.writeAsString('clip'));
      }
      final songs = a.local.values.take(2).toList();
      final share = await Share.start(
        InternetAddress.loopbackIPv4,
        songs,
        playlist: 'Дуэты',
      );
      addTearDown(share.close);
      final bad = Peer(
        share.invitation.replaceFirst(RegExp('[0-9a-f]{64}'), '0' * 64),
      );
      addTearDown(bad.close);
      await expectLater(bad.preview(), throwsA(isA<HandshakeException>()));
      final peer = Peer(share.invitation);
      addTearDown(peer.close);
      final preview = await peer.preview();
      expect(preview.songs.length, 2);
      final unpadded = Peer(
        share.invitation.substring(0, share.invitation.length - 1),
      );
      addTearDown(unpadded.close);
      expect((await unpadded.preview()).playlist, 'Дуэты');
      await peer.receive(b, preview.songs, preview.playlist);
      expect(b.local.length, 2);
      expect(b.local.values.first.tags, ['Дорога', 'Рок']);
      for (final song in b.local.values) {
        expect(await song.cover!.readAsBytes(), png);
        expect(await song.video!.readAsString(), 'clip');
      }
      for (final kind in Attachment.values) {
        await expectLater(
          peer.attachment(a.local.values.last, kind),
          throwsA(isA<HttpException>()),
        );
      }
      expect(b.playlists['Дуэты'], songs.map((s) => s.id).toSet());
      await expectLater(
        peer.receive(b, [a.local.values.last], null),
        throwsA(isA<HttpException>()),
      );
    },
  );
}
