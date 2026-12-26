import 'package:flutter/material.dart';
import 'archive.dart';
import 'playback.dart';

Color _tagColor(BuildContext context, String name) {
  final hue = name.toLowerCase().runes.fold<int>(
    0,
    (hash, rune) => (hash * 31 + rune) % 360,
  );
  return HSLColor.fromAHSL(
    1,
    hue.toDouble(),
    .70,
    Theme.of(context).brightness == Brightness.dark ? 0.76 : 0.32,
  ).toColor();
}

class TagBadge extends StatelessWidget {
  final String name;
  final VoidCallback onTap;
  final bool selected;
  const TagBadge(
    this.name, {
    super.key,
    required this.onTap,
    this.selected = false,
  });
  @override
  Widget build(BuildContext context) {
    final color = _tagColor(context, name);
    return Material(
      color: color.withValues(alpha: selected ? 0.24 : 0.11),
      clipBehavior: Clip.antiAlias,
      borderRadius: BorderRadius.circular(8),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(8),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                selected ? Icons.check : Icons.tag_rounded,
                size: 15,
                color: color,
              ),
              const SizedBox(width: 3),
              Flexible(
                child: Text(
                  name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontWeight: FontWeight.w600,
                    color: color,
                    fontSize: 13,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class TagEditor extends StatefulWidget {
  final Song song;
  final List<String> suggestions;
  const TagEditor(this.song, this.suggestions, {super.key});
  @override
  State<TagEditor> createState() => _TagEditorState();
}

class _TagEditorState extends State<TagEditor> {
  final input = TextEditingController();
  late List<String> selected = widget.song.tags;
  List<String> get combined =>
      tagNames([...selected, ...input.text.split(RegExp(r'[,;\n]'))]);
  void add() {
    setState(() {
      selected = combined;
      input.clear();
    });
  }

  @override
  void dispose() {
    input.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final chosen = selected.map((s) => s.toLowerCase()).toSet();
    final suggestions = widget.suggestions
        .where(
          (s) =>
              !chosen.contains(s.toLowerCase()) &&
              s.toLowerCase().contains(input.text.trim().toLowerCase()),
        )
        .take(16);
    return AlertDialog(
      title: const Text('Теги трека'),
      content: SizedBox(
        width: 420,
        child: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                widget.song.title,
                style: Theme.of(context).textTheme.titleMedium,
              ),
              const SizedBox(height: 12),
              if (selected.isEmpty)
                const Text('Без тегов')
              else
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    for (final tag in selected)
                      TagBadge(
                        tag,
                        selected: true,
                        onTap: () => setState(
                          () => selected = selected
                              .where((s) => s != tag)
                              .toList(),
                        ),
                      ),
                  ],
                ),
              const SizedBox(height: 16),
              const Text('Новые теги'),
              const SizedBox(height: 8),
              TextField(
                controller: input,
                onChanged: (_) => setState(() {}),
                onSubmitted: (_) => add(),
                decoration: InputDecoration(
                  hintText: 'Рок, тренировка',
                  border: const OutlineInputBorder(),
                  suffixIcon: IconButton(
                    tooltip: 'Добавить',
                    icon: const Icon(Icons.add),
                    onPressed: add,
                  ),
                ),
              ),
              if (suggestions.isNotEmpty) ...[
                const SizedBox(height: 16),
                const Text('Из библиотеки'),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    for (final tag in suggestions)
                      TagBadge(
                        tag,
                        onTap: () => setState(() {
                          selected = [...selected, tag];
                          input.clear();
                        }),
                      ),
                  ],
                ),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Отмена'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(context, combined),
          child: const Text('Сохранить'),
        ),
      ],
    );
  }
}

class GroupBrowser extends StatelessWidget {
  final List<SongGroup> groups;
  final ValueChanged<String> open;
  const GroupBrowser(this.groups, this.open, {super.key});
  @override
  Widget build(BuildContext context) {
    if (groups.first.view == LibraryView.albums) {
      return GridView.builder(
        gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
          maxCrossAxisExtent: 220,
          crossAxisSpacing: 16,
          mainAxisSpacing: 16,
          childAspectRatio: .68,
        ),
        itemCount: groups.length,
        itemBuilder: (_, i) {
          final group = groups[i];
          return InkWell(
            borderRadius: BorderRadius.circular(16),
            onTap: () => open(group.name),
            child: Padding(
              padding: const EdgeInsets.all(8),
              child: LayoutBuilder(
                builder: (ctx, constraints) => Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      child: Center(
                        child: FittedBox(
                          child: Cover(
                            group.tracks.first,
                            size: constraints.maxWidth,
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      group.label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontWeight: FontWeight.w600),
                    ),
                    Text(
                      'Треков: ${group.tracks.length}',
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                  ],
                ),
              ),
            ),
          );
        },
      );
    }
    return ListView.separated(
      separatorBuilder: (_, _) => const SizedBox(height: 6),
      itemCount: groups.length,
      itemBuilder: (context, i) {
        final group = groups[i];
        final isTag = group.view == LibraryView.tags;
        final color = _tagColor(context, group.label);
        return ListTile(
          leading: isTag
              ? CircleAvatar(
                  backgroundColor: color.withValues(alpha: .12),
                  foregroundColor: color,
                  child: const Icon(Icons.tag_rounded),
                )
              : Cover(group.tracks.first),
          title: Text(
            group.label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: isTag
                ? TextStyle(color: color, fontWeight: FontWeight.w600)
                : null,
          ),
          subtitle: Text('Треков: ${group.tracks.length}'),
          trailing: const Icon(Icons.chevron_right),
          onTap: () => open(group.name),
        );
      },
    );
  }
}

