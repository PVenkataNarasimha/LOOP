import 'package:material_ui/material_ui.dart';

import '../core/downloads.dart';
import '../core/models.dart';
import '../core/smart.dart';
import 'glass.dart';
import 'screens.dart';
import 'settings.dart';

void openDownloads(BuildContext context) =>
    Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const DownloadsPage()));

/// Songs being saved, saved, and failed, with the space they use.
class DownloadsPage extends StatefulWidget {
  const DownloadsPage({super.key});
  @override
  State<DownloadsPage> createState() => _DownloadsPageState();
}

enum _Tab { saved, active, failed }

class _DownloadsPageState extends State<DownloadsPage> {
  _Tab _tab = _Tab.saved;
  bool _smartOnly = false;

  Future<void> _clear(BuildContext context) async {
    final what = await glassSheet<String>(
      context,
      Builder(
        builder: (sheet) => Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const ListTile(
              title: Text('Clear downloads', style: TextStyle(fontWeight: FontWeight.w800)),
              subtitle: Text('Songs stay in your library and play online'),
            ),
            ListTile(
              leading: const Icon(Icons.error_outline_rounded),
              title: const Text('Failed downloads'),
              onTap: () => Navigator.pop(sheet, 'failed'),
            ),
            ListTile(
              leading: const Icon(Icons.auto_awesome_rounded),
              title: const Text('Songs kept by Smart downloads'),
              onTap: () => Navigator.pop(sheet, 'smart'),
            ),
            ListTile(
              leading: const Icon(Icons.delete_sweep_rounded),
              title: const Text('Everything'),
              onTap: () => Navigator.pop(sheet, 'all'),
            ),
          ],
        ),
      ),
    );
    if (what == null || !context.mounted) return;
    if (what == 'all' &&
        !await confirm(
          context,
          'Remove every download?',
          'Saved songs will need the internet again.',
          'Remove all',
        )) {
      return;
    }
    await switch (what) {
      'failed' => downloads.clear(failedOnly: true),
      'smart' => downloads.clear(kind: DownloadKind.smart),
      _ => downloads.clear(),
    };
    if (context.mounted) toast(context, 'Cleared');
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: downloads,
    builder: (context, _) {
      final scheme = Theme.of(context).colorScheme;
      final saved = downloads.done
          .where((d) => !_smartOnly || d.kind == DownloadKind.smart)
          .toList();
      final active = downloads.active, failed = downloads.failed;
      final list = switch (_tab) {
        _Tab.saved => saved,
        _Tab.active => active,
        _Tab.failed => failed,
      };
      final savedTracks = [
        for (final t in downloads.tracks)
          if (!_smartOnly || downloads.itemOf(t)?.kind == DownloadKind.smart) t,
      ];
      return SettingsPage(
        title: 'Downloads',
        actions: [
          IconButton(
            tooltip: 'Clear downloads',
            icon: const Icon(Icons.delete_sweep_rounded),
            onPressed: downloads.items.isEmpty ? null : () => _clear(context),
          ),
        ],
        children: [
          _StorageCard(),
          const SizedBox(height: 12),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [
                for (final (t, label, n) in [
                  (_Tab.saved, 'Downloaded', downloads.done.length),
                  (_Tab.active, 'In progress', active.length),
                  (_Tab.failed, 'Failed', failed.length),
                ])
                  Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: ChoiceChip(
                      label: Text('$label · $n'),
                      selected: _tab == t,
                      onSelected: (_) => setState(() => _tab = t),
                    ),
                  ),
                if (_tab == _Tab.saved)
                  FilterChip(
                    label: const Text('Smart only'),
                    selected: _smartOnly,
                    onSelected: (v) => setState(() => _smartOnly = v),
                  ),
              ],
            ),
          ),
          const SizedBox(height: 8),
          if (_tab == _Tab.saved && savedTracks.isNotEmpty) PlayRow(savedTracks),
          if (list.isEmpty)
            EmptyState(
              icon: switch (_tab) {
                _Tab.saved => Icons.download_rounded,
                _Tab.active => Icons.downloading_rounded,
                _Tab.failed => Icons.check_circle_outline_rounded,
              },
              title: switch (_tab) {
                _Tab.saved => 'No downloads yet',
                _Tab.active => 'Nothing downloading',
                _Tab.failed => 'No failed downloads',
              },
              text: switch (_tab) {
                _Tab.saved =>
                  'Use Download in a song\'s menu or on Now Playing. Only music sources that '
                      'allow it offer downloads; songs from others can only be streamed.',
                _Tab.active => 'Downloads in progress and paused ones appear here.',
                _Tab.failed => 'Downloads that could not finish appear here, with the reason.',
              },
            )
          else
            for (final d in list)
              _DownloadRow(
                d,
                onPlay: d.state == DownloadState.done
                    ? () => player.playAll(savedTracks, savedTracks.indexWhere((t) => t.id == d.id))
                    : null,
              ),
          if (_tab == _Tab.saved)
            Padding(
              padding: const EdgeInsets.fromLTRB(4, 16, 4, 0),
              child: Text(
                'Downloaded songs play from the phone, also without internet. Removing a '
                'download keeps the song in your library.',
                style: TextStyle(fontSize: 12.5, color: scheme.onSurfaceVariant),
              ),
            ),
        ],
      );
    },
  );
}

