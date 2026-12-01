import 'package:flutter_test/flutter_test.dart';
import 'package:loop/core/models.dart';
import 'package:loop/core/updater.dart';
import 'package:loop/ui/glass.dart';
import 'package:loop/ui/sleep.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  test('suggestions keep their pictures', () {
    final s = Suggestion.fromPlugin({
      'type': 'Entity',
      'data': {
        'title': 'One',
        'subtitle': 'A',
        'kind': 'Track',
        'thumbnail': {'url': 'https://x/a.jpg', 'url_low': null},
      },
    })!;
    expect((s.title, s.art, s.kind), ('One', 'https://x/a.jpg', EntryKind.track));
    expect(Suggestion.fromPlugin({'type': 'Query', 'data': 'abc'})!.kind, isNull);
    expect(Suggestion.fromPlugin({'type': 'Entity', 'data': null}), isNull);
  });
  test('playlists save their cover and read old ones', () {
    final p = Playlist('1', 'A', [
      for (final a in ['x', 'x', null, 'y']) Track(id: 'p::$a', title: 't', art: a),
    ], 'https://c');
    expect(p.covers, ['x', 'y']);
    expect(Playlist.fromJson(p.toJson()).art, 'https://c');
    expect(Playlist.fromJson({'id': '1', 'name': 'old', 'tracks': <dynamic>[]}).art, isNull);
  });
  test('who added a song is not saved to the library', () {
    expect(const Track(id: 'p::1', title: 't').addedBy('Sam').toJson().containsKey('by'), isFalse);
  });
  test('shows hours, minutes and seconds', () {
    expect(countdown(const Duration(hours: 1, minutes: 2, seconds: 3)), '1:02:03');
    expect(countdown(const Duration(seconds: 59)), '0:59');
    expect(countdown(const Duration(seconds: -5)), '0:00');
  });
  test('parses LRC, including repeated stamps', () {
    final l = parseLrc('[ti:x]\n[00:10.50]b\n[00:01.00][00:20.00]a');
    expect(l.map((x) => x.startMs), [1000, 10500, 20000]);
    expect(l.first.text, 'a');
  });
  test('finds the active lyric line', () {
    final l = parseLrc('[00:01.00]a\n[00:05.00]b');
    expect([0, 1000, 4999, 5000, 99999].map((ms) => activeLine(l, ms)), [-1, 0, 0, 1, 1]);
  });
  test('compares versions numerically', () {
    expect(isNewer('v0.10.0', '0.9.9'), isTrue);
    expect(isNewer('v1.0.0', '1.0.0'), isFalse);
    expect(isNewer('0.9', '1.0.0'), isFalse);
  });
  test('matching prefers the right artist', () {
    const want = Track(id: 'match::x', title: 'Hello', artist: 'Adele');
    const right = Track(id: 'a::1', title: 'Hello', artist: 'Adele');
    const wrong = Track(id: 'a::2', title: 'Hello', artist: 'Lionel Richie');
    expect(matchScore(want, right), greaterThan(matchScore(want, wrong)));
  });
  test('accent is always readable', () {
    for (final bg in [const Color(0xFF0B0D12), const Color(0xFFF1F3F7)]) {
      for (final c in Colors.primaries) {
        expect(contrast(readable(c, bg), bg), greaterThanOrEqualTo(4.5));
      }
    }
  });
}
