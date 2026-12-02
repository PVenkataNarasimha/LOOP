import 'dart:async';

import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';

import '../core/models.dart';
import 'glass.dart';
import 'wrapped.dart';

const bottomSpace = 168.0;

Widget screenTitle(String text, {List<Widget> actions = const []}) => Padding(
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

Widget screenHeading(String text) => Padding(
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
        screenHeading(title),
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
              padding: const EdgeInsets.only(bottom: bottomSpace),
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
                  PlayRow(
                    s.data!.tracks,
                    extra: SaveButton(
                      title: widget.title,
                      art: s.data!.art ?? widget.art,
                      tracks: s.data!.tracks,
                    ),
                  ),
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

/// Saves an album, chart or online playlist to the library.
class SaveButton extends StatelessWidget {
  const SaveButton({super.key, required this.title, required this.art, required this.tracks});
  final String title;
  final String? art;
  final List<Track> tracks;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: library,
    builder: (context, _) {
      final id = 'saved:${tracks.firstOrNull?.source}:$title';
      final saved = library.playlists.any((p) => p.id == id);
      return OutlinedButton.icon(
        onPressed: saved || tracks.isEmpty
            ? null
            : () {
                library.add(Playlist(id, title, List.of(tracks), art));
                toast(context, 'Saved to Library');
              },
        icon: Icon(saved ? Icons.check_rounded : Icons.library_add_rounded),
        label: Text(saved ? 'Saved' : 'Save'),
      );
    },
  );
}

class PlayRow extends StatelessWidget {
  const PlayRow(this.tracks, {super.key, this.extra});
  final List<Track> tracks;
  final Widget? extra;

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
        ?extra,
      ],
    ),
  );
}

// ---- Library ----------------------------------------------------------------------

class LibraryScreen extends StatefulWidget {
  const LibraryScreen({super.key});
  @override
  State<LibraryScreen> createState() => _LibraryScreenState();
}

class _LibraryScreenState extends State<LibraryScreen> {
  bool _importing = false;

  @override
  void initState() {
    super.initState();
    findCovers();
  }

