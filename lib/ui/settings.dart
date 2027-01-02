import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'backup_page.dart';
import '../core/downloads.dart';
import '../core/plugins.dart';
import '../core/recommend.dart';
import 'customize.dart';
import 'downloads_page.dart';
import 'performance_page.dart';
import 'equalizer_page.dart';
import 'glass.dart';
import 'computer_page.dart';
import 'jam_page.dart';
import 'plugins_page.dart';
import 'screens.dart';
import 'sleep.dart';
import 'star.dart';

void pushPage(BuildContext context, Widget page) =>
    Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => page));

/// A settings page with a back button and a title.
class SettingsPage extends StatelessWidget {
  const SettingsPage({
    super.key,
    required this.title,
    required this.children,
    this.actions = const [],
  });
  final String title;
  final List<Widget> children, actions;

  @override
  Widget build(BuildContext context) => Scaffold(
    body: Stack(
      children: [
        const Positioned.fill(child: ArtBackdrop()),
        SafeArea(
          bottom: false,
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 760),
              child: Material(
                type: MaterialType.transparency,
                child: Column(
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(8, 8, 8, 8),
                      child: Row(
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
                          ...actions,
                        ],
                      ),
                    ),
                    Expanded(
                      child: BackdropGroup(
                        child: ListView(
                          padding: const EdgeInsets.fromLTRB(16, 0, 16, bottomSpace),
                          children: children,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ],
    ),
  );
}

class SettingsGroup extends StatelessWidget {
  const SettingsGroup({super.key, required this.children});
  final List<Widget> children;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: 14),
    child: GlassBox(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Material(
        type: MaterialType.transparency,
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: children),
      ),
    ),
  );
}

