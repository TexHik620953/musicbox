import 'dart:async';
import 'dart:io';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import 'archive.dart';
import 'library_widgets.dart';
import 'lyrics.dart';
import 'playback.dart';
import 'sharing.dart';
import 'android_services.dart';
import 'design.dart';
import 'devices.dart';
import 'peer.dart';
import 'import_dialog.dart';
import 'music_links.dart';
import 'storage.dart';
import 'storage_settings.dart';
import 'desktop_frame.dart';
import 'desktop_tray.dart';
import 'downloads.dart';
import 'download_manager.dart';
import 'transfer_picker.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final dir = await getApplicationSupportDirectory();
  final storage = LibraryStorage(dir);
  final desktop = Platform.isLinux || Platform.isWindows;
  if (desktop) await DesktopFrame.initialize();
  final tray = desktop ? DesktopTray() : null;
  final volumeFile = File('${dir.path}/player-volume');
  Widget home;
  try {
    final folder = desktop
        ? await storage.open()
        : await storage.original.create(recursive: true);
    home = Library(
      Archive(folder),
      storage: desktop ? storage : null,
      tray: tray,
      volumeFile: volumeFile,
    );
  } catch (e) {
    if (!desktop) rethrow;
    home = Builder(
      builder: (context) => StorageRecovery(storage, '$e', (folder) {
        Navigator.of(context).pushReplacement(
          MaterialPageRoute<void>(
            builder: (_) => Library(
              Archive(folder),
              storage: storage,
              tray: tray,
              volumeFile: volumeFile,
            ),
          ),
        );
      }),
    );
  }
  runApp(
    MaterialApp(
      debugShowCheckedModeBanner: false,
      title: 'MusicBox',
      theme: musicTheme(),
      builder: tray == null
          ? null
          : (_, child) => DesktopFrame(tray: tray, child: child!),
      home: home,
    ),
  );
}

class Library extends StatefulWidget {
  final Archive archive;
  final LibraryStorage? storage;
  final File? volumeFile;
  final DesktopTray? tray;
  final Playback Function(void Function(String), {File? volumeFile})
  createPlayback;
  const Library(
    this.archive, {
    super.key,
    this.storage,
    this.volumeFile,
    this.tray,
    this.createPlayback = Playback.new,
  });
  @override
  State<Library> createState() => _LibraryState();
}

class _LibraryState extends State<Library> {
  Archive get a => widget.archive;
  late final deck = widget.createPlayback(error, volumeFile: widget.volumeFile);
  late final hub = DeviceHub(a, (device) => approveDevice(context, device));
  late final downloads = DownloadQueue(
    a,
    onLibraryChanged: _downloadsFinished,
    onLyricsSaved: deck.showSavedLyrics,
  );
  late bool _lyricsVisible = widget.storage?.lyricsPanelVisible ?? false;

  void _toggleLyrics() {
    setState(() => _lyricsVisible = !_lyricsVisible);
    try {
      widget.storage?.lyricsPanelVisible = _lyricsVisible;
    } on FileSystemException {
      error('Не удалось сохранить настройку панели текста.');
    }
  }

  bool background = false;
  Section section = Section.library;
  void selectSection(Section item, [String? list]) {
    section = item;
    playlist = item == Section.likes ? Archive.favorites : list;
    offline = false;
    navigate(LibraryView.tracks);
  }

  void openList(String? name) {
    if (name == null || name.isEmpty) {
      selectSection(Section.library);
    } else if (name == Archive.favorites) {
      selectSection(Section.likes);
    } else {
      selectSection(Section.lists, name);
    }
  }

  final address = TextEditingController(text: 'http://127.0.0.1:48200'),
      keyField = TextEditingController();
  late final Timer timer;
  bool busy = false, offline = false;
  bool _syncPending = false,
      _downloading = false,
      _moving = false,
      _deleting = false,
      _quitting = false;
  int _localCount = 0;

  void _downloadChanged() {
    if (!mounted ||
        (_downloading == downloads.active && _localCount == a.local.length)) {
      return;
    }
    setState(() {
      _downloading = downloads.active;
      _localCount = a.local.length;
    });
  }

  void _downloadsFinished() {
    if (!mounted || _quitting) return;
    deck.refresh(a.local);
    setState(() {});
    if (a.server != null) {
      if (busy) {
        _syncPending = true;
      } else {
        run(a.sync);
      }
    }
  }

