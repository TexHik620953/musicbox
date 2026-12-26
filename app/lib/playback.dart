import 'dart:async';
import 'dart:io';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:media_kit/media_kit.dart';
import 'archive.dart';
import 'clip_player.dart';
import 'design.dart';
import 'lyrics.dart';
import 'lyric_search.dart';
import 'public_api.dart';
import 'media_runtime.dart';
import 'volume.dart';

class Playback extends ChangeNotifier {
  final void Function(String) report;
  final Future<Player> Function()? createPlayer;
  final FetchText fetch;
  late final PlayerVolume volume;
  Playback(
    this.report, {
    this.createPlayer,
    this.fetch = publicText,
    File? volumeFile,
  }) {
    volume = PlayerVolume(volumeFile, (level) async {
      await _player?.setVolume(level);
    }, report);
  }
  Player? _player;
  Player get player => _player!;
  Song? current;
  Lyrics? lyrics;
  bool autoLyrics = false;
  Timer? _lookup;
  String? _checked;
  File _preference(Directory dir) => File('${dir.path}/auto-lyrics.enabled');
  void loadPreferences(Directory dir) {
    autoLyrics = _preference(dir).existsSync();
  }

  Future<void> setAutoLyrics(bool enabled, {Directory? library}) async {
    final file = _preference(library ?? current!.file!.parent);
    try {
      if (enabled) {
        await file.create();
      } else if (await file.exists()) {
        await file.delete();
      }
      autoLyrics = enabled;
      _checked = null;
      _scheduleLyrics();
      _update();
    } on FileSystemException {
      report('Не удалось сохранить настройку текстов');
    }
  }

  void _scheduleLyrics() {
    _lookup?.cancel();
    final song = current;
    if (_disposed ||
        !autoLyrics ||
        song == null ||
        lyrics != null ||
        _checked == song.id) {
      return;
    }
    _lookup = Timer(const Duration(milliseconds: 900), () async {
      final duration = player.state.duration;
      final artist = song.artists.firstOrNull ?? '';
      if (duration.inSeconds <= 0 || artist.isEmpty || lyrics != null) {
        return;
      }
      _checked = song.id;
      try {
        if (await lyricsFile(song).exists() ||
            _disposed ||
            !autoLyrics ||
            current?.id != song.id) {
          return;
        }
        final title = lyricTitle(song);
        final text = await matchingLyrics(
          title,
          artist,
          duration,
          fetch: fetch,
        );
        if (text != null &&
            !_disposed &&
            autoLyrics &&
            current?.id == song.id &&
            lyrics == null) {
          await saveLyrics(song, text, automatic: true);
        }
      } on Exception {
        // Offline playback stays silent; manual search shows network errors.
      }
    });
  }

  List<Song> queue = [];
  int index = 0;
  final _byUri = <String, Song>{};
  final _subscriptions = <StreamSubscription<dynamic>>[];
  bool _disposed = false;
  void _update() {
    if (!_disposed) {
      notifyListeners();
    }
  }

  void refresh(Map<String, Song> local) {
    if (current == null) {
      return;
    }
    _byUri.updateAll((_, song) => local[song.id] ?? song);
    queue = queue.map((song) => local[song.id] ?? song).toList();
    current = local[current!.id] ?? current;
    _update();
  }

  Future<void> clearQueue() async {
    _lookup?.cancel();
    _byUri.clear();
    current = null;
    lyrics = null;
    queue = [];
    index = 0;
    _update();
    await _player?.stop();
  }

  Future<void> removeFromQueue(String id) async {
    final position = queue.indexWhere((song) => song.id == id);
    if (position < 0) return;
    if (queue.length == 1) return clearQueue();
    await player.remove(position);
    _byUri.removeWhere((_, song) => song.id == id);
    // Apply the native queue immediately, even if its stream event is pending.
    _changed(player.state.playlist);
  }