class SettingsScreen extends StatelessWidget {
  const SettingsScreen({super.key});

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([plugins, look, updater, jam, pcLink, player.sleepAt, smart]),
    builder: (context, _) {
      final scheme = Theme.of(context).colorScheme;
      Widget row(IconData icon, String title, String subtitle, VoidCallback onTap) => ListTile(
        leading: Icon(icon, color: scheme.primary),
        title: Text(title, style: const TextStyle(fontWeight: FontWeight.w700)),
        subtitle: Text(subtitle, maxLines: 1, overflow: TextOverflow.ellipsis),
        trailing: const Icon(Icons.chevron_right_rounded),
        onTap: onTap,
      );
      Widget lookRow(LookSection s) =>
          row(s.icon, s.title, s.subtitle, () => pushPage(context, LookPage(s)));
      final n = plugins.installed.length, u = plugins.updates.length;
      return Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 760),
          child: ListView(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, bottomSpace),
            children: [
              screenTitle('Settings'),
              if (updater.available != null) const UpdateCard(),
              screenHeading('Appearance'),
              SettingsGroup(
                children: [
                  for (final s in LookSection.values.where((s) => s.general)) lookRow(s),
                  for (final s in LookSection.values.where((s) => !s.general)) lookRow(s),
                  ListTile(
                    leading: Icon(Icons.restart_alt_rounded, color: scheme.primary),
                    title: const Text(
                      'Reset the look',
                      style: TextStyle(fontWeight: FontWeight.w700),
                    ),
                    onTap: () => _resetLook(context),
                  ),
                ],
              ),
              screenHeading('Playback'),
              SettingsGroup(
                children: [
                  row(
                    Icons.play_circle_rounded,
                    'Playback',
                    'Equalizer, background playback, sleep timer',
                    () => pushPage(context, const PlaybackPage()),
                  ),
                  row(
                    Icons.high_quality_rounded,
                    'Audio quality',
                    plugins.quality.label,
                    () => pushPage(context, const AudioQualityPage()),
                  ),
                  row(
                    Icons.auto_awesome_rounded,
                    'Recommendations',
                    recommender.autoQueue ? 'Keeps the queue going' : 'Queue stops at the end',
                    () => pushPage(context, const RecommendationsPage()),
                  ),
                  row(
                    Icons.computer_rounded,
                    'Computer',
                    pcLink.connected != null
                        ? 'Connected to ${pcLink.connected!.name}'
                        : pcLink.pcs.isEmpty
                        ? 'Control and play from LOOP for Windows'
                        : 'Not connected',
                    () => openComputer(context),
                  ),
                  row(
                    Icons.groups_rounded,
                    'LAN',
                    'Listen together on the same Wi-Fi',
                    () => openJam(context),
                  ),
                ],
              ),
              screenHeading('Music sources'),
              SettingsGroup(
                children: [
                  row(
                    Icons.extension_rounded,
                    'Plugins',
                    u > 0 ? '$n installed, $u updates' : '$n installed',
                    () => pushPage(context, const PluginsPage()),
                  ),
                  row(
                    Icons.manage_search_rounded,
                    'Search sources',
                    'Searches ${defaultSearchLabel()} first',
                    () => pushPage(context, const SearchSourcesPage()),
                  ),
                ],
              ),
              screenHeading('Downloads'),
              SettingsGroup(
                children: [
                  row(
                    Icons.download_for_offline_rounded,
                    'Downloads',
                    '${downloads.done.length} songs · ${sizeLabel(downloads.usedBytes)}',
                    () => pushPage(context, const DownloadsPage()),
                  ),
                  row(
                    Icons.offline_bolt_rounded,
                    'Smart downloads',
                    smart.enabled ? 'On · up to ${smart.limitMb} MB' : 'Off',
                    () => pushPage(context, const SmartDownloadsPage()),
                  ),
                ],
              ),
              screenHeading('Performance and storage'),
              SettingsGroup(
                children: [
                  row(
                    Icons.speed_rounded,
                    'Performance',
                    '${look.perf.label} · animations ${look.motion.label.toLowerCase()}',
                    () => pushPage(context, const PerformancePage()),
                  ),
                  row(
                    Icons.storage_rounded,
                    'Storage and privacy',
                    'Listening history, saved images, what stays on the phone',
                    () => pushPage(context, const DataPage()),
                  ),
                  row(
                    Icons.backup_rounded,
                    'Backup and restore',
                    'Save or restore your music and settings',
                    () => pushPage(context, const BackupPage()),
                  ),
                ],
              ),
              screenHeading('About LOOP'),
              SettingsGroup(
                children: [
                  row(
                    Icons.system_update_rounded,
                    'Updates',
                    updater.available == null
                        ? 'Version ${updater.version}'
                        : 'LOOP ${updater.available!.version} is ready',
                    () => pushPage(context, const UpdatesPage()),
                  ),
                  row(
                    Icons.star_rounded,
                    'Star LOOP on GitHub',
                    'Helps other people find it',
                    () => openRepo(context),
                  ),
                  row(
                    Icons.info_rounded,
                    'About',
                    'Open source under GPL-2.0',
                    () => showLicensePage(
                      context: context,
                      applicationName: 'LOOP',
                      applicationVersion: updater.version,
                      useRootNavigator: true,
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      );
    },
  );

  Future<void> _resetLook(BuildContext context) async {
    if (await confirm(
      context,
      'Reset the look?',
      'Your music, playlists and plugins are not affected.',
      'Reset',
    )) {
      look.reset();
    }
  }
}

Future<bool> confirm(BuildContext context, String title, String text, String action) async =>
    await showDialog<bool>(
      context: context,
      builder: (d) => AlertDialog(
        title: Text(title),
        content: Text(text),
        actions: [
          TextButton(onPressed: () => Navigator.pop(d, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(d, true), child: Text(action)),
        ],
      ),
    ) ??
    false;

class PlaybackPage extends StatelessWidget {
  const PlaybackPage({super.key});

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([plugins, player.sleepAt, player.sleepAtEnd]),
    builder: (context, _) {
      final sources = plugins.ofType('content-resolver');
      return SettingsPage(
        title: 'Playback',
        children: [
          screenHeading('Sound'),
          SettingsGroup(
            children: [
              ListenableBuilder(
                listenable: equalizer,
                builder: (context, _) => ListTile(
                  leading: const Icon(Icons.equalizer_rounded),
                  title: const Text('Equalizer'),
                  subtitle: Text(!equalizer.enabled ? 'Off' : (equalizer.preset ?? 'Custom')),
                  trailing: const Icon(Icons.chevron_right_rounded),
                  onTap: () => pushPage(context, const EqualizerPage()),
                ),
              ),
            ],
          ),
          screenHeading('Background playback'),
          SettingsGroup(
            children: [
              ListTile(
                leading: const Icon(Icons.battery_saver_rounded),
                title: const Text('Battery settings for LOOP'),
                subtitle: const Text(
                  'LOOP keeps playing with the screen off. If your phone still stops it, '
                  'set battery use to Unrestricted here.',
                ),
                trailing: const Icon(Icons.open_in_new_rounded),
                onTap: () => const MethodChannel('loop/power').invokeMethod<void>('appSettings'),
              ),
            ],
          ),
          screenHeading('Home source'),
          if (sources.isEmpty)
            const Message('Install a music source in Plugins.')
          else
            SettingsGroup(
              children: [
                for (final id in sources)
                  ListTile(
                    title: Text(plugins.nameOf(id)),
                    trailing: plugins.preferredSource == id
                        ? Icon(Icons.check_rounded, color: Theme.of(context).colorScheme.primary)
                        : null,
                    selected: plugins.preferredSource == id,
                    onTap: () => plugins.setPreferredSource(id),
                  ),
              ],
            ),
          screenHeading('Sleep timer'),
          SettingsGroup(
            children: [
              SleepCountdown(
                builder: (context, left) => ListTile(
                  leading: const Icon(Icons.bedtime_rounded),
                  title: Text(
                    left != null
                        ? 'Pauses in ${countdown(left)}'
                        : player.sleepAtEnd.value
                        ? 'Pauses when this song ends'
                        : 'Off',
                  ),
                  trailing: const Icon(Icons.chevron_right_rounded),
                  onTap: () => openSleep(context),
                ),
              ),
            ],
          ),
        ],
      );
    },
  );
}

class DataPage extends StatelessWidget {
  const DataPage({super.key});

  @override
  Widget build(BuildContext context) => SettingsPage(
    title: 'Storage and privacy',
    children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(4, 0, 4, 14),
        child: Text(
          'Your library, listening history, statistics and recommendations are kept on this '
          'phone only. LOOP has no account and sends none of it anywhere; plugins only see '
          'the searches and songs you ask them for.',
          style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant),
        ),
      ),
      SettingsGroup(
        children: [
          ListTile(
            leading: const Icon(Icons.download_for_offline_rounded),
            title: const Text('Downloads'),
            subtitle: Text('${downloads.done.length} songs · ${sizeLabel(downloads.usedBytes)}'),
            trailing: const Icon(Icons.chevron_right_rounded),
            onTap: () => pushPage(context, const DownloadsPage()),
          ),
        ],
      ),
      SettingsGroup(
        children: [
          ListTile(
            leading: const Icon(Icons.history_rounded),
            title: const Text('Clear listening history'),
            subtitle: const Text('Keeps liked songs and playlists'),
            onTap: () async {
              if (await confirm(
                    context,
                    'Clear history?',
                    'Recently played songs will be removed from Home.',
                    'Clear',
                  ) &&
                  context.mounted) {
                library.clearRecent();
                toast(context, 'History cleared');
              }
            },
          ),
          ListTile(
            leading: const Icon(Icons.image_rounded),
            title: const Text('Clear saved images'),
            subtitle: const Text('Covers are downloaded again when needed'),
            onTap: () async {
              await clearImages();
              if (context.mounted) toast(context, 'Images cleared');
            },
          ),
        ],
      ),
    ],
  );
}

