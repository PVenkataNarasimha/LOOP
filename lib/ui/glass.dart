import 'dart:async';
import 'dart:io';
import 'dart:math';
import 'dart:ui' as ui;

import 'package:cached_network_image/cached_network_image.dart';
import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';

import '../core/downloads.dart';
import '../core/equalizer.dart';
import '../core/jam.dart';
import '../core/pc_link.dart';
import '../core/library.dart';
import '../core/models.dart';
import '../core/player.dart';
import '../core/plugins.dart';
import '../core/recommend.dart';
import '../core/smart.dart';
import '../core/updater.dart';
import 'look.dart';

// App-wide services, created once in main().
late final PluginManager plugins;
late final Library library;
late final LoopPlayer player;
late final Jam jam;
late final PcLink pcLink;
late final EqualizerSettings equalizer;
late final DownloadManager downloads;
late final SmartDownloads smart;
late final Recommender recommender;
final updater = Updater();
final look = Look();

// ---- Accent from cover art -------------------------------------------------

const fallbackAccent = Color(0xFF4FC3B0);
final accentSeed = ValueNotifier<Color>(fallbackAccent);

/// The album-art colour, unless colours from art are turned off.
Color get artAccent => look.on('artColors') ? accentSeed.value : fallbackAccent;

ImageProvider? artProvider(String? url) {
  if (url == null || url.isEmpty) return null;
  if (url.startsWith('http')) return CachedNetworkImageProvider(url);
  return FileImage(File(url));
}

Future<void> updateAccent(String? url) async {
  final provider = artProvider(url);
  if (provider == null) {
    accentSeed.value = fallbackAccent;
    return;
  }
  final done = Completer<ui.Image>();
  final stream = ResizeImage(provider, width: 32, height: 32).resolve(ImageConfiguration.empty);
  final listener = ImageStreamListener(
    (info, _) {
      if (!done.isCompleted) done.complete(info.image.clone());
      info.dispose();
    },
    onError: (e, _) {
      if (!done.isCompleted) done.completeError(e);
    },
  );
  stream.addListener(listener);
  try {
    final image = await done.future.timeout(const Duration(seconds: 12));
    final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
    image.dispose();
    if (data != null && player.current.value?.art == url) {
      accentSeed.value = dominant(data.buffer.asUint8List());
    }
  } catch (_) {
    accentSeed.value = fallbackAccent;
  } finally {
    stream.removeListener(listener);
  }
}

/// Picks the strongest colourful hue from RGBA pixels.
Color dominant(List<int> rgba) {
  final weight = List.filled(24, 0.0);
  final sums = List.generate(24, (_) => [0.0, 0.0, 0.0]);
  for (var i = 0; i + 3 < rgba.length; i += 4) {
    final hsl = HSLColor.fromColor(Color.fromARGB(255, rgba[i], rgba[i + 1], rgba[i + 2]));
    final w = hsl.saturation * (1 - (hsl.lightness - 0.5).abs() * 2);
    if (w < 0.08) continue;
    final bin = (hsl.hue / 15).floor() % 24;
    weight[bin] += w;
    for (var c = 0; c < 3; c++) {
      sums[bin][c] += rgba[i + c] * w;
    }
  }
  var best = 0;
  for (var i = 1; i < 24; i++) {
    if (weight[i] > weight[best]) best = i;
  }
  if (weight[best] < 1) return const Color(0xFFB8BCC6);
  int c(int k) => (sums[best][k] / weight[best]).round().clamp(0, 255);
  return Color.fromARGB(255, c(0), c(1), c(2));
}

double contrast(Color a, Color b) {
  final x = a.computeLuminance(), y = b.computeLuminance();
  return (max(x, y) + 0.05) / (min(x, y) + 0.05);
}

/// Shifts lightness until the accent is readable on [background].
Color readable(Color c, Color background) {
  var hsl = HSLColor.fromColor(c);
  final step = background.computeLuminance() < 0.4 ? 0.03 : -0.03;
  while (contrast(hsl.toColor(), background) < 4.5) {
    final next = hsl.lightness + step;
    if (next <= 0 || next >= 1) break;
    hsl = hsl.withLightness(next);
  }
  return hsl.toColor();
}