  Future<void> start(Song selected, Iterable<Song> visible) async {
    if (_player == null) {
      try {
        MediaKit.ensureInitialized(libmpv: MediaRuntime.packaged.audioEngine);
        _player = createPlayer == null ? Player() : await createPlayer!();
        // MusicBox parses adjacent .lrc files itself. Audio-only libmpv
        // otherwise tries to open them as external subtitles.
        if (player.platform case NativePlayer native) {
          await native.setProperty('sub-auto', 'no');
        }
        await player.setVolume(volume.level.toDouble());
        _subscriptions.addAll([
          player.stream.playlist.listen(_changed),
          player.stream.error.listen(report),
          player.stream.playlistMode.listen((_) => _update()),
          player.stream.shuffle.listen((_) => _update()),
          player.stream.duration.distinct().listen((_) => _scheduleLyrics()),
        ]);
      } catch (e) {
        report(
          Platform.isLinux || Platform.isWindows
              ? 'Не удалось запустить встроенный плеер. Проверьте целостность папки MusicBox и звуковой выход.'
              : 'Ошибка плеера: $e',
        );
        return;
      }
    }
    if (selected.id == current?.id) {
      await toggle();
      return;
    }
    final songs = visible.where((s) => s.file != null).toList();
    final items = songs.map((s) => Media(s.file!.uri.toString())).toList();
    _byUri
      ..clear()
      ..addEntries([
        for (var i = 0; i < items.length; i++) MapEntry(items[i].uri, songs[i]),
      ]);
    await player.open(
      Playlist(items, index: songs.indexWhere((s) => s.id == selected.id)),
    );
  }

  Future<void> toggle() async {
    if (player.state.completed) {
      await player.jump(0);
    } else {
      await player.playOrPause();
    }
  }

  void _changed(Playlist list) async {
    if (list.index < 0 || list.index >= list.medias.length || _disposed) {
      return;
    }
    final resolved = list.medias
        .map((m) => _byUri[m.uri])
        .whereType<Song>()
        .toList();
    if (resolved.length != list.medias.length) {
      return;
    }
    queue = resolved;
    index = list.index;
    final song = queue[index];
    if (song == current) {
      _update();
      return;
    }
    current = song;
    lyrics = null;
    _checked = null;
    _scheduleLyrics();
    _update();
    try {
      final file = lyricsFile(song);
      if (await file.exists()) {
        final parsed = Lyrics.parse(await file.readAsString());
        showSavedLyrics(song, parsed);
      }
    } catch (e) {
      if (!_disposed) {
        report('$e');
      }
    }
  }

  void showSavedLyrics(Song song, Lyrics parsed) {
    if (_disposed || current?.id != song.id || lyrics != null) return;
    lyrics = parsed;
    _update();
  }

  Future<void> saveLyrics(
    Song song,
    String text, {
    bool automatic = false,
  }) async {
    final parsed = await storeLyrics(
      song,
      text,
      ifMissing: automatic
          ? () =>
                !_disposed &&
                autoLyrics &&
                current?.id == song.id &&
                lyrics == null
          : null,
    );
    if (parsed != null && current?.id == song.id) {
      lyrics = parsed;
      _update();
    }
  }

  Future<void> searchLyrics(BuildContext context) async {
    final song = current!;
    final match = await showDialog<LyricMatch>(
      context: context,
      builder: (_) =>
          LyricSearch(song, player.state.duration, replace: lyrics != null),
    );
    if (match == null || _disposed) {
      return;
    }
    try {
      await saveLyrics(song, match.lrc);
    } on Exception catch (e) {
      if (!_disposed) {
        report('$e');
      }
    }
  }

  Future<void> attach() async {
    final song = current!;
    try {
      final files = await FilePicker.pickFiles(
        type: FileType.custom,
        allowedExtensions: ['lrc'],
      );
      if (files.isEmpty || files.first.path == null) {
        return;
      }
      final text = await File(files.first.path!).readAsString();
      await saveLyrics(song, text);
    } catch (e) {
      if (!_disposed) {
        report('$e');
      }
    }
  }

  @override
  void dispose() {
    _disposed = true;
    volume.dispose();
    _lookup?.cancel();
    for (final sub in _subscriptions) {
      sub.cancel();
    }
    _player?.dispose();
    super.dispose();
  }
}

