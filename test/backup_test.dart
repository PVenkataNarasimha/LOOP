import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:loop/core/backup.dart';
import 'package:loop/core/models.dart';
import 'package:loop/core/plugin_repo.dart';
import 'package:loop/ui/look.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

const a = Track(id: 'p::1', title: 'One', artist: 'A', art: 'https://x/1.jpg', durationMs: 5);
const b = Track(id: 'match::B|Two', title: 'Two');
const mine = Track(id: 'local::/data/secret.mp3', title: 'Mine', art: '/data/c.jpg');

void main() {
  test('round trip keeps music, look and plugins but not files', () {
    final text = Backup(
      created: '2026-12-01',
      liked: [a, mine],
      recent: [b],
      queries: ['sia'],
      playlists: [
        Playlist('1', 'Road', [a, mine, b], 'https://x/c.jpg'),
      ],
      look: {'mode': 'light', 'look.n.text': 1.2},
      repos: const [
        PluginRepo('https://x.example/r.json', 'R', '', '', [
          PluginInfo(
            'lyrics-provider.a',
            'L',
            'lyrics-provider',
            '1',
            '',
            'https://x.example/a.bex',
          ),
        ]),
      ],
      plugins: ['lyrics-provider.a'],
      blocked: [b, mine],
      picked: ['a|one'],
    ).encode();
    expect(text.contains('/data'), isFalse);
    final r = Backup.decode(text);
    expect(r.liked.map((t) => t.id), ['p::1']);
    expect(r.liked.single.durationMs, 5);
    expect(r.playlists.single.tracks.map((t) => t.id), ['p::1', 'match::B|Two']);
    expect(r.playlists.single.art, 'https://x/c.jpg');
    expect(r.look['look.n.text'], 1.2);
    expect(r.repos.single.plugins.single.id, 'lyrics-provider.a');
    expect(r.queries, ['sia']);
    expect(r.plugins, ['lyrics-provider.a']);
    expect(r.blocked.map((t) => t.id), ['match::B|Two']);
    expect(r.picked, ['a|one']);
  });

  test('a backup from before "Don\'t suggest this" still loads', () {
    final r = Backup.decode('{"app":"LOOP","format":1,"liked":[{"id":"p::1","title":"One"}]}');
    expect(r.liked.length, 1);
    expect(r.blocked, isEmpty);
    expect(r.picked, isEmpty);
  });

  test('rejects other files and newer formats', () {
    for (final bad in ['', 'hello', '[]', '{}', '{"app":"Other","format":1}']) {
      expect(() => Backup.decode(bad), throwsFormatException, reason: bad);
    }
    expect(() => Backup.decode('{"app":"LOOP","format":99}'), throwsFormatException);
  });

  test('ignores dangerous or broken entries', () {
    final r = Backup.decode(
      jsonEncode({
        'app': 'LOOP',
        'format': 1,
        'liked': [
          {'id': 'local::/etc/hosts', 'title': 'x'},
          {'id': 'p::2', 'title': 'ok', 'art': 'file:///secret', 'durationMs': 'long'},
          {'id': 5},
          null,
        ],
        'playlists': [
          {'id': 1, 'name': 'bad'},
          'junk',
        ],
        'repos': [
          {'url': 'http://x.example/r.json', 'plugins': <dynamic>[]},
          7,
        ],
        'look': {
          'ok': 'x',
          'bad': ['list'],
        },
      }),
    );
    expect(r.liked.map((t) => t.id), ['p::2']);
    expect(r.liked.single.art, isNull);
    expect(r.playlists, isEmpty);
    expect(r.repos, isEmpty);
    expect(r.look, {'ok': 'x'});
  });

  test('merging never removes anything', () {
    expect(mergeTracks([a], [b, a]).map((t) => t.id), ['p::1', 'match::B|Two']);
    final have = [
      Playlist('1', 'Mine', [a]),
    ];
    final out = mergePlaylists(have, [
      Playlist('1', 'Old name', [b], 'https://x/c.jpg'),
      Playlist('2', 'New', [a]),
    ]);
    expect(out.map((p) => p.name), ['Mine', 'New']);
    expect(out.first.tracks.length, 2);
    expect(out.first.art, 'https://x/c.jpg');
  });

  test('restoring the look ignores values outside their limits', () async {
    SharedPreferences.setMockInitialValues({});
    final l = Look();
    await l.init();
    l.restore({
      'mode': 'light',
      'look.n.motion': 0,
      'look.n.text': 99,
      'look.n.card': 180,
      'look.n.unknown': 1,
      'look.f.black': true,
      'look.f.title': 'yes',
      'look.cover': 'nonsense',
      'look.accent': 0xFF112233,
      'repos': 'attack',
    });
    expect(l.mode, ThemeMode.light);
    expect((l.n('motion'), l.n('text'), l.n('card')), (0.25, 1.4, 180.0));
    expect((l.on('black'), l.on('title')), (true, false));
    expect((l.cover, l.accent), (CoverShape.rounded, 0xFF112233));
    final p = await SharedPreferences.getInstance();
    expect(p.getString('repos'), isNull);
    final again = Look();
    await again.init();
    expect(again.values(), l.values());
  });
}
