import 'dart:async';

import 'package:material_ui/material_ui.dart';

import 'glass.dart';

String countdown(Duration d) {
  final s = d.isNegative ? 0 : d.inSeconds;
  String two(int n) => n.toString().padLeft(2, '0');
  final h = s ~/ 3600;
  return h > 0 ? '$h:${two(s ~/ 60 % 60)}:${two(s % 60)}' : '${s ~/ 60}:${two(s % 60)}';
}

/// True while any sleep timer is set, timed or at the end of the song.
bool get sleepOn => player.sleepAt.value != null || player.sleepAtEnd.value;

/// Short text for a sleep button: the time left, "End of song" or [off].
String sleepLabel(Duration? left, String off) =>
    left != null ? countdown(left) : (player.sleepAtEnd.value ? 'End of song' : off);

void openSleep(BuildContext context) => glassSheet<void>(context, const SleepSheet());

/// Rebuilds every second while a sleep timer is running.
class SleepCountdown extends StatefulWidget {
  const SleepCountdown({super.key, required this.builder});

  /// Receives the time left, or null when the timer is off.
  final Widget Function(BuildContext, Duration?) builder;
  @override
  State<SleepCountdown> createState() => _SleepCountdownState();
}

class _SleepCountdownState extends State<SleepCountdown> {
  Timer? _tick;

  @override
  void initState() {
    super.initState();
    player.sleepAt.addListener(_sync);
    player.sleepAtEnd.addListener(_sync);
    _sync();
  }

  @override
  void dispose() {
    player.sleepAt.removeListener(_sync);
    player.sleepAtEnd.removeListener(_sync);
    _tick?.cancel();
    super.dispose();
  }

  void _sync() {
    _tick?.cancel();
    if (player.sleepAt.value != null) {
      _tick = Timer.periodic(const Duration(seconds: 1), (_) {
        if (mounted) setState(() {});
      });
    }
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) =>
      widget.builder(context, player.sleepAt.value?.difference(DateTime.now()));
}

class SleepSheet extends StatefulWidget {
  const SleepSheet({super.key});
  @override
  State<SleepSheet> createState() => _SleepSheetState();
}

class _SleepSheetState extends State<SleepSheet> {
  final _hours = FixedExtentScrollController();
  final _minutes = FixedExtentScrollController(initialItem: 30);
  final _seconds = FixedExtentScrollController();
  int _h = 0, _m = 30, _s = 0;

  @override
  void dispose() {
    _hours.dispose();
    _minutes.dispose();
    _seconds.dispose();
    super.dispose();
  }

  void _start(Duration d) {
    player.sleepFor(d);
    Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final chosen = Duration(hours: _h, minutes: _m, seconds: _s);
    final wheels = Row(
      children: [
        _wheel('Hours', 24, _hours, (v) => _h = v),
        _wheel('Minutes', 60, _minutes, (v) => _m = v),
        _wheel('Seconds', 60, _seconds, (v) => _s = v),
      ],
    );
    final actions = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          width: double.infinity,
          child: FilledButton(
            onPressed: chosen == Duration.zero ? null : () => _start(chosen),
            child: Text('Start ${countdown(chosen)}'),
          ),
        ),
        Wrap(
          spacing: 8,
          children: [
            for (final (label, min) in [('15 min', 15), ('30 min', 30), ('1 hour', 60)])
              ActionChip(
                label: Text(label),
                onPressed: () => _start(Duration(minutes: min)),
              ),
            ActionChip(
              avatar: const Icon(Icons.music_note_rounded, size: 18),
              label: const Text('End of song'),
              onPressed: () {
                player.sleepAfterSong();
                Navigator.pop(context);
              },
            ),
            ListenableBuilder(
              listenable: Listenable.merge([player.sleepAt, player.sleepAtEnd]),
              builder: (_, _) => !sleepOn
                  ? const SizedBox.shrink()
                  : ActionChip(
                      avatar: const Icon(Icons.close_rounded, size: 18),
                      label: const Text('Turn off'),
                      onPressed: () => _start(Duration.zero),
                    ),
            ),
          ],
        ),
      ],
    );
    final short = MediaQuery.sizeOf(context).height < 500;
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 4, 20, 8),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text('Sleep timer', style: TextStyle(fontSize: 24, fontWeight: FontWeight.w900)),
          SleepCountdown(
            builder: (_, left) => Text(
              left != null
                  ? 'Pauses in ${countdown(left)}'
                  : player.sleepAtEnd.value
                  ? 'Pauses when this song ends'
                  : 'Music pauses when the time is up.',
              style: TextStyle(color: sleepOn ? scheme.primary : scheme.onSurfaceVariant),
            ),
          ),
          const SizedBox(height: 8),
          if (short)
            Row(
              children: [
                Expanded(child: wheels),
                const SizedBox(width: 20),
                Expanded(child: actions),
              ],
            )
          else ...[
            wheels,
            const SizedBox(height: 12),
            actions,
          ],
        ],
      ),
    );
  }

  Widget _wheel(
    String label,
    int count,
    FixedExtentScrollController controller,
    void Function(int) set,
  ) {
    final scheme = Theme.of(context).colorScheme;
    return Expanded(
      child: Column(
        children: [
          Text(label, style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant)),
          SizedBox(
            height: 140,
            child: Stack(
              alignment: Alignment.center,
              children: [
                Container(
                  height: 44,
                  margin: const EdgeInsets.symmetric(horizontal: 6),
                  decoration: BoxDecoration(
                    color: scheme.primary.withValues(alpha: 0.18),
                    borderRadius: BorderRadius.circular(14),
                  ),
                ),
                ListWheelScrollView.useDelegate(
                  controller: controller,
                  itemExtent: 44,
                  diameterRatio: 1.6,
                  physics: const FixedExtentScrollPhysics(),
                  onSelectedItemChanged: (i) => setState(() => set(i)),
                  childDelegate: ListWheelChildBuilderDelegate(
                    childCount: count,
                    builder: (_, i) => Center(
                      child: FittedBox(
                        child: Text(
                          i.toString().padLeft(2, '0'),
                          style: const TextStyle(fontSize: 24, fontWeight: FontWeight.w700),
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
