import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'peer.dart';
import 'archive.dart';
import 'downloads.dart';
import 'download_manager.dart';
import 'transfer_picker.dart';

class InviteCode extends StatelessWidget {
  final String value;
  const InviteCode(this.value, {super.key});
  @override
  Widget build(BuildContext context) => Center(
    child: ClipRRect(
      borderRadius: BorderRadius.circular(16),
      child: QrImageView(
        data: value,
        size: 238,
        backgroundColor: Colors.white,
        padding: const EdgeInsets.all(18),
        semanticsLabel: 'QR-код MusicBox',
      ),
    ),
  );
}

Future<String?> scanCode(BuildContext context) async {
  bool done = false;
  return Navigator.push<String>(
    context,
    MaterialPageRoute(
      builder: (ctx) => Scaffold(
        appBar: AppBar(title: const Text('Сканировать QR-код')),
        body: MobileScanner(
          onDetect: (capture) {
            for (final barcode in capture.barcodes) {
              final code = barcode.rawValue?.trim();
              if (!done &&
                  ctx.mounted &&
                  code != null &&
                  code.toLowerCase().startsWith('musicbox')) {
                done = true;
                Navigator.pop(ctx, code);
                break;
              }
            }
          },
          errorBuilder: (_, _) => const Center(
            child: Text(
              'Камера недоступна. Разрешите доступ в настройках Android или вставьте ссылку.',
            ),
          ),
        ),
      ),
    ),
  );
}

Future<String?> readInvite(
  BuildContext context,
  String title,
  String prefix,
) async {
  var text = '';
  final input = await showDialog<String>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text(title),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (Platform.isAndroid) ...[
              FilledButton.icon(
                onPressed: () => Navigator.pop(ctx, 'scan'),
                icon: const Icon(Icons.qr_code_scanner),
                label: const Text('Сканировать QR'),
              ),
              const SizedBox(height: 14),
            ],
            TextField(
              onChanged: (v) => text = v,
              autocorrect: false,
              enableSuggestions: false,
              decoration: InputDecoration(
                labelText: 'Вставить ссылку',
                hintText: '$prefix://…',
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(ctx),
          child: const Text('Отмена'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(ctx, text.trim()),
          child: const Text('Далее'),
        ),
      ],
    ),
  );
  if (input == 'scan' && context.mounted && Platform.isAndroid) {
    return scanCode(context);
  }
  return input;
}

Future<InternetAddress?> chooseAddress(BuildContext context) async {
  final addresses = await lanAddresses();
  if (!context.mounted) {
    return null;
  }
  if (addresses.isEmpty) {
    throw const FormatException('Подключитесь к локальной сети IPv4');
  }
  if (addresses.length == 1) {
    return addresses.first;
  }
  return showDialog<InternetAddress>(
    context: context,
    builder: (ctx) => SimpleDialog(
      title: const Text('Адрес в вашей сети'),
      children: [
        for (final ip in addresses)
          SimpleDialogOption(
            onPressed: () => Navigator.pop(ctx, ip),
            child: Text(ip.address),
          ),
      ],
    ),
  );
}

Future<void> offer(
  BuildContext context,
  List<Song> songs, {
  String? playlist,
  Map<String, Set<String>> playlists = const {},
}) async {
  if (songs.isEmpty || songs.any((s) => s.file == null)) {
    throw const FormatException(
      'Сначала скачайте все треки плейлиста на устройство',
    );
  }
  final address = await chooseAddress(context);
  if (address == null) {
    return;
  }
  final share = await Share.start(
    address,
    songs,
    playlist: playlist,
    playlists: playlists,
  );
  try {
    if (!context.mounted) {
      return;
    }
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(
          playlist ??
              (songs.length == 1 ? songs.first.title : 'Отправить по сети'),
        ),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                'Треков: ${songs.length}. ${playlists.isEmpty ? '' : 'Плейлистов: ${playlists.length}. '}Передайте приглашение только получателю в вашей сети. Ссылка даёт доступ к этим файлам на 15 минут или до закрытия окна.',
              ),
              const SizedBox(height: 16),
              InviteCode(share.invitation),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Остановить'),
          ),
          FilledButton(
            onPressed: () =>
                Clipboard.setData(ClipboardData(text: share.invitation)),
            child: const Text('Скопировать'),
          ),
        ],
      ),
    );
  } finally {
    await share.close();
  }
}

Future<void> chooseShare(BuildContext context, Archive archive) async {
  if (archive.local.isEmpty) {
    throw const FormatException('Сначала добавьте музыку на устройство');
  }
  final selected = await pickTransfer(
    context,
    'Отправить по сети',
    TransferCatalog(archive.local.values, playlists: archive.playlists),
    archive,
    TransferMode.send,
  );
  if (selected == null || !context.mounted) return;
  await offer(context, selected.songs, playlists: selected.playlists);
}

Future<void> browseSource(
  BuildContext context,
  DownloadQueue queue,
  Peer Function() connect, {
  Endpoint? device,
}) async {
  final peer = connect();
  late final TransferCatalog data;
  try {
    data = await peer.preview();
  } finally {
    peer.close();
  }
  if (!context.mounted) return;
  final title = device?.name ?? data.playlist ?? 'Разовая передача';
  final selected = await pickTransfer(
    context,
    title,
    data,
    queue.archive,
    device == null ? TransferMode.invitation : TransferMode.device,
  );
  if (selected == null || !context.mounted) return;
  queue.enqueue(title, selected, connect: connect, deviceId: device?.id);
  await showDownloads(context, queue);
}
