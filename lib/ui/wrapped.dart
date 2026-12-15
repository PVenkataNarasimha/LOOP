import 'dart:math';

import 'package:material_ui/material_ui.dart';

import '../core/library.dart';
import 'glass.dart';
import 'screens.dart';

String listenTime(int ms) {
  final m = ms ~/ 60000;
  if (m < 60) return '$m min';
  final h = m ~/ 60;
  return h < 48 ? '$h h ${m % 60} min' : '${(m / 1440).toStringAsFixed(1)} days';
}

/// A short form for chart labels: "45m", "12h", "3.2d".
String shortTime(int ms) {
  final m = ms / 60000;
  if (m < 60) return '${m.round()}m';
  if (m < 60 * 48) return '${(m / 60).round()}h';
  return '${(m / 1440).toStringAsFixed(1)}d';
}

const monthNames = [
  'Jan',
  'Feb',
  'Mar',
  'Apr',
  'May',
  'Jun',
  'Jul',
  'Aug',
  'Sep',
  'Oct',
  'Nov',
  'Dec',
];

/// "Dec" or, for January and the first bar, "Jan '27", so a chart that
/// crosses a new year says so.
String monthLabel(String key, {bool withYear = false}) {
  final name = monthNames[int.parse(key.substring(5)) - 1];
  return withYear ? "$name '${key.substring(2, 4)}" : name;
}

/// Listening statistics from the counts kept on this phone. Nothing is sent anywhere.
class WrappedPage extends StatelessWidget {
  const WrappedPage({super.key});

  @override
  Widget build(BuildContext context) => Scaffold(
    body: Stack(
      children: [
        const Positioned.fill(child: ArtBackdrop(offset: 0.1)),
        SafeArea(
          bottom: false,
          child: BackdropGroup(
            child: ListenableBuilder(
              listenable: library,
              builder: (context, _) {
                final w = Wrapped(library.plays.values, library.months);
                return ListView(
                  padding: const EdgeInsets.only(bottom: bottomSpace),
                  children: [
                    const Align(alignment: Alignment.centerLeft, child: BackButton()),
                    screenTitle('LOOP Wrapped'),
                    if (w.totalPlays == 0 && w.totalMs == 0)
                      const EmptyState(
                        icon: Icons.auto_awesome_rounded,
                        title: 'Your recap starts here',
                        text:
                            'Listen for a while and LOOP will sum up your time, your top songs, '
                            'artists and albums, month by month. A song counts once you have '
                            'heard 30 seconds of it.',
                      )
                    else
                      ..._sections(context, w),
                  ],
                );
              },
            ),
          ),
        ),
      ],
    ),
  );

  List<Widget> _sections(BuildContext context, Wrapped w) {
    final scheme = Theme.of(context).colorScheme;
    final now = DateTime.now();
    final trend = w.trend(now);
    return [
      _Hero(w),
      if (trend != null)
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 12, 20, 0),
          child: Row(
            children: [
              Icon(
                trend >= 0 ? Icons.trending_up_rounded : Icons.trending_down_rounded,
                color: scheme.primary,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  trend >= 0
                      ? '${(trend * 100).round()}% more listening this month than last'
                      : '${(-trend * 100).round()}% less listening this month than last',
                  style: TextStyle(color: scheme.onSurfaceVariant),
                ),
              ),
            ],
          ),
        ),
      screenHeading('Monthly listening'),
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16),
        child: GlassBox(
          padding: const EdgeInsets.fromLTRB(12, 16, 12, 12),
          child: MonthChart(w.lastMonths(now), peakKey: w.peakMonth),
        ),
      ),
      if (w.topSongs.isNotEmpty) ...[
        screenHeading('Most played songs'),
        for (final (i, c) in w.topSongs.indexed)
          _RankRow(
            rank: i + 1,
            art: c.track.art,
            title: c.track.title,
            subtitle: c.track.artist,
            value: c.count == 1 ? '1 play' : '${c.count} plays',
            onTap: () => player.playAll([for (final s in w.topSongs) s.track], i),
          ),
      ],
      if (w.topArtists.isNotEmpty) ...[
        screenHeading('Top artists'),
        SizedBox(
          height: 168,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 20),
            itemCount: w.topArtists.length,
            separatorBuilder: (_, _) => const SizedBox(width: 16),
            itemBuilder: (context, i) => _ArtistBubble(i + 1, w.topArtists[i]),
          ),
        ),
      ],
      if (w.topAlbums.isNotEmpty) ...[
        screenHeading('Top albums'),
        for (final (i, a) in w.topAlbums.take(5).indexed)
          _RankRow(
            rank: i + 1,
            art: a.art,
            title: a.name,
            subtitle: a.songs == 1 ? '1 song' : '${a.songs} songs',
            value: '${a.plays} plays',
          ),
      ],
      Padding(
        padding: const EdgeInsets.fromLTRB(20, 24, 20, 0),
        child: Text(
          'Counted on this phone only, from what you actually heard: a song counts once 30 '
          'seconds of it have played. The same song from two sources counts once. Genres '
          'are not shown because music sources do not report them reliably.',
          style: TextStyle(fontSize: 12.5, color: scheme.onSurfaceVariant),
        ),
      ),
    ];
  }
}

