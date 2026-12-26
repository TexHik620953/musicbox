import 'dart:io';
import 'package:path/path.dart' as p;

/// A single, explicit choice for yt-dlp. No discovery, cookie export or
/// persistent browser setting. The option is always one process argument.
class YouTubeBrowser {
  final String label;
  final String? _option;
  const YouTubeBrowser._(this.label, this._option);

  static bool get supported => Platform.isLinux || Platform.isWindows;
  static const none = YouTubeBrowser._('Без браузера', null);
  static const firefox = YouTubeBrowser._('Firefox', 'firefox');
  static const chrome = YouTubeBrowser._('Google Chrome', 'chrome');
  static const choices = [
    none,
    firefox,
    chrome,
    YouTubeBrowser._('Microsoft Edge', 'edge'),
    YouTubeBrowser._('Chromium', 'chromium'),
    YouTubeBrowser._('Brave', 'brave'),
    YouTubeBrowser._('Opera', 'opera'),
    YouTubeBrowser._('Vivaldi', 'vivaldi'),
    YouTubeBrowser._('Naver Whale', 'whale'),
  ];

  // yt-dlp has no Yandex preset. Only pass a user-selected, local Chromium
  // profile directory. Never fall back to the system Chromium profile.
  factory YouTubeBrowser.yandex(String directory) {
    final path = p.normalize(directory);
    if (!p.isAbsolute(path) ||
        path.startsWith(r'\\') ||
        path.contains('::') ||
        RegExp(r'[\x00-\x1f]').hasMatch(path) ||
        !RegExp(r'^(Default|Profile \d+)$').hasMatch(p.basename(path))) {
      throw const FormatException(
        'Выберите папку профиля «Default» или «Profile 1», «Profile 2» и т. д.',
      );
    }
    return YouTubeBrowser._(
      'Яндекс Браузер · ${p.basename(path)}',
      'chromium:$path',
    );
  }

  List<String> get options => supported && _option != null
      ? ['--cookies-from-browser', _option]
      : const [];
}
