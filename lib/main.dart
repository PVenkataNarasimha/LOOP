import 'package:audio_service/audio_service.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'core/diagnostics.dart';
import 'core/equalizer.dart';
import 'core/jam.dart';
import 'core/library.dart';
import 'core/player.dart';
import 'core/plugins.dart';
import 'ui/glass.dart';
import 'ui/home.dart';
import 'ui/logo.dart';
import 'ui/look.dart';
import 'ui/nav_bar.dart';
import 'ui/now_playing.dart';
import 'ui/plugins_page.dart';
import 'ui/screens.dart';
import 'ui/search.dart';
import 'ui/settings.dart';

final _launch = Stopwatch()..start();

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
  runApp(LoopSplash(app: _boot()));
}

/// Starts everything while the splash writes the logo.
Future<Widget> _boot() async {
  plugins = PluginManager();
  library = Library();
  await Future.wait([look.init(), library.init()]);
  look.applyImageCache();
  player = await AudioService.init(
    builder: () => LoopPlayer(plugins, library),
    config: const AudioServiceConfig(
      androidNotificationChannelId: 'dev.looplayer.loop.audio',
      androidNotificationChannelName: 'Music playback',
      androidNotificationOngoing: true,
    ),
  );
  await player.setup();
  equalizer = EqualizerSettings(player.equalizer);
  await equalizer.init();
  jam = Jam(player);
  player.leaveLan = jam.leave;
  player.current.addListener(() => updateAccent(player.current.value?.art));
  String? startupError;
  try {
    // Only the list of plugins is read now; loading them waits until LOOP shows.
    await plugins.prepare();
  } catch (e) {
    startupError = 'Plugins could not start: $e';
  }
  if (look.perfUnset) await _suggestPerf();
  WidgetsBinding.instance.addPostFrameCallback((_) {
    perfStats.startup = _launch.elapsed;
    if (startupError == null) {
      plugins.loadAll().catchError((Object e) => player.say('Plugins could not start: $e'));
    }
    updater.check();
  });
  return LoopApp(startupError: startupError);
}

/// Picks a performance mode for this phone the first time LOOP runs it.
Future<void> _suggestPerf() async {
  try {
    final d = await const MethodChannel('loop/power').invokeMapMethod<String, Object>('device');
    if (d == null) return;
    final mode = suggestPerf(
      lowRam: d['lowRam'] == true,
      totalMb: d['totalMb'] as int? ?? 0,
      cores: d['cores'] as int? ?? 0,
    );
    look.setPerf(mode);
    if (mode != PerfMode.high) {
      WidgetsBinding.instance.addPostFrameCallback(
        (_) =>
            player.say('${mode.label} mode suits this phone. Change it in Settings, Performance.'),
      );
    }
  } catch (e) {
    debugPrint('LOOP: could not read the phone details: $e');
  }
}

class LoopApp extends StatelessWidget {
  const LoopApp({super.key, this.startupError});
  final String? startupError;

  Color get _seed => look.accent == null ? artAccent : Color(look.accent!);

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([look, accentSeed]),
    builder: (context, _) => MaterialApp(
      title: 'LOOP',
      debugShowCheckedModeBanner: false,
      themeMode: look.mode,
      theme: loopTheme(Brightness.light, _seed),
      darkTheme: loopTheme(Brightness.dark, _seed),
      builder: (context, child) {
        final mq = MediaQuery.of(context);
        return MediaQuery(
          data: mq.copyWith(
            textScaler: TextScaler.linear(mq.textScaler.scale(1) * look.n('text')),
            disableAnimations: mq.disableAnimations || look.motion == Motion.off,
          ),
          child: child!,
        );
      },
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
  int _tab = look.n('start').round().clamp(0, 3);
  final _content = GlobalKey();
  final _keys = List.generate(4, (_) => GlobalKey<NavigatorState>());

  void _notice() {
    if (mounted) toast(context, player.notice.value.$2);
  }

  @override
  void dispose() {
    player.notice.removeListener(_notice);
    super.dispose();
  }

  @override
  void initState() {
    super.initState();
    player.notice.addListener(_notice);
    // A message sent while LOOP was starting is shown once the screen is here.
    if (player.notice.value.$1 > 0) WidgetsBinding.instance.addPostFrameCallback((_) => _notice());
    if (widget.startupError != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) => toast(context, widget.startupError!));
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
    final size = MediaQuery.sizeOf(context);
    final wide = size.width > size.height;
    final pages = <Widget>[
      HomeScreen(openPlugins: _openPlugins),
      const SearchScreen(),
      const LibraryScreen(),
      const SettingsScreen(),
    ];
    // The key keeps every tab's place when the phone is rotated.
    final content = KeyedSubtree(
      key: _content,
      child: IndexedStack(
        index: _tab,
        children: [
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
        ],
      ),
    );
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (popped, _) {
        if (!popped) _back();
      },
      child: AnnotatedRegion(
        value: (dark ? SystemUiOverlayStyle.light : SystemUiOverlayStyle.dark).copyWith(
          systemNavigationBarColor: Colors.transparent,
        ),
        child: Scaffold(
          extendBody: true,
          resizeToAvoidBottomInset: false,
          body: ListenableBuilder(
            listenable: look,
            builder: (context, _) => Stack(
              children: [
                const Positioned.fill(child: ArtBackdrop()),
                Positioned.fill(child: wide ? _landscape(content) : _portrait(content)),
              ],
            ),
          ),
        ),
      ),
    );
  }

  void _openPlugins() {
    setState(() => _tab = 3);
    final nav = _keys[3].currentState;
    nav?.popUntil((r) => r.isFirst);
    nav?.push(MaterialPageRoute<void>(builder: (_) => const PluginsPage()));
  }

  void _select(int i) {
    if (i == _tab) _keys[i].currentState?.popUntil((r) => r.isFirst);
    setState(() => _tab = i);
  }

  Widget _portrait(Widget content) {
    final surface = Theme.of(context).colorScheme.surface;
    return Stack(
      children: [
        Positioned.fill(child: content),
        Positioned(
          left: 0,
          right: 0,
          bottom: 0,
          child: DecoratedBox(
            decoration: BoxDecoration(
              gradient: !look.on('fade')
                  ? null
                  : LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [surface.withValues(alpha: 0), surface.withValues(alpha: 0.92)],
                    ),
            ),
            child: SafeArea(
              top: false,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const PillPlayer(),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
                    child: LoopNavBar(index: _tab, onTap: _select),
                  ),
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _landscape(Widget content) => Row(
    children: [
      SafeArea(
        right: false,
        child: Padding(
          padding: const EdgeInsets.all(10),
          child: SizedBox(
            width: LoopNavRail.width,
            height: double.infinity,
            child: LoopNavRail(index: _tab, onTap: _select),
          ),
        ),
      ),
      Expanded(
        child: MediaQuery.removePadding(
          context: context,
          removeLeft: true,
          child: Stack(
            children: [
              Positioned.fill(child: content),
              Positioned(
                left: 0,
                right: 0,
                bottom: 0,
                child: SafeArea(
                  top: false,
                  child: Center(
                    heightFactor: 1,
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 620),
                      child: const PillPlayer(),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    ],
  );
}