class _StorageCard extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final smartLimit = smart.limitMb * (1 << 20);
    return GlassBox(
      padding: const EdgeInsets.all(18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.sd_storage_rounded, color: scheme.primary),
              const SizedBox(width: 10),
              Text(
                sizeLabel(downloads.usedBytes),
                style: const TextStyle(fontSize: 24, fontWeight: FontWeight.w900),
              ),
              const SizedBox(width: 6),
              Text('used', style: TextStyle(color: scheme.onSurfaceVariant)),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            '${downloads.done.length} songs · '
            '${sizeLabel(downloads.smartBytes)} kept by Smart downloads',
            style: TextStyle(color: scheme.onSurfaceVariant),
          ),
          if (smart.enabled) ...[
            const SizedBox(height: 12),
            ClipRRect(
              borderRadius: BorderRadius.circular(6),
              child: LinearProgressIndicator(
                minHeight: 8,
                value: smartLimit == 0 ? 0 : (downloads.smartBytes / smartLimit).clamp(0, 1),
              ),
            ),
            const SizedBox(height: 4),
            Text(
              'Smart downloads: ${sizeLabel(downloads.smartBytes)} of ${smart.limitMb >= 1024 ? '${smart.limitMb ~/ 1024} GB' : '${smart.limitMb} MB'}',
              style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
            ),
          ],
          const SizedBox(height: 8),
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              onPressed: () => pushPage(context, const SmartDownloadsPage()),
              icon: const Icon(Icons.auto_awesome_rounded),
              label: Text(smart.enabled ? 'Smart downloads settings' : 'Turn on Smart downloads'),
            ),
          ),
        ],
      ),
    );
  }
}

String _eta(Duration d) =>
    d.inMinutes >= 1 ? '${d.inMinutes} min ${d.inSeconds % 60} s left' : '${d.inSeconds} s left';

