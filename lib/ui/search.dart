import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../core/models.dart';
import '../core/plugins.dart';
import 'glass.dart';
import 'plugins_page.dart';
import 'screens.dart';

/// A place search can look: this phone, one music source, or all of them.
class SearchSource {
  const SearchSource(this.id, this.name, this.detail, this.icon, {this.status});
  final String id, name, detail;
  final IconData icon;

  /// Why it cannot be used now, or null when it is ready.
  final String? status;
  bool get ready => status == null;
}

/// Every search source, the ones that cannot be used now included, with why.
List<SearchSource> searchSources() {
  final online = [
    for (final e in plugins.installed.entries)
      if (e.value.type == 'content-resolver')
        SearchSource(
          e.key,
          plugins.nameOf(e.key),
          e.value.description.isEmpty ? 'Music source plugin' : e.value.description,
          Icons.public_rounded,
          status: plugins.disabled.contains(e.key)
              ? 'Turned off'
              : plugins.loaded[e.key] == 'content-resolver'
              ? null
              : plugins.loading
              ? 'Starting'
              : plugins.errors[e.key] != null
              ? 'Not working'
              : 'Unavailable',
        ),
  ];
  return [
    const SearchSource(
      PluginManager.localSource,
      'On this phone',
      'Your music files, liked songs and playlists',
      Icons.phone_android_rounded,
    ),
    ...online,
    if (online.where((s) => s.ready).length > 1)
      const SearchSource(
        PluginManager.allSources,
        'All sources',
        'This phone and every music source together',
        Icons.travel_explore_rounded,
      ),
  ];
}

String sourceName(String id) => switch (id) {
  PluginManager.localSource => 'this phone',
  PluginManager.allSources => 'all sources',
  _ => plugins.nameOf(id),
};

/// Opens search on top of everything, where tapping a song queues it.
void openAddSongs(BuildContext context) => Navigator.of(context, rootNavigator: true).push(
  MaterialPageRoute<void>(
    builder: (_) => const Scaffold(
      body: Stack(
        children: [
          Positioned.fill(child: ArtBackdrop()),
          SafeArea(
            bottom: false,
            child: Material(type: MaterialType.transparency, child: SearchScreen(adding: true)),
          ),
        ],
      ),
    ),
  ),
);

class SearchScreen extends StatefulWidget {
  const SearchScreen({super.key, this.adding = false});

  /// Adds songs to the queue instead of playing them.
  final bool adding;
  @override
  State<SearchScreen> createState() => _SearchScreenState();
}

class _SearchScreenState extends State<SearchScreen> {
  final _text = TextEditingController();
  Timer? _debounce;
  String _filter = 'Track';
  List<Track> _live = [];
  List<Suggestion> _suggestions = [];
  Future<List<Entry>>? _results;

  /// The source picked on this screen; starts at the default one.
  String? _picked;

  /// Raised whenever the query or source changes, so late answers are dropped.
  int _gen = 0;

  /// The source to search now: the picked one while it works, else the default.
  String get _source {
    final s = _picked;
    if (s == PluginManager.localSource || s == PluginManager.allSources) return s!;
    if (s != null && plugins.loaded[s] == 'content-resolver') return s;
    return plugins.effectiveSearchSource();
  }

  bool get _local => _source == PluginManager.localSource;

  List<Entry> _findLocal(String q) => [
    for (final t in filterSongs(library.allSongs, q, SongSort.title).take(200))
      Entry(EntryKind.track, t.id, t.title, t.artist, t.art, t),
  ];

  /// Results from the chosen source only; "All sources" puts this phone first.
  Future<List<Entry>> _find(String q, String filter) async {
    final s = _source;
    if (s == PluginManager.localSource) return _findLocal(q);
    if (s == PluginManager.allSources) {
      final online = await plugins.search(q, filter);
      return [if (filter == 'Track') ..._findLocal(q).take(20), ...online];
    }
    return plugins.search(q, filter, source: s);
  }

  void _choose(String id, {bool makeDefault = false}) {
    if (makeDefault) plugins.setSearchSource(id);
    setState(() {
      _picked = id;
      _gen++;
      if (_local) _filter = 'Track';
    });
    final q = _text.text.trim();
    if (_results != null) {
      _search();
    } else if (q.length >= 2) {
      _typed(_text.text);
    }
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _text.dispose();
    super.dispose();
  }