ThemeData loopTheme(Brightness b, Color seed) {
  final dark = b == Brightness.dark;
  final bg = dark && look.on('black')
      ? Colors.black
      : dark
      ? const Color(0xFF0B0D12)
      : const Color(0xFFF1F3F7);
  final accent = readable(seed, bg);
  final scheme = ColorScheme.fromSeed(seedColor: seed, brightness: b).copyWith(
    primary: accent,
    onPrimary: contrast(Colors.black, accent) > 4.5 ? Colors.black : Colors.white,
    surface: bg,
    onSurface: dark ? const Color(0xFFF5F6FA) : const Color(0xFF12141A),
    onSurfaceVariant: dark ? const Color(0xFFB3B8C6) : const Color(0xFF4A5060),
  );
  return ThemeData(
    colorScheme: scheme,
    brightness: b,
    fontFamily: look.fontFamily,
    scaffoldBackgroundColor: Colors.transparent,
    // The sparkle ripple runs a shader; the plain one is enough when saving effort.
    splashFactory: look.motion == Motion.full ? InkSparkle.splashFactory : InkRipple.splashFactory,
    pageTransitionsTheme: look.motion == Motion.off
        ? const PageTransitionsTheme(builders: {TargetPlatform.android: _NoTransition()})
        : null,
  );
}

class _NoTransition extends PageTransitionsBuilder {
  const _NoTransition();
  @override
  Widget buildTransitions<T>(
    PageRoute<T> route,
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) => child;
}

// ---- Glass -----------------------------------------------------------------

class GlassBox extends StatelessWidget {
  const GlassBox({
    super.key,
    required this.child,
    this.radius = 24,
    this.padding = EdgeInsets.zero,
  });
  final Widget child;
  final double radius;
  final EdgeInsets padding;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: look,
      builder: (context, _) {
        final dark = Theme.of(context).brightness == Brightness.dark;
        final solid = look.glass == Glass.solid || MediaQuery.highContrastOf(context);
        final r = BorderRadius.circular(radius * look.n('corner'));
        double tint(double v) => (v + look.n('tint')).clamp(0.05, 1.0).toDouble();
        final base = dark ? const Color(0xFF1A1E28) : Colors.white;
        final body = DecoratedBox(
          decoration: BoxDecoration(
            borderRadius: r,
            color: solid
                ? base
                : base.withValues(alpha: tint(look.glass == Glass.clear ? 0.42 : 0.62)),
            border: Border.all(
              color: (dark ? Colors.white : Colors.black).withValues(alpha: solid ? 0.2 : 0.10),
            ),
            gradient: solid
                ? null
                : LinearGradient(
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                    colors: [
                      Color.alphaBlend(
                        Colors.white.withValues(alpha: dark ? 0.10 : 0.5),
                        base,
                      ).withValues(alpha: tint(look.glass == Glass.clear ? 0.44 : 0.66)),
                      base.withValues(alpha: tint(look.glass == Glass.clear ? 0.34 : 0.56)),
                    ],
                  ),
          ),
          child: Padding(padding: padding, child: child),
        );
        if (solid) return ClipRRect(borderRadius: r, child: body);
        // Blur is redone every frame that anything behind it changes, so it is
        // the most expensive effect on slower phones; profiles scale it down.
        final sigma = (look.glass == Glass.clear ? 8.0 : 24.0) * look.n('blur') * look.blurScale;
        if (sigma < 0.5) return ClipRRect(borderRadius: r, child: body);
        final filter = ui.ImageFilter.blur(sigmaX: sigma, sigmaY: sigma);
        // Inside a [BackdropGroup] (each screen has one) every card shares one
        // capture and one blur pass, instead of a full blur per card per frame.
        return ClipRRect(
          borderRadius: r,
          child: BackdropGroup.of(context) == null
              ? BackdropFilter(filter: filter, child: body)
              : BackdropFilter.grouped(filter: filter, child: body),
        );
      },
    );
  }
}

/// Blurred cover art behind everything, drifting slowly.
class ArtBackdrop extends StatefulWidget {
  const ArtBackdrop({super.key, this.offset = 0});

  /// Added to the chosen darkness.
  final double offset;
  @override
  State<ArtBackdrop> createState() => _ArtBackdropState();
}

