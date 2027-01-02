typedef Json = Map<String, dynamic>;

String? _art(dynamic a) => a is Map ? (a['url_high'] ?? a['url'] ?? a['url_low']) as String? : null;

String artistNames(dynamic list) => (list as List? ?? [])
    .map((a) => a is Map ? '${a['name'] ?? ''}' : '$a')
    .where((s) => s.isNotEmpty)
    .join(', ');

class Track {
  const Track({
    required this.id,
    required this.title,
    this.artist = '',
    this.album,
    this.art,
    this.durationMs,
    this.by,
  });

  /// "pluginId::rawId", "local::path" or "match::..." (found when played).
  final String id;
  final String title, artist;
  final String? album, art;
  final int? durationMs;

  /// Who added it to a LAN queue. Not saved to the library.
  final String? by;

  Track addedBy(String? name) => Track(
    id: id,
    title: title,
    artist: artist,
    album: album,
    art: art,
    durationMs: durationMs,
    by: name,
  );

  String get source => id.split('::').first;
  bool get isLocal => source == 'local';

  factory Track.fromPlugin(Json j) => Track(
    id: j['id'] as String,
    title: '${j['title'] ?? ''}',
    artist: artistNames(j['artists']),
    album: (j['album'] as Map?)?['title'] as String?,
    art: _art(j['thumbnail']),
    durationMs: j['duration_ms'] as int?,
  );

  factory Track.fromImport(Json j) => Track(
    id: 'match::${artistNames(j['artists'])}|${j['title']}',
    title: '${j['title'] ?? ''}',
    artist: artistNames(j['artists']),
    album: j['album_title'] as String?,
    art: j['thumbnail_url'] as String?,
    durationMs: j['duration_ms'] as int?,
  );

  factory Track.fromJson(Json j) => Track(
    id: j['id'] as String,
    title: j['title'] as String,
    artist: j['artist'] as String? ?? '',
    album: j['album'] as String?,
    art: j['art'] as String?,
    durationMs: j['durationMs'] as int?,
  );

  Json toJson() => {
    'id': id,
    'title': title,
    'artist': artist,
    'album': album,
    'art': art,
    'durationMs': durationMs,
  };
}

enum EntryKind { track, album, artist, playlist }

/// Anything that can appear in a list: a track, album, artist or playlist.
class Entry {
  const Entry(this.kind, this.id, this.title, this.subtitle, this.art, [this.track]);
  final EntryKind kind;
  final String id, title, subtitle;
  final String? art;
  final Track? track;

  /// The plugin that returned it: the part of the id before "::".
  String get source => id.contains('::') ? id.substring(0, id.indexOf('::')) : '';

  static Entry? fromPlugin(dynamic item) {
    if (item is! Map) return null;
    final d = (item['data'] as Map?)?.cast<String, dynamic>();
    if (d == null) return null;
    final id = '${d['id']}';
    switch (item['type']) {
      case 'Track':
        final t = Track.fromPlugin(d);
        return Entry(EntryKind.track, id, t.title, t.artist, t.art, t);
      case 'Album':
        final artists = artistNames(d['artists']);
        return Entry(
          EntryKind.album,
          id,
          '${d['title']}',
          artists.isEmpty ? '${d['subtitle'] ?? 'Album'}' : artists,
          _art(d['thumbnail']),
        );
      case 'Artist':
        return Entry(
          EntryKind.artist,
          id,
          '${d['name']}',
          '${d['subtitle'] ?? 'Artist'}',
          _art(d['thumbnail']),
        );
      case 'Playlist':
        return Entry(
          EntryKind.playlist,
          id,
          '${d['title']}',
          '${d['owner'] ?? 'Playlist'}',
          _art(d['thumbnail']),
        );
    }
    return null;
  }

  static List<Entry> list(dynamic items) =>
      (items as List? ?? []).map(fromPlugin).whereType<Entry>().toList();
}