class TrackRow extends StatelessWidget {
  final bool canDownload;
  final Song song;
  final int index;
  final bool active, favorite, busy;
  final VoidCallback onTap, onFavorite;
  final VoidCallback? onDownloadExtras;
  final ValueChanged<String> onAction;
  final ValueChanged<String> onTag;
  const TrackRow(
    this.song, {
    super.key,
    required this.index,
    required this.active,
    required this.favorite,
    required this.busy,
    required this.canDownload,
    required this.onTap,
    required this.onFavorite,
    this.onDownloadExtras,
    required this.onAction,
    required this.onTag,
  });
  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, bounds) => _row(context, bounds.maxWidth >= 620),
  );

  Widget _row(BuildContext context, bool desktop) {
    final local = song.file != null;
    final tags = SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(
        children: [
          for (final name in song.tags)
            Padding(
              padding: const EdgeInsets.only(right: 8),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 200),
                child: TagBadge(name, onTap: () => onTag(name)),
              ),
            ),
        ],
      ),
    );
    return InkWell(
      borderRadius: BorderRadius.circular(12),
      onTap: !local && !canDownload ? null : onTap,
      child: Padding(
        padding: EdgeInsets.symmetric(
          vertical: 10,
          horizontal: desktop ? 12 : 6,
        ),
        child: Row(
          children: [
            if (desktop)
              SizedBox(
                width: 38,
                child: Text(
                  '$index',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ),
            Cover(song),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    song.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontWeight: FontWeight.w600,
                      color: active
                          ? Theme.of(context).colorScheme.primary
                          : null,
                    ),
                  ),
                  const SizedBox(height: 3),
                  Text(
                    song.artist.isEmpty
                        ? (local ? 'На устройстве' : 'В архиве')
                        : song.artist,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                  if (!desktop && song.tags.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: tags,
                    ),
                ],
              ),
            ),
            if (desktop) ...[
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (song.album.isNotEmpty)
                      Text(
                        song.album,
                        style: Theme.of(context).textTheme.bodySmall,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    if (song.tags.isNotEmpty && song.album.isNotEmpty)
                      const SizedBox(height: 6),
                    if (song.tags.isNotEmpty) tags,
                  ],
                ),
              ),
              const SizedBox(width: 8),
              SizedBox(
                width: 48,
                child: Text(
                  song.name.split('.').last.toUpperCase(),
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    fontSize: 11,
                    letterSpacing: .7,
                  ),
                ),
              ),
            ],
            if (desktop || !local || active)
              SizedBox(
                width: 24,
                child: !local
                    ? const Icon(Icons.download, size: 20)
                    : active
                    ? const Icon(Icons.graphic_eq, size: 20)
                    : null,
              ),
            IconButton(
              tooltip: favorite ? 'Убрать из избранного' : 'В избранное',
              onPressed: busy ? null : onFavorite,
              icon: Icon(
                favorite ? Icons.favorite : Icons.favorite_border,
                color: favorite ? Colors.pinkAccent : null,
              ),
            ),
            PopupMenuButton<String>(
              tooltip: 'Действия с треком',
              enabled: !busy,
              onSelected: (value) =>
                  value == 'extras' ? onDownloadExtras!() : onAction(value),
              itemBuilder: (_) => [
                if (onDownloadExtras != null)
                  const PopupMenuItem(
                    value: 'extras',
                    child: Text('Догрузить файлы из архива'),
                  ),
                const PopupMenuItem(
                  value: 'tags',
                  child: Text('Изменить теги'),
                ),
                const PopupMenuItem(
                  value: 'edit',
                  child: Text('Изменить исполнителей'),
                ),
                const PopupMenuItem(
                  value: 'playlist',
                  child: Text('Плейлисты'),
                ),
                if (local)
                  const PopupMenuItem(
                    value: 'share',
                    child: Text('Отправить по сети'),
                  ),
                if (song.album.isNotEmpty)
                  const PopupMenuItem(
                    value: 'album',
                    child: Text('Открыть альбом'),
                  ),
                if (local)
                  PopupMenuItem(
                    value: 'delete',
                    child: Text(
                      'Удалить с устройства',
                      style: TextStyle(
                        color: Theme.of(context).colorScheme.error,
                      ),
                    ),
                  ),
                for (final name in song.artists)
                  PopupMenuItem(
                    value: 'artist:$name',
                    child: Text('Перейти: $name'),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