  void _typed(String text) {
    _debounce?.cancel();
    final q = text.trim();
    setState(() {
      _results = null;
      if (q.length < 2) {
        _live = [];
        _suggestions = [];
      }
    });
    if (q.length < 2) return;
    final gen = ++_gen;
    bool current() => mounted && gen == _gen && _text.text == text && _results == null;
    if (_local) {
      // The phone's own songs are searched as you type, with no waiting.
      setState(() => _live = [for (final e in _findLocal(q).take(8)) e.track!]);
      return;
    }
    _debounce = Timer(const Duration(milliseconds: 350), () {
      if (!current()) return;
      plugins.suggest(q).then((s) {
        if (current()) setState(() => _suggestions = s);
      }, onError: (_) {});
      _find(q, 'Track').then((list) {
        if (current()) {
          setState(() => _live = list.map((e) => e.track).whereType<Track>().take(6).toList());
        }
      }, onError: (_) {});
    });
  }

  void _search([String? q, String? filter]) {
    _debounce?.cancel();
    if (q != null) _text.text = q;
    final query = _text.text.trim();
    if (query.isEmpty) return;
    FocusScope.of(context).unfocus();
    library.addQuery(query);
    _gen++;
    setState(() {
      if (filter != null) _filter = filter;
      _live = [];
      _suggestions = [];
      _results = _find(query, _filter);
    });
  }

  void _clear() {
    _text.clear();
    _typed('');
  }

  void _pick(Track t) {
    library.addSearched(t);
    if (widget.adding) {
      player.addLast(t);
    } else {
      player.playWithRadio(t);
    }
  }

  void _pickSuggestion(Suggestion s) => switch (s.kind) {
    EntryKind.track => _search('${s.title} ${s.subtitle.split(' — ').first}'.trim(), 'Track'),
    EntryKind.artist => _search(s.title, 'Artist'),
    EntryKind.album => _search(s.title, 'Album'),
    EntryKind.playlist => _search(s.title, 'Playlist'),
    null => _search(s.title),
  };

  Widget _song(Track t) => TrackTile(
    t,
    onTap: () => _pick(t),
    onAdd: () {
      library.addSearched(t);
      player.addLast(t);
    },
  );

