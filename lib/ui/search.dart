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

/// What results to look for: set in the filter sheet, songs by default.
enum ResultKind {
  songs('Track', 'Songs'),
  albums('Album', 'Albums'),
  artists('Artist', 'Artists'),
  playlists('Playlist', 'Playlists');

  const ResultKind(this.filter, this.label);
  final String filter, label;
}

class _SearchScreenState extends State<SearchScreen> {
  final _text = TextEditingController();
  Timer? _debounce;
  ResultKind _kind = ResultKind.songs;
  bool _downloadableOnly = false;

  /// The source picked on this screen; null uses the saved default.
  String? _picked;

  /// The search on screen. It stays while the next one loads, so results
  /// never flash away; [_Search.query] says what it was for.
  _Search? _results;

  /// Raised for every new search, so late answers to older ones are dropped.
  int _gen = 0;

  static const _wait = Duration(milliseconds: 450);

  /// Where search looks: the picked source while it works, else the saved
  /// default, else all sources when there are several.
  String get _source {
    final s = _picked ?? plugins.searchSource;
    if (s == PluginManager.localSource) return s!;
    if (s == PluginManager.allSources) return _online.length > 1 ? s! : _fallback;
    if (s != null && plugins.loaded[s] == 'content-resolver') return s;
    return _online.length > 1 ? PluginManager.allSources : _fallback;
  }

  String get _fallback => _online.isEmpty ? PluginManager.localSource : _online.first;

  List<String> get _online => plugins.ofType('content-resolver');

  bool get _local => _source == PluginManager.localSource;

  List<Entry> _findLocal(String q) => [
    for (final t in filterSongs(library.allSongs, q, SongSort.title).take(100))
      Entry(EntryKind.track, t.id, t.title, t.artist, t.art, t),
  ];

  @override
  void dispose() {
    _debounce?.cancel();
    _text.dispose();
    super.dispose();
  }

  /// Searches by itself once typing stops.
  void _typed(String text) {
    _debounce?.cancel();
    final q = text.trim();
    if (q.length < 2) {
      _gen++;
      setState(() => _results = null);
      return;
    }
    // The phone's own songs need no waiting.
    if (_local) return _search(remember: false);
    _debounce = Timer(_wait, () => _search(remember: false));
  }

  /// Runs the search now: the keyboard's search key, a recent search, or
  /// after typing stops. Only typed-and-confirmed searches are remembered.
  void _search({String? q, bool remember = true}) {
    _debounce?.cancel();
    if (q != null) {
      _text.text = q;
      _text.selection = TextSelection.collapsed(offset: q.length);
    }
    final query = _text.text.trim();
    if (query.length < 2 && q == null) return;
    if (remember) {
      FocusScope.of(context).unfocus();
      library.addQuery(query);
    }
    final kind = _local ? ResultKind.songs : _kind;
    final now = _results;
    // The same search again (typing paused, then Enter): keep what is there.
    if (now != null && now.query == query && now.kind == kind && now.source == _source) {
      if (now.failed.isEmpty) return;
    }
    final gen = ++_gen;
    final s = _source;
    final ids = s == PluginManager.allSources
        ? _online
        : s == PluginManager.localSource
        ? const <String>[]
        : [s];
    final local = s == PluginManager.localSource || s == PluginManager.allSources;
    final next = _Search(query, kind, s, [if (local) PluginManager.localSource, ...ids]);
    if (local) {
      next.answers[PluginManager.localSource] = SourceResult(
        PluginManager.localSource,
        kind == ResultKind.songs ? _findLocal(query) : const [],
      );
    }
    if (ids.isEmpty) {
      setState(() => _results = next);
      return;
    }
    // Until the first source answers, the old results stay on screen.
    setState(() => (_results ??= next).loading = true);
    for (final id in ids) {
      _ask(next, id, gen);
    }
  }

  Future<void> _ask(_Search r, String id, int gen) async {
    final answer = await plugins.searchOne(id, r.query, r.kind.filter);
    // A newer search makes this answer out of date.
    if (!mounted || gen != _gen) return;
    setState(() {
      r.answers[id] = answer;
      r.loading = r.waiting.isNotEmpty;
      _results = r;
    });
  }

  void _retry() {
    final r = _results;
    if (r == null) return;
    final gen = _gen;
    setState(() {
      for (final (id, _) in r.failed) {
        r.answers.remove(id);
      }
      r.loading = true;
    });
    for (final id in r.waiting) {
      _ask(r, id, gen);
    }
  }

  void _setSource(String id) {
    plugins.setSearchSource(id);
    setState(() => _picked = id);
    _rerun();
  }