/// The slow drift of [ArtBackdrop], stepped about 30 times a second.
///
/// An animation controller would redraw on every screen refresh: 120 times a
/// second on most Samsung Galaxy phones, and each redraw also re-blurs every
/// glass card above the backdrop. A drift that takes most of a minute looks
/// the same at 30 steps a second, for a quarter of the work. It stops while
/// the screen is hidden (another page on top, or LOOP in the background).
class _Drift extends ChangeNotifier {
  Timer? _timer;
  double value = 0;
  Duration period = const Duration(seconds: 48);
  DateTime _last = DateTime.now();

  bool get running => _timer != null;

  void run(bool on) {
    if (on == running) return;
    if (!on) {
      _timer?.cancel();
      _timer = null;
      return;
    }
    _last = DateTime.now();
    _timer = Timer.periodic(const Duration(milliseconds: 33), (_) {
      final now = DateTime.now();
      value = (value + now.difference(_last).inMicroseconds / period.inMicroseconds) % 1;
      _last = now;
      notifyListeners();
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }
}

class _ArtBackdropState extends State<ArtBackdrop> with WidgetsBindingObserver {
  final _c = _Drift();
  bool _visible = true, _foreground = true, _wanted = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _visible = TickerMode.valuesOf(context).enabled;
    _apply();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _foreground = state == AppLifecycleState.resumed;
    _apply();
  }

  void _apply() => _c.run(_wanted && _visible && _foreground);

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([look, player.current, accentSeed]),
      builder: (context, _) {
        final scheme = Theme.of(context).colorScheme;
        final move = look.movingBackdrop && !MediaQuery.disableAnimationsOf(context);
        _c.period = Duration(milliseconds: (48000 / look.n('motion')).round());
        _wanted = move;
        _apply();
        final art = artProvider(player.current.value?.art);
        if (look.backdrop == Backdrop.plain || MediaQuery.highContrastOf(context)) {
          return ColoredBox(color: scheme.surface, child: const SizedBox.expand());
        }
        final Widget layer = art == null
            ? DecoratedBox(
                decoration: BoxDecoration(
                  gradient: RadialGradient(
                    center: const Alignment(-0.6, -0.8),
                    radius: 1.3,
                    colors: [
                      Color(look.accent ?? artAccent.toARGB32()).withValues(alpha: 0.75),
                      scheme.surface,
                    ],
                  ),
                ),
                child: const SizedBox.expand(),
              )
            : look.trueBlurBackdrop
            ? ImageFiltered(
                imageFilter: ui.ImageFilter.blur(sigmaX: 40, sigmaY: 40, tileMode: TileMode.mirror),
                child: Image(
                  image: ResizeImage(art, width: 200),
                  fit: BoxFit.cover,
                  width: double.infinity,
                  height: double.infinity,
                  gaplessPlayback: true,
                  errorBuilder: (_, _, _) => const SizedBox.expand(),
                ),
              )
            // A 16-pixel image stretched with smoothing looks blurred and costs nothing.
            : Image(
                image: ResizeImage(art, width: 16),
                fit: BoxFit.cover,
                width: double.infinity,
                height: double.infinity,
                filterQuality: FilterQuality.medium,
                gaplessPlayback: true,
                errorBuilder: (_, _, _) => const SizedBox.expand(),
              );
        return Stack(
          fit: StackFit.expand,
          children: [
            ColoredBox(color: scheme.surface),
            RepaintBoundary(
              child: ClipRect(
                child: AnimatedBuilder(
                  animation: _c,
                  child: RepaintBoundary(child: layer),
                  builder: (_, child) {
                    final a = _c.value * 2 * pi;
                    return Transform(
                      alignment: Alignment.center,
                      transform: Matrix4.identity()
                        ..translateByDouble(sin(a) * 40, cos(a) * 60, 0, 1)
                        ..rotateZ(sin(a) * 0.25)
                        ..scaleByDouble(1.7, 1.7, 1, 1),
                      child: child,
                    );
                  },
                ),
              ),
            ),
            ColoredBox(
              color: scheme.surface.withValues(
                alpha: (look.n('dim') + widget.offset).clamp(0.0, 0.97).toDouble(),
              ),
            ),
          ],
        );
      },
    );
  }
}

