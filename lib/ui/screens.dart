import 'dart:async';

import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';

import '../core/models.dart';
import 'glass.dart';
import 'downloads_page.dart';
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

/// A friendly empty screen: an icon, a title, a line of help and actions.
class EmptyState extends StatelessWidget {
  const EmptyState({
    super.key,
    required this.icon,
    required this.title,
    required this.text,
    this.actions = const [],
  });
  final IconData icon;
  final String title, text;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(32, 28, 32, 28),
      child: Column(
        children: [
          DecoratedBox(
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: scheme.primary.withValues(alpha: 0.14),
            ),
            child: Padding(
              padding: const EdgeInsets.all(18),
              child: Icon(icon, size: 34, color: scheme.primary),
            ),
          ),
          const SizedBox(height: 14),
          Text(
            title,
            textAlign: TextAlign.center,
            style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w800),
          ),
          const SizedBox(height: 6),
          Text(
            text,
            textAlign: TextAlign.center,
            style: TextStyle(color: scheme.onSurfaceVariant, height: 1.35),
          ),
          if (actions.isNotEmpty) ...[
            const SizedBox(height: 16),
            Wrap(spacing: 10, runSpacing: 10, alignment: WrapAlignment.center, children: actions),
          ],
        ],
      ),
    );
  }
}

enum PlaylistSort {
  recent('Recently added'),
  name('Name'),
  size('Most songs');

  const PlaylistSort(this.label);
  final String label;
}

class LibraryScreen extends StatefulWidget {
  const LibraryScreen({super.key});
  @override
  State<LibraryScreen> createState() => _LibraryScreenState();
}

class _LibraryScreenState extends State<LibraryScreen> {
  bool _importing = false;
  PlaylistSort _sort = PlaylistSort.recent;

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

  Future<void> _newPlaylist() async {
    final n = await askText(context, 'New playlist', 'Name');
    if (n != null) library.create(n);
  }

  List<Playlist> get _playlists {
    final list = List.of(library.playlists);
    switch (_sort) {
      case PlaylistSort.recent:
        break;
      case PlaylistSort.name:
        list.sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
      case PlaylistSort.size:
        list.sort((a, b) => b.tracks.length - a.tracks.length);
    }
    return list;
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([library, downloads]),
    builder: (context, _) {
      final empty =
          library.allSongs.isEmpty && library.playlists.isEmpty && downloads.items.isEmpty;
      final playlists = _playlists;
      return CustomScrollView(
        slivers: [
          SliverToBoxAdapter(
            child: screenTitle(
              'Library',
              actions: [
                IconButton(
                  tooltip: 'Add music files',
                  icon: const Icon(Icons.audio_file_rounded),
                  onPressed: _addFiles,
                ),
                IconButton(
                  tooltip: 'Import from link',
                  icon: _importing
                      ? const SizedBox.square(
                          dimension: 20,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.link_rounded),
                  onPressed: _importing ? null : _import,
                ),
                IconButton(
                  tooltip: 'New playlist',
                  icon: const Icon(Icons.add_rounded),
                  onPressed: _newPlaylist,
                ),
              ],
            ),
          ),
          const SliverToBoxAdapter(child: _Collection()),
          if (empty)
            SliverToBoxAdapter(
              child: EmptyState(
                icon: Icons.library_music_rounded,
                title: 'Your library is empty',
                text:
                    'Like songs, save albums and make playlists, and they will be here. You can '
                    'also add music files from this phone or import a playlist from a link.',
                actions: [
                  FilledButton.tonalIcon(
                    onPressed: _addFiles,
                    icon: const Icon(Icons.audio_file_rounded),
                    label: const Text('Add music files'),
                  ),
                  FilledButton.tonalIcon(
                    onPressed: _importing ? null : _import,
                    icon: const Icon(Icons.link_rounded),
                    label: const Text('Import from link'),
                  ),
                ],
              ),
            )
          else ...[
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(20, 20, 8, 6),
                child: Row(
                  children: [
                    const Expanded(
                      child: Text(
                        'Playlists',
                        style: TextStyle(fontSize: 20, fontWeight: FontWeight.w800),
                      ),
                    ),
                    if (playlists.length > 1)
                      PopupMenuButton<PlaylistSort>(
                        tooltip: 'Sort playlists',
                        initialValue: _sort,
                        onSelected: (s) => setState(() => _sort = s),
                        itemBuilder: (_) => [
                          for (final s in PlaylistSort.values)
                            PopupMenuItem(value: s, child: Text(s.label)),
                        ],
                        child: Padding(
                          padding: const EdgeInsets.all(8),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              const Icon(Icons.sort_rounded, size: 18),
                              const SizedBox(width: 4),
                              Text(_sort.label),
                            ],
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ),
            if (playlists.isEmpty)
              SliverToBoxAdapter(
                child: EmptyState(
                  icon: Icons.queue_music_rounded,
                  title: 'No playlists yet',
                  text: 'Create one, save an album, or import a playlist from a link.',
                  actions: [
                    FilledButton.tonalIcon(
                      onPressed: _newPlaylist,
                      icon: const Icon(Icons.add_rounded),
                      label: const Text('New playlist'),
                    ),
                  ],
                ),
              )
            else
              SliverPadding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                sliver: SliverGrid(
                  gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                    maxCrossAxisExtent: 200,
                    mainAxisSpacing: 14,
                    crossAxisSpacing: 14,
                    childAspectRatio: 0.78,
                  ),
                  delegate: SliverChildBuilderDelegate(
                    (context, i) => _PlaylistCard(playlists[i]),
                    childCount: playlists.length,
                  ),
                ),
              ),
          ],
          // Room for the mini player and navigation bar.
          const SliverToBoxAdapter(child: SizedBox(height: bottomSpace)),
        ],
      );
    },
  );
}

