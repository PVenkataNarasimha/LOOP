import 'package:material_ui/material_ui.dart';

import 'glass.dart';
import 'look.dart';
import 'settings.dart';

const _swatches = [
  0xFF4FC3B0, 0xFF5B8CFF, 0xFF8E7BFF, 0xFFD46BD0, 0xFFFF5C7A, //
  0xFFFF7A45, 0xFFFFB020, 0xFFB5D334, 0xFF3CCB6C, 0xFF36C2E8,
];

enum LookSection {
  colours('Colours', 'Theme and accent colour', Icons.palette_rounded, true),
  glass('Glass', 'Style, blur, tint and corners', Icons.blur_on_rounded, true),
  background('Background', 'Style, darkness and movement', Icons.wallpaper_rounded, true),
  text('Text', 'Font and size', Icons.text_fields_rounded, true),
  home('Home', 'What Home shows', Icons.home_rounded, false),
  navigation(
    'Navigation bar',
    'Labels, height and start tab',
    Icons.space_dashboard_rounded,
    false,
  ),
  mini('Mini player', 'Width and controls', Icons.call_to_action_rounded, false),
  playing('Now playing', 'Cover shape and size', Icons.album_rounded, false),
  lyrics('Lyrics', 'Position and size', Icons.lyrics_rounded, false);

  const LookSection(this.title, this.subtitle, this.icon, this.general);
  final String title, subtitle;
  final IconData icon;
  final bool general;
}

class LookPage extends StatelessWidget {
  const LookPage(this.section, {super.key});
  final LookSection section;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: look,
    builder: (context, _) => SettingsPage(
      title: section.title,
      children: [SettingsGroup(children: _items())],
    ),
  );

  List<Widget> _items() => switch (section) {
    LookSection.colours => [
      _choice('Theme', ThemeMode.values, look.mode, (v) => look.set(mode: v)),
      _switch('Pure black in dark theme', 'black'),
      const _AccentPicker(),
    ],
    LookSection.glass => [
      _choice('Style', Glass.values, look.glass, (v) => look.set(glass: v)),
      _slider('Blur', 'blur', 0, 2),
      _slider('Tint', 'tint', -0.35, 0.35),
      _slider('Corner roundness', 'corner', 0, 1.6),
    ],
    LookSection.background => [
      _choice('Style', Backdrop.values, look.backdrop, (v) => look.set(backdrop: v)),
      _slider('Darkness', 'dim', 0.2, 0.95),
      _slider('Movement speed', 'motion', 0.25, 3),
    ],
    LookSection.text => [
      _choice('Font', LoopFont.values, look.font, (v) => look.set(font: v)),
      _slider('Text size', 'text', 0.8, 1.4),
    ],
    LookSection.home => [
      _switch('Show LOOP title', 'title'),
      _switch('Show your playlists', 'quick'),
      _switch('Show recently played', 'recent'),
      _switch('Show recommendations', 'sections'),
      _switch('Show charts', 'charts'),
      _slider('Card size', 'card', 100, 220),
    ],
    LookSection.navigation => [
      _choice('Labels', NavLabels.values, look.labels, (v) => look.set(labels: v)),
      _slider('Height', 'navHeight', 52, 84),
      _switch('Fade content behind the bar', 'fade'),
      _choiceIndex(
        'Open LOOP on',
        const ['Home', 'Search', 'Library', 'Settings'],
        look.n('start').round(),
        (i) => look.number('start', i.toDouble()),
      ),
    ],
    LookSection.mini => [
      _choice('Width', BarWidth.values, look.bar, (v) => look.set(bar: v)),
      _switch('Show progress line', 'progress'),
      _switch('Show next button', 'next'),
    ],
    LookSection.playing => [
      _choice('Cover', CoverShape.values, look.cover, (v) => look.set(cover: v)),
      _slider('Cover size', 'cover', 0.6, 1),
      _switch('Colours from album art', 'artColors'),
      _switch('Visualizer (asks to read the sound LOOP plays)', 'visualizer'),
    ],
    LookSection.lyrics => [
      _choice('Position', LyricsAlign.values, look.lyricsAlign, (v) => look.set(lyricsAlign: v)),
      _slider('Size', 'lyrics', 18, 44),
      _switch('Dim lines that are not playing', 'dimLyrics'),
    ],
  };

  Widget _choice<T extends Enum>(String label, List<T> values, T now, void Function(T) set) =>
      _choiceIndex(
        label,
        [for (final v in values) v.name[0].toUpperCase() + v.name.substring(1)],
        values.indexOf(now),
        (i) => set(values[i]),
      );

  Widget _choiceIndex(String label, List<String> names, int now, void Function(int) set) => Padding(
    padding: const EdgeInsets.fromLTRB(16, 10, 16, 2),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label),
        const SizedBox(height: 4),
        Wrap(
          spacing: 8,
          children: [
            for (final (i, n) in names.indexed)
              ChoiceChip(label: Text(n), selected: i == now, onSelected: (_) => set(i)),
          ],
        ),
      ],
    ),
  );

  Widget _slider(String label, String key, double min, double max) => Padding(
    padding: const EdgeInsets.fromLTRB(16, 10, 4, 0),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label),
        Row(
          children: [
            Expanded(
              child: Slider(
                value: look.n(key).clamp(min, max).toDouble(),
                min: min,
                max: max,
                semanticFormatterCallback: (v) =>
                    '$label ${((v - min) / (max - min) * 100).round()} percent',
                onChanged: (v) => look.number(key, v),
              ),
            ),
            IconButton(
              tooltip: 'Reset $label',
              icon: const Icon(Icons.restart_alt_rounded, size: 20),
              onPressed: () => look.number(key, Look.defaults[key]!),
            ),
          ],
        ),
      ],
    ),
  );

  Widget _switch(String label, String key) =>
      SwitchListTile(title: Text(label), value: look.on(key), onChanged: (v) => look.flag(key, v));
}

class _AccentPicker extends StatelessWidget {
  const _AccentPicker();

  @override
  Widget build(BuildContext context) {
    final now = look.accent;
    final hue = now == null ? 170.0 : HSVColor.fromColor(Color(now)).hue;
    final edge = Theme.of(context).colorScheme.onSurface;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text('Accent colour'),
          const SizedBox(height: 8),
          Wrap(
            spacing: 10,
            runSpacing: 10,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              ChoiceChip(
                label: const Text('From cover art'),
                selected: now == null,
                onSelected: (_) => look.setAccent(null),
              ),
              for (final s in _swatches)
                Semantics(
                  button: true,
                  selected: now == s,
                  label: 'Accent ${_swatches.indexOf(s) + 1}',
                  child: InkWell(
                    customBorder: const CircleBorder(),
                    onTap: () => look.setAccent(s),
                    child: Padding(
                      padding: const EdgeInsets.all(6),
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          color: Color(s),
                          shape: BoxShape.circle,
                          border: now == s ? Border.all(color: edge, width: 3) : null,
                        ),
                        child: const SizedBox.square(dimension: 34),
                      ),
                    ),
                  ),
                ),
            ],
          ),
          Slider(
            value: hue,
            max: 360,
            activeColor: HSVColor.fromAHSV(1, hue, 0.65, 0.95).toColor(),
            semanticFormatterCallback: (v) => 'Hue ${v.round()}',
            onChanged: (h) =>
                look.setAccent(HSVColor.fromAHSV(1, h % 360, 0.65, 0.95).toColor().toARGB32()),
          ),
        ],
      ),
    );
  }
}
