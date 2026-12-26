import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:dbus/dbus.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:musicbox/desktop_frame.dart';
import 'package:musicbox/desktop_tray.dart';

const _watcherName = 'org.kde.StatusNotifierWatcher';

class _Watcher extends DBusObject {
  _Watcher() : super(DBusObjectPath('/StatusNotifierWatcher'));
  String? sender;
  @override
  Future<DBusMethodResponse> getProperty(String interface, String name) async {
    if (interface == _watcherName && name == 'IsStatusNotifierHostRegistered') {
      return DBusGetPropertyResponse(DBusBoolean(true));
    }
    return DBusMethodErrorResponse.unknownProperty();
  }

  @override
  Future<DBusMethodResponse> handleMethodCall(DBusMethodCall call) async {
    if (call.interface != _watcherName ||
        call.name != 'RegisterStatusNotifierItem' ||
        call.values.single.asString() != '/StatusNotifierItem') {
      return DBusMethodErrorResponse.invalidArgs();
    }
    sender = call.sender;
    return DBusMethodSuccessResponse();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  testWidgets(
    'close hides only with a tray; Windows menu only restores and exits',
    (tester) async {
      const window = MethodChannel('window_manager');
      const native = MethodChannel('musicbox/tray');
      final messenger = tester.binding.defaultBinaryMessenger;
      final calls = <String>[];
      var minimized = false;
      var allowExit = false;
      var menu = <String, List>{};
      Future<void> event(MethodChannel channel, String method, Object args) =>
          messenger.handlePlatformMessage(
            channel.name,
            channel.codec.encodeMethodCall(MethodCall(method, args)),
            null,
          );
      messenger.setMockMethodCallHandler(window, (call) async {
        calls.add(call.method);
        if (call.method == 'isMinimized') return minimized;
        if (call.method == 'isMaximized') return false;
        if (call.method == 'close') {
          await event(window, 'onEvent', {'eventName': 'close'});
        }
        return true;
      });
      messenger.setMockMethodCallHandler(native, (call) async {
        calls.add(call.method);
        if (call.method == 'menu') {
          menu = {
            for (final row in (call.arguments as List).cast<List>())
              row.first as String: row,
          };
        }
        return true;
      });
      addTearDown(() {
        messenger.setMockMethodCallHandler(window, null);
        messenger.setMockMethodCallHandler(native, null);
      });
      final tray = DesktopTray(backend: WindowsTray());
      addTearDown(tray.close);
      await tray.start(() async => allowExit);
      await tester.pumpWidget(
        MaterialApp(
          builder: (_, child) => DesktopFrame(tray: tray, child: child!),
          home: const Scaffold(),
        ),
      );
      await tester.pumpAndSettle();
      expect(menu.values, [
        ['show', 'Развернуть MusicBox', true],
        ['quit', 'Выйти из MusicBox', true],
      ]);
      expect(find.byTooltip('Свернуть в трей'), findsOneWidget);
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: Offset.zero);
      addTearDown(mouse.removePointer);
      final cross = tester.getCenter(find.byIcon(Icons.close_rounded));
      await mouse.moveTo(cross);
      await tester.pump(const Duration(seconds: 1));
      await tester.pumpAndSettle();
      expect(find.text('Свернуть в трей'), findsOneWidget);
      await mouse.down(cross);
      await mouse.up();
      await mouse.moveTo(Offset.zero);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(calls, containsAllInOrder(['install', 'setPreventClose', 'hide']));
      expect(calls, isNot(contains('close')));
      expect(calls, isNot(contains('destroy')));
      expect(calls, isNot(contains('show')));
      minimized = true;
      await event(native, 'select', 'show');
      await tester.pump();
      expect(calls, containsAllInOrder(['restore', 'show', 'focus']));
      await tester.tap(find.byIcon(Icons.crop_square_rounded));
      await tester.tap(find.byIcon(Icons.close_rounded));
      await tester.pumpAndSettle();
      expect(calls, containsAllInOrder(['focus', 'maximize', 'hide']));
      await event(native, 'select', 'show');
      await tester.pump();
      await event(window, 'onEvent', {'eventName': 'close'});
      expect(calls.where((c) => c == 'hide'), hasLength(3));
      await event(native, 'available', false);
      await tester.pump();
      expect(
        calls,
        containsAllInOrder(['hide', 'setPreventClose', 'show', 'focus']),
      );
      expect(find.byTooltip('Закрыть окно'), findsOneWidget);
      calls.clear();
      await tester.tap(find.byIcon(Icons.close_rounded));
      await tester.pumpAndSettle();
      expect(calls.where((c) => c == 'close'), hasLength(1));
      expect(calls, isNot(contains('hide')));
      await event(native, 'available', true);
      await tray.select(TrayAction.quit);
      expect(calls, isNot(contains('destroy')));
      allowExit = true;
      await tray.select(TrayAction.quit);
      await tray.select(TrayAction.quit);
      expect(calls, containsAllInOrder(['remove', 'destroy']));
      expect(calls.where((c) => c == 'destroy'), hasLength(1));
      await tester.pumpWidget(const SizedBox());
    },
  );

