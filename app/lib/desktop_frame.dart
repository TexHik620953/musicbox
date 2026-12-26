import 'package:flutter/material.dart';
import 'package:window_manager/window_manager.dart';
import 'design.dart';
import 'desktop_tray.dart';

class DesktopFrame extends StatefulWidget {
  static const height = 30.0;
  final Widget child;
  final DesktopTray? tray;
  const DesktopFrame({super.key, required this.child, this.tray});

  static Future<void> initialize() async {
    await windowManager.ensureInitialized();
    await windowManager.setTitleBarStyle(TitleBarStyle.hidden);
    await windowManager.setMinimumSize(const Size(380, 510));
  }

  @override
  State<DesktopFrame> createState() => _DesktopFrameState();
}

class _DesktopFrameState extends State<DesktopFrame> with WindowListener {
  bool maximized = false;
  @override
  void initState() {
    super.initState();
    windowManager.addListener(this);
    windowManager.isMaximized().then(_setMaximized);
  }

  @override
  void dispose() {
    windowManager.removeListener(this);
    super.dispose();
  }

  void _setMaximized(bool state) {
    if (mounted && maximized != state) setState(() => maximized = state);
  }

  @override
  void onWindowMaximize() => _setMaximized(true);
  @override
  void onWindowUnmaximize() => _setMaximized(false);

  Widget _closeButton(bool tray) {
    final label = tray ? 'Свернуть в трей' : 'Закрыть окно';
    return Tooltip(
      message: label,
      child: button(
        label,
        Icons.close_rounded,
        widget.tray?.closeWindow ?? windowManager.close,
        close: true,
      ),
    );
  }

  Widget button(
    String label,
    IconData icon,
    VoidCallback action, {
    bool close = false,
  }) => Semantics(
    label: label,
    button: true,
    child: InkWell(
      onTap: action,
      hoverColor: close ? const Color(0xffbf3749) : const Color(0xff30303d),
      child: SizedBox(
        width: 42,
        height: DesktopFrame.height,
        child: Icon(
          icon,
          size: close ? 17 : 15,
          color: const Color(0xffd9d9e4),
        ),
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    // MaterialApp.builder puts the caption above the Navigator's overlay.
    // Give its tooltips an overlay spanning the whole window.
    return Overlay.wrap(child: _frame(context));
  }

  Widget _frame(BuildContext context) {
    final media = MediaQuery.of(context);
    return DragToResizeArea(
      resizeEdgeSize: maximized ? 0 : 4,
      child: Column(
        children: [
          Material(
            color: const Color(0xff15151d),
            child: SizedBox(
              height: DesktopFrame.height,
              child: Stack(
                children: [
                  const Positioned.fill(
                    child: DragToMoveArea(
                      child: Center(
                        child: Text(
                          'MusicBox',
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w500,
                            color: muted,
                          ),
                        ),
                      ),
                    ),
                  ),
                  Align(
                    alignment: Alignment.centerRight,
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        button(
                          'Свернуть',
                          Icons.remove,
                          windowManager.minimize,
                        ),
                        if (maximized)
                          button(
                            'Восстановить',
                            Icons.filter_none_rounded,
                            windowManager.unmaximize,
                          )
                        else
                          button(
                            'Развернуть',
                            Icons.crop_square_rounded,
                            windowManager.maximize,
                          ),
                        if (widget.tray case final tray?)
                          ValueListenableBuilder(
                            valueListenable: tray.available,
                            builder: (_, tray, _) => _closeButton(tray),
                          )
                        else
                          _closeButton(false),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
          Expanded(
            child: MediaQuery(
              data: media.copyWith(
                size: Size(
                  media.size.width,
                  media.size.height - DesktopFrame.height,
                ),
              ),
              child: widget.tray == null
                  ? widget.child
                  : ValueListenableBuilder(
                      valueListenable: widget.tray!.hidden,
                      child: widget.child,
                      builder: (_, hidden, child) =>
                          TickerMode(enabled: !hidden, child: child!),
                    ),
            ),
          ),
        ],
      ),
    );
  }
}