// A synchronized cover can change without its file path changing. Include
// the content hash in Flutter's image cache key, including resized variants.
class _CoverImage extends FileImage {
  final String? hash;
  const _CoverImage(super.file, this.hash);
  @override
  bool operator ==(Object other) =>
      other is _CoverImage &&
      other.file.path == file.path &&
      other.hash == hash;
  @override
  int get hashCode => Object.hash(file.path, hash);
}

class Cover extends StatelessWidget {
  final Song song;
  final double size;
  const Cover(this.song, {super.key, this.size = 46});
  @override
  Widget build(BuildContext context) {
    final hue = int.parse(song.id.substring(0, 2), radix: 16) * 360 / 256;
    final fallback = DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            HSLColor.fromAHSL(1, hue, .50, .53).toColor(),
            HSLColor.fromAHSL(1, (hue + 65) % 360, .65, .18).toColor(),
          ],
        ),
      ),
      child: Icon(
        Icons.graphic_eq_rounded,
        color: Colors.white,
        size: size * .48,
      ),
    );
    return ClipRRect(
      borderRadius: BorderRadius.circular(size * .12),
      child: SizedBox.square(
        dimension: size,
        child: song.cover == null
            ? fallback
            : Image(
                image: ResizeImage(
                  _CoverImage(
                    song.cover!,
                    song.attachments[Attachment.cover]?.hash,
                  ),
                  width: (size * 2).ceil(),
                ),
                fit: BoxFit.cover,
                errorBuilder: (_, _, _) => fallback,
              ),
      ),
    );
  }
}

String clock(Duration d) =>
    '${d.inMinutes}:${(d.inSeconds % 60).toString().padLeft(2, '0')}';

// The bar and the sheet belong to different routes. Only the foreground
// route handles playback keys, before a focused slider or button consumes them.
class _PlayerKeys extends StatefulWidget {
  final Playback deck;
  final Widget child;
  const _PlayerKeys(this.deck, {required this.child});

  @override
  State<_PlayerKeys> createState() => _PlayerKeysState();
}

class _PlayerKeysState extends State<_PlayerKeys> {
  String? _seekSong;
  Duration? _seekTarget;

  @override
  void initState() {
    super.initState();
    if (Platform.isLinux || Platform.isWindows) {
      FocusManager.instance.addEarlyKeyEventHandler(_handle);
    }
  }

  @override
  void dispose() {
    FocusManager.instance.removeEarlyKeyEventHandler(_handle);
    super.dispose();
  }

