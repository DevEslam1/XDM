import 'package:material_ui/material_ui.dart';

import '../../../core/app_theme.dart';
import '../../../shared/design/dmx_tokens.dart';

enum HealthLevel {
  dead(AppTheme.neonRed, Icons.signal_cellular_off_rounded,
      'No seeds, no peers'),
  poor(AppTheme.neonOrange, Icons.signal_cellular_alt_1_bar_rounded,
      'Few peers, slow'),
  fair(AppTheme.neonAmber, Icons.signal_cellular_alt_2_bar_rounded,
      'Moderate availability'),
  good(AppTheme.neonGreen, Icons.signal_cellular_alt_rounded,
      'Good availability'),
  excellent(
      AppTheme.neonGreen, Icons.signal_cellular_alt_rounded, 'Excellent, fast');

  final Color color;
  final IconData icon;
  final String label;
  const HealthLevel(this.color, this.icon, this.label);
}

HealthLevel calculateHealth({
  required int seeds,
  required int peers,
  required double availability,
  required double distributedCopies,
  required double downloadRate,
}) {
  // If data is actively flowing or availability is positive, the torrent is NOT dead.
  if (seeds <= 0 && peers <= 0 && downloadRate <= 0 && availability <= 0) {
    return HealthLevel.dead;
  }

  // Effective copies: use direct availability/distributedCopies if positive;
  // otherwise estimate from seeds/peers.
  final effectiveCopies = availability > 0
      ? availability
      : (distributedCopies > 0
          ? distributedCopies
          : (seeds > 0 ? seeds.toDouble() : (peers > 0 ? 0.5 : 0.0)));

  if ((seeds >= 10 || effectiveCopies >= 10) && downloadRate > 100 * 1024) {
    return HealthLevel.excellent;
  }
  if (seeds >= 3 || effectiveCopies >= 3 || downloadRate > 20 * 1024) {
    return HealthLevel.good;
  }
  if (seeds > 0 || effectiveCopies >= 1.0 || downloadRate > 0 || peers >= 3) {
    return HealthLevel.fair;
  }
  return HealthLevel.poor;
}

class TorrentHealthIndicator extends StatelessWidget {
  final double availability;
  final double distributedCopies;
  final int seeds;
  final int peers;
  final double downloadRate;
  final bool isDark;

  const TorrentHealthIndicator({
    super.key,
    required this.availability,
    required this.distributedCopies,
    required this.seeds,
    required this.peers,
    this.downloadRate = 0.0,
    required this.isDark,
  });

  HealthLevel get _level => calculateHealth(
        seeds: seeds,
        peers: peers,
        availability: availability,
        distributedCopies: distributedCopies,
        downloadRate: downloadRate,
      );

  @override
  Widget build(BuildContext context) {
    final level = _level;
    final secondaryColor = AppTheme.textSecondaryOf(isDark);

    return Semantics(
      container: true,
      label: 'Swarm health: ${level.name}, ${level.label}',
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(
          color: level.color.withValues(alpha: isDark ? 0.13 : 0.09),
          borderRadius: BorderRadius.circular(DmxTokens.radiusFull),
          border: Border.all(
            color: level.color.withValues(alpha: isDark ? 0.34 : 0.28),
            width: DmxTokens.borderThin,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(level.icon, size: 14, color: level.color),
            const SizedBox(width: 6),
            Text(
              level.name.toUpperCase(),
              style: TextStyle(
                fontFamily: AppTheme.fontDisplay,
                color: level.color,
                fontSize: DmxTokens.textXs,
                fontWeight: FontWeight.w800,
                letterSpacing: 0.5,
              ),
            ),
            Container(
              width: 3,
              height: 3,
              margin: const EdgeInsets.symmetric(horizontal: 7),
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: level.color.withValues(alpha: 0.55),
              ),
            ),
            Flexible(
              child: Text(
                level.label,
                style: TextStyle(
                  fontFamily: AppTheme.fontBody,
                  color: secondaryColor,
                  fontSize: DmxTokens.textXs,
                  fontWeight: FontWeight.w500,
                ),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
