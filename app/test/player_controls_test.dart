import 'dart:async';
import 'dart:io';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit/media_kit.dart';
import 'package:musicbox/archive.dart';
import 'package:musicbox/clip_player.dart';
import 'package:musicbox/design.dart';
import 'package:musicbox/desktop_frame.dart';
import 'package:musicbox/playback.dart';
import 'package:musicbox/volume.dart';

class _Engine extends PlatformPlayer {
  _Engine() : super(configuration: const PlayerConfiguration());
  final seeks = <Duration>[];
  @override
  Future<void> playOrPause() async {
    state = state.copyWith(playing: !state.playing);
    playingController.add(state.playing);
  }

  @override
  Future<void> seek(Duration duration) async {
    seeks.add(duration);
    state = state.copyWith(position: duration);
    positionController.add(duration);
  }

  void duration(Duration value) {
    state = state.copyWith(duration: value);
    durationController.add(value);
  }
}

class _Deck extends Playback {
  _Deck(_Engine engine) : player = Player(platformPlayer: engine), super(fail) {
    current = Song('a' * 64, 'track.opus', 'North', ['Nova']);
    queue = [current!];
  }
  @override
  final Player player;
}

void main() {
  testWidgets(
    'video uses the music clock, restarts on seek and stops while hidden',
    (tester) async {
      final engine = _Engine()..duration(const Duration(seconds: 20));
      final deck = _Deck(engine);
      addTearDown(deck.dispose);
      addTearDown(engine.dispose);
      final starts = <int>[];
      int stops = 0;
      final clip = ClipPlayer(
        File('test.video.mkv'),
        deck.player,
        deck.toggle,
        docked: true,
        frameSource: (file, time) {
          starts.add(time);
          return StreamController<Uint8List>(
            onCancel: () {
              stops++;
            },
          ).stream;
        },
      );
      Widget app(bool visible) => MaterialApp(
        home: Scaffold(
          body: Center(
            child: SizedBox(
              width: 300,
              height: 185,
              child: TickerMode(enabled: visible, child: clip),
            ),
          ),
        ),
      );
      await tester.pumpWidget(app(true));
      await tester.pump();
      expect(starts, [0]);
      await tester.tap(find.byTooltip('Воспроизвести'));
      await tester.pump();
      expect(engine.state.playing, isTrue);
      await tester.tap(find.byTooltip('Приостановить'));
      await tester.pump();
      expect(engine.state.playing, isFalse);
      await tester.tap(find.byType(LinearProgressIndicator));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(engine.seeks.single.inMilliseconds, closeTo(10000, 1));
      expect(starts.last, engine.seeks.single.inMilliseconds);
      await tester.tap(find.byTooltip('Скрыть видео'));
      await tester.pump();
      expect(stops, starts.length);
      await tester.tap(find.text('Показать видео'));
      await tester.pump();
      expect(stops + 1, starts.length);
      await tester.pumpWidget(app(false));
      expect(stops, starts.length);
      await tester.pumpWidget(app(true));
      expect(stops + 1, starts.length);
      await tester.pumpWidget(const SizedBox.shrink());
      expect(stops, starts.length);
    },
  );

  testWidgets('desktop playback keys work in the library and expanded player', (
    tester,
  ) async {
    final engine = _Engine();
    final deck = _Deck(engine);
    addTearDown(deck.dispose);
    addTearDown(engine.dispose);
    await tester.pumpWidget(
      MaterialApp(
        theme: musicTheme(),
        home: Scaffold(
          body: const TextField(),
          bottomNavigationBar: PlayerBar(deck),
        ),
      ),
    );
    await tester.pumpAndSettle();
    Future<void> press(LogicalKeyboardKey key) async {
      await tester.sendKeyEvent(key);
      await tester.pumpAndSettle();
    }

    const left = LogicalKeyboardKey.arrowLeft;
    const right = LogicalKeyboardKey.arrowRight;
    const up = LogicalKeyboardKey.arrowUp;
    const down = LogicalKeyboardKey.arrowDown;
    const space = LogicalKeyboardKey.space;
    await press(right);
    expect(engine.seeks, isEmpty);
    engine.duration(const Duration(seconds: 12));
    await tester.sendKeyDownEvent(right);
    await tester.sendKeyRepeatEvent(right);
    await tester.sendKeyUpEvent(right);
    await press(right);
    expect(engine.seeks.map((t) => t.inSeconds), [5, 10, 12]);
    await press(left);
    expect(engine.state.position.inSeconds, 7);
    await press(down);
    expect(deck.volume.level, 95);
    await tester.sendKeyDownEvent(space);
    await tester.sendKeyRepeatEvent(space);
    await tester.sendKeyUpEvent(space);
    await tester.pumpAndSettle();
    expect(engine.state.playing, isTrue);

    await tester.tap(find.text('North'));
    await tester.pumpAndSettle();
    await press(space);
    expect(engine.state.playing, isFalse);
    await press(up);
    expect(deck.volume.level, 100);
    await press(left);
    expect(engine.state.position.inSeconds, 2);
    await press(left);
    expect(engine.state.position, Duration.zero);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await press(right);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    expect(engine.state.position, Duration.zero);

    await tester.tap(find.text('Текст'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Автопоиск текста'));
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsOneWidget);
    await press(right);
    await press(down);
    expect(engine.state.position, Duration.zero);
    expect(deck.volume.level, 100);
    await tester.tap(find.text('Отмена'));
    await tester.pumpAndSettle();
    await press(right);
    expect(engine.state.position.inSeconds, 5);
    await tester.tap(find.byTooltip('Свернуть плеер'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'my song');
    await press(left);
    await press(down);
    await press(space);
    expect(engine.state.position.inSeconds, 5);
    expect(deck.volume.level, 100);
    expect(engine.state.playing, isFalse);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  for (final width in [320, 380, 550, 840, 980, 1320]) {
    testWidgets('bottom player can seek and collapse at width $width', (
      tester,
    ) async {
      tester.view.physicalSize = Size(width.toDouble(), 480);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final engine = _Engine();
      final deck = _Deck(engine);
      addTearDown(deck.dispose);
      addTearDown(engine.dispose);
      await tester.pumpWidget(
        MaterialApp(
          theme: musicTheme(),
          home: Scaffold(bottomNavigationBar: PlayerBar(deck)),
        ),
      );
      final seek = find.byKey(const ValueKey('seek'));
      expect(tester.widget<Slider>(seek).onChanged, isNull);
      engine.duration(const Duration(minutes: 4));
      await tester.pumpAndSettle();
      expect(find.text('4:00'), findsOneWidget);
      expect(tester.getSize(seek).height, greaterThanOrEqualTo(30));
      await tester.tap(seek);
      await tester.pumpAndSettle();
      expect(engine.seeks.single.inMilliseconds, closeTo(120000, 100));
      expect(find.byType(PlayerSheet), findsNothing);
      await tester.dragFrom(
        tester.getCenter(seek),
        Offset(tester.getSize(seek).width * .25, 0),
      );
      await tester.pumpAndSettle();
      expect(engine.seeks.last.inSeconds, greaterThan(150));
      expect(find.byType(PlayerSheet), findsNothing);
      if (width >= 980) {
        await tester.tap(find.byTooltip('Очередь'));
      } else {
        await tester.tap(find.text('North'));
      }
      await tester.pumpAndSettle();
      expect(find.byType(PlayerSheet), findsOneWidget);
      await tester.tap(find.byTooltip('Свернуть плеер'));
      await tester.pumpAndSettle();
      expect(find.byType(PlayerSheet), findsNothing);
      expect(find.byType(PlayerBar), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }
  test('volume clamps and restores the level after restarting muted', () async {
    final root = await Directory.systemTemp.createTemp('mb-volume-');
    addTearDown(() => root.delete(recursive: true));
    final file = File('${root.path}/player-volume');
    final levels = <double>[];
    PlayerVolume load() =>
        PlayerVolume(file, (level) async => levels.add(level), fail);
    final volume = load();
    expect(volume.level, 100);
    await volume.set(68);
    await volume.toggle();
    volume.dispose();
    final restored = load();
    expect(restored.level, 0);
    await restored.toggle();
    expect(restored.level, 68);
    await restored.set(120);
    await restored.set(-1);
    expect(levels, [68, 0, 68, 100, 0]);
    restored.dispose();
  });
  testWidgets('slider, wheel and mute share one volume level', (tester) async {
    final volume = PlayerVolume(null, (level) async {}, fail);
    addTearDown(volume.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(width: 220, child: VolumeControl(volume)),
        ),
      ),
    );
    await tester.tap(find.byType(Slider));
    await tester.pumpAndSettle();
    expect(volume.level, 50);
    await tester.sendEventToBinding(
      PointerScrollEvent(
        position: tester.getCenter(find.byType(Slider)),
        scrollDelta: const Offset(0, -10),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('55%'), findsOneWidget);
    await tester.tap(find.byIcon(Icons.volume_up_rounded));
    await tester.pumpAndSettle();
    expect(volume.level, 0);
    await tester.tap(find.byIcon(Icons.volume_off_rounded));
    await tester.pumpAndSettle();
    expect(volume.level, 55);
  });

  testWidgets('compact caption forwards actions to a mock window manager', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(380, 510);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final calls = <String>[];
    const channel = MethodChannel('window_manager');
    final messenger = tester.binding.defaultBinaryMessenger;
    var maximized = false;
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call.method);
      if (call.method == 'isMaximized') return maximized;
      if (call.method == 'isFullScreen') return false;
      return true;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    await tester.pumpWidget(
      MaterialApp(
        builder: (_, child) => DesktopFrame(child: child!),
        home: Builder(
          builder: (ctx) => Text('${MediaQuery.sizeOf(ctx).height}'),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('480.0'), findsOneWidget);
    final title = find.text('MusicBox');
    await tester.drag(title, const Offset(60, 0));
    await tester.dragFrom(const Offset(1, 160), const Offset(55, 0));
    await tester.tap(find.byIcon(Icons.remove));
    await tester.tap(find.byIcon(Icons.crop_square_rounded));
    maximized = true;
    await tester.tap(title);
    await tester.pump(const Duration(milliseconds: 90));
    await tester.tap(title);
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(Icons.close_rounded));
    expect(
      calls,
      containsAllInOrder([
        'startDragging',
        'startResizing',
        'minimize',
        'maximize',
        'unmaximize',
        'close',
      ]),
    );
  });
}
