import 'package:material_ui/material_ui.dart';

import '../core/models.dart';
import 'downloads_page.dart';
import 'glass.dart';
import 'logo.dart';
import 'jam_page.dart';
import 'screens.dart';
import 'settings.dart';

enum HomeFilter {
  all('All'),
  playlists('Playlists'),
  recents('Recents'),
  forYou('For you'),
  charts('Charts');

  const HomeFilter(this.label);
  final String label;
}

typedef Chart = ({String provider, String id, String title, String? art});

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key, required this.openPlugins});
  final VoidCallback openPlugins;
  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  Future<List<Section>>? _home;
  Future<List<Chart>>? _charts;
  Future<List<Track>>? _similar, _forYou;
  Future<(String, List<Track>)?>? _artist;
  Track? _seed;
  String _key = '';
  HomeFilter _filter = HomeFilter.all;

  @override
  void initState() {
    super.initState();
    plugins.addListener(_sync);
    _sync();
  }

  @override
  void dispose() {
    plugins.removeListener(_sync);
    super.dispose();
  }

  void _sync() {
    final key = '${plugins.preferredSource}|${plugins.ofType('chart-provider')}';
    if (key != _key) {
      _key = key;
      _reload();
    }
  }

  Future<void> _reload() async {
    if (!mounted) return;
    findCovers();
    setState(() {
      _home = plugins.home();
      _charts = plugins.charts();
      _seed = library.recent
          .where((t) => plugins.loaded[t.source] == 'content-resolver')
          .firstOrNull;
      _similar = _seed == null ? null : recommender.similar(_seed!, want: 15);
      _forYou = recommender.forYou();
      _artist = recommender.fromTopArtist();
    });
    try {
      await _home;
    } catch (_) {
      // Shown by the FutureBuilder.
    }
  }

  /// Pull to refresh asks the sources again instead of using kept suggestions.
  Future<void> _refresh() {
    recommender.forget();
    return _reload();
  }

  bool _show(HomeFilter f, [String? flag]) =>
      _filter == f || (_filter == HomeFilter.all && (flag == null || look.on(flag)));

  static String greeting(DateTime now) => switch (now.hour) {
    >= 5 && < 12 => 'Good morning',
    >= 12 && < 17 => 'Good afternoon',
    >= 17 && < 22 => 'Good evening',
    _ => 'Good night',
  };

  @override
  Widget build(BuildContext context) => RefreshIndicator(
    onRefresh: _refresh,
    child: ListenableBuilder(
      listenable: Listenable.merge([look, library]),
      builder: (context, _) => ListView(
        padding: const EdgeInsets.only(bottom: bottomSpace),
        children: [
          if (look.on('title'))
            const Padding(
              padding: EdgeInsets.fromLTRB(20, 14, 20, 0),
              child: Align(alignment: Alignment.centerLeft, child: LoopLogo(height: 44)),
            ),
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 16, 8, 0),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    greeting(DateTime.now()),
                    style: const TextStyle(
                      fontSize: 28,
                      fontWeight: FontWeight.w900,
                      letterSpacing: -0.6,
                    ),
                  ),
                ),
                const JamButton(),
              ],
            ),
          ),
          _chips(),
          ListenableBuilder(
            listenable: updater,
            builder: (_, _) =>
                updater.available == null ? const SizedBox.shrink() : const UpdateCard(),
          ),
          if (_show(HomeFilter.playlists, 'quick')) _playlists(),
          if (_show(HomeFilter.recents, 'recent')) _recents(),
          if (_show(HomeFilter.forYou, 'sections')) ..._personal(),
          if (_show(HomeFilter.recents, 'recent') && _filter == HomeFilter.all)
            _shelf('Your most played', library.mostPlayed),
          if (_show(HomeFilter.forYou, 'sections')) _discoveries(),
          if (_show(HomeFilter.charts, 'charts')) _chartShelf(),
        ],
      ),
    ),
  );

  Widget _chips() => SingleChildScrollView(
    scrollDirection: Axis.horizontal,
    padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
    child: Row(
      children: [
        for (final f in HomeFilter.values)
          Padding(
            padding: const EdgeInsets.only(right: 8),
            child: FilterPill(
              label: f.label,
              selected: f == _filter,
              onTap: () => setState(() => _filter = f),
            ),
          ),
      ],
    ),
  );

  // ---- Your playlists --------------------------------------------------------

  Widget _playlists() {
    final all = _filter == HomeFilter.playlists;
    final tiles = <QuickTile>[
      QuickTile(
        title: 'Liked songs',
        icon: Icons.favorite_rounded,
        onTap: () => openLiked(context),
      ),
      if (downloads.done.isNotEmpty)
        QuickTile(
          title: 'Downloads',
          icon: Icons.download_for_offline_rounded,
          onTap: () => openDownloads(context),
        ),
      if (library.local.isNotEmpty)
        QuickTile(
          title: 'On this phone',
          icon: Icons.phone_android_rounded,
          onTap: () => openLocal(context),
        ),
      for (final p in all ? library.playlists : library.playlists.take(6))
        QuickTile(
          title: p.name,
          cover: PlaylistCover(p, size: 58, radius: 0),
          onTap: () => openPlaylist(context, p),
        ),
    ];
    if (!all && tiles.length > 6) tiles.removeRange(6, tiles.length);
    if (!all && tiles.length.isOdd && tiles.length > 1) tiles.removeLast();
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          LayoutBuilder(
            builder: (context, box) {
              final columns = box.maxWidth > 620 ? 4 : 2;
              final width = (box.maxWidth - 10 * (columns - 1)) / columns;
              return Wrap(
                spacing: 10,
                runSpacing: 10,
                children: [for (final t in tiles) SizedBox(width: width, child: t)],
              );
            },
          ),
          if (all && library.playlists.isEmpty)
            const Message('Create a playlist in Library, or import one from a link.'),
        ],
      ),
    );
  }

  // ---- Recents ---------------------------------------------------------------

  Widget _recents() {
    if (_filter == HomeFilter.recents && library.recent.isEmpty) {
      return const Message('Songs you play will appear here.');
    }
    if (_filter == HomeFilter.recents) {
      return Column(
        children: [
          for (final (i, t) in library.recent.indexed)
            TrackTile(t, onTap: () => player.playAll(library.recent, i)),
          _shelf('Your most played', library.mostPlayed),
        ],
      );
    }
    return _shelf('Recently played', library.recent);
  }

  Widget _shelf(String title, List<Track> list, {bool radio = false}) => list.isEmpty
      ? const SizedBox.shrink()
      : Shelf(
          title: title,
          cards: [
            for (var i = 0; i < list.length && i < 20; i++)
              (_) => EntryCard(
                Entry(
                  EntryKind.track,
                  list[i].id,
                  list[i].title,
                  list[i].artist,
                  list[i].art,
                  list[i],
                ),
                onTap: () => radio
                    ? player.playWithRadio(list[i])
                    : player.playAll(list.take(20).toList(), i),
              ),
          ],
        );

  /// Without songs marked "Don't suggest this" since they were found.
  List<Track> _allowed(List<Track>? songs) => [
    for (final t in songs ?? const <Track>[])
      if (!library.isBlocked(t)) t,
  ];

  /// A shelf filled by a search for suggestions; nothing while it loads or
  /// when there is nothing to suggest, so Home never shows empty boxes.
  Widget _future(String title, Future<List<Track>>? f) => f == null
      ? const SizedBox.shrink()
      : FutureBuilder(
          future: f,
          builder: (context, s) => _shelf(title, _allowed(s.data), radio: true),
        );

  // ---- Recommendations -------------------------------------------------------

  List<Widget> _personal() => [
    if (plugins.preferredSource == null)
      EmptyState(
        icon: Icons.extension_rounded,
        title: 'Add a music source',
        text:
            'Install a music source plugin to search and stream, and Home will suggest music '
            'from what you play. Your own files work without one.',
        actions: [FilledButton(onPressed: widget.openPlugins, child: const Text('Open plugins'))],
      )
    else ...[
      _future('Recommended for you', _forYou),
      if (_seed != null) _future('Because you played ${_seed!.title}', _similar),
      if (_artist != null)
        FutureBuilder(
          future: _artist,
          builder: (context, s) => s.data == null
              ? const SizedBox.shrink()
              : _shelf('More from ${s.data!.$1}', _allowed(s.data!.$2), radio: true),
        ),
    ],
  ];

  /// What the music source suggests, without its browse-by-category lists.
  Widget _discoveries() {
    if (plugins.preferredSource == null) return const SizedBox.shrink();
    return FutureBuilder(
      future: _home,
      builder: (context, s) {
        if (s.connectionState != ConnectionState.done) {
          return const Padding(
            padding: EdgeInsets.all(40),
            child: Center(child: CircularProgressIndicator()),
          );
        }
        if (s.hasError) {
          return Message('Could not load new music.\n${s.error}', action: _reload);
        }
        final sections = s.data ?? const <Section>[];
        if (sections.isEmpty) return const SizedBox.shrink();
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // At most a few, so Home does not turn into an endless catalogue.
            for (final (i, sec) in sections.take(_filter == HomeFilter.forYou ? 8 : 3).indexed)
              Shelf(
                title: i == 0 ? 'New discoveries · ${sec.title}' : sec.title,
                cards: [
                  for (final e in sec.items)
                    (_) => EntryCard(e, onTap: () => openEntry(context, e)),
                ],
              ),
          ],
        );
      },
    );
  }

  Widget _chartShelf() => FutureBuilder(
    future: _charts,
    builder: (context, s) {
      final list = s.data ?? const <Chart>[];
      if (list.isEmpty) {
        if (_filter != HomeFilter.charts) return const SizedBox.shrink();
        if (s.connectionState != ConnectionState.done) {
          return const Padding(
            padding: EdgeInsets.all(48),
            child: Center(child: CircularProgressIndicator()),
          );
        }
        return Message(
          s.hasError ? 'Could not load charts.\n${s.error}' : 'Install a charts plugin.',
          action: s.hasError ? _reload : widget.openPlugins,
          label: s.hasError ? 'Try again' : 'Open plugins',
        );
      }
      return Shelf(
        title: 'Charts',
        cards: [
          for (final c in list)
            (_) => EntryCard(
              Entry(EntryKind.playlist, c.id, c.title, plugins.nameOf(c.provider), c.art),
              onTap: () => Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => CollectionPage(
                    c.title,
                    () => plugins.chart(c.provider, c.id, c.title),
                    art: c.art,
                    numbered: true,
                  ),
                ),
              ),
            ),
        ],
      );
    },
  );
}

