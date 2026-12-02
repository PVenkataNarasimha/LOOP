import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../core/jam.dart';
import 'glass.dart';
import 'now_playing.dart';
import 'screens.dart';
import 'search.dart';
import 'settings.dart';

/// Opens LAN on top of everything, including the full-screen player.
void openJam(BuildContext context) => Navigator.of(
  context,
  rootNavigator: true,
).push(MaterialPageRoute<void>(builder: (_) => const LanPage()));

class LanPage extends StatefulWidget {
  const LanPage({super.key});
  @override
  State<LanPage> createState() => _LanPageState();
}

class _LanPageState extends State<LanPage> {
  final _name = TextEditingController(text: 'Me');
  final _code = TextEditingController();

  @override
  void initState() {
    super.initState();
    SharedPreferences.getInstance().then((p) {
      final saved = p.getString('jam.name');
      if (mounted && saved != null) _name.text = saved;
    });
  }

  @override
  void dispose() {
    _name.dispose();
    _code.dispose();
    super.dispose();
  }

  Future<String> _saveName() async {
    final n = _name.text.trim().isEmpty ? 'Me' : _name.text.trim();
    await (await SharedPreferences.getInstance()).setString('jam.name', n);
    return n;
  }

  Future<void> _start() async => jam.start(await _saveName());
  Future<void> _join() async => jam.join(_code.text, await _saveName());

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([jam, player.tracks, player.current]),
    builder: (context, _) {
      final scheme = Theme.of(context).colorScheme;
      return SettingsPage(
        title: 'LAN',
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(4, 0, 4, 12),
            child: Text(
              'Listen together on the same Wi-Fi or hotspot.',
              style: TextStyle(color: scheme.onSurfaceVariant),
            ),
          ),
          if (jam.error != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(4, 0, 4, 12),
              child: Text(jam.error!, style: TextStyle(color: scheme.error)),
            ),
          ...jam.role == JamRole.none ? _idle() : _active(scheme),
        ],
      );
    },
  );

  Widget _padded(List<Widget> children) => SettingsGroup(
    children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 10),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: children),
      ),
    ],
  );

  List<Widget> _idle() => [
    _padded([
      TextField(
        controller: _name,
        maxLength: 24,
        decoration: const InputDecoration(labelText: 'Your name'),
      ),
      SizedBox(
        width: double.infinity,
        child: FilledButton.icon(
          onPressed: jam.connecting ? null : _start,
          icon: const Icon(Icons.groups_rounded),
          label: Text(jam.connecting ? 'Connecting' : 'Start LAN'),
        ),
      ),
    ]),
    _padded([
      TextField(
        controller: _code,
        textCapitalization: TextCapitalization.characters,
        autocorrect: false,
        decoration: const InputDecoration(labelText: 'LAN code', hintText: 'XXXX-XXXX-XXXX'),
        onSubmitted: (_) => _join(),
      ),
      const SizedBox(height: 10),
      SizedBox(
        width: double.infinity,
        child: FilledButton.tonal(
          onPressed: jam.connecting ? null : _join,
          child: const Text('Join LAN'),
        ),
      ),
    ]),
  ];

  List<Widget> _active(ColorScheme scheme) {
    final host = jam.role == JamRole.host;
    return [
      Padding(
        padding: const EdgeInsets.only(bottom: 12),
        child: SizedBox(
          width: double.infinity,
          child: FilledButton.icon(
            style: FilledButton.styleFrom(
              backgroundColor: scheme.errorContainer,
              foregroundColor: scheme.onErrorContainer,
            ),
            onPressed: jam.leave,
            icon: Icon(host ? Icons.stop_circle_rounded : Icons.logout_rounded),
            label: Text(host ? 'End LAN' : 'Leave LAN'),
          ),
        ),
      ),
      _padded([
        if (host) ...[
          Text('Share this code', style: TextStyle(color: scheme.onSurfaceVariant)),
          Row(
            children: [
              Expanded(
                child: FittedBox(
                  alignment: Alignment.centerLeft,
                  fit: BoxFit.scaleDown,
                  child: SelectableText(
                    jam.code ?? '',
                    style: TextStyle(
                      fontSize: 30,
                      fontWeight: FontWeight.w900,
                      letterSpacing: 2,
                      color: scheme.primary,
                    ),
                  ),
                ),
              ),
              IconButton(
                tooltip: 'Copy code',
                icon: const Icon(Icons.copy_rounded),
                onPressed: () async {
                  await Clipboard.setData(ClipboardData(text: jam.code ?? ''));
                  if (mounted) toast(context, 'Code copied');
                },
              ),
            ],
          ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Guests can control playback'),
            subtitle: const Text('Guests can always add songs'),
            value: jam.guestsControl,
            onChanged: jam.setGuestsControl,
          ),
        ] else ...[
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Mute this phone'),
            subtitle: const Text('Use when sharing one speaker'),
            value: jam.muted,
            onChanged: jam.setMuted,
          ),
          Text(
            jam.guestsControl
                ? 'You can add songs and control playback.'
                : 'You can add songs. The host controls playback.',
          ),
        ],
      ]),
      screenHeading('People (${jam.members.length})'),
      SettingsGroup(
        children: [
          for (final m in jam.members)
            ListTile(
              leading: Icon(Icons.person_rounded, color: scheme.primary),
              title: Text(m),
            ),
        ],
      ),
      Row(
        children: [
          Expanded(child: screenHeading('Queue')),
          FilledButton.icon(
            onPressed: () => openAddSongs(context),
            icon: const Icon(Icons.add_rounded),
            label: const Text('Add songs'),
          ),
        ],
      ),
      SettingsGroup(
        children: [
          if (player.tracks.value.isEmpty)
            const Message('Add a song to start listening together.')
          else
            const QueueList(),
        ],
      ),
    ];
  }
}

class JamButton extends StatelessWidget {
  const JamButton({super.key});

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: jam,
    builder: (context, _) => IconButton(
      tooltip: 'LAN',
      icon: Badge(
        isLabelVisible: jam.role != JamRole.none,
        label: Text('${jam.members.length}'),
        child: Icon(
          Icons.groups_rounded,
          color: jam.role == JamRole.none ? null : Theme.of(context).colorScheme.primary,
        ),
      ),
      onPressed: () => openJam(context),
    ),
  );
}