class Cover extends StatelessWidget {
  const Cover(this.url, {super.key, this.size, this.radius = 14, this.round = false});
  final String? url;
  final double? size;
  final double radius;
  final bool round;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final empty = ColoredBox(
      color: scheme.primary.withValues(alpha: 0.18),
      child: Center(child: Icon(Icons.music_note_rounded, color: scheme.primary)),
    );
    final p = artProvider(url);
    // Decoded no larger than shown: a list of covers then needs little memory.
    final scale = look.art.scale;
    final px = size == null
        ? (900 * scale).round()
        : (size! * MediaQuery.devicePixelRatioOf(context) * scale).round().clamp(48, 1200);
    final fade = look.motion != Motion.off;
    final image = p == null
        ? empty
        : Image(
            image: ResizeImage(p, width: px, policy: ResizeImagePolicy.fit),
            fit: BoxFit.cover,
            gaplessPlayback: true,
            errorBuilder: (_, _, _) => empty,
            frameBuilder: (_, child, frame, sync) => sync || !fade
                ? child
                : Stack(
                    fit: StackFit.expand,
                    children: [
                      empty,
                      AnimatedOpacity(
                        opacity: frame == null ? 0 : 1,
                        duration: const Duration(milliseconds: 220),
                        child: child,
                      ),
                    ],
                  ),
          );
    final box = SizedBox(
      width: size,
      height: size,
      child: AspectRatio(aspectRatio: 1, child: image),
    );
    return round
        ? ClipOval(child: box)
        : ClipRRect(borderRadius: BorderRadius.circular(radius * look.n('corner')), child: box);
  }
}

/// A playlist's own cover, or a grid of its songs' covers.
class PlaylistCover extends StatelessWidget {
  const PlaylistCover(this.playlist, {super.key, required this.size, this.radius = 14});
  final Playlist playlist;
  final double size, radius;

  @override
  Widget build(BuildContext context) {
    final arts = playlist.covers;
    if (playlist.art != null || arts.length < 4) {
      return Cover(playlist.art ?? arts.firstOrNull, size: size, radius: radius);
    }
    Widget row(int i) => Row(
      children: [for (final a in arts.sublist(i, i + 2)) Cover(a, size: size / 2, radius: 0)],
    );
    return ClipRRect(
      borderRadius: BorderRadius.circular(radius * look.n('corner')),
      child: SizedBox.square(
        dimension: size,
        child: Column(children: [row(0), row(2)]),
      ),
    );
  }
}

/// Forgets downloaded covers.
Future<void> clearImages() async {
  imageCache
    ..clear()
    ..clearLiveImages();
  await CachedNetworkImageProvider.defaultCacheManager.emptyCache();
}

void toast(BuildContext context, String text) => ScaffoldMessenger.of(context)
  ..clearSnackBars()
  ..showSnackBar(
    SnackBar(
      content: Text(text),
      behavior: SnackBarBehavior.floating,
      duration: const Duration(seconds: 3),
    ),
  );

OverlayEntry? _undo;

/// A message with an Undo button. It lies above everything: a snack bar would
/// be hidden behind an open sheet such as the queue.
void undoToast(BuildContext context, String text, VoidCallback undo) {
  _undo?.remove();
  late final OverlayEntry entry;
  void close() {
    if (_undo != entry) return;
    _undo = null;
    entry.remove();
  }

  entry = OverlayEntry(
    builder: (context) => _UndoMessage(
      text,
      onDone: close,
      onUndo: () {
        close();
        undo();
      },
    ),
  );
  _undo = entry;
  Navigator.of(context, rootNavigator: true).overlay!.insert(entry);
}

class _UndoMessage extends StatefulWidget {
  const _UndoMessage(this.text, {required this.onDone, required this.onUndo});
  final String text;
  final VoidCallback onDone, onUndo;
  @override
  State<_UndoMessage> createState() => _UndoMessageState();
}

class _UndoMessageState extends State<_UndoMessage> {
  late final _timer = Timer(const Duration(seconds: 6), widget.onDone);

  @override
  void initState() {
    super.initState();
    _timer;
  }

