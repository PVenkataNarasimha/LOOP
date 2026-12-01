import 'dart:async';

import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';

import '../core/models.dart';
import 'customize.dart';
import 'glass.dart';
import 'jam_page.dart';

const _bottomSpace = 168.0;

Widget _title(String text, {List<Widget> actions = const []}) => Padding(
  padding: const EdgeInsets.fromLTRB(20, 18, 8, 10),
  child: Row(
    children: [
      Expanded(
        child: Text(
          text,
          style: const TextStyle(fontSize: 32, fontWeight: FontWeight.w900, letterSpacing: -0.8),
        ),
      ),
      ...actions,
    ],
  ),
);

Widget _heading(String text) => Padding(
  padding: const EdgeInsets.fromLTRB(20, 20, 20, 10),
  child: Text(text, style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w800)),
);

class Message extends StatelessWidget {
  const Message(this.text, {super.key, this.action, this.label = 'Try again'});
  final String text, label;
  final VoidCallback? action;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.all(32),
    child: Column(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        Text(text, textAlign: TextAlign.center, style: const TextStyle(fontSize: 16)),
        if (action != null) ...[
          const SizedBox(height: 16),
          FilledButton(onPressed: action, child: Text(label)),
        ],
      ],
    ),
  );
}

void openEntry(BuildContext context, Entry e) {
  if (e.track != null) {
    player.playWithRadio(e.track!);
    return;
  }
  Navigator.of(context).push(
    MaterialPageRoute<void>(
      builder: (_) => CollectionPage(e.title, () => plugins.open(e), art: e.art),
    ),
  );
}

class EntryCard extends StatelessWidget {
  const EntryCard(this.entry, {super.key, required this.onTap});
  final Entry entry;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => SizedBox(
    width: look.n('card'),
    child: InkWell(
      borderRadius: BorderRadius.circular(18),
      onTap: onTap,
      onLongPress: entry.track == null ? null : () => trackMenu(context, entry.track!),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Cover(entry.art, size: look.n('card'), radius: 18, round: entry.kind == EntryKind.artist),
          const SizedBox(height: 8),
          Text(
            entry.title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontWeight: FontWeight.w700),
          ),
          Text(
            entry.subtitle,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(fontSize: 12.5, color: Theme.of(context).colorScheme.onSurfaceVariant),
          ),
        ],
      ),
    ),
  );
}

class Shelf extends StatelessWidget {
  const Shelf({super.key, required this.title, required this.cards});
  final String title;
  final List<WidgetBuilder> cards;

  @override
  Widget build(BuildContext context) {
    // Grows with the system text size so labels are never cut off.
    final text = MediaQuery.textScalerOf(context).scale(46);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _heading(title),
        ListenableBuilder(
          listenable: look,
          builder: (context, _) => SizedBox(
            height: look.n('card') + 12 + text,
            child: ListView.separated(
              padding: const EdgeInsets.symmetric(horizontal: 20),
              scrollDirection: Axis.horizontal,
              itemCount: cards.length,
              separatorBuilder: (_, _) => const SizedBox(width: 14),
              itemBuilder: (_, i) => cards[i](context),
            ),
          ),
        ),
      ],
    );
  }
}

