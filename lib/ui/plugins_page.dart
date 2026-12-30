import 'package:file_picker/file_picker.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../core/plugin_repo.dart';
import '../core/plugins.dart';
import 'glass.dart';
import 'home.dart';
import 'screens.dart';
import 'settings.dart';

class PluginsPage extends StatefulWidget {
  const PluginsPage({super.key});
  @override
  State<PluginsPage> createState() => _PluginsPageState();
}

class _PluginsPageState extends State<PluginsPage> {
  late bool _store = plugins.installed.isEmpty;
  bool _working = false;

  Future<void> _run(Future<String?> Function() job) async {
    if (_working) return;
    setState(() => _working = true);
    String? message;
    try {
      message = await job();
    } catch (e) {
      message = '$e';
    }
    if (!mounted) return;
    setState(() => _working = false);
    if (message != null) toast(context, message);
  }

  Future<void> _refresh() => _run(() async {
    final failed = await plugins.refreshRepos();
    final done = await plugins.installUpdates();
    if (failed > 0) return '$failed repositories could not be reached';
    if (plugins.updates.isNotEmpty) return '${plugins.updates.length} updates did not install';
    return done.isEmpty ? 'Plugins are up to date' : 'Updated ${done.join(', ')}';
  });

  Future<void> _addRepo() async {
    final url = await askText(context, 'Add repository', 'https://…/repository.json');
    if (url == null) return;
    await _run(() async {
      final r = await plugins.addRepo(url);
      return 'Added ${r.name} (${r.plugins.length} plugins)';
    });
  }

  Future<void> _addFile() async {
    final file = await FilePicker.pickFile();
    final path = file?.path;
    if (path == null || !mounted) return;
    await _run(() async {
      final p = await plugins.inspectFile(path);
      if (!mounted) return null;
      final replaces = plugins.installed.containsKey(p.id);
      final yes = await confirm(
        context,
        replaces ? 'Replace ${p.name}?' : 'Install ${p.name}?',
        '${p.typeLabel}, version ${p.version}.\n\n'
        'Plugins can use the internet. Only install files you trust.',
        replaces ? 'Replace' : 'Install',
      );
      if (!yes) return null;
      await plugins.installFile(path);
      if (mounted) setState(() => _store = false);
      return 'Installed ${p.name}';
    });
  }

