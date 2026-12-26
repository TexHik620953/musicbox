part of 'desktop_tray.dart';

// StatusNotifierItem and DBusMenu are supplied directly over the session bus.
// No display connection, icon theme installation or GTK tray plugin is needed.
const _watcher = 'org.kde.StatusNotifierWatcher';
const _item = 'org.kde.StatusNotifierItem';
const _menuInterface = 'com.canonical.dbusmenu';

class LinuxTray implements TrayBackend {
  LinuxTray({DBusClient? client}) : _client = client;
  DBusClient? _client;
  final _subscriptions = <StreamSubscription<dynamic>>[];
  int _generation = 0;
  bool _closed = false;

  @override
  Future<void> start(
    void Function(TrayAction) select,
    void Function(bool) availability,
  ) async {
    final pixmap = await _loadIcon();
    if (_closed) return;
    final client = _client ??= DBusClient.session();
    final menu = _TrayMenu(select);
    final icon = _TrayIcon(pixmap, menu);
    await client.registerObject(menu);
    if (_closed) return;
    await client.registerObject(icon);
    if (_closed) return;
    final watcher = DBusRemoteObject(
      client,
      name: _watcher,
      path: DBusObjectPath('/StatusNotifierWatcher'),
    );
    Future<void> register() async {
      final generation = ++_generation;
      bool ready = false;
      try {
        const timeout = Duration(seconds: 3);
        final host = await watcher
            .getProperty(_watcher, 'IsStatusNotifierHostRegistered')
            .timeout(timeout);
        if (generation != _generation || _closed) return;
        if (host.asBoolean()) {
          await watcher
              .callMethod(_watcher, 'RegisterStatusNotifierItem', [
                DBusString(icon.path.value),
              ])
              .timeout(timeout);
          ready = true;
        }
      } catch (_) {
        // A panel can be absent at login or restart independently of MusicBox.
      }
      if (!_closed && generation == _generation) availability(ready);
    }

    _subscriptions.add(
      client.nameOwnerChanged.listen((event) {
        if (event.name != _watcher || _closed) return;
        if (event.newOwner == null) {
          _generation++;
          availability(false);
        } else {
          unawaited(register());
        }
      }),
    );
    _subscriptions.add(
      DBusSignalStream(client, interface: _watcher, path: watcher.path).listen((
        signal,
      ) {
        if (signal.name == 'StatusNotifierHostRegistered' ||
            signal.name == 'StatusNotifierHostUnregistered') {
          unawaited(register());
        }
      }),
    );
    await register();
  }

  static Future<DBusArray> _loadIcon() async {
    final data = await rootBundle.load('assets/musicbox.png');
    final codec = await ui.instantiateImageCodec(
      Uint8List.sublistView(data),
      targetWidth: 48,
      targetHeight: 48,
    );
    final image = (await codec.getNextFrame()).image;
    codec.dispose();
    try {
      final rgba = (await image.toByteData(
        format: ui.ImageByteFormat.rawStraightRgba,
      ))!;
      // SNI pixmaps are network-order ARGB32.
      final bytes = Uint8List.sublistView(rgba);
      for (var i = 0; i < bytes.length; i += 4) {
        final alpha = bytes[i + 3];
        bytes[i + 3] = bytes[i + 2];
        bytes[i + 2] = bytes[i + 1];
        bytes[i + 1] = bytes[i];
        bytes[i] = alpha;
      }
      return DBusArray(DBusSignature('(iiay)'), [
        DBusStruct([
          DBusInt32(image.width),
          DBusInt32(image.height),
          DBusArray.byte(bytes),
        ]),
      ]);
    } finally {
      image.dispose();
    }
  }

  @override
  Future<void> close() async {
    _closed = true;
    for (final sub in _subscriptions) {
      await sub.cancel();
    }
    await _client?.close();
  }
}

abstract class _TrayObject extends DBusObject {
  final String interfaceName;
  _TrayObject(String path, this.interfaceName) : super(DBusObjectPath(path));
  Map<String, DBusValue> get properties;
  Map<String, (String, String)> get methods;
  Map<String, String> get signals;

  @override
  List<DBusIntrospectInterface> introspect() {
    Iterable<DBusIntrospectArgument> args(
      String types,
      DBusArgumentDirection direction,
    ) => DBusSignature(
      types,
    ).split().map((t) => DBusIntrospectArgument(t, direction));
    return [
      DBusIntrospectInterface(
        interfaceName,
        properties: [
          for (final p in properties.entries)
            DBusIntrospectProperty(
              p.key,
              p.value.signature,
              access: DBusPropertyAccess.read,
            ),
        ],
        methods: [
          for (final method in methods.entries)
            DBusIntrospectMethod(
              method.key,
              args: [
                ...args(method.value.$1, DBusArgumentDirection.in_),
                ...args(method.value.$2, DBusArgumentDirection.out),
              ],
            ),
        ],
        signals: [
          for (final signal in signals.entries)
            DBusIntrospectSignal(
              signal.key,
              args: args(signal.value, DBusArgumentDirection.out).toList(),
            ),
        ],
      ),
    ];
  }

  @override
  Future<DBusMethodResponse> getAllProperties(String interface) async =>
      DBusGetAllPropertiesResponse(
        interface == interfaceName ? properties : {},
      );
  @override
  Future<DBusMethodResponse> getProperty(String interface, String name) async {
    final value = properties[name];
    return interface == interfaceName && value != null
        ? DBusGetPropertyResponse(value)
        : DBusMethodErrorResponse.unknownProperty();
  }
}