// ---- Home ----------------------------------------------------------------------

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key, required this.openPlugins});
  final VoidCallback openPlugins;
  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  Future<List<Section>>? _home;
  Future<List<({String provider, String id, String title, String? art})>>? _charts;
  String _key = '';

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
    setState(() {
      _home = plugins.home();
      _charts = plugins.charts();
    });
    try {
      await _home;
    } catch (_) {
      // Shown by the FutureBuilder.
    }
  }

  @override
  Widget build(BuildContext context) {
    return RefreshIndicator(
      onRefresh: _reload,
      child: ListenableBuilder(
        listenable: look,
        builder: (context, _) => ListView(
          padding: const EdgeInsets.only(bottom: _bottomSpace),
          children: [
            _title(look.on('title') ? 'LOOP' : '', actions: const [JamButton()]),
            ListenableBuilder(
              listenable: updater,
              builder: (_, _) =>
                  updater.available == null ? const SizedBox.shrink() : const UpdateCard(),
            ),
            ListenableBuilder(
              listenable: library,
              builder: (_, _) => library.recent.isEmpty || !look.on('recent')
                  ? const SizedBox.shrink()
                  : Shelf(
                      title: 'Listen again',
                      cards: [
                        for (final t in library.recent.take(20))
                          (_) => EntryCard(
                            Entry(EntryKind.track, t.id, t.title, t.artist, t.art, t),
                            onTap: () => player.playAll([t]),
                          ),
                      ],
                    ),
            ),
            if (plugins.preferredSource == null)
              Message(
                'Add a music source to start listening.',
                action: widget.openPlugins,
                label: 'Open plugins',
              )
            else if (look.on('sections'))
              FutureBuilder(
                future: _home,
                builder: (context, s) {
                  if (s.connectionState != ConnectionState.done) {
                    return const Padding(
                      padding: EdgeInsets.all(48),
                      child: Center(child: CircularProgressIndicator()),
                    );
                  }
                  if (s.hasError) {
                    return Message('Could not load home.\n${s.error}', action: _reload);
                  }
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
            if (look.on('charts'))
              FutureBuilder(
                future: _charts,
                builder: (context, s) => (s.data ?? const []).isEmpty
                    ? const SizedBox.shrink()
                    : Shelf(
                        title: 'Charts',
                        cards: [
                          for (final c in s.data!)
                            (_) => EntryCard(
                              Entry(
                                EntryKind.playlist,
                                c.id,
                                c.title,
                                plugins.nameOf(c.provider),
                                c.art,
                              ),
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
                      ),
              ),
          ],
        ),
      ),
    );
  }
}

// ---- Collections ------------------------------------------------------------------

class CollectionPage extends StatefulWidget {
  const CollectionPage(this.title, this.load, {super.key, this.art, this.numbered = false});
  final String title;
  final Future<Collection> Function() load;
  final String? art;
  final bool numbered;
  @override
  State<CollectionPage> createState() => _CollectionPageState();
}

class _CollectionPageState extends State<CollectionPage> {
  late Future<Collection> _future = widget.load();

  @override
  Widget build(BuildContext context) => Scaffold(
    body: Stack(
      children: [
        const Positioned.fill(child: ArtBackdrop(offset: -0.06)),
        SafeArea(
          bottom: false,
          child: FutureBuilder(
            future: _future,
            builder: (context, s) => ListView(
              padding: const EdgeInsets.only(bottom: _bottomSpace),
              children: [
                const Align(alignment: Alignment.centerLeft, child: BackButton()),
                Center(
                  child: Cover(
                    s.data?.art ?? widget.art,
                    size: MediaQuery.sizeOf(context).height < 500 ? 130 : 220,
                    radius: 28,
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(24, 18, 24, 4),
                  child: Text(
                    widget.title,
                    textAlign: TextAlign.center,
                    style: const TextStyle(fontSize: 26, fontWeight: FontWeight.w900),
                  ),
                ),
                if (s.connectionState != ConnectionState.done)
                  const Padding(
                    padding: EdgeInsets.all(40),
                    child: Center(child: CircularProgressIndicator()),
                  )
                else if (s.hasError)
                  Message(
                    'Could not load this.\n${s.error}',
                    action: () => setState(() => _future = widget.load()),
                  )
                else ...[
                  PlayRow(s.data!.tracks),
                  for (final (i, t) in s.data!.tracks.indexed)
                    TrackTile(
                      t,
                      number: widget.numbered ? i + 1 : null,
                      onTap: () => player.playAll(s.data!.tracks, i),
                    ),
                  if (s.data!.albums.isNotEmpty)
                    Shelf(
                      title: 'Albums',
                      cards: [
                        for (final a in s.data!.albums)
                          (_) => EntryCard(a, onTap: () => openEntry(context, a)),
                      ],
                    ),
                ],
              ],
            ),
          ),
        ),
      ],
    ),
  );
}

class PlayRow extends StatelessWidget {
  const PlayRow(this.tracks, {super.key});
  final List<Track> tracks;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.all(16),
    child: Wrap(
      alignment: WrapAlignment.center,
      spacing: 12,
      children: [
        FilledButton.icon(
          onPressed: tracks.isEmpty ? null : () => player.playAll(tracks),
          icon: const Icon(Icons.play_arrow_rounded),
          label: const Text('Play'),
        ),
        FilledButton.tonalIcon(
          onPressed: tracks.isEmpty ? null : () => player.playAll(List.of(tracks)..shuffle()),
          icon: const Icon(Icons.shuffle_rounded),
          label: const Text('Shuffle'),
        ),
      ],
    ),
  );
}

// ---- Search -----------------------------------------------------------------------

class SearchScreen extends StatefulWidget {
  const SearchScreen({super.key});
  @override
  State<SearchScreen> createState() => _SearchScreenState();
}

class _SearchScreenState extends State<SearchScreen> {
  final _text = TextEditingController();
  Timer? _debounce;
  String _filter = 'Track';
  List<String> _suggestions = [];
  Future<List<Entry>>? _results;

  @override
  void dispose() {
    _debounce?.cancel();
    _text.dispose();
    super.dispose();
  }

  void _typed(String q) {
    _debounce?.cancel();
    setState(() => _results = null);
    if (q.trim().length < 2) {
      setState(() => _suggestions = []);
      return;
    }
    _debounce = Timer(const Duration(milliseconds: 350), () async {
      final s = await plugins.suggest(q.trim());
      if (mounted && _text.text == q && _results == null) setState(() => _suggestions = s);
    });
  }

  void _search([String? q]) {
    _debounce?.cancel();
    if (q != null) _text.text = q;
    final query = _text.text.trim();
    if (query.isEmpty) return;
    FocusScope.of(context).unfocus();
    setState(() {
      _suggestions = [];
      _results = plugins.search(query, _filter);
    });
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        _title('Search'),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: GlassBox(
            radius: 28,
            child: Material(
              type: MaterialType.transparency,
              child: TextField(
                controller: _text,
                onChanged: _typed,
                onSubmitted: (_) => _search(),
                textInputAction: TextInputAction.search,
                decoration: const InputDecoration(
                  hintText: 'Songs, albums, artists',
                  prefixIcon: Icon(Icons.search_rounded),
                  border: InputBorder.none,
                  contentPadding: EdgeInsets.symmetric(vertical: 16),
                ),
              ),
            ),
          ),
        ),
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 4),
          child: Row(
            children: [
              for (final f in ['Track', 'Album', 'Artist', 'Playlist'])
                Padding(
                  padding: const EdgeInsets.only(right: 8),
                  child: ChoiceChip(
                    label: Text(f == 'Track' ? 'Songs' : '${f}s'),
                    selected: _filter == f,
                    onSelected: (_) {
                      setState(() => _filter = f);
                      if (_results != null) _search();
                    },
                  ),
                ),
            ],
          ),
        ),
        Expanded(
          child: _results == null
              ? ListView(
                  padding: const EdgeInsets.only(bottom: _bottomSpace),
                  children: [
                    for (final s in _suggestions)
                      ListTile(
                        leading: const Icon(Icons.north_west_rounded, size: 20),
                        title: Text(s),
                        onTap: () => _search(s),
                      ),
                  ],
                )
              : FutureBuilder(
                  future: _results,
                  builder: (context, s) {
                    if (s.connectionState != ConnectionState.done) {
                      return const Center(child: CircularProgressIndicator());
                    }
                    if (s.hasError) return Message('Search failed.\n${s.error}', action: _search);
                    final list = s.data!;
                    if (list.isEmpty) {
                      return Message(
                        plugins.preferredSource == null
                            ? 'Install a music source in Plugins to search.'
                            : 'Nothing found.',
                      );
                    }
                    return ListView.builder(
                      padding: const EdgeInsets.only(bottom: _bottomSpace),
                      itemCount: list.length,
                      itemBuilder: (context, i) {
                        final e = list[i];
                        if (e.track != null) {
                          return TrackTile(e.track!, onTap: () => player.playWithRadio(e.track!));
                        }
                        return ListTile(
                          leading: Cover(
                            e.art,
                            size: 50,
                            radius: 10,
                            round: e.kind == EntryKind.artist,
                          ),
                          title: Text(e.title, maxLines: 1, overflow: TextOverflow.ellipsis),
                          subtitle: Text(e.subtitle, maxLines: 1, overflow: TextOverflow.ellipsis),
                          onTap: () => openEntry(context, e),
                        );
                      },
                    );
                  },
                ),
        ),
      ],
    );
  }
}

