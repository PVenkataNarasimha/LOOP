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

const _monthNames = [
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

/// Listening statistics from the counts kept on this phone. Nothing is sent anywhere.
class WrappedPage extends StatelessWidget {
  const WrappedPage({super.key});

  @override
  Widget build(BuildContext context) => Scaffold(
    body: Stack(
      children: [
        const Positioned.fill(child: ArtBackdrop(offset: -0.06)),
        SafeArea(
          bottom: false,
          child: ListenableBuilder(
            listenable: library,
            builder: (context, _) {
              final w = Wrapped(library.plays.values, library.months);
              final scheme = Theme.of(context).colorScheme;
              final months = w.lastMonths(DateTime.now());
              final peak = months.map((m) => m.$2).fold(1, max);
              Widget stat(String value, String label) => Expanded(
                child: Column(
                  children: [
                    FittedBox(
                      child: Text(
                        value,
                        style: TextStyle(
                          fontSize: 28,
                          fontWeight: FontWeight.w900,
                          color: scheme.primary,
                        ),
                      ),
                    ),
                    Text(label, style: TextStyle(color: scheme.onSurfaceVariant)),
                  ],
                ),
              );
              Widget ranked(String title, List<(String, String)> rows) => rows.isEmpty
                  ? const SizedBox.shrink()
                  : Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        screenHeading(title),
                        for (final (i, r) in rows.indexed)
                          ListTile(
                            dense: true,
                            leading: Text(
                              '${i + 1}',
                              style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w900),
                            ),
                            title: Text(r.$1, maxLines: 1, overflow: TextOverflow.ellipsis),
                            trailing: Text(r.$2),
                          ),
                      ],
                    );
              return ListView(
                padding: const EdgeInsets.only(bottom: bottomSpace),
                children: [
                  const Align(alignment: Alignment.centerLeft, child: BackButton()),
                  screenTitle('LOOP Wrapped'),
                  if (w.totalPlays == 0)
                    const Message('Play some music and your listening will be summed up here.')
                  else ...[
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 16),
                      child: GlassBox(
                        child: Padding(
                          padding: const EdgeInsets.symmetric(vertical: 16),
                          child: Row(
                            children: [
                              stat(listenTime(w.totalMs), 'listened'),
                              stat('${w.totalPlays}', 'plays'),
                              stat('${library.plays.length}', 'songs'),
                            ],
                          ),
                        ),
                      ),
                    ),
                    screenHeading('Monthly listening'),
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 20),
                      child: SizedBox(
                        height: 150,
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.end,
                          children: [
                            for (final (key, ms) in months)
                              Expanded(
                                child: Tooltip(
                                  message: listenTime(ms),
                                  child: Column(
                                    mainAxisAlignment: MainAxisAlignment.end,
                                    children: [
                                      Container(
                                        height: max(3, 110 * ms / peak),
                                        margin: const EdgeInsets.symmetric(horizontal: 3),
                                        decoration: BoxDecoration(
                                          color: scheme.primary.withValues(
                                            alpha: ms == 0 ? 0.2 : 0.85,
                                          ),
                                          borderRadius: BorderRadius.circular(6),
                                        ),
                                      ),
                                      const SizedBox(height: 6),
                                      FittedBox(
                                        child: Text(
                                          _monthNames[int.parse(key.substring(5)) - 1],
                                          style: const TextStyle(fontSize: 11),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ),
                    ),
                    ranked('Most played songs', [
                      for (final c in w.topSongs)
                        ('${c.track.title} · ${c.track.artist}', '${c.count}×'),
                    ]),
                    ranked('Favourite artists', [
                      for (final e in w.topArtists) (e.key, '${e.value} plays'),
                    ]),
                    ranked('Top albums', [
                      for (final e in w.topAlbums) (e.key, '${e.value} plays'),
                    ]),
                    const Padding(
                      padding: EdgeInsets.all(20),
                      child: Text(
                        'Counted on this phone only. Play counts start with LOOP 0.1.9, '
                        'listening time (while sound plays) with 0.2.0.',
                      ),
                    ),
                  ],
                ],
              );
            },
          ),
        ),
      ],
    ),
  );
}
