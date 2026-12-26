import 'dart:io';
import 'package:path_provider/path_provider.dart';

// Never display or persist raw extractor output: it can contain signed URLs,
// request headers and paths from the local machine.
enum DownloadIssue {
  verification('YouTube требует входа для проверки «Я не робот».', pause: true),
  browser(
    'Не удалось прочитать cookies выбранного браузера. Проверьте профиль или выберите другой браузер.',
    pause: true,
  ),
  limited('Сервис ограничил частоту запросов. Попробуйте позже.', pause: true),
  age('Сервис требует подтверждения возраста.'),
  restricted('Запись закрыта или доступна только подписчикам.'),
  unavailable('Запись удалена или недоступна в вашем регионе.'),
  forbidden('Сервис отклонил запрос (HTTP 403).'),
  network('Не удалось подключиться к сервису. Проверьте сеть.'),
  timeout('Истекло время ожидания загрузки.'),
  space('Недостаточно места на диске.', pause: true),
  format('Нет доступного аудиоформата для этой записи.'),
  conversion('FFmpeg не удалось обработать аудио.'),
  output('Загрузчик не создал поддерживаемый аудиофайл.'),
  unknown('Загрузчик не смог получить аудио.');

  final String message;
  final bool pause;
  const DownloadIssue(this.message, {this.pause = false});

  static DownloadIssue classify(String text) {
    final error = text.toLowerCase();
    if (error.contains('no space left on device') ||
        error.contains('disk full')) {
      return space;
    }
    if (error.contains('not a bot') && error.contains('sign in')) {
      return verification;
    }
    if (error.contains('cookies database') ||
        error.contains('cookie database') ||
        error.contains('failed to load cookies') ||
        error.contains('failed to decrypt with dpapi') ||
        error.contains('could not find local state file') ||
        error.contains('could not copy firefox') ||
        error.contains('cookies.sqlite') ||
        error.contains('database is locked')) {
      return browser;
    }
    if (error.contains('http error 429') ||
        error.contains('too many requests') ||
        error.contains('rate-limited')) {
      return limited;
    }
    if (error.contains('confirm your age') ||
        error.contains('age-restricted')) {
      return age;
    }
    if (error.contains('private video') ||
        error.contains('members-only') ||
        error.contains('join this channel')) {
      return restricted;
    }
    if (error.contains('http error 403')) return forbidden;
    if (error.contains('timed out') || error.contains('timeout')) {
      return timeout;
    }
    if (error.contains('network is unreachable') ||
        error.contains('connection reset') ||
        error.contains('unable to resolve') ||
        error.contains('name resolution') ||
        error.contains('failed to resolve')) {
      return network;
    }
    if (error.contains('not available in your country') ||
        error.contains('video unavailable') ||
        error.contains('video has been removed')) {
      return unavailable;
    }
    if (error.contains('requested format is not available') ||
        error.contains('no video formats')) {
      return format;
    }
    if (error.contains('postprocessing:') || error.contains('ffmpeg exited')) {
      return conversion;
    }
    return unknown;
  }
}

class DownloadFailure extends FormatException {
  final DownloadIssue issue;
  DownloadFailure(this.issue) : super(issue.message);
}

Future<void> logDownloadFailure(
  Uri source,
  DownloadIssue issue, {
  Directory? directory,
}) async {
  final video = source.queryParameters['v'];
  final id = video != null && RegExp(r'^[\w-]{11}$').hasMatch(video)
      ? video
      : '-';
  final line =
      '${DateTime.now().toUtc().toIso8601String()} ${source.host} $id ${issue.name}';
  try {
    final dir = directory ?? await getApplicationSupportDirectory();
    final log = File('${dir.path}/downloads.log');
    final rotate = await log.exists() && await log.length() >= 256 * 1024;
    await log.writeAsString(
      '$line\n',
      mode: rotate ? FileMode.write : FileMode.append,
    );
  } on Exception {
    // Logging must not hide the original error or stop the import.
  }
}