  KeyEventResult _handle(KeyEvent event) {
    final deck = widget.deck;
    final keyboard = HardwareKeyboard.instance;
    if (event is KeyUpEvent ||
        deck.current == null ||
        keyboard.isAltPressed ||
        keyboard.isControlPressed ||
        keyboard.isMetaPressed ||
        keyboard.isShiftPressed ||
        ModalRoute.of(context)?.isCurrent != true ||
        FocusManager.instance.primaryFocus?.context
                ?.findAncestorWidgetOfExactType<EditableText>() !=
            null) {
      return KeyEventResult.ignored;
    }
    final key = event.logicalKey;
    switch (key) {
      case LogicalKeyboardKey.space:
        if (event is KeyDownEvent) unawaited(deck.toggle());
      case LogicalKeyboardKey.arrowUp:
      case LogicalKeyboardKey.arrowDown:
        final delta = key == LogicalKeyboardKey.arrowUp ? 5 : -5;
        unawaited(deck.volume.set(deck.volume.level + delta));
      case LogicalKeyboardKey.arrowLeft:
      case LogicalKeyboardKey.arrowRight:
        final state = deck.player.state;
        if (state.duration <= Duration.zero) return KeyEventResult.handled;
        // Native position events can arrive more slowly than keyboard repeats.
        final from = event is KeyRepeatEvent && _seekSong == deck.current!.id
            ? _seekTarget ?? state.position
            : state.position;
        final delta = key == LogicalKeyboardKey.arrowRight ? 5 : -5;
        final target = from + Duration(seconds: delta);
        _seekSong = deck.current!.id;
        _seekTarget = target < Duration.zero
            ? Duration.zero
            : target > state.duration
            ? state.duration
            : target;
        if (_seekTarget != from) unawaited(deck.player.seek(_seekTarget!));
      default:
        return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

class PlayerBar extends StatelessWidget {
  final Playback deck;
  final VoidCallback? onLyrics;
  final bool lyricsVisible;
  const PlayerBar(
    this.deck, {
    super.key,
    this.onLyrics,
    this.lyricsVisible = false,
  });
  void _open(BuildContext context, [int tab = 0]) {
    showModalBottomSheet<void>(
      context: context,
      useSafeArea: true,
      backgroundColor: panel,
      isScrollControlled: true,
      builder: (_) => PlayerSheet(deck, initialTab: tab),
    );
  }

  @override
  Widget build(BuildContext context) => _PlayerKeys(deck, child: _bar(context));

  Widget _bar(BuildContext context) {
    final song = deck.current!, p = deck.player;
    final lyricsButton = IconButton(
      tooltip: onLyrics == null
          ? 'Текст песни'
          : lyricsVisible
          ? 'Скрыть текст песни'
          : 'Показать текст песни',
      onPressed: onLyrics ?? () => _open(context, 1),
      isSelected: lyricsVisible,
      selectedIcon: const Icon(Icons.lyrics_rounded, size: 21, color: mint),
      icon: const Icon(Icons.lyrics_outlined, size: 21),
    );
    final info = InkWell(
      borderRadius: BorderRadius.circular(10),
      onTap: () => _open(context),
      child: Row(
        children: [
          Cover(song),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  song.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontWeight: FontWeight.bold),
                ),
                const SizedBox(height: 3),
                Text(
                  song.artist.isEmpty ? 'Открыть плеер' : song.artist,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ],
            ),
          ),
        ],
      ),
    );
    return Material(
      color: panel,
      child: DecoratedBox(
        decoration: const BoxDecoration(
          border: Border(top: BorderSide(color: Color(0xff30303d))),
        ),
        child: LayoutBuilder(
          builder: (context, bounds) {
            final width = bounds.maxWidth;
            if (width < 840) {
              return Padding(
                padding: const EdgeInsets.fromLTRB(12, 8, 8, 2),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Row(
                      children: [
                        Expanded(child: info),
                        if (width >= 380)
                          IconButton(
                            tooltip: 'Предыдущий трек',
                            onPressed: p.previous,
                            icon: const Icon(Icons.skip_previous_rounded),
                          ),
                        _PlayButton(deck),
                        IconButton(
                          tooltip: 'Следующий трек',
                          onPressed: p.next,
                          icon: const Icon(Icons.skip_next_rounded),
                        ),
                        if (onLyrics != null) lyricsButton,
                        if (width >= 550)
                          SizedBox(
                            width: 180,
                            child: VolumeControl(deck.volume),
                          )
                        else if (width >= 310)
                          VolumeControl(deck.volume, iconOnly: true),
                      ],
                    ),
                    _Timeline(p, key: ValueKey(song.id)),
                  ],
                ),
              );
            }
            final side = (width * .30).clamp(248.0, 420.0);
            return Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
              child: Row(
                children: [
                  SizedBox(width: side, child: info),
                  Expanded(
                    child: Center(
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 640),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            _Transport(deck, compact: true),
                            _Timeline(p, key: ValueKey(song.id)),
                          ],
                        ),
                      ),
                    ),
                  ),
                  SizedBox(
                    width: side,
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.end,
                      children: [
                        if (width >= 980 || onLyrics != null) lyricsButton,
                        IconButton(
                          tooltip: 'Очередь',
                          onPressed: () => _open(context, 2),
                          icon: const Icon(Icons.queue_music_rounded),
                        ),
                        Flexible(
                          child: ConstrainedBox(
                            constraints: const BoxConstraints(maxWidth: 200),
                            child: VolumeControl(deck.volume),
                          ),
                        ),
                        if (width >= 980 || onLyrics == null)
                          IconButton(
                            tooltip: 'Открыть плеер',
                            onPressed: () => _open(context),
                            icon: const Icon(Icons.keyboard_arrow_up_rounded),
                          ),
                      ],
                    ),
                  ),
                ],
              ),
            );
          },
        ),
      ),
    );
  }
}