  void _rerun() {
    if (_text.text.trim().length < 2) return;
    _results = null;
    _search(remember: false);
  }

  void _clear() {
    _debounce?.cancel();
    _gen++;
    _text.clear();
    setState(() => _results = null);
  }

  void _play(Track t) {
    library.addSearched(t);
    final q = _text.text.trim();
    if (q.length >= 2) library.addQuery(q);
    if (widget.adding) {
      player.addLast(t);
      toast(context, 'Added ${t.title}');
    } else {
      player.playWithRadio(t);
    }
  }

  // ---- Source and filters ------------------------------------------------------

  String _sourceLabel(String id) => switch (id) {
    PluginManager.localSource => 'This phone',
    PluginManager.allSources => 'All sources',
    _ => plugins.nameOf(id),
  };

  Future<void> _chooseSource() => glassSheet<void>(
    context,
    Builder(
      builder: (sheet) {
        final scheme = Theme.of(sheet).colorScheme;
        Widget row(String id, IconData icon, String? note, {bool enabled = true}) => ListTile(
          enabled: enabled,
          leading: Icon(icon, color: enabled ? scheme.primary : null),
          title: Text(_sourceLabel(id), style: const TextStyle(fontWeight: FontWeight.w700)),
          subtitle: note == null ? null : Text(note),
          trailing: _source == id ? Icon(Icons.check_rounded, color: scheme.primary) : null,
          onTap: () {
            Navigator.pop(sheet);
            _setSource(id);
          },
        );
        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Padding(
              padding: EdgeInsets.fromLTRB(20, 4, 20, 8),
              child: Text('Search in', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800)),
            ),
            if (_online.length > 1)
              row(PluginManager.allSources, Icons.travel_explore_rounded, null),
            row(PluginManager.localSource, Icons.phone_android_rounded, 'Your own music files'),
            for (final s in searchSources())
              if (s.id != PluginManager.localSource && s.id != PluginManager.allSources)
                row(s.id, Icons.public_rounded, s.status, enabled: s.ready),
            ListTile(
              leading: const Icon(Icons.add_rounded),
              title: const Text('Add a music source'),
              onTap: () {
                Navigator.pop(sheet);
                Navigator.of(context)
                    .push(MaterialPageRoute<void>(builder: (_) => const PluginsPage()));
              },
            ),
            const SizedBox(height: 8),
          ],
        );
      },
    ),
  );

  bool get _filtered => (!_local && _kind != ResultKind.songs) || _downloadableOnly;

  Future<void> _chooseFilters() => glassSheet<void>(
    context,
    StatefulBuilder(
      builder: (sheet, set) => Padding(
        padding: const EdgeInsets.fromLTRB(20, 4, 20, 16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('Filters', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800)),
            const SizedBox(height: 14),
            if (!_local && !widget.adding) ...[
              const Text('Show', style: TextStyle(fontWeight: FontWeight.w700)),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final k in ResultKind.values)
                    ChoiceChip(
                      label: Text(k.label),
                      selected: _kind == k,
                      onSelected: (_) {
                        set(() {});
                        setState(() => _kind = k);
                        _rerun();
                      },
                    ),
                ],
              ),
              const SizedBox(height: 10),
            ],
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Only songs I can download'),
              subtitle: const Text('From sources that allow downloads, and songs on this phone'),
              value: _downloadableOnly,
              onChanged: (v) {
                set(() {});
                setState(() => _downloadableOnly = v);
              },
            ),
            if (_filtered)
              TextButton(
                onPressed: () {
                  set(() {});
                  setState(() {
                    _kind = ResultKind.songs;
                    _downloadableOnly = false;
                  });
                  _rerun();
                },
                child: const Text('Reset filters'),
              ),
          ],
        ),
      ),
    ),
  );

  // ---- Screen ------------------------------------------------------------------

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    // Sources that start, stop or are installed show up without a restart.
    listenable: plugins,
    builder: (context, _) => _build(context),
  );

  Widget _build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final loading = _results?.loading ?? false;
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
                style: const TextStyle(fontSize: 17),
                decoration: InputDecoration(
                  hintText: 'Songs, artists or albums',
                  prefixIcon: IconButton(
                    tooltip: 'Search',
                    icon: const Icon(Icons.search_rounded),
                    onPressed: _search,
                  ),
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
                  contentPadding: const EdgeInsets.symmetric(vertical: 18),
                ),
              ),
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 8, 0),
          child: Row(
            children: [
              ActionChip(
                avatar: Icon(
                  _local
                      ? Icons.phone_android_rounded
                      : _source == PluginManager.allSources
                      ? Icons.travel_explore_rounded
                      : Icons.public_rounded,
                  size: 18,
                ),
                label: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(_sourceLabel(_source)),
                    const Icon(Icons.arrow_drop_down_rounded, size: 20),
                  ],
                ),
                tooltip: 'Where to search',
                onPressed: _chooseSource,
              ),
              const Spacer(),
              IconButton(
                tooltip: 'Filters',
                isSelected: _filtered,
                selectedIcon: Badge(
                  smallSize: 8,
                  backgroundColor: scheme.primary,
                  child: const Icon(Icons.tune_rounded),
                ),
                icon: const Icon(Icons.tune_rounded),
                onPressed: _chooseFilters,
              ),
            ],
          ),
        ),
        SizedBox(height: 3, child: loading ? const LinearProgressIndicator(minHeight: 3) : null),
        Expanded(
          child: _results == null
              ? ListenableBuilder(listenable: library, builder: (_, _) => _start())
              : _resultList(_results!),
        ),
      ],
    );
  }

  /// Before typing: recent searches, or a line of help.
  Widget _start() {
    final scheme = Theme.of(context).colorScheme;
    if (_online.isEmpty && library.allSongs.isEmpty) {
      return EmptyState(
        icon: Icons.search_rounded,
        title: 'Nothing to search yet',
        text: 'Add a music source to search online, or add music files to search this phone.',
        actions: [
          FilledButton.tonal(
            onPressed: () =>
                Navigator.of(context)
                    .push(MaterialPageRoute<void>(builder: (_) => const PluginsPage())),
            child: const Text('Add a music source'),
          ),
        ],
      );
    }
    if (library.queries.isEmpty) {
      return Padding(
        padding: const EdgeInsets.all(32),
        child: Text(
          'Type a song name, then tap a result to play it.',
          textAlign: TextAlign.center,
          style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 15),
        ),
      );
    }
    return ListView(
      padding: const EdgeInsets.only(bottom: bottomSpace),
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 8, 8, 0),
          child: Row(
            children: [
              const Expanded(
                child: Text('Recent searches', style: TextStyle(fontWeight: FontWeight.w800)),
              ),
              TextButton(onPressed: library.clearSearches, child: const Text('Clear')),
            ],
          ),
        ),
        for (final q in library.queries.take(8))
          ListTile(
            dense: true,
            leading: const Icon(Icons.history_rounded),
            title: Text(q, maxLines: 1, overflow: TextOverflow.ellipsis),
            trailing: IconButton(
              tooltip: 'Remove $q',
              icon: const Icon(Icons.close_rounded, size: 18),
              onPressed: () => library.removeQuery(q),
            ),
            onTap: () => _search(q: q),
          ),
      ],
    );
  }

  Widget _resultList(_Search r) {
    final scheme = Theme.of(context).colorScheme;
    var items = r.merged;
    if (_downloadableOnly) {
      items = [
        for (final e in items)
          if (e.track case final t? when t.isLocal || downloads.whyNot(t) == null) e,
      ];
    }
    final failed = r.failed;
    if (items.isEmpty) {
      if (r.loading) return const SizedBox.shrink();
      if (failed.isNotEmpty && failed.length == r.sources.length) {
        return Message(
          failed.length == 1
              ? '${_sourceLabel(failed.single.$1)} could not search.\n${failed.single.$2}'
              : 'Search did not work. Check your connection.',
          action: _retry,
        );
      }
      return EmptyState(
        icon: Icons.search_off_rounded,
        title: 'No results for "${r.query}"',
        text: _downloadableOnly
            ? 'Nothing that can be downloaded. Turn off the filter to see everything.'
            : 'Check the spelling or try another source.',
        actions: [
          if (_downloadableOnly)
            FilledButton.tonal(
              onPressed: () => setState(() => _downloadableOnly = false),
              child: const Text('Show everything'),
            )
          else if (r.source != PluginManager.allSources && _online.length > 1)
            FilledButton.tonal(
              onPressed: () => _setSource(PluginManager.allSources),
              child: const Text('Search all sources'),
            ),
        ],
      );
    }
    return ListView.builder(
      padding: const EdgeInsets.only(top: 4, bottom: bottomSpace),
      itemCount: items.length + (failed.isEmpty ? 0 : 1),
      itemBuilder: (context, i) {
        if (i == items.length) {
          return ListTile(
            dense: true,
            leading: Icon(Icons.cloud_off_rounded, color: scheme.error, size: 20),
            title: Text(
              '${failed.map((f) => _sourceLabel(f.$1)).join(', ')} could not search',
              style: TextStyle(color: scheme.onSurfaceVariant),
            ),
            trailing: TextButton(onPressed: _retry, child: const Text('Retry')),
          );
        }
        final e = items[i];
        if (e.track case final t?) {
          return SwipeSong(
            t,
            onLeft: () => player.addNext(t),
            child: SearchResult(t, adding: widget.adding, onPlay: () => _play(t)),
          );
        }
        return ListTile(
          leading: Cover(e.art, size: 48, radius: 10, round: e.kind == EntryKind.artist),
          title: Text(e.title, maxLines: 1, overflow: TextOverflow.ellipsis),
          subtitle: Text(
            [if (e.subtitle.isNotEmpty) e.subtitle, plugins.nameOf(e.source)].join(' · '),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          onTap: () => openEntry(context, e),
        );
      },
    );
  }
}

