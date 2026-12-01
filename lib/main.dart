import 'package:audio_service/audio_service.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'core/library.dart';
import 'core/player.dart';
import 'core/plugins.dart';
import 'ui/glass.dart';
import 'ui/nav_bar.dart';
import 'ui/now_playing.dart';
import 'ui/screens.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
  plugins = PluginManager();
  library = Library();
  await Future.wait([look.init(), library.init()]);
  player = await AudioService.init(
    builder: () => LoopPlayer(plugins, library),
    config: const AudioServiceConfig(
      androidNotificationChannelId: 'dev.looplayer.loop.audio',
      androidNotificationChannelName: 'Music playback',
      androidNotificationOngoing: true,
    ),
  );
  await player.setup();
  player.current.addListener(() => updateAccent(player.current.value?.art));
  String? startupError;
  try {
    await plugins.init();
  } catch (e) {
    startupError = 'Plugins could not start: $e';
  }
  updater.check();
  runApp(LoopApp(startupError: startupError));
}

class LoopApp extends StatelessWidget {
  const LoopApp({super.key, this.startupError});
  final String? startupError;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: Listenable.merge([look, accentSeed]),
        builder: (context, _) => MaterialApp(
          title: 'LOOP',
          debugShowCheckedModeBanner: false,
          themeMode: look.mode,
          theme: loopTheme(Brightness.light, accentSeed.value),
          darkTheme: loopTheme(Brightness.dark, accentSeed.value),
          home: Shell(startupError: startupError),
        ),
      );
}

class Shell extends StatefulWidget {
  const Shell({super.key, this.startupError});
  final String? startupError;
  @override
  State<Shell> createState() => _ShellState();
}

class _ShellState extends State<Shell> {
  int _tab = 0;
  final _keys = List.generate(4, (_) => GlobalKey<NavigatorState>());

  @override
  void initState() {
    super.initState();
    if (widget.startupError != null) {
      WidgetsBinding.instance
          .addPostFrameCallback((_) => toast(context, widget.startupError!));
    }
  }

  Future<void> _back() async {
    if (await _keys[_tab].currentState?.maybePop() ?? false) return;
    if (_tab != 0) {
      setState(() => _tab = 0);
    } else {
      await SystemNavigator.pop();
    }
  }

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final pages = <Widget>[
      HomeScreen(openPlugins: () => setState(() => _tab = 3)),
      const SearchScreen(),
      const LibraryScreen(),
      const SettingsScreen(),
    ];
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (popped, _) {
        if (!popped) _back();
      },
      child: AnnotatedRegion(
        value: (dark ? SystemUiOverlayStyle.light : SystemUiOverlayStyle.dark)
            .copyWith(systemNavigationBarColor: Colors.transparent),
        child: Scaffold(
          extendBody: true,
          resizeToAvoidBottomInset: false,
          body: Stack(children: [
            const Positioned.fill(child: ArtBackdrop(strength: 0.66)),
            IndexedStack(index: _tab, children: [
              for (final (i, page) in pages.indexed)
                HeroControllerScope.none(
                  child: Navigator(
                    key: _keys[i],
                    onGenerateRoute: (_) => MaterialPageRoute<void>(
                      builder: (_) => Material(
                        type: MaterialType.transparency,
                        child: SafeArea(bottom: false, child: page),
                      ),
                    ),
                  ),
                ),
            ]),
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              child: DecoratedBox(
                // Fades the list out so text does not show below the bar.
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [
                      Theme.of(context).colorScheme.surface.withValues(alpha: 0),
                      Theme.of(context).colorScheme.surface.withValues(alpha: 0.92),
                    ],
                  ),
                ),
                child: SafeArea(
                  top: false,
                  child: Column(mainAxisSize: MainAxisSize.min, children: [
                    const PillPlayer(),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(20, 0, 20, 6),
                      child: LoopNavBar(
                        index: _tab,
                        onTap: (i) {
                          if (i == _tab) _keys[i].currentState?.popUntil((r) => r.isFirst);
                          setState(() => _tab = i);
                        },
                      ),
                    ),
                  ]),
                ),
              ),
            ),
          ]),
        ),
      ),
    );
  }
}
