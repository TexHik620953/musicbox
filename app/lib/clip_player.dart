import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:media_kit/media_kit.dart';
import 'package:video_player/video_player.dart';
import 'media_runtime.dart';

/// Keep the audio player as the only clock and the only source of sound.
class ClipPlayer extends StatefulWidget {
  final File file;
  final Player player;
  final VoidCallback toggle;
  final bool docked;
  final Stream<Uint8List> Function(File, int)? frameSource;
  const ClipPlayer(
    this.file,
    this.player,
    this.toggle, {
    super.key,
    required this.docked,
    this.frameSource,
  });

  @override
  State<ClipPlayer> createState() => _ClipPlayerState();
}

class _ClipPlayerState extends State<ClipPlayer> with WidgetsBindingObserver {
  bool collapsed = false;
  bool hidden = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    didChangeAppLifecycleState(
      WidgetsBinding.instance.lifecycleState ?? AppLifecycleState.resumed,
    );
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final hide =
        state == AppLifecycleState.hidden ||
        state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached;
    if (hidden != hide) setState(() => hidden = hide);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (collapsed) {
      return TextButton.icon(
        onPressed: () => setState(() => collapsed = false),
        icon: const Icon(Icons.movie_outlined, size: 18),
        label: const Text('Показать видео'),
      );
    }
    if (hidden ||
        !TickerMode.valuesOf(context).enabled ||
        ModalRoute.isCurrentOf(context) == false) {
      return const SizedBox.shrink();
    }
    final tabs = widget.docked ? null : DefaultTabController.maybeOf(context);
    if (tabs == null) return _video();
    return ListenableBuilder(
      listenable: tabs,
      builder: (_, _) => tabs.index == 1 ? _video() : const SizedBox.shrink(),
    );
  }

  Widget _video() => Padding(
    padding: const EdgeInsets.fromLTRB(12, 4, 12, 8),
    child: AspectRatio(
      aspectRatio: 16 / 9,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(12),
        child: ColoredBox(
          color: Colors.black,
          child: Stack(
            fit: StackFit.expand,
            children: [
              RepaintBoundary(child: _Picture(widget)),
              Semantics(
                label: 'Видео',
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: widget.toggle,
                ),
              ),
              Align(
                alignment: Alignment.bottomLeft,
                child: StreamBuilder(
                  stream: widget.player.stream.playing,
                  initialData: widget.player.state.playing,
                  builder: (_, state) => _button(
                    state.data == true ? Icons.pause : Icons.play_arrow,
                    state.data == true ? 'Приостановить' : 'Воспроизвести',
                    widget.toggle,
                  ),
                ),
              ),
              Positioned(
                bottom: 8,
                left: 52,
                right: 12,
                child: StreamBuilder(
                  stream: widget.player.stream.position,
                  initialData: widget.player.state.position,
                  builder: (context, state) {
                    final duration =
                        widget.player.state.duration.inMilliseconds;
                    if (duration <= 0) return const SizedBox.shrink();
                    final value = (state.data?.inMilliseconds ?? 0) / duration;
                    return LayoutBuilder(
                      builder: (_, bounds) => GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTapUp: (event) {
                          final fraction =
                              (event.localPosition.dx / bounds.maxWidth).clamp(
                                0,
                                1,
                              );
                          widget.player.seek(
                            Duration(
                              milliseconds: (duration * fraction).round(),
                            ),
                          );
                        },
                        child: Padding(
                          padding: const EdgeInsets.symmetric(vertical: 12),
                          child: LinearProgressIndicator(
                            value: value.clamp(0, 1),
                            minHeight: 3,
                            backgroundColor: Colors.white30,
                            color: Colors.white,
                            borderRadius: BorderRadius.circular(4),
                          ),
                        ),
                      ),
                    );
                  },
                ),
              ),
              Align(
                alignment: Alignment.topRight,
                child: _button(
                  Icons.keyboard_arrow_down,
                  'Скрыть видео',
                  () => setState(() => collapsed = true),
                ),
              ),
            ],
          ),
        ),
      ),
    ),
  );

  Widget _button(IconData icon, String label, VoidCallback action) => Padding(
    padding: const EdgeInsets.all(4),
    child: IconButton.filled(
      tooltip: label,
      style: IconButton.styleFrom(
        backgroundColor: Colors.black54,
        foregroundColor: Colors.white,
      ),
      iconSize: 20,
      icon: Icon(icon),
      onPressed: action,
    ),
  );
}

class _Picture extends StatefulWidget {
  final ClipPlayer clip;
  const _Picture(this.clip);
  @override
  State<_Picture> createState() => _PictureState();
}

class _PictureState extends State<_Picture> {
  final subscriptions = <StreamSubscription<dynamic>>[];
  VideoPlayerController? android;
  bool ready = false, failed = false;
  Player get audio => widget.clip.player;
  bool get running =>
      audio.state.playing && !audio.state.buffering && !audio.state.completed;

  @override
  void initState() {
    super.initState();
    subscriptions.addAll([
      audio.stream.playing.listen((_) => _sync()),
      audio.stream.buffering.listen((_) => _sync()),
      audio.stream.completed.listen((_) => _sync()),
      audio.stream.position.listen((_) => _sync()),
    ]);
    if (Platform.isAndroid) {
      _openAndroid();
    } else {
      anchor = audio.state.position.inMilliseconds;
      _sync();
    }
  }

  Future<void> _openAndroid() async {
    final controller = android = VideoPlayerController.file(
      widget.clip.file,
      videoPlayerOptions: VideoPlayerOptions(mixWithOthers: true),
    );
    try {
      await controller.initialize();
      if (!mounted) return;
      await controller.setVolume(0);
      if (!mounted) return;
      setState(() => ready = true);
      _sync();
    } catch (_) {
      _fail();
    }
  }