class UpdatesPage extends StatelessWidget {
  const UpdatesPage({super.key});

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: updater,
    builder: (context, _) => SettingsPage(
      title: 'Updates',
      children: [
        if (updater.available != null) const UpdateCard(),
        SettingsGroup(
          children: [
            ListTile(
              title: Text('LOOP ${updater.version}'),
              subtitle: Text(
                updater.error ??
                    (updater.checking
                        ? 'Checking'
                        : updater.available == null
                        ? 'Tap to check for updates'
                        : 'Update available'),
              ),
              trailing: const Icon(Icons.refresh_rounded),
              onTap: updater.checking
                  ? null
                  : () async {
                      await updater.check();
                      if (context.mounted && updater.available == null && updater.error == null) {
                        toast(context, 'LOOP is up to date');
                      }
                    },
            ),
          ],
        ),
      ],
    ),
  );
}

/// Shows a new version inside the app, with its changelog and download progress.
class UpdateCard extends StatelessWidget {
  const UpdateCard({super.key});

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: updater,
    builder: (context, _) {
      final u = updater.available;
      if (u == null) return const SizedBox.shrink();
      final p = updater.progress;
      return Padding(
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
        child: GlassBox(
          padding: const EdgeInsets.all(18),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'LOOP ${u.version} is ready',
                style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w800),
              ),
              if (u.notes.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Text(u.notes, maxLines: 8, overflow: TextOverflow.ellipsis),
                ),
              if (updater.error != null)
                Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Text(
                    updater.error!,
                    style: TextStyle(color: Theme.of(context).colorScheme.error),
                  ),
                ),
              const SizedBox(height: 12),
              if (p != null)
                LinearProgressIndicator(value: p == 0 ? null : p)
              else
                FilledButton(onPressed: updater.install, child: const Text('Update now')),
            ],
          ),
        ),
      );
    },
  );
}

