import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../core/jam.dart';
import 'glass.dart';

void openJam(BuildContext context) => glassSheet<void>(context, const JamSheet());

class JamSheet extends StatefulWidget {
  const JamSheet({super.key});
  @override
  State<JamSheet> createState() => _JamSheetState();
}

class _JamSheetState extends State<JamSheet> {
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
    (await SharedPreferences.getInstance()).setString('jam.name', n);
    return n;
  }

  Future<void> _start() async => jam.start(await _saveName());
  Future<void> _join() async => jam.join(_code.text, await _saveName());

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return ListenableBuilder(
      listenable: jam,
      builder: (context, _) => Padding(
        padding: const EdgeInsets.fromLTRB(20, 8, 20, 12),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('LAN', style: TextStyle(fontSize: 26, fontWeight: FontWeight.w900)),
            const SizedBox(height: 4),
            Text(
              'Listen together on the same Wi-Fi or hotspot.',
              style: TextStyle(color: scheme.onSurfaceVariant),
            ),
            if (jam.error != null)
              Padding(
                padding: const EdgeInsets.only(top: 10),
                child: Text(jam.error!, style: TextStyle(color: scheme.error)),
              ),
            const SizedBox(height: 14),
            if (jam.role == JamRole.none) ..._idle() else ..._active(scheme),
          ],
        ),
      ),
    );
  }

  List<Widget> _idle() => [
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
    const SizedBox(height: 18),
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
  ];

  List<Widget> _active(ColorScheme scheme) {
    final host = jam.role == JamRole.host;
    return [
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
      const SizedBox(height: 12),
      Text(
        'On this LAN (${jam.members.length})',
        style: const TextStyle(fontWeight: FontWeight.w800),
      ),
      for (final m in jam.members)
        ListTile(
          contentPadding: EdgeInsets.zero,
          leading: const Icon(Icons.person_rounded),
          title: Text(m),
        ),
      SizedBox(
        width: double.infinity,
        child: FilledButton.tonal(
          onPressed: jam.leave,
          child: Text(host ? 'End LAN' : 'Leave LAN'),
        ),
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