  @override
  void dispose() {
    _timer.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Positioned(
      left: 16,
      right: 16,
      bottom: MediaQuery.viewPaddingOf(context).bottom + 16,
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 560),
          child: Material(
            color: scheme.inverseSurface,
            elevation: 6,
            borderRadius: BorderRadius.circular(16),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 8, 4),
              child: Semantics(
                liveRegion: true,
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        widget.text,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(color: scheme.onInverseSurface),
                      ),
                    ),
                    TextButton(
                      onPressed: widget.onUndo,
                      child: Text(
                        'Undo',
                        style: TextStyle(color: scheme.inversePrimary, fontWeight: FontWeight.w700),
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

String clock(Duration d) => '${d.inMinutes}:${(d.inSeconds % 60).toString().padLeft(2, '0')}';

// ---- Shared track widgets ---------------------------------------------------

class TrackTile extends StatelessWidget {
  const TrackTile(
    this.track, {
    super.key,
    required this.onTap,
    this.onRemove,
    this.onAdd,
    this.number,
    this.note,
    this.showSource = false,
  });
  final Track track;

  /// Adds a line with the song's source, length and whether it can be saved:
  /// used in search, where results from several sources sit together.
  final bool showSource;
  final VoidCallback onTap;
  final VoidCallback? onRemove;

  /// Shows an add-to-queue button.
  final VoidCallback? onAdd;
  final int? number;

  /// An extra line, such as who added the song.
  final String? note;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return ValueListenableBuilder(
      valueListenable: player.current,
      builder: (context, now, _) => ListTile(
        contentPadding: const EdgeInsets.only(left: 16, right: 4),
        leading: Cover(track.art, size: 50, radius: 10),
        title: Text(
          number == null ? track.title : '$number. ${track.title}',
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontWeight: FontWeight.w600,
            color: now?.id == track.id ? scheme.primary : null,
          ),
        ),
        subtitle: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                _SavedMark(track),
                Flexible(
                  child: Text(
                    [
                      if (track.artist.isNotEmpty) track.artist,
                      if (showSource && (track.album ?? '').isNotEmpty) track.album!,
                    ].join(' · '),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ],
            ),
            if (showSource) SourceLine(track),
            if (note != null)
              Text(
                note!,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 12, color: scheme.primary),
              ),
          ],
        ),
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (onAdd != null)
              IconButton(
                tooltip: 'Add to queue',
                icon: const Icon(Icons.add_circle_outline_rounded),
                onPressed: onAdd,
              ),
            IconButton(
              tooltip: 'More options',
              icon: const Icon(Icons.more_horiz_rounded),
              onPressed: () => trackMenu(context, track, onRemove: onRemove),
            ),
          ],
        ),
        onTap: onTap,
        onLongPress: () => trackMenu(context, track, onRemove: onRemove),
      ),
    );
  }
}

/// Swipe actions on a song's row: right adds it to a playlist, left does
/// [onLeft]. The song's menu offers the same actions without swiping.
class SwipeSong extends StatelessWidget {
  const SwipeSong(
    this.track, {
    super.key,
    required this.child,
    this.onLeft,
    this.leftIcon = Icons.queue_play_next_rounded,
    this.leftLabel = 'Play next',
    this.leftRemoves = false,
  });
  final Track track;
  final Widget child;
  final VoidCallback? onLeft;
  final IconData leftIcon;
  final String leftLabel;

  /// Shows the left action in the colour for removing.
  final bool leftRemoves;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    Widget side(IconData icon, String label, Color back, Color front, {bool end = false}) =>
        ExcludeSemantics(
          child: Container(
            color: back,
            alignment: end ? Alignment.centerRight : Alignment.centerLeft,
            padding: const EdgeInsets.symmetric(horizontal: 20),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              spacing: 10,
              children: [
                Icon(icon, color: front),
                Text(
                  label,
                  style: TextStyle(color: front, fontWeight: FontWeight.w600),
                ),
              ],
            ),
          ),
        );
    return Dismissible(
      key: ValueKey(track.id),
      direction: onLeft == null ? DismissDirection.startToEnd : DismissDirection.horizontal,
      background: side(
        Icons.playlist_add_rounded,
        'Add to playlist',
        scheme.primaryContainer,
        scheme.onPrimaryContainer,
      ),
      secondaryBackground: side(
        leftIcon,
        leftLabel,
        leftRemoves ? scheme.errorContainer : scheme.secondaryContainer,
        leftRemoves ? scheme.onErrorContainer : scheme.onSecondaryContainer,
        end: true,
      ),
      // The row always slides back; a removed song leaves with its list. The
      // same song may be in the queue twice, which Dismissible cannot remove.
      confirmDismiss: (direction) async {
        if (direction == DismissDirection.endToStart) {
          onLeft?.call();
        } else {
          _pickPlaylist(context, track);
        }
        return false;
      },
      child: child,
    );
  }
}

/// The name shown for where a song comes from.
String sourceLabel(Track t) =>
    t.isLocal ? 'On this phone' : (t.source == 'match' ? 'Imported' : plugins.nameOf(t.source));

