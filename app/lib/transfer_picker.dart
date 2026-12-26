import 'package:flutter/material.dart';
import 'archive.dart';
import 'design.dart';
import 'peer.dart';
import 'storage.dart';

enum TransferMode { device, invitation, archive, send }

Future<TransferCatalog?> pickTransfer(
  BuildContext context,
  String title,
  TransferCatalog catalog,
  Archive archive,
  TransferMode mode,
) async {
  if (mode != TransferMode.send) await archive.checkLocalFiles(catalog.songs);
  if (!context.mounted) return null;
  return showDialog<TransferCatalog>(
    context: context,
    builder: (_) => TransferPicker(title, catalog, archive, mode),
  );
}

class TransferPicker extends StatefulWidget {
  final String title;
  final TransferCatalog catalog;
  final Archive archive;
  final TransferMode mode;
  const TransferPicker(
    this.title,
    this.catalog,
    this.archive,
    this.mode, {
    super.key,
  });
  @override
  State<TransferPicker> createState() => _TransferPickerState();
}

class _Choice {
  final String label, details;
  final Set<String> ids;
  final String? playlist;
  _Choice(this.label, this.ids, {this.details = '', this.playlist});
}

class _TransferPickerState extends State<TransferPicker> {
  final selected = <String>{}, playlists = <String>{};
  final search = TextEditingController();
  late final songs = {for (final s in widget.catalog.songs) s.id: s};
  late final local = sending ? <String, Song>{} : {...widget.archive.local};
  late final sizes = {
    for (final s in songs.values) s.id: s.transferSize(local[s.id]),
  };
  late final complete = {
    for (final s in songs.values)
      if (!s.needsTransfer(local[s.id])) s.id,
  };
  bool get sending => widget.mode == TransferMode.send;
  bool get syncing =>
      widget.mode == TransferMode.device || widget.mode == TransferMode.archive;
  final tabs = ['Треки', 'Плейлисты', 'Теги', 'Исполнители', 'Альбомы'];
  int tab = 0;
  late List<_Choice> choices = _choices();

  @override
  void initState() {
    super.initState();
    if (widget.mode == TransferMode.invitation) _all(true);
  }

  @override
  void dispose() {
    search.dispose();
    super.dispose();
  }

  List<_Choice> _choices() {
    final result = switch (tab) {
      0 => [
        for (final song in songs.values)
          _Choice(
            song.title,
            {song.id},
            details: [
              for (final kind in song.missing(local[song.id]))
                if (local.containsKey(song.id))
                  kind == Attachment.cover
                      ? 'Обновить обложку'
                      : 'Догрузить видео'
                else
                  kind.label,
              if (song.artist.isNotEmpty) song.artist,
              if (song.album.isNotEmpty) song.album,
              for (final tag in song.tags) '#$tag',
            ].join(' · '),
          ),
      ],
      1 => [
        for (final list in widget.catalog.playlists.entries)
          _Choice(list.key, list.value, playlist: list.key),
      ],
      _ => [
        for (final group in groupSongs(songs.values, switch (tab) {
          2 => LibraryView.tags,
          3 => LibraryView.artists,
          _ => LibraryView.albums,
        }).values)
          _Choice(group.label, group.tracks.map((s) => s.id).toSet()),
      ],
    };
    return result
      ..sort((a, b) => a.label.toLowerCase().compareTo(b.label.toLowerCase()));
  }

  void _all(bool on) {
    selected.clear();
    playlists.clear();
    if (on) {
      selected.addAll(songs.keys);
      playlists.addAll(widget.catalog.playlists.keys);
    }
  }

  bool? _checked(_Choice choice) {
    final count = choice.ids.where(selected.contains).length;
    if (count == 0) return false;
    if (count == choice.ids.length &&
        (choice.playlist == null || playlists.contains(choice.playlist))) {
      return true;
    }
    return null;
  }