// ---- Library ----------------------------------------------------------------------

class LibraryScreen extends StatefulWidget {
  const LibraryScreen({super.key});
  @override
  State<LibraryScreen> createState() => _LibraryScreenState();
}

class _LibraryScreenState extends State<LibraryScreen> {
  bool _importing = false;

  Future<void> _import() async {
    final url = await askText(context, 'Import playlist', 'Paste a playlist or album link');
    if (url == null || !mounted) return;
    setState(() => _importing = true);
    try {
      final p = await plugins.importFrom(url);
      library.add(p);
      if (mounted) toast(context, 'Imported ${p.tracks.length} songs');
    } catch (e) {
      if (mounted) toast(context, 'Import failed: $e');
    } finally {
      if (mounted) setState(() => _importing = false);
    }
  }

  Future<void> _addFiles() async {
    final r = await FilePicker.pickFiles(type: FileType.audio);
    for (final f in r) {
      if (f.path != null) await library.addFile(f.path!, f.name);
    }
  }

  void _open(
    String title,
    List<Track> Function() tracks,
    void Function(Track) remove, {
    Playlist? playlist,
  }) {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => _LocalList(title, tracks, remove, playlist: playlist),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: library,
    builder: (context, _) {
      Widget row(IconData icon, String label, int n, VoidCallback tap) => ListTile(
        leading: Icon(icon, color: Theme.of(context).colorScheme.primary),
        title: Text(label, style: const TextStyle(fontWeight: FontWeight.w700)),
        trailing: Text('$n'),
        onTap: tap,
      );
      return ListView(
        padding: const EdgeInsets.only(bottom: _bottomSpace),
        children: [
          _title(
            'Library',
            actions: [
              IconButton(
                tooltip: 'New playlist',
                icon: const Icon(Icons.add_rounded),
                onPressed: () async {
                  final n = await askText(context, 'New playlist', 'Name');
                  if (n != null) library.create(n);
                },
              ),
            ],
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: GlassBox(
              child: Material(
                type: MaterialType.transparency,
                child: Column(
                  children: [
                    row(
                      Icons.favorite_rounded,
                      'Liked songs',
                      library.liked.length,
                      () => _open('Liked songs', () => library.liked, library.toggleLike),
                    ),
                    row(
                      Icons.phone_android_rounded,
                      'On this phone',
                      library.local.length,
                      () => _open('On this phone', () => library.local, library.removeFile),
                    ),
                  ],
                ),
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.all(16),
            child: Wrap(
              spacing: 10,
              runSpacing: 10,
              children: [
                FilledButton.tonalIcon(
                  onPressed: _addFiles,
                  icon: const Icon(Icons.audio_file_rounded),
                  label: const Text('Add music files'),
                ),
                FilledButton.tonalIcon(
                  onPressed: _importing ? null : _import,
                  icon: _importing
                      ? const SizedBox.square(
                          dimension: 18,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.link_rounded),
                  label: Text(_importing ? 'Importing' : 'Import from link'),
                ),
              ],
            ),
          ),
          _heading('Playlists'),
          if (library.playlists.isEmpty)
            const Message('Create a playlist, or import one from a link.'),
          for (final p in library.playlists)
            ListTile(
              leading: Cover(p.tracks.firstOrNull?.art, size: 54, radius: 12),
              title: Text(p.name, style: const TextStyle(fontWeight: FontWeight.w700)),
              subtitle: Text('${p.tracks.length} songs'),
              onTap: () =>
                  _open(p.name, () => p.tracks, (t) => library.removeFrom(p, t), playlist: p),
            ),
        ],
      );
    },
  );
}

class _LocalList extends StatelessWidget {
  const _LocalList(this.title, this.tracks, this.remove, {this.playlist});
  final String title;
  final List<Track> Function() tracks;
  final void Function(Track) remove;
  final Playlist? playlist;

  Future<void> _delete(BuildContext context) async {
    final yes = await showDialog<bool>(
      context: context,
      builder: (d) => AlertDialog(
        title: Text('Delete "$title"?'),
        content: const Text('The playlist will be removed from this phone.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(d, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(d, true), child: const Text('Delete')),
        ],
      ),
    );
    if (yes == true && context.mounted) {
      library.delete(playlist!);
      Navigator.pop(context);
    }
  }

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
              final list = tracks();
              return ListView.builder(
                padding: const EdgeInsets.only(bottom: _bottomSpace),
                itemCount: list.length + 1,
                itemBuilder: (context, i) {
                  if (i > 0) {
                    final t = list[i - 1];
                    return TrackTile(
                      t,
                      onTap: () => player.playAll(list, i - 1),
                      onRemove: () => remove(t),
                    );
                  }
                  return Column(
                    children: [
                      Row(
                        children: [
                          const BackButton(),
                          Expanded(
                            child: Text(
                              title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(fontSize: 24, fontWeight: FontWeight.w900),
                            ),
                          ),
                          if (playlist != null)
                            IconButton(
                              tooltip: 'Delete playlist',
                              icon: const Icon(Icons.delete_outline_rounded),
                              onPressed: () => _delete(context),
                            ),
                        ],
                      ),
                      if (list.isEmpty) const Message('Nothing here yet.') else PlayRow(list),
                    ],
                  );
                },
              );
            },
          ),
        ),
      ],
    ),
  );
}

