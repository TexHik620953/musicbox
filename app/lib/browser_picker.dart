import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'youtube_browser.dart';

class BrowserPicker extends StatelessWidget {
  final YouTubeBrowser value;
  final ValueChanged<YouTubeBrowser>? onChanged;
  const BrowserPicker(this.value, {super.key, required this.onChanged});

  Future<void> _pickYandex(BuildContext context) async {
    onChanged!(YouTubeBrowser.none);
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        scrollable: true,
        title: const Text('Яндекс Браузер'),
        content: const Text(
          'Экспериментальная поддержка через Chromium. Выберите папку своего профиля, например «Default» или «Profile 1». Путь указан на странице browser://version в Яндекс Браузере.\n\n'
          'Если профиль несовместим или браузер защищает cookies, вход может не сработать.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Отмена'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Выбрать папку'),
          ),
        ],
      ),
    );
    if (!context.mounted || ok != true) return;
    try {
      final folder = await FilePicker.pickDirectory(
        dialogTitle: 'Профиль Яндекс Браузера',
      );
      if (context.mounted && folder != null) {
        onChanged!(YouTubeBrowser.yandex(folder.toFilePath()));
      }
    } on Exception catch (error) {
      if (!context.mounted) return;
      await showDialog<void>(
        context: context,
        builder: (ctx) => AlertDialog(
          content: Text(
            error is FormatException
                ? error.message
                : 'Не удалось выбрать папку профиля.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Закрыть'),
            ),
          ],
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final yandex = !YouTubeBrowser.choices.contains(value);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        InputDecorator(
          decoration: const InputDecoration(labelText: 'Браузер для YouTube'),
          child: DropdownButtonHideUnderline(
            child: DropdownButton<int>(
              isExpanded: true,
              isDense: true,
              menuMaxHeight: 420,
              value: YouTubeBrowser.choices.indexOf(value),
              items: [
                for (final (i, browser) in YouTubeBrowser.choices.indexed) ...[
                  DropdownMenuItem(
                    value: i,
                    child: Text(browser.label, overflow: TextOverflow.ellipsis),
                  ),
                  if (browser == YouTubeBrowser.chrome)
                    DropdownMenuItem(
                      value: -1,
                      child: Text(
                        yandex ? value.label : 'Яндекс Браузер (эксп.)',
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                ],
              ],
              onChanged: onChanged == null
                  ? null
                  : (index) {
                      if (index == null) return;
                      if (index == -1) {
                        _pickYandex(context);
                      } else {
                        onChanged!(YouTubeBrowser.choices[index]);
                      }
                    },
            ),
          ),
        ),
        if (value != YouTubeBrowser.none) ...[
          const SizedBox(height: 6),
          Text(
            'Только для этой попытки yt-dlp прочитает cookies ${yandex ? 'выбранного' : 'последнего активного'} профиля. Запросы к YouTube могут выполняться от вашего имени.',
            style: Theme.of(context).textTheme.bodySmall,
          ),
        ],
      ],
    );
  }
}
