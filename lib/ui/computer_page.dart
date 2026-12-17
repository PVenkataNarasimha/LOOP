import 'package:material_ui/material_ui.dart';
import 'package:mobile_scanner/mobile_scanner.dart';

import '../core/pc_link.dart';
import 'glass.dart';
import 'settings.dart';

/// Opens the Computer page on top of everything.
void openComputer(BuildContext context) => Navigator.of(
  context,
  rootNavigator: true,
).push(MaterialPageRoute<void>(builder: (_) => const ComputerPage()));

String _time(int ms) {
  final s = ms ~/ 1000;
  return '${s ~/ 60}:${(s % 60).toString().padLeft(2, '0')}';
}

class ComputerPage extends StatelessWidget {
  const ComputerPage({super.key});

  Future<void> _scan(BuildContext context) async {
    final code = await Navigator.of(context)
        .push<String>(MaterialPageRoute(builder: (_) => const _ScanPage()));
    if (code == null || !context.mounted) return;
    toast(context, 'Connecting…');
    final error = await pcLink.pair(code);
    if (!context.mounted) return;
    toast(context, error ?? 'Connected to ${pcLink.connected?.name ?? 'your computer'}');
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: pcLink,
    builder: (context, _) {
      final scheme = Theme.of(context).colorScheme;
      final now = pcLink.pcNow;
      return SettingsPage(
        title: 'Computer',
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(4, 0, 4, 12),
            child: Text(
              'See and control what plays on this phone from LOOP for Windows, '
              'and move the music between the phone and the computer.',
              style: TextStyle(color: scheme.onSurfaceVariant),
            ),
          ),
          if (now != null && pcLink.connected != null) ...[
            const PcBar(),
            const SizedBox(height: 14),
          ],
          SettingsGroup(
            children: [
              for (final pc in pcLink.pcs)
                ListTile(
                  leading: Icon(
                    Icons.computer_rounded,
                    color: pcLink.connected?.id == pc.id ? scheme.primary : null,
                  ),
                  title: Text(pc.name, style: const TextStyle(fontWeight: FontWeight.w700)),
                  subtitle: Text(
                    pcLink.connected?.id == pc.id
                        ? 'Connected'
                        : pcLink.searching
                        ? 'Looking for it…'
                        : 'Not found. Open LOOP on the computer and use the same Wi-Fi.',
                  ),
                  trailing: IconButton(
                    tooltip: 'Forget',
                    icon: const Icon(Icons.delete_outline_rounded),
                    onPressed: () => pcLink.forget(pc),
                  ),
                ),
              ListTile(
                leading: Icon(Icons.qr_code_scanner_rounded, color: scheme.primary),
                title: const Text('Scan QR code', style: TextStyle(fontWeight: FontWeight.w700)),
                subtitle: const Text('Shown by LOOP for Windows under "Pair phone"'),
                onTap: () => _scan(context),
              ),
              if (pcLink.pcs.isNotEmpty && pcLink.connected == null)
                ListTile(
                  leading: Icon(Icons.refresh_rounded, color: scheme.primary),
                  title: const Text('Look again', style: TextStyle(fontWeight: FontWeight.w700)),
                  onTap: pcLink.searching ? null : pcLink.reconnect,
                ),
            ],
          ),
          if (pcLink.error != null)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4),
              child: Text(pcLink.error!, style: TextStyle(color: scheme.error)),
            ),
          Padding(
            padding: const EdgeInsets.fromLTRB(4, 4, 4, 0),
            child: Text(
              'Scan once: after that this phone finds the computer by itself whenever '
              'both are on the same Wi-Fi. Nothing goes through the internet.',
              style: TextStyle(fontSize: 12.5, color: scheme.onSurfaceVariant),
            ),
          ),
        ],
      );
    },
  );
}

class _ScanPage extends StatefulWidget {
  const _ScanPage();
  @override
  State<_ScanPage> createState() => _ScanPageState();
}

class _ScanPageState extends State<_ScanPage> {
  final _camera = MobileScannerController(formats: const [BarcodeFormat.qrCode]);
  bool _done = false;

  @override
  void dispose() {
    _camera.dispose();
    super.dispose();
  }

  void _found(BarcodeCapture c) {
    if (_done) return;
    for (final b in c.barcodes) {
      final text = b.rawValue;
      if (text != null && PairedPc.fromQr(text) != null) {
        _done = true;
        Navigator.of(context).pop(text);
        return;
      }
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    backgroundColor: Colors.black,
    appBar: AppBar(
      backgroundColor: Colors.black,
      foregroundColor: Colors.white,
      title: const Text('Scan the code on your computer'),
    ),
    body: Stack(
      children: [
        Positioned.fill(
          child: MobileScanner(
            controller: _camera,
            onDetect: _found,
            errorBuilder: (context, e) => Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Text(
                  e.errorCode == MobileScannerErrorCode.permissionDenied
                      ? 'LOOP needs the camera to scan the code. Allow it in Android settings.'
                      : 'The camera could not start: ${e.errorDetails?.message ?? e.errorCode.name}',
                  textAlign: TextAlign.center,
                  style: const TextStyle(color: Colors.white),
                ),
              ),
            ),
          ),
        ),
        Center(
          child: Container(
            width: 240,
            height: 240,
            decoration: BoxDecoration(
              border: Border.all(color: Colors.white70, width: 3),
              borderRadius: BorderRadius.circular(24),
            ),
          ),
        ),
      ],
    ),
  );
}

/// "Playing on" the computer, with its controls, while the music is there.
class PcBar extends StatelessWidget {
  const PcBar({super.key});

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: pcLink,
    builder: (context, _) {
      final now = pcLink.pcNow;
      final pc = pcLink.connected;
      if (now == null || pc == null || now.track == null) return const SizedBox.shrink();
      final scheme = Theme.of(context).colorScheme;
      final t = now.track!;
      return Padding(
        padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
        child: GlassBox(
          radius: 24,
          child: Material(
            type: MaterialType.transparency,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(10, 8, 4, 8),
              child: Row(
                children: [
                  Cover(t.art, size: 40, radius: 12),
                  const SizedBox(width: 10),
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
                        Row(
                          children: [
                            Icon(Icons.computer_rounded, size: 14, color: scheme.primary),
                            const SizedBox(width: 4),
                            Flexible(
                              child: StreamBuilder(
                                stream: Stream<void>.periodic(const Duration(seconds: 1)),
                                builder: (_, _) => Text(
                                  now.loading
                                      ? 'Loading on ${pc.name}'
                                      : '${pc.name} · ${_time(now.position)}',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(fontSize: 12.5, color: scheme.primary),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    tooltip: now.playing ? 'Pause' : 'Play',
                    icon: Icon(now.playing ? Icons.pause_rounded : Icons.play_arrow_rounded),
                    onPressed: () => pcLink.pcCommand('toggle'),
                  ),
                  IconButton(
                    tooltip: 'Next',
                    icon: const Icon(Icons.skip_next_rounded),
                    onPressed: () => pcLink.pcCommand('next'),
                  ),
                  IconButton(
                    tooltip: 'Play on this phone',
                    icon: const Icon(Icons.phone_android_rounded),
                    onPressed: pcLink.bringHere,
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
