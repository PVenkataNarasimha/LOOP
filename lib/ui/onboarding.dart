import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../core/plugin_repo.dart';
import '../core/plugins.dart';
import 'glass.dart';
import 'logo.dart';
import 'look.dart';
import 'settings.dart';

/// First-run setup: what LOOP is, music sources, performance and listening
/// preferences. Every step can be skipped and everything can be changed
/// later in Settings. Shown once.
class Onboarding extends StatefulWidget {
  const Onboarding({super.key, required this.next});

  /// The screen to open when setup ends.
  final Widget Function() next;
  @override
  State<Onboarding> createState() => _OnboardingState();
}

class _OnboardingState extends State<Onboarding> {
  final _pages = PageController();
  int _step = 0;
  static const _count = 5;

  @override
  void dispose() {
    _pages.dispose();
    super.dispose();
  }

  void _go(int step) {
    if (step >= _count) {
      _finish();
      return;
    }
    setState(() => _step = step);
    _pages.animateToPage(
      step,
      duration: look.motion == Motion.off ? Duration.zero : const Duration(milliseconds: 320),
      curve: Curves.easeOutCubic,
    );
  }

  Future<void> _finish() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('onboarded', true);
    if (!mounted) return;
    Navigator.of(context).pushReplacement(
      PageRouteBuilder<void>(
        pageBuilder: (_, _, _) => widget.next(),
        transitionsBuilder: (_, a, _, child) => FadeTransition(opacity: a, child: child),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return PopScope(
      canPop: _step == 0,
      onPopInvokedWithResult: (popped, _) {
        if (!popped) _go(_step - 1);
      },
      child: Scaffold(
        body: Stack(
          children: [
            const Positioned.fill(child: ArtBackdrop()),
            SafeArea(
              child: BackdropGroup(
                child: Column(
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(20, 12, 8, 0),
                      child: Row(
                        children: [
                          for (var i = 0; i < _count; i++)
                            Expanded(
                              child: AnimatedContainer(
                                duration: const Duration(milliseconds: 250),
                                height: 4,
                                margin: const EdgeInsets.only(right: 6),
                                decoration: BoxDecoration(
                                  color: i <= _step
                                      ? scheme.primary
                                      : scheme.onSurface.withValues(alpha: 0.15),
                                  borderRadius: BorderRadius.circular(2),
                                ),
                              ),
                            ),
                          TextButton(
                            onPressed: _finish,
                            child: Text(_step == _count - 1 ? 'Done' : 'Skip setup'),
                          ),
                        ],
                      ),
                    ),
                    Expanded(
                      child: PageView(
                        controller: _pages,
                        physics: const NeverScrollableScrollPhysics(),
                        children: const [
                          _Welcome(),
                          _Sources(),
                          _Performance(),
                          _Preferences(),
                          _Ready(),
                        ],
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(20, 8, 20, 16),
                      child: Row(
                        children: [
                          if (_step > 0)
                            TextButton(onPressed: () => _go(_step - 1), child: const Text('Back')),
                          const Spacer(),
                          FilledButton(
                            onPressed: () => _go(_step + 1),
                            style: FilledButton.styleFrom(
                              minimumSize: const Size(140, 52),
                              textStyle: const TextStyle(fontWeight: FontWeight.w800, fontSize: 16),
                            ),
                            child: Text(switch (_step) {
                              0 => 'Get started',
                              1 =>
                                plugins.ofType('content-resolver').isEmpty
                                    ? 'Skip for now'
                                    : 'Continue',
                              4 => 'Start listening',
                              _ => 'Continue',
                            }),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// A scrolling step with a heading and a line under it.
class _Step extends StatelessWidget {
  const _Step({required this.title, required this.text, required this.children});
  final String title, text;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) => Center(
    child: ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 620),
      child: ListView(
        padding: const EdgeInsets.fromLTRB(20, 24, 20, 24),
        children: [
          Text(
            title,
            style: const TextStyle(fontSize: 30, fontWeight: FontWeight.w900, letterSpacing: -0.6),
          ),
          const SizedBox(height: 8),
          Text(
            text,
            style: TextStyle(
              fontSize: 15.5,
              height: 1.4,
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 20),
          ...children,
        ],
      ),
    ),
  );
}

class _Welcome extends StatelessWidget {
  const _Welcome();

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    Widget point(IconData icon, String title, String text) => Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, color: scheme.primary, size: 26),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title, style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 16)),
                Text(text, style: TextStyle(color: scheme.onSurfaceVariant)),
              ],
            ),
          ),
        ],
      ),
    );
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 620),
        child: ListView(
          padding: const EdgeInsets.fromLTRB(24, 32, 24, 24),
          children: [
            const Align(alignment: Alignment.centerLeft, child: LoopLogo(height: 64)),
            const SizedBox(height: 20),
            const Text(
              'Your music, your way.',
              style: TextStyle(fontSize: 32, fontWeight: FontWeight.w900, letterSpacing: -0.8),
            ),
            const SizedBox(height: 24),
            point(
              Icons.library_music_rounded,
              'Play the music on your phone',
              'Add your own files and they play offline, right away.',
            ),
            point(
              Icons.extension_rounded,
              'Add online sources you choose',
              'Optional plugins bring search, streaming, lyrics and charts.',
            ),
            point(
              Icons.auto_awesome_rounded,
              'Recommendations that stay private',
              'LOOP learns what you like on this phone only. Nothing is sent anywhere.',
            ),
          ],
        ),
      ),
    );
  }
}

