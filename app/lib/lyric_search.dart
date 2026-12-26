import 'package:flutter/material.dart';
import 'archive.dart';
import 'lyrics.dart';

String lyricTitle(Song song) => song.title == song.name
    ? song.title.replaceFirst(RegExp(r'\.[^.]+$'), '')
    : song.title;

class LyricSearch extends StatefulWidget {
  final Song song;
  final Duration duration;
  final bool replace;
  const LyricSearch(
    this.song,
    this.duration, {
    super.key,
    required this.replace,
  });
  @override
  State<LyricSearch> createState() => _LyricSearchState();
}

class _LyricSearchState extends State<LyricSearch> {
  late String title = lyricTitle(widget.song),
      artist = widget.song.artists.firstOrNull ?? '';
  bool loading = false;
  String? status;
  List<LyricMatch> hits = [];
  Future<void> search() async {
    if (loading || title.trim().isEmpty) {
      return;
    }
    FocusScope.of(context).unfocus();
    setState(() {
      loading = true;
      hits = [];
      status = null;
    });
    try {
      hits = await findLyrics(title, artist, widget.duration);
      if (hits.isEmpty) {
        status = 'Нет текстов с метками времени. Попробуйте уточнить запрос.';
      }
    } on Exception {
      status =
          'Не удалось связаться с LRCLIB. Проверьте сеть и повторите поиск.';
    } finally {
      if (mounted) {
        setState(() => loading = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 20),
    title: const Text('Текст из LRCLIB'),
    content: SizedBox(
      width: 440,
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            TextFormField(
              initialValue: title,
              enabled: !loading,
              onChanged: (s) => title = s,
              decoration: const InputDecoration(hintText: 'Название'),
              textInputAction: TextInputAction.next,
            ),
            const SizedBox(height: 12),
            TextFormField(
              initialValue: artist,
              enabled: !loading,
              onChanged: (s) => artist = s,
              decoration: const InputDecoration(hintText: 'Исполнитель'),
              onFieldSubmitted: (_) => search(),
            ),
            const SizedBox(height: 12),
            if (loading) const LinearProgressIndicator(),
            if (status != null) Text(status!),
            if (hits.isNotEmpty)
              Text(
                widget.replace
                    ? 'Выберите текст для замены текущего LRC'
                    : 'Выберите текст для сохранения',
              ),
            for (final hit in hits)
              ListTile(
                title: Text(hit.title),
                subtitle: Text(
                  [
                    hit.artist,
                    hit.album,
                  ].where((s) => s.isNotEmpty).join(' · '),
                ),
                trailing: Text(
                  '${hit.seconds ~/ 60}:${(hit.seconds % 60).toString().padLeft(2, '0')}',
                ),
                onTap: () => Navigator.pop(context, hit),
              ),
          ],
        ),
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Закрыть'),
      ),
      FilledButton(
        onPressed: loading ? null : search,
        child: const Text('Найти'),
      ),
    ],
  );
}