  String query = '';
  final search = TextEditingController();
  LibraryView view = LibraryView.tracks;
  String? selectedGroup;
  void navigate(LibraryView target, [String? group]) {
    setState(() {
      view = target;
      selectedGroup = group?.toLowerCase();
      query = '';
      search.clear();
    });
    FocusManager.instance.primaryFocus?.unfocus();
  }

  Future<void> editTags(Song song) async {
    final known = tagNames(
      {...a.remote, ...a.local}.values.expand((s) => s.tags),
    ).toList()..sort();
    final names = await showDialog<List<String>>(
      context: context,
      builder: (_) => TagEditor(song, known),
    );
    if (names != null) {
      await a.editTags(song, names);
    }
  }

  void trackAction(Song song, String action) {
    switch (action) {
      case 'delete':
        run(() => deleteTrack(song));
      case 'tags':
        run(() => editTags(song));
      case 'edit':
        run(() => editArtists(song));
      case 'share':
        run(() => offer(context, [song]));
      case 'playlist':
        run(() => editPlaylist(song));
      case 'album':
        navigate(LibraryView.albums, song.album);
      default:
        navigate(LibraryView.artists, action.substring(7));
    }
  }

  Future<void> deleteTrack(Song song) async {
    final files = [
      'аудио',
      if (song.video != null) 'видео',
      if (song.cover != null) 'обложка',
      if (lyricsFile(song).existsSync()) 'текст песни',
      'данные трека',
    ];
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        scrollable: true,
        title: const Text('Удалить трек с устройства?'),
        content: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              [if (song.artist.isNotEmpty) song.artist, song.title].join(' — '),
              style: Theme.of(ctx).textTheme.titleMedium,
            ),
            const SizedBox(height: 12),
            Text(
              'Будут удалены: ${files.join(', ')}. Отменить удаление нельзя.',
            ),
            if (a.playlists.values.any((ids) => ids.contains(song.id)))
              const Text(
                'Трек также исчезнет из локальных плейлистов и избранного.',
              ),
            const SizedBox(height: 12),
            Text(
              a.remote.containsKey(song.id)
                  ? 'В домашнем архиве трек сохранится. Его можно будет скачать снова.'
                  : 'Исходный файл и копии на других устройствах сохранятся.',
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Отмена'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: Theme.of(ctx).colorScheme.error,
              foregroundColor: Theme.of(ctx).colorScheme.onError,
            ),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Удалить'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted || _quitting) return;
    if (downloads.active) {
      throw const FormatException('Дождитесь завершения загрузок.');
    }
    setState(() => _deleting = true);
    try {
      await deck.removeFromQueue(song.id);
      await a.deleteLocal(song);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Трек удалён с устройства')),
        );
      }
    } on FileSystemException {
      throw const FormatException(
        'Не удалось завершить удаление. Проверьте доступ к папке библиотеки.',
      );
    } finally {
      _deleting = false;
    }
  }

  Future<void> toggle(String name, Song song) async {
    await a.toggle(name, song);
    await a.syncPlaylists();
  }

  Future<void> downloadCollection(List<Song> songs, String label) async {
    final missing = songs
        .map((s) => a.remote[s.id] ?? s)
        .where((s) => s.needsTransfer(a.local[s.id]))
        .toList();
    if (missing.isEmpty) {
      return;
    }
    final extraOnly = missing.where((s) => a.local.containsKey(s.id)).length;
    final yes = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Скачать «$label»?'),
        content: Text(
          'Будет скачано треков: ${missing.length - extraOnly}. '
          '${extraOnly > 0 ? 'Догрузить видео или обновить обложку: $extraOnly. ' : ''}'
          'Учитываются текущие фильтры и поиск. Локальная музыка останется на устройстве.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Отмена'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Скачать'),
          ),
        ],
      ),
    );
    if (yes != true || !mounted) {
      return;
    }
    downloads.enqueue(label, TransferCatalog(missing));
    await showDownloads(context, downloads);
  }

  Future<void> browseArchive() async {
    if (!_downloading) await a.sync();
    if (!mounted) return;
    final selected = await pickTransfer(
      context,
      'Домашний архив',
      TransferCatalog(a.remote.values, playlists: a.playlists),
      a,
      TransferMode.archive,
    );
    if (!mounted || selected == null) return;
    downloads.enqueue('Домашний архив', selected);
    await showDownloads(context, downloads);
  }

  Future<void> editArtists(Song song) async {
    var text = song.artists.join('\n');
    final result = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Исполнители'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(song.title),
              const SizedBox(height: 12),
              TextFormField(
                initialValue: text,
                onChanged: (value) => text = value,
                minLines: 3,
                maxLines: 8,
                decoration: const InputDecoration(
                  border: OutlineInputBorder(),
                  labelText: 'По одному на строку',
                ),
              ),
              const SizedBox(height: 12),
              const Text(
                'При синхронизации имена обновятся в архиве. Аудиофайл останется без изменений.',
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
            onPressed: () => Navigator.pop(ctx, text),
            child: const Text('Сохранить'),
          ),
        ],
      ),
    );
    if (result != null) {
      await a.editArtists(song, result.split('\n'));
    }
  }

  String? playlist;
  Future<void> editPlaylist(Song song) async {
    final name = await showDialog<String>(
      context: context,
      builder: (ctx) {
        var text = '';
        return AlertDialog(
          title: const Text('Плейлисты'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final entry in a.playlists.entries)
                  ListTile(
                    title: Text(entry.key),
                    trailing: Icon(
                      entry.value.contains(song.id)
                          ? Icons.remove_circle_outline
                          : Icons.add_circle_outline,
                    ),
                    onTap: () => Navigator.pop(ctx, entry.key),
                  ),
                if (a.playlists.isNotEmpty) const SizedBox(height: 16),
                const Align(
                  alignment: Alignment.centerLeft,
                  child: Text('Новый плейлист'),
                ),
                const SizedBox(height: 8),
                TextField(
                  decoration: const InputDecoration(hintText: 'Название'),
                  onChanged: (v) => text = v.trim(),
                ),
              ],
            ),
          ),
          actions: [
            FilledButton(
              onPressed: () {
                if (text.isNotEmpty && !a.playlists.containsKey(text)) {
                  Navigator.pop(ctx, text);
                }
              },
              child: const Text('Создать'),
            ),
          ],
        );
      },
    );
    if (name == null) {
      return;
    }
    await toggle(name, song);
  }

  @override
  void initState() {
    super.initState();
    FocusManager.instance.addEarlyKeyEventHandler(_escape);
    downloads.addListener(_downloadChanged);
    unawaited(widget.tray?.start(_prepareExit));
    deck.addListener(() => setState(() {}));
    run(() async {
      await a.load();
      if (mounted) {
        deck.loadPreferences(a.dir);
      }
      if (!mounted || !Platform.isAndroid) {
        return;
      }
      await initializeAndroid(deck);
      background = await restoreWorker(a);
      if (background) {
        address.text = a.server!.origin;
        keyField.text = a.token;
        await a.sync();
      }
    });
    timer = Timer.periodic(const Duration(minutes: 1), (_) {
      if (a.server != null &&
          !busy &&
          !downloads.active &&
          (!Platform.isAndroid ||
              WidgetsBinding.instance.lifecycleState ==
                  AppLifecycleState.resumed)) {
        run(a.sync);
      }
    });
  }

  Future<bool> _prepareExit() async {
    if (_deleting) {
      error('Дождитесь завершения удаления трека.');
      return false;
    }
    if (_moving) {
      error('Завершите или отмените перенос библиотеки перед выходом.');
      return false;
    }
    _quitting = true;
    timer.cancel();
    for (final batch in downloads.batches.where((b) => !b.finished)) {
      downloads.cancel(batch);
    }
    await downloads.idle.timeout(const Duration(seconds: 5), onTimeout: () {});
    deck.volume.save();
    return true;
  }

  KeyEventResult _escape(KeyEvent event) {
    if (event.logicalKey != LogicalKeyboardKey.escape || !mounted) {
      return KeyEventResult.ignored;
    }
    final navigator = Navigator.of(context);
    if (!navigator.canPop()) return KeyEventResult.ignored;
    // Even a non-dismissible barrier (settings) should respond to Esc.
    // maybePop still respects PopScope during a library move.
    if (event is KeyDownEvent) unawaited(navigator.maybePop());
    return KeyEventResult.handled;
  }

  void error(String message) => ScaffoldMessenger.of(
    context,
  ).showSnackBar(SnackBar(content: Text(message)));
  Future<void> run(Future<void> Function() action) async {
    if (busy) {
      return;
    }
    setState(() => busy = true);
    try {
      await action();
      if (mounted && _syncPending && !downloads.active) {
        _syncPending = false;
        await a.sync();
      }
    } on FormatException catch (e) {
      if (mounted) error(e.message);
    } catch (e) {
      if (mounted) {
        error('$e');
      }
    } finally {
      if (mounted) {
        deck.refresh(a.local);
        setState(() {
          busy = false;
          if (section != Section.likes && !a.playlists.containsKey(playlist)) {
            playlist = null;
          }
        });
      }
    }
  }

  @override
  void dispose() {
    FocusManager.instance.removeEarlyKeyEventHandler(_escape);
    unawaited(widget.tray?.close());
    timer.cancel();
    downloads.dispose();
    hub.dispose();
    a.http.close(force: true);
    deck.dispose();
    address.dispose();
    search.dispose();
    keyField.dispose();
    super.dispose();
  }

  Future<void> pick() async {
    final list = await showDialog<String>(
      context: context,
      builder: (_) => ImportDialog(downloads),
    );
    if (list == null || !mounted) {
      return;
    }
    if (list.isEmpty) {
      final files = await FilePicker.pickFiles(type: FileType.audio);
      if (!mounted) return;
      final entries = [
        for (final f in files)
          if (f.path != null)
            ImportEntry(
              LinkedTrack(f.name, []),
              file: File(f.path!),
              filename: f.name,
            ),
      ];
      if (entries.isEmpty) return;
      downloads.enqueueImport('Файлы с устройства', entries);
    }
    await showDownloads(context, downloads);
    if (mounted && a.playlists.containsKey(list)) openList(list);
  }

  Future<void> settings() async {
    await showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => StorageSettings(
        widget.storage,
        a,
        deck.clearQueue,
        onMoving: (moving) => _moving = moving,
      ),
    );
  }

  Future<void> connect([String? discovered, String? inviteKey]) async {
    if (downloads.active) {
      throw const FormatException(
        'Дождитесь окончания загрузок или отмените их перед сменой архива.',
      );
    }
    var enableWorker = background;
    final form = GlobalKey<FormState>();
    bool reveal = false;
    final labelStyle = Theme.of(context).textTheme.labelLarge;
    address.text = discovered ?? a.server?.origin ?? 'http://127.0.0.1:48200';
    keyField.text = inviteKey ?? (discovered == null ? a.token : '');
    final yes = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, update) => AlertDialog(
          insetPadding: const EdgeInsets.symmetric(
            horizontal: 16,
            vertical: 20,
          ),
          titlePadding: const EdgeInsets.fromLTRB(24, 24, 24, 0),
          contentPadding: const EdgeInsets.fromLTRB(24, 20, 24, 8),
          title: const Text('Домашний архив'),
          content: SizedBox(
            width: 420,
            child: SingleChildScrollView(
              child: Form(
                key: form,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (discovered != null) ...[
                      const Text('Проверьте адрес архива перед подключением.'),
                      const SizedBox(height: 16),
                    ],
                    if (Platform.isAndroid) ...[
                      OutlinedButton.icon(
                        onPressed: () async {
                          final code = await scanCode(ctx);
                          if (code == null || !ctx.mounted) {
                            return;
                          }
                          try {
                            final invite = archiveInvite(code);
                            address.text = invite.origin;
                            keyField.text = invite.key;
                          } on FormatException {
                            await showDialog<void>(
                              context: ctx,
                              builder: (alert) => AlertDialog(
                                title: const Text('Нужен QR-код архива'),
                                content: const Text(
                                  'Создайте код на сервере командой musicbox-server --pair phone --qr.',
                                ),
                                actions: [
                                  TextButton(
                                    onPressed: () => Navigator.pop(alert),
                                    child: const Text('Закрыть'),
                                  ),
                                ],
                              ),
                            );
                          }
                        },
                        icon: const Icon(Icons.qr_code_scanner),
                        label: const Text('Сканировать QR архива'),
                      ),
                      const SizedBox(height: 16),
                    ],
                    Text('Адрес сервера', style: labelStyle),
                    const SizedBox(height: 8),
                    TextFormField(
                      controller: address,
                      onChanged: (_) => keyField.clear(),
                      keyboardType: TextInputType.url,
                      textInputAction: TextInputAction.next,
                      autocorrect: false,
                      enableSuggestions: false,
                      validator: (value) {
                        final url = Uri.tryParse(value!.trim());
                        if (url == null ||
                            url.host.isEmpty ||
                            url.userInfo.isNotEmpty ||
                            url.hasQuery ||
                            url.hasFragment ||
                            !['', '/'].contains(url.path) ||
                            url.port < 1 ||
                            url.port > 65535 ||
                            !(url.scheme == 'https' ||
                                url.scheme == 'http' &&
                                    ['127.0.0.1', '::1'].contains(url.host))) {
                          return 'Укажите HTTPS-адрес без пути, например https://music.example.org';
                        }
                        return null;
                      },
                      decoration: const InputDecoration(
                        hintText: 'https://music.example.org',
                        errorMaxLines: 4,
                      ),
                    ),
                    const SizedBox(height: 18),
                    Text('Ключ архива', style: labelStyle),
                    const SizedBox(height: 8),
                    TextFormField(
                      controller: keyField,
                      obscureText: !reveal,
                      autocorrect: false,
                      enableSuggestions: false,
                      validator: (value) =>
                          value!.trim().isEmpty ? 'Введите ключ архива' : null,
                      decoration: InputDecoration(
                        hintText: 'Вставьте ключ',
                        suffixIcon: IconButton(
                          tooltip: reveal ? 'Скрыть ключ' : 'Показать ключ',
                          onPressed: () => update(() => reveal = !reveal),
                          icon: Icon(
                            reveal
                                ? Icons.visibility_off_outlined
                                : Icons.visibility_outlined,
                            size: 20,
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(height: 18),
                    Text(
                      'В архив отправятся все локальные треки, обложки, видео, теги, плейлисты и избранное.${enableWorker ? '' : ' Ключ хранится до выхода.'}',
                      style: Theme.of(
                        ctx,
                      ).textTheme.bodySmall?.copyWith(height: 1.5),
                    ),
                    if (Platform.isAndroid) ...[
                      const SizedBox(height: 12),
                      SwitchListTile(
                        contentPadding: EdgeInsets.zero,
                        title: const Text('Фоновая отправка'),
                        subtitle: const Text(
                          'Сохранить ключ в защищённом хранилище. Отправлять музыку, обложки и видео через сеть без тарификации.',
                        ),
                        value: enableWorker,
                        onChanged: (v) => update(() => enableWorker = v),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
          actions: [
            if (a.server != null)
              TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('Отключить'),
              )
            else
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text('Отмена'),
              ),
            FilledButton(
              onPressed: () {
                if (form.currentState!.validate()) {
                  Navigator.pop(ctx, true);
                }
              },
              child: const Text('Подключить'),
            ),
          ],
        ),
      ),
    );
    if (yes == null) {
      return;
    }
    if (background) {
      await configureWorker(a, false);
      background = false;
    }
    a.remote.clear();
    a.server = null;
    a.token = '';
    if (yes) {
      final candidate = Uri.parse(address.text.trim());
      if (!candidate.hasAuthority ||
          candidate.userInfo.isNotEmpty ||
          keyField.text.trim().isEmpty) {
        throw const FormatException('Проверьте адрес и ключ архива');
      }
      a.server = candidate;
      a.token = keyField.text.trim();
      try {
        await a.sync();
        if (enableWorker) {
          await configureWorker(a, true);
          background = true;
        }
      } catch (_) {
        a.remote.clear();
        a.server = null;
        a.token = '';
        rethrow;
      }
    } else {
      keyField.clear();
    }
  }

  Future<void> receiveInvite() async {
    final code = await readInvite(context, 'Принять по сети', 'musicbox');
    if (code == null || !mounted) return;
    switch (Uri.tryParse(code)?.scheme) {
      case 'musicbox':
        await browseSource(context, downloads, () => Peer(code));
      case 'musicbox-pair':
        final device = await pairDevice(context, hub, code);
        if (device != null && mounted) {
          selectSection(Section.devices);
          await browseSource(
            context,
            downloads,
            () => hub.connect(device.id),
            device: device,
          );
        }
      case 'musicbox-archive':
        final invite = archiveInvite(code);
        await connect(invite.origin, invite.key);
      default:
        throw const FormatException(
          'Нужен QR-код MusicBox для передачи, сопряжения или подключения архива.',
        );
    }
  }

  Widget sharingMenu() => PopupMenuButton<String>(
    tooltip: 'Обмен по сети',
    icon: const Icon(Icons.swap_horiz),
    enabled: !busy,
    itemBuilder: (_) => [
      const PopupMenuItem(value: 'queue', child: Text('Загрузки')),
      const PopupMenuItem(value: 'receive', child: Text('Принять по сети')),
      const PopupMenuItem(value: 'choose', child: Text('Отправить по сети')),
      if (a.server != null)
        const PopupMenuItem(value: 'archive', child: Text('Скачать из архива')),
      if (section != Section.devices)
        const PopupMenuItem(
          value: 'devices',
          child: Text('Сопряжённые устройства'),
        ),
      if (a.playlists.containsKey(playlist))
        const PopupMenuItem(value: 'send', child: Text('Отправить плейлист')),
    ],
    onSelected: (value) {
      if (value == 'receive') {
        run(receiveInvite);
      } else if (value == 'queue') {
        run(() => showDownloads(context, downloads));
      } else if (value == 'choose') {
        run(() => chooseShare(context, a));
      } else if (value == 'archive') {
        run(browseArchive);
      } else if (value == 'devices') {
        selectSection(Section.devices);
      } else {
        final ids = a.playlists[playlist]!;
        final list = ids.map((id) => a.local[id]).whereType<Song>().toList();
        run(
          () => offer(
            context,
            list.length == ids.length ? list : [],
            playlist: playlist,
          ),
        );
      }
    },
  );

  @override
  Widget build(BuildContext context) {
    final screen = MediaQuery.sizeOf(context);
    final wide = screen.width >= 980 && screen.height >= 540;
    final canDock = widget.storage != null && screen.width >= 760;
    final showLyrics = canDock && _lyricsVisible && deck.current != null;
    final lyricsWidth = showLyrics
        ? (screen.width * .275).clamp(300.0, 440.0)
        : 0.0;
    final compact =
        screen.width - (wide ? LibraryRail.width : 0) - lyricsWidth < 540;
    final typing = MediaQuery.viewInsetsOf(context).bottom > 0;
    final locked = busy || _downloading;
    final catalog = {if (!offline) ...a.remote, ...a.local};
    final collection = playlist == null
        ? (catalog.values.toList()..sort((x, y) => x.title.compareTo(y.title)))
        : (a.playlists[playlist] ?? const <String>{})
              .map((id) => catalog[id])
              .whereType<Song>()
              .toList();
    final groups = groupSongs(collection, view);
    final selected = groups[selectedGroup];
    final browse = view != LibraryView.tracks && selected == null;
    final filtered =
        groups.values
            .where((g) => g.label.toLowerCase().contains(query))
            .toList()
          ..sort(
            (a, b) => a.label.toLowerCase().compareTo(b.label.toLowerCase()),
          );
    final songs = (selected?.tracks ?? collection)
        .where(
          (s) =>
              '${s.title} ${s.artist} ${s.album} ${s.tags.map((t) => '#$t').join(' ')}'
                  .toLowerCase()
                  .contains(query),
        )
        .toList();
    final groupTitle = selected?.label ?? playlist;
    final canDownload =
        !offline &&
        !browse &&
        groupTitle != null &&
        songs.any(
          (s) => s.file == null || a.remote[s.id]?.needsTransfer(s) == true,
        );
    final empty = a.local.isEmpty && a.remote.isEmpty;
    // Keep the selected group and its tracks visible above the bottom player.
    // Back returns to the full set of library filters.
    final short =
        deck.current != null && MediaQuery.sizeOf(context).height < 580;
    final filters = !typing && !(short && selected != null);
    final library = Column(
      children: [
        if (!short) const SizedBox(height: 8),
        if (filters)
          Row(
            children: [
              Expanded(
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Row(
                      children: [
                        for (final tab in LibraryView.values)
                          Padding(
                            padding: const EdgeInsets.only(right: 8),
                            child: ChoiceChip(
                              label: Text(tab.title),
                              visualDensity: compact
                                  ? VisualDensity.compact
                                  : VisualDensity.standard,
                              labelPadding: compact
                                  ? const EdgeInsets.symmetric(horizontal: 3)
                                  : null,
                              selected: view == tab,
                              showCheckmark: false,
                              onSelected: (_) => navigate(tab),
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
              ),
              if (!compact)
                FilledButton.icon(
                  onPressed: busy ? null : () => run(pick),
                  icon: const Icon(Icons.add),
                  label: const Text('Импорт'),
                ),
            ],
          ),
        if (filters) SizedBox(height: short ? 4 : 12),
        if (!typing && selected != null) ...[
          ListTile(
            leading: const Icon(Icons.arrow_back),
            title: Text(
              selected.label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            onTap: () => navigate(view),
            trailing: canDownload
                ? IconButton(
                    tooltip: 'Скачать подборку',
                    onPressed: busy
                        ? null
                        : () => run(
                            () => downloadCollection(songs, selected.label),
                          ),
                    icon: const Icon(Icons.download_for_offline_outlined),
                  )
                : null,
          ),
          SizedBox(height: short ? 4 : 10),
        ],
        TextField(
          controller: search,
          onChanged: (v) => setState(() => query = v.toLowerCase()),
          decoration: InputDecoration(
            prefixIcon: const Icon(Icons.search),
            hintText: browse ? view.hint : LibraryView.tracks.hint,
            suffixIcon: query.isEmpty
                ? null
                : IconButton(
                    tooltip: 'Очистить',
                    onPressed: () => setState(() {
                      search.clear();
                      query = '';
                    }),
                    icon: const Icon(Icons.close),
                  ),
          ),
        ),
        if (filters) ...[
          SizedBox(height: short ? 2 : 8),
          Row(
            children: [
              FilterChip(
                showCheckmark: false,
                label: Text(
                  compact ? 'Локально' : 'Локально · ${a.local.length}',
                ),
                selected: offline,
                onSelected: (v) => setState(() => offline = v),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: DropdownButton<String>(
                  borderRadius: BorderRadius.circular(14),
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  underline: const SizedBox.shrink(),
                  isExpanded: true,
                  value:
                      a.playlists.containsKey(playlist) ||
                          section == Section.likes
                      ? playlist
                      : '',
                  onChanged: openList,
                  items: [
                    const DropdownMenuItem(value: '', child: Text('Все треки')),
                    for (final name in {Archive.favorites, ...a.playlists.keys})
                      DropdownMenuItem(
                        value: name,
                        child: Text(name, overflow: TextOverflow.ellipsis),
                      ),
                  ],
                ),
              ),
              if (selected == null && canDownload)
                IconButton(
                  tooltip: 'Скачать плейлист',
                  onPressed: busy
                      ? null
                      : () => run(() => downloadCollection(songs, groupTitle)),
                  icon: const Icon(Icons.download_for_offline_outlined),
                ),
            ],
          ),
          SizedBox(height: short ? 2 : 8),
        ],
        Expanded(
          child: empty && section == Section.library && query.isEmpty
              ? LibraryWelcome(
                  pick: busy ? null : () => run(pick),
                  connect: locked ? null : () => run(connect),
                )
              : browse && filtered.isNotEmpty
              ? GroupBrowser(
                  filtered,
                  (name) => navigate(view, name),
                  key: ValueKey(view),
                )
              : browse || songs.isEmpty
              ? Center(
                  child: Text(
                    query.isEmpty && section == Section.likes
                        ? 'Нажмите на сердце рядом с треком'
                        : 'Ничего не найдено',
                  ),
                )
              : ListView.separated(
                  separatorBuilder: (_, _) => const SizedBox(height: 4),
                  padding: const EdgeInsets.only(bottom: 12),
                  itemCount: songs.length,
                  itemBuilder: (_, i) {
                    final s = songs[i], here = s.file != null;
                    return TrackRow(
                      s,
                      index: i + 1,
                      active: deck.current?.id == s.id,
                      favorite: a.isFavorite(s),
                      busy: locked,
                      canDownload: !busy,
                      onDownloadExtras:
                          !offline &&
                              here &&
                              a.remote[s.id]?.needsTransfer(s) == true
                          ? () => run(() => downloadCollection([s], s.title))
                          : null,
                      onTag: (tag) => navigate(LibraryView.tags, tag),
                      onAction: (action) => trackAction(s, action),
                      onFavorite: () => run(() => toggle(Archive.favorites, s)),
                      onTap: _deleting
                          ? () {}
                          : here
                          ? () => deck.start(s, songs)
                          : () {
                              downloads.enqueue(s.title, TransferCatalog([s]));
                              run(() => showDownloads(context, downloads));
                            },
                    );
                  },
                ),
        ),
      ],
    );
    final lists = section == Section.lists && playlist == null;
    final names = a.playlists.keys
        .where((name) => name != Archive.favorites)
        .toList();
    final page = section == Section.settings
        ? SettingsPage(
            archive: a,
            deck: deck,
            desktop: widget.storage != null,
            busy: busy,
            downloading: _downloading,
            background: background,
            storage: () => run(settings),
            connect: () => run(connect),
            devices: () => selectSection(Section.devices),
            downloads: () => run(() => showDownloads(context, downloads)),
          )
        : section == Section.devices
        ? DevicesPage(
            hub: hub,
            queue: downloads,
            onArchive: () => run(browseArchive),
            run: run,
            busy: busy,
            archiveSettings: (url) => run(() => connect(url)),
            onReceive: () => run(receiveInvite),
            background: background,
          )
        : lists
        ? names.isEmpty
              ? const Center(child: Text('Создайте плейлист в меню трека'))
              : ListView.separated(
                  padding: const EdgeInsets.symmetric(vertical: 12),
                  separatorBuilder: (_, _) => const SizedBox(height: 14),
                  itemCount: names.length,
                  itemBuilder: (_, i) {
                    final name = names[i];
                    return Card(
                      child: ListTile(
                        contentPadding: const EdgeInsets.symmetric(
                          horizontal: 20,
                          vertical: 10,
                        ),
                        leading: const Icon(Icons.queue_music),
                        title: Text(name),
                        subtitle: Text('Треков: ${a.playlists[name]!.length}'),
                        trailing: const Icon(Icons.chevron_right),
                        onTap: () => openList(name),
                      ),
                    );
                  },
                )
        : library;
    return Scaffold(
      bottomNavigationBar: typing || (wide && deck.current == null)
          ? null
          : Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (deck.current != null)
                  SafeArea(
                    top: false,
                    bottom: wide,
                    child: PlayerBar(
                      deck,
                      onLyrics: canDock ? _toggleLyrics : null,
                      lyricsVisible: showLyrics,
                    ),
                  ),
                if (!wide)
                  NavigationBar(
                    selectedIndex: section.index,
                    onDestinationSelected: (index) =>
                        selectSection(Section.values[index]),
                    labelBehavior:
                        NavigationDestinationLabelBehavior.alwaysShow,
                    labelTextStyle: compact
                        ? WidgetStatePropertyAll(
                            TextStyle(
                              fontSize: MediaQuery.sizeOf(context).width < 370
                                  ? 10
                                  : 11,
                              letterSpacing: -.3,
                            ),
                          )
                        : null,
                    destinations: [
                      for (final item in Section.values)
                        NavigationDestination(
                          icon: Icon(item.icon),
                          label: item == Section.library
                              ? 'Музыка'
                              : item.label,
                        ),
                    ],
                  ),
              ],
            ),
      body: SafeArea(
        child: Row(
          children: [
            if (wide)
              LibraryRail(section, selectSection, a, openList, playlist),
            Expanded(
              child: Padding(
                padding: EdgeInsets.symmetric(horizontal: compact ? 14 : 26),
                child: Column(
                  children: [
                    if (!typing)
                      SizedBox(
                        height: short
                            ? 50
                            : compact
                            ? 58
                            : 80,
                        child: Row(
                          children: [
                            Expanded(
                              child: wide
                                  ? Text(
                                      playlist ?? section.label,
                                      style: Theme.of(
                                        context,
                                      ).textTheme.headlineMedium,
                                      overflow: TextOverflow.ellipsis,
                                    )
                                  : const Align(
                                      alignment: Alignment.centerLeft,
                                      child: FittedBox(child: Brand()),
                                    ),
                            ),
                            if ((compact || !filters) &&
                                section != Section.settings &&
                                section != Section.devices)
                              IconButton(
                                tooltip: 'Импорт',
                                onPressed: busy ? null : () => run(pick),
                                icon: const Icon(Icons.add),
                              ),
                            DownloadIndicator(
                              downloads,
                              busy
                                  ? null
                                  : () => run(
                                      () => showDownloads(context, downloads),
                                    ),
                            ),
                            sharingMenu(),
                            if (a.server != null)
                              IconButton(
                                tooltip: 'Синхронизировать',
                                onPressed: locked ? null : () => run(a.sync),
                                icon: const Icon(Icons.sync),
                              ),
                            IconButton(
                              tooltip: 'Домашний архив',
                              onPressed: locked ? null : () => run(connect),
                              icon: Icon(
                                a.server == null
                                    ? Icons.dns_outlined
                                    : Icons.dns,
                                color: a.server == null ? null : mint,
                              ),
                            ),
                          ],
                        ),
                      ),
                    if (busy && ModalRoute.isCurrentOf(context) != false)
                      const LinearProgressIndicator(),
                    Expanded(child: page),
                  ],
                ),
              ),
            ),
            if (showLyrics)
              SizedBox(
                width: lyricsWidth,
                child: LyricsPanel(deck, onHide: _toggleLyrics),
              ),
          ],
        ),
      ),
    );
  }
}
