import 'package:material_ui/material_ui.dart';

import '../core/diagnostics.dart';
import 'glass.dart';
import 'look.dart';
import 'plugins_page.dart';
import 'screens.dart';
import 'search.dart';
import 'settings.dart';

String _ms(Duration? d) => d == null ? '–' : '${(d.inMicroseconds / 1000).toStringAsFixed(1)} ms';

class PerformancePage extends StatelessWidget {
  const PerformancePage({super.key});

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: look,
    builder: (context, _) {
      final scheme = Theme.of(context).colorScheme;
      Widget choice<T>(
        String title,
        List<T> all,
        T now,
        String Function(T) label,
        void Function(T) set,
      ) => ListTile(
        title: Text(title, style: const TextStyle(fontWeight: FontWeight.w700)),
        subtitle: Padding(
          padding: const EdgeInsets.only(top: 8),
          child: SegmentedButton<T>(
            showSelectedIcon: false,
            segments: [for (final v in all) ButtonSegment(value: v, label: Text(label(v)))],
            selected: {now},
            onSelectionChanged: (s) => set(s.first),
          ),
        ),
      );
      return SettingsPage(
        title: 'Performance',
        children: [
          screenHeading('Mode'),
          SettingsGroup(
            children: [
              for (final m in PerfMode.values)
                ListTile(
                  title: Text(m.label, style: const TextStyle(fontWeight: FontWeight.w700)),
                  subtitle: Text(m.detail),
                  trailing: look.perf == m
                      ? Icon(Icons.check_rounded, color: scheme.primary)
                      : null,
                  selected: look.perf == m,
                  onTap: () => look.setPerf(m),
                ),
            ],
          ),
          const Padding(
            padding: EdgeInsets.fromLTRB(20, 8, 20, 0),
            child: Text(
              'Choosing a mode also sets the two options below; you can change them after. '
              'Music playback is the same in every mode.',
            ),
          ),
          screenHeading('Details'),
          SettingsGroup(
            children: [
              choice('Animations', Motion.values, look.motion, (m) => m.label, look.setMotion),
              choice('Artwork quality', ArtQuality.values, look.art, (a) => a.label, look.setArt),
              ListTile(
                leading: const Icon(Icons.image_rounded),
                title: const Text('Clear artwork cache'),
                subtitle: const Text('Covers are downloaded again when needed'),
                onTap: () async {
                  await clearImages();
                  if (context.mounted) toast(context, 'Artwork cache cleared');
                },
              ),
            ],
          ),
          screenHeading('Diagnostics'),
          const _Stats(),
        ],
      );
    },
  );
}

/// Frame times and memory, measured only while this part of the page is open.
class _Stats extends StatefulWidget {
  const _Stats();
  @override
  State<_Stats> createState() => _StatsState();
}

class _StatsState extends State<_Stats> {
  @override
  void initState() {
    super.initState();
    perfStats.start();
  }

  @override
  void dispose() {
    perfStats.stop();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: perfStats,
    builder: (context, _) {
      final s = perfStats;
      final janky = s.frames == 0 ? 0 : (100 * s.janky / s.frames).round();
      Widget line(String k, String v) => ListTile(dense: true, title: Text(k), trailing: Text(v));
      return SettingsGroup(
        children: [
          line('Start-up time', _ms(s.startup)),
          line('Frames measured', '${s.frames}'),
          line('Slow frames', '${s.janky} ($janky%)'),
          line('Average build / draw', '${_ms(s.averageBuild)} / ${_ms(s.averageRaster)}'),
          line('Slowest frame', _ms(s.worst)),
          line('Memory used by LOOP', '${s.memoryMb} MB'),
          line('Artwork in memory', '${s.imageCacheMb} MB'),
          line('Last online search', _ms(plugins.lastSearch)),
          ListTile(
            title: const Text('Measure again'),
            subtitle: const Text(
              'Open other screens and come back to see their frames. Measuring stops '
              'when you leave this page.',
            ),
            trailing: const Icon(Icons.refresh_rounded),
            onTap: s.reset,
          ),
        ],
      );
    },
  );
}

/// Choose the default search source, and turn music sources on or off.
class SearchSourcesPage extends StatelessWidget {
  const SearchSourcesPage({super.key});

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([plugins, library]),
    builder: (context, _) {
      final scheme = Theme.of(context).colorScheme;
      final now = plugins.effectiveSearchSource();
      return SettingsPage(
        title: 'Search sources',
        children: [
          screenHeading('Search first in'),
          SettingsGroup(
            children: [
              for (final s in searchSources())
                ListTile(
                  enabled: s.ready,
                  leading: Icon(s.icon, color: s.ready ? scheme.primary : null),
                  title: Text(s.name, style: const TextStyle(fontWeight: FontWeight.w700)),
                  subtitle: Text(
                    s.status ?? s.detail,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                  trailing: now == s.id ? Icon(Icons.check_rounded, color: scheme.primary) : null,
                  onTap: () => plugins.setSearchSource(s.id),
                ),
            ],
          ),
          screenHeading('Music sources'),
          SettingsGroup(
            children: [
              for (final e in plugins.installed.entries)
                if (e.value.type == 'content-resolver')
                  SwitchListTile(
                    title: Text(plugins.nameOf(e.key)),
                    subtitle: Text(
                      plugins.errors[e.key] ?? 'Version ${e.value.version}',
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                    value: !plugins.disabled.contains(e.key),
                    onChanged: (v) => plugins.setEnabled(e.key, v),
                  ),
              ListTile(
                leading: const Icon(Icons.add_rounded),
                title: const Text('Install music sources'),
                subtitle: const Text('From the plugin store'),
                onTap: () => pushPage(context, const PluginsPage()),
              ),
            ],
          ),
          const Padding(
            padding: EdgeInsets.fromLTRB(20, 8, 20, 0),
            child: Text(
              'Music sources are third-party plugins. LOOP shows only what a source '
              'returns and plays only what it can provide; you are responsible for using '
              "them in line with each service's terms.",
            ),
          ),
          screenHeading('History'),
          SettingsGroup(
            children: [
              ListTile(
                leading: const Icon(Icons.manage_search_rounded),
                title: const Text('Clear search history'),
                subtitle: Text(
                  '${library.queries.length} searches, ${library.searched.length} songs',
                ),
                onTap: () {
                  library.clearSearches();
                  toast(context, 'Search history cleared');
                },
              ),
            ],
          ),
        ],
      );
    },
  );
}

/// The search source picked when none was chosen yet.
String defaultSearchLabel() => sourceName(plugins.effectiveSearchSource()) == 'this phone'
    ? 'This phone'
    : sourceName(plugins.effectiveSearchSource());