  void _add() => glassSheet<void>(
    context,
    Builder(
      builder: (sheet) => Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          ListTile(
            leading: const Icon(Icons.cloud_rounded),
            title: const Text('Add repository'),
            subtitle: const Text('A link to a list of plugins'),
            onTap: () {
              Navigator.pop(sheet);
              _addRepo();
            },
          ),
          ListTile(
            leading: const Icon(Icons.insert_drive_file_rounded),
            title: const Text('Install plugin file'),
            subtitle: const Text('A .bex file on this phone'),
            onTap: () {
              Navigator.pop(sheet);
              _addFile();
            },
          ),
          if (plugins.repos.every((r) => r.url != defaultRepoUrl))
            ListTile(
              leading: const Icon(Icons.settings_backup_restore_rounded),
              title: const Text('Restore BloomFactory'),
              onTap: () {
                Navigator.pop(sheet);
                plugins.restoreDefaultRepo();
              },
            ),
        ],
      ),
    ),
  );

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: plugins,
    builder: (context, _) => SettingsPage(
      title: 'Plugins',
      actions: [
        if (_working)
          const Padding(
            padding: EdgeInsets.all(12),
            child: SizedBox.square(
              dimension: 24,
              child: CircularProgressIndicator(strokeWidth: 2.5),
            ),
          )
        else
          IconButton(
            tooltip: 'Check for plugin updates',
            icon: const Icon(Icons.refresh_rounded),
            onPressed: _refresh,
          ),
        IconButton(
          tooltip: 'Add plugins',
          icon: const Icon(Icons.add_circle_outline_rounded),
          onPressed: _working ? null : _add,
        ),
      ],
      children: [
        Row(
          children: [
            for (final (label, store) in [('Installed', false), ('Store', true)])
              Padding(
                padding: const EdgeInsets.only(right: 8, bottom: 14),
                child: FilterPill(
                  label: label,
                  selected: _store == store,
                  onTap: () => setState(() => _store = store),
                ),
              ),
          ],
        ),
        ..._store ? _storeList() : _installedList(),
      ],
    ),
  );

  List<Widget> _installedList() {
    final list = plugins.installed.values.toList()..sort((a, b) => a.name.compareTo(b.name));
    if (list.isEmpty) {
      return [
        Message(
          'No plugins yet.',
          action: () => setState(() => _store = true),
          label: 'Open store',
        ),
      ];
    }
    final offered = {for (final p in plugins.catalogue) p.id: p};
    return [
      if (plugins.updates.isNotEmpty)
        Padding(
          padding: const EdgeInsets.only(bottom: 14),
          child: FilledButton.icon(
            onPressed: plugins.busy.isEmpty
                ? () => plugins.installAll([for (final id in plugins.updates) ?offered[id]])
                : null,
            icon: const Icon(Icons.download_rounded),
            label: Text('Update all (${plugins.updates.length})'),
          ),
        ),
      for (final type in pluginTypes.entries)
        if (list.where((p) => p.type == type.key).toList() case final group
            when group.isNotEmpty) ...[
          screenHeading(type.value),
          SettingsGroup(children: [for (final p in group) PluginTile(p, offered: offered[p.id])]),
        ],
    ];
  }

  List<Widget> _storeList() => [
    Row(
      children: [
        Expanded(child: screenHeading('Repositories')),
        FilledButton.tonalIcon(
          onPressed: _working ? null : _addRepo,
          icon: const Icon(Icons.add_rounded),
          label: const Text('Add'),
        ),
      ],
    ),
    if (plugins.repos.isEmpty)
      Message(
        'Add a repository to browse plugins.',
        action: plugins.restoreDefaultRepo,
        label: 'Restore BloomFactory',
      ),
    for (final r in plugins.repos)
      SettingsGroup(
        children: [
          ListTile(
            leading: Icon(Icons.cloud_rounded, color: Theme.of(context).colorScheme.primary),
            title: Text(r.name, style: const TextStyle(fontWeight: FontWeight.w700)),
            subtitle: Text(
              [
                '${r.plugins.length} plugins',
                if (r.date.isNotEmpty) r.date,
                Uri.parse(r.url).host,
              ].join('  ·  '),
            ),
            trailing: const Icon(Icons.chevron_right_rounded),
            onTap: () => pushPage(context, RepoPage(r.url)),
          ),
        ],
      ),
  ];
}

class RepoPage extends StatelessWidget {
  const RepoPage(this.url, {super.key});
  final String url;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: plugins,
    builder: (context, _) {
      final r = plugins.repos.where((r) => r.url == url).firstOrNull;
      if (r == null) {
        return const SettingsPage(
          title: 'Repository',
          children: [Message('This repository was removed.')],
        );
      }
      // Only offer what this repository supplies, not a repeat of another one.
      final list = plugins.catalogue.where(r.plugins.contains).toList();
      final todo = list
          .where((p) => !plugins.installed.containsKey(p.id) || plugins.updates.contains(p.id))
          .length;
      return SettingsPage(
        title: r.name,
        actions: [
          IconButton(
            tooltip: 'Copy link',
            icon: const Icon(Icons.copy_rounded),
            onPressed: () async {
              await Clipboard.setData(ClipboardData(text: r.url));
              if (context.mounted) toast(context, 'Link copied');
            },
          ),
          IconButton(
            tooltip: 'Remove repository',
            icon: const Icon(Icons.delete_outline_rounded),
            onPressed: () async {
              if (await confirm(
                    context,
                    'Remove ${r.name}?',
                    'Installed plugins stay, but will not get updates from here.',
                    'Remove',
                  ) &&
                  context.mounted) {
                Navigator.pop(context);
                await plugins.removeRepo(r);
              }
            },
          ),
        ],
        children: [
          if (r.description.isNotEmpty)
            Padding(padding: const EdgeInsets.fromLTRB(4, 0, 4, 12), child: Text(r.description)),
          const Padding(
            padding: EdgeInsets.fromLTRB(4, 0, 4, 12),
            child: Text('Plugins are made by other people and can use the internet.'),
          ),
          if (todo > 0)
            Padding(
              padding: const EdgeInsets.only(bottom: 14),
              child: FilledButton.icon(
                onPressed: plugins.busy.isEmpty ? () => plugins.installAll(list) : null,
                icon: const Icon(Icons.download_rounded),
                label: Text(plugins.busy.isEmpty ? 'Install all ($todo)' : 'Installing'),
              ),
            ),
          SettingsGroup(children: [for (final p in list) PluginTile(p, offered: p)]),
        ],
      );
    },
  );
}

