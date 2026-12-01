import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../core/models.dart';
import 'glass.dart';
import 'screens.dart';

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
    bool current() => mounted && _text.text == text && _results == null;
    _debounce = Timer(const Duration(milliseconds: 350), () {
      plugins.suggest(q).then((s) {
        if (current()) setState(() => _suggestions = s);
      });
      final source = plugins.preferredSource;
      if (source == null) return;
      plugins.search(q, 'Track', source: source).then((list) {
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
    setState(() {
      if (filter != null) _filter = filter;
      _live = [];
      _suggestions = [];
      _results = plugins.search(query, _filter);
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

  @override
  Widget build(BuildContext context) {
    final filters = widget.adding
        ? const ['Track']
        : const ['Track', 'Album', 'Artist', 'Playlist'];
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
                decoration: InputDecoration(
                  hintText: widget.adding ? 'Search songs to add' : 'Songs, albums, artists',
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
      if (s.hasError) return Message('Search failed.\n${s.error}', action: _search);
      final list = s.data!;
      if (list.isEmpty) {
        return Message(
          plugins.preferredSource == null
              ? 'Install a music source in Settings, Plugins.'
              : 'Nothing found.',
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