/// The big numbers at the top.
class _Hero extends StatelessWidget {
  const _Hero(this.w);
  final Wrapped w;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    Widget small(String value, String label) => Expanded(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          FittedBox(
            child: Text(value, style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w900)),
          ),
          Text(label, style: TextStyle(fontSize: 12.5, color: scheme.onSurfaceVariant)),
        ],
      ),
    );
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: DecoratedBox(
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(28 * look.n('corner')),
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [
              scheme.primary.withValues(alpha: 0.42),
              scheme.primary.withValues(alpha: 0.10),
            ],
          ),
          border: Border.all(color: scheme.primary.withValues(alpha: 0.35)),
        ),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(22, 22, 22, 20),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'You listened for',
                style: TextStyle(color: scheme.onSurfaceVariant, fontWeight: FontWeight.w600),
              ),
              FittedBox(
                child: Text(
                  listenTime(w.totalMs),
                  style: TextStyle(
                    fontSize: 46,
                    height: 1.1,
                    fontWeight: FontWeight.w900,
                    letterSpacing: -1.2,
                    color: scheme.primary,
                  ),
                ),
              ),
              const SizedBox(height: 18),
              Row(
                children: [
                  small('${w.totalPlays}', 'plays'),
                  small('${w.uniqueSongs}', 'different songs'),
                  small('${w.artistCount}', 'artists'),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Time listened in each of the last twelve months, as bars.
class MonthChart extends StatelessWidget {
  const MonthChart(this.months, {super.key, this.peakKey});
  final List<(String, int)> months;
  final String? peakKey;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final total = months.fold(0, (a, m) => a + m.$2);
    return Semantics(
      label:
          'Monthly listening: ${[for (final m in months)
            if (m.$2 > 0) '${monthLabel(m.$1, withYear: true)} ${listenTime(m.$2)}'].join(', ')}',
      child: SizedBox(
        height: 190,
        child: total == 0
            ? Center(
                child: Text(
                  'No listening time in the last twelve months yet',
                  style: TextStyle(color: scheme.onSurfaceVariant),
                ),
              )
            : CustomPaint(
                painter: _MonthPainter(
                  months,
                  peakKey: peakKey,
                  bar: scheme.primary,
                  text: scheme.onSurfaceVariant,
                  grid: scheme.onSurface.withValues(alpha: 0.08),
                ),
                size: Size.infinite,
              ),
      ),
    );
  }
}

class _MonthPainter extends CustomPainter {
  _MonthPainter(
    this.months, {
    required this.peakKey,
    required this.bar,
    required this.text,
    required this.grid,
  });
  final List<(String, int)> months;
  final String? peakKey;
  final Color bar, text, grid;

  TextPainter _label(String s, double size, Color c, {FontWeight w = FontWeight.w500}) =>
      TextPainter(
        text: TextSpan(
          text: s,
          style: TextStyle(fontSize: size, color: c, fontWeight: w),
        ),
        textDirection: TextDirection.ltr,
      )..layout();

