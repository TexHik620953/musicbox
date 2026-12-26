import 'dart:io';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'archive.dart';
import 'design.dart';
import 'downloads.dart';
import 'music_links.dart';

extension ServiceStyle on Service {
  IconData get icon => switch (this) {
    Service.youtube => Icons.smart_display_rounded,
    Service.spotify => Icons.graphic_eq_rounded,
    Service.yandex => Icons.music_note_rounded,
    Service.soundcloud => Icons.cloud_rounded,
  };
  Color get color => switch (this) {
    Service.youtube => const Color(0xffff787c),
    Service.spotify => mint,
    Service.yandex => const Color(0xffffd360),
    Service.soundcloud => const Color(0xffff965a),
  };
}

String recordingTime(int seconds) =>
    '${seconds ~/ 60}:${(seconds % 60).toString().padLeft(2, '0')}';

Future<ImportEntry?> chooseRecording(
  BuildContext context,
  Archive archive,
  ImportEntry entry, {
  YouTubeBrowser browser = YouTubeBrowser.none,
}) async {
  final track = entry.track;
  final library = {...archive.remote, ...archive.local}.values;
  var query = track.title.toLowerCase();
  final choice = await showDialog<Object>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, update) {
        final options = library.where(
          (s) => '${s.title} ${s.artist}'.toLowerCase().contains(query),
        );
        return AlertDialog(
          insetPadding: const EdgeInsets.all(12),
          title: Text(
            track.title,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
          ),
          content: SizedBox(
            width: 520,
            height: 410,
            child: ListView(
              children: [
                if (entry.link!.needsRecording)
                  for (final service in [Service.soundcloud, Service.youtube])
                    ListTile(
                      leading: Icon(service.icon, color: service.color),
                      title: Text('Найти на ${service.tag}'),
                      onTap: () async {
                        final job = entry.createDownload()
                          ..browser = service == Service.youtube
                              ? browser
                              : YouTubeBrowser.none;
                        late final results = job.search(
                          track,
                          service,
                          executable: entry.executable,
                        );
                        try {
                          final result = await showDialog<Recording>(
                            context: ctx,
                            builder: (_) => _Versions(track, service, results),
                          );
                          if (ctx.mounted && result != null) {
                            Navigator.pop(ctx, result);
                          }
                        } finally {
                          job.cancel();
                        }
                      },
                    ),
                ListTile(
                  leading: const Icon(Icons.folder_open),
                  title: const Text('Выбрать файл'),
                  onTap: () => Navigator.pop(ctx, 'file'),
                ),
                ListTile(
                  leading: const Icon(Icons.restart_alt),
                  title: const Text('Сбросить выбор'),
                  onTap: () => Navigator.pop(ctx, 'reset'),
                ),
                TextFormField(
                  initialValue: track.title,
                  decoration: const InputDecoration(
                    hintText: 'Найти в библиотеке',
                  ),
                  onChanged: (s) =>
                      update(() => query = s.trim().toLowerCase()),
                ),
                for (final song in options.take(100))
                  ListTile(
                    title: Text(song.title),
                    subtitle: Text(song.artist),
                    onTap: () => Navigator.pop(ctx, song),
                  ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Назад'),
            ),
          ],
        );
      },
    ),
  );
  if (choice == null || !context.mounted) return null;
  PlatformFile? file;
  if (choice == 'file') {
    file = await FilePicker.pickFile(type: FileType.audio);
    if (file?.path == null) return null;
  }
  return ImportEntry(
    track.withRecording(choice is Recording ? choice : null),
    match: choice is Song ? choice : null,
    file: file == null ? null : File(file.path!),
    filename: file?.name,
    forceAudio: choice == 'reset',
    downloadLyrics: entry.downloadLyrics,
    keepVideo: entry.keepVideo,
    link: entry.link,
    playlist: entry.playlist,
    createDownload: entry.createDownload,
    executable: entry.executable,
  );
}

class _Versions extends StatelessWidget {
  final LinkedTrack track;
  final Service service;
  final Future<List<Recording>> results;
  const _Versions(this.track, this.service, this.results);

  @override
  Widget build(BuildContext context) => AlertDialog(
    insetPadding: const EdgeInsets.all(12),
    title: Text(service.tag),
    content: SizedBox(
      width: 540,
      height: 440,
      child: FutureBuilder<List<Recording>>(
        future: results,
        builder: (_, state) {
          final error = state.error;
          if (error != null) {
            return Text(
              error is FormatException ? error.message : 'Ошибка поиска',
            );
          }
          final choices = state.data;
          if (choices == null) {
            return const Center(child: CircularProgressIndicator());
          }
          if (choices.isEmpty) return const Text('Записей не найдено');
          return ListView.builder(
            itemCount: choices.length,
            itemBuilder: (ctx, i) {
              final c = choices[i];
              return ListTile(
                title: Text(c.title),
                subtitle: Text('${c.channel} · ${recordingTime(c.seconds)}'),
                trailing: c.score(track) > 0
                    ? const Icon(Icons.check, color: mint)
                    : null,
                onTap: () => Navigator.pop(context, c),
              );
            },
          );
        },
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Назад'),
      ),
    ],
  );
}
