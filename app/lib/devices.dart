import 'dart:async';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'downloads.dart';
import 'download_manager.dart';
import 'peer.dart';
import 'sharing.dart';

typedef RunAction = Future<void> Function(Future<void> Function());

Future<bool> _confirm(
  BuildContext context,
  String title,
  String details,
  String accept,
) async {
  return await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text(title),
          content: SingleChildScrollView(child: Text(details)),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Отмена'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(accept),
            ),
          ],
        ),
      ) ??
      false;
}

Future<bool> approveDevice(BuildContext context, Endpoint device) => _confirm(
  context,
  'Подключить ${device.name}?',
  'Сверьте ID на втором устройстве: ${device.shortId}\nАдрес: ${device.host}\n\nПри включённом обмене оба устройства смогут просматривать и скачивать треки, обложки, видео и плейлисты друг друга.',
  'Разрешить',
);

Future<Endpoint?> pairDevice(
  BuildContext context,
  DeviceHub hub,
  String code, [
  Endpoint? expected,
]) async {
  final link = peerInvitation(code, pairing: true);
  final id = link.pathSegments.single;
  if (expected != null && expected.id != id) {
    throw const FormatException('Код не соответствует выбранному устройству');
  }
  final enable = !hub.enabled;
  if (enable) {
    final agreed = await _confirm(
      context,
      'Это код сопряжения',
      'Для подключения к ${link.host} нужно включить обмен в локальной сети. Сопряжённые устройства смогут скачивать все локальные треки, обложки и видео. Для разовой передачи выберите «Отправить по сети» в меню трека.',
      'Включить обмен',
    );
    if (!agreed || !context.mounted) return null;
    final ip = await chooseAddress(context);
    if (ip == null || !context.mounted) return null;
    await hub.start(ip);
  }
  var paired = false;
  try {
    if (!context.mounted || hub.self == null) return null;
    final approved = await _confirm(
      context,
      'Сопряжение с ${link.host}',
      'Ваш ID: ${hub.self!.shortId}\n\nПокажите его на втором устройстве. Сопряжение даст взаимный доступ ко всем локальным трекам и плейлистам при включённом обмене.',
      'Отправить запрос',
    );
    if (!approved || !context.mounted) return null;
    await hub.pair(code);
    paired = true;
    return hub.trusted.firstWhere((device) => device.id == id);
  } on HttpException {
    throw const FormatException(
      'Запрос отклонён или приглашение истекло. Покажите новый QR-код на втором устройстве.',
    );
  } finally {
    if (enable && !paired) await hub.stop();
  }
}

class DevicesPage extends StatelessWidget {
  final DeviceHub hub;
  final RunAction run;
  final bool busy, background;
  final ValueChanged<String?> archiveSettings;
  final VoidCallback onReceive;
  final DownloadQueue queue;
  final VoidCallback onArchive;
  const DevicesPage({
    super.key,
    required this.hub,
    required this.run,
    required this.busy,
    required this.archiveSettings,
    required this.onReceive,
    required this.queue,
    required this.onArchive,
    required this.background,
  });

  Future<void> _enable(BuildContext context) async {
    if (hub.enabled) {
      for (final batch in queue.batches.where(
        (b) => b.deviceId != null && !b.finished,
      )) {
        queue.cancel(batch);
      }
      await hub.stop();
      return;
    }
    final ip = await chooseAddress(context);
    if (ip != null) {
      await hub.start(ip);
    }
  }