class _Timeline extends StatefulWidget {
  final Player player;
  const _Timeline(this.player, {super.key});
  @override
  State<_Timeline> createState() => _TimelineState();
}

class _TimelineState extends State<_Timeline> {
  double? preview;
  @override
  Widget build(BuildContext context) {
    final player = widget.player;
    final style = Theme.of(context).textTheme.bodySmall?.copyWith(
      fontSize: 12,
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    return StreamBuilder(
      stream: player.stream.duration,
      initialData: player.state.duration,
      builder: (_, duration) => StreamBuilder(
        stream: player.stream.position,
        initialData: player.state.position,
        builder: (_, position) {
          final end = duration.data ?? Duration.zero;
          final max = end.inMilliseconds.toDouble();
          final value =
              (preview ??
                      (position.data ?? Duration.zero).inMilliseconds
                          .toDouble())
                  .clamp(0.0, max);
          return Row(
            children: [
              Text(clock(Duration(milliseconds: value.round())), style: style),
              Expanded(
                child: Semantics(
                  label: 'Перемотка',
                  child: SliderTheme(
                    data: SliderTheme.of(context).copyWith(
                      trackHeight: 4,
                      thumbShape: const RoundSliderThumbShape(
                        enabledThumbRadius: 6,
                      ),
                      overlayShape: const RoundSliderOverlayShape(
                        overlayRadius: 15,
                      ),
                    ),
                    child: Slider(
                      key: const ValueKey('seek'),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 15,
                      ),
                      max: max,
                      value: value,
                      semanticFormatterCallback: (ms) =>
                          clock(Duration(milliseconds: ms.round())),
                      onChanged: max <= 0
                          ? null
                          : (ms) => setState(() => preview = ms),
                      onChangeEnd: (ms) async {
                        final target = ms.round();
                        try {
                          await player.seek(Duration(milliseconds: target));
                        } finally {
                          if (mounted && preview?.round() == target) {
                            setState(() => preview = null);
                          }
                        }
                      },
                    ),
                  ),
                ),
              ),
              Text(clock(end), style: style),
            ],
          );
        },
      ),
    );
  }
}

class _PlayButton extends StatelessWidget {
  final Playback deck;
  const _PlayButton(this.deck);
  @override
  Widget build(BuildContext context) => StreamBuilder(
    stream: deck.player.stream.playing,
    initialData: deck.player.state.playing,
    builder: (_, v) => IconButton.filled(
      onPressed: deck.toggle,
      tooltip: v.data == true ? 'Пауза' : 'Воспроизвести',
      icon: Icon(
        v.data == true ? Icons.pause_rounded : Icons.play_arrow_rounded,
      ),
    ),
  );
}

class PlayerSheet extends StatelessWidget {
  final Playback deck;
  final int initialTab;
  const PlayerSheet(this.deck, {super.key, this.initialTab = 0});
  @override
  Widget build(BuildContext context) =>
      _PlayerKeys(deck, child: _sheet(context));