  bool syncing = false, pending = false;
  Future<void> _syncAndroid(VideoPlayerController controller) async {
    if (!ready) return;
    if (syncing) {
      pending = true;
      return;
    }
    syncing = true;
    try {
      final drift = (controller.value.position - audio.state.position)
          .inMilliseconds
          .abs();
      if (drift > (running ? 300 : 60)) {
        await controller.seekTo(audio.state.position);
      }
      if (mounted && running != controller.value.isPlaying) {
        await (running ? controller.play() : controller.pause());
      }
    } catch (_) {
      _fail();
    } finally {
      syncing = false;
      if (pending && mounted) {
        pending = false;
        _sync();
      }
    }
  }

  // Desktop mpv only decodes audio. Pull bounded, scaled frames from the
  // bundled FFmpeg; pausing consumption also back-pressures the decoder.
  final elapsed = Stopwatch();
  int anchor = 0, next = 0;
  Timer? timer, seek;
  StreamIterator<Uint8List>? frames;
  bool reading = false, ended = false;
  ui.Image? image;

  void _sync() {
    if (!mounted || failed) return;
    if (android != null) {
      _syncAndroid(android!);
      return;
    }
    final position = audio.state.position.inMilliseconds;
    final jumped =
        (position - anchor - elapsed.elapsedMilliseconds).abs() >
        (running ? 200 : 45);
    anchor = position;
    elapsed.reset();
    if (running) {
      elapsed.start();
      timer ??= Timer.periodic(
        const Duration(milliseconds: 40),
        (_) => _tick(),
      );
    } else {
      elapsed.stop();
      timer?.cancel();
      timer = null;
    }
    if (jumped) {
      _stopFrames();
      ended = false;
      // Coalesce rapid seeks from held arrow keys or the lyrics list.
      seek = Timer(const Duration(milliseconds: 85), () {
        seek = null;
        _tick();
      });
    } else if (!running || frames == null) {
      _tick();
    }
  }

  Future<void> _tick() async {
    if (reading || seek != null || ended || failed || !mounted) return;
    final position = anchor + elapsed.elapsedMilliseconds;
    if (frames != null && position - next > 500) _stopFrames();
    if (frames == null) {
      next = position;
      frames = StreamIterator(
        widget.clip.frameSource?.call(widget.clip.file, position) ??
            clipFrames(MediaRuntime.packaged, widget.clip.file, position),
      );
    }
    if (next > position + 20) return;
    final source = frames!;
    reading = true;
    try {
      while (true) {
        final more = await source.moveNext();
        if (source != frames) return;
        if (!more) {
          ended = true;
          if (image == null) _fail();
          return;
        }
        next += 40;
        if (next >= position - 40) break;
      }
      final result = Completer<ui.Image>();
      ui.decodeImageFromPixels(
        source.current,
        _width,
        _height,
        ui.PixelFormat.rgba8888,
        result.complete,
      );
      final frame = await result.future;
      if (frames != source || !mounted) {
        frame.dispose();
        return;
      }
      final old = image;
      setState(() => image = frame);
      old?.dispose();
    } catch (_) {
      if (frames == source) _fail();
    } finally {
      if (frames == source) reading = false;
    }
  }

  void _stopFrames() {
    seek?.cancel();
    seek = null;
    frames?.cancel();
    frames = null;
    reading = false;
  }

  void _fail() {
    if (!mounted) return;
    timer?.cancel();
    _stopFrames();
    setState(() => failed = true);
  }

  @override
  void dispose() {
    for (final sub in subscriptions) {
      sub.cancel();
    }
    timer?.cancel();
    _stopFrames();
    image?.dispose();
    android?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (failed) return const Center(child: Text('Видео недоступно'));
    if (ready) {
      return Center(
        child: AspectRatio(
          aspectRatio: android!.value.aspectRatio,
          child: VideoPlayer(android!),
        ),
      );
    }
    if (image != null) return RawImage(image: image, fit: BoxFit.contain);
    return const Center(child: CircularProgressIndicator(strokeWidth: 2));
  }
}

const _width = 512, _height = 288;

Stream<Uint8List> clipFrames(
  MediaRuntime runtime,
  File file,
  int startMs,
) async* {
  final process = await runtime.ffmpeg([
    '-nostdin',
    '-v',
    'error',
    '-threads',
    '2',
    '-filter_threads',
    '1',
    '-protocol_whitelist',
    'file',
    '-ss',
    (startMs / 1000).toStringAsFixed(3),
    '-f',
    'matroska',
    '-i',
    file.path,
    '-an',
    '-vf',
    'fps=25,scale=$_width:$_height:force_original_aspect_ratio=decrease,pad=$_width:$_height:(ow-iw)/2:(oh-ih)/2',
    '-threads',
    '1',
    '-pix_fmt',
    'rgba',
    '-f',
    'rawvideo',
    'pipe:1',
  ]);
  final errors = process.stderr.drain<void>();
  try {
    const size = _width * _height * 4;
    var frame = Uint8List(size);
    int offset = 0;
    await for (final chunk in process.stdout) {
      int start = 0;
      while (start < chunk.length) {
        final count = (chunk.length - start).clamp(0, size - offset);
        frame.setRange(offset, offset + count, chunk, start);
        start += count;
        offset += count;
        if (offset == size) {
          yield frame;
          frame = Uint8List(size);
          offset = 0;
        }
      }
    }
    if (await process.exitCode != 0) {
      throw const FormatException('Ошибка видео');
    }
  } finally {
    process.kill(ProcessSignal.sigkill);
    await errors;
  }
}
