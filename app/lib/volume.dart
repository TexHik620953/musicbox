import 'dart:async';
import 'dart:io';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'design.dart';

// A negative setting means muted and retains the level to restore.
class PlayerVolume extends ChangeNotifier {
  final File? file;
  final Future<void> Function(double) apply;
  final void Function(String) report;
  int _setting = 100;
  int get level => _setting < 0 ? 0 : _setting;
  Timer? _save;

  PlayerVolume(this.file, this.apply, this.report) {
    try {
      if (file?.existsSync() == true) {
        final saved = int.tryParse(file!.readAsStringSync().trim());
        if (saved != null && saved != 0 && saved.abs() <= 100) _setting = saved;
      }
    } on FileSystemException {
      // A missing preference must not prevent playback.
    }
  }

  Future<void> toggle() => set(level == 0 ? _setting.abs() : 0);

  Future<void> set(int value) async {
    final next = value.clamp(0, 100);
    if (level == next) return;
    _setting = next == 0 ? -_setting.abs() : next;
    notifyListeners();
    _save?.cancel();
    if (file != null) _save = Timer(const Duration(milliseconds: 250), save);
    try {
      await apply(next.toDouble());
    } on Exception {
      report('Не удалось изменить громкость.');
    }
  }

  void save() {
    if (_save == null) return;
    _save!.cancel();
    _save = null;
    try {
      file!.writeAsStringSync('$_setting');
    } on FileSystemException {
      report('Не удалось сохранить громкость.');
    }
  }

  @override
  void dispose() {
    save();
    super.dispose();
  }
}

class VolumeControl extends StatelessWidget {
  final PlayerVolume volume;
  final bool iconOnly;
  const VolumeControl(this.volume, {super.key, this.iconOnly = false});

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: volume,
    builder: (context, _) {
      final level = volume.level;
      final icon = level == 0
          ? Icons.volume_off_rounded
          : level < 50
          ? Icons.volume_down_rounded
          : Icons.volume_up_rounded;
      final mute = IconButton(
        tooltip: level == 0 ? 'Включить звук' : 'Выключить звук · $level%',
        onPressed: () {
          volume.toggle();
          volume.save();
        },
        icon: Icon(icon, size: 21, color: level == 0 ? muted : mint),
      );
      return Listener(
        behavior: HitTestBehavior.opaque,
        onPointerSignal: (event) {
          if (event is PointerScrollEvent && event.scrollDelta.dy != 0) {
            GestureBinding.instance.pointerSignalResolver.register(event, (_) {
              volume.set(volume.level + (event.scrollDelta.dy < 0 ? 5 : -5));
            });
          }
        },
        child: iconOnly
            ? mute
            : Row(
                children: [
                  mute,
                  Expanded(
                    child: Semantics(
                      label: 'Громкость MusicBox',
                      child: SliderTheme(
                        data: SliderTheme.of(context).copyWith(
                          trackHeight: 4,
                          thumbShape: const RoundSliderThumbShape(
                            enabledThumbRadius: 6,
                          ),
                          overlayShape: const RoundSliderOverlayShape(
                            overlayRadius: 14,
                          ),
                        ),
                        child: Slider(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 15,
                          ),
                          value: level.toDouble(),
                          max: 100,
                          onChanged: (value) => volume.set(value.round()),
                          onChangeEnd: (_) => volume.save(),
                          semanticFormatterCallback: (value) =>
                              '${value.round()}%',
                        ),
                      ),
                    ),
                  ),
                  SizedBox(
                    width: 44,
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      alignment: Alignment.centerRight,
                      child: Text(
                        '$level%',
                        style: const TextStyle(
                          color: muted,
                          fontSize: 13,
                          fontFeatures: [FontFeature.tabularFigures()],
                        ),
                      ),
                    ),
                  ),
                ],
              ),
      );
    },
  );
}