/// A small check before a song that is saved for offline listening.
class _SavedMark extends StatelessWidget {
  const _SavedMark(this.track);
  final Track track;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: downloads,
    builder: (context, _) {
      if (!downloads.isDownloaded(track)) return const SizedBox.shrink();
      return Padding(
        padding: const EdgeInsets.only(right: 4),
        child: Icon(
          Icons.download_done_rounded,
          size: 15,
          color: Theme.of(context).colorScheme.primary,
          semanticLabel: 'Downloaded',
        ),
      );
    },
  );
}

/// Download state of one song as a button: save it, see progress (tap to
/// pause), resume, retry, or remove it. For a source that does not offer
/// downloads it shows a crossed-out icon that says why, rather than a button
/// that cannot work. Nothing is shown for songs on the phone.
class DownloadButton extends StatelessWidget {
  const DownloadButton(this.track, {super.key, this.color});
  final Track track;
  final Color? color;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: downloads,
    builder: (context, _) {
      final t = track;
      if (t.isLocal) return const SizedBox.shrink();
      final d = downloads.itemOf(t);
      final why = downloads.whyNot(t);
      final c = color ?? Theme.of(context).colorScheme.primary;
      IconButton button(IconData icon, String tip, VoidCallback tap, {Color? tint}) => IconButton(
        tooltip: tip,
        icon: Icon(icon, color: tint ?? c),
        onPressed: tap,
      );
      switch (d?.state) {
        case DownloadState.done:
          return button(Icons.download_done_rounded, 'Downloaded', () async {
            final yes = await showDialog<bool>(
              context: context,
              builder: (x) => AlertDialog(
                title: const Text('Remove download?'),
                content: Text('"${t.title}" stays in your library and plays online.'),
                actions: [
                  TextButton(onPressed: () => Navigator.pop(x, false), child: const Text('Keep')),
                  FilledButton(
                    onPressed: () => Navigator.pop(x, true),
                    child: const Text('Remove'),
                  ),
                ],
              ),
            );
            if (yes == true) await downloads.remove(d!.id);
          });
        case DownloadState.queued || DownloadState.downloading:
          return IconButton(
            tooltip: 'Pause download',
            onPressed: () => downloads.pause(d.id),
            icon: SizedBox.square(
              dimension: 22,
              child: CircularProgressIndicator(value: d!.progress, strokeWidth: 2.5, color: c),
            ),
          );
        case DownloadState.paused:
          return button(
            Icons.play_for_work_rounded,
            'Resume download',
            () => downloads.retry(d!.id),
          );
        case DownloadState.failed:
          return button(
            Icons.error_outline_rounded,
            'Download failed: ${d!.error}. Tap to retry',
            () {
              toast(context, 'Retrying: ${d.error ?? ''}');
              downloads.retry(d.id);
            },
            tint: Theme.of(context).colorScheme.error,
          );
        case null:
          if (why != null) {
            return button(
              Icons.file_download_off_rounded,
              'Streaming only',
              () => startDownload(context, t),
              tint: Theme.of(context).colorScheme.onSurfaceVariant.withValues(alpha: 0.6),
            );
          }
          return button(Icons.download_rounded, 'Download', () => startDownload(context, t));
      }
    },
  );
}

/// "YouTube Music · 3:20": where a result comes from, and how long it is.
class SourceLine extends StatelessWidget {
  const SourceLine(this.track, {super.key});
  final Track track;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final ms = track.durationMs;
    return Text.rich(
      TextSpan(
        children: [
          TextSpan(
            text: sourceLabel(track),
            style: TextStyle(color: scheme.primary, fontWeight: FontWeight.w700),
          ),
          if (ms != null && ms > 0) TextSpan(text: ' · ${clock(Duration(milliseconds: ms))}'),
        ],
      ),
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
    );
  }
}

Future<T?> glassSheet<T>(BuildContext context, Widget child) => showModalBottomSheet<T>(
  context: context,
  isScrollControlled: true,
  useRootNavigator: true,
  backgroundColor: Colors.transparent,
  builder: (context) => SafeArea(
    child: Padding(
      padding: EdgeInsets.fromLTRB(
        10,
        MediaQuery.sizeOf(context).height < 500 ? 16 : 60,
        10,
        10 + MediaQuery.viewInsetsOf(context).bottom,
      ),
      child: GlassBox(
        radius: 30,
        padding: const EdgeInsets.symmetric(vertical: 12),
        child: Material(
          type: MaterialType.transparency,
          child: SingleChildScrollView(child: child),
        ),
      ),
    ),
  ),
);

