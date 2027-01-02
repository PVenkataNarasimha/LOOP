import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';

import '../core/backup.dart';
import 'glass.dart';
import 'screens.dart';
import 'settings.dart';

class BackupPage extends StatefulWidget {
  const BackupPage({super.key});
  @override
  State<BackupPage> createState() => _BackupPageState();
}

class _BackupPageState extends State<BackupPage> {
  bool _working = false;

  Future<void> _run(Future<String?> Function() job) async {
    if (_working) return;
    setState(() => _working = true);
    String? message;
    try {
      message = await job();
    } on FormatException catch (e) {
      message = e.message;
    } catch (e) {
      message = 'That did not work: $e';
    }
    if (!mounted) return;
    setState(() => _working = false);
    if (message != null) toast(context, message);
  }

  Future<void> _save() => _run(() async {
    final now = DateTime.now();
    final date = now.toIso8601String().split('T').first;
    final b = Backup(
      created: date,
      liked: library.liked,
      recent: library.recent,
      searched: library.searched,
      queries: library.queries,
      playlists: library.playlists,
      look: look.values(),
      repos: plugins.repos,
      plugins: plugins.installed.keys.toList(),
      blocked: library.blocked,
      picked: library.picked.toList(),
    );
    final uri = await FilePicker.saveFile(
      fileName: 'LOOP-backup-$date.json',
      bytes: utf8.encode(b.encode()),
      mimeType: 'application/json',
    );
    return uri == null ? null : 'Backup saved';
  });

  Future<void> _restore() => _run(() async {
    final file = await FilePicker.pickFile();
    final path = file?.path;
    if (path == null) return null;
    final f = File(path);
    if (await f.length() > backupLimit) throw const FormatException('The file is too large');
    final b = Backup.decode(utf8.decode(await f.readAsBytes(), allowMalformed: true));
    if (!mounted) return null;
    final choice = await glassSheet<RestoreChoice>(context, RestoreSheet(b));
    if (choice == null) return null;
    if (choice.music) library.restore(b);
    if (choice.look) look.restore(b.look);
    var failed = 0;
    if (choice.plugins) failed = await plugins.restore(b.repos, b.plugins);
    return failed == 0 ? 'Backup restored' : 'Restored, but $failed plugins could not be installed';
  });

  @override
  Widget build(BuildContext context) => SettingsPage(
    title: 'Backup',
    children: [
      SettingsGroup(
        children: [
          ListTile(
            leading: const Icon(Icons.save_alt_rounded),
            title: const Text('Back up'),
            subtitle: const Text('Saves one file where you choose'),
            enabled: !_working,
            onTap: _save,
          ),
          ListTile(
            leading: const Icon(Icons.settings_backup_restore_rounded),
            title: const Text('Restore'),
            subtitle: const Text('Adds from a file and keeps what you have'),
            enabled: !_working,
            onTap: _restore,
          ),
          if (_working)
            const Padding(padding: EdgeInsets.all(16), child: LinearProgressIndicator()),
        ],
      ),
      const Padding(
        padding: EdgeInsets.symmetric(horizontal: 4),
        child: Text(
          'Includes liked songs, playlists, history, searches, your look, repositories and '
          'which plugins you use. Music files on this phone are not included.\n\n'
          'Keep the file in your cloud storage or on your computer. Files inside LOOP are '
          'lost if you clear its data or uninstall it.',
        ),
      ),
    ],
  );
}

typedef RestoreChoice = ({bool music, bool look, bool plugins});

/// Shows what a backup holds and lets the user choose what to restore.
class RestoreSheet extends StatefulWidget {
  const RestoreSheet(this.backup, {super.key});
  final Backup backup;
  @override
  State<RestoreSheet> createState() => _RestoreSheetState();
}

class _RestoreSheetState extends State<RestoreSheet> {
  bool _music = true, _look = true, _plugins = true;

  @override
  Widget build(BuildContext context) {
    final b = widget.backup;
    final missing = b.plugins.where((id) => !plugins.installed.containsKey(id)).length;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          screenHeading(b.created.isEmpty ? 'Restore backup' : 'Backup from ${b.created}'),
          CheckboxListTile(
            value: _music,
            onChanged: (v) => setState(() => _music = v!),
            title: const Text('Music'),
            subtitle: Text(
              '${b.liked.length} liked songs, ${b.playlists.length} playlists and history',
            ),
          ),
          CheckboxListTile(
            value: _look,
            onChanged: (v) => setState(() => _look = v!),
            title: const Text('Look'),
            subtitle: const Text('Replaces your colours, text and layout'),
          ),
          CheckboxListTile(
            value: _plugins,
            onChanged: (v) => setState(() => _plugins = v!),
            title: const Text('Plugins'),
            subtitle: Text(
              '${b.repos.length} repositories, $missing plugins to download. '
              'Only use backups you trust.',
            ),
          ),
          const SizedBox(height: 8),
          SizedBox(
            width: double.infinity,
            child: FilledButton(
              onPressed: _music || _look || _plugins
                  ? () => Navigator.pop(context, (music: _music, look: _look, plugins: _plugins))
                  : null,
              child: const Text('Restore'),
            ),
          ),
        ],
      ),
    );
  }
}
