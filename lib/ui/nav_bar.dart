import 'package:material_ui/material_ui.dart';

import 'glass.dart';

/// Slim floating bar. Only the selected tab shows its name.
class LoopNavBar extends StatelessWidget {
  const LoopNavBar({super.key, required this.index, required this.onTap});
  final int index;
  final ValueChanged<int> onTap;

  static const height = 54.0;
  static const _tabs = [
    (Icons.home_rounded, 'Home'),
    (Icons.search_rounded, 'Search'),
    (Icons.library_music_rounded, 'Library'),
    (Icons.extension_rounded, 'Plugins'),
  ];

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return GlassBox(
      radius: height / 2,
      child: SizedBox(
        height: height,
        child: Material(
          type: MaterialType.transparency,
          child: Row(children: [
            for (final (i, (icon, label)) in _tabs.indexed)
              Expanded(
                flex: i == index ? 5 : 3,
                child: Semantics(
                  button: true,
                  selected: i == index,
                  label: label,
                  excludeSemantics: true,
                  onTap: () => onTap(i),
                  child: InkWell(
                    borderRadius: BorderRadius.circular(height / 2),
                    onTap: () => onTap(i),
                    child: Padding(
                      padding: const EdgeInsets.all(6),
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(height / 2),
                          color: i == index ? scheme.primary.withValues(alpha: 0.2) : null,
                        ),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 8),
                          child: FittedBox(
                            fit: BoxFit.scaleDown,
                            child: Row(mainAxisSize: MainAxisSize.min, children: [
                              Icon(icon,
                                  size: 24,
                                  color: i == index ? scheme.primary : scheme.onSurfaceVariant),
                              if (i == index) ...[
                                const SizedBox(width: 6),
                                Text(label,
                                    style: TextStyle(
                                        fontSize: 13.5,
                                        fontWeight: FontWeight.w700,
                                        color: scheme.primary)),
                              ],
                            ]),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
          ]),
        ),
      ),
    );
  }
}
