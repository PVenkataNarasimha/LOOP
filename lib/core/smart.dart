import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'device.dart';
import 'downloads.dart';
import 'library.dart';
import 'models.dart';

/// Which songs Smart downloads keeps first.
enum SmartPriority {
  mostPlayed('Most played', 'Songs you play most often'),
  recent('Recently played', 'Songs you played lately'),
  liked('Liked songs first', 'Liked songs, then the most played');

  const SmartPriority(this.label, this.detail);
  final String label, detail;
}

/// A song Smart downloads would like to keep, best first.
class SmartCandidate {
  const SmartCandidate(this.track, this.score, this.bytes, {this.liked = false});
  final Track track;
  final double score;

  /// Expected size: the saved size when known, else worked out from its length.
  final int bytes;
  final bool liked;
}

/// About 160 kbit/s audio, or 4 MB when the length is unknown.
int estimateBytes(Track t) {
  final ms = t.durationMs;
  return ms == null || ms <= 0 ? 4 << 20 : ms * 20;
}

/// Songs eligible for Smart downloads, best first. A song qualifies once it
/// was played at least [minPlays] times, or it is liked and was played.
List<SmartCandidate> smartCandidates(
  Iterable<PlayCount> plays,
  Set<String> liked,
  SmartPriority priority,
  DateTime now, {
  int minPlays = 3,
}) {
  final out = <SmartCandidate>[];
  for (final c in mergedPlays(plays)) {
    if (c.track.isLocal) continue;
    final isLiked = liked.contains(songKey(c.track));
    if (c.count < minPlays && !(isLiked && c.count > 0)) continue;
    final days = max(0, now.difference(c.last).inHours / 24);
    final fresh = pow(0.5, days / 30).toDouble();
    final score = switch (priority) {
      SmartPriority.mostPlayed => c.count * (0.5 + fresh) + (isLiked ? 2 : 0),
      SmartPriority.recent => 10 * fresh + c.count * 0.1,
      SmartPriority.liked => (isLiked ? 1000 : 0) + c.count * (0.5 + fresh),
    };
    out.add(SmartCandidate(c.track, score, estimateBytes(c.track), liked: isLiked));
  }
  out.sort((a, b) => b.score.compareTo(a.score));
  return out;
}

/// What to keep and what to let go so smart copies fit in [limit] bytes.
///
/// [have] maps the ids of songs already kept to their sizes. Songs are taken
/// best first until the budget is used; kept songs that no longer make the
/// cut are removed, except liked ones when [protectLiked] is on (those still
/// count towards the budget, so fewer new songs fit).
({List<Track> add, List<String> remove}) smartPlan(
  List<SmartCandidate> ranked,
  Map<String, int> have, {
  required int limit,
  required bool protectLiked,
  required Set<String> likedIds,
  bool Function(Track)? allowed,
}) {
  var used = 0;
  final keep = <String>{};
  // Protected songs are kept first, whatever their rank.
  if (protectLiked) {
    for (final e in have.entries) {
      if (likedIds.contains(e.key)) {
        keep.add(e.key);
        used += e.value;
      }
    }
  }
  final add = <Track>[];
  for (final c in ranked) {
    final id = c.track.id;
    if (keep.contains(id)) continue;
    final size = have[id] ?? c.bytes;
    if (used + size > limit) continue;
    if (have.containsKey(id)) {
      keep.add(id);
      used += size;
    } else if (allowed == null || allowed(c.track)) {
      add.add(c.track);
      used += size;
    }
  }
  return (
    add: add,
    remove: [
      for (final id in have.keys)
        if (!keep.contains(id)) id,
    ],
  );
}

/// One thing Smart downloads did, for its history.
class SmartEvent {
  const SmartEvent(this.at, this.text);
  final DateTime at;
  final String text;
  Json toJson() => {'at': at.millisecondsSinceEpoch, 'text': text};
}

/// Keeps copies of frequently played songs for offline listening, within a
/// storage limit, only from sources that allow it. Off until turned on.
class SmartDownloads extends ChangeNotifier {
  SmartDownloads(this.downloads, this.library);
  final DownloadManager downloads;
  final Library library;
  SharedPreferences? _prefs;

  Future<void> init() async {
    _prefs = await SharedPreferences.getInstance();
    try {
      final raw = _prefs!.getString('smart.history');
      if (raw != null) {
        history = [
          for (final j in (jsonDecode(raw) as List).whereType<Map>())
            SmartEvent(DateTime.fromMillisecondsSinceEpoch(j['at'] as int), '${j['text']}'),
        ];
      }
    } catch (_) {
      history = [];
    }
    library.addListener(_libraryChanged);
  }

