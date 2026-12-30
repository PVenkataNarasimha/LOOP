import 'dart:async';

import 'package:flutter/scheduler.dart' show Ticker;
import 'package:material_ui/material_ui.dart';

import '../core/jam.dart';
import '../core/models.dart';
import '../core/player.dart';
import 'glass.dart';
import 'jam_page.dart';
import 'look.dart';
import 'search.dart';
import 'settings.dart';
import 'sleep.dart';
import 'visualizer.dart';

/// Floating pill player shown above the navigation bar.
class PillPlayer extends StatelessWidget {
  const PillPlayer({super.key});

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return ListenableBuilder(
      listenable: Listenable.merge([player.current, look]),
      builder: (context, _) {
        final t = player.current.value;
        if (t == null) return const SizedBox.shrink();
        final wide = look.bar == BarWidth.wide;
        return Padding(
          padding: EdgeInsets.fromLTRB(wide ? 0 : 12, 0, wide ? 0 : 12, 8),
          child: GestureDetector(
            onTap: () => openNowPlaying(context),
            onVerticalDragEnd: (d) {
              if ((d.primaryVelocity ?? 0) < -200) openNowPlaying(context);
            },
            onHorizontalDragEnd: (d) {
              final v = d.primaryVelocity ?? 0;
              if (v < -300) player.skipToNext();
              if (v > 300) player.skipToPrevious();
            },
            child: GlassBox(
              radius: 34,
              child: Material(
                type: MaterialType.transparency,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(8, 8, 8, 6),
                      child: Row(
                        children: [
                          Cover(t.art, size: 46, radius: 23),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  t.title,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(fontWeight: FontWeight.w700),
                                ),
                                ValueListenableBuilder(
                                  valueListenable: player.error,
                                  builder: (_, e, _) => Text(
                                    e ?? t.artist,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontSize: 12.5,
                                      color: e == null ? scheme.onSurfaceVariant : scheme.error,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                          const PlayButton(size: 42),
                          if (look.on('next'))
                            IconButton(
                              tooltip: 'Next',
                              icon: const Icon(Icons.skip_next_rounded),
                              onPressed: player.skipToNext,
                            ),
                        ],
                      ),
                    ),
                    if (look.on('progress'))
                      StreamBuilder(
                        stream: player.positionEvery(look.progressPeriod),
                        builder: (_, _) {
                          final total = player.duration.inMilliseconds;
                          return Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 30),
                            child: LinearProgressIndicator(
                              minHeight: 2.5,
                              borderRadius: BorderRadius.circular(2),
                              value: total == 0
                                  ? 0
                                  : (player.position.inMilliseconds / total).clamp(0, 1).toDouble(),
                              backgroundColor: Colors.transparent,
                            ),
                          );
                        },
                      ),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

/// Plays this song on the connected PC (shown only while a PC is
/// connected). The PC starts first; this phone stops once it plays there.
class _PlayOnPc extends StatelessWidget {
  const _PlayOnPc();

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: pcLink,
      builder: (context, _) {
        final pc = pcLink.connected;
        if (pc == null || pcLink.pcNow != null) return const SizedBox.shrink();
        return IconButton(
          tooltip: 'Play on ${pc.name}',
          icon: Icon(Icons.laptop_rounded, color: Theme.of(context).colorScheme.onSurfaceVariant),
          onPressed: () {
            pcLink.sendToPc();
            ScaffoldMessenger.of(context)
              ..hideCurrentSnackBar()
              ..showSnackBar(SnackBar(content: Text('Starting on ${pc.name}…')));
          },
        );
      },
    );
  }
}

class PlayButton extends StatelessWidget {
  const PlayButton({super.key, required this.size});
  final double size;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return ListenableBuilder(
      listenable: player.resolving,
      builder: (_, _) => StreamBuilder(
        stream: player.playing,
        initialData: player.isPlaying,
        builder: (_, s) {
          final on = s.data ?? false;
          return SizedBox.square(
            dimension: size,
            child: player.resolving.value
                ? Padding(
                    padding: EdgeInsets.all(size * 0.2),
                    child: const CircularProgressIndicator(strokeWidth: 3),
                  )
                : IconButton.filled(
                    tooltip: on ? 'Pause' : 'Play',
                    padding: EdgeInsets.zero,
                    iconSize: size * 0.56,
                    style: IconButton.styleFrom(
                      backgroundColor: scheme.primary,
                      foregroundColor: scheme.onPrimary,
                    ),
                    icon: Icon(on ? Icons.pause_rounded : Icons.play_arrow_rounded),
                    onPressed: on ? player.pause : player.play,
                  ),
          );
        },
      ),
    );
  }
}

void openNowPlaying(BuildContext context) => Navigator.of(context, rootNavigator: true).push(
  PageRouteBuilder<void>(
    transitionDuration: const Duration(milliseconds: 380),
    reverseTransitionDuration: const Duration(milliseconds: 280),
    pageBuilder: (_, _, _) => const NowPlaying(),
    transitionsBuilder: (_, a, _, child) => SlideTransition(
      position: Tween(
        begin: const Offset(0, 1),
        end: Offset.zero,
      ).animate(CurvedAnimation(parent: a, curve: Curves.easeOutCubic)),
      child: child,
    ),
  ),
);

class NowPlaying extends StatefulWidget {
  const NowPlaying({super.key});
  @override
  State<NowPlaying> createState() => _NowPlayingState();
}

class _NowPlayingState extends State<NowPlaying> {
  bool _lyrics = false;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Stack(
        children: [
          const Positioned.fill(child: ArtBackdrop(offset: -0.21)),
          SafeArea(
            child: ListenableBuilder(
              listenable: Listenable.merge([player.current, look]),
              builder: (context, _) {
                final t = player.current.value;
                if (t == null) return const SizedBox.shrink();
                final size = MediaQuery.sizeOf(context);
                if (size.width > size.height) {
                  return Row(
                    children: [
                      Expanded(child: _stage(t)),
                      Expanded(
                        child: Column(
                          children: [
                            _topBar(t),
                            if (look.on('visualizer') && look.visualizerAllowed) _bars,
                            Expanded(
                              child: Center(child: SingleChildScrollView(child: _panel(t))),
                            ),
                          ],
                        ),
                      ),
                    ],
                  );
                }
                return Column(
                  children: [
                    _topBar(t),
                    Expanded(child: _stage(t)),
                    if (look.on('visualizer') && look.visualizerAllowed && !_lyrics) _bars,
                    _panel(t),
                  ],
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  static const _bars = Padding(
    padding: EdgeInsets.symmetric(horizontal: 28),
    child: SpectrumBars(height: 48),
  );

  Widget _topBar(Track t) => GestureDetector(
    behavior: HitTestBehavior.opaque,
    onVerticalDragEnd: (d) {
      if ((d.primaryVelocity ?? 0) > 250) Navigator.maybePop(context);
    },
    child: Row(
      children: [
        IconButton(
          tooltip: 'Close player',
          icon: const Icon(Icons.keyboard_arrow_down_rounded, size: 32),
          onPressed: () => Navigator.pop(context),
        ),
        Expanded(
          child: Text(
            t.isLocal ? 'On this phone' : plugins.nameOf(t.source),
            textAlign: TextAlign.center,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant, fontSize: 13),
          ),
        ),

        IconButton(
          tooltip: 'More options',
          icon: const Icon(Icons.more_horiz_rounded),
          onPressed: () => trackMenu(context, t),
        ),
      ],
    ),
  );

  Widget _stage(Track t) => AnimatedSwitcher(
    duration: const Duration(milliseconds: 260),
    child: _lyrics
        ? LyricsView(t, key: ValueKey('lyrics${t.id}'))
        : Center(
            key: const ValueKey('cover'),
            child: Padding(
              padding: const EdgeInsets.all(28),
              child: FractionallySizedBox(
                widthFactor: look.n('cover'),
                heightFactor: look.n('cover'),
                child: Center(
                  child: GestureDetector(
                    onTap: () => setState(() => _lyrics = true),
                    child: StreamBuilder(
                      stream: player.playing,
                      initialData: player.isPlaying,
                      builder: (_, s) => AnimatedScale(
                        scale: s.data == true ? 1 : 0.88,
                        duration: const Duration(milliseconds: 320),
                        curve: Curves.easeOutBack,
                        child: StageCover(t.art, playing: s.data == true),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
  );

  Widget _panel(Track t) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
      child: GlassBox(
        radius: 34,
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 10),
        child: Material(
          type: MaterialType.transparency,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          t.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontSize: 21, fontWeight: FontWeight.w800),
                        ),
                        ListenableBuilder(
                          listenable: Listenable.merge([player.error, player.playingFrom]),
                          builder: (_, _) {
                            final e = player.error.value;
                            return Text(
                              e ??
                                  [
                                    t.artist,
                                    if (t.album case final a? when a.isNotEmpty && a != t.title) a,
                                    // Where the sound comes from: a download or a stand-in source.
                                    if (player.playingFrom.value case final from?)
                                      from == 'Downloaded' ? 'Downloaded' : 'via $from',
                                  ].join('  ·  '),
                              maxLines: e == null ? 1 : 2,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: e == null ? scheme.onSurfaceVariant : scheme.error,
                              ),
                            );
                          },
                        ),
                      ],
                    ),
                  ),
                  const _PlayOnPc(),
                  DownloadButton(t, color: scheme.onSurfaceVariant),
                  ListenableBuilder(
                    listenable: library,
                    builder: (_, _) => IconButton(
                      tooltip: library.isLiked(t) ? 'Remove from liked' : 'Like',
                      icon: Icon(
                        library.isLiked(t) ? Icons.favorite_rounded : Icons.favorite_border_rounded,
                        color: scheme.primary,
                      ),
                      onPressed: () => library.toggleLike(t),
                    ),
                  ),
                ],
              ),
              _seekBar(scheme),
              _controls(scheme),
              const SizedBox(height: 6),
              _actions(),
            ],
          ),
        ),
      ),
    );
  }

  /// Kept apart from the screen's state, so dragging redraws only the bar.
  final _drag = ValueNotifier<double?>(null);

  @override
  void dispose() {
    _drag.dispose();
    super.dispose();
  }

  Widget _seekBar(ColorScheme scheme) => RepaintBoundary(
    child: ValueListenableBuilder(
      valueListenable: _drag,
      builder: (_, drag, _) => StreamBuilder(
        stream: player.positions,
        builder: (_, _) {
          final total = player.duration.inMilliseconds.toDouble();
          final at = (drag ?? player.position.inMilliseconds.toDouble())
              .clamp(0, total == 0 ? 1 : total)
              .toDouble();
          return Column(
            children: [
              Slider(
                value: at,
                max: total == 0 ? 1 : total,
                semanticFormatterCallback: (v) => clock(Duration(milliseconds: v.round())),
                onChanged: total == 0 ? null : (v) => _drag.value = v,
                onChangeEnd: (v) {
                  player.seek(Duration(milliseconds: v.round()));
                  _drag.value = null;
                },
              ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 8),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    for (final ms in [at, total])
                      Text(
                        clock(Duration(milliseconds: ms.round())),
                        style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
                      ),
                  ],
                ),
              ),
            ],
          );
        },
      ),
    ),
  );

  /// Previous, play and next lead; shuffle and repeat sit quietly at the edges.
  Widget _controls(ColorScheme scheme) => LayoutBuilder(
    builder: (context, box) {
      final w = box.maxWidth;
      final play = (w * 0.22).clamp(60.0, 80.0);
      final skip = (w * 0.11).clamp(32.0, 42.0);
      Widget quiet(String tip, IconData icon, bool on, VoidCallback tap) => IconButton(
        tooltip: tip,
        iconSize: 22,
        isSelected: on,
        // 48 dp keeps them easy to hit although they look small.
        constraints: const BoxConstraints.tightFor(width: 48, height: 48),
        icon: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, color: on ? scheme.primary : scheme.onSurfaceVariant),
            const SizedBox(height: 2),
            CircleAvatar(radius: 2, backgroundColor: on ? scheme.primary : Colors.transparent),
          ],
        ),
        onPressed: tap,
      );
      return ListenableBuilder(
        listenable: Listenable.merge([player.repeat, player.shuffled]),
        builder: (_, _) => Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            quiet(
              player.shuffled.value ? 'Shuffle on' : 'Shuffle off',
              Icons.shuffle_rounded,
              player.shuffled.value,
              player.toggleShuffle,
            ),
            IconButton(
              tooltip: 'Previous',
              iconSize: skip,
              icon: const Icon(Icons.skip_previous_rounded),
              onPressed: player.skipToPrevious,
            ),
            PlayButton(size: play),
            IconButton(
              tooltip: 'Next',
              iconSize: skip,
              icon: const Icon(Icons.skip_next_rounded),
              onPressed: player.skipToNext,
            ),
            quiet(
              'Repeat ${player.repeat.value.name}',
              player.repeat.value == Repeat.one ? Icons.repeat_one_rounded : Icons.repeat_rounded,
              player.repeat.value != Repeat.off,
              player.cycleRepeat,
            ),
          ],
        ),
      );
    },
  );

  /// Lyrics and queue, used often, plus everything else behind More.
  Widget _actions() => Row(
    children: [
      Expanded(
        child: ActionPill(
          icon: _lyrics ? Icons.album_rounded : Icons.lyrics_rounded,
          label: _lyrics ? 'Cover' : 'Lyrics',
          active: _lyrics,
          onTap: () => setState(() => _lyrics = !_lyrics),
        ),
      ),
      const SizedBox(width: 8),
      Expanded(
        child: ActionPill(
          icon: Icons.queue_music_rounded,
          label: 'Queue',
          onTap: () => showQueue(context),
        ),
      ),
      const SizedBox(width: 8),
      Expanded(
        child: ListenableBuilder(
          listenable: Listenable.merge([player.sleepAt, player.sleepAtEnd, jam]),
          builder: (context, _) => ActionPill(
            icon: Icons.more_horiz_rounded,
            label: 'More',
            // Shows that a sleep timer or LAN session is running in there.
            active: sleepOn || jam.role != JamRole.none,
            onTap: () => glassSheet<void>(context, const MoreActions()),
          ),
        ),
      ),
    ],
  );
}