  test(
    'Linux tray only restores and exits, ignores wheel and middle click, survives panel restart',
    () async {
      final daemon = await Process.start('dbus-daemon', [
        '--session',
        '--nofork',
        '--print-address=1',
      ]);
      addTearDown(() async {
        daemon.kill();
        await daemon.exitCode;
      });
      final address = DBusAddress(
        await daemon.stdout
            .transform(utf8.decoder)
            .transform(const LineSplitter())
            .first,
      );
      final panel = DBusClient(address);
      addTearDown(panel.close);
      final watcher = _Watcher();
      await panel.registerObject(watcher);
      final tray = LinuxTray(client: DBusClient(address));
      addTearDown(tray.close);
      final actions = <TrayAction>[];
      final ready = StreamController<bool>();
      addTearDown(ready.close);
      final events = StreamIterator(ready.stream);
      addTearDown(events.cancel);
      await tray.start(actions.add, ready.add);
      expect(await events.moveNext(), isTrue);
      expect(events.current, isFalse);
      await panel.requestName(_watcherName);
      expect(await events.moveNext(), isTrue);
      expect(events.current, isTrue);
      final icon = DBusRemoteObject(
        panel,
        name: watcher.sender!,
        path: DBusObjectPath('/StatusNotifierItem'),
      );
      const sni = 'org.kde.StatusNotifierItem',
          dbusMenu = 'com.canonical.dbusmenu';
      final props = await icon.getAllProperties(sni);
      final pixels = props['IconPixmap']!.asArray().single.asStruct();
      expect(pixels[2].asByteArray(), hasLength(48 * 48 * 4));
      final menu = DBusRemoteObject(
        panel,
        name: watcher.sender!,
        path: props['Menu']!.asObjectPath(),
      );
      expect(
        (await menu.introspect()).interfaces.map((i) => i.name),
        contains(dbusMenu),
      );
      Future<List<String>> labels() async {
        final layout = await menu.callMethod(dbusMenu, 'GetLayout', [
          DBusInt32(0),
          DBusInt32(-1),
          DBusArray.string([]),
        ], replySignature: DBusSignature('u(ia{sv}av)'));
        return layout.returnValues.last
            .asStruct()
            .last
            .asVariantArray()
            .map(
              (e) => e.asStruct()[1].asStringVariantDict()['label']!.asString(),
            )
            .toList();
      }

      expect(await labels(), ['Развернуть MusicBox', 'Выйти из MusicBox']);
      expect(props['ToolTip']!.asStruct().last.asString(), isEmpty);
      await icon.callMethod(sni, 'SecondaryActivate', [
        DBusInt32(0),
        DBusInt32(0),
      ]);
      await icon.callMethod(sni, 'Scroll', [
        DBusInt32(120),
        DBusString('vertical'),
      ]);
      expect(actions, isEmpty);
      await icon.callMethod(sni, 'Activate', [DBusInt32(0), DBusInt32(0)]);
      for (final id in [1, 2, 3]) {
        await menu.callMethod(dbusMenu, 'Event', [
          DBusInt32(id),
          DBusString('clicked'),
          DBusVariant(DBusInt32(0)),
          DBusUint32(0),
        ]);
      }
      expect(actions, [TrayAction.show, TrayAction.show, TrayAction.quit]);
      await panel.releaseName(_watcherName);
      expect(await events.moveNext(), isTrue);
      expect(events.current, isFalse);
      watcher.sender = null;
      await panel.requestName(_watcherName);
      expect(await events.moveNext(), isTrue);
      expect(events.current, isTrue);
      expect(watcher.sender, icon.name);
    },
    skip: !Platform.isLinux || !File('/usr/bin/dbus-daemon').existsSync(),
    timeout: const Timeout(Duration(seconds: 12)),
  );
}