  @override
  void paint(Canvas canvas, Size size) {
    const top = 18.0, bottom = 22.0;
    final h = size.height - top - bottom;
    final peak = months.map((m) => m.$2).fold(1, max);
    final slot = size.width / months.length;
    final w = min(slot * 0.62, 26.0);
    // Light guides at half and full height.
    final g = Paint()
      ..color = grid
      ..strokeWidth = 1;
    for (final f in [0.0, 0.5, 1.0]) {
      final y = top + h * (1 - f);
      canvas.drawLine(Offset(0, y), Offset(size.width, y), g);
    }
    for (final (i, (key, ms)) in months.indexed) {
      final x = slot * i + slot / 2;
      final bh = ms == 0 ? 3.0 : max(4.0, h * ms / peak);
      final last = i == months.length - 1;
      final rect = RRect.fromRectAndRadius(
        Rect.fromLTWH(x - w / 2, top + h - bh, w, bh),
        const Radius.circular(7),
      );
      final paint = Paint()
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: ms == 0
              ? [bar.withValues(alpha: 0.18), bar.withValues(alpha: 0.18)]
              : [bar, bar.withValues(alpha: last ? 0.75 : 0.45)],
        ).createShader(rect.outerRect);
      canvas.drawRRect(rect, paint);
      // The best month and this month carry their time above the bar.
      if (ms > 0 && (key == peakKey || last)) {
        final v = _label(shortTime(ms), 10.5, bar, w: FontWeight.w800);
        v.paint(canvas, Offset(x - v.width / 2, top + h - bh - v.height - 2));
      }
      final newYear = key.endsWith('-01') || i == 0;
      final l = _label(
        monthLabel(key, withYear: newYear && slot > 30),
        10,
        last ? bar : text,
        w: last ? FontWeight.w800 : FontWeight.w500,
      );
      l.paint(canvas, Offset(x - l.width / 2, size.height - l.height));
    }
  }

  @override
  bool shouldRepaint(_MonthPainter old) =>
      old.months.toString() != months.toString() || old.bar != bar || old.peakKey != peakKey;
}

class _RankRow extends StatelessWidget {
  const _RankRow({
    required this.rank,
    required this.art,
    required this.title,
    required this.subtitle,
    required this.value,
    this.onTap,
  });
  final int rank;
  final String? art;
  final String title, subtitle, value;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
        child: Row(
          children: [
            SizedBox(
              width: 34,
              child: Text(
                '$rank',
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: rank <= 3 ? 22 : 17,
                  fontWeight: FontWeight.w900,
                  color: rank <= 3 ? scheme.primary : scheme.onSurfaceVariant,
                ),
              ),
            ),
            const SizedBox(width: 8),
            Cover(art, size: 52, radius: 10),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontWeight: FontWeight.w700),
                  ),
                  if (subtitle.isNotEmpty)
                    Text(
                      subtitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 13, color: scheme.onSurfaceVariant),
                    ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            DecoratedBox(
              decoration: BoxDecoration(
                color: scheme.primary.withValues(alpha: 0.14),
                borderRadius: BorderRadius.circular(20),
              ),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                child: Text(
                  value,
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                    color: scheme.primary,
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _ArtistBubble extends StatelessWidget {
  const _ArtistBubble(this.rank, this.artist);
  final int rank;
  final RankedGroup artist;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return SizedBox(
      width: 104,
      child: Column(
        children: [
          Stack(
            clipBehavior: Clip.none,
            children: [
              Cover(artist.art, size: 96, round: true),
              Positioned(
                left: -2,
                top: -2,
                child: CircleAvatar(
                  radius: 14,
                  backgroundColor: scheme.primary,
                  child: Text(
                    '$rank',
                    style: TextStyle(
                      color: scheme.onPrimary,
                      fontWeight: FontWeight.w900,
                      fontSize: 13,
                    ),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            artist.name,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            textAlign: TextAlign.center,
            style: const TextStyle(fontWeight: FontWeight.w700),
          ),
          Text(
            '${artist.plays} plays',
            style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
          ),
        ],
      ),
    );
  }
}
