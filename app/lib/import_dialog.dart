import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'archive.dart';
import 'browser_picker.dart';
import 'design.dart';
import 'download_manager.dart';
import 'downloads.dart';
import 'music_links.dart';
import 'public_api.dart';
import 'recording_picker.dart';

extension _Source on Service {
  String get hint => switch (this) {
    Service.youtube => 'youtube.com/playlist?list=…',
    Service.spotify => 'open.spotify.com/playlist/…',
    Service.yandex => 'music.yandex.ru/album/…',
    Service.soundcloud => 'soundcloud.com/исполнитель/трек',
  };
  String get info => switch (this) {
    Service.youtube => 'Ссылка на ролик или плейлист YouTube и YouTube Music.',
    Service.soundcloud => 'Ссылка на отдельную открытую запись SoundCloud.',
    _ =>
      'Трек, альбом или плейлист. Поиск аудио на SoundCloud и YouTube можно отключить перед загрузкой.',
  };
}

class ImportDialog extends StatefulWidget {
  final DownloadQueue queue;
  final FetchText fetch;
  final String executable;
  const ImportDialog(
    this.queue, {
    super.key,
    this.fetch = publicText,
    this.executable = 'yt-dlp',
  });
  @override
  State<ImportDialog> createState() => _ImportDialogState();
}

class _ImportDialogState extends State<ImportDialog> {
  final field = TextEditingController();
  final drafts = <Service, String>{};
  Service source = Service.youtube;
  bool loading = false, videoOnly = false;
  YouTubeBrowser browser = YouTubeBrowser.none;
  String? problem;
  MusicLink? get link {
    try {
      return MusicLink.parse(field.text);
    } on FormatException {
      return null;
    }
  }

  @override
  void dispose() {
    field.dispose();
    super.dispose();
  }

  void change(Service service) => setState(() {
    source = service;
    field.text = drafts[source] ?? '';
    problem = null;
    videoOnly = false;
    browser = YouTubeBrowser.none;
  });

