import 'package:material_ui/material_ui.dart';

import '../core/equalizer.dart';
import 'glass.dart';
import 'screens.dart';
import 'settings.dart';

String _hz(double hz) =>
    hz >= 1000 ? '${(hz / 1000).toStringAsFixed(hz >= 10000 ? 0 : 1)}k' : '${hz.round()}';

class EqualizerPage extends StatelessWidget {
  const EqualizerPage({super.key});

  Future<void> _save(BuildContext context) async {
    final name = await askText(context, 'Save preset', 'Name');
    if (name == null || name.trim().isEmpty) return;
    if (builtInPresets.containsKey(name.trim())) {
      if (context.mounted) toast(context, 'That name is taken by a built-in preset');
      return;
    }
    await equalizer.saveCustom(name.trim());
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: equalizer,
    builder: (context, _) {
      final scheme = Theme.of(context).colorScheme;
      final bands = equalizer.bands;
      return SettingsPage(
        title: 'Equalizer',
        children: [
          SettingsGroup(
            children: [
              SwitchListTile(
                title: const Text('Equalizer'),
                subtitle: const Text("Uses Android's built-in equalizer"),
                value: equalizer.enabled,
                onChanged: equalizer.setEnabled,
              ),
            ],
          ),
          if (bands == null)
            const Message('Play a song to load the equalizer. Android makes it for the player.')
          else ...[
            screenHeading('Presets'),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final name in [...builtInPresets.keys, ...equalizer.custom.keys])
                    InputChip(
                      label: Text(name),
                      selected: equalizer.preset == name,
                      onPressed: () => equalizer.usePreset(name),
                      onDeleted: builtInPresets.containsKey(name)
                          ? null
                          : () => equalizer.deleteCustom(name),
                    ),
                  ActionChip(
                    avatar: const Icon(Icons.save_rounded, size: 18),
                    label: const Text('Save current'),
                    onPressed: () => _save(context),
                  ),
                ],
              ),
            ),
            screenHeading('Bands'),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8),
              child: SizedBox(
                height: 260,
                child: Opacity(
                  opacity: equalizer.enabled ? 1 : 0.5,
                  child: Row(
                    children: [
                      for (final (i, b) in bands.indexed)
                        Expanded(
                          child: Column(
                            children: [
                              Text(
                                '${b.gain >= 0 ? '+' : ''}${b.gain.toStringAsFixed(1)}',
                                style: TextStyle(fontSize: 11, color: scheme.onSurfaceVariant),
                              ),
                              Expanded(
                                child: RotatedBox(
                                  quarterTurns: 3,
                                  child: Slider(
                                    value: b.gain.clamp(equalizer.minDb, equalizer.maxDb),
                                    min: equalizer.minDb,
                                    max: equalizer.maxDb,
                                    onChanged: equalizer.enabled
                                        ? (v) => equalizer.setGain(i, v)
                                        : null,
                                  ),
                                ),
                              ),
                              Text(
                                _hz(b.centerFrequency),
                                style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700),
                              ),
                            ],
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ),
            const Padding(
              padding: EdgeInsets.fromLTRB(20, 12, 20, 0),
              child: Text(
                'Bands are in hertz and gains in decibels. Some phones apply their own sound '
                'effects as well, which can change how this sounds.',
              ),
            ),
          ],
        ],
      );
    },
  );
}
