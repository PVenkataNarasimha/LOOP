import 'package:flutter_test/flutter_test.dart';
import 'package:loop/core/plugin_repo.dart';

const url = 'https://x.example/repo.json';
Map<String, dynamic> plugin([Map<String, dynamic> change = const {}]) => {
  'id': 'lyrics-provider.a.b',
  'name': 'Lyrics',
  'type': 'lyrics-provider',
  'version': '2',
  'download_url': 'https://x.example/a.bex',
  ...change,
};

void main() {
  test('reads a repository and survives saving', () {
    final r = PluginRepo.parse({
      'name': 'Mine',
      'generated_at': '2026-08-20T11:09:46Z',
      'plugins': [plugin(), plugin()],
    }, url);
    expect((r.name, r.date, r.plugins.length), ('Mine', '2026-08-20', 1));
    final again = PluginRepo.parse(r.toJson(), url);
    expect(again.plugins.single.url, 'https://x.example/a.bex');
  });

  test('drops unsafe or unsupported plugins', () {
    for (final bad in [
      {'id': '../evil'},
      {'id': 'a/b'},
      {'id': '.hidden'},
      {'id': 'a..b'},
      {'type': 'malware'},
      {'download_url': 'http://x.example/a.bex'},
      {'download_url': 'file:///a.bex'},
      {'download_url': null},
    ]) {
      expect(
        () => PluginRepo.parse({
          'plugins': [plugin(bad)],
        }, url),
        throwsFormatException,
        reason: '$bad',
      );
    }
    for (final junk in [null, [], 'x', <String, dynamic>{}]) {
      expect(() => PluginRepo.parse(junk, url), throwsFormatException);
    }
  });

  test('compares plugin versions as numbers', () {
    expect(newerPlugin('10', '9'), isTrue);
    expect(newerPlugin('2', '2'), isFalse);
    expect(newerPlugin('x', '1'), isFalse);
  });
}
