import 'package:material_ui/material_ui.dart';

import '../core/models.dart';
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
  Future<List<Track>>? _similar;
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
      _similar = _seed == null ? null : plugins.radio(_seed!, want: 15);
    });
    try {
      await _home;
    } catch (_) {
      // Shown by the FutureBuilder.
    }
  }

  bool _show(HomeFilter f, [String? flag]) =>
      _filter == f || (_filter == HomeFilter.all && (flag == null || look.on(flag)));

  @override
  Widget build(BuildContext context) => RefreshIndicator(
    onRefresh: _reload,
    child: ListenableBuilder(
      listenable: Listenable.merge([look, library]),
      builder: (context, _) => ListView(
        padding: const EdgeInsets.only(bottom: bottomSpace),
        children: [
          if (look.on('title'))
            const Padding(
              padding: EdgeInsets.fromLTRB(20, 14, 20, 6),
              child: Align(alignment: Alignment.centerLeft, child: LoopLogo(height: 52)),
            ),
          _chips(),
          ListenableBuilder(
            listenable: updater,
            builder: (_, _) =>
                updater.available == null ? const SizedBox.shrink() : const UpdateCard(),
          ),
          if (_show(HomeFilter.playlists, 'quick')) _playlists(),
          if (_show(HomeFilter.recents, 'recent')) _recents(),
          if (_show(HomeFilter.forYou, 'sections')) ..._forYou(),
          if (_show(HomeFilter.charts, 'charts')) _chartShelf(),
        ],
      ),
    ),
  );

  Widget _chips() => Padding(
    padding: const EdgeInsets.fromLTRB(0, 12, 8, 8),
    child: Row(
      children: [
        Expanded(
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 16),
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
          ),
        ),
        const JamButton(),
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
    if (!all) {
      // Fill the grid with recent songs while there are few playlists.
      for (final t in library.recent) {
        if (tiles.length >= 6) break;
        tiles.add(QuickTile(title: t.title, art: t.art, onTap: () => player.playAll([t])));
      }
    }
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
        ],
      );
    }
    Widget shelf(String title, List<Track> list) => list.isEmpty
        ? const SizedBox.shrink()
        : Shelf(
            title: title,
            cards: [for (var i = 0; i < list.length && i < 20; i++) _trackCard(list, i)],
          );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        shelf('Recently played', library.recent),
        shelf('Most played', library.mostPlayed),
        shelf('Recently added', library.local),
        shelf('Liked songs', library.liked),
      ],
    );
  }

  /// Plays [list] from song [i], so the rest of the shelf follows it.
  WidgetBuilder _trackCard(List<Track> list, int i) =>
      (_) => EntryCard(
        Entry(EntryKind.track, list[i].id, list[i].title, list[i].artist, list[i].art, list[i]),
        onTap: () => player.playAll(list.take(20).toList(), i),
      );

  // ---- Recommendations -------------------------------------------------------

  List<Widget> _forYou() => [
    if (_similar != null)
      FutureBuilder(
        future: _similar,
        builder: (context, s) {
          final list = (s.data ?? const <Track>[]).where((t) => t.id != _seed?.id).toList();
          if (list.isEmpty) return const SizedBox.shrink();
          return Shelf(
            title: 'More like ${_seed!.title}',
            cards: [
              for (final t in list.take(20))
                (_) => EntryCard(
                  Entry(EntryKind.track, t.id, t.title, t.artist, t.art, t),
                  onTap: () => player.playWithRadio(t),
                ),
            ],
          );
        },
      ),
    if (plugins.preferredSource == null)
      Message(
        'Add a music source to start listening.',
        action: widget.openPlugins,
        label: 'Open plugins',
      )
    else
      FutureBuilder(
        future: _home,
        builder: (context, s) {
          if (s.connectionState != ConnectionState.done) {
            return const Padding(
              padding: EdgeInsets.all(48),
              child: Center(child: CircularProgressIndicator()),
            );
          }
          if (s.hasError) return Message('Could not load home.\n${s.error}', action: _reload);
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              for (final sec in s.data ?? <Section>[])
                Shelf(
                  title: sec.title,
                  cards: [
                    for (final e in sec.items)
                      (_) => EntryCard(e, onTap: () => openEntry(context, e)),
                  ],
                ),
            ],
          );
        },
      ),
  ];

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
