import 'package:material_ui/material_ui.dart';

import 'glass.dart';
import 'look.dart';

const _tabs = [
  (Icons.home_rounded, 'Home'),
  (Icons.search_rounded, 'Search'),
  (Icons.library_music_rounded, 'Library'),
  (Icons.settings_rounded, 'Settings'),
];

NavigationDestinationLabelBehavior get _labels => switch (look.labels) {
  NavLabels.always => NavigationDestinationLabelBehavior.alwaysShow,
  NavLabels.selected => NavigationDestinationLabelBehavior.onlyShowSelected,
  NavLabels.never => NavigationDestinationLabelBehavior.alwaysHide,
};

/// Bottom bar for portrait.
class LoopNavBar extends StatelessWidget {
  const LoopNavBar({super.key, required this.index, required this.onTap});
  final int index;
  final ValueChanged<int> onTap;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: look,
    builder: (context, _) => GlassBox(
      radius: 34,
      // NavigationBar pads itself by the status bar height, which left a
      // gap above the icons. The shell already handles safe areas.
      child: MediaQuery.removePadding(
        context: context,
        removeTop: true,
        removeBottom: true,
        removeLeft: true,
        removeRight: true,
        child: NavigationBar(
          height: look.n('navHeight'),
          labelBehavior: _labels,
          backgroundColor: Colors.transparent,
          elevation: 0,
          selectedIndex: index,
          onDestinationSelected: onTap,
          destinations: [
            for (final (icon, label) in _tabs)
              NavigationDestination(icon: Icon(icon), label: label),
          ],
        ),
      ),
    ),
  );
}

/// Side bar for landscape.
class LoopNavRail extends StatelessWidget {
  const LoopNavRail({super.key, required this.index, required this.onTap});
  final int index;
  final ValueChanged<int> onTap;

  static const width = 84.0;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return ListenableBuilder(
      listenable: look,
      builder: (context, _) => GlassBox(
        radius: 30,
        child: Material(
          type: MaterialType.transparency,
          child: LayoutBuilder(
            builder: (context, box) => SingleChildScrollView(
              child: ConstrainedBox(
                constraints: BoxConstraints(minHeight: box.maxHeight, minWidth: width),
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                  children: [
                    for (final (i, (icon, label)) in _tabs.indexed)
                      Semantics(
                        button: true,
                        selected: i == index,
                        label: label,
                        excludeSemantics: true,
                        onTap: () => onTap(i),
                        child: InkWell(
                          borderRadius: BorderRadius.circular(22),
                          onTap: () => onTap(i),
                          child: SizedBox(
                            width: width,
                            child: Padding(
                              padding: const EdgeInsets.symmetric(vertical: 8),
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  DecoratedBox(
                                    decoration: BoxDecoration(
                                      borderRadius: BorderRadius.circular(18),
                                      color: i == index
                                          ? scheme.primary.withValues(alpha: 0.22)
                                          : null,
                                    ),
                                    child: Padding(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 18,
                                        vertical: 5,
                                      ),
                                      child: Icon(
                                        icon,
                                        color: i == index
                                            ? scheme.primary
                                            : scheme.onSurfaceVariant,
                                      ),
                                    ),
                                  ),
                                  if (look.labels == NavLabels.always ||
                                      (look.labels == NavLabels.selected && i == index))
                                    FittedBox(
                                      child: Text(
                                        label,
                                        style: TextStyle(
                                          fontSize: 12,
                                          fontWeight: FontWeight.w600,
                                          color: i == index
                                              ? scheme.primary
                                              : scheme.onSurfaceVariant,
                                        ),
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
              ),
            ),
          ),
        ),
      ),
    );
  }
}