void trackMenu(BuildContext context, Track t, {VoidCallback? onRemove}) {
  glassSheet<void>(
    context,
    Builder(
      builder: (sheet) {
        Widget item(IconData icon, String label, VoidCallback action) => ListTile(
          leading: Icon(icon),
          title: Text(label),
          onTap: () {
            Navigator.pop(sheet);
            action();
          },
        );
        return Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: Cover(t.art, size: 50, radius: 10),
              title: Text(t.title, maxLines: 1, overflow: TextOverflow.ellipsis),
              subtitle: Text(t.artist, maxLines: 1, overflow: TextOverflow.ellipsis),
            ),
            item(
              library.isLiked(t) ? Icons.favorite_rounded : Icons.favorite_border_rounded,
              library.isLiked(t) ? 'Remove from liked' : 'Like',
              () => library.toggleLike(t),
            ),
            item(Icons.queue_play_next_rounded, 'Play next', () => player.addNext(t)),
            item(Icons.queue_music_rounded, 'Add to queue', () => player.addLast(t)),
            item(Icons.playlist_add_rounded, 'Add to playlist', () => _pickPlaylist(context, t)),
            if (!t.isLocal)
              item(Icons.sensors_rounded, 'Start radio', () => player.playWithRadio(t)),
            if (library.isBlocked(t))
              item(Icons.recommend_rounded, 'Suggest this again', () => library.unblock(t))
            else
              item(Icons.block_rounded, 'Don\'t suggest this', () {
                // The message first: this row may leave the queue with the song.
                VoidCallback? putBack;
                undoToast(context, '"${t.title}" will not be suggested', () {
                  library.unblock(t);
                  putBack?.call();
                });
                library.block(t);
                putBack = player.dropSuggestion(t);
              }),
            if (!t.isLocal) _downloadItem(sheet, context, t),
            if (onRemove != null) item(Icons.delete_outline_rounded, 'Remove from here', onRemove),
          ],
        );
      },
    ),
  );
}

/// Download, Remove download, or why the song cannot be saved.
Widget _downloadItem(BuildContext sheet, BuildContext context, Track t) {
  final d = downloads.itemOf(t);
  final why = downloads.whyNot(t);
  void close() => Navigator.pop(sheet);
  if (d?.state == DownloadState.done) {
    return ListTile(
      leading: const Icon(Icons.download_done_rounded),
      title: const Text('Remove download'),
      subtitle: const Text('The song stays in your library'),
      onTap: () {
        close();
        downloads.remove(d!.id);
        toast(context, 'Download removed');
      },
    );
  }
  if (d != null && (d.active || d.state == DownloadState.paused)) {
    return ListTile(
      leading: const Icon(Icons.downloading_rounded),
      title: Text(d.state == DownloadState.paused ? 'Download paused' : 'Downloading…'),
      subtitle: const Text('See Library, Downloads'),
      onTap: close,
    );
  }
  return ListTile(
    leading: Icon(why == null ? Icons.download_rounded : Icons.file_download_off_rounded),
    title: Text(d?.state == DownloadState.failed ? 'Retry download' : 'Download'),
    subtitle: Text(
      why == null ? 'Save to play without internet' : 'Streaming only. See other options',
      maxLines: 2,
    ),
    onTap: () {
      close();
      startDownload(context, t);
    },
  );
}

/// Saves [t] when its source allows it. Otherwise says the source is
/// streaming only and offers what is allowed instead: the same song from
/// another source that permits downloads (after asking), or importing a file.
Future<void> startDownload(BuildContext context, Track t) async {
  if (downloads.whyNot(t) == null) {
    final no = downloads.download(t);
    toast(context, no ?? 'Downloading ${t.title}');
    return;
  }
  await glassSheet<void>(context, _StreamOnly(t, context));
}

class _StreamOnly extends StatefulWidget {
  const _StreamOnly(this.track, this.outer);
  final Track track;

  /// The page under the sheet, for messages after it closes.
  final BuildContext outer;
  @override
  State<_StreamOnly> createState() => _StreamOnlyState();
}

class _StreamOnlyState extends State<_StreamOnly> {
  bool _looking = false;
  String? _note;