  Future<void> preview() async {
    if (loading) return;
    FocusScope.of(context).unfocus();
    setState(() {
      loading = true;
      problem = null;
    });
    try {
      final parsed = MusicLink.parse(field.text);
      final result = await parsed.resolve(
        fetch: widget.fetch,
        videoOnly: videoOnly,
        browser: browser,
        executable: widget.executable,
      );
      if (!mounted) return;
      setState(() => loading = false);
      final name = await showDialog<String>(
        context: context,
        builder: (_) => ImportPreview(
          widget.queue,
          parsed,
          result,
          browser: browser,
          executable: widget.executable,
        ),
      );
      if (mounted && name != null) Navigator.pop(context, name);
    } on FormatException catch (e) {
      problem = e.message;
    } catch (_) {
      problem = 'Сервис недоступен или ссылка закрыта. Проверьте адрес и сеть.';
    } finally {
      if (mounted) setState(() => loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final choice = link?.playlist != null && link?.audioSource != null;
    return Dialog(
      insetPadding: const EdgeInsets.all(12),
      child: SizedBox(
        width: 610,
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(18),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      'Импорт музыки',
                      style: theme.textTheme.titleLarge,
                    ),
                  ),
                  IconButton(
                    tooltip: 'Закрыть',
                    onPressed: () => Navigator.pop(context),
                    icon: const Icon(Icons.close),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              LayoutBuilder(
                builder: (_, bounds) {
                  final columns = bounds.maxWidth >= 540 ? 4 : 2;
                  return Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      for (final service in [
                        Service.youtube,
                        Service.spotify,
                        Service.yandex,
                        Service.soundcloud,
                      ])
                        SizedBox(
                          width:
                              (bounds.maxWidth - 8 * (columns - 1)) / columns,
                          child: Semantics(
                            selected: source == service,
                            child: Material(
                              color: service == source
                                  ? service.color.withValues(alpha: .14)
                                  : ink,
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(14),
                                side: BorderSide(
                                  color: service == source
                                      ? service.color
                                      : Colors.transparent,
                                ),
                              ),
                              clipBehavior: Clip.antiAlias,
                              child: InkWell(
                                onTap: loading ? null : () => change(service),
                                child: Padding(
                                  padding: const EdgeInsets.symmetric(
                                    vertical: 12,
                                    horizontal: 6,
                                  ),
                                  child: Column(
                                    children: [
                                      Icon(service.icon, color: service.color),
                                      const SizedBox(height: 6),
                                      FittedBox(
                                        fit: BoxFit.scaleDown,
                                        child: Text(
                                          service.tag,
                                          style: theme.textTheme.labelLarge,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                    ],
                  );
                },
              ),
              const SizedBox(height: 18),
              TextField(
                controller: field,
                enabled: !loading,
                onChanged: (v) => setState(() {
                  source = link?.service ?? source;
                  drafts[source] = v;
                  videoOnly = false;
                  browser = YouTubeBrowser.none;
                  problem = null;
                }),
                onSubmitted: (_) => preview(),
                keyboardType: TextInputType.url,
                autocorrect: false,
                enableSuggestions: false,
                decoration: InputDecoration(
                  hintText: source.hint,
                  prefixIcon: const Icon(Icons.link),
                  suffixIcon: field.text.isEmpty
                      ? null
                      : IconButton(
                          tooltip: 'Очистить ссылку',
                          onPressed: () {
                            drafts.remove(source);
                            change(source);
                          },
                          icon: const Icon(Icons.clear),
                        ),
                ),
              ),
              const SizedBox(height: 12),
              if (choice)
                CheckboxListTile(
                  contentPadding: EdgeInsets.zero,
                  value: videoOnly,
                  onChanged: loading
                      ? null
                      : (v) => setState(() => videoOnly = v == true),
                  title: const Text('Только этот ролик'),
                  subtitle: const Text('По умолчанию откроется весь плейлист.'),
                )
              else
                Text(source.info, style: theme.textTheme.bodySmall),
              if (YouTubeBrowser.supported &&
                  link != null &&
                  source != Service.soundcloud) ...[
                const SizedBox(height: 16),
                BrowserPicker(
                  browser,
                  onChanged: loading
                      ? null
                      : (value) => setState(() => browser = value),
                ),
              ],
              if (problem != null)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text(
                    problem!,
                    style: TextStyle(color: theme.colorScheme.error),
                  ),
                ),
              const SizedBox(height: 16),
              FilledButton.icon(
                onPressed: loading ? null : preview,
                icon: loading
                    ? const SizedBox.square(
                        dimension: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.manage_search),
                label: Text(loading ? 'Получаем список…' : 'Проверить'),
              ),
              const Divider(height: 28),
              ListTile(
                leading: const Icon(Icons.folder_open, color: lilac),
                title: const Text('Файлы с устройства'),
                trailing: const Icon(Icons.chevron_right),
                onTap: loading ? null : () => Navigator.pop(context, ''),
              ),
              ListenableBuilder(
                listenable: widget.queue,
                builder: (_, _) {
                  final batch = widget.queue.pending;
                  return ListTile(
                    leading: batch == null && !widget.queue.hasErrors
                        ? const Icon(Icons.downloading, color: mint)
                        : DownloadIndicator(
                            widget.queue,
                            loading
                                ? null
                                : () => showDownloads(context, widget.queue),
                          ),
                    title: const Text('Загрузки'),
                    subtitle: Text(
                      batch == null
                          ? widget.queue.hasErrors
                                ? 'Есть незавершённые загрузки'
                                : 'Очередь и история · ${widget.queue.batches.length}'
                          : '${batch.name} · ${batch.ready} из ${batch.items.length}',
                    ),
                    trailing: const Icon(Icons.chevron_right),
                    onTap: loading
                        ? null
                        : () => showDownloads(context, widget.queue),
                  );
                },
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class ImportPreview extends StatefulWidget {
  final DownloadQueue queue;
  final MusicLink link;
  final LinkedCollection result;
  final String executable;
  final YouTubeBrowser browser;
  final AudioDownload Function() createDownload;
  const ImportPreview(
    this.queue,
    this.link,
    this.result, {
    super.key,
    this.executable = 'yt-dlp',
    this.browser = YouTubeBrowser.none,
    this.createDownload = AudioDownload.new,
  });
  @override
  State<ImportPreview> createState() => _PreviewState();
}

class _PreviewState extends State<ImportPreview> {
  Archive get archive => widget.queue.archive;
  late final library = {...archive.remote, ...archive.local}.values.toList();
  late final tracks = widget.result.tracks;
  late final matches = matchTracks(tracks, library);
  final choices = <int, ImportEntry>{};
  final skipped = <int>{};
  late String name = widget.result.name ?? Archive.favorites;
  bool autoSearch = true;
  bool downloadLyrics = false;
  bool audioOnly = false;
  bool get catalog => widget.link.needsRecording;
  bool get single =>
      tracks.length == 1 && !catalog && tracks.first.videoId == null;
  bool alreadyAdded(int i) {
    final song = matches[i];
    return song != null &&
        archive.local.containsKey(song.id) &&
        (archive.playlists[name.trim()]?.contains(song.id) ?? false);
  }

  bool available(int i) =>
      matches[i] != null ||
      choices[i]?.file != null ||
      choices[i]?.track.recording != null;
  bool selectable(int i) =>
      !alreadyAdded(i) &&
      (available(i) ||
          !catalog ||
          autoSearch &&
              tracks[i].artists.isNotEmpty &&
              tracks[i].seconds != null);
  String describe(int i) => [...tracks[i].artists, tracks[i].title].join(' — ');
  String status(int i) {
    if (alreadyAdded(i)) return 'Уже в плейлисте';
    if (choices[i]?.filename case final filename?) return filename;
    if (choices[i]?.track.recording case final version?) {
      return '${version.service.tag} · ${version.title}';
    }
    if (matches[i] case final song?) {
      return song.file == null ? 'Скачать из архива' : 'На устройстве';
    }
    if (!catalog) return widget.link.service.tag;
    return selectable(i) ? 'Поиск на SoundCloud и YouTube' : 'Выбрать запись';
  }

  Future<void> choose(int i) async {
    final choice = await chooseRecording(
      context,
      archive,
      ImportEntry(
        tracks[i],
        link: widget.link,
        createDownload: widget.createDownload,
        executable: widget.executable,
      ),
      browser: widget.browser,
    );
    if (choice == null || !mounted) return;
    setState(() {
      matches[i] = choice.forceAudio ? null : choice.match;
      choices[i] = choice;
      skipped.remove(i);
    });
  }

  void save({bool force = false}) {
    final entries = [
      for (final i in tracks.asMap().keys)
        if (force || selectable(i) && !skipped.contains(i))
          ImportEntry(
            choices[i]?.track ?? tracks[i],
            link: widget.link,
            playlist: name.trim(),
            match: force ? null : matches[i],
            forceAudio: force || choices[i]?.forceAudio == true,
            downloadLyrics: downloadLyrics,
            keepVideo: !audioOnly,
            file: force ? null : choices[i]?.file,
            filename: choices[i]?.filename,
            createDownload: widget.createDownload,
            executable: widget.executable,
          ),
    ];
    if (entries.isEmpty) return;
    widget.queue.enqueueImport(
      '${widget.link.service.tag} · ${name.trim()}',
      entries,
      browser: widget.browser,
    );
    Navigator.pop(context, name.trim());
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final candidates = tracks.asMap().keys.where(selectable).toList();
    final count = candidates.where((i) => !skipped.contains(i)).length;
    final missing = tracks.asMap().keys.where((i) => !available(i)).toList();
    final service = widget.link.service;
    final covers = [
      for (final i in tracks.asMap().keys)
        if (alreadyAdded(i) &&
            matches[i]!.cover == null &&
            Artwork.available(widget.link, tracks[i]))
          ImportEntry(
            tracks[i],
            link: widget.link,
            match: matches[i],
            coverOnly: true,
          ),
    ];
    return Dialog(
      insetPadding: const EdgeInsets.all(10),
      clipBehavior: Clip.antiAlias,
      child: SizedBox(
        width: 700,
        height: 740,
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(18, 16, 18, 10),
              child: Row(
                children: [
                  Icon(service.icon, color: service.color),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(service.tag, style: theme.textTheme.titleLarge),
                  ),
                  Text(
                    'Выбрано: $count из ${tracks.length}',
                    style: theme.textTheme.bodySmall,
                  ),
                ],
              ),
            ),
            Expanded(
              child: ListView.builder(
                padding: const EdgeInsets.symmetric(horizontal: 14),
                itemCount: tracks.length + 1,
                itemBuilder: (ctx, row) {
                  if (row == 0) {
                    return Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        const SizedBox(height: 6),
                        TextFormField(
                          initialValue: name,
                          maxLength: 180,
                          decoration: const InputDecoration(
                            labelText: 'Название плейлиста',
                            counterText: '',
                          ),
                          onChanged: (s) => setState(() => name = s),
                        ),
                        const SizedBox(height: 10),
                        if (widget.result.notice != null)
                          Text(widget.result.notice!),
                        if (service == Service.youtube)
                          SwitchListTile(
                            contentPadding: EdgeInsets.zero,
                            title: const Text('Только аудио'),
                            subtitle: Text(
                              audioOnly
                                  ? 'Сохранить музыку без видео, чтобы сэкономить место.'
                                  : 'Для новых загрузок клип до 720p сохраняется отдельно и показывается под текстом песни.',
                            ),
                            value: audioOnly,
                            onChanged: (value) =>
                                setState(() => audioOnly = value),
                          ),
                        if (catalog && missing.isNotEmpty)
                          SwitchListTile(
                            contentPadding: EdgeInsets.zero,
                            title: const Text('Найти недостающие записи'),
                            subtitle: Text(
                              '${service.tag} передаёт список. При загрузке MusicBox ищет аудио на SoundCloud и YouTube по названию, исполнителю и длительности.',
                            ),
                            value: autoSearch,
                            onChanged: (v) => setState(() => autoSearch = v),
                          ),
                        if (service == Service.spotify)
                          CheckboxListTile(
                            contentPadding: EdgeInsets.zero,
                            title: const Text(
                              'Скачать тексты вместе с музыкой',
                            ),
                            subtitle: const Text(
                              'Для поиска текста с таймкодами MusicBox отправит в LRCLIB название и первого исполнителя. Сохранённые тексты останутся на месте.',
                            ),
                            value: downloadLyrics,
                            onChanged: (v) =>
                                setState(() => downloadLyrics = v ?? false),
                          ),
                        Text(
                          'Нажмите на трек для выбора записи или файла. Загружайте только разрешённые материалы.',
                          style: theme.textTheme.bodySmall,
                        ),
                        if (archive.server != null)
                          const Text(
                            'Музыка, обложки, видео и плейлист попадут в архив.',
                          ),
                        Wrap(
                          alignment: WrapAlignment.spaceBetween,
                          children: [
                            if (candidates.isNotEmpty)
                              TextButton(
                                onPressed: () => setState(() {
                                  if (count == candidates.length) {
                                    skipped.addAll(candidates);
                                  } else {
                                    skipped.clear();
                                  }
                                }),
                                child: Text(
                                  count == candidates.length
                                      ? 'Снять все'
                                      : 'Выбрать все',
                                ),
                              ),
                            if (catalog && missing.isNotEmpty)
                              TextButton.icon(
                                icon: const Icon(Icons.copy, size: 16),
                                label: Text('Недостающие · ${missing.length}'),
                                onPressed: () => Clipboard.setData(
                                  ClipboardData(
                                    text: missing.map(describe).join('\n'),
                                  ),
                                ),
                              ),
                            if (covers.isNotEmpty)
                              TextButton.icon(
                                icon: const Icon(
                                  Icons.image_outlined,
                                  size: 16,
                                ),
                                label: Text(
                                  'Догрузить обложки · ${covers.length}',
                                ),
                                onPressed: () {
                                  widget.queue.enqueueImport(
                                    'Обложки · ${name.trim()}',
                                    covers,
                                  );
                                  Navigator.pop(context, name.trim());
                                },
                              ),
                            if (single && available(0))
                              TextButton(
                                onPressed: name.trim().isEmpty
                                    ? null
                                    : () => save(force: true),
                                child: Text(
                                  service == Service.youtube && !audioOnly
                                      ? 'Скачать с видео'
                                      : 'Скачать аудио',
                                ),
                              ),
                          ],
                        ),
                        const Divider(height: 8),
                      ],
                    );
                  }
                  final i = row - 1;
                  final track = tracks[i];
                  return ListTile(
                    contentPadding: const EdgeInsets.symmetric(horizontal: 6),
                    title: Text(
                      track.title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                    subtitle: Text(
                      [
                        if (track.artists.isNotEmpty) track.artists.join(' • '),
                        if (track.seconds != null)
                          recordingTime(track.seconds!),
                        status(i),
                      ].join(' · '),
                    ),
                    onTap: () => choose(i),
                    trailing: alreadyAdded(i)
                        ? const Icon(Icons.check_circle, color: mint)
                        : !selectable(i)
                        ? const Icon(Icons.add_link)
                        : Checkbox(
                            value: !skipped.contains(i),
                            onChanged: (v) => setState(() {
                              if (v == true) {
                                skipped.remove(i);
                              } else {
                                skipped.add(i);
                              }
                            }),
                          ),
                  );
                },
              ),
            ),
            const Divider(height: 1),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  TextButton(
                    onPressed: () => Navigator.pop(context),
                    child: const Text('Назад'),
                  ),
                  FilledButton(
                    onPressed: count > 0 && name.trim().isNotEmpty
                        ? () => save()
                        : null,
                    child: Text('Скачать · $count'),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