  bool get enabled => _prefs?.getBool('smart.enabled') ?? false;
  int get limitMb => _prefs?.getInt('smart.limitMb') ?? 1024;
  bool get wifiOnly => _prefs?.getBool('smart.wifiOnly') ?? true;
  int get minFreeMb => _prefs?.getInt('smart.minFreeMb') ?? 1024;
  bool get protectLiked => _prefs?.getBool('smart.protectLiked') ?? true;
  SmartPriority get priority =>
      SmartPriority.values.asNameMap()[_prefs?.getString('smart.priority')] ??
      SmartPriority.mostPlayed;

  Future<void> set({
    bool? enabled,
    int? limitMb,
    bool? wifiOnly,
    int? minFreeMb,
    bool? protectLiked,
    SmartPriority? priority,
  }) async {
    final p = _prefs;
    if (p == null) return;
    if (enabled != null) await p.setBool('smart.enabled', enabled);
    if (limitMb != null) await p.setInt('smart.limitMb', limitMb);
    if (wifiOnly != null) await p.setBool('smart.wifiOnly', wifiOnly);
    if (minFreeMb != null) await p.setInt('smart.minFreeMb', minFreeMb);
    if (protectLiked != null) await p.setBool('smart.protectLiked', protectLiked);
    if (priority != null) await p.setString('smart.priority', priority.name);
    notifyListeners();
    if (enabled == false) {
      _log('Turned off; kept songs stay until removed');
    } else {
      unawaited(run());
    }
  }

  List<SmartEvent> history = [];
  String? status;

  void _log(String text) {
    history.insert(0, SmartEvent(DateTime.now(), text));
    if (history.length > 100) history.removeLast();
    _prefs?.setString('smart.history', jsonEncode([for (final e in history) e.toJson()]));
    notifyListeners();
  }

  void _setStatus(String? s) {
    if (s == status) return;
    status = s;
    notifyListeners();
  }

  Timer? _soon;
  int _plays = -1;

  /// Looks again a minute after a new play is counted.
  void _libraryChanged() {
    final n = library.plays.values.fold(0, (a, c) => a + c.count);
    if (n == _plays) return;
    final first = _plays < 0;
    _plays = n;
    if (first || !enabled) return;
    _soon?.cancel();
    _soon = Timer(const Duration(minutes: 1), run);
  }

  bool _running = false;

  /// Brings the kept songs in line with listening and the settings.
  Future<void> run() async {
    if (!enabled || _running) return;
    _running = true;
    try {
      final net = await Device.network();
      if (net != null && !net.online) return _setStatus('Waiting for an internet connection');
      if (wifiOnly && net != null && !net.unmetered) return _setStatus('Waiting for Wi-Fi');
      final free = await Device.freeBytes();
      final lowSpace = free != null && free < minFreeMb * (1 << 20);
      final likedKeys = {for (final t in library.liked) songKey(t)};
      final ranked = smartCandidates(library.plays.values, likedKeys, priority, DateTime.now());
      final have = {
        for (final d in downloads.items.values)
          if (d.kind == DownloadKind.smart)
            d.id: d.received > 0 ? d.received : estimateBytes(d.track),
      };
      final plan = smartPlan(
        ranked,
        have,
        limit: limitMb * (1 << 20),
        protectLiked: protectLiked,
        likedIds: {for (final t in library.liked) t.id},
        allowed: (t) =>
            downloads.support(t, DownloadKind.smart) == DownloadSupport.allowed &&
            downloads.items[t.id] == null,
      );
      for (final id in plan.remove) {
        final title = downloads.items[id]?.track.title ?? 'a song';
        await downloads.remove(id);
        _log('Removed $title to make room for songs you play more');
      }
      if (lowSpace) {
        return _setStatus('Paused: less than $minFreeMb MB free on the phone');
      }
      for (final t in plan.add) {
        if (downloads.download(t, kind: DownloadKind.smart) == null) _log('Keeping ${t.title}');
      }
      final skipped = ranked
          .where(
            (c) => downloads.support(c.track, DownloadKind.smart) == DownloadSupport.notOffered,
          )
          .length;
      _setStatus(
        ranked.isEmpty
            ? 'Play songs a few times and they will be kept here'
            : skipped == ranked.length
            ? 'Your music sources do not allow keeping songs offline'
            : null,
      );
    } catch (e) {
      debugPrint('LOOP: smart downloads: $e');
      _setStatus('Could not check: $e');
    } finally {
      _running = false;
    }
  }

  @override
  void dispose() {
    _soon?.cancel();
    library.removeListener(_libraryChanged);
    super.dispose();
  }
}
