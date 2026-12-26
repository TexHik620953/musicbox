import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'archive.dart';

const ink = Color(0xff101016);
const panel = Color(0xff191920);
const mint = Color(0xff7aefc1);
const muted = Color(0xffaaa9bd);
const lilac = Color(0xffb6a4ff);

ThemeData musicTheme() {
  final scheme =
      ColorScheme.fromSeed(
        seedColor: mint,
        brightness: Brightness.dark,
      ).copyWith(
        primary: mint,
        onPrimary: ink,
        primaryContainer: const Color(0xff174e43),
        secondary: lilac,
        secondaryContainer: const Color(0xff34304a),
        onSecondaryContainer: Colors.white,
        surface: panel,
        surfaceContainer: panel,
        surfaceContainerLow: panel,
        onSurface: const Color(0xfff6f5fc),
        onSurfaceVariant: muted,
        outlineVariant: const Color(0xff353540),
      );
  final base = ThemeData(
    useMaterial3: true,
    colorScheme: scheme,
    scaffoldBackgroundColor: ink,
  );
  final field = OutlineInputBorder(
    borderSide: BorderSide.none,
    borderRadius: BorderRadius.circular(16),
  );
  return base.copyWith(
    textTheme: base.textTheme.copyWith(
      headlineMedium: const TextStyle(
        fontSize: 31,
        fontWeight: FontWeight.w800,
        letterSpacing: -1.1,
      ),
      titleLarge: const TextStyle(
        fontSize: 21,
        fontWeight: FontWeight.w700,
        letterSpacing: -.45,
      ),
      bodySmall: const TextStyle(fontSize: 13, color: muted),
    ),
    appBarTheme: const AppBarTheme(
      backgroundColor: Colors.transparent,
      scrolledUnderElevation: 0,
    ),
    dialogTheme: const DialogThemeData(backgroundColor: panel),
    cardTheme: CardThemeData(
      clipBehavior: Clip.antiAlias,
      margin: EdgeInsets.zero,
      color: panel,
      elevation: 0,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: const Color(0xff21212b),
      border: field,
      enabledBorder: field,
      focusedBorder: field.copyWith(borderSide: const BorderSide(color: mint)),
      isDense: true,
      contentPadding: const EdgeInsets.all(15),
    ),
    navigationBarTheme: const NavigationBarThemeData(
      backgroundColor: panel,
      indicatorColor: Color(0xff2b483f),
      height: 68,
    ),
    chipTheme: base.chipTheme.copyWith(
      shape: const StadiumBorder(),
      side: BorderSide.none,
      backgroundColor: panel,
      selectedColor: const Color(0xff2e5147),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(minimumSize: const Size(64, 44)),
    ),
    listTileTheme: const ListTileThemeData(
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.all(Radius.circular(14)),
      ),
      contentPadding: EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      horizontalTitleGap: 14,
    ),
  );
}

enum Section {
  library('Моя музыка', Icons.library_music_rounded),
  likes('Избранное', Icons.favorite_rounded),
  lists('Плейлисты', Icons.queue_music_rounded),
  devices('Устройства', Icons.devices_rounded),
  settings('Настройки', Icons.settings_outlined);

  final String label;
  final IconData icon;
  const Section(this.label, this.icon);
}

class Brand extends StatelessWidget {
  const Brand({super.key});
  @override
  Widget build(BuildContext context) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      Image.asset(
        'assets/musicbox.png',
        width: 34,
        height: 34,
        filterQuality: FilterQuality.medium,
        excludeFromSemantics: true,
      ),
      const SizedBox(width: 10),
      const Text(
        'MusicBox',
        style: TextStyle(
          fontSize: 21,
          letterSpacing: -.8,
          fontWeight: FontWeight.w900,
        ),
      ),
    ],
  );
}