/// A secondary action under the player controls.
class ActionPill extends StatelessWidget {
  const ActionPill({
    super.key,
    required this.icon,
    required this.label,
    required this.onTap,
    this.active = false,
  });
  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final bool active;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final color = active ? scheme.primary : scheme.onSurface;
    return Semantics(
      button: true,
      selected: active,
      child: Material(
        color: (active ? scheme.primary : scheme.onSurface).withValues(alpha: active ? 0.16 : 0.07),
        shape: const StadiumBorder(),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 44),
            child: LayoutBuilder(
              builder: (context, box) {
                final text = Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: color),
                );
                // On narrow phones the label goes under the icon instead of being cut.
                final narrow = box.maxWidth < 104 * MediaQuery.textScalerOf(context).scale(1);
                return Padding(
                  padding: EdgeInsets.symmetric(horizontal: 10, vertical: narrow ? 4 : 0),
                  child: narrow
                      ? Column(
                          mainAxisSize: MainAxisSize.min,
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Icon(icon, size: 19, color: color),
                            text,
                          ],
                        )
                      : Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Icon(icon, size: 19, color: color),
                            const SizedBox(width: 6),
                            Flexible(child: text),
                          ],
                        ),
                );
              },
            ),
          ),
        ),
      ),
    );
  }
}

