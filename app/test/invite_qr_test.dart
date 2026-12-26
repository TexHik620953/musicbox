import 'dart:io';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:musicbox/peer.dart';
import 'package:musicbox/sharing.dart';

void main() {
  testWidgets(
    'rendered invitation QR preserves scheme, fingerprint and token',
    (tester) async {
      for (final pairing in [false, true]) {
        final schema = pairing ? 'musicbox-pair' : 'musicbox';
        final code = '$schema://192.168.0.15:32123/${'a' * 64}#G_-${'t' * 40}=';
        final key = GlobalKey();
        await tester.pumpWidget(
          MaterialApp(
            home: Center(
              child: RepaintBoundary(
                key: key,
                child: SizedBox.square(dimension: 238, child: InviteCode(code)),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final decoded = await tester.runAsync(() async {
          final boundary =
              key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
          final image = await boundary.toImage(pixelRatio: 2);
          final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
          image.dispose();
          final dir = await Directory.systemTemp.createTemp('mb-qr-');
          try {
            final png = await File(
              '${dir.path}/qr.png',
            ).writeAsBytes(bytes!.buffer.asUint8List());
            final result = await Process.run('zbarimg', [
              '--quiet',
              '--nodisplay',
              '--nodbus',
              '--raw',
              png.path,
            ]);
            expect(result.exitCode, 0);
            return (result.stdout as String).trim();
          } finally {
            await dir.delete(recursive: true);
          }
        });
        expect(decoded, code);
        expect(peerInvitation(decoded!, pairing: pairing).scheme, schema);
      }
    },
    skip: Platform.environment['MUSICBOX_QR_TEST'] != '1',
  );
}