  Future<void> _import() async {
    final url = await askText(context, 'Import playlist', 'Paste a playlist or album link');
    if (url == null || !mounted) return;
    setState(() => _importing = true);
    try {
      final p = await plugins.importFrom(url);
      library.add(p);
      findCovers();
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
      final songs = library.allSongs;
      return ListView(
        padding: const EdgeInsets.only(bottom: bottomSpace),
        children: [
          screenTitle(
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
                      () => openLiked(context),
                    ),
                    row(
                      Icons.phone_android_rounded,
                      'On this phone',
                      library.local.length,
                      () => openLocal(context),
                    ),
                    row(Icons.music_note_rounded, 'Songs', songs.length, () => openSongs(context)),
                    row(
                      Icons.album_rounded,
                      'Albums',
                      groupTracks(songs, (t) => t.album).length,
                      () => openGroups(context, 'Albums', (t) => t.album),
                    ),
                    row(
                      Icons.person_rounded,
                      'Artists',
                      groupTracks(songs, mainArtist).length,
                      () => openGroups(context, 'Artists', mainArtist, round: true),
                    ),
                    row(
                      Icons.history_rounded,
                      'Recently played',
                      library.recent.length,
                      () => _openList(context, 'Recently played', () => library.recent, null),
                    ),
                    row(
                      Icons.trending_up_rounded,
                      'Most played',
                      library.mostPlayed.length,
                      () => _openList(context, 'Most played', () => library.mostPlayed, null),
                    ),
                    ListTile(
                      leading: Icon(
                        Icons.auto_awesome_rounded,
                        color: Theme.of(context).colorScheme.primary,
                      ),
                      title: const Text(
                        'LOOP Wrapped',
                        style: TextStyle(fontWeight: FontWeight.w700),
                      ),
                      trailing: const Icon(Icons.chevron_right_rounded),
                      onTap: () =>
                          Navigator.of(context)
                              .push(MaterialPageRoute<void>(builder: (_) => const WrappedPage())),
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
          screenHeading('Playlists'),
          if (library.playlists.isEmpty)
            const Message('Create a playlist, or import one from a link.'),
          for (final p in library.playlists)
            ListTile(
              leading: PlaylistCover(p, size: 54, radius: 12),
              title: Text(p.name, style: const TextStyle(fontWeight: FontWeight.w700)),
              subtitle: Text('${p.tracks.length} songs'),
              onTap: () => openPlaylist(context, p),
            ),
        ],
      );
    },
  );
}

/// Looks up covers for playlists that have none.
Future<void> findCovers() async {
  if (plugins.preferredSource == null) return;
  for (final p in List.of(library.playlists)) {
    await library.findCover(p, plugins.artFor);
  }
}

void _openList(
  BuildContext context,
  String title,
  List<Track> Function() tracks,
  void Function(Track)? remove, {
  Playlist? playlist,
  bool sorted = false,
}) => Navigator.of(context).push(
  MaterialPageRoute<void>(
    builder: (_) => _LocalList(title, tracks, remove, playlist: playlist, sorted: sorted),
  ),
);

void openLiked(BuildContext context) =>
    _openList(context, 'Liked songs', () => library.liked, library.toggleLike);

void openLocal(BuildContext context) =>
    _openList(context, 'On this phone', () => library.local, library.removeFile);

void openPlaylist(BuildContext context, Playlist p) =>
    _openList(context, p.name, () => p.tracks, (t) => library.removeFrom(p, t), playlist: p);

void openSongs(BuildContext context) =>
    _openList(context, 'Songs', () => library.allSongs, null, sorted: true);

/// Albums or artists of every song in the library.
void openGroups(
  BuildContext context,
  String title,
  String? Function(Track) key, {
  bool round = false,
}) =>
    Navigator.of(context)
        .push(MaterialPageRoute<void>(builder: (_) => _Groups(title, key, round: round)));

class _Groups extends StatelessWidget {
  const _Groups(this.title, this.keyOf, {this.round = false});
  final String title;
  final String? Function(Track) keyOf;
  final bool round;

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
              final groups = groupTracks(library.allSongs, keyOf).entries.toList();
              return ListView.builder(
                padding: const EdgeInsets.only(bottom: bottomSpace),
                itemCount: groups.length + 1,
                itemBuilder: (context, i) {
                  if (i == 0) {
                    return Column(
                      children: [
                        Row(
                          children: [
                            const BackButton(),
                            Text(
                              title,
                              style: const TextStyle(fontSize: 24, fontWeight: FontWeight.w900),
                            ),
                          ],
                        ),
                        if (groups.isEmpty)
                          const Message('Songs you like, add or play will be grouped here.'),
                      ],
                    );
                  }
                  final MapEntry(key: name, value: songs) = groups[i - 1];
                  return ListTile(
                    leading: Cover(
                      songs.map((t) => t.art).nonNulls.firstOrNull,
                      size: 54,
                      radius: 12,
                      round: round,
                    ),
                    title: Text(
                      name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontWeight: FontWeight.w700),
                    ),
                    subtitle: Text(songs.length == 1 ? '1 song' : '${songs.length} songs'),
                    onTap: () => _openList(
                      context,
                      name,
                      () => groupTracks(library.allSongs, keyOf)[name] ?? const [],
                      null,
                    ),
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

class _LocalList extends StatefulWidget {
  const _LocalList(this.title, this.tracks, this.remove, {this.playlist, this.sorted = false});
  final String title;
  final List<Track> Function() tracks;
  final void Function(Track)? remove;
  final Playlist? playlist;

  /// Starts sorted by title instead of in the order songs were added.
  final bool sorted;

  @override
  State<_LocalList> createState() => _LocalListState();
}

class _LocalListState extends State<_LocalList> {
  late SongSort _sort = widget.sorted ? SongSort.title : SongSort.added;
  String _query = '';

  String get title => widget.title;
  Playlist? get playlist => widget.playlist;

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

  Widget _tools() => Padding(
    padding: const EdgeInsets.fromLTRB(16, 0, 8, 4),
    child: Row(
      children: [
        Expanded(
          child: TextField(
            decoration: const InputDecoration(
              hintText: 'Filter',
              prefixIcon: Icon(Icons.search_rounded),
              isDense: true,
              border: OutlineInputBorder(borderRadius: BorderRadius.all(Radius.circular(24))),
            ),
            onChanged: (q) => setState(() => _query = q),
          ),
        ),
        PopupMenuButton<SongSort>(
          tooltip: 'Sort',
          icon: const Icon(Icons.sort_rounded),
          initialValue: _sort,
          onSelected: (s) => setState(() => _sort = s),
          itemBuilder: (_) => [
            for (final s in SongSort.values) PopupMenuItem(value: s, child: Text(s.label)),
          ],
        ),
      ],
    ),
  );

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
              final all = widget.tracks();
              final list = filterSongs(all, _query, _sort);
              final remove = widget.remove;
              return ListView.builder(
                padding: const EdgeInsets.only(bottom: bottomSpace),
                itemCount: list.length + 1,
                itemBuilder: (context, i) {
                  if (i > 0) {
                    final t = list[i - 1];
                    return TrackTile(
                      t,
                      onTap: () => player.playAll(list, i - 1),
                      onRemove: remove == null ? null : () => remove(t),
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
                      if (playlist != null)
                        PlaylistCover(
                          playlist!,
                          size: MediaQuery.sizeOf(context).height < 500 ? 120 : 200,
                          radius: 26,
                        ),
                      if (all.isEmpty)
                        const Message('Nothing here yet.')
                      else ...[
                        PlayRow(list),
                        // Filtering helps only once a list is longer than a screen.
                        if (all.length > 8) _tools(),
                        if (list.isEmpty) const Message('No songs match.'),
                      ],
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
