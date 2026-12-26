import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:audio_service/audio_service.dart';
import 'package:audio_session/audio_session.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:media_kit/media_kit.dart' show Player;
import 'package:path_provider/path_provider.dart';
import 'package:workmanager/workmanager.dart';
import 'archive.dart';
import 'playback.dart';

const _work = 'musicbox.upload';
const _storage = FlutterSecureStorage();

// The worker reads completed imports only. The UI remains the only writer to
// the local catalog, including edits and playlist sync baselines.
Future<void> uploadMissing(
  Archive archive, {
  Future<bool> Function()? stillEnabled,
}) async {
  final payload = await utf8.decoder
      .bind(await archive.request('/tracks'))
      .join();
  final ids = (jsonDecode(payload) as List).map((e) => e['ID']).toSet();
  await for (final file in archive.dir.list()) {
    if (file is! File ||
        !RegExp(r'^[a-f0-9]{64}\.json$').hasMatch(file.uri.pathSegments.last)) {
      continue;
    }
    final song = Song.parse(jsonDecode(await file.readAsString()));
    if (ids.contains(song.id)) {
      continue;
    }
    final audio = archive.audio(song);
    if (!await audio.exists()) {
      continue;
    }
    if (stillEnabled != null && !await stillEnabled()) {
      return;
    }
    await (await archive.request(
      '/tracks/${song.id}',
      upload: Song.parse(song.toJson(), audio),
    )).drain();
  }
}

@pragma('vm:entry-point')
void archiveWorker() {
  Workmanager().executeTask((task, _) async {
    if (task != _work) {
      return true;
    }
    final saved = await _storage.read(key: _work);
    if (saved == null) {
      return true;
    }
    final config = jsonDecode(saved);
    final dir = await getApplicationSupportDirectory();
    final archive = Archive(Directory('${dir.path}/tracks'))
      ..server = Uri.parse(config['server'])
      ..token = config['token'];
    try {
      await uploadMissing(
        archive,
        stillEnabled: () async => await _storage.read(key: _work) == saved,
      ).timeout(const Duration(minutes: 8));
      return true;
    } on IOException {
      return false;
    } on TimeoutException {
      return false;
    } finally {
      archive.http.close(force: true);
    }
  });
}

Future<bool> restoreWorker(Archive archive) async {
  if (!Platform.isAndroid) {
    return false;
  }
  final saved = await _storage.read(key: _work);
  if (saved == null) {
    return false;
  }
  final config = jsonDecode(saved);
  archive.server = Uri.parse(config['server']);
  archive.token = config['token'];
  return true;
}

Future<void> configureWorker(Archive archive, bool enabled) async {
  if (!Platform.isAndroid) {
    return;
  }
  if (!enabled) {
    await _storage.delete(key: _work);
    await Workmanager().cancelByUniqueName(_work);
    return;
  }
  await _storage.write(
    key: _work,
    value: jsonEncode({
      'server': archive.server!.origin,
      'token': archive.token,
    }),
  );
  try {
    await Workmanager().registerPeriodicTask(
      _work,
      _work,
      frequency: const Duration(minutes: 30),
      constraints: Constraints(
        networkType: NetworkType.unmetered,
        requiresBatteryNotLow: true,
      ),
      existingWorkPolicy: ExistingPeriodicWorkPolicy.update,
    );
  } catch (_) {
    await _storage.delete(key: _work);
    rethrow;
  }
}

Future<void> initializeAndroid(Playback deck) async {
  if (!Platform.isAndroid) {
    return;
  }
  await Workmanager().initialize(archiveWorker);
  final session = await AudioSession.instance;
  await session.configure(const AudioSessionConfiguration.music());
  await AudioService.init(
    builder: () => _MusicHandler(deck, session),
    config: const AudioServiceConfig(
      androidNotificationChannelId: 'musicbox.playback',
      androidNotificationChannelName: 'Воспроизведение',
      androidNotificationIcon: 'drawable/ic_music',
      androidStopForegroundOnPause: false,
    ),
  );
}

class _MusicHandler extends BaseAudioHandler {
  final Playback deck;
  final AudioSession session;
  Player? _engine;
  bool _resume = false;
  bool _stopped = false;
  _MusicHandler(this.deck, this.session) {
    deck.addListener(_track);
    session.becomingNoisyEventStream.listen((_) {
      _resume = false;
      pause();
    });
    session.interruptionEventStream.listen((event) {
      if (event.begin) {
        _resume =
            event.type != AudioInterruptionType.unknown &&
            _engine?.state.playing == true;
        pause();
      } else if (_resume) {
        _resume = false;
        play();
      }
    });
  }
  void _track() {
    final song = deck.current;
    if (song == null) {
      return;
    }
    final engine = deck.player;
    if (_engine == null) {
      _engine = engine;
      engine.stream.playing.listen((playing) async {
        if (playing) {
          _stopped = false;
          if (!await session.setActive(true)) {
            await engine.pause();
          }
        }
        _publish();
      });
      engine.stream.duration.listen((_) {
        _track();
      });
      engine.stream.completed.listen((done) {
        if (done) {
          session.setActive(false);
        }
        _publish();
      });
      engine.stream.buffering.listen((_) {
        _publish();
      });
      engine.stream.position.listen((position) {
        if ((playbackState.value.position - position).inMilliseconds.abs() >
            1000) {
          _publish();
        }
      });
      if (engine.state.playing) {
        session.setActive(true);
      }
    }
    mediaItem.add(
      MediaItem(
        id: song.id,
        title: song.title,
        artist: song.artist,
        album: song.album,
        duration: engine.state.duration,
        artUri: song.cover?.uri,
      ),
    );
    _publish();
  }

  void _publish() {
    if (_stopped || _engine == null) {
      return;
    }
    final state = _engine!.state;
    playbackState.add(
      PlaybackState(
        controls: [
          MediaControl.skipToPrevious,
          state.playing ? MediaControl.pause : MediaControl.play,
          MediaControl.skipToNext,
          MediaControl.stop,
        ],
        androidCompactActionIndices: const [0, 1, 2],
        systemActions: const {MediaAction.seek},
        processingState: state.completed
            ? AudioProcessingState.completed
            : state.buffering
            ? AudioProcessingState.buffering
            : AudioProcessingState.ready,
        playing: state.playing,
        updatePosition: state.position,
        bufferedPosition: state.buffer,
        speed: state.rate,
      ),
    );
  }

  @override
  Future<void> play() async {
    final engine = _engine;
    if (engine == null || !await session.setActive(true)) {
      return;
    }
    if (engine.state.completed) {
      await engine.jump(0);
    } else {
      await engine.play();
    }
  }

  @override
  Future<void> pause() async {
    await _engine?.pause();
  }

  @override
  Future<void> seek(Duration position) async {
    await _engine?.seek(position);
    _publish();
  }

  @override
  Future<void> skipToNext() async {
    await _engine?.next();
  }

  @override
  Future<void> skipToPrevious() async {
    await _engine?.previous();
  }

  @override
  Future<void> stop() async {
    _stopped = true;
    _resume = false;
    await pause();
    await session.setActive(false);
    await super.stop();
  }

  @override
  Future<void> onTaskRemoved() async {
    if (_engine?.state.playing != true) {
      await stop();
    }
  }
}