/// Sleep timer, playback settings and LAN, opened from More on Now Playing.
class MoreActions extends StatelessWidget {
  const MoreActions({super.key});

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    void go(void Function(BuildContext) open) {
      final nav = Navigator.of(context);
      final host = nav.context;
      nav.pop();
      open(host);
    }

    return Material(
      type: MaterialType.transparency,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          SleepCountdown(
            builder: (context, left) => ListTile(
              leading: Icon(Icons.bedtime_rounded, color: sleepOn ? scheme.primary : null),
              title: const Text('Sleep timer'),
              subtitle: Text(
                left != null
                    ? 'Pauses in ${countdown(left)}'
                    : player.sleepAtEnd.value
                    ? 'Pauses when this song ends'
                    : 'Off',
              ),
              onTap: () => go(openSleep),
            ),
          ),
          ListTile(
            leading: const Icon(Icons.tune_rounded),
            title: const Text('Playback settings'),
            subtitle: const Text('Equalizer, music source'),
            onTap: () => go(
              (c) =>
                  Navigator.of(c)
                      .push(MaterialPageRoute<void>(builder: (_) => const PlaybackPage())),
            ),
          ),
          ListenableBuilder(
            listenable: jam,
            builder: (context, _) => ListTile(
              leading: Icon(
                Icons.groups_rounded,
                color: jam.role == JamRole.none ? null : scheme.primary,
              ),
              title: const Text('Listen together on LAN'),
              subtitle: Text(
                jam.role == JamRole.none ? 'Off' : '${jam.members.length} people listening',
              ),
              onTap: () => go(openJam),
            ),
          ),
        ],
      ),
    );
  }
}