/// Which stream LOOP asks music sources for.
class AudioQualityPage extends StatelessWidget {
  const AudioQualityPage({super.key});

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: plugins,
    builder: (context, _) {
      final scheme = Theme.of(context).colorScheme;
      return SettingsPage(
        title: 'Audio quality',
        children: [
          SettingsGroup(
            children: [
              for (final q in StreamQuality.values)
                ListTile(
                  title: Text(q.label, style: const TextStyle(fontWeight: FontWeight.w700)),
                  subtitle: Text(q.detail),
                  trailing: plugins.quality == q
                      ? Icon(Icons.check_rounded, color: scheme.primary)
                      : null,
                  onTap: () => plugins.setQuality(q),
                ),
            ],
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(4, 8, 4, 0),
            child: Text(
              'Applies from the next song, and to downloads started after the change. Each '
              'source decides which qualities it offers; songs on this phone play as they are.',
              style: TextStyle(fontSize: 12.5, color: scheme.onSurfaceVariant),
            ),
          ),
        ],
      );
    },
  );
}

/// Automatic queue and how suggestions use listening history.
class RecommendationsPage extends StatefulWidget {
  const RecommendationsPage({super.key});
  @override
  State<RecommendationsPage> createState() => _RecommendationsPageState();
}

class _RecommendationsPageState extends State<RecommendationsPage> {
  late double _discovery = recommender.discovery;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final taste = recommender.taste();
    return SettingsPage(
      title: 'Recommendations',
      children: [
        SettingsGroup(
          children: [
            SwitchListTile(
              title: const Text(
                'Keep the music going',
                style: TextStyle(fontWeight: FontWeight.w700),
              ),
              subtitle: const Text(
                'When the queue is nearly over, adds songs like the one playing. Not while '
                'repeat is on.',
              ),
              value: recommender.autoQueue,
              onChanged: (v) async {
                await recommender.setAutoQueue(v);
                setState(() {});
              },
            ),
            SwitchListTile(
              title: const Text(
                'Use my listening history',
                style: TextStyle(fontWeight: FontWeight.w700),
              ),
              subtitle: const Text(
                'Orders suggestions by the artists you play, like and skip. Off gives the '
                'music source\'s own order.',
              ),
              value: recommender.personal,
              onChanged: (v) async {
                await recommender.setPersonal(v);
                setState(() {});
              },
            ),
            if (recommender.personal)
              ListTile(
                title: const Text('Familiar or new', style: TextStyle(fontWeight: FontWeight.w700)),
                subtitle: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      _discovery == 0
                          ? 'Adds new artists only when there is nothing familiar.'
                          : 'About ${(_discovery * 10).round()} in 10 added songs are by artists '
                                'you have not played or liked. Fewer while you keep skipping them.',
                    ),
                    Slider(
                      value: _discovery,
                      max: Recommender.maxDiscovery,
                      divisions: 6,
                      semanticFormatterCallback: (v) => '${(v * 10).round()} in 10 new',
                      onChanged: (v) => setState(() => _discovery = v),
                      onChangeEnd: recommender.setDiscovery,
                    ),
                    const Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [Text('Familiar'), Text('New')],
                    ),
                  ],
                ),
              ),
          ],
        ),
        if (recommender.personal && !taste.isEmpty) ...[
          screenHeading('What LOOP has learned'),
          SettingsGroup(
            children: [
              ListTile(
                title: const Text('Artists you play most'),
                subtitle: Text(taste.topArtists.take(6).join(', ')),
              ),
              ListTile(
                title: const Text('Songs you often skip'),
                subtitle: Text(
                  '${library.skips.values.where((n) => n >= 2).length} are suggested less',
                ),
                trailing: TextButton(
                  onPressed: () {
                    library.clearSkips();
                    recommender.forget();
                    setState(() {});
                    toast(context, 'Skips forgotten');
                  },
                  child: const Text('Forget'),
                ),
              ),
            ],
          ),
        ],
        if (library.blocked.isNotEmpty) ...[
          screenHeading('Not suggested'),
          SettingsGroup(
            children: [
              for (final t in library.blocked.take(50))
                ListTile(
                  title: Text(t.title, maxLines: 1, overflow: TextOverflow.ellipsis),
                  subtitle: Text(t.artist, maxLines: 1, overflow: TextOverflow.ellipsis),
                  trailing: TextButton(
                    onPressed: () {
                      library.unblock(t);
                      setState(() {});
                    },
                    child: const Text('Allow'),
                  ),
                ),
              if (library.blocked.length > 1)
                ListTile(
                  title: Text('Allow all ${library.blocked.length} songs'),
                  onTap: () async {
                    if (!await confirm(
                      context,
                      'Allow all songs?',
                      'Songs you marked "Don\'t suggest this" may be suggested again.',
                      'Allow all',
                    )) {
                      return;
                    }
                    library.clearBlocked();
                    if (mounted) setState(() {});
                  },
                ),
            ],
          ),
        ],
        const SizedBox(height: 12),
        SettingsGroup(
          children: [
            ListTile(
              title: const Text('Reset my taste profile'),
              subtitle: const Text('LOOP starts learning again from now'),
              onTap: () async {
                if (!await confirm(
                  context,
                  'Reset your taste profile?',
                  'LOOP forgets which artists and songs you play and skip. Your likes, playlists, '
                      'history, Wrapped and songs marked "Don\'t suggest this" stay.',
                  'Reset',
                )) {
                  return;
                }
                library.resetTaste();
                recommender.forget();
                if (!context.mounted) return;
                setState(() {});
                toast(context, 'Taste profile reset');
              },
            ),
          ],
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(4, 12, 4, 0),
          child: Text(
            'Everything is worked out on this phone. A song counts as played after 30 seconds; '
            'leaving it sooner counts as a skip. Skipping one song never counts against its '
            'artist. Your music sources see the songs and artists LOOP asks them about.',
            style: TextStyle(fontSize: 12.5, color: scheme.onSurfaceVariant),
          ),
        ),
      ],
    );
  }
}
