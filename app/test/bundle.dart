import 'dart:io';
import 'package:musicbox/media_runtime.dart';

// flutter_tester lives in the SDK, outside the installed application.
final bundle = MediaRuntime(
  Directory(
    Platform.environment['MUSICBOX_BUNDLE'] ??
        (Platform.isWindows
            ? 'build/windows/x64/runner/Debug'
            : 'build/linux/x64/debug/bundle'),
  ).absolute,
);