  Future<void> _invite(BuildContext context) async {
    final code = hub.invitation();
    final before = hub.trusted.map((p) => p.id).toSet();
    try {
      await showDialog<void>(
        context: context,
        builder: (ctx) => ListenableBuilder(
          listenable: hub,
          builder: (_, _) {
            final paired = hub.trusted
                .where((d) => !before.contains(d.id))
                .firstOrNull;
            return AlertDialog(
              title: Text(
                paired == null
                    ? 'Подключить устройство'
                    : 'Устройство добавлено',
              ),
              content: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (paired == null) ...[
                      InviteCode(code),
                      const SizedBox(height: 16),
                      const Text(
                        'На втором устройстве откройте «Устройства → Подключиться». Одноразовый код действует 2 минуты.',
                      ),
                    ] else
                      Text('${paired.name} · ${paired.shortId}'),
                  ],
                ),
              ),
              actions: [
                if (paired == null)
                  TextButton.icon(
                    onPressed: () =>
                        Clipboard.setData(ClipboardData(text: code)),
                    icon: const Icon(Icons.copy),
                    label: const Text('Скопировать ссылку'),
                  ),
                FilledButton(
                  onPressed: () => Navigator.pop(ctx),
                  child: const Text('Закрыть'),
                ),
              ],
            );
          },
        ),
      );
    } finally {
      hub.invalidate();
    }
  }

  Future<void> _connect(BuildContext context, [Endpoint? expected]) async {
    final code = await readInvite(context, 'Подключиться', 'musicbox-pair');
    if (code == null || !context.mounted) {
      return;
    }
    if (expected == null && Uri.tryParse(code)?.scheme == 'musicbox') {
      await browseSource(context, queue, () => Peer(code));
      return;
    }
    final device = await pairDevice(context, hub, code, expected);
    if (device != null && context.mounted) {
      await browseSource(
        context,
        queue,
        () => hub.connect(device.id),
        device: device,
      );
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: hub,
    builder: (context, _) {
      final server = hub.archive.server;
      final nearby = hub.nearby.values.where((p) => !hub.knows(p.id));
      final theme = Theme.of(context);
      return ListView(
        padding: const EdgeInsets.symmetric(vertical: 12),
        children: [
          if (MediaQuery.sizeOf(context).width < 980 ||
              MediaQuery.sizeOf(context).height < 540) ...[
            Text('Устройства', style: theme.textTheme.headlineMedium),
            const SizedBox(height: 20),
          ],
          Card(
            child: ListenableBuilder(
              listenable: queue,
              builder: (_, _) {
                final batch = queue.pending;
                return ListTile(
                  leading: const Icon(Icons.downloading_rounded),
                  title: const Text('Загрузки'),
                  subtitle: batch == null
                      ? Text(
                          queue.hasErrors
                              ? 'Есть ошибки · повторить загрузки'
                              : 'Очередь и история · ${queue.batches.length}',
                        )
                      : Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              '${queue.paused ? 'Пауза' : batch.name} · ${batch.ready} из ${batch.items.length}',
                            ),
                            LinearProgressIndicator(value: batch.progress),
                          ],
                        ),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: busy
                      ? null
                      : () => run(() => showDownloads(context, queue)),
                );
              },
            ),
          ),
          const SizedBox(height: 16),
          Card(
            child: ListTile(
              contentPadding: const EdgeInsets.symmetric(
                horizontal: 20,
                vertical: 12,
              ),
              leading: const Icon(Icons.dns_rounded),
              title: const Text('Домашний архив'),
              subtitle: Text(
                server == null
                    ? 'Настроить подключение'
                    : '${server.origin} · ${hub.archive.remote.length} треков${background ? '\nФоновая отправка включена' : ''}',
              ),
              onTap: busy
                  ? null
                  : server == null
                  ? () => archiveSettings(null)
                  : onArchive,
              trailing: server == null
                  ? const Icon(Icons.chevron_right)
                  : IconButton(
                      tooltip: 'Настроить архив',
                      onPressed: busy || queue.active
                          ? null
                          : () => archiveSettings(null),
                      icon: const Icon(Icons.tune),
                    ),
            ),
          ),
          const SizedBox(height: 16),
          Card(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SwitchListTile(
                  contentPadding: const EdgeInsets.symmetric(
                    horizontal: 20,
                    vertical: 14,
                  ),
                  title: const Text('Обмен в локальной сети'),
                  subtitle: Text(
                    hub.enabled
                        ? '${hub.self!.host} · ID ${hub.self!.shortId}'
                        : 'Поиск соседних устройств и доступ для сопряжённых. Включайте в доверенной сети.',
                  ),
                  value: hub.enabled,
                  onChanged: busy ? null : (_) => run(() => _enable(context)),
                ),
                if (hub.enabled)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(20, 4, 20, 20),
                    child: Wrap(
                      spacing: 10,
                      runSpacing: 8,
                      children: [
                        FilledButton.icon(
                          onPressed: busy
                              ? null
                              : () => run(() => _invite(context)),
                          icon: const Icon(Icons.qr_code),
                          label: const Text('Показать QR'),
                        ),
                        OutlinedButton.icon(
                          onPressed: busy
                              ? null
                              : () => run(() => _connect(context)),
                          icon: Icon(
                            Platform.isAndroid
                                ? Icons.qr_code_scanner
                                : Icons.link,
                          ),
                          label: const Text('Подключиться'),
                        ),
                      ],
                    ),
                  ),
              ],
            ),
          ),
          if (hub.enabled) ...[
            if (hub.warning != null)
              Padding(
                padding: const EdgeInsets.only(top: 12),
                child: Text(hub.warning!),
              ),
            const SizedBox(height: 24),
            Text('Сопряжённые', style: theme.textTheme.titleLarge),
            const SizedBox(height: 8),
            if (hub.trusted.isEmpty)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 14),
                child: Text('Пока нет сопряжённых устройств.'),
              ),
            for (final device in hub.trusted)
              ListTile(
                leading: Icon(
                  Icons.verified_user_outlined,
                  color: theme.colorScheme.primary,
                ),
                title: Text(device.name),
                subtitle: Text(
                  '${hub.nearby.containsKey(device.id) ? 'В сети' : 'Последний адрес'} · ${device.host}\nID ${device.shortId} · Открыть библиотеку',
                ),
                onTap: busy
                    ? null
                    : () => run(
                        () => browseSource(
                          context,
                          queue,
                          () => hub.connect(device.id),
                          device: device,
                        ),
                      ),
                trailing: IconButton(
                  tooltip: 'Отозвать доступ',
                  onPressed: busy
                      ? null
                      : () => run(() async {
                          if (await _confirm(
                            context,
                            'Забыть устройство?',
                            '${device.name} больше не сможет скачивать вашу музыку.',
                            'Отозвать',
                          )) {
                            await hub.forget(device.id);
                            for (final batch in queue.batches.where(
                              (b) => b.deviceId == device.id && !b.finished,
                            )) {
                              queue.cancel(batch);
                            }
                          }
                        }),
                  icon: const Icon(Icons.link_off),
                ),
              ),
            const SizedBox(height: 20),
            Text('Рядом', style: theme.textTheme.titleLarge),
            const SizedBox(height: 8),
            for (final url in hub.archives.keys)
              ListTile(
                leading: const Icon(Icons.dns_outlined),
                title: const Text('Архив в сети'),
                subtitle: Text(url),
                onTap: busy ? null : () => archiveSettings(url),
                trailing: const Icon(Icons.add_link),
              ),
            if (nearby.isEmpty && hub.archives.isEmpty)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 14),
                child: Text(
                  'Ищем MusicBox в сети. Включите обмен и на втором устройстве.',
                ),
              ),
            for (final device in nearby)
              ListTile(
                leading: const Icon(Icons.devices),
                title: Text(device.name),
                subtitle: Text('${device.host} · ${device.shortId}'),
                onTap: busy ? null : () => run(() => _connect(context, device)),
                trailing: const Icon(Icons.add_link),
              ),
          ],
          const SizedBox(height: 16),
          Card(
            child: ListTile(
              contentPadding: const EdgeInsets.symmetric(
                horizontal: 20,
                vertical: 12,
              ),
              leading: const Icon(Icons.move_to_inbox_outlined),
              title: const Text('Принять по сети'),
              subtitle: const Text('Трек, плейлист или приглашение MusicBox'),
              onTap: busy ? null : onReceive,
              trailing: const Icon(Icons.chevron_right),
            ),
          ),
          const SizedBox(height: 12),
          Card(
            child: ListTile(
              leading: const Icon(Icons.outbox_outlined),
              title: const Text('Отправить по сети'),
              subtitle: const Text(
                'Выбрать треки и подборки для разовой передачи',
              ),
              onTap: busy
                  ? null
                  : () => run(() => chooseShare(context, hub.archive)),
              trailing: const Icon(Icons.chevron_right),
            ),
          ),
        ],
      );
    },
  );
}
