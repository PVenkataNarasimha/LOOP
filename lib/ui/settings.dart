import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'backup_page.dart';
import 'customize.dart';
import 'performance_page.dart';
import 'equalizer_page.dart';
import 'glass.dart';
import 'jam_page.dart';
import 'plugins_page.dart';
import 'screens.dart';
import 'sleep.dart';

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
                      child: ListView(
                        padding: const EdgeInsets.fromLTRB(16, 0, 16, bottomSpace),
                        children: children,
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
    listenable: Listenable.merge([plugins, look, updater, jam, player.sleepAt]),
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
              screenHeading('Music'),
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
                  row(
                    Icons.play_circle_rounded,
                    'Playback',
                    'Equalizer, background playback, sleep timer',
                    () => pushPage(context, const PlaybackPage()),
                  ),
                  row(
                    Icons.groups_rounded,
                    'LAN',
                    'Listen together on the same Wi-Fi',
                    () => openJam(context),
                  ),
                ],
              ),
              screenHeading('Appearance'),
              SettingsGroup(
                children: [for (final s in LookSection.values.where((s) => s.general)) lookRow(s)],
              ),
              screenHeading('Screens'),
              SettingsGroup(
                children: [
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
              screenHeading('App'),
              SettingsGroup(
                children: [
                  row(
                    Icons.speed_rounded,
                    'Performance',
                    '${look.perf.label} · animations ${look.motion.label.toLowerCase()}',
                    () => pushPage(context, const PerformancePage()),
                  ),
                  row(
                    Icons.backup_rounded,
                    'Backup',
                    'Save or restore your music and settings',
                    () => pushPage(context, const BackupPage()),
                  ),
                  row(
                    Icons.history_rounded,
                    'Data',
                    'Listening history and saved images',
                    () => pushPage(context, const DataPage()),
                  ),
                  row(
                    Icons.system_update_rounded,
                    'Updates',
                    updater.available == null
                        ? 'Version ${updater.version}'
                        : 'LOOP ${updater.available!.version} is ready',
                    () => pushPage(context, const UpdatesPage()),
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
    title: 'Data',
    children: [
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
