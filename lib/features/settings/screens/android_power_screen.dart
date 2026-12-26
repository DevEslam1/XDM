import 'package:dmx/core/app_theme.dart';
import 'package:dmx/core/services/android_system_bridge.dart';
import 'package:dmx/core/services/power_automation_coordinator.dart';
import 'package:dmx/shared/widgets/themed_snackbar.dart';
import 'package:material_ui/material_ui.dart';

/// Settings screen for Android-specific power optimizations:
/// - Battery temperature thermal throttling & low-battery cutoff
/// - Charge-only queue mode
/// - Instant Gallery MediaScanner indexing
/// - OEM Auto-Start / Background Restriction helper
class AndroidPowerScreen extends StatefulWidget {
  const AndroidPowerScreen({super.key});

  @override
  State<AndroidPowerScreen> createState() => _AndroidPowerScreenState();
}

class _AndroidPowerScreenState extends State<AndroidPowerScreen> {
  ThermalGuardConfig _config = const ThermalGuardConfig();
  double? _currentTempC;
  Map<String, String> _oemInfo = const {};
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final results = await Future.wait([
      AndroidSystemBridge.loadConfig(),
      AndroidSystemBridge.getBatteryTemperatureC(),
      AndroidSystemBridge.getDeviceOemInfo(),
    ]);
    if (!mounted) return;
    setState(() {
      _config = results[0] as ThermalGuardConfig;
      _currentTempC = results[1] as double?;
      _oemInfo = results[2] as Map<String, String>;
      _loading = false;
    });
  }

  Future<void> _updateConfig(ThermalGuardConfig next) async {
    setState(() => _config = next);
    await AndroidSystemBridge.saveConfig(next);
    PowerAutomationCoordinator.instance?.evaluateThermalGuardNow();
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final accent = isDark ? AppTheme.neonCyan : AppTheme.lightNeonCyan;
    final green = isDark ? AppTheme.neonGreen : AppTheme.lightNeonGreen;
    final amber = isDark ? AppTheme.neonAmber : AppTheme.lightNeonAmber;
    final muted = isDark ? AppTheme.textMuted : AppTheme.lightTextMuted;
    final surface = Theme.of(context).cardColor;

    final manufacturer = _oemInfo['manufacturer'] ?? '';
    final model = _oemInfo['model'] ?? '';
    final deviceLabel = [manufacturer, model]
        .where((s) => s.trim().isNotEmpty)
        .join(' ');

    return Scaffold(
      appBar: AppBar(
        title: const Text('Android Power & Thermal Guard'),
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : ListView(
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
                            Icon(Icons.thermostat_rounded, color: amber),
                            const SizedBox(width: 10),
                            const Expanded(
                              child: Text(
                                'Battery & Thermal Protection',
                                style: TextStyle(
                                  fontSize: 16,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ),
                            if (_currentTempC != null)
                              Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 8,
                                  vertical: 3,
                                ),
                                decoration: BoxDecoration(
                                  color: (_currentTempC! >=
                                              _config.maxBatteryTempC
                                          ? amber
                                          : green)
                                      .withValues(alpha: 0.16),
                                  borderRadius: BorderRadius.circular(99),
                                ),
                                child: Text(
                                  '${_currentTempC!.toStringAsFixed(1)}°C',
                                  style: TextStyle(
                                    fontSize: 11,
                                    fontWeight: FontWeight.w800,
                                    color: _currentTempC! >=
                                            _config.maxBatteryTempC
                                        ? amber
                                        : green,
                                  ),
                                ),
                              ),
                          ],
                        ),
                        const SizedBox(height: 8),
                        SwitchListTile(
                          contentPadding: EdgeInsets.zero,
                          title: const Text('Enable Thermal & Battery Guard'),
                          subtitle: Text(
                            'Automatically throttle downloads when battery heats up or runs low',
                            style: TextStyle(fontSize: 12, color: muted),
                          ),
                          value: _config.enabled,
                          onChanged: (v) =>
                              _updateConfig(_config.copyWith(enabled: v)),
                        ),
                        if (_config.enabled) ...[
                          const SizedBox(height: 6),
                          Row(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [
                              const Text('Throttle Temperature'),
                              Text(
                                '${_config.maxBatteryTempC.toStringAsFixed(0)}°C',
                                style: TextStyle(
                                  fontWeight: FontWeight.w700,
                                  color: amber,
                                ),
                              ),
                            ],
                          ),
                          Slider(
                            min: 36,
                            max: 46,
                            divisions: 10,
                            value: _config.maxBatteryTempC.clamp(36.0, 46.0),
                            onChanged: (v) => _updateConfig(
                              _config.copyWith(maxBatteryTempC: v),
                            ),
                          ),
                          Row(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [
                              const Text('Pause Below Battery %'),
                              Text(
                                _config.minBatteryPercent == 0
                                    ? 'Off'
                                    : '${_config.minBatteryPercent}%',
                                style: TextStyle(
                                  fontWeight: FontWeight.w700,
                                  color: accent,
                                ),
                              ),
                            ],
                          ),
                          Slider(
                            min: 0,
                            max: 40,
                            divisions: 8,
                            value:
                                _config.minBatteryPercent.toDouble().clamp(0, 40),
                            onChanged: (v) => _updateConfig(
                              _config.copyWith(minBatteryPercent: v.round()),
                            ),
                          ),
                          SwitchListTile(
                            contentPadding: EdgeInsets.zero,
                            title: const Text('Download While Charging Only'),
                            subtitle: Text(
                              'Pause active queue automatically when unplugged',
                              style: TextStyle(fontSize: 12, color: muted),
                            ),
                            value: _config.chargeOnlyMode,
                            onChanged: (v) => _updateConfig(
                              _config.copyWith(chargeOnlyMode: v),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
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
                            Icon(Icons.photo_library_outlined, color: accent),
                            const SizedBox(width: 10),
                            const Text(
                              'System Integration',
                              style: TextStyle(
                                fontSize: 16,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 8),
                        SwitchListTile(
                          contentPadding: EdgeInsets.zero,
                          title: const Text('Instant Gallery Indexing'),
                          subtitle: Text(
                            'Trigger Android MediaScanner on completed videos, photos & audio',
                            style: TextStyle(fontSize: 12, color: muted),
                          ),
                          value: _config.autoScanMedia,
                          onChanged: (v) =>
                              _updateConfig(_config.copyWith(autoScanMedia: v)),
                        ),
                        const SizedBox(height: 8),
                        ListTile(
                          contentPadding: EdgeInsets.zero,
                          leading: Icon(Icons.shield_outlined, color: green),
                          title: const Text('OEM Background / Auto-Start'),
                          subtitle: Text(
                            deviceLabel.isNotEmpty
                                ? 'Detected $deviceLabel — allow background execution to prevent overnight kills'
                                : 'Open manufacturer Auto-Start & background execution settings',
                            style: TextStyle(fontSize: 12, color: muted),
                          ),
                          trailing: FilledButton.tonal(
                            onPressed: () async {
                              final ok = await AndroidSystemBridge
                                  .openOemAutoStartSettings();
                              if (!context.mounted) return;
                              if (!ok) {
                                ThemedSnackbar.show(
                                  context,
                                  message:
                                      'Available on Android devices only',
                                  color: amber,
                                  icon: Icons.info_outline,
                                  isDarkMode: isDark,
                                );
                              }
                            },
                            child: const Text('Open'),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
    );
  }
}