  /// The first time: where should search look?
  Widget _firstChoice() {
    final scheme = Theme.of(context).colorScheme;
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, bottomSpace),
      children: [
        const Padding(
          padding: EdgeInsets.fromLTRB(4, 4, 4, 12),
          child: Text(
            'Where would you like to search?',
            style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700),
          ),
        ),
        for (final s in searchSources())
          Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: GlassBox(
              child: Material(
                type: MaterialType.transparency,
                child: ListTile(
                  enabled: s.ready,
                  leading: Icon(s.icon, color: scheme.primary),
                  title: Text(s.name, style: const TextStyle(fontWeight: FontWeight.w700)),
                  subtitle: Text(
                    s.status == null ? s.detail : '${s.status} · ${s.detail}',
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                  trailing: const Icon(Icons.chevron_right_rounded),
                  onTap: () => _choose(s.id, makeDefault: true),
                ),
              ),
            ),
          ),
        _addSource(),
      ],
    );
  }

  Widget _addSource() => Padding(
    padding: const EdgeInsets.only(top: 4),
    child: OutlinedButton.icon(
      onPressed: () =>
          Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const PluginsPage())),
      icon: const Icon(Icons.add_rounded),
      label: const Text('Add a music source'),
    ),
  );

  /// Chips to switch where search looks, one source at a time.
  Widget _sourceBar() {
    final now = _source;
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
      child: Row(
        children: [
          for (final s in searchSources())
            Padding(
              padding: const EdgeInsets.only(right: 8),
              child: ChoiceChip(
                avatar: Icon(s.icon, size: 18),
                label: Text(s.status == null ? s.name : '${s.name} (${s.status})'),
                selected: now == s.id,
                onSelected: s.ready ? (_) => _choose(s.id) : null,
              ),
            ),
          ActionChip(
            avatar: const Icon(Icons.add_rounded, size: 18),
            label: const Text('Add'),
            onPressed: () =>
                Navigator.of(context)
                    .push(MaterialPageRoute<void>(builder: (_) => const PluginsPage())),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    // Sources that start, stop or are installed show up without a restart.
    listenable: plugins,
    builder: (context, _) => _build(context),
  );

  Widget _build(BuildContext context) {
    final filters = widget.adding || _local
        ? const ['Track']
        : const ['Track', 'Album', 'Artist', 'Playlist'];
    if (!widget.adding && plugins.searchSource == null && _picked == null) {
      return Column(
        children: [
          screenTitle('Search'),
          Expanded(child: _firstChoice()),
        ],
      );
    }
    return Column(
      children: [
        if (widget.adding)
          Padding(
            padding: const EdgeInsets.all(8),
            child: Row(
              children: const [
                BackButton(),
                Text('Add songs', style: TextStyle(fontSize: 24, fontWeight: FontWeight.w900)),
              ],
            ),
          )
        else
          screenTitle('Search'),
        _sourceBar(),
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
                decoration: InputDecoration(
                  hintText: _local ? 'Search songs on this phone' : 'Search ${sourceName(_source)}',
                  prefixIcon: const Icon(Icons.search_rounded),
                  suffixIcon: ListenableBuilder(
                    listenable: _text,
                    builder: (_, _) => _text.text.isEmpty
                        ? const SizedBox.shrink()
                        : IconButton(
                            tooltip: 'Clear search',
                            icon: const Icon(Icons.close_rounded),
                            onPressed: _clear,
                          ),
                  ),
                  border: InputBorder.none,
                  contentPadding: const EdgeInsets.symmetric(vertical: 16),
                ),
              ),
            ),
          ),
        ),
        if (filters.length > 1)
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.fromLTRB(16, 10, 16, 4),
            child: Row(
              children: [
                for (final f in filters)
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
          child: _results != null
              ? _resultList()
              : ListenableBuilder(
                  listenable: Listenable.merge([library, _text]),
                  builder: (_, _) => _text.text.trim().length < 2 ? _history() : _typing(),
                ),
        ),
      ],
    );
  }

  Widget _typing() => ListView(
    padding: const EdgeInsets.only(bottom: bottomSpace),
    children: [
      for (final t in _live) _song(t),
      for (final s in _suggestions)
        ListTile(
          contentPadding: const EdgeInsets.only(left: 16, right: 12),
          leading: s.kind == null
              ? const SizedBox(width: 50, height: 50, child: Icon(Icons.search_rounded))
              : Cover(s.art, size: 50, radius: 10, round: s.kind == EntryKind.artist),
          title: Text(s.title, maxLines: 1, overflow: TextOverflow.ellipsis),
          subtitle: s.subtitle.isEmpty
              ? null
              : Text(s.subtitle, maxLines: 1, overflow: TextOverflow.ellipsis),
          trailing: const Icon(Icons.north_west_rounded, size: 18),
          onTap: () => _pickSuggestion(s),
        ),
    ],
  );

  Widget _history() {
    if (library.queries.isEmpty && library.searched.isEmpty) {
      return const Message('Songs you search for will appear here.');
    }
    return ListView(
      padding: const EdgeInsets.only(bottom: bottomSpace),
      children: [
        Row(
          children: [
            Expanded(child: screenHeading('Recent searches')),
            TextButton(onPressed: library.clearSearches, child: const Text('Clear')),
            const SizedBox(width: 12),
          ],
        ),
        if (library.queries.isNotEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
            child: Wrap(
              spacing: 8,
              children: [
                for (final q in library.queries.take(10))
                  InputChip(
                    label: Text(q, overflow: TextOverflow.ellipsis),
                    onPressed: () => _search(q),
                    onDeleted: () => library.removeQuery(q),
                    deleteButtonTooltipMessage: 'Remove $q',
                  ),
              ],
            ),
          ),
        for (final t in library.searched) _song(t),
      ],
    );
  }

  Widget _resultList() => FutureBuilder(
    future: _results,
    builder: (context, s) {
      if (s.connectionState != ConnectionState.done) {
        return const Center(child: CircularProgressIndicator());
      }
      if (s.hasError) {
        return Message('${sourceName(_source)} could not search.\n${s.error}', action: _search);
      }
      final list = s.data!;
      if (list.isEmpty) {
        return Message(
          _local
              ? 'No songs on this phone match. Try another source above.'
              : plugins.preferredSource == null
              ? 'Install a music source in Settings, Plugins.'
              : 'Nothing found in ${sourceName(_source)}.',
        );
      }
      return ListView.builder(
        padding: const EdgeInsets.only(bottom: bottomSpace),
        itemCount: list.length,
        itemBuilder: (context, i) {
          final e = list[i];
          if (e.track != null) return _song(e.track!);
          return ListTile(
            leading: Cover(e.art, size: 50, radius: 10, round: e.kind == EntryKind.artist),
            title: Text(e.title, maxLines: 1, overflow: TextOverflow.ellipsis),
            subtitle: Text(e.subtitle, maxLines: 1, overflow: TextOverflow.ellipsis),
            onTap: () => openEntry(context, e),
          );
        },
      );
    },
  );
}
