import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:just_audio/just_audio.dart';
import 'package:loop/core/device.dart';
import 'package:loop/core/downloads.dart';
import 'package:loop/core/library.dart';
import 'package:loop/core/models.dart';
import 'package:loop/core/player.dart';
import 'package:loop/core/plugins.dart';
import 'package:loop/core/recommend.dart';
import 'package:loop/core/smart.dart';
import 'package:loop/ui/wrapped.dart';
import 'package:shared_preferences/shared_preferences.dart';

Track song(String id, String title, String artist, {String? album, int? ms}) =>
    Track(id: id, title: title, artist: artist, album: album, durationMs: ms);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('same song from different sources', () {
    final a = song('yt::1', 'Blinding Lights', 'The Weeknd', ms: 200000);
    final b = song('saavn::9', 'Blinding Lights (Official Audio)', 'The Weeknd', ms: 201000);

    test('share a key and count once', () {
      expect(songKey(a), songKey(b));
      expect(uniqueSongs([a, b, a]), [a]);
    });

    test('a stand-in must match title, artist and length', () {
      expect(sameSong(a, b), isTrue);
      expect(sameSong(a, song('x::1', 'Blinding Lights', 'Someone Else')), isFalse);
      expect(sameSong(a, song('x::2', 'Save Your Tears', 'The Weeknd')), isFalse);
      expect(sameSong(a, song('x::3', 'Blinding Lights', 'The Weeknd', ms: 260000)), isFalse);
      // Unknown lengths do not block a match.
      expect(sameSong(a, song('x::4', 'Blinding Lights', 'The Weeknd')), isTrue);
    });

    test('video titles with the artist in front still match', () {
      final video = song(
        'yt::1',
        'The Weeknd - Blinding Lights (Official Video)',
        'The Weeknd',
        ms: 203000,
      );
      expect(sameSong(video, a), isTrue);
      expect(searchTitle(video), 'Blinding Lights');
      // A different artist in front is part of the title, not a prefix.
      final cover = song('yt::2', 'Someone - Blinding Lights', 'The Weeknd', ms: 200000);
      expect(sameSong(cover, a), isFalse);
      expect(searchTitle(cover), 'Someone - Blinding Lights');
    });
  });

  test('a play needs 30 seconds, or half of a short song', () {
    expect(heardEnough(const Duration(seconds: 5), const Duration(minutes: 3)), isFalse);
    expect(heardEnough(const Duration(seconds: 30), const Duration(minutes: 3)), isTrue);
    expect(heardEnough(const Duration(seconds: 20), const Duration(seconds: 36)), isTrue);
    expect(heardEnough(const Duration(seconds: 10), const Duration(seconds: 36)), isFalse);
    expect(heardEnough(const Duration(seconds: 29), null), isFalse);
  });

  group('Wrapped', () {
    final now = DateTime(2027, 1, 15);
    final a = song('yt::1', 'Song A', 'Artist X', album: 'Album 1');
    final a2 = song('sv::1', 'Song A', 'Artist X', album: 'album 1');
    final b = song('yt::2', 'Song B', 'Artist Y & Z');
    final plays = [
      PlayCount(a, 3, now, 600000),
      PlayCount(a2, 2, now.subtract(const Duration(days: 1)), 400000),
      PlayCount(b, 4, now, 100000),
    ];

    test('merges sources and ranks by plays', () {
      final w = Wrapped(plays, {'2026-12': 3600000, '2027-01': 900000});
      expect(w.uniqueSongs, 2);
      expect(w.totalPlays, 9);
      expect(w.topSongs.first.track.title, 'Song A');
      expect(w.topSongs.first.count, 5);
      expect(w.topSongs.first.ms, 1000000);
      expect(w.topArtists.map((g) => g.name), ['Artist X', 'Artist Y']);
      // Album names differing only in case are one album.
      expect(w.topAlbums.single.plays, 5);
      expect(w.artistCount, 2);
    });

    test('months cross the new year in order', () {
      final w = Wrapped(plays, {'2026-12': 3600000, '2027-01': 900000});
      final m = w.lastMonths(now, 3);
      expect(m.map((e) => e.$1), ['2026-11', '2026-12', '2027-01']);
      expect(m.map((e) => e.$2), [0, 3600000, 900000]);
      expect(w.trend(now), closeTo(-0.75, 0.001));
      expect(w.peakMonth, '2026-12');
      expect(monthLabel('2027-01', withYear: true), "Jan '27");
    });

    test('nothing to show without history', () {
      final w = Wrapped(const [], const {});
      expect((w.totalPlays, w.uniqueSongs, w.trend(now)), (0, 0, null));
      expect(w.topSongs, isEmpty);
    });
  });

  group('recommendations', () {
    Taste taste({Map<String, int> skips = const {}, Set<String> recent = const {}}) => Taste(
      artists: {'artist x': 10, 'artist y': 2},
      albums: {},
      recent: recent,
      liked: {},
      skips: skips,
    );

    test('favour artists the listener plays', () {
      final out = taste().rank([song('p::1', 'Other', 'Nobody'), song('p::2', 'Fav', 'Artist X')]);
      expect(out.first.title, 'Fav');
    });

    test('leave out repeats, the seed, excluded and often skipped songs', () {
      final seed = song('p::0', 'Seed', 'Artist X');
      final skipped = song('p::3', 'Skipped', 'Artist X');
      final out = taste(skips: {songKey(skipped): 3}).rank(
        [
          seed,
          song('p::1', 'One', 'Artist Y'),
          song('q::1', 'One', 'Artist Y'),
          skipped,
          song('p::4', 'In queue', 'Artist Y'),
        ],
        seed: seed,
        exclude: {songKey(song('z', 'In queue', 'Artist Y'))},
      );
      expect(out.map((t) => t.title), ['One']);
    });

    test('limit songs per artist for variety', () {
      final out = taste().rank([
        for (var i = 0; i < 6; i++) song('p::$i', 'X $i', 'Artist X'),
        song('p::9', 'Y', 'Artist Y'),
      ], perArtist: 2);
      expect(out.where((t) => t.artist == 'Artist X').length, 2);
      expect(out.any((t) => t.artist == 'Artist Y'), isTrue);
    });

    test('recently heard songs drop behind fresh ones', () {
      final heard = song('p::1', 'Heard', 'Artist X');
      final out = taste(recent: {songKey(heard)}).rank([heard, song('p::2', 'Fresh', 'Artist X')]);
      expect(out.first.title, 'Fresh');
    });
  });

  group('smart downloads', () {
    final now = DateTime(2026, 12, 11);
    PlayCount pc(String id, int n, {int days = 0, int? ms}) =>
        PlayCount(song(id, 'T$id', 'A$id', ms: ms), n, now.subtract(Duration(days: days)));

    test('only frequently played or liked songs qualify', () {
      final c = smartCandidates(
        [pc('p::1', 5), pc('p::2', 1), pc('p::3', 1), pc('local::/x', 9)],
        {songKey(song('p::3', 'Tp::3', 'Ap::3'))},
        SmartPriority.mostPlayed,
        now,
      );
      expect(c.map((x) => x.track.id), ['p::1', 'p::3']);
    });

    test('priority changes the order', () {
      final plays = [pc('p::old', 20, days: 120), pc('p::new', 3)];
      expect(smartCandidates(plays, {}, SmartPriority.recent, now).first.track.id, 'p::new');
      expect(smartCandidates(plays, {}, SmartPriority.mostPlayed, now).first.track.id, 'p::old');
    });

    test('fits the budget, drops songs that fell out, keeps liked ones', () {
      final ranked = [
        SmartCandidate(song('p::1', 'a', 'a'), 9, 40),
        SmartCandidate(song('p::2', 'b', 'b'), 8, 40),
        SmartCandidate(song('p::3', 'c', 'c'), 7, 40),
      ];
      final plan = smartPlan(
        ranked,
        {'p::2': 40, 'p::old': 30, 'p::liked': 20},
        limit: 100,
        protectLiked: true,
        likedIds: {'p::liked'},
      );
      expect(plan.add.map((t) => t.id), ['p::1']);
      expect(plan.remove, ['p::old']);
      final unprotected = smartPlan(
        ranked,
        {'p::liked': 20},
        limit: 100,
        protectLiked: false,
        likedIds: {'p::liked'},
      );
      expect(unprotected.remove, ['p::liked']);
      expect(unprotected.add.length, 2);
    });
  });

  group('sources', () {
    test('every source downloads unless its manifest opts out', () {
      final plain = SourceCaps.fromManifest({'id': 'x'});
      expect((plain.download, plain.canDownload, plain.canCache), (true, true, true));
      final out = SourceCaps.fromManifest({
        'capabilities': {'download': false},
      });
      expect((out.canDownload, out.canCache), (false, false));
      final c = SourceCaps.fromManifest({
        'capabilities': {'download': true, 'offline_cache': false},
      });
      expect((c.download, c.offlineCache), (true, false));
      expect(SourceCaps.fromManifest('junk').canDownload, isTrue);
    });

    test('quality picks the right stream', () {
      final s = [
        {'quality': 'Low', 'url': 'l'},
        {'quality': 'High', 'url': 'h'},
        {'quality': 'Medium', 'url': 'm'},
      ];
      expect(pickStream(s, StreamQuality.best)['url'], 'h');
      expect(pickStream(s, StreamQuality.normal)['url'], 'm');
      expect(pickStream(s, StreamQuality.saver)['url'], 'l');
      expect(
        pickStream([
          {'quality': 'High', 'url': 'h'},
        ], StreamQuality.normal)['url'],
        'h',
      );
    });

    test('broken links are refused', () {
      expect(isHttpUrl('https://a.example/x.m4a'), isTrue);
      expect(isHttpUrl(''), isFalse);
      expect(isHttpUrl('file:///etc/passwd'), isFalse);
      expect(isHttpUrl(null), isFalse);
    });

    test('browse sections are recognised', () {
      for (final t in ['Browse categories', 'Moods & genres', 'Genres', 'Categories']) {
        expect(isBrowseSection(t), isTrue, reason: t);
      }
      for (final t in ['Quick picks', 'New releases', 'Trending']) {
        expect(isBrowseSection(t), isFalse, reason: t);
      }
    });
  });

  group('playback failures', () {
    final t = song('p::1', 'Song', 'A');
    test('passing failures are retried, others are not', () {
      expect(isTemporaryFailure(TimeoutException('x')), isTrue);
      expect(isTemporaryFailure(const SocketException('down')), isTrue);
      expect(isTemporaryFailure(PlayerException(2001, 'net', null)), isTrue);
      // just_audio's code for a stream that broke on Android.
      expect(isTemporaryFailure(PlayerException(0, 'Source error', null)), isTrue);
      expect(isTemporaryFailure(PlayerException(4001, 'codec', null)), isFalse);
      expect(isTemporaryFailure(PluginException('No audio found for this song')), isFalse);
      expect(isTemporaryFailure(PluginException('HTTP 503 from server')), isTrue);
    });

    test('reasons are short and specific', () {
      expect(failureReason(TimeoutException('x'), t), '"Song" took too long to load');
      expect(failureReason(PluginException('No audio found'), t), 'No audio found');
      expect(failureReason(StateError('?'), t), 'Could not play "Song"');
    });

    test('covers on the phone get a file address for the notification', () {
      expect(artUri('/data/x/cover.art')?.scheme, 'file');
      expect(artUri('https://a.example/c.jpg')?.host, 'a.example');
      expect(artUri(null), isNull);
    });
  });

  group('downloads', () {
    late Directory dir;
    late PluginManager plugins;
    late Library library;
    const source = 'content-resolver.t.music';
    final t = song('$source::1', 'Track', 'Artist', ms: 1000);

    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      dir = await Directory.systemTemp.createTemp('loop_dl');
      plugins = PluginManager();
      plugins.loaded[source] = 'content-resolver';
      library = Library();
      Device.freeBytes = () async => 10 << 30;
    });

    tearDown(() async {
      if (await dir.exists()) await dir.delete(recursive: true);
    });

    Future<DownloadManager> manager(http.Client Function() client, {Directory? at}) async {
      final m = DownloadManager(
        plugins,
        library,
        client: client,
        resolve: (t) async =>
            const StreamLink(source, 'https://cdn.example/a', {'X-Key': 'k'}, 'mp4'),
      );
      await m.init(at ?? dir);
      return m;
    }

    Future<void> until(DownloadManager m, bool Function() done) async {
      for (var i = 0; i < 200 && !done(); i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
    }

    test('a source whose manifest opts out is never downloaded', () async {
      plugins.caps[source] = const SourceCaps(download: false, offlineCache: false);
      final m = await manager(() => MockClient((_) async => http.Response('', 500)));
      expect(m.support(t), DownloadSupport.notOffered);
      expect(m.download(t), contains('supports streaming only'));
      expect(m.items, isEmpty);
      expect(m.support(const Track(id: 'local::/a.mp3', title: 'x')), DownloadSupport.onPhone);
    });

    test('saves the song with progress, then plays from the file', () async {
      plugins.caps[source] = const SourceCaps(download: true);
      final body = List.filled(5000, 7);
      String? sentKey;
      final m = await manager(
        () => MockClient((r) async {
          sentKey = r.headers['X-Key'];
          return http.Response.bytes(body, 200, headers: {'content-type': 'audio/mp4'});
        }),
      );
      expect(m.download(t), isNull);
      // Asking twice does not start a second download.
      expect(m.download(t), isNull);
      expect(m.items.length, 1);
      await until(m, () => m.isDownloaded(t));
      final d = m.itemOf(t)!;
      expect(d.state, DownloadState.done, reason: d.error);
      expect(sentKey, 'k');
      expect(d.received, 5000);
      expect(d.progress, 1);
      final file = m.fileFor(t)!;
      expect(file, endsWith('.m4a'));
      expect(await File(file).length(), 5000);
      expect(m.usedBytes, 5000);

      // Survives a restart.
      await Future<void>.delayed(const Duration(milliseconds: 600));
      final again = await manager(() => MockClient((_) async => http.Response('', 500)));
      expect(again.fileFor(t), file);

      // Removing the download keeps the song in the library.
      library.liked = [t];
      await again.remove(t.id);
      expect(again.fileFor(t), isNull);
      expect(await File(file).exists(), isFalse);
      expect(library.liked, [t]);
    });

    test('resumes a partial download with a range request', () async {
      plugins.caps[source] = const SourceCaps(download: true);
      await File('${dir.path}/downloads/${downloadName(t.id)}.part')
          .create(recursive: true)
          .then((f) => f.writeAsBytes(List.filled(300, 1)));
      String? range;
      final m = await manager(
        () => MockClient((r) async {
          range = r.headers['Range'];
          return http.Response.bytes(List.filled(700, 2), 206);
        }),
      );
      m.download(t);
      await until(m, () => m.isDownloaded(t));
      expect(range, startsWith('bytes=300-'));
      expect(m.itemOf(t)!.received, 1000);
      expect((await File(m.fileFor(t)!).readAsBytes()).first, 1);
    });

    test('fails clearly when storage is low or the source refuses', () async {
      plugins.caps[source] = const SourceCaps(download: true);
      Device.freeBytes = () async => 10 << 20;
      final m = await manager(() => MockClient((_) async => http.Response('', 200)));
      m.download(t);
      await until(m, () => m.itemOf(t)!.state == DownloadState.failed);
      expect(m.itemOf(t)!.error, contains('Not enough storage'));

      Device.freeBytes = () async => 10 << 30;
      final refused = await manager(
        () => MockClient((_) async => http.Response('', 403)),
        at: await dir.createTemp('other'),
      );
      refused.download(t);
      await until(refused, () => refused.itemOf(t)!.state == DownloadState.failed);
      expect(refused.itemOf(t)!.error, contains('403'));
    });

    test('an interrupted download carries on as queued after a restart', () {
      final d = DownloadItem(track: t, kind: DownloadKind.smart, state: DownloadState.downloading)
        ..received = 10;
      final back = DownloadItem.fromJson(
        jsonDecode(jsonEncode(d.toJson())) as Map<String, dynamic>,
      )!;
      expect(
        (back.state, back.kind, back.received),
        (DownloadState.queued, DownloadKind.smart, 10),
      );
    });

    test('smart copies need the caching capability', () async {
      plugins.caps[source] = const SourceCaps(download: false, offlineCache: true);
      final m = await manager(() => MockClient((_) async => http.Response('', 500)));
      expect(m.support(t), DownloadSupport.notOffered);
      expect(m.support(t, DownloadKind.smart), DownloadSupport.allowed);
    });
  });

  test('file names and sizes', () {
    expect(downloadName('a::b'), downloadName('a::b'));
    expect(downloadName('a::b'), isNot(contains(':')));
    expect(audioExtension('webm', null), 'webm');
    expect(audioExtension('', 'audio/mpeg'), 'mp3');
    expect(audioExtension('', null), 'm4a');
    expect(sizeLabel(5 << 20), '5.0 MB');
  });
}
