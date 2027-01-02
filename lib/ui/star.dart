import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'glass.dart';

const repoUrl = 'https://github.com/PVenkataNarasimha/LOOP';

/// Songs played before LOOP asks for a star, and before it asks once more.
const starAfter = 30, starAgainAfter = 100;

int get _played => library.plays.values.fold(0, (n, p) => n + p.count);

/// True when enough songs were played and LOOP may still ask.
Future<bool> starDue() async {
  final next = (await SharedPreferences.getInstance()).getInt('star.next') ?? starAfter;
  return next >= 0 && _played >= next;
}

/// Asks for a star on GitHub: twice at most, and never after the first yes.
Future<void> askForStar(BuildContext context) async {
  final prefs = await SharedPreferences.getInstance();
  // Saved before asking, so closing LOOP now counts as "Maybe later".
  final second = prefs.containsKey('star.next');
  await prefs.setInt('star.next', second ? -1 : _played + starAgainAfter);
  if (!context.mounted) return;
  final yes = await glassSheet<bool>(context, const StarSheet());
  if (yes == true && context.mounted) await openRepo(context);
}

/// Opens LOOP's page on GitHub, or copies its link when nothing can open it.
Future<void> openRepo(BuildContext context) async {
  (await SharedPreferences.getInstance()).setInt('star.next', -1);
  var opened = false;
  try {
    opened =
        await const MethodChannel('loop/power').invokeMethod<bool>('openUrl', repoUrl) ?? false;
  } catch (e) {
    debugPrint('LOOP: could not open the link: $e');
  }
  if (opened) return;
  await Clipboard.setData(const ClipboardData(text: repoUrl));
  if (context.mounted) toast(context, 'No browser found. The link was copied.');
}

class StarSheet extends StatelessWidget {
  const StarSheet({super.key});

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 16, 24, 12),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.star_rounded, size: 56, color: scheme.primary),
          const SizedBox(height: 8),
          const Text(
            'Enjoying LOOP?',
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 22, fontWeight: FontWeight.w900),
          ),
          const SizedBox(height: 8),
          Text(
            'A star on GitHub helps other people find it. '
            'It is free; you only need a GitHub account.',
            textAlign: TextAlign.center,
            style: TextStyle(color: scheme.onSurfaceVariant),
          ),
          const SizedBox(height: 20),
          SizedBox(
            width: double.infinity,
            child: FilledButton.icon(
              onPressed: () => Navigator.pop(context, true),
              icon: const Icon(Icons.star_rounded),
              label: const Text('Star on GitHub'),
            ),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Maybe later'),
          ),
        ],
      ),
    );
  }
}