  Future<void> _findElsewhere() async {
    final t = widget.track;
    setState(() {
      _looking = true;
      _note = null;
    });
    Track? alt;
    try {
      alt = await downloads.downloadableAlternative(t);
    } catch (_) {
      alt = null;
    }
    if (!mounted) return;
    setState(() => _looking = false);
    if (alt == null) {
      setState(() => _note = 'No source that allows downloads has this song.');
      return;
    }
    final found = alt;
    String length(Track x) =>
        x.durationMs == null ? '' : ' · ${clock(Duration(milliseconds: x.durationMs!))}';
    final yes = await showDialog<bool>(
      context: context,
      builder: (x) => AlertDialog(
        title: Text('Download from ${plugins.nameOf(found.source)}?'),
        content: Text(
          'The same song was found on ${plugins.nameOf(found.source)}, which allows '
          'downloads:\n\n${found.title}\n${found.artist}${length(found)}\n\n'
          'You searched ${plugins.nameOf(t.source)}:\n${t.title}\n${t.artist}${length(t)}',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(x, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(x, true), child: const Text('Download')),
        ],
      ),
    );
    if (yes != true || !mounted) return;
    final no = downloads.download(t, from: found);
    Navigator.pop(context);
    if (widget.outer.mounted) {
      toast(widget.outer, no ?? 'Downloading from ${plugins.nameOf(found.source)}');
    }
  }

  Future<void> _import() async {
    final r = await FilePicker.pickFiles(type: FileType.audio);
    var added = 0;
    for (final f in r) {
      if (f.path == null) continue;
      await library.addFile(f.path!, f.name);
      added++;
    }
    if (!mounted) return;
    Navigator.pop(context);
    if (added > 0 && widget.outer.mounted) {
      toast(
        widget.outer,
        added == 1 ? 'Added to On this phone' : 'Added $added songs to On this phone',
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final t = widget.track;
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 4, 20, 20),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.file_download_off_rounded, color: scheme.onSurfaceVariant),
              const SizedBox(width: 10),
              const Expanded(
                child: Text(
                  'Streaming only',
                  style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Text(downloads.whyNot(t) ?? '', style: TextStyle(color: scheme.onSurfaceVariant)),
          const SizedBox(height: 16),
          if (downloads.anySource)
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: _looking
                  ? const SizedBox.square(
                      dimension: 24,
                      child: CircularProgressIndicator(strokeWidth: 2.5),
                    )
                  : const Icon(Icons.travel_explore_rounded),
              title: const Text('Find it on another source'),
              subtitle: Text(_note ?? 'Only sources that allow downloads, and only the same song'),
              onTap: _looking ? null : _findElsewhere,
            ),
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: const Icon(Icons.audio_file_rounded),
            title: const Text('Import a music file'),
            subtitle: const Text('Songs you own play offline from On this phone'),
            onTap: _import,
          ),
        ],
      ),
    );
  }
}

void _pickPlaylist(BuildContext context, Track t) {
  glassSheet<void>(
    context,
    Builder(
      builder: (sheet) => Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          ListTile(
            leading: const Icon(Icons.add_rounded),
            title: const Text('New playlist'),
            onTap: () async {
              Navigator.pop(sheet);
              final name = await askText(context, 'New playlist', 'Name');
              if (name != null) library.addTo(library.create(name), t);
            },
          ),
          for (final p in library.playlists)
            ListTile(
              leading: PlaylistCover(p, size: 44, radius: 10),
              title: Text(p.name),
              subtitle: Text('${p.tracks.length} songs'),
              onTap: () {
                Navigator.pop(sheet);
                library.addTo(p, t);
              },
            ),
        ],
      ),
    ),
  );
}

Future<String?> askText(BuildContext context, String title, String hint) async {
  final c = TextEditingController();
  final v = await showDialog<String>(
    context: context,
    builder: (d) => AlertDialog(
      title: Text(title),
      content: TextField(
        controller: c,
        autofocus: true,
        decoration: InputDecoration(hintText: hint),
        onSubmitted: (s) => Navigator.pop(d, s),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(d), child: const Text('Cancel')),
        FilledButton(onPressed: () => Navigator.pop(d, c.text), child: const Text('OK')),
      ],
    ),
  );
  final text = v?.trim() ?? '';
  return text.isEmpty ? null : text;
}