/// A search hint; [kind] is null for plain text.
class Suggestion {
  const Suggestion(this.title, {this.subtitle = '', this.art, this.kind});
  final String title, subtitle;
  final String? art;
  final EntryKind? kind;

  static Suggestion? fromPlugin(dynamic s) {
    if (s is! Map) return null;
    final d = s['data'];
    if (s['type'] == 'Query') return d is String && d.isNotEmpty ? Suggestion(d) : null;
    if (d is! Map || '${d['title'] ?? ''}'.isEmpty) return null;
    return Suggestion(
      '${d['title']}',
      subtitle: '${d['subtitle'] ?? ''}',
      art: _art(d['thumbnail']),
      kind: switch (d['kind']) {
        'Track' => EntryKind.track,
        'Album' => EntryKind.album,
        'Artist' => EntryKind.artist,
        'Playlist' => EntryKind.playlist,
        _ => null,
      },
    );
  }
}

class Section {
  const Section(this.title, this.items);
  final String title;
  final List<Entry> items;
}

class Collection {
  const Collection(this.title, this.subtitle, this.art, this.tracks, [this.albums = const []]);
  final String title, subtitle;
  final String? art;
  final List<Track> tracks;
  final List<Entry> albums;
}

class Playlist {
  Playlist(this.id, this.name, this.tracks, [this.art]);

  /// Its own cover; without one, covers of its songs are shown.
  String? art;

  /// Up to four different covers from its songs.
  List<String> get covers => {
    for (final t in tracks)
      if (t.art case final a? when a.isNotEmpty) a,
  }.take(4).toList();

  final String id;
  String name;
  final List<Track> tracks;

  factory Playlist.fromJson(Json j) => Playlist(
    j['id'] as String,
    j['name'] as String,
    (j['tracks'] as List).map((t) => Track.fromJson((t as Map).cast<String, dynamic>())).toList(),
    j['art'] as String?,
  );
  Json toJson() => {
    'id': id,
    'name': name,
    'art': art,
    'tracks': tracks.map((t) => t.toJson()).toList(),
  };
}

class LyricWord {
  const LyricWord(this.startMs, this.text);
  final int startMs;
  final String text;
}

class LyricLine {
  const LyricLine(this.startMs, this.text, [this.words = const []]);
  final int startMs;
  final String text;
  final List<LyricWord> words;
}

class SongLyrics {
  const SongLyrics({this.lines = const [], this.plain, this.instrumental = false, this.source});
  final List<LyricLine> lines;
  final String? plain, source;
  final bool instrumental;
  bool get synced => lines.isNotEmpty;

  factory SongLyrics.fromPlugin(Json j, Json? meta) {
    final lines = <LyricLine>[];
    for (final l in (j['lines'] as List? ?? []).cast<Map>()) {
      final start = l['start_ms'] as int;
      final tokens = (l['tokens'] as List? ?? []).cast<Map>();
      // Offsets may be absolute or relative to the line.
      final relative = tokens.isNotEmpty && (tokens.first['offset_ms'] as int) < start;
      lines.add(
        LyricLine(start, '${l['content']}', [
          for (final t in tokens)
            LyricWord((t['offset_ms'] as int) + (relative ? start : 0), '${t['text']}'),
        ]),
      );
    }
    final lrc = j['lrc'] as String?;
    return SongLyrics(
      lines: lines.isEmpty && lrc != null ? parseLrc(lrc) : lines,
      plain: j['plain'] as String?,
      instrumental: j['is_instrumental'] == true,
      source: meta?['source'] as String?,
    );
  }
}

final _stamp = RegExp(r'\[(\d+):(\d{1,2})(?:[.:](\d{1,3}))?\]');

/// A word stamp in "enhanced" LRC: <mm:ss.xx>word
final _wordStamp = RegExp(r'<(\d+):(\d{1,2})(?:[.:](\d{1,3}))?>');

int _stampMs(Match m) =>
    int.parse(m[1]!) * 60000 + int.parse(m[2]!) * 1000 + int.parse((m[3] ?? '0').padRight(3, '0'));

