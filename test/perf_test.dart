import 'package:flutter_test/flutter_test.dart';
import 'package:loop/core/diagnostics.dart';
import 'package:loop/core/models.dart';
import 'package:loop/ui/look.dart';

void main() {
  test('suggests a lighter mode for smaller phones', () {
    expect(suggestPerf(lowRam: true, totalMb: 8000, cores: 8), PerfMode.saver);
    expect(suggestPerf(lowRam: false, totalMb: 2048, cores: 8), PerfMode.saver);
    expect(suggestPerf(lowRam: false, totalMb: 4096, cores: 8), PerfMode.balanced);
    expect(suggestPerf(lowRam: false, totalMb: 8192, cores: 8), PerfMode.high);
  });

  test('lighter artwork decodes smaller and keeps less in memory', () {
    expect(ArtQuality.low.scale, lessThan(ArtQuality.high.scale));
    expect(ArtQuality.low.cacheBytes, lessThan(ArtQuality.standard.cacheBytes));
  });

  test('enhanced LRC gives word timings, plain LRC gives none', () {
    final words = parseLrc('[00:01.00]<00:01.00>Hello <00:01.50>world');
    expect(words.single.text, 'Hello world');
    expect(words.single.words.map((w) => w.startMs), [1000, 1500]);
    expect(parseLrc('[00:01.00]Hello world').single.words, isEmpty);
  });

  test('song filter and sort', () {
    const a = Track(id: 'l::1', title: 'beta', artist: 'Zed');
    const b = Track(id: 'l::2', title: 'Alpha', artist: 'Amy', album: 'Beta Album');
    expect(filterSongs([a, b], 'beta', SongSort.title).map((t) => t.id), ['l::2', 'l::1']);
    expect(filterSongs([a, b], '', SongSort.artist).first.id, 'l::2');
  });
}
