import 'dart:async';
import 'dart:io';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'download_failure.dart';

// Resolve trusted executables relative to the installed app, never the working
// directory or a user-selected music folder.
class MediaRuntime {
  final Directory root;
  MediaRuntime(this.root);
  static final packaged = MediaRuntime(
    File(Platform.resolvedExecutable).parent,
  );
  String? get audioEngine => Platform.isLinux
      ? p.join(root.path, 'lib', 'libmpv.so.2')
      : Platform.isWindows
      ? p.join(root.path, 'libmpv-2.dll')
      : null;
  String get tools => p.join(root.path, 'tools');
  String tool(String name) =>
      p.join(tools, '$name${Platform.isWindows ? '.exe' : ''}');
  Future<Process> start(
    String executable,
    List<String> arguments, {
    String? workingDirectory,
  }) {
    final bundled = executable == 'yt-dlp';
    return Process.start(bundled ? tool('yt-dlp') : executable, [
      if (bundled) ...[
        '--ffmpeg-location',
        tools,
        '--js-runtimes',
        'quickjs:${tool('qjs')}',
      ],
      ...arguments,
    ], workingDirectory: workingDirectory);
  }
}

class AndroidTransfer {
  static const channel = MethodChannel('musicbox/downloads');
  static int _counter = 0;
  final id = 'mb${++_counter}';
  Future<void> cancel() async {
    try {
      await channel.invokeMethod<void>('cancel', {'id': id});
    } on PlatformException {
      /* Already detached. */
    }
  }

  Future<String> search(String query, {required bool soundcloud}) =>
      _execute(soundcloud ? 'scSearch' : 'search', query, null, null);

  Future<String> run(
    Uri source, {
    Directory? folder,
    void Function(String)? onProgress,
  }) => _execute(
    folder == null ? 'playlist' : 'audio',
    source.toString(),
    folder,
    onProgress,
  );

  Future<String> _execute(
    String method,
    String source,
    Directory? folder,
    void Function(String)? onProgress,
  ) async {
    final timeout = Timer(
      folder == null
          ? const Duration(seconds: 60)
          : const Duration(minutes: 10),
      cancel,
    );
    if (onProgress != null) {
      channel.setMethodCallHandler((call) async {
        if (call.method == 'progress' && call.arguments['id'] == id) {
          onProgress(call.arguments['line'] as String);
        }
      });
    }
    try {
      return await channel.invokeMethod<String>(method, {
            'source': source,
            'id': id,
            'folder': folder?.path,
          }) ??
          '';
    } on PlatformException catch (e) {
      throw DownloadFailure(
        timeout.isActive
            ? DownloadIssue.classify(e.details?.toString() ?? '')
            : DownloadIssue.timeout,
      );
    } finally {
      timeout.cancel();
      if (onProgress != null) channel.setMethodCallHandler(null);
    }
  }
}