List<LyricLine> parseLrc(String text) {
  final out = <LyricLine>[];
  for (final row in text.split('\n')) {
    final stamps = _stamp.allMatches(row).toList();
    if (stamps.isEmpty) continue;
    final body = row.replaceAll(_stamp, '');
    // Word timings are used only when the file has them; they are never guessed.
    final words = <LyricWord>[];
    final marks = _wordStamp.allMatches(body).toList();
    for (var i = 0; i < marks.length; i++) {
      final end = i + 1 < marks.length ? marks[i + 1].start : body.length;
      final w = body.substring(marks[i].end, end);
      if (w.trim().isNotEmpty) words.add(LyricWord(_stampMs(marks[i]), w));
    }
    final content = body.replaceAll(_wordStamp, '').replaceAll(RegExp(r'\s+'), ' ').trim();
    for (final m in stamps) {
      // A line repeated under several stamps has word timings for one of them only.
      out.add(LyricLine(_stampMs(m), content, stamps.length == 1 ? words : const []));
    }
  }
  out.sort((a, b) => a.startMs.compareTo(b.startMs));
  return out;
}

/// Index of the line being sung at [ms], or -1 before the first line.
int activeLine(List<LyricLine> lines, int ms) {
  var lo = 0, hi = lines.length - 1, found = -1;
  while (lo <= hi) {
    final mid = (lo + hi) >> 1;
    if (lines[mid].startMs <= ms) {
      found = mid;
      lo = mid + 1;
    } else {
      hi = mid - 1;
    }
  }
  return found;
}

String _norm(String s) => s
    .toLowerCase()
    .replaceAll(RegExp(r'[\(\[].*?[\)\]]'), ' ')
    .replaceAll(RegExp(r'[^\p{L}\p{N}]+', unicode: true), ' ')
    .trim();

/// The same song from any source: its normalised title and first artist.
///
/// Ids differ between sources (and "match::" ids change once matched), so
/// statistics, de-duplication and recommendations group songs by this key.
String songKey(Track t) {
  final title = _norm(t.title);
  final artist = _norm(mainArtist(t) ?? '');
  return title.isEmpty ? t.id : '$artist|$title';
}

/// Keeps the first of each song, by [songKey].
List<Track> uniqueSongs(Iterable<Track> tracks) {
  final seen = <String>{};
  return [
    for (final t in tracks)
      if (seen.add(songKey(t))) t,
  ];
}

/// True when [candidate] is very likely the same recording as [wanted]: the
/// title matches, an artist is shared and, when both are known, the lengths
/// agree. Checked before a song from another source is played in its place.
bool sameSong(Track wanted, Track candidate) {
  final a = _songTitle(wanted), b = _songTitle(candidate);
  if (a.isEmpty || a != b) return false;
  final wa = _norm(wanted.artist).split(' ').toSet()..remove('');
  final ca = _norm(candidate.artist).split(' ').toSet()..remove('');
  if (wa.isNotEmpty && wa.intersection(ca).isEmpty) return false;
  final x = wanted.durationMs, y = candidate.durationMs;
  if (x != null && y != null && x > 0 && y > 0 && (x - y).abs() > 15000) return false;
  return true;
}

/// Songs held once each, also when a source lists one song twice with its
/// artists in another order, or a video puts the artist in the title, which
/// [songKey] alone takes for two songs.
class SongSet {
  SongSet([Iterable<Track> songs = const []]) {
    songs.forEach(add);
  }
  final _byTitle = <String, List<Track>>{};

  bool contains(Track t) =>
      _byTitle[_songTitle(t)]?.any(
        (s) => s.id == t.id || artistKey(s) == artistKey(t) || sameSong(s, t),
      ) ??
      false;

  /// False when the song was there already.
  bool add(Track t) {
    if (contains(t)) return false;
    (_byTitle[_songTitle(t)] ??= []).add(t);
    return true;
  }
}