/// One song in search results: cover, title, artist, a small source label
/// and its length, a play button and a menu with everything else.
class SearchResult extends StatelessWidget {
  const SearchResult(this.track, {super.key, required this.onPlay, this.adding = false});
  final Track track;
  final VoidCallback onPlay;
  final bool adding;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final t = track;
    final ms = t.durationMs;
    return ValueListenableBuilder(
      valueListenable: player.current,
      builder: (context, now, _) => InkWell(
        onTap: onPlay,
        onLongPress: () => trackMenu(context, t),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 7, 4, 7),
          child: Row(
            children: [
              Cover(t.art, size: 48, radius: 10),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      t.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontWeight: FontWeight.w600,
                        fontSize: 15,
                        color: now?.id == t.id ? scheme.primary : null,
                      ),
                    ),
                    const SizedBox(height: 3),
                    Row(
                      children: [
                        _SourceTag(sourceLabel(t)),
                        const SizedBox(width: 6),
                        Flexible(
                          child: Text(
                            [
                              if (t.artist.isNotEmpty) t.artist,
                              if (ms != null && ms > 0) clock(Duration(milliseconds: ms)),
                            ].join(' · '),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(fontSize: 13, color: scheme.onSurfaceVariant),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
              IconButton(
                tooltip: adding ? 'Add to queue' : 'Play',
                icon: Icon(
                  adding ? Icons.add_circle_outline_rounded : Icons.play_circle_fill_rounded,
                  color: scheme.primary,
                  size: 30,
                ),
                onPressed: onPlay,
              ),
              IconButton(
                tooltip: 'More options',
                icon: const Icon(Icons.more_vert_rounded),
                onPressed: () => trackMenu(context, t),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// A small label saying where a result comes from.
class _SourceTag extends StatelessWidget {
  const _SourceTag(this.label);
  final String label;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 120),
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: scheme.primary.withValues(alpha: 0.14),
          borderRadius: BorderRadius.circular(6),
        ),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
          child: Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: scheme.primary),
          ),
        ),
      ),
    );
  }
}