/// The library's sections as one card of tiles.
class _Collection extends StatelessWidget {
  const _Collection();

  @override
  Widget build(BuildContext context) {
    final songs = library.allSongs.length;
    final tiles = <(IconData, String, String, VoidCallback)>[
      (
        Icons.phone_android_rounded,
        'On this phone',
        '${library.local.length}',
        () => openLocal(context),
      ),
      (
        Icons.download_for_offline_rounded,
        'Downloads',
        '${downloads.done.length}',
        () => openDownloads(context),
      ),
      (Icons.music_note_rounded, 'Songs', '$songs', () => openSongs(context)),
      (
        Icons.album_rounded,
        'Albums',
        '${library.albumCount}',
        () => openGroups(context, 'Albums', (t) => t.album),
      ),
      (
        Icons.person_rounded,
        'Artists',
        '${library.artistCount}',
        () => openGroups(context, 'Artists', mainArtist, round: true),
      ),
      (
        Icons.history_rounded,
        'Recently played',
        '${library.recent.length}',
        () => _openList(context, 'Recently played', () => library.recent, null),
      ),
      (
        Icons.trending_up_rounded,
        'Most played',
        '${library.mostPlayed.length}',
        () => _openList(context, 'Most played', () => library.mostPlayed, null),
      ),
      (
        Icons.auto_awesome_rounded,
        'LOOP Wrapped',
        'Your stats',
        () =>
            Navigator.of(context)
                .push(MaterialPageRoute<void>(builder: (_) => const WrappedPage())),
      ),
    ];
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: GlassBox(
        radius: 26,
        padding: const EdgeInsets.all(12),
        child: Material(
          type: MaterialType.transparency,
          child: Column(
            children: [
              _LikedBanner(count: library.liked.length),
              const SizedBox(height: 10),
              LayoutBuilder(
                builder: (context, box) {
                  final columns = box.maxWidth > 560 ? 4 : 2;
                  final w = (box.maxWidth - 8 * (columns - 1)) / columns;
                  return Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      for (final (icon, label, count, tap) in tiles)
                        SizedBox(width: w, child: _CollectionTile(icon, label, count, tap)),
                    ],
                  );
                },
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _LikedBanner extends StatelessWidget {
  const _LikedBanner({required this.count});
  final int count;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final r = BorderRadius.circular(18 * look.n('corner'));
    return Material(
      borderRadius: r,
      clipBehavior: Clip.antiAlias,
      color: Colors.transparent,
      child: Ink(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            colors: [
              scheme.primary.withValues(alpha: 0.55),
              scheme.primary.withValues(alpha: 0.16),
            ],
          ),
        ),
        child: InkWell(
          onTap: () => openLiked(context),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 16, 12, 16),
            child: Row(
              children: [
                Icon(Icons.favorite_rounded, color: scheme.onSurface, size: 30),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text(
                        'Liked songs',
                        style: TextStyle(fontSize: 18, fontWeight: FontWeight.w900),
                      ),
                      Text(
                        count == 1 ? '1 song' : '$count songs',
                        style: TextStyle(color: scheme.onSurface.withValues(alpha: 0.75)),
                      ),
                    ],
                  ),
                ),
                if (count > 0)
                  IconButton.filled(
                    tooltip: 'Play liked songs',
                    onPressed: () => player.playAll(library.liked),
                    icon: const Icon(Icons.play_arrow_rounded),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _CollectionTile extends StatelessWidget {
  const _CollectionTile(this.icon, this.label, this.count, this.onTap);
  final IconData icon;
  final String label, count;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final r = BorderRadius.circular(16 * look.n('corner'));
    return Material(
      color: scheme.onSurface.withValues(alpha: 0.06),
      borderRadius: r,
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 12, 10, 12),
          child: Row(
            children: [
              DecoratedBox(
                decoration: BoxDecoration(
                  color: scheme.primary.withValues(alpha: 0.16),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: SizedBox.square(
                  dimension: 38,
                  child: Icon(icon, size: 21, color: scheme.primary),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 14),
                    ),
                    Text(
                      count,
                      maxLines: 1,
                      style: TextStyle(fontSize: 12.5, color: scheme.onSurfaceVariant),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _PlaylistCard extends StatelessWidget {
  const _PlaylistCard(this.p);
  final Playlist p;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return InkWell(
      borderRadius: BorderRadius.circular(18),
      onTap: () => openPlaylist(context, p),
      child: LayoutBuilder(
        builder: (context, box) => Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            PlaylistCover(p, size: box.maxWidth, radius: 18),
            const SizedBox(height: 8),
            Text(
              p.name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontWeight: FontWeight.w800),
            ),
            Text(
              p.tracks.length == 1 ? '1 song' : '${p.tracks.length} songs',
              style: TextStyle(fontSize: 12.5, color: scheme.onSurfaceVariant),
            ),
          ],
        ),
      ),
    );
  }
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