void showQueue(BuildContext context) => glassSheet<void>(
  context,
  Column(
    mainAxisSize: MainAxisSize.min,
    children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 4, 12, 8),
        child: Row(
          children: [
            const Expanded(
              child: Text('Up next', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800)),
            ),
            FilledButton.tonalIcon(
              onPressed: () => openAddSongs(context),
              icon: const Icon(Icons.add_rounded),
              label: const Text('Add songs'),
            ),
          ],
        ),
      ),
      const QueueList(),
    ],
  ),
);

/// The current song and what follows, with who added each one on LAN.
class QueueList extends StatelessWidget {
  const QueueList({super.key});

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([player.tracks, player.current, jam]),
    builder: (context, _) {
      final list = player.tracks.value;
      final from = player.index < 0 ? 0 : player.index;
      return Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (var i = from; i < list.length; i++)
            SwipeSong(
              list[i],
              onLeft: i == player.index ? null : () => player.removeAt(i),
              leftIcon: Icons.delete_outline_rounded,
              leftLabel: 'Remove',
              leftRemoves: true,
              child: TrackTile(
                list[i],
                note: switch (jam.addedBy(list[i])) {
                  final name? => 'Added by $name',
                  null => null,
                },
                onTap: () => player.jumpTo(i),
                onRemove: i == player.index ? null : () => player.removeAt(i),
              ),
            ),
        ],
      );
    },
  );
}

