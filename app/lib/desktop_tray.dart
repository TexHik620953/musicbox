import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;
import 'package:dbus/dbus.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:window_manager/window_manager.dart';

part 'linux_tray.dart';

enum TrayAction {
  show('Развернуть MusicBox'),
  quit('Выйти из MusicBox');

  const TrayAction(this.label);
  final String label;
}

abstract interface class TrayBackend {
  Future<void> start(
    void Function(TrayAction) select,
    void Function(bool) availability,
  );
  Future<void> close();
}

class DesktopTray with WindowListener {
  DesktopTray({TrayBackend? backend})
    : _backend = backend ?? (Platform.isWindows ? WindowsTray() : LinuxTray());
  final TrayBackend _backend;
  final available = ValueNotifier(false);
  final hidden = ValueNotifier(false);
  late final Future<bool> Function() _prepareExit;
  bool _closed = false, _exiting = false;

  Future<void> start(Future<bool> Function() prepareExit) async {
    _prepareExit = prepareExit;
    windowManager.addListener(this);
    try {
      await _backend.start(select, _availability);
    } catch (_) {
      // A missing session bus or shell must never make the window unreachable.
      await _availability(false);
    }
  }

  Future<void> _availability(bool ready) async {
    if (_closed || _exiting || available.value == ready) return;
    available.value = ready;
    try {
      await windowManager.setPreventClose(ready);
    } catch (_) {
      if (!_closed) available.value = false;
    }
    if (!_closed && !available.value && hidden.value) await _show();
  }

  Future<void> closeWindow() async {
    if (_closed || _exiting || hidden.value) return;
    if (!available.value) return windowManager.close();
    hidden.value = true;
    try {
      await windowManager.hide();
    } on PlatformException {
      if (!_closed) hidden.value = false;
      await windowManager.minimize();
    }
  }

  @override
  void onWindowClose() {
    // Native close requests (e.g. Alt+F4) are intercepted only with a tray.
    if (available.value) unawaited(closeWindow());
  }

  Future<void> _show() async {
    hidden.value = false;
    await windowManager.show();
    await windowManager.focus();
  }

  Future<void> select(TrayAction action) async {
    if (_closed || _exiting) return;
    switch (action) {
      case TrayAction.show:
        await _show();
      case TrayAction.quit:
        _exiting = true;
        if (!await _prepareExit()) {
          _exiting = false;
          await _show();
          return;
        }
        await close();
        await windowManager.destroy();
    }
  }

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    windowManager.removeListener(this);
    available.dispose();
    hidden.dispose();
    try {
      await _backend.close().timeout(const Duration(seconds: 1));
    } catch (_) {
      // The shell may already be gone during shutdown.
    }
  }
}

class WindowsTray implements TrayBackend {
  static const _channel = MethodChannel('musicbox/tray');
  @override
  Future<void> start(
    void Function(TrayAction) select,
    void Function(bool) availability,
  ) async {
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'select') {
        select(TrayAction.values.byName(call.arguments as String));
      } else if (call.method == 'available') {
        availability(call.arguments as bool);
      }
    });
    await _channel.invokeMethod<void>('menu', [
      for (final action in TrayAction.values) [action.name, action.label, true],
    ]);
    availability(await _channel.invokeMethod<bool>('install') == true);
  }

  @override
  Future<void> close() async {
    _channel.setMethodCallHandler(null);
    await _channel.invokeMethod<void>('remove');
  }
}