class _DownloadRow extends StatelessWidget {
  const _DownloadRow(this.d, {this.onPlay});
  final DownloadItem d;
  final VoidCallback? onPlay;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final t = d.track;
    final detail = switch (d.state) {
      DownloadState.done => [
        sizeLabel(d.received),
        if (d.kind == DownloadKind.smart) 'Smart',
        sourceLabel(t),
      ].join(' · '),
      DownloadState.downloading => [
        if (d.progress != null) '${(d.progress! * 100).round()}%',
        d.total == null
            ? sizeLabel(d.received)
            : '${sizeLabel(d.received)} of ${sizeLabel(d.total!)}',
        if (d.remaining case final r?) _eta(r),
      ].join(' · '),
      DownloadState.queued => 'Waiting',
      DownloadState.paused => ['Paused', if (d.received > 0) sizeLabel(d.received)].join(' · '),
      DownloadState.failed => d.error ?? 'Failed',
    };
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Material(
        type: MaterialType.transparency,
        child: ListTile(
          contentPadding: const EdgeInsets.only(left: 4, right: 0),
          leading: Cover(downloads.artFor(t) ?? t.art, size: 50, radius: 10),
          title: Text(t.title, maxLines: 1, overflow: TextOverflow.ellipsis),
          subtitle: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                detail,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: d.state == DownloadState.failed ? scheme.error : scheme.onSurfaceVariant,
                ),
              ),
              if (d.active || d.state == DownloadState.paused)
                Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: LinearProgressIndicator(
                    value: d.state == DownloadState.queued ? null : d.progress,
                    minHeight: 3,
                  ),
                ),
            ],
          ),
          onTap: onPlay,
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (d.active)
                IconButton(
                  tooltip: 'Pause',
                  icon: const Icon(Icons.pause_rounded),
                  onPressed: () => downloads.pause(d.id),
                ),
              if (d.state == DownloadState.paused)
                IconButton(
                  tooltip: 'Resume',
                  icon: const Icon(Icons.play_arrow_rounded),
                  onPressed: () => downloads.retry(d.id),
                ),
              if (d.state == DownloadState.failed)
                IconButton(
                  tooltip: 'Retry',
                  icon: const Icon(Icons.refresh_rounded),
                  onPressed: () => downloads.retry(d.id),
                ),
              IconButton(
                tooltip: d.state == DownloadState.done ? 'Remove download' : 'Cancel',
                icon: Icon(
                  d.state == DownloadState.done
                      ? Icons.delete_outline_rounded
                      : Icons.close_rounded,
                ),
                onPressed: () => downloads.remove(d.id),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Settings and history of Smart downloads.
class SmartDownloadsPage extends StatelessWidget {
  const SmartDownloadsPage({super.key});

  static const _limits = [256, 512, 1024, 2048, 4096, 8192];
  static const _free = [512, 1024, 2048, 4096];

  String _mb(int mb) => mb >= 1024 ? '${mb ~/ 1024} GB' : '$mb MB';

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([smart, downloads]),
    builder: (context, _) {
      final scheme = Theme.of(context).colorScheme;
      Widget pick(
        String title,
        String subtitle,
        List<int> values,
        int now,
        void Function(int) set,
      ) => ListTile(
        title: Text(title, style: const TextStyle(fontWeight: FontWeight.w700)),
        subtitle: Text(subtitle),
        trailing: DropdownButton<int>(
          value: values.contains(now) ? now : null,
          hint: Text(_mb(now)),
          underline: const SizedBox.shrink(),
          items: [for (final v in values) DropdownMenuItem(value: v, child: Text(_mb(v)))],
          onChanged: (v) => v == null ? null : set(v),
        ),
      );
      return SettingsPage(
        title: 'Smart downloads',
        children: [
          SettingsGroup(
            children: [
              SwitchListTile(
                title: const Text(
                  'Keep my favourites offline',
                  style: TextStyle(fontWeight: FontWeight.w700),
                ),
                subtitle: const Text(
                  'Saves songs you play often, so they play without internet. Only from music '
                  'sources that allow keeping songs; others are skipped.',
                ),
                value: smart.enabled,
                onChanged: (v) => smart.set(enabled: v),
              ),
              if (smart.status case final s?)
                ListTile(
                  leading: Icon(Icons.info_outline_rounded, color: scheme.primary),
                  title: Text(s),
                ),
            ],
          ),
          screenHeading('Storage'),
          SettingsGroup(
            children: [
              pick(
                'Space for kept songs',
                'Used: ${sizeLabel(downloads.smartBytes)}',
                _limits,
                smart.limitMb,
                (v) => smart.set(limitMb: v),
              ),
              pick(
                'Always leave free',
                'Pauses when the phone has less than this free',
                _free,
                smart.minFreeMb,
                (v) => smart.set(minFreeMb: v),
              ),
              SwitchListTile(
                title: const Text('Wi-Fi only', style: TextStyle(fontWeight: FontWeight.w700)),
                subtitle: const Text('Never uses mobile data for kept songs'),
                value: smart.wifiOnly,
                onChanged: (v) => smart.set(wifiOnly: v),
              ),
              SwitchListTile(
                title: const Text(
                  'Never remove liked songs',
                  style: TextStyle(fontWeight: FontWeight.w700),
                ),
                subtitle: const Text(
                  'Less played songs make room for new favourites; liked ones stay',
                ),
                value: smart.protectLiked,
                onChanged: (v) => smart.set(protectLiked: v),
              ),
            ],
          ),
          screenHeading('Priority'),
          SettingsGroup(
            children: [
              for (final p in SmartPriority.values)
                ListTile(
                  title: Text(p.label, style: const TextStyle(fontWeight: FontWeight.w700)),
                  subtitle: Text(p.detail),
                  trailing: smart.priority == p
                      ? Icon(Icons.check_rounded, color: scheme.primary)
                      : null,
                  onTap: () => smart.set(priority: p),
                ),
            ],
          ),
          screenHeading('History'),
          if (smart.history.isEmpty)
            const Message('Nothing kept or removed yet.')
          else
            SettingsGroup(
              children: [
                for (final e in smart.history.take(40))
                  ListTile(dense: true, title: Text(e.text), subtitle: Text(_when(e.at))),
              ],
            ),
          Padding(
            padding: const EdgeInsets.fromLTRB(4, 12, 4, 0),
            child: Text(
              'A song qualifies after three plays, or one play if you liked it. Kept songs are '
              'separate from your own downloads and are removed first when space runs out.',
              style: TextStyle(fontSize: 12.5, color: scheme.onSurfaceVariant),
            ),
          ),
        ],
      );
    },
  );

  static String _when(DateTime t) {
    final d = DateTime.now().difference(t);
    if (d.inMinutes < 1) return 'Just now';
    if (d.inHours < 1) return '${d.inMinutes} min ago';
    if (d.inDays < 1) return '${d.inHours} h ago';
    return '${t.day} ${['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'][t.month - 1]}';
  }
}

/// Every downloaded song, as a list to play; used by Library.
List<Track> downloadedTracks() => downloads.tracks;