/// Step 2: install music sources, each after a clear yes.
class _Sources extends StatelessWidget {
  const _Sources();

  Future<void> _install(BuildContext context, PluginInfo p) async {
    final yes = await confirm(
      context,
      'Install ${p.name}?',
      '${p.description.isEmpty ? p.typeLabel : p.description}\n\n'
          'Plugins are made by third parties and run in a sandbox. You are responsible for '
          'using them in line with the terms of the services they connect to.',
      'Install',
    );
    if (!yes) return;
    await plugins.install(p);
    if (!context.mounted) return;
    final error = plugins.errors[p.id];
    toast(context, error == null ? '${p.name} installed' : 'Could not install: $error');
  }

  /// Installs every plugin on offer after one yes.
  Future<void> _installAll(BuildContext context, List<PluginInfo> todo) async {
    final yes = await confirm(
      context,
      'Download all ${todo.length} plugins?',
      '${todo.map((p) => p.name).join(', ')}\n\n'
          'Plugins are made by third parties and run in a sandbox. You are responsible for '
          'using them in line with the terms of the services they connect to.',
      'Download all',
    );
    if (!yes) return;
    await plugins.installAll(todo);
    if (!context.mounted) return;
    final failed = todo.where((p) => !plugins.installed.containsKey(p.id)).length;
    toast(
      context,
      failed == 0
          ? 'All plugins installed'
          : '$failed of ${todo.length} could not be installed. Try them one by one below.',
    );
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: plugins,
    builder: (context, _) {
      final scheme = Theme.of(context).colorScheme;
      final offered = plugins.catalogue.toList()
        ..sort((a, b) {
          // Music sources first, then the extras.
          final x = a.type == 'content-resolver' ? 0 : 1, y = b.type == 'content-resolver' ? 0 : 1;
          return x != y ? x - y : a.name.compareTo(b.name);
        });
      final sources = plugins.ofType('content-resolver');
      final todo = [
        for (final p in offered)
          if (!plugins.installed.containsKey(p.id)) p,
      ];
      return _Step(
        title: 'Music sources',
        text:
            'Online music comes from optional .bex plugins that you choose. Nothing is '
            'installed without your yes; installed ones update themselves. You can skip '
            'this and play your own files.',
        children: [
          for (final r in plugins.repos)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Text(
                'From ${r.name}',
                style: TextStyle(color: scheme.onSurfaceVariant, fontWeight: FontWeight.w600),
              ),
            ),
          if (offered.isEmpty)
            const Text('No plugin repository is set up. Add one later in Settings, Plugins.'),
          if (todo.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: FilledButton.icon(
                onPressed: plugins.busy.isEmpty ? () => _installAll(context, todo) : null,
                style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
                icon: plugins.busy.isEmpty
                    ? const Icon(Icons.download_rounded)
                    : const SizedBox.square(
                        dimension: 20,
                        child: CircularProgressIndicator(strokeWidth: 2.5),
                      ),
                label: Text(
                  plugins.busy.isEmpty ? 'Download all (${todo.length})' : 'Downloading plugins',
                ),
              ),
            ),
          for (final p in offered)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: GlassBox(
                radius: 18,
                child: Material(
                  type: MaterialType.transparency,
                  child: ListTile(
                    leading: Icon(
                      p.type == 'content-resolver' ? Icons.public_rounded : Icons.extension_rounded,
                      color: scheme.primary,
                    ),
                    title: Text(p.name, style: const TextStyle(fontWeight: FontWeight.w700)),
                    subtitle: Text(
                      '${p.typeLabel} · ${p.description}',
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                    trailing: plugins.busy.contains(p.id)
                        ? const SizedBox.square(
                            dimension: 24,
                            child: CircularProgressIndicator(strokeWidth: 2.5),
                          )
                        : plugins.installed.containsKey(p.id)
                        ? Icon(Icons.check_circle_rounded, color: scheme.primary)
                        : OutlinedButton(
                            onPressed: () => _install(context, p),
                            child: const Text('Install'),
                          ),
                  ),
                ),
              ),
            ),
          if (sources.length > 1) ...[
            const SizedBox(height: 12),
            const Text('Search first in', style: TextStyle(fontWeight: FontWeight.w800)),
            const SizedBox(height: 6),
            Wrap(
              spacing: 8,
              children: [
                for (final id in sources)
                  ChoiceChip(
                    label: Text(plugins.nameOf(id)),
                    selected: plugins.preferredSource == id,
                    onSelected: (_) {
                      plugins.setPreferredSource(id);
                      plugins.setSearchSource(id);
                    },
                  ),
              ],
            ),
          ],
        ],
      );
    },
  );
}