/// The normalised title without a leading "Artist - " that video sources
/// put in front ("Daft Punk - One More Time (Official Video)").
String _songTitle(Track t) {
  final m = RegExp(r'^(.+?)\s+[-–—]\s+(.+)$').firstMatch(t.title);
  if (m != null) {
    final before = _norm(m[1]!).split(' ').toSet()..remove('');
    final artist = _norm(t.artist).split(' ').toSet()..remove('');
    if (before.isNotEmpty && artist.containsAll(before)) return _norm(m[2]!);
  }
  return _norm(t.title);
}

/// The song's title for searching other sources: without a leading
/// "Artist - " and without bracketed extras such as "(Official Video)".
String searchTitle(Track t) {
  var title = t.title;
  final m = RegExp(r'^(.+?)\s+[-–—]\s+(.+)$').firstMatch(title);
  if (m != null) {
    final before = _norm(m[1]!).split(' ').toSet()..remove('');
    final artist = _norm(t.artist).split(' ').toSet()..remove('');
    if (before.isNotEmpty && artist.containsAll(before)) title = m[2]!;
  }
  final clean = title.replaceAll(RegExp(r'[\(\[].*?[\)\]]'), ' ').replaceAll(RegExp(r'\s+'), ' ');
  return clean.trim().isEmpty ? t.title : clean.trim();
}

/// Scores how well [candidate] matches [wanted]; higher is better.
double matchScore(Track wanted, Track candidate) {
  final a = _norm(wanted.title), b = _norm(candidate.title);
  var score = a == b ? 3.0 : (b.contains(a) || a.contains(b) ? 1.5 : 0.0);
  final wa = _norm(wanted.artist).split(' ').toSet()..remove('');
  final ca = _norm(candidate.artist).split(' ').toSet()..remove('');
  if (wa.isNotEmpty) score += 2 * wa.intersection(ca).length / wa.length;
  if (wanted.durationMs != null && candidate.durationMs != null) {
    final diff = (wanted.durationMs! - candidate.durationMs!).abs();
    score += diff < 4000 ? 1 : (diff > 30000 ? -1 : 0);
  }
  return score;
}

/// Songs grouped by [key] (an album or artist name), names sorted A to Z.
/// Songs without a name are left out.
Map<String, List<Track>> groupTracks(List<Track> tracks, String? Function(Track) key) {
  final out = <String, List<Track>>{};
  for (final t in tracks) {
    final k = key(t)?.trim();
    if (k == null || k.isEmpty) continue;
    (out[k] ??= []).add(t);
  }
  final names = out.keys.toList()..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
  return {for (final n in names) n: out[n]!};
}

/// The first artist in a credit such as "A, B & C".
/// The main artist as a key for counting, empty when unknown.
String artistKey(Track t) => (mainArtist(t) ?? '').trim().toLowerCase();

String? mainArtist(Track t) => t.artist.split(RegExp(r',|&| feat\.? | x ')).first.trim();

enum SongSort {
  added('As added'),
  title('Title'),
  artist('Artist'),
  album('Album');

  const SongSort(this.label);
  final String label;
}

/// Songs matching [query] in title, artist or album, in [sort] order.
List<Track> filterSongs(List<Track> tracks, String query, SongSort sort) {
  final q = query.trim().toLowerCase();
  final out = q.isEmpty
      ? List.of(tracks)
      : tracks
            .where(
              (t) =>
                  t.title.toLowerCase().contains(q) ||
                  t.artist.toLowerCase().contains(q) ||
                  (t.album?.toLowerCase().contains(q) ?? false),
            )
            .toList();
  int by(String a, String b) => a.toLowerCase().compareTo(b.toLowerCase());
  switch (sort) {
    case SongSort.added:
      break;
    case SongSort.title:
      out.sort((a, b) => by(a.title, b.title));
    case SongSort.artist:
      out.sort((a, b) => by(a.artist, b.artist));
    case SongSort.album:
      out.sort((a, b) => by(a.album ?? '', b.album ?? ''));
  }
  return out;
}
