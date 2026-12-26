import 'dart:io';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'archive.dart';
import 'design.dart';
import 'storage.dart';
import 'playback.dart';
import 'volume.dart';

String _message(Object e) => e is FormatException ? e.message : '$e';

class SettingsPage extends StatelessWidget {
  final Archive archive;
  final Playback deck;
  final bool desktop, busy, background, downloading;
  final VoidCallback storage, connect, devices, downloads;
  const SettingsPage({
    super.key,
    required this.archive,
    required this.deck,
    required this.desktop,
    required this.busy,
    required this.background,
    required this.downloading,
    required this.storage,
    required this.connect,
    required this.devices,
    required this.downloads,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final screen = MediaQuery.sizeOf(context);
    final size = archive.local.values.fold<int>(
      0,
      (sum, s) => sum + (s.transferSize(null) ?? 0),
    );
    return ListView(
      padding: const EdgeInsets.symmetric(vertical: 12),
      children: [
        if (screen.width < 980 || screen.height < 540) ...[
          Text('Настройки', style: theme.textTheme.headlineMedium),
          const SizedBox(height: 20),
        ],
        Card(
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(18, 18, 18, 0),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Громкость плеера',
                      style: theme.textTheme.titleMedium,
                    ),
                    VolumeControl(deck.volume),
                  ],
                ),
              ),
              const Divider(height: 1),
              SwitchListTile(
                title: const Text('Автопоиск текста'),
                subtitle: const Text(
                  'Если нет LRC, отправлять название трека и первого исполнителя в LRCLIB.',
                ),
                value: deck.autoLyrics,
                onChanged: busy
                    ? null
                    : (value) =>
                          deck.setAutoLyrics(value, library: archive.dir),
              ),
            ],
          ),
        ),
        const SizedBox(height: 16),
        Card(
          child: Column(
            children: [
              ListTile(
                leading: const Icon(Icons.storage_rounded),
                title: const Text('Хранилище'),
                subtitle: Text(
                  [
                    'Треков: ${archive.local.length}',
                    if (size > 0) sizeLabel(size),
                    if (desktop)
                      downloading
                          ? 'Перенос доступен после загрузки'
                          : 'Папка библиотеки и перенос',
                  ].join(' · '),
                ),
                trailing: const Icon(Icons.chevron_right),
                onTap: busy || desktop && downloading ? null : storage,
              ),
              ListTile(
                leading: const Icon(Icons.downloading_rounded),
                title: const Text('Загрузки'),
                subtitle: const Text('Очередь, прогресс и история'),
                trailing: const Icon(Icons.chevron_right),
                onTap: busy ? null : downloads,
              ),
            ],
          ),
        ),
        const SizedBox(height: 16),
        Card(
          child: Column(
            children: [
              ListTile(
                leading: const Icon(Icons.dns_outlined),
                title: const Text('Домашний архив'),
                subtitle: Text(
                  '${archive.server?.origin ?? 'Настроить подключение'}${background ? '\nФоновая отправка включена' : ''}',
                ),
                trailing: const Icon(Icons.chevron_right),
                onTap: busy || downloading ? null : connect,
              ),
              ListTile(
                leading: const Icon(Icons.devices_outlined),
                title: const Text('Обмен по сети'),
                subtitle: const Text('Сопряжение и доступ к библиотеке'),
                trailing: const Icon(Icons.chevron_right),
                onTap: devices,
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class StorageSettings extends StatefulWidget {
  final LibraryStorage? storage;
  final Archive archive;
  final Future<void> Function() stop;
  final ValueChanged<bool>? onMoving;
  const StorageSettings(
    this.storage,
    this.archive,
    this.stop, {
    super.key,
    this.onMoving,
  });
  @override
  State<StorageSettings> createState() => _StorageSettingsState();
}

class _StorageSettingsState extends State<StorageSettings> {
  Future<StorageUsage> readUsage() =>
      widget.storage?.usage(widget.archive.dir) ??
      StorageUsage.read(widget.archive.dir);
  late Future<StorageUsage> usage = readUsage();
  String? message;
  bool working = false, cancel = false;
  int? count;
  int done = 0;

  Future<bool> confirm(String title, String content, String action) async =>
      await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          scrollable: true,
          title: Text(title),
          content: SizedBox(width: 440, child: Text(content)),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: Text(
                action == 'Удалить копии' ? 'Оставить копии' : 'Отмена',
              ),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(action),
            ),
          ],
        ),
      ) ??
      false;

  Future<void> choose() async {
    setState(() {
      working = true;
      message = null;
      cancel = false;
    });
    PreviousLibrary? previous;
    try {
      final path = (await FilePicker.pickDirectory(
        dialogTitle: 'Выберите пустую папку для MusicBox',
      ))?.toFilePath();
      if (path == null || !mounted) return;
      if (!await Directory(path).list().isEmpty) {
        throw const FormatException('Выберите пустую папку для библиотеки.');
      }
      if (!mounted ||
          !await confirm(
            'Перенести библиотеку?',
            '$path\n\nВоспроизведение остановится. MusicBox скопирует треки, обложки, тексты и плейлисты, проверит файлы и переключится на новую папку. Удаление старых копий нужно подтвердить отдельно.',
            'Перенести',
          )) {
        return;
      }
      widget.onMoving?.call(true);
      await widget.stop();
      previous = await widget.storage!.move(
        widget.archive,
        Directory(path),
        cancelled: () => cancel || !mounted,
        progress: (n, total) {
          if (mounted) {
            setState(() {
              done = n;
              count = total;
            });
          }
        },
      );
      if (!mounted) return;
      setState(() {
        count = null;
        message = 'Библиотека перенесена.';
      });
      if (done > 0 &&
          await confirm(
            'Освободить место?',
            'Новая библиотека проверена. Удалить старые копии файлов из папки:\n\n${previous.source.path}\n\nОстальные файлы в этой папке сохранятся.',
            'Удалить копии',
          )) {
        message = 'Удаляем проверенные копии…';
        if (mounted) setState(() {});
        await previous.removeVerifiedFiles();
        message = 'Библиотека перенесена. Старые копии удалены.';
      }
    } catch (e) {
      message = previous == null
          ? _message(e)
          : 'Библиотека перенесена. Не все копии удалены: ${_message(e)}';
    } finally {
      if (mounted) {
        widget.onMoving?.call(false);
        setState(() {
          working = false;
          count = null;
          usage = readUsage();
        });
      }
    }
  }

  Future<void> reveal() async {
    try {
      final result = await Process.run(
        Platform.isWindows ? 'explorer.exe' : 'xdg-open',
        [widget.archive.dir.path],
      );
      if (!Platform.isWindows && result.exitCode != 0) {
        throw const FormatException('Не удалось открыть папку.');
      }
    } catch (e) {
      if (mounted) setState(() => message = _message(e));
    }
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !working,
    child: AlertDialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
      scrollable: true,
      title: Row(
        children: [
          const Expanded(child: Text('Хранилище')),
          IconButton(
            tooltip: 'Обновить размер',
            onPressed: working
                ? null
                : () => setState(() {
                    usage = readUsage();
                  }),
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      content: SizedBox(
        width: 520,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Библиотека на устройстве',
              style: TextStyle(color: muted),
            ),
            const SizedBox(height: 8),
            FutureBuilder<StorageUsage>(
              future: usage,
              builder: (ctx, state) {
                if (state.hasError) return Text(_message(state.error!));
                final data = state.data;
                if (data == null) return const LinearProgressIndicator();
                final items = [
                  ('Аудио', data.audio, mint),
                  if (data.video > 0)
                    ('Видео', data.video, const Color(0xff67b9ff)),
                  ('Обложки', data.artwork, lilac),
                  ('Тексты и данные', data.other, const Color(0xffffbe76)),
                ];
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Wrap(
                      spacing: 16,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        Text(
                          sizeLabel(data.total),
                          style: Theme.of(ctx).textTheme.headlineMedium,
                        ),
                        Text(
                          'Треков: ${widget.archive.local.length}',
                          style: const TextStyle(color: muted),
                        ),
                      ],
                    ),
                    const SizedBox(height: 14),
                    ClipRRect(
                      borderRadius: BorderRadius.circular(8),
                      child: SizedBox(
                        height: 9,
                        child: data.total == 0
                            ? const ColoredBox(
                                color: ink,
                                child: SizedBox.expand(),
                              )
                            : Row(
                                children: [
                                  for (final item in items)
                                    if (item.$2 > 0)
                                      Expanded(
                                        flex: item.$2,
                                        child: ColoredBox(
                                          color: item.$3,
                                          child: const SizedBox.expand(),
                                        ),
                                      ),
                                ],
                              ),
                      ),
                    ),
                    const SizedBox(height: 12),
                    for (final item in items)
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 4),
                        child: Row(
                          children: [
                            Icon(Icons.circle, size: 10, color: item.$3),
                            const SizedBox(width: 10),
                            Expanded(child: Text(item.$1)),
                            Text(sizeLabel(item.$2)),
                          ],
                        ),
                      ),
                    if (data.free != null)
                      Padding(
                        padding: const EdgeInsets.only(top: 12),
                        child: Text(
                          'Свободно на диске: ${sizeLabel(data.free!)}',
                          style: const TextStyle(color: muted),
                        ),
                      ),
                  ],
                );
              },
            ),
            if (widget.storage != null) ...[
              const Divider(height: 36),
              const Text(
                'Папка библиотеки',
                style: TextStyle(fontWeight: FontWeight.w600),
              ),
              const SizedBox(height: 8),
              SelectableText(
                widget.archive.dir.path,
                style: const TextStyle(color: muted),
              ),
              const SizedBox(height: 14),
              Wrap(
                spacing: 12,
                runSpacing: 8,
                children: [
                  FilledButton.icon(
                    onPressed: working ? null : choose,
                    icon: const Icon(Icons.drive_file_move_outline),
                    label: Text(
                      widget.archive.local.isEmpty
                          ? 'Сменить папку'
                          : 'Перенести библиотеку',
                    ),
                  ),
                  TextButton.icon(
                    onPressed: working ? null : reveal,
                    icon: const Icon(Icons.folder_open),
                    label: const Text('Открыть папку'),
                  ),
                ],
              ),
            ],
            if (count != null) ...[
              const SizedBox(height: 20),
              LinearProgressIndicator(value: count == 0 ? null : done / count!),
              const SizedBox(height: 8),
              Text(
                cancel
                    ? 'Завершаем текущий файл…'
                    : 'Скопировано и проверено: $done из $count',
              ),
            ],
            if (message != null)
              Padding(
                padding: const EdgeInsets.only(top: 16),
                child: Text(message!),
              ),
          ],
        ),
      ),
      actions: [
        if (count != null)
          TextButton(
            onPressed: cancel ? null : () => setState(() => cancel = true),
            child: const Text('Отменить перенос'),
          )
        else
          TextButton(
            onPressed: working ? null : () => Navigator.pop(context),
            child: const Text('Закрыть'),
          ),
      ],
    ),
  );
}