class PanelButton extends StatelessWidget {
  const PanelButton({
    super.key,
    required this.icon,
    required this.label,
    required this.onTap,
    this.active = false,
  });
  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final bool active;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final color = active ? scheme.primary : scheme.onSurfaceVariant;
    return Expanded(
      child: Semantics(
        button: true,
        child: InkWell(
          borderRadius: BorderRadius.circular(16),
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 6),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(icon, color: color),
                const SizedBox(height: 2),
                FittedBox(
                  child: Text(label, style: TextStyle(fontSize: 12, color: color)),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Cover in the chosen shape; "spinning" turns like a record while playing.
class StageCover extends StatefulWidget {
  const StageCover(this.art, {super.key, required this.playing});
  final String? art;
  final bool playing;
  @override
  State<StageCover> createState() => _StageCoverState();
}

class _StageCoverState extends State<StageCover> with SingleTickerProviderStateMixin {
  late final _c = AnimationController(vsync: this, duration: const Duration(seconds: 14));

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final spin =
        look.cover == CoverShape.spinning &&
        look.spinningAllowed &&
        widget.playing &&
        !MediaQuery.disableAnimationsOf(context);
    if (spin && !_c.isAnimating) _c.repeat();
    if (!spin && _c.isAnimating) _c.stop();
    return switch (look.cover) {
      CoverShape.rounded => Cover(widget.art, radius: 28),
      CoverShape.square => Cover(widget.art, radius: 0),
      CoverShape.circle => Cover(widget.art, round: true),
      CoverShape.spinning => RotationTransition(turns: _c, child: Cover(widget.art, round: true)),
    };
  }
}

// ---- Lyrics ------------------------------------------------------------------

class LyricsView extends StatefulWidget {
  const LyricsView(this.track, {super.key, this.full = false});
  final Track track;

  /// True on the full-screen lyrics page.
  final bool full;
  @override
  State<LyricsView> createState() => _LyricsViewState();
}

class _LyricsViewState extends State<LyricsView> with SingleTickerProviderStateMixin {
  late Future<SongLyrics?> _future = plugins.lyrics(widget.track);
  final _scroll = ScrollController();
  List<GlobalKey> _keys = [];
  StreamSubscription<Duration>? _sub;
  SongLyrics? _song;
  int _active = -1;
  int _ms = 0;

  /// The song position for word highlighting: only the line being sung listens.
  final _now = ValueNotifier<int>(0);
  DateTime _touched = DateTime(0);

  /// Between position updates the sung word keeps filling smoothly: the
  /// last known position plus the time since. Runs only while a line with
  /// word timing is sung, the song plays and animations are on.
  late final Ticker _ticker = createTicker(_frame);
  final _since = Stopwatch();
  int _base = 0;

  @override
  void initState() {
    super.initState();
    _sub = player.positions.listen(_tick);
  }

  void _frame(Duration _) {
    // Paused: nothing moves until the next position update starts it again.
    if (!player.isPlaying) return _ticker.stop();
    _now.value = _base + _since.elapsedMilliseconds;
  }

  /// Starts or stops the ticker for the line being sung now.
  void _smooth() {
    final song = _song;
    final words = song != null && _active >= 0 && song.lines[_active].words.isNotEmpty;
    final want =
        words &&
        player.isPlaying &&
        look.motion != Motion.off &&
        !MediaQuery.disableAnimationsOf(context);
    if (want && !_ticker.isActive) _ticker.start();
    if (!want && _ticker.isActive) _ticker.stop();
  }

  @override
  void dispose() {
    _ticker.dispose();
    _sub?.cancel();
    _scroll.dispose();
    _now.dispose();
    super.dispose();
  }

  void _tick(Duration p) {
    final song = _song;
    if (song == null || !song.synced || !mounted) return;
    _ms = p.inMilliseconds + _offset;
    final i = activeLine(song.lines, _ms + 150);
    final changed = i != _active;
    _base = _ms;
    _since
      ..reset()
      ..start();
    _now.value = _ms;
    if (changed) setState(() => _active = i);
    if (changed) _follow();
    _smooth();
  }

  void _follow() {
    if (_active < 0 || DateTime.now().difference(_touched).inSeconds < 3) return;
    final c = _keys[_active].currentContext;
    if (c == null) return;
    final calm = MediaQuery.disableAnimationsOf(context);
    Scrollable.ensureVisible(
      c,
      alignment: 0.38,
      duration: calm ? Duration.zero : const Duration(milliseconds: 620),
      curve: Curves.easeOutQuint,
    );
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder(
      future: _future,
      builder: (context, s) {
        if (s.connectionState != ConnectionState.done) {
          return const Center(child: CircularProgressIndicator());
        }
        final song = s.data;
        if (s.hasError) {
          return _note('Could not load lyrics', retry: true);
        }
        if (song == null) {
          return _note(
            plugins.ofType('lyrics-provider').isEmpty
                ? 'Install a lyrics plugin to see lyrics'
                : 'No lyrics found for this song',
          );
        }
        if (song.instrumental) return _note('Instrumental');
        if (!song.synced) {
          final plain = song.plain ?? '';
          if (plain.trim().isEmpty) return _note('No lyrics found for this song');
          return SingleChildScrollView(
            padding: const EdgeInsets.all(28),
            child: Text(
              plain,
              style: const TextStyle(fontSize: 20, height: 1.6, fontWeight: FontWeight.w600),
            ),
          );
        }
        if (_song != song) {
          _song = song;
          _keys = List.generate(song.lines.length, (_) => GlobalKey());
        }
        final lines = ShaderMask(
          blendMode: BlendMode.dstIn,
          shaderCallback: (r) => const LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [Colors.transparent, Colors.black, Colors.black, Colors.transparent],
            stops: [0, 0.12, 0.86, 1],
          ).createShader(r),
          child: Listener(
            onPointerMove: (_) => _touched = DateTime.now(),
            child: LayoutBuilder(
              builder: (_, box) => SingleChildScrollView(
                controller: _scroll,
                padding: EdgeInsets.symmetric(horizontal: 26, vertical: box.maxHeight * 0.4),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [for (var i = 0; i < song.lines.length; i++) _line(song.lines[i], i)],
                ),
              ),
            ),
          ),
        );
        return Stack(
          children: [
            Positioned.fill(child: lines),
            Positioned(right: 8, bottom: 4, child: _syncBar()),
          ],
        );
      },
    );
  }

  int get _offset => library.lyricOffset(widget.track.id);

  void _nudge(int ms) {
    library.setLyricOffset(widget.track.id, ms == 0 ? 0 : _offset + ms);
    _touched = DateTime(0);
    _tick(player.position);
    setState(() {});
  }

  /// Moves the lyrics earlier or later when they are out of step with the song.
  Widget _syncBar() {
    final scheme = Theme.of(context).colorScheme;
    final off = _offset;
    final label = off == 0
        ? 'In sync'
        : '${off > 0 ? 'Earlier' : 'Later'} ${(off.abs() / 1000).toStringAsFixed(2)}s';
    return Material(
      color: scheme.surface.withValues(alpha: 0.55),
      shape: const StadiumBorder(),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          IconButton(
            tooltip: 'Lyrics later',
            visualDensity: VisualDensity.compact,
            icon: const Icon(Icons.remove_rounded),
            onPressed: () => _nudge(-250),
          ),
          GestureDetector(
            onTap: off == 0 ? null : () => _nudge(0),
            child: Text(label, style: const TextStyle(fontSize: 12)),
          ),
          IconButton(
            tooltip: 'Lyrics earlier',
            visualDensity: VisualDensity.compact,
            icon: const Icon(Icons.add_rounded),
            onPressed: () => _nudge(250),
          ),
          if (!widget.full)
            IconButton(
              tooltip: 'Full screen',
              visualDensity: VisualDensity.compact,
              icon: const Icon(Icons.fullscreen_rounded),
              onPressed: () =>
                  Navigator.of(context)
                      .push(MaterialPageRoute<void>(builder: (_) => const FullLyrics())),
            ),
        ],
      ),
    );
  }

  Widget _note(String text, {bool retry = false}) => Center(
    child: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(text, style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w600)),
        if (retry)
          TextButton(
            onPressed: () => setState(() => _future = plugins.lyrics(widget.track)),
            child: const Text('Try again'),
          ),
      ],
    ),
  );

  /// One word of the line being sung: it fills from the dim colour to the
  /// accent over the time it is sung (from its own stamp to the next one),
  /// with a soft glow while it is being sung. Only real word stamps are used.
  TextSpan _word(LyricLine l, int k, int ms, TextStyle style, Color dim, Color accent) {
    final w = l.words[k];
    final lines = _song?.lines ?? const <LyricLine>[];
    final i = lines.indexOf(l);
    final next = k + 1 < l.words.length
        ? l.words[k + 1].startMs
        : (i >= 0 && i + 1 < lines.length ? lines[i + 1].startMs : w.startMs + 900);
    final span = (next - w.startMs).clamp(120, 1500);
    final f = ((ms - w.startMs) / span).clamp(0.0, 1.0);
    final singing = f > 0 && f < 1;
    return TextSpan(
      text: w.text,
      style: style.copyWith(
        color: Color.lerp(dim, accent, Curves.easeOut.transform(f)),
        shadows: singing && look.motion != Motion.off
            ? [
                Shadow(
                  color: accent.withValues(alpha: 0.5 * (1 - (2 * f - 1).abs())),
                  blurRadius: 14,
                ),
              ]
            : null,
      ),
    );
  }

  Widget _line(LyricLine l, int i) {
    final scheme = Theme.of(context).colorScheme;
    final on = i == _active;
    final far = (i - _active).abs();
    final dim = scheme.onSurface.withValues(alpha: 0.45);
    final style = TextStyle(fontSize: look.n('lyrics'), height: 1.25, fontWeight: FontWeight.w800);
    final center = look.lyricsAlign == LyricsAlign.center;
    final align = center ? TextAlign.center : TextAlign.start;
    final text = l.text.isEmpty ? '♪' : l.text;
    return GestureDetector(
      key: _keys[i],
      behavior: HitTestBehavior.opaque,
      onTap: () {
        _touched = DateTime(0);
        player.seek(Duration(milliseconds: l.startMs));
      },
      child: AnimatedScale(
        alignment: center ? Alignment.center : Alignment.centerLeft,
        duration: const Duration(milliseconds: 380),
        curve: Curves.easeOutCubic,
        scale: on ? 1 : 0.93,
        child: AnimatedOpacity(
          duration: const Duration(milliseconds: 380),
          opacity: on || !look.on('dimLyrics') ? 1 : (far <= 2 ? 0.85 : 0.55),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 11),
            child: on && l.words.isNotEmpty
                ? ValueListenableBuilder(
                    valueListenable: _now,
                    builder: (_, ms, _) => Text.rich(
                      TextSpan(
                        children: [
                          for (var k = 0; k < l.words.length; k++)
                            _word(l, k, ms, style, dim, scheme.primary),
                        ],
                      ),
                      textAlign: align,
                    ),
                  )
                : AnimatedDefaultTextStyle(
                    duration: const Duration(milliseconds: 300),
                    style: DefaultTextStyle.of(context).style
                        .merge(style)
                        .copyWith(color: on ? scheme.primary : dim),
                    child: Text(text, textAlign: align),
                  ),
          ),
        ),
      ),
    );
  }
}

/// Lyrics filling the screen, following whatever song is playing.
class FullLyrics extends StatelessWidget {
  const FullLyrics({super.key});

  @override
  Widget build(BuildContext context) => Scaffold(
    body: Stack(
      children: [
        const Positioned.fill(child: ArtBackdrop()),
        SafeArea(
          child: ValueListenableBuilder(
            valueListenable: player.current,
            builder: (context, t, _) => Column(
              children: [
                Row(
                  children: [
                    IconButton(
                      tooltip: 'Close',
                      icon: const Icon(Icons.fullscreen_exit_rounded),
                      onPressed: () => Navigator.pop(context),
                    ),
                    Expanded(
                      child: Text(
                        t == null ? '' : '${t.title}  ·  ${t.artist}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontWeight: FontWeight.w700),
                      ),
                    ),
                    const PlayButton(size: 44),
                    const SizedBox(width: 8),
                  ],
                ),
                Expanded(
                  child: t == null
                      ? const SizedBox.shrink()
                      : LyricsView(t, key: ValueKey('full${t.id}'), full: true),
                ),
              ],
            ),
          ),
        ),
      ],
    ),
  );
}