  void _change(Iterable<_Choice> choices, bool add) {
    setState(() {
      final before = !add && tab == 1 ? selected.toSet() : null;
      for (final choice in choices) {
        final name = choice.playlist;
        if (add) {
          selected.addAll(choice.ids);
          if (name != null) playlists.add(name);
        } else {
          selected.removeAll(choice.ids);
          if (name != null) playlists.remove(name);
        }
      }
      if (before != null) {
        for (final name in playlists) {
          selected.addAll(
            widget.catalog.playlists[name]!.where(before.contains),
          );
        }
      }
      playlists.removeWhere(
        (name) => !widget.catalog.playlists[name]!.any(selected.contains),
      );
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final query = search.text.trim().toLowerCase();
    final filtered = query.isEmpty
        ? choices
        : choices
              .where(
                (c) => '${c.label} ${c.details}'.toLowerCase().contains(query),
              )
              .toList();
    final all =
        selected.length == songs.length &&
        playlists.length == widget.catalog.playlists.length;
    final checked =
        filtered.isNotEmpty && filtered.every((c) => _checked(c) == true);
    final missing = selected.where((id) => !complete.contains(id)).toList();
    final size = missing.every((id) => sizes[id] != null)
        ? missing.fold<int>(0, (sum, id) => sum + sizes[id]!)
        : null;
    final updates = missing.where(local.containsKey).length;
    final canStart =
        missing.isNotEmpty ||
        playlists.any(
          (name) => widget.catalog.playlists[name]!.any(
            (id) =>
                selected.contains(id) &&
                !(widget.archive.playlists[name]?.contains(id) ?? false),
          ),
        );
    final compact = MediaQuery.sizeOf(context).width < 600;
    final pad = compact ? 14.0 : 24.0;
    final info = [
      if (syncing) 'Треки, обложки, видео и плейлисты. Без удалений.',
      if (sending)
        'Доступ к выбранным трекам, их обложкам, видео и плейлистам.',
      if (widget.mode == TransferMode.invitation)
        'Оставьте окно передачи открытым на отправителе.',
      if (!sending &&
          widget.mode != TransferMode.archive &&
          widget.archive.server != null)
        'Новые файлы также попадут в домашний архив.',
    ].join(' ');
    return Dialog(
      insetPadding: EdgeInsets.all(compact ? 4 : 24),
      clipBehavior: Clip.antiAlias,
      child: SizedBox(
        width: 790,
        height: 760,
        child: LayoutBuilder(
          builder: (ctx, bounds) {
            final short = bounds.maxHeight < 490;
            final typing = MediaQuery.viewInsetsOf(ctx).bottom > 0;
            return Column(
              children: [
                if (!short)
                  Padding(
                    padding: EdgeInsets.fromLTRB(pad, 12, 8, 6),
                    child: Row(
                      children: [
                        const Icon(Icons.swap_horiz_rounded, color: lilac),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Text(
                            widget.title,
                            style: theme.textTheme.titleLarge,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        IconButton(
                          tooltip: 'Закрыть',
                          icon: const Icon(Icons.close),
                          onPressed: () => Navigator.pop(context),
                        ),
                      ],
                    ),
                  ),
                if (!short || !typing && bounds.maxHeight > 340)
                  Padding(
                    padding: EdgeInsets.symmetric(horizontal: pad),
                    child: Material(
                      color: theme.colorScheme.secondaryContainer,
                      borderRadius: BorderRadius.circular(16),
                      child: CheckboxListTile(
                        contentPadding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 4,
                        ),
                        title: Text(
                          syncing ? 'Полная синхронизация' : 'Выбрать всё',
                          style: const TextStyle(fontWeight: FontWeight.w600),
                        ),
                        subtitle: short
                            ? null
                            : Text(info, style: theme.textTheme.bodySmall),
                        value: songs.isNotEmpty && all,
                        onChanged: songs.isEmpty
                            ? null
                            : (v) => setState(() => _all(v!)),
                      ),
                    ),
                  ),
                if (!short || !typing && bounds.maxHeight > 260)
                  SizedBox(
                    height: short ? 48 : 58,
                    child: ListView.separated(
                      padding: EdgeInsets.symmetric(horizontal: pad),
                      scrollDirection: Axis.horizontal,
                      itemCount: tabs.length,
                      separatorBuilder: (_, _) => const SizedBox(width: 6),
                      itemBuilder: (_, index) => ChoiceChip(
                        label: Text(tabs[index]),
                        visualDensity: compact ? VisualDensity.compact : null,
                        labelPadding: compact
                            ? const EdgeInsets.symmetric(horizontal: 3)
                            : null,
                        showCheckmark: false,
                        selected: tab == index,
                        onSelected: (_) => setState(() {
                          tab = index;
                          search.clear();
                          choices = _choices();
                        }),
                      ),
                    ),
                  ),
                Padding(
                  padding: EdgeInsets.symmetric(horizontal: pad, vertical: 4),
                  child: Row(
                    children: [
                      if (short)
                        IconButton(
                          tooltip: 'Закрыть',
                          icon: const Icon(Icons.close),
                          onPressed: () => Navigator.pop(context),
                        ),
                      Expanded(
                        child: TextField(
                          controller: search,
                          onChanged: (_) => setState(() {}),
                          decoration: InputDecoration(
                            hintText: 'Поиск · ${tabs[tab]}',
                            prefixIcon: const Icon(Icons.search),
                            suffixIcon: query.isEmpty
                                ? null
                                : IconButton(
                                    onPressed: () => setState(search.clear),
                                    icon: const Icon(Icons.close),
                                    tooltip: 'Очистить поиск',
                                  ),
                          ),
                        ),
                      ),
                      IconButton(
                        tooltip: checked
                            ? 'Снять выбор с найденных'
                            : 'Выбрать найденные',
                        onPressed: filtered.isEmpty
                            ? null
                            : () => _change(filtered, !checked),
                        icon: Icon(checked ? Icons.deselect : Icons.select_all),
                      ),
                    ],
                  ),
                ),
                Expanded(
                  child: filtered.isEmpty
                      ? Center(
                          child: Text(
                            tab == 1 && choices.isEmpty
                                ? 'Нет доступных плейлистов'
                                : 'Ничего не найдено',
                          ),
                        )
                      : ListView.builder(
                          key: ValueKey((tab, query)),
                          itemCount: filtered.length,
                          padding: EdgeInsets.symmetric(horizontal: pad - 8),
                          itemBuilder: (_, index) {
                            final c = filtered[index];
                            final here = sending
                                ? 0
                                : c.ids.where(complete.contains).length;
                            final status = [
                              if (tab != 0) 'Треков: ${c.ids.length}',
                              if (here > 0)
                                tab == 0 ? 'На устройстве' : 'Локально: $here',
                              if (c.details.isNotEmpty) c.details,
                              if (tab == 0 &&
                                  sizes[c.ids.first] != null &&
                                  here == 0)
                                sizeLabel(sizes[c.ids.first]!),
                            ].join(' · ');
                            return CheckboxListTile(
                              title: Text(
                                c.label,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                              subtitle: status.isEmpty
                                  ? null
                                  : Text(
                                      status,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                    ),
                              tristate: true,
                              value: _checked(c),
                              onChanged: (_) =>
                                  _change([c], _checked(c) != true),
                            );
                          },
                        ),
                ),
                if (bounds.maxHeight > 210) ...[
                  const Divider(height: 1),
                  Padding(
                    padding: EdgeInsets.symmetric(
                      horizontal: pad,
                      vertical: 10,
                    ),
                    child: Row(
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                'Выбрано: ${selected.length} из ${songs.length}',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: theme.textTheme.labelLarge,
                              ),
                              Text(
                                [
                                  if (!sending && missing.length != updates)
                                    'Новых: ${missing.length - updates}',
                                  if (updates > 0) 'Догрузить: $updates',
                                  if (size != null) sizeLabel(size),
                                  if (playlists.isNotEmpty)
                                    'Плейлистов: ${playlists.length}',
                                ].join(' · '),
                                style: theme.textTheme.bodySmall,
                              ),
                            ],
                          ),
                        ),
                        if (selected.isNotEmpty)
                          IconButton(
                            tooltip: 'Сбросить выбор',
                            onPressed: () => setState(() => _all(false)),
                            icon: const Icon(Icons.clear_all),
                          ),
                        FilledButton(
                          onPressed: canStart
                              ? () => Navigator.pop(
                                  context,
                                  widget.catalog.subset(selected, playlists),
                                )
                              : null,
                          child: Text(
                            sending
                                ? 'Создать QR'
                                : missing.isEmpty && selected.isNotEmpty
                                ? (canStart ? 'Добавить' : 'Уже есть')
                                : 'Скачать',
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ],
            );
          },
        ),
      ),
    );
  }
}