  Widget _sheet(BuildContext context) => DefaultTabController(
    length: 3,
    initialIndex: initialTab,
    child: SafeArea(
      child: FractionallySizedBox(
        heightFactor: .94,
        child: ListenableBuilder(
          listenable: deck,
          builder: (context, _) {
            final p = deck.player, s = deck.current!;
            final accent = Theme.of(context).colorScheme.primary;
            return Column(
              children: [
                Row(
                  children: [
                    const Expanded(
                      child: TabBar(
                        labelPadding: EdgeInsets.symmetric(horizontal: 4),
                        tabs: [
                          Tab(text: 'Плеер'),
                          Tab(text: 'Текст'),
                          Tab(text: 'Очередь'),
                        ],
                      ),
                    ),
                    IconButton(
                      tooltip: 'Свернуть плеер',
                      onPressed: () => Navigator.maybePop(context),
                      icon: const Icon(Icons.keyboard_arrow_down_rounded),
                    ),
                  ],
                ),
                Expanded(
                  child: TabBarView(
                    children: [
                      LayoutBuilder(
                        builder: (_, b) => Center(
                          child: AnimatedSwitcher(
                            duration: const Duration(milliseconds: 280),
                            child: DecoratedBox(
                              key: ValueKey(s.id),
                              decoration: BoxDecoration(
                                boxShadow: [
                                  BoxShadow(
                                    color: accent.withValues(alpha: .10),
                                    blurRadius: 55,
                                    spreadRadius: 4,
                                  ),
                                ],
                              ),
                              child: Cover(
                                s,
                                size: b.biggest.shortestSide * .86,
                              ),
                            ),
                          ),
                        ),
                      ),
                      _LyricsContent(deck),
                      ListView.separated(
                        padding: const EdgeInsets.symmetric(vertical: 12),
                        separatorBuilder: (_, _) => const SizedBox(height: 6),
                        itemCount: deck.queue.length,
                        itemBuilder: (_, i) {
                          final song = deck.queue[i];
                          return ListTile(
                            leading: Cover(song),
                            selected: i == deck.index,
                            title: Text(
                              song.title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                            subtitle: Text(
                              song.artist,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                            onTap: () => p.jump(i),
                            trailing: i == deck.index
                                ? const Icon(Icons.graphic_eq)
                                : IconButton(
                                    tooltip: 'Убрать из очереди',
                                    onPressed: () => p.remove(i),
                                    icon: const Icon(Icons.close),
                                  ),
                          );
                        },
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 12),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: Text(
                    s.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.titleLarge,
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  [s.artist, s.album].where((t) => t.isNotEmpty).join(' • '),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 18),
                  child: _Timeline(p, key: ValueKey(s.id)),
                ),
                _Transport(deck),
                Padding(
                  padding: const EdgeInsets.fromLTRB(14, 4, 20, 6),
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 360),
                    child: VolumeControl(deck.volume),
                  ),
                ),
              ],
            );
          },
        ),
      ),
    ),
  );
}

class _Transport extends StatelessWidget {
  final Playback deck;
  final bool compact;
  const _Transport(this.deck, {this.compact = false});
  @override
  Widget build(BuildContext context) {
    final p = deck.player, state = p.state;
    final accent = Theme.of(context).colorScheme.primary;
    return Row(
      mainAxisAlignment: compact
          ? MainAxisAlignment.center
          : MainAxisAlignment.spaceEvenly,
      children: [
        IconButton(
          tooltip: 'Перемешать',
          onPressed: () => p.setShuffle(!state.shuffle),
          icon: Icon(Icons.shuffle, color: state.shuffle ? accent : null),
        ),
        IconButton(
          tooltip: 'Предыдущий трек',
          onPressed: p.previous,
          icon: Icon(Icons.skip_previous_rounded, size: compact ? 26 : 32),
        ),
        _PlayButton(deck),
        IconButton(
          tooltip: 'Следующий трек',
          onPressed: p.next,
          icon: Icon(Icons.skip_next_rounded, size: compact ? 26 : 32),
        ),
        IconButton(
          tooltip: 'Повтор',
          onPressed: () => p.setPlaylistMode(switch (state.playlistMode) {
            PlaylistMode.none => PlaylistMode.loop,
            PlaylistMode.loop => PlaylistMode.single,
            PlaylistMode.single => PlaylistMode.none,
          }),
          icon: Icon(
            state.playlistMode == PlaylistMode.single
                ? Icons.repeat_one
                : Icons.repeat,
            color: state.playlistMode != PlaylistMode.none ? accent : null,
          ),
        ),
      ],
    );
  }
}

class LyricsPanel extends StatefulWidget {
  final Playback deck;
  final VoidCallback onHide;
  const LyricsPanel(this.deck, {super.key, required this.onHide});
  @override
  State<LyricsPanel> createState() => _LyricsPanelState();
}

class _LyricsPanelState extends State<LyricsPanel> {
  bool follow = true;

  @override
  Widget build(BuildContext context) {
    final song = widget.deck.current!;
    final theme = Theme.of(context);
    return Material(
      color: const Color(0xff16161f),
      child: DecoratedBox(
        decoration: BoxDecoration(
          border: Border(
            left: BorderSide(color: theme.colorScheme.outlineVariant),
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 12, 8, 10),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      'Текст песни',
                      style: theme.textTheme.titleMedium,
                    ),
                  ),
                  if (widget.deck.lyrics != null)
                    IconButton(
                      tooltip: follow
                          ? 'Отключить автопрокрутку'
                          : 'Включить автопрокрутку',
                      onPressed: () => setState(() => follow = !follow),
                      icon: Icon(
                        follow
                            ? Icons.sync_rounded
                            : Icons.sync_disabled_rounded,
                        color: follow ? mint : muted,
                        size: 21,
                      ),
                    ),
                  IconButton(
                    tooltip: 'Скрыть панель текста',
                    onPressed: widget.onHide,
                    icon: const Icon(Icons.close_rounded, size: 21),
                  ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 16, 16),
              child: Row(
                children: [
                  Cover(song, size: 40),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          song.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontWeight: FontWeight.w600),
                        ),
                        if (song.artist.isNotEmpty)
                          Text(
                            song.artist,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.bodySmall,
                          ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            const Divider(height: 1),
            Expanded(
              child: _LyricsContent(widget.deck, docked: true, follow: follow),
            ),
          ],
        ),
      ),
    );
  }
}