/// Step 3: performance, with the mode suggested for this phone marked.
class _Performance extends StatelessWidget {
  const _Performance();

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: look,
    builder: (context, _) {
      final scheme = Theme.of(context).colorScheme;
      return _Step(
        title: 'Smooth on your phone',
        text: look.device.isEmpty
            ? 'Choose how much LOOP spends on looks. Music sounds the same in every mode.'
            : 'Suggested for your ${look.device}${look.refreshRate > 61 ? ' (${look.refreshRate.round()} Hz screen)' : ''}. '
                  'Music sounds the same in every mode.',
        children: [
          for (final m in PerfMode.values)
            Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: GlassBox(
                radius: 18,
                child: Material(
                  type: MaterialType.transparency,
                  child: ListTile(
                    contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
                    title: Row(
                      children: [
                        Text(
                          m == PerfMode.high ? 'High quality' : m.label,
                          style: const TextStyle(fontWeight: FontWeight.w800),
                        ),
                        if (look.suggested == m) ...[
                          const SizedBox(width: 8),
                          DecoratedBox(
                            decoration: BoxDecoration(
                              color: scheme.primary.withValues(alpha: 0.18),
                              borderRadius: BorderRadius.circular(20),
                            ),
                            child: Padding(
                              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                              child: Text(
                                'Suggested',
                                style: TextStyle(
                                  fontSize: 11.5,
                                  fontWeight: FontWeight.w800,
                                  color: scheme.primary,
                                ),
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                    subtitle: Text(m.detail),
                    trailing: Icon(
                      look.perf == m ? Icons.radio_button_checked : Icons.radio_button_off,
                      color: scheme.primary,
                    ),
                    onTap: () => look.setPerf(m),
                  ),
                ),
              ),
            ),
        ],
      );
    },
  );
}

/// Step 4: a few listening choices; the rest live in Settings.
class _Preferences extends StatefulWidget {
  const _Preferences();
  @override
  State<_Preferences> createState() => _PreferencesState();
}

class _PreferencesState extends State<_Preferences> {
  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([smart, plugins, look]),
    builder: (context, _) {
      final scheme = Theme.of(context).colorScheme;
      return _Step(
        title: 'How you listen',
        text: 'A few choices to start with. All of them are in Settings later.',
        children: [
          GlassBox(
            radius: 18,
            child: Material(
              type: MaterialType.transparency,
              child: Column(
                children: [
                  SwitchListTile(
                    title: const Text(
                      'Keep the music going',
                      style: TextStyle(fontWeight: FontWeight.w700),
                    ),
                    subtitle: const Text('Adds similar songs when your queue ends'),
                    value: recommender.autoQueue,
                    onChanged: (v) async {
                      await recommender.setAutoQueue(v);
                      setState(() {});
                    },
                  ),
                  SwitchListTile(
                    title: const Text(
                      'Smart downloads',
                      style: TextStyle(fontWeight: FontWeight.w700),
                    ),
                    subtitle: const Text(
                      'Keeps songs you play often offline, from sources that allow it',
                    ),
                    value: smart.enabled,
                    onChanged: (v) => smart.set(enabled: v),
                  ),
                  if (smart.enabled) ...[
                    SwitchListTile(
                      title: const Text('Wi-Fi only'),
                      value: smart.wifiOnly,
                      onChanged: (v) => smart.set(wifiOnly: v),
                    ),
                    ListTile(
                      title: const Text('Space for offline songs'),
                      trailing: DropdownButton<int>(
                        value: smart.limitMb,
                        underline: const SizedBox.shrink(),
                        items: [
                          for (final mb in const [512, 1024, 2048, 4096])
                            DropdownMenuItem(
                              value: mb,
                              child: Text(mb >= 1024 ? '${mb ~/ 1024} GB' : '$mb MB'),
                            ),
                        ],
                        onChanged: (v) => v == null ? null : smart.set(limitMb: v),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
          const SizedBox(height: 18),
          const Text('Audio quality', style: TextStyle(fontWeight: FontWeight.w800)),
          const SizedBox(height: 8),
          SegmentedButton<StreamQuality>(
            showSelectedIcon: false,
            segments: [
              for (final q in StreamQuality.values) ButtonSegment(value: q, label: Text(q.label)),
            ],
            selected: {plugins.quality},
            onSelectionChanged: (s) => plugins.setQuality(s.first),
          ),
          const SizedBox(height: 6),
          Text(
            plugins.quality.detail,
            style: TextStyle(fontSize: 12.5, color: scheme.onSurfaceVariant),
          ),
          const SizedBox(height: 18),
          const Text('Animations', style: TextStyle(fontWeight: FontWeight.w800)),
          const SizedBox(height: 8),
          SegmentedButton<Motion>(
            showSelectedIcon: false,
            segments: [
              for (final m in Motion.values) ButtonSegment(value: m, label: Text(m.label)),
            ],
            selected: {look.motion},
            onSelectionChanged: (s) => look.setMotion(s.first),
          ),
        ],
      );
    },
  );
}

class _Ready extends StatelessWidget {
  const _Ready();

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final sources = plugins.ofType('content-resolver');
    return _Step(
      title: 'You are all set',
      text: sources.isEmpty
          ? 'Add music files in Library to start. You can install music sources any time in '
                'Settings, Plugins.'
          : 'Search ${plugins.nameOf(sources.first)} or play your own files. Home fills up '
                'with suggestions as you listen.',
      children: [Icon(Icons.check_circle_rounded, size: 72, color: scheme.primary)],
    );
  }
}