class StorageRecovery extends StatefulWidget {
  final LibraryStorage storage;
  final String error;
  final ValueChanged<Directory> opened;
  const StorageRecovery(this.storage, this.error, this.opened, {super.key});
  @override
  State<StorageRecovery> createState() => _StorageRecoveryState();
}

class _StorageRecoveryState extends State<StorageRecovery> {
  late String message = widget.error;
  Future<void> retry(bool choose) async {
    try {
      final path = choose
          ? (await FilePicker.pickDirectory())?.toFilePath()
          : null;
      if (choose && path == null) return;
      final dir = await widget.storage.open(
        relocated: path == null ? null : Directory(path),
      );
      if (mounted) widget.opened(dir);
    } catch (e) {
      if (mounted) setState(() => message = _message(e));
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    body: Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 480),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                'Библиотека недоступна',
                style: Theme.of(context).textTheme.titleLarge,
              ),
              const SizedBox(height: 16),
              Text(message),
              const SizedBox(height: 16),
              const Text(
                'Подключите диск или укажите новое расположение этой же библиотеки.',
              ),
              const SizedBox(height: 20),
              Wrap(
                spacing: 12,
                children: [
                  FilledButton(
                    onPressed: () => retry(false),
                    child: const Text('Повторить'),
                  ),
                  TextButton(
                    onPressed: () => retry(true),
                    child: const Text('Найти папку'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    ),
  );
}