class _LyricsContent extends StatelessWidget {
  final Playback deck;
  final bool docked, follow;
  const _LyricsContent(this.deck, {this.docked = false, this.follow = true});

  Future<void> _autoSearch(BuildContext context) async {
    final enable = !deck.autoLyrics;
    final yes = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Автопоиск текста'),
        content: const SingleChildScrollView(
          child: Text(
            'Если у трека нет LRC, MusicBox отправит в LRCLIB название и первого исполнителя. При совпадении названия, исполнителя и длительности текст сохранится на устройстве.',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Отмена'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(enable ? 'Включить' : 'Выключить'),
          ),
        ],
      ),
    );
    if (yes == true && context.mounted && deck.current != null) {
      await deck.setAutoLyrics(enable);
    }
  }

  @override
  Widget build(BuildContext context) => Column(
    children: [
      Expanded(
        child: LayoutBuilder(
          builder: (_, constraints) {
            final video = deck.current?.video;
            final height = constraints.maxHeight;
            final showClip = video != null && height >= 96;
            return Column(
              children: [
                if (!showClip || deck.lyrics != null || height >= 200)
                  Expanded(
                    child: deck.lyrics == null
                        ? const Center(
                            child: SingleChildScrollView(
                              padding: EdgeInsets.symmetric(horizontal: 22),
                              child: Text(
                                'Найдите текст в LRCLIB или выберите файл LRC',
                                style: TextStyle(color: muted, height: 1.5),
                                textAlign: TextAlign.center,
                              ),
                            ),
                          )
                        : _Lines(
                            deck,
                            key: ValueKey(deck.lyrics),
                            docked: docked,
                            follow: follow,
                          ),
                  ),
                if (showClip)
                  ConstrainedBox(
                    constraints: BoxConstraints(
                      maxHeight:
                          (height *
                                  (deck.lyrics != null
                                      ? .46
                                      : height >= 200
                                      ? .65
                                      : 1))
                              .clamp(0, 240),
                    ),
                    child: ClipPlayer(
                      video,
                      deck.player,
                      deck.toggle,
                      key: ValueKey(video.path),
                      docked: docked,
                    ),
                  ),
              ],
            );
          },
        ),
      ),
      if (docked) const Divider(height: 1),
      Padding(
        padding: EdgeInsets.symmetric(vertical: docked ? 8 : 0),
        child: Wrap(
          alignment: WrapAlignment.center,
          children: [
            TextButton.icon(
              onPressed: () => deck.searchLyrics(context),
              icon: const Icon(Icons.search),
              label: const Text('LRCLIB'),
            ),
            TextButton.icon(
              onPressed: deck.attach,
              icon: const Icon(Icons.folder_open_rounded),
              label: const Text('LRC'),
            ),
            IconButton(
              tooltip: 'Автопоиск текста',
              icon: Icon(
                Icons.manage_search,
                color: deck.autoLyrics ? mint : null,
              ),
              onPressed: () => _autoSearch(context),
            ),
          ],
        ),
      ),
    ],
  );
}

