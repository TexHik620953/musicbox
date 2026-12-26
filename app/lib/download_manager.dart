import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'browser_picker.dart';
import 'design.dart';
import 'downloads.dart';
import 'music_links.dart';
import 'recording_picker.dart';
import 'storage.dart';

Future<void> showDownloads(BuildContext context, DownloadQueue queue) =>
    showDialog<void>(context: context, builder: (_) => DownloadManager(queue));

String _amount(int received, int? total) => [
  sizeLabel(received),
  if (total != null) 'из ${sizeLabel(total)}',
].join(' ');

class DownloadIndicator extends StatelessWidget {
  final DownloadQueue queue;
  final VoidCallback? onTap;
  const DownloadIndicator(this.queue, this.onTap, {super.key});

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: queue,
    builder: (_, _) {
      final batch = queue.pending;
      if (batch == null && !queue.hasErrors) return const SizedBox.shrink();
      return IconButton(
        tooltip: 'Загрузки',
        onPressed: onTap,
        icon: batch == null
            ? Icon(
                Icons.error_outline,
                color: Theme.of(context).colorScheme.error,
              )
            : Stack(
                alignment: Alignment.center,
                children: [
                  SizedBox.square(
                    dimension: 24,
                    child: CircularProgressIndicator(
                      value: batch.progress,
                      strokeWidth: 2,
                      backgroundColor: Colors.white24,
                    ),
                  ),
                  Icon(
                    queue.paused ? Icons.pause : Icons.arrow_downward,
                    size: 16,
                  ),
                ],
              ),
      );
    },
  );
}

class DownloadManager extends StatefulWidget {
  final DownloadQueue queue;
  const DownloadManager(this.queue, {super.key});
  @override
  State<DownloadManager> createState() => _DownloadManagerState();
}

class _DownloadManagerState extends State<DownloadManager> {
  DownloadQueue get queue => widget.queue;
  final collapsed = <DownloadBatch>{};

  Future<void> _choose(
    DownloadBatch batch,
    DownloadItem item, {
    YouTubeBrowser browser = YouTubeBrowser.none,
  }) async {
    final entry = await chooseRecording(
      context,
      queue.archive,
      item.entry!,
      browser: browser,
    );
    if (mounted && entry != null) {
      queue.replaceRecording(batch, item, entry, browser: browser);
    }
  }