class PluginTile extends StatelessWidget {
  const PluginTile(this.plugin, {super.key, this.offered});
  final PluginInfo plugin;

  /// The store's version, when there is one.
  final PluginInfo? offered;

  @override
  Widget build(BuildContext context) {
    final p = plugin;
    final scheme = Theme.of(context).colorScheme;
    final error = plugins.errors[p.id];
    final has = plugins.installed.containsKey(p.id);
    final off = plugins.disabled.contains(p.id);
    final version = plugins.installed[p.id]?.version ?? p.version;
    return ListTile(
      onTap: has ? () => glassSheet<void>(context, PluginDetails(p.id)) : null,
      title: Text(p.name, style: const TextStyle(fontWeight: FontWeight.w700)),
      subtitle: Text(
        error ??
            [
              if (off) 'Turned off',
              'v$version',
              p.description.isEmpty ? p.typeLabel : p.description,
            ].join(' · '),
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
        style: error == null ? null : TextStyle(color: scheme.error),
      ),
      trailing: plugins.busy.contains(p.id)
          ? const SizedBox.square(dimension: 24, child: CircularProgressIndicator(strokeWidth: 2.5))
          : Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (offered != null && (!has || plugins.updates.contains(p.id)))
                  TextButton(
                    onPressed: () => plugins.install(offered!),
                    child: Text(has ? 'Update' : 'Install'),
                  ),
                if (has)
                  IconButton(
                    tooltip: 'Remove ${p.name}',
                    icon: const Icon(Icons.delete_outline_rounded),
                    onPressed: () async {
                      if (await confirm(
                        context,
                        'Remove ${p.name}?',
                        'You can install it again from the store.',
                        'Remove',
                      )) {
                        await plugins.remove(p.id);
                      }
                    },
                  ),
              ],
            ),
    );
  }
}

/// Version, on/off switch and recent log of one installed plugin.
class PluginDetails extends StatelessWidget {
  const PluginDetails(this.id, {super.key});
  final String id;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: plugins,
    builder: (context, _) {
      final p = plugins.installed[id];
      if (p == null) return const SizedBox.shrink();
      final scheme = Theme.of(context).colorScheme;
      final log = (plugins.logs[id] ?? const <PluginLog>[]).reversed.take(30).toList();
      String two(int n) => n.toString().padLeft(2, '0');
      String time(DateTime t) => '${two(t.hour)}:${two(t.minute)}:${two(t.second)}';
      return Padding(
        padding: const EdgeInsets.fromLTRB(20, 4, 20, 12),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(p.name, style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w900)),
            Text(
              '${p.typeLabel} · version ${p.version}\n${p.id}',
              style: TextStyle(color: scheme.onSurfaceVariant),
            ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Turned on'),
              subtitle: const Text(
                'Runs sandboxed: no access to your files, only web requests to public '
                'addresses and its own temporary storage.',
              ),
              value: !plugins.disabled.contains(id),
              onChanged: (v) => plugins.setEnabled(id, v),
            ),
            if (plugins.errors[id] case final e?) Text(e, style: TextStyle(color: scheme.error)),
            if (p.type == 'content-resolver')
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: Icon(
                  plugins.capsOf(id).method == null
                      ? Icons.file_download_off_rounded
                      : Icons.download_rounded,
                ),
                title: const Text('Downloads'),
                subtitle: Text(
                  plugins.capsOf(id).method ??
                      'Streaming only. The plugin does not say that saving songs is allowed.',
                ),
              ),
            const SizedBox(height: 8),
            const Text('Recent activity', style: TextStyle(fontWeight: FontWeight.w800)),
            if (log.isEmpty)
              const Padding(padding: EdgeInsets.all(8), child: Text('Nothing yet this session.')),
            ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 260),
              child: ListView(
                shrinkWrap: true,
                children: [
                  for (final l in log)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 3),
                      child: Text(
                        '${time(l.at)}  ${l.what}'
                        '${l.took == null ? '' : '  ${l.took!.inMilliseconds} ms'}'
                        '${l.error == null ? '' : '\n    ${l.error}'}',
                        style: TextStyle(
                          fontSize: 12.5,
                          fontFamily: 'monospace',
                          color: l.error == null ? null : scheme.error,
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ],
        ),
      );
    },
  );
}