class _Lines extends StatefulWidget {
  final Playback deck;
  final bool docked, follow;
  const _Lines(
    this.deck, {
    super.key,
    required this.docked,
    required this.follow,
  });
  @override
  State<_Lines> createState() => _LinesState();
}

class _LinesState extends State<_Lines> {
  final controller = ScrollController();
  late final StreamSubscription<int> subscription;
  late final lyrics = widget.deck.lyrics!;
  final _offsets = <double>[0];
  Size? _viewport;
  int index = -1;
  @override
  void initState() {
    super.initState();
    final p = widget.deck.player;
    subscription = p.stream.position
        .map(lyrics.indexAt)
        .distinct()
        .listen(_select);
    index = lyrics.indexAt(p.state.position);
  }

  void _select(int i) {
    setState(() => index = i);
    _scroll();
  }

  @override
  void didUpdateWidget(_Lines oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.follow && !oldWidget.follow) _scroll();
  }

  void _scroll({bool animate = true}) {
    if (!widget.follow || !controller.hasClients || _viewport == null) return;
    final height = controller.position.viewportDimension;
    final center = index < 0
        ? 0.0
        : (_offsets[index] + _offsets[index + 1]) / 2;
    final target = (center - height / 2).clamp(
      0.0,
      (_offsets.last - height).clamp(0.0, double.infinity),
    );
    if (animate) {
      controller.animateTo(
        target,
        duration: const Duration(milliseconds: 260),
        curve: Curves.easeOut,
      );
    } else {
      controller.jumpTo(target);
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _viewport = null;
  }

  // A timestamp can span several visual lines in a narrow panel. Use the
  // same row boundaries for layout and seeking to a line off screen.
  void _measure(Size size, TextStyle style) {
    if (_viewport == size) return;
    if (_viewport?.width != size.width) {
      _offsets.length = 1;
      final painter = TextPainter(
        textDirection: Directionality.of(context),
        textScaler: MediaQuery.textScalerOf(context),
      );
      for (final time in lyrics.times) {
        painter.text = TextSpan(text: lyrics.lines[time], style: style);
        painter.layout(maxWidth: size.width - (widget.docked ? 40 : 0));
        _offsets.add(_offsets.last + painter.height.ceil() + 28);
      }
      painter.dispose();
    }
    _viewport = size;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _scroll(animate: false);
    });
  }

  @override
  void dispose() {
    subscription.cancel();
    controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final style = Theme.of(context).textTheme.bodyMedium!.copyWith(
      fontSize: 17,
      fontWeight: FontWeight.w600,
      height: 1.4,
    );
    return LayoutBuilder(
      builder: (context, bounds) {
        _measure(bounds.biggest, style);
        return ListView.builder(
          controller: controller,
          padding: EdgeInsets.symmetric(horizontal: widget.docked ? 12 : 0),
          itemCount: lyrics.times.length,
          itemExtentBuilder: (i, _) => _offsets[i + 1] - _offsets[i],
          itemBuilder: (context, i) {
            final t = lyrics.times[i];
            return InkWell(
              borderRadius: BorderRadius.circular(12),
              onTap: () => widget.deck.player.seek(
                Duration(milliseconds: t < 0 ? 0 : t),
              ),
              child: Container(
                alignment: widget.docked
                    ? Alignment.centerLeft
                    : Alignment.center,
                padding: widget.docked
                    ? const EdgeInsets.symmetric(horizontal: 8)
                    : null,
                child: Text(
                  lyrics.lines[t]!,
                  textAlign: widget.docked ? TextAlign.start : TextAlign.center,
                  style: style.copyWith(
                    color: i == index
                        ? Theme.of(context).colorScheme.primary
                        : muted,
                  ),
                ),
              ),
            );
          },
        );
      },
    );
  }
}