  Future<void> _verification(DownloadBatch batch) async {
    if (!mounted ||
        !batch.finished ||
        batch.verificationItems.isEmpty ||
        !queue.batches.contains(batch) ||
        ModalRoute.isCurrentOf(context) != true) {
      return;
    }
    batch.verificationShown = true;
    final blocked = batch.verificationItems.toList();
    final first = blocked.first;
    var browser = YouTubeBrowser.none;
    final action = await showDialog<String>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, update) => AlertDialog(
          scrollable: true,
          title: Text(
            first.browserError ? 'Профиль недоступен' : 'YouTube просит войти',
          ),
          content: SizedBox(
            width: 440,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  '«${first.title}»${blocked.length == 1 ? '' : ' и ещё ${blocked.length - 1}'}',
                ),
                const SizedBox(height: 12),
                Text(
                  first.browserError
                      ? 'Загрузчик не смог прочитать cookies: ${first.usedBrowser ?? 'профиль недоступен'}. Попробуйте другой браузер.'
                      : 'YouTube просит подтвердить, что вы не робот, но не передал капчу для показа в MusicBox.',
                ),
                if (YouTubeBrowser.supported) ...[
                  if (!first.browserError) ...[
                    const SizedBox(height: 8),
                    Text(
                      first.usedBrowser == null
                          ? 'Выберите браузер, в котором вы вошли в YouTube.'
                          : 'Вход через ${first.usedBrowser} не помог. Проверьте профиль или выберите другой браузер.',
                    ),
                  ],
                  const SizedBox(height: 20),
                  BrowserPicker(
                    browser,
                    onChanged: (value) => update(() => browser = value),
                  ),
                ],
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Позже'),
            ),
            TextButton(
              onPressed: () => Navigator.pop(ctx, 'choose'),
              child: const Text('Выбрать запись'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, 'retry'),
              child: const Text('Повторить'),
            ),
          ],
        ),
      ),
    );
    if (!mounted || action == null) return;
    if (action == 'choose') {
      await _choose(batch, first, browser: browser);
    } else {
      queue.retryYouTube(batch, browser: browser);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final compact = MediaQuery.sizeOf(context).width < 600;
    return Dialog(
      insetPadding: EdgeInsets.all(compact ? 4 : 24),
      clipBehavior: Clip.antiAlias,
      child: SizedBox(
        width: 760,
        height: 720,
        child: ListenableBuilder(
          listenable: queue,
          builder: (_, _) {
            final batches = [
              ...queue.batches.where((b) => !b.finished),
              ...queue.batches.reversed.where((b) => b.finished),
            ];
            final current = queue.current;
            final blocked = batches
                .where(
                  (b) =>
                      b.finished &&
                      !b.verificationShown &&
                      b.verificationItems.isNotEmpty,
                )
                .firstOrNull;
            if (blocked != null) {
              WidgetsBinding.instance.addPostFrameCallback((_) {
                if (!blocked.verificationShown) _verification(blocked);
              });
            }
            return Column(
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(18, 12, 8, 6),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          'Загрузки',
                          style: theme.textTheme.titleLarge,
                        ),
                      ),
                      if (queue.active)
                        IconButton(
                          tooltip: queue.paused ? 'Продолжить' : 'Пауза',
                          onPressed: queue.togglePause,
                          icon: Icon(
                            queue.paused
                                ? Icons.play_arrow_rounded
                                : Icons.pause_rounded,
                            color: mint,
                          ),
                        ),
                      if (batches.any(
                        (b) =>
                            b.finished &&
                            b.failed == 0 &&
                            b.playlistError == null,
                      ))
                        IconButton(
                          tooltip: 'Очистить завершённые',
                          icon: const Icon(Icons.cleaning_services_outlined),
                          onPressed: queue.clearFinished,
                        ),
                      IconButton(
                        tooltip: 'Свернуть',
                        icon: const Icon(Icons.close),
                        onPressed: () => Navigator.pop(context),
                      ),
                    ],
                  ),
                ),
                if (queue.active)
                  Container(
                    margin: const EdgeInsets.fromLTRB(14, 0, 14, 8),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 12,
                    ),
                    decoration: BoxDecoration(
                      color: theme.colorScheme.secondaryContainer,
                      borderRadius: BorderRadius.circular(16),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Text(
                          queue.pauseAfterTrack
                              ? 'Пауза после текущего трека'
                              : queue.paused
                              ? 'Загрузка приостановлена'
                              : current?.title ?? 'Обновляем библиотеку',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.titleMedium,
                        ),
                        if (current != null) ...[
                          const SizedBox(height: 8),
                          LinearProgressIndicator(
                            value:
                                current.progress ?? (queue.paused ? 0 : null),
                            borderRadius: BorderRadius.circular(8),
                          ),
                          const SizedBox(height: 6),
                          Text(
                            [
                              if (current.source != null) current.source!,
                              if (current.state == DownloadState.searching ||
                                  current.state == DownloadState.verifying ||
                                  current.state == DownloadState.cover ||
                                  current.state == DownloadState.lyrics)
                                current.state.label
                              else if (current.progress != null)
                                '${(current.progress! * 100).floor()}%',
                              if (current.total != null || current.received > 0)
                                _amount(current.received, current.total),
                              if (queue.speed > 0)
                                '${sizeLabel(queue.speed)}/с',
                            ].join(' · '),
                            style: theme.textTheme.bodySmall,
                          ),
                        ],
                        const SizedBox(height: 4),
                        Text(
                          'Можно свернуть окно. Оставьте MusicBox открытым.',
                          style: theme.textTheme.bodySmall,
                        ),
                      ],
                    ),
                  ),
                Expanded(
                  child: batches.isEmpty
                      ? const Center(child: Text('Очередь загрузок пуста'))
                      : CustomScrollView(
                          slivers: [
                            for (final batch in batches) ...[
                              SliverToBoxAdapter(child: _batch(batch, theme)),
                              if (!collapsed.contains(batch))
                                SliverList.builder(
                                  itemCount: batch.items.length,
                                  itemBuilder: (_, i) =>
                                      _item(batch, batch.items[i], theme),
                                ),
                            ],
                            const SliverToBoxAdapter(
                              child: SizedBox(height: 16),
                            ),
                          ],
                        ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }

  Widget _batch(DownloadBatch batch, ThemeData theme) {
    final errors = batch.failed > 0 || batch.playlistError != null;
    final label = batch.finished
        ? errors
              ? 'С ошибками'
              : batch.cancelled > 0
              ? 'Остановлено'
              : 'Готово'
        : batch != queue.pending
        ? 'В очереди'
        : queue.paused
        ? 'Пауза'
        : 'Загрузка';
    return Material(
      color: theme.colorScheme.surfaceContainerHighest.withValues(alpha: .45),
      child: InkWell(
        onTap: () => setState(() {
          if (!collapsed.remove(batch)) collapsed.add(batch);
        }),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 10, 8, 10),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(
                    collapsed.contains(batch)
                        ? Icons.expand_more
                        : Icons.expand_less,
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      batch.name,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.titleMedium,
                    ),
                  ),
                  if (batch.finished) ...[
                    if (errors || batch.cancelled > 0)
                      IconButton(
                        tooltip: 'Повторить незавершённые',
                        onPressed: () => queue.retry(batch),
                        icon: const Icon(Icons.refresh),
                      ),
                    IconButton(
                      tooltip: 'Убрать из истории',
                      onPressed: () => queue.remove(batch),
                      icon: const Icon(Icons.clear),
                    ),
                  ] else
                    IconButton(
                      tooltip: 'Отменить подборку',
                      onPressed: batch.items.any((i) => i.cancellable)
                          ? () => queue.cancel(batch)
                          : null,
                      icon: const Icon(Icons.stop_circle_outlined),
                    ),
                ],
              ),
              Text(
                [
                  '$label · ${batch.ready} из ${batch.items.length}',
                  _amount(batch.bytes, batch.size),
                  if (batch.playlists.isNotEmpty)
                    'Плейлистов: ${batch.playlists.length}',
                  if (batch.failed > 0) 'Ошибок: ${batch.failed}',
                  if (batch.cancelled > 0) 'Отменено: ${batch.cancelled}',
                ].join(' · '),
                style: theme.textTheme.bodySmall,
              ),
              if (batch.playlistError != null)
                Text(
                  batch.playlistError!,
                  style: TextStyle(color: theme.colorScheme.error),
                ),
              if (batch.finished && batch.verificationItems.isNotEmpty)
                TextButton.icon(
                  onPressed: () => _verification(batch),
                  icon: const Icon(Icons.person_outline, size: 16),
                  label: const Text('Проверка YouTube'),
                ),
              if (batch.importing &&
                  batch.finished &&
                  (errors || batch.cancelled > 0))
                TextButton.icon(
                  onPressed: () => Clipboard.setData(
                    ClipboardData(
                      text: batch.items
                          .where((i) => i.retryable)
                          .map((i) => i.entry!.description)
                          .join('\n'),
                    ),
                  ),
                  icon: const Icon(Icons.copy, size: 16),
                  label: Text(
                    'Скопировать недостающие · ${batch.failed + batch.cancelled}',
                  ),
                ),
              const SizedBox(height: 8),
              LinearProgressIndicator(
                value: batch.progress,
                color: errors ? theme.colorScheme.error : lilac,
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _item(DownloadBatch batch, DownloadItem item, ThemeData theme) {
    final receiving = item.state == DownloadState.receiving;
    final canChoose =
        item.entry?.link != null &&
        item.entry?.coverOnly != true &&
        item.retryable &&
        batch.finished;
    return ListTile(
      onTap: canChoose ? () => _choose(batch, item) : null,
      leading: Icon(
        switch (item.state) {
          DownloadState.cancelled => Icons.block,
          DownloadState.failed => Icons.error_outline,
          DownloadState.local => Icons.offline_pin_outlined,
          DownloadState.done => Icons.check_circle_outline,
          DownloadState.verifying => Icons.verified_user_outlined,
          DownloadState.cover => Icons.image_outlined,
          DownloadState.lyrics => Icons.lyrics_outlined,
          DownloadState.searching => Icons.search,
          DownloadState.receiving =>
            queue.paused && !queue.pauseAfterTrack
                ? Icons.pause
                : Icons.downloading,
          DownloadState.queued => Icons.schedule,
        },
        color: item.error != null
            ? theme.colorScheme.error
            : item.ready
            ? mint
            : muted,
      ),
      title: Text(item.title, maxLines: 1, overflow: TextOverflow.ellipsis),
      subtitle: Text(
        [
          if (item.artist.isNotEmpty) item.artist,
          if (item.source != null) item.source!,
          if (item.error != null)
            item.error!
          else if (receiving && queue.paused && !queue.pauseAfterTrack)
            'Пауза'
          else
            item.state.label,
          if (item.videoStatus != null) item.videoStatus!,
          if (item.coverStatus != null) item.coverStatus!,
          if (item.lyricsStatus != null) item.lyricsStatus!,
          if (receiving && (item.received > 0 || item.total != null))
            _amount(item.received, item.total)
          else if ((item.total ?? 0) > 0)
            sizeLabel(item.total!),
          if (canChoose) 'Нажмите для выбора записи',
        ].join(' · '),
      ),
      trailing: item.cancellable
          ? IconButton(
              tooltip: 'Отменить трек',
              icon: const Icon(Icons.close),
              onPressed: () => queue.cancel(batch, item),
            )
          : item.retryable && batch.finished
          ? IconButton(
              tooltip: 'Повторить трек',
              icon: const Icon(Icons.refresh),
              onPressed: () => queue.retry(batch, item),
            )
          : null,
    );
  }
}