/// One search: the query, what kind of result, where, and what each source
/// has answered so far.
class _Search {
  _Search(this.query, this.kind, this.source, this.sources);
  final String query, source;
  final ResultKind kind;
  final List<String> sources;
  final Map<String, SourceResult> answers = {};
  bool loading = false;

  List<String> get waiting => [
    for (final id in sources)
      if (answers[id] == null) id,
  ];

  List<(String, String)> get failed => [
    for (final id in sources)
      if (answers[id]?.error case final e?) (id, '$e'),
  ];

  /// All answers in one list: this phone first, then the sources taking
  /// turns, so no source buries the others. The same song from several
  /// sources is shown once, from the first source that has it.
  List<Entry> get merged => mergeResults([
    for (final id in sources) answers[id]?.items ?? const <Entry>[],
  ], leadFirst: sources.firstOrNull == PluginManager.localSource);
}

/// Takes one result from each list in turn, so no source buries the others,
/// and drops songs already taken from an earlier source. With [leadFirst]
/// the whole first list (this phone's songs) goes before the rest.
List<Entry> mergeResults(List<List<Entry>> lists, {bool leadFirst = false}) {
  final out = <Entry>[];
  final ids = <String>{}, songs = <String>{};
  void take(Entry e) {
    if (!ids.add('${e.kind}|${e.id}')) return;
    if (e.track case final t? when !songs.add(songKey(t))) return;
    out.add(e);
  }

  final lead = leadFirst && lists.isNotEmpty;
  if (lead) lists.first.forEach(take);
  final rest = lead ? lists.sublist(1) : lists;
  final longest = rest.fold(0, (n, l) => l.length > n ? l.length : n);
  for (var i = 0; i < longest; i++) {
    for (final l in rest) {
      if (i < l.length) take(l[i]);
    }
  }
  return out;
}
