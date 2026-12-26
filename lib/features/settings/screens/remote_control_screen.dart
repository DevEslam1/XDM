import 'package:dmx/core/app_theme.dart';
import 'package:dmx/core/services/remote_api_service.dart';
import 'package:dmx/features/downloads/provider/download_provider.dart';
import 'package:dmx/shared/widgets/themed_snackbar.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

/// Settings screen to start/stop [RemoteApiService]'s embedded Web UI & REST
/// API, optionally expose it on the local Wi-Fi/LAN, and copy the access URL
/// and 256-bit Bearer token.
class RemoteControlScreen extends StatefulWidget {
  const RemoteControlScreen({super.key});

  @override
  State<RemoteControlScreen> createState() => _RemoteControlScreenState();
}

class _RemoteControlScreenState extends State<RemoteControlScreen> {
  bool _allowLan = RemoteApiService.isLanEnabled;
  bool _busy = false;
  bool _revealToken = false;
  List<String> _lanIps = const [];

  @override
  void initState() {
    super.initState();
    _refreshNetworkInfo();
  }

  Future<void> _refreshNetworkInfo() async {
    final ips = await RemoteApiService.getLocalLanIps();
    if (!mounted) return;
    setState(() => _lanIps = ips);
  }

  Future<void> _toggleServer(bool enable) async {
    if (_busy) return;
    setState(() => _busy = true);
    final isDark = Theme.of(context).brightness == Brightness.dark;

    try {
      if (!enable) {
        RemoteApiService.enabled = false;
        RemoteApiService.stop();
        if (mounted) {
          ThemedSnackbar.show(
            context,
            message: 'Remote Web UI stopped',
            color: AppTheme.neonAmber,
            icon: Icons.stop_circle_outlined,
            isDarkMode: isDark,
          );
        }
        return;
      }

      DownloadProvider? provider;
      try {
        provider = context.read<DownloadProvider>();
      } catch (_) {
        provider = null;
      }

      RemoteApiService.enabled = true;
      await RemoteApiService.start(
        allowLan: _allowLan,
        getTasks: () async {
          if (provider == null) return const [];
          return provider.tasks
              .map(
                (t) => {
                  'id': t.id,
                  'fileName': t.fileName,
                  'url': t.url,
                  'status': t.status.name,
                  'fileSize': t.fileSize,
                  'downloadedBytes': t.downloadedBytes,
                  'speed': t.speed,
                },
              )
              .toList();
        },
        pauseTask: (id) async {
          if (provider != null) await provider.pauseTask(id);
        },
        resumeTask: (id) async {
          if (provider != null) await provider.resumeTask(id);
        },
        deleteTask: (id) async {
          if (provider != null) await provider.deleteTask(id);
        },
        addTask: (url, {fileName}) async {
          if (provider == null) return '';
          final id = await provider.addDownload(url: url, name: fileName);
          return id ?? '';
        },
      );

      await _refreshNetworkInfo();

      if (mounted) {
        final running = RemoteApiService.isRunning;
        ThemedSnackbar.show(
          context,
          message: running
              ? 'Remote Web UI running on port ${RemoteApiService.activePort}'
              : 'Could not start Remote Web UI',
          color: running ? AppTheme.neonGreen : AppTheme.neonRed,
          icon: running ? Icons.check_circle_outline : Icons.error_outline,
          isDarkMode: isDark,
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _toggleLan(bool value) async {
    setState(() => _allowLan = value);
    if (RemoteApiService.isRunning) {
      RemoteApiService.stop();
      await _toggleServer(true);
    }
  }

  Future<void> _copyText(String label, String value) async {
    await Clipboard.setData(ClipboardData(text: value));
    if (!mounted) return;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    ThemedSnackbar.show(
      context,
      message: '$label copied',
      color: AppTheme.neonGreen,
      icon: Icons.copy_rounded,
      isDarkMode: isDark,
    );
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final accent = isDark ? AppTheme.neonCyan : AppTheme.lightNeonCyan;
    final green = isDark ? AppTheme.neonGreen : AppTheme.lightNeonGreen;
    final muted = isDark ? AppTheme.textMuted : AppTheme.lightTextMuted;
    final surface = Theme.of(context).cardColor;

    final running = RemoteApiService.isRunning;
    final port = RemoteApiService.activePort;
    final token = RemoteApiService.activeToken ?? '';
    final primaryHost =
        (_allowLan && _lanIps.isNotEmpty) ? _lanIps.first : '127.0.0.1';
    final url = running ? 'http://$primaryHost:$port' : '';

    return Scaffold(
      appBar: AppBar(
        title: const Text('Remote Web UI'),
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Card(
            color: surface,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(14),
            ),
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Icon(
                        Icons.language_rounded,
                        color: running ? green : accent,
                      ),
                      const SizedBox(width: 10),
                      const Expanded(
                        child: Text(
                          'Embedded Web Dashboard',
                          style: TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 3,
                        ),
                        decoration: BoxDecoration(
                          color: (running ? green : muted)
                              .withValues(alpha: 0.16),
                          borderRadius: BorderRadius.circular(99),
                        ),
                        child: Text(
                          running ? 'RUNNING' : 'STOPPED',
                          style: TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w800,
                            color: running ? green : muted,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Text(
                    'Control downloads, add URLs or magnet links, and monitor progress from any browser. Protected by a random 256-bit Bearer token.',
                    style: TextStyle(fontSize: 12.5, color: muted),
                  ),
                  const SizedBox(height: 12),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Enable Remote Web UI'),
                    subtitle: Text(
                      running
                          ? 'Listening on port $port'
                          : 'Disabled by default for zero attack surface',
                      style: TextStyle(fontSize: 12, color: muted),
                    ),
                    value: running,
                    onChanged: _busy ? null : _toggleServer,
                  ),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Allow Wi-Fi / LAN Access'),
                    subtitle: Text(
                      _allowLan
                          ? 'Accessible from other devices on the same Wi-Fi'
                          : 'Localhost only (127.0.0.1)',
                      style: TextStyle(fontSize: 12, color: muted),
                    ),
                    value: _allowLan,
                    onChanged: _busy ? null : _toggleLan,
                  ),
                ],
              ),
            ),
          ),
          if (running) ...[
            const SizedBox(height: 16),
            Card(
              color: surface,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(14),
              ),
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Icon(Icons.link_rounded, color: accent),
                        const SizedBox(width: 8),
                        const Text(
                          'Connection Details',
                          style: TextStyle(
                            fontSize: 15,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    Text(
                      'Dashboard URL',
                      style: TextStyle(fontSize: 11.5, color: muted),
                    ),
                    const SizedBox(height: 4),
                    Row(
                      children: [
                        Expanded(
                          child: SelectableText(
                            url,
                            style: TextStyle(
                              fontFamily: 'monospace',
                              fontSize: 13.5,
                              fontWeight: FontWeight.w700,
                              color: accent,
                            ),
                          ),
                        ),
                        IconButton(
                          tooltip: 'Copy URL',
                          icon: const Icon(Icons.copy_rounded, size: 18),
                          onPressed: () => _copyText('URL', url),
                        ),
                      ],
                    ),
                    if (_allowLan && _lanIps.length > 1) ...[
                      const SizedBox(height: 4),
                      Wrap(
                        spacing: 6,
                        runSpacing: 4,
                        children: _lanIps
                            .skip(1)
                            .map(
                              (ip) => ActionChip(
                                label: Text(
                                  'http://$ip:$port',
                                  style: const TextStyle(fontSize: 11),
                                ),
                                onPressed: () =>
                                    _copyText('URL', 'http://$ip:$port'),
                              ),
                            )
                            .toList(),
                      ),
                    ],
                    const SizedBox(height: 12),
                    Text(
                      'Bearer Token (paste in Web UI)',
                      style: TextStyle(fontSize: 11.5, color: muted),
                    ),
                    const SizedBox(height: 4),
                    Row(
                      children: [
                        Expanded(
                          child: SelectableText(
                            _revealToken
                                ? token
                                : '•' * (token.length.clamp(8, 24)),
                            style: const TextStyle(
                              fontFamily: 'monospace',
                              fontSize: 12.5,
                            ),
                          ),
                        ),
                        IconButton(
                          tooltip: _revealToken ? 'Hide token' : 'Reveal token',
                          icon: Icon(
                            _revealToken
                                ? Icons.visibility_off_outlined
                                : Icons.visibility_outlined,
                            size: 18,
                          ),
                          onPressed: () =>
                              setState(() => _revealToken = !_revealToken),
                        ),
                        IconButton(
                          tooltip: 'Copy token',
                          icon: const Icon(Icons.copy_rounded, size: 18),
                          onPressed: () => _copyText('Bearer token', token),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}