// ---- Plugins and settings ------------------------------------------------------------

class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key});
  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  bool _checking = false;

  Future<void> _refresh() async {
    setState(() => _checking = true);
    try {
      await plugins.refreshRepository();
      if (mounted) {
        toast(
          context,
          plugins.updates.isEmpty
              ? 'Plugins are up to date'
              : '${plugins.updates.length} plugin updates found',
        );
      }
    } catch (e) {
      if (mounted) toast(context, 'Could not check plugins: $e');
    } finally {
      if (mounted) setState(() => _checking = false);
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([plugins, look, updater]),
    builder: (context, _) {
      final scheme = Theme.of(context).colorScheme;
      final sources = plugins.ofType('content-resolver');
      final missing = plugins.catalogue.where((p) => !plugins.loaded.containsKey(p.id)).length;
      return ListView(
        padding: const EdgeInsets.only(bottom: _bottomSpace),
        children: [
          _title(
            'Plugins',
            actions: [
              IconButton(
                tooltip: 'Check for plugin updates',
                icon: const Icon(Icons.refresh_rounded),
                onPressed: _checking ? null : _refresh,
              ),
            ],
          ),
          if (missing > 0 || plugins.updates.isNotEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
              child: FilledButton.icon(
                onPressed: plugins.busy.isEmpty ? plugins.installAll : null,
                icon: const Icon(Icons.download_rounded),
                label: Text(
                  plugins.busy.isNotEmpty
                      ? 'Installing'
                      : missing > 0
                      ? 'Install all ($missing)'
                      : 'Update all (${plugins.updates.length})',
                ),
              ),
            ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: GlassBox(
              child: Material(
                type: MaterialType.transparency,
                child: Column(
                  children: [
                    for (final p in plugins.catalogue)
                      ListTile(
                        title: Text(p.name, style: const TextStyle(fontWeight: FontWeight.w700)),
                        subtitle: Text(
                          plugins.errors[p.id] ?? p.typeLabel,
                          style: plugins.errors[p.id] == null
                              ? null
                              : TextStyle(color: scheme.error),
                        ),
                        trailing: plugins.busy.contains(p.id)
                            ? const SizedBox.square(
                                dimension: 24,
                                child: CircularProgressIndicator(strokeWidth: 2.5),
                              )
                            : plugins.updates.contains(p.id)
                            ? TextButton(
                                onPressed: () => plugins.install(p),
                                child: const Text('Update'),
                              )
                            : plugins.loaded.containsKey(p.id)
                            ? IconButton(
                                tooltip: 'Remove ${p.name}',
                                icon: const Icon(Icons.delete_outline_rounded),
                                onPressed: () => plugins.remove(p.id),
                              )
                            : TextButton(
                                onPressed: () => plugins.install(p),
                                child: const Text('Install'),
                              ),
                      ),
                  ],
                ),
              ),
            ),
          ),
          if (sources.length > 1) ...[
            _heading('Home source'),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Wrap(
                spacing: 8,
                children: [
                  for (final id in sources)
                    ChoiceChip(
                      label: Text(plugins.nameOf(id)),
                      selected: plugins.preferredSource == id,
                      onSelected: (_) => plugins.setPreferredSource(id),
                    ),
                ],
              ),
            ),
          ],
          _heading('Appearance'),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: GlassBox(
              child: Material(
                type: MaterialType.transparency,
                child: ListTile(
                  leading: Icon(Icons.palette_rounded, color: scheme.primary),
                  title: const Text('Customize', style: TextStyle(fontWeight: FontWeight.w700)),
                  subtitle: const Text('Colours, glass, text, bars, player, lyrics and home'),
                  onTap: () =>
                      Navigator.of(context)
                          .push(MaterialPageRoute<void>(builder: (_) => const CustomizePage())),
                ),
              ),
            ),
          ),
          _heading('App'),
          if (updater.available != null) const UpdateCard(),
          ListTile(
            title: Text('LOOP ${updater.version}'),
            subtitle: Text(
              updater.error ??
                  (updater.available == null ? 'Tap to check for updates' : 'Update available'),
            ),
            onTap: updater.check,
          ),
          ListTile(
            title: const Text('Licences'),
            subtitle: const Text('LOOP is open source under GPL-2.0'),
            onTap: () => showLicensePage(context: context, applicationName: 'LOOP'),
          ),
        ],
      );
    },
  );
}

/// Shows a new version inside the app, with its changelog and download progress.
class UpdateCard extends StatelessWidget {
  const UpdateCard({super.key});

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: updater,
    builder: (context, _) {
      final u = updater.available;
      if (u == null) return const SizedBox.shrink();
      final p = updater.progress;
      return Padding(
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
        child: GlassBox(
          padding: const EdgeInsets.all(18),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'LOOP ${u.version} is ready',
                style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w800),
              ),
              if (u.notes.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Text(u.notes, maxLines: 8, overflow: TextOverflow.ellipsis),
                ),
              if (updater.error != null)
                Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Text(
                    updater.error!,
                    style: TextStyle(color: Theme.of(context).colorScheme.error),
                  ),
                ),
              const SizedBox(height: 12),
              if (p != null)
                LinearProgressIndicator(value: p == 0 ? null : p)
              else
                FilledButton(onPressed: updater.install, child: const Text('Update now')),
            ],
          ),
        ),
      );
    },
  );
}