class FilterPill extends StatelessWidget {
  const FilterPill({super.key, required this.label, required this.selected, required this.onTap});
  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Semantics(
      button: true,
      selected: selected,
      child: Material(
        color: selected ? scheme.primary : scheme.onSurface.withValues(alpha: 0.12),
        shape: const StadiumBorder(),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 44),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 18),
              child: Center(
                widthFactor: 1,
                child: Text(
                  label,
                  style: TextStyle(
                    fontWeight: FontWeight.w600,
                    color: selected ? scheme.onPrimary : scheme.onSurface,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class QuickTile extends StatelessWidget {
  const QuickTile({
    super.key,
    required this.title,
    required this.onTap,
    this.art,
    this.icon,
    this.cover,
  });
  final Widget? cover;
  final String title;
  final String? art;
  final IconData? icon;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final radius = BorderRadius.circular(14 * look.n('corner'));
    return Material(
      color: scheme.onSurface.withValues(alpha: 0.1),
      borderRadius: radius,
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Row(
          children: [
            if (icon == null)
              cover ?? Cover(art, size: 58, radius: 0)
            else
              ColoredBox(
                color: scheme.primary.withValues(alpha: 0.25),
                child: SizedBox.square(dimension: 58, child: Icon(icon, color: scheme.primary)),
              ),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                title,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13.5, height: 1.2),
              ),
            ),
            const SizedBox(width: 8),
          ],
        ),
      ),
    );
  }
}