class _TrayIcon extends _TrayObject {
  final DBusArray pixmap;
  final _TrayMenu menu;
  _TrayIcon(this.pixmap, this.menu) : super('/StatusNotifierItem', _item);
  @override
  Map<String, (String, String)> get methods => const {
    'Activate': ('ii', ''),
    'SecondaryActivate': ('ii', ''),
    'Scroll': ('is', ''),
  };
  @override
  Map<String, String> get signals => const {};

  @override
  Map<String, DBusValue> get properties => {
    'Category': DBusString('ApplicationStatus'),
    'Id': DBusString('musicbox'),
    'Title': DBusString('MusicBox'),
    'Status': DBusString('Active'),
    'WindowId': DBusUint32(0),
    'IconName': DBusString(''),
    'IconPixmap': pixmap,
    'ItemIsMenu': DBusBoolean(false),
    'Menu': menu.path,
    'ToolTip': DBusStruct([
      DBusString(''),
      DBusArray(DBusSignature('(iiay)'), []),
      DBusString('MusicBox'),
      DBusString(''),
    ]),
  };

  @override
  Future<DBusMethodResponse> handleMethodCall(DBusMethodCall call) async {
    if (call.interface != _item) {
      return DBusMethodErrorResponse.unknownInterface();
    }
    if (methods[call.name]?.$1 != call.signature.value) {
      return DBusMethodErrorResponse.invalidArgs();
    }
    if (call.name == 'Activate') menu.select(TrayAction.show);
    return DBusMethodSuccessResponse();
  }
}

class _TrayMenu extends _TrayObject {
  static const rows = TrayAction.values;
  final void Function(TrayAction) select;
  _TrayMenu(this.select) : super('/Menu', _menuInterface);
  @override
  Map<String, (String, String)> get methods => const {
    'GetLayout': ('iias', 'u(ia{sv}av)'),
    'GetGroupProperties': ('aias', 'a(ia{sv})'),
    'GetProperty': ('is', 'v'),
    'AboutToShow': ('i', 'b'),
    'AboutToShowGroup': ('ai', 'aiai'),
    'Event': ('isvu', ''),
    'EventGroup': ('a(isvu)', 'ai'),
  };
  @override
  Map<String, String> get signals => const {'LayoutUpdated': 'ui'};

  @override
  Map<String, DBusValue> get properties => {
    'Version': DBusUint32(3),
    'Status': DBusString('normal'),
    'TextDirection': DBusString('ltr'),
    'IconThemePath': DBusArray.string([]),
  };

  Map<String, DBusValue> _props(int id) {
    if (id == 0) return {'children-display': DBusString('submenu')};
    if (id < 1 || id > rows.length) return {};
    return {
      'label': DBusString(rows[id - 1].label),
      'enabled': DBusBoolean(true),
    };
  }

  DBusStruct _layout(int id, int depth) => DBusStruct([
    DBusInt32(id),
    DBusDict.stringVariant(_props(id)),
    DBusArray.variant([
      if (id == 0 && depth != 0)
        for (var child = 1; child <= rows.length; child++) _layout(child, 0),
    ]),
  ]);

  void _event(List<DBusValue> args) {
    final id = args.first.asInt32();
    if (id <= 0 || id > rows.length || args[1].asString() != 'clicked') return;
    select(rows[id - 1]);
  }

  @override
  Future<DBusMethodResponse> handleMethodCall(DBusMethodCall call) async {
    if (call.interface != _menuInterface) {
      return DBusMethodErrorResponse.unknownInterface();
    }
    if (methods[call.name]?.$1 != call.signature.value) {
      return DBusMethodErrorResponse.invalidArgs();
    }
    final args = call.values;
    switch (call.name) {
      case 'GetLayout':
        return DBusMethodSuccessResponse([
          DBusUint32(1),
          _layout(args.first.asInt32(), args[1].asInt32()),
        ]);
      case 'GetGroupProperties':
        final ids = args.first.asInt32Array();
        return DBusMethodSuccessResponse([
          DBusArray(DBusSignature('(ia{sv})'), [
            for (final id
                in ids.isEmpty ? Iterable.generate(rows.length + 1) : ids)
              DBusStruct([DBusInt32(id), DBusDict.stringVariant(_props(id))]),
          ]),
        ]);
      case 'GetProperty':
        final value = _props(args.first.asInt32())[args[1].asString()];
        return value == null
            ? DBusMethodErrorResponse.unknownProperty()
            : DBusMethodSuccessResponse([DBusVariant(value)]);
      case 'AboutToShow':
        return DBusMethodSuccessResponse([DBusBoolean(false)]);
      case 'AboutToShowGroup':
        return DBusMethodSuccessResponse([
          DBusArray.int32([]),
          DBusArray.int32([]),
        ]);
      case 'Event':
        _event(args);
        return DBusMethodSuccessResponse();
      case 'EventGroup':
        for (final event in args.first.asArray()) {
          _event(event.asStruct());
        }
        return DBusMethodSuccessResponse([DBusArray.int32([])]);
      default:
        return DBusMethodErrorResponse.unknownMethod();
    }
  }
}