class LibraryRail extends StatelessWidget {
  static const width = 228.0;
  final Section active;
  final ValueChanged<Section> select;
  final Archive archive;
  final ValueChanged<String> open;
  final String? playlist;
  const LibraryRail(
    this.active,
    this.select,
    this.archive,
    this.open,
    this.playlist, {
    super.key,
  });
  @override
  Widget build(BuildContext context) {
    final short = MediaQuery.sizeOf(context).height < 720;
    final names = archive.playlists.keys
        .where((s) => s != Archive.favorites)
        .toList();
    return Material(
      color: const Color(0xff15151d),
      child: Container(
        width: width,
        padding: const EdgeInsets.fromLTRB(14, 24, 14, 16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: EdgeInsets.only(left: 12, bottom: short ? 10 : 30),
              child: const FittedBox(fit: BoxFit.scaleDown, child: Brand()),
            ),
            for (final item in Section.values)
              Padding(
                padding: const EdgeInsets.only(bottom: 5),
                child: ListTile(
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(13),
                  ),
                  dense: short,
                  visualDensity: short ? VisualDensity.compact : null,
                  contentPadding: const EdgeInsets.symmetric(horizontal: 14),
                  selected: active == item,
                  selectedColor: mint,
                  selectedTileColor: const Color(0xff203731),
                  leading: Icon(item.icon, size: 21),
                  title: Text(
                    item.label,
                    style: const TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  onTap: () => select(item),
                ),
              ),
            const Divider(height: 36),
            const Padding(
              padding: EdgeInsets.only(left: 14, bottom: 10),
              child: Text(
                'ПЛЕЙЛИСТЫ',
                style: TextStyle(
                  fontWeight: FontWeight.w700,
                  color: muted,
                  letterSpacing: 1.5,
                  fontSize: 11,
                ),
              ),
            ),
            Expanded(
              child: names.isEmpty
                  ? const Padding(
                      padding: EdgeInsets.symmetric(horizontal: 14),
                      child: Text(
                        'Создайте плейлист в меню трека',
                        style: TextStyle(fontSize: 13, color: muted),
                      ),
                    )
                  : ListView.separated(
                      separatorBuilder: (_, _) => const SizedBox(height: 4),
                      itemCount: names.length,
                      itemBuilder: (_, i) => ListTile(
                        dense: true,
                        selected: playlist == names[i],
                        selectedTileColor: const Color(0xff203731),
                        leading: const Icon(
                          Icons.music_note_outlined,
                          size: 18,
                        ),
                        title: Text(
                          names[i],
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        onTap: () => open(names[i]),
                      ),
                    ),
            ),
            if (!short)
              ListTile(
                leading: const Icon(Icons.offline_pin_outlined, color: muted),
                title: const Text('На устройстве'),
                subtitle: Text('Треков: ${archive.local.length}'),
              ),
          ],
        ),
      ),
    );
  }
}

class LibraryWelcome extends StatelessWidget {
  final VoidCallback? pick, connect;
  const LibraryWelcome({super.key, required this.pick, required this.connect});
  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, b) {
      final compact = b.maxWidth < 620;
      final art = CustomPaint(
        painter: const _Record(),
        size: Size.square(compact ? 144 : 248),
      );
      final copy = Column(
        crossAxisAlignment: compact
            ? CrossAxisAlignment.center
            : CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            'Ваша коллекция',
            style: Theme.of(
              context,
            ).textTheme.headlineMedium?.copyWith(fontSize: compact ? 23 : 32),
          ),
          const SizedBox(height: 8),
          Text(
            'Добавьте файлы с устройства или выберите музыку из домашнего архива.',
            textAlign: compact ? TextAlign.center : TextAlign.start,
            style: const TextStyle(color: Color(0xffc4c2da), height: 1.5),
          ),
          const SizedBox(height: 20),
          Wrap(
            spacing: 10,
            runSpacing: 8,
            alignment: compact ? WrapAlignment.center : WrapAlignment.start,
            children: [
              FilledButton.icon(
                onPressed: pick,
                icon: const Icon(Icons.add),
                label: const Text('Добавить музыку'),
              ),
              TextButton.icon(
                onPressed: connect,
                icon: const Icon(Icons.dns_outlined),
                label: const Text('Из архива'),
              ),
            ],
          ),
        ],
      );
      return SingleChildScrollView(
        child: Container(
          width: double.infinity,
          padding: EdgeInsets.all(compact ? 20 : 32),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(26),
            gradient: const LinearGradient(
              colors: [Color(0xff222232), Color(0xff30284d)],
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
            ),
          ),
          child: compact
              ? Column(children: [art, const SizedBox(height: 14), copy])
              : Row(
                  children: [
                    Expanded(child: copy),
                    art,
                  ],
                ),
        ),
      );
    },
  );
}

class _Record extends CustomPainter {
  const _Record();
  @override
  void paint(Canvas c, Size size) {
    final r = size.shortestSide * .4;
    final center = size.center(Offset.zero) + Offset(r * .13, 0);
    c.save();
    c.translate(center.dx, center.dy);
    c.rotate(-.23);
    c.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromCenter(
          center: Offset(-r * .23, 0),
          width: r * 2,
          height: r * 2,
        ),
        Radius.circular(r * .15),
      ),
      Paint()
        ..shader = const LinearGradient(
          colors: [lilac, Color(0xff7869dc)],
        ).createShader(Rect.fromCircle(center: Offset.zero, radius: r)),
    );
    c.drawCircle(
      Offset.zero,
      r,
      Paint()
        ..shader = const SweepGradient(
          colors: [ink, Color(0xff414052), ink, ink, Color(0xff474659), ink],
        ).createShader(Rect.fromCircle(center: Offset.zero, radius: r)),
    );
    final groove = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = .65
      ..color = Colors.white12;
    for (int i = 0; i < 18; i++) {
      c.drawCircle(Offset.zero, r * (.4 + i * .033), groove);
    }
    c.drawCircle(Offset.zero, r * .36, Paint()..color = mint);
    c.drawCircle(Offset.zero, r * .06, Paint()..color = ink);
    c.drawArc(
      Rect.fromCircle(center: Offset.zero, radius: r * .26),
      math.pi * .1,
      math.pi * .7,
      false,
      groove
        ..color = Colors.black38
        ..strokeWidth = 2,
    );
    c.restore();
  }

  @override
  bool shouldRepaint(_Record oldDelegate) => false;
}
