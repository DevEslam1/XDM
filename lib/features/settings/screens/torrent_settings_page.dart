import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../../core/app_theme.dart';
import '../../../core/services/torrent_seeding_manager.dart';
import '../../../core/services/torrent_service.dart';
import '../../../core/utils/haptic_helper.dart';
import '../../../core/utils/localization.dart';
import '../../../core/utils/responsive.dart';
import '../models/settings_search_entry.dart';
import '../provider/settings_provider.dart';
import '../widgets/settings_highlight_target.dart';
import '../widgets/settings_section_header.dart';
import '../widgets/settings_tiles.dart';
import 'rss_rules_screen.dart';

class TorrentSettingsPage extends StatelessWidget with HapticHelper {
  const TorrentSettingsPage({super.key});

  /// Gates incomplete/unwired torrent settings out of production UI until implemented.
  static const bool kShowExperimentalSettings = false;

  static List<SettingSearchEntry> searchEntries(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final isRtl = L10n.isRtl(context);
    final accent = isDark ? AppTheme.neonGreen : AppTheme.lightNeonGreen;
    final catTitle = isRtl ? 'التورنت' : 'Torrent';

    return [
      SettingSearchEntry(
        id: 'torrent.enable_dht',
        categoryTitle: catTitle,
        categoryIndex: 3,
        title: isRtl ? 'تمكين DHT' : 'Enable DHT (Distributed Hash Table)',
        subtitle: isRtl
            ? 'البحث عن الأقران بدون خادم تتبع مركزي'
            : 'Peer discovery via decentralized DHT network',
        keywords: const [
          'torrent',
          'dht',
          'distributed',
          'hash',
          'peers',
          'tracker'
        ],
        accentColor: accent,
        builder: (ctx) => Consumer<SettingsProvider>(
          builder: (ctx, s, _) => SwitchTile(
            accentColor: accent,
            title: isRtl ? 'تمكين DHT' : 'Enable DHT (Distributed Hash Table)',
            subtitle: isRtl
                ? 'البحث عن الأقران بدون خادم تتبع مركزي'
                : 'Peer discovery via decentralized DHT network',
            value: s.enableDht,
            onChanged: (val) {
              s.setEnableDht(val);
              TorrentService.reconfigureSession();
            },
          ),
        ),
      ),
      SettingSearchEntry(
        id: 'torrent.enable_upnp',
        categoryTitle: catTitle,
        categoryIndex: 3,
        title: isRtl ? 'تمكين UPnP' : 'Enable UPnP Port Mapping',
        subtitle: isRtl
            ? 'فتح المنافذ تلقائياً في الراوتر'
            : 'Automatic router port forwarding via UPnP',
        keywords: const ['torrent', 'upnp', 'port', 'forward', 'router'],
        accentColor: accent,
        builder: (ctx) => Consumer<SettingsProvider>(
          builder: (ctx, s, _) => SwitchTile(
            accentColor: accent,
            title: isRtl ? 'تمكين UPnP' : 'Enable UPnP Port Mapping',
            subtitle: isRtl
                ? 'فتح المنافذ تلقائياً في الراوتر'
                : 'Automatic router port forwarding via UPnP',
            value: s.enableUpnp,
            onChanged: (val) {
              s.setEnableUpnp(val);
              TorrentService.reconfigureSession();
            },
          ),
        ),
      ),
      if (TorrentService.natPmpSupported)
        SettingSearchEntry(
          id: 'torrent.enable_nat_pmp',
          categoryTitle: catTitle,
          categoryIndex: 3,
          title: isRtl ? 'تمكين NAT-PMP' : 'Enable NAT-PMP',
          subtitle: isRtl
              ? 'توجيه المنافذ لأجهزة الراوتر المدعومة'
              : 'NAT Port Mapping Protocol for Apple/supported routers',
          keywords: const ['torrent', 'nat', 'nat-pmp', 'port', 'router'],
          accentColor: accent,
          builder: (ctx) => Consumer<SettingsProvider>(
            builder: (ctx, s, _) => SwitchTile(
              accentColor: accent,
              title: isRtl ? 'تمكين NAT-PMP' : 'Enable NAT-PMP',
              subtitle: isRtl
                  ? 'توجيه المنافذ لأجهزة الراوتر المدعومة'
                  : 'NAT Port Mapping Protocol for Apple/supported routers',
              value: s.enableNatPmp,
              onChanged: (val) {
                s.setEnableNatPmp(val);
                TorrentService.reconfigureSession();
              },
            ),
          ),
        ),
      if (kShowExperimentalSettings && TorrentService.localPeerDiscoverySupported)
        SettingSearchEntry(
          id: 'torrent.enable_lpd',
          categoryTitle: catTitle,
          categoryIndex: 3,
          title: isRtl ? 'تمكين LPD' : 'Enable LPD (Local Peer Discovery)',
          subtitle: isRtl
              ? 'اكتشاف الأقران المتاحين على الشبكة المحلية'
              : 'Discover peers on local area network',
          keywords: const ['torrent', 'lpd', 'local', 'peer', 'lan'],
          accentColor: accent,
          builder: (ctx) => Consumer<SettingsProvider>(
            builder: (ctx, s, _) => SwitchTile(
              accentColor: accent,
              title: isRtl ? 'تمكين LPD' : 'Enable LPD (Local Peer Discovery)',
              subtitle: isRtl
                  ? 'اكتشاف الأقران المتاحين على الشبكة المحلية'
                  : 'Discover peers on local area network',
              value: s.enableLpd,
              onChanged: (val) => s.setEnableLpd(val),
            ),
          ),
        ),
      if (kShowExperimentalSettings && TorrentService.peerExchangeSupported)
        SettingSearchEntry(
          id: 'torrent.enable_pex',
          categoryTitle: catTitle,
          categoryIndex: 3,
          title: isRtl ? 'تمكين PEX' : 'Enable PEX (Peer Exchange)',
          subtitle: isRtl
              ? 'تبادل الأقران مباشرة مع المتصلين'
              : 'Exchange peer list directly with connected swarm peers',
          keywords: const ['torrent', 'pex', 'peer', 'exchange', 'swarm'],
          accentColor: accent,
          builder: (ctx) => Consumer<SettingsProvider>(
            builder: (ctx, s, _) => SwitchTile(
              accentColor: accent,
              title: isRtl ? 'تمكين PEX' : 'Enable PEX (Peer Exchange)',
              subtitle: isRtl
                  ? 'تبادل الأقران مباشرة مع المتصلين'
                  : 'Exchange peer list directly with connected swarm peers',
              value: s.enablePex,
              onChanged: (val) => s.setEnablePex(val),
            ),
          ),
        ),
      SettingSearchEntry(
        id: 'torrent.force_encryption',
        categoryTitle: catTitle,
        categoryIndex: 3,
        title: isRtl ? 'إجبار التشفير' : 'Force Encryption',
        subtitle: isRtl
            ? 'تشفير الاتصالات لحماية الخصوصية وتجاوز حجب ISP'
            : 'Require protocol encryption to prevent ISP throttling',
        keywords: const ['torrent', 'encryption', 'encrypt', 'isp', 'privacy'],
        accentColor: accent,
        builder: (ctx) => Consumer<SettingsProvider>(
          builder: (ctx, s, _) => SwitchTile(
            accentColor: accent,
            title: isRtl ? 'إجبار التشفير' : 'Force Encryption',
            subtitle: isRtl
                ? 'تشفير الاتصالات لحماية الخصوصية وتجاوز حجب ISP'
                : 'Require protocol encryption to prevent ISP throttling',
            value: s.forceEncrypt,
            onChanged: (val) {
              s.setForceEncrypt(val);
              TorrentService.reconfigureSession();
            },
          ),
        ),
      ),
      if (TorrentService.sequentialDownloadSupported)
        SettingSearchEntry(
          id: 'torrent.sequential_download',
          categoryTitle: catTitle,
          categoryIndex: 3,
          title: isRtl ? 'التحميل المتسلسل' : 'Sequential Download',
          subtitle: isRtl
              ? 'تحميل القطع بترتيب متسلسل لمعاينة الفيديو أثناء التحميل'
              : 'Download pieces linearly start-to-end for video streaming',
          keywords: const [
            'torrent',
            'sequential',
            'stream',
            'video',
            'linear'
          ],
          accentColor: accent,
          builder: (ctx) => Consumer<SettingsProvider>(
            builder: (ctx, s, _) => SwitchTile(
              accentColor: accent,
              title: isRtl ? 'التحميل المتسلسل' : 'Sequential Download',
              subtitle: isRtl
                  ? 'تحميل القطع بترتيب متسلسل لمعاينة الفيديو أثناء التحميل'
                  : 'Download pieces linearly start-to-end for video streaming',
              value: s.sequentialDownload,
              onChanged: (val) {
                s.setSequentialDownload(val);
                TorrentService.reconfigureSession();
              },
            ),
          ),
        ),
      SettingSearchEntry(
        id: 'torrent.enable_utp',
        categoryTitle: catTitle,
        categoryIndex: 3,
        title: 'Enable uTP Protocol',
        subtitle: 'Micro Transport Protocol for congestion control',
        keywords: const ['torrent', 'utp', 'udp', 'congestion', 'protocol'],
        accentColor: accent,
        builder: (ctx) => Consumer<SettingsProvider>(
          builder: (ctx, s, _) => SwitchTile(
            accentColor: accent,
            title: 'Enable uTP Protocol',
            subtitle: 'Micro Transport Protocol for congestion control',
            value: s.enableUtp,
            onChanged: (val) {
              s.setEnableUtp(val);
              TorrentService.reconfigureSession();
            },
          ),
        ),
      ),
      if (TorrentService.localPeerDiscoverySupported)
        SettingSearchEntry(
          id: 'torrent.enable_lsd',
          categoryTitle: catTitle,
          categoryIndex: 3,
          title: 'Enable LSD (Local Service Discovery)',
          subtitle: 'Discover local subnet BitTorrent clients',
          keywords: const ['torrent', 'lsd', 'local', 'subnet', 'discovery'],
          accentColor: accent,
          builder: (ctx) => Consumer<SettingsProvider>(
            builder: (ctx, s, _) => SwitchTile(
              accentColor: accent,
              title: 'Enable LSD (Local Service Discovery)',
              subtitle: 'Discover local subnet BitTorrent clients',
              value: s.enableLsd,
              onChanged: (val) {
                s.setEnableLsd(val);
                TorrentService.reconfigureSession();
              },
            ),
          ),
        ),
      SettingSearchEntry(
        id: 'torrent.global_connection_limit',
        categoryTitle: catTitle,
        categoryIndex: 3,
        title: isRtl ? 'أقصى عدد للاتصالات' : 'Global Connection Limit',
        subtitle:
            isRtl ? 'الحد الأقصى لاتصالات الأقران' : 'Maximum peer connections',
        keywords: const ['torrent', 'connections', 'peers', 'limit'],
        accentColor: accent,
        builder: (ctx) => Consumer<SettingsProvider>(
          builder: (ctx, s, _) => SliderTile(
            accentColor: accent,
            title: isRtl ? 'أقصى عدد للاتصالات' : 'Global Connection Limit',
            subtitle: '${s.torrentConnectionsLimit} peers',
            value: s.torrentConnectionsLimit.toDouble(),
            min: 10,
            max: 1000,
            divisions: 99,
            onChanged: (val) => s.setTorrentConnectionsLimit(val.round()),
            onChangeEnd: (_) => TorrentService.reconfigureSession(),
          ),
        ),
      ),
      if (TorrentService.perTorrentConnectionLimitSupported)
        SettingSearchEntry(
          id: 'torrent.max_connections_per_torrent',
          categoryTitle: catTitle,
          categoryIndex: 3,
          title: 'Max Connections per Torrent',
          subtitle: 'Maximum peer connections per individual torrent',
          keywords: const ['torrent', 'connections', 'peers', 'per torrent'],
          accentColor: accent,
          builder: (ctx) => Consumer<SettingsProvider>(
            builder: (ctx, s, _) => SliderTile(
              accentColor: accent,
              title: 'Max Connections per Torrent',
              subtitle: '${s.maxPeerConnectionsPerTorrent} peers',
              value: s.maxPeerConnectionsPerTorrent.toDouble(),
              min: 5,
              max: 500,
              divisions: 99,
              onChanged: (val) =>
                  s.setMaxPeerConnectionsPerTorrent(val.round()),
              onChangeEnd: (_) => TorrentService.reconfigureSession(),
            ),
          ),
        ),
      SettingSearchEntry(
        id: 'torrent.global_seeding',
        categoryTitle: catTitle,
        categoryIndex: 3,
        title: isRtl ? 'تفعيل رفع التورنت (Seeding)' : 'Global Torrent Seeding',
        subtitle: isRtl
            ? 'مشاركة القطع المحملة مع شبكة التورنت'
            : 'Upload completed pieces to support swarm health',
        keywords: const ['torrent', 'seed', 'seeding', 'upload', 'swarm'],
        accentColor: accent,
        builder: (ctx) => Consumer<SettingsProvider>(
          builder: (ctx, s, _) => SwitchTile(
            accentColor: accent,
            title: isRtl
                ? 'تفعيل رفع التورنت (Seeding)'
                : 'Global Torrent Seeding',
            subtitle: isRtl
                ? 'مشاركة القطع المحملة مع شبكة التورنت'
                : 'Upload completed pieces to support swarm health',
            value: s.globalTorrentSeeding,
            onChanged: (val) {
              s.setGlobalTorrentSeeding(val);
              TorrentSeedingManager.instance.checkSeedingPolicies();
            },
          ),
        ),
      ),
      SettingSearchEntry(
        id: 'torrent.seed_only_when_charging',
        categoryTitle: catTitle,
        categoryIndex: 3,
        title: 'Seed Only When Charging',
        subtitle: 'Pause seeding when running on battery',
        keywords: const ['torrent', 'seed', 'seeding', 'charging', 'battery'],
        accentColor: accent,
        builder: (ctx) => Consumer<SettingsProvider>(
          builder: (ctx, s, _) => SwitchTile(
            accentColor: accent,
            title: 'Seed Only When Charging',
            subtitle: 'Pause seeding when running on battery',
            value: s.seedOnlyWhenCharging,
            onChanged: (val) {
              s.setSeedOnlyWhenCharging(val);
              TorrentSeedingManager.instance.checkSeedingPolicies();
            },
          ),
        ),
      ),
      SettingSearchEntry(
        id: 'torrent.seed_only_on_wifi',
        categoryTitle: catTitle,
        categoryIndex: 3,
        title: 'Seed Only On Wi-Fi',
        subtitle: 'Prevent seeding over cellular data',
        keywords: const ['torrent', 'seed', 'seeding', 'wifi', 'cellular'],
        accentColor: accent,
        builder: (ctx) => Consumer<SettingsProvider>(
          builder: (ctx, s, _) => SwitchTile(
            accentColor: accent,
            title: 'Seed Only On Wi-Fi',
            subtitle: 'Prevent seeding over cellular data',
            value: s.seedOnlyOnWifi,
            onChanged: (val) {
              s.setSeedOnlyOnWifi(val);
              TorrentSeedingManager.instance.checkSeedingPolicies();
            },
          ),
        ),
      ),
      SettingSearchEntry(
        id: 'torrent.limit_seeding_speed',
        categoryTitle: catTitle,
        categoryIndex: 3,
        title: isRtl ? 'تقييد سرعة الرفع' : 'Limit Seeding Speed',
        subtitle: isRtl
            ? 'تحديد الحد الأقصى لسرعة رفع التورنت'
            : 'Cap total upload bandwidth for seeding torrents',
        keywords: const [
          'torrent',
          'seed',
          'upload',
          'speed',
          'limit',
          'bandwidth'
        ],
        accentColor: accent,
        builder: (ctx) => Consumer<SettingsProvider>(
          builder: (ctx, s, _) => SwitchTile(
            accentColor: accent,
            title: isRtl ? 'تقييد سرعة الرفع' : 'Limit Seeding Speed',
            subtitle: isRtl
                ? 'تحديد الحد الأقصى لسرعة رفع التورنت'
                : 'Cap total upload bandwidth for seeding torrents',
            value: s.globalTorrentSeedingLimited,
            onChanged: (val) => s.setGlobalTorrentSeedingLimited(val),
          ),
        ),
      ),
      SettingSearchEntry(
        id: 'torrent.max_upload_speed',
        categoryTitle: catTitle,
        categoryIndex: 3,
        title: isRtl ? 'أقصى سرعة رفع (KB/s)' : 'Max Upload Speed (KB/s)',
        subtitle: isRtl
            ? 'الحد الأقصى لسرعة رفع التورنت'
            : 'Maximum torrent upload speed',
        keywords: const ['torrent', 'upload', 'speed', 'kbps', 'seeding'],
        accentColor: accent,
        builder: (ctx) => Consumer<SettingsProvider>(
          builder: (ctx, s, _) => SliderTile(
            accentColor: accent,
            title: isRtl ? 'أقصى سرعة رفع (KB/s)' : 'Max Upload Speed (KB/s)',
            subtitle: s.globalTorrentSeedingLimited
                ? '${s.globalTorrentSeedingLimitKbps} KB/s'
                : (isRtl
                    ? 'فعّل تقييد سرعة الرفع أولاً'
                    : 'Enable Limit Seeding Speed first'),
            value: s.globalTorrentSeedingLimitKbps.toDouble(),
            min: 100,
            max: 10000,
            divisions: 99,
            onChanged: s.globalTorrentSeedingLimited
                ? (val) => s.setGlobalTorrentSeedingLimitKbps(val.round())
                : null,
          ),
        ),
      ),
      SettingSearchEntry(
        id: 'torrent.queue_torrents',
        categoryTitle: catTitle,
        categoryIndex: 3,
        title: isRtl ? 'جدولة دور التورنت' : 'Queue Torrents',
        subtitle: isRtl
            ? 'الالتزام بالحدود القصوى للتحميل والرفع المتزامن'
            : 'Enforce active torrent & seed concurrency limits',
        keywords: const ['torrent', 'queue', 'concurrency', 'active'],
        accentColor: accent,
        builder: (ctx) => Consumer<SettingsProvider>(
          builder: (ctx, s, _) => SwitchTile(
            accentColor: accent,
            title: isRtl ? 'جدولة دور التورنت' : 'Queue Torrents',
            subtitle: isRtl
                ? 'الالتزام بالحدود القصوى للتحميل والرفع المتزامن'
                : 'Enforce active torrent & seed concurrency limits',
            value: s.queueTorrents,
            onChanged: (val) => s.setQueueTorrents(val),
          ),
        ),
      ),
      SettingSearchEntry(
        id: 'torrent.max_active_torrents',
        categoryTitle: catTitle,
        categoryIndex: 3,
        title: isRtl ? 'أقصى تورنت نشط' : 'Max Active Torrents',
        subtitle: isRtl
            ? 'الحد الأقصى لملفات التورنت النشطة'
            : 'Maximum active torrents',
        keywords: const ['torrent', 'active', 'max', 'queue'],
        accentColor: accent,
        builder: (ctx) => Consumer<SettingsProvider>(
          builder: (ctx, s, _) => DropdownTile<int>(
            accentColor: accent,
            title: isRtl ? 'أقصى تورنت نشط' : 'Max Active Torrents',
            subtitle: '${s.maxActiveTorrents} active',
            value: s.maxActiveTorrents,
            items: const [1, 2, 3, 5, 10, 20, 50],
            onChanged: (val) {
              if (val != null) s.setMaxActiveTorrents(val);
            },
          ),
        ),
      ),
      SettingSearchEntry(
        id: 'torrent.max_active_downloads',
        categoryTitle: catTitle,
        categoryIndex: 3,
        title: isRtl ? 'أقصى تحميلات تورنت نشطة' : 'Max Active Downloads',
        subtitle: isRtl
            ? 'الحد الأقصى لتحميلات التورنت'
            : 'Maximum active torrent downloads',
        keywords: const ['torrent', 'active', 'downloads', 'queue'],
        accentColor: accent,
        builder: (ctx) => Consumer<SettingsProvider>(
          builder: (ctx, s, _) => DropdownTile<int>(
            accentColor: accent,
            title: isRtl ? 'أقصى تحميلات تورنت نشطة' : 'Max Active Downloads',
            subtitle: '${s.maxActiveDownloads} downloading',
            value: s.maxActiveDownloads,
            items: const [1, 2, 3, 5, 10, 20],
            onChanged: (val) {
              if (val != null) s.setMaxActiveDownloads(val);
            },
          ),
        ),
      ),
      SettingSearchEntry(
        id: 'torrent.max_active_seeds',
        categoryTitle: catTitle,
        categoryIndex: 3,
        title: isRtl ? 'أقصى عملية رفع نشطة' : 'Max Active Seeds',
        subtitle:
            isRtl ? 'الحد الأقصى لعمليات الرفع النشطة' : 'Maximum active seeds',
        keywords: const ['torrent', 'active', 'seeds', 'seeding', 'queue'],
        accentColor: accent,
        builder: (ctx) => Consumer<SettingsProvider>(
          builder: (ctx, s, _) => DropdownTile<int>(
            accentColor: accent,
            title: isRtl ? 'أقصى عملية رفع نشطة' : 'Max Active Seeds',
            subtitle: '${s.maxActiveSeeds} seeding',
            value: s.maxActiveSeeds,
            items: const [0, 1, 2, 3, 5, 10, 20],
            onChanged: (val) {
              if (val != null) s.setMaxActiveSeeds(val);
            },
          ),
        ),
      ),
      SettingSearchEntry(
        id: 'torrent.share_ratio_limit',
        categoryTitle: catTitle,
        categoryIndex: 3,
        title: isRtl ? 'حد نسبة المشاركة (Share Ratio)' : 'Share Ratio Limit',
        subtitle: isRtl
            ? 'الحد الأقصى لنسبة المشاركة'
            : 'Maximum seeding share ratio',
        keywords: const ['torrent', 'share', 'ratio', 'seeding'],
        accentColor: accent,
        builder: (ctx) => Consumer<SettingsProvider>(
          builder: (ctx, s, _) => SliderTile(
            accentColor: accent,
            title:
                isRtl ? 'حد نسبة المشاركة (Share Ratio)' : 'Share Ratio Limit',
            subtitle: 'Ratio: ${s.shareRatioLimit.toStringAsFixed(1)}x',
            value: s.shareRatioLimit,
            min: 0.5,
            max: 10.0,
            divisions: 19,
            onChanged: (val) => s.setShareRatioLimit(val),
            onChangeEnd: (_) =>
                TorrentSeedingManager.instance.checkSeedingPolicies(),
          ),
        ),
      ),
      SettingSearchEntry(
        id: 'torrent.max_seeding_time',
        categoryTitle: catTitle,
        categoryIndex: 3,
        title: isRtl ? 'أقصى زمن للرفع' : 'Max Seeding Time',
        subtitle:
            isRtl ? 'المدة القصوى لرفع التورنت' : 'Maximum seeding duration',
        keywords: const ['torrent', 'seeding', 'time', 'minutes', 'hours'],
        accentColor: accent,
        builder: (ctx) => Consumer<SettingsProvider>(
          builder: (ctx, s, _) => DropdownTile<int>(
            accentColor: accent,
            title: isRtl ? 'أقصى زمن للرفع' : 'Max Seeding Time',
            subtitle: s.maxSeedingTimeMinutes == 0
                ? (isRtl ? 'غير محدود' : 'Unlimited (0 mins)')
                : '${s.maxSeedingTimeMinutes} minutes',
            value: s.maxSeedingTimeMinutes,
            items: const [0, 15, 30, 60, 120, 240, 1440],
            itemLabels: const {
              0: 'UNLIMITED',
              15: '15 MINS',
              30: '30 MINS',
              60: '1 HOUR',
              120: '2 HOURS',
              240: '4 HOURS',
              1440: '24 HOURS',
            },
            onChanged: (val) {
              if (val != null) {
                s.setMaxSeedingTime(val);
                TorrentSeedingManager.instance.checkSeedingPolicies();
              }
            },
          ),
        ),
      ),
      SettingSearchEntry(
        id: 'torrent.min_seeding_time',
        categoryTitle: catTitle,
        categoryIndex: 3,
        title: isRtl ? 'أدنى زمن للرفع' : 'Min Seeding Time',
        subtitle: isRtl ? 'الحد الأدنى لوقت الرفع' : 'Minimum seeding duration',
        keywords: const ['torrent', 'seeding', 'time', 'min', 'minutes'],
        accentColor: accent,
        builder: (ctx) => Consumer<SettingsProvider>(
          builder: (ctx, s, _) => DropdownTile<int>(
            accentColor: accent,
            title: isRtl ? 'أدنى زمن للرفع' : 'Min Seeding Time',
            subtitle: s.minSeedTimeMinutes == 0
                ? (isRtl ? 'بدون حد أدنى' : 'No minimum (0 mins)')
                : '${s.minSeedTimeMinutes} minutes',
            value: s.minSeedTimeMinutes,
            items: const [0, 15, 30, 60, 120, 240, 1440, 10080],
            itemLabels: const {
              0: 'NONE',
              15: '15 MINS',
              30: '30 MINS',
              60: '1 HOUR',
              120: '2 HOURS',
              240: '4 HOURS',
              1440: '24 HOURS',
              10080: '7 DAYS',
            },
            onChanged: (val) {
              if (val != null) {
                s.setMinSeedTime(val);
                TorrentSeedingManager.instance.checkSeedingPolicies();
              }
            },
          ),
        ),
      ),
      if (kShowExperimentalSettings)
        SettingSearchEntry(
          id: 'torrent.disk_cache_size',
          categoryTitle: catTitle,
          categoryIndex: 3,
          title: 'Disk Cache Size (MB)',
          subtitle: 'Torrent disk cache size in megabytes',
          keywords: const ['torrent', 'disk', 'cache', 'memory', 'mb'],
          accentColor: accent,
          builder: (ctx) => Consumer<SettingsProvider>(
            builder: (ctx, s, _) => SliderTile(
              accentColor: accent,
              title: 'Disk Cache Size (MB)',
              subtitle: '${s.diskCacheSizeMb} MB',
              value: s.diskCacheSizeMb.toDouble(),
              min: 64,
              max: 2048,
              divisions: 31,
              onChanged: (val) => s.setDiskCacheSizeMb(val.round()),
              onChangeEnd: (_) => TorrentService.reconfigureSession(),
            ),
          ),
        ),
      if (kShowExperimentalSettings && TorrentService.ipFilterSupported)
        SettingSearchEntry(
          id: 'torrent.ip_filter',
          categoryTitle: catTitle,
          categoryIndex: 3,
          title: 'Enable IP Filter / Blocklist',
          subtitle: 'Block known bad/malicious peers via P2P blocklist',
          keywords: const ['torrent', 'ip', 'filter', 'blocklist', 'privacy'],
          accentColor: accent,
          builder: (ctx) => Consumer<SettingsProvider>(
            builder: (ctx, s, _) => SwitchTile(
              accentColor: accent,
              title: 'Enable IP Filter / Blocklist',
              subtitle: 'Block known bad/malicious peers via P2P blocklist',
              value: s.enableIpFilter,
              onChanged: (val) => s.setEnableIpFilter(val),
            ),
          ),
        ),
      if (TorrentService.anonymousModeSupported)
        SettingSearchEntry(
          id: 'torrent.anonymous_mode',
          categoryTitle: catTitle,
          categoryIndex: 3,
          title: 'Anonymous Mode',
          subtitle: 'Conceal client identity & user-agent strings',
          keywords: const ['torrent', 'anonymous', 'privacy', 'identity'],
          accentColor: accent,
          builder: (ctx) => Consumer<SettingsProvider>(
            builder: (ctx, s, _) => SwitchTile(
              accentColor: accent,
              title: 'Anonymous Mode',
              subtitle: 'Conceal client identity & user-agent strings',
              value: s.enableAnonymousMode,
              onChanged: (val) {
                s.setEnableAnonymousMode(val);
                TorrentService.reconfigureSession();
              },
            ),
          ),
        ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final settings = context.watch<SettingsProvider>();
    final isDark = settings.isDarkMode;
    final isRtl = L10n.isRtl(context);
    final accent = isDark ? AppTheme.neonGreen : AppTheme.lightNeonGreen;

    return SingleChildScrollView(
      physics: const BouncingScrollPhysics(),
      padding: EdgeInsetsDirectional.only(
        start: 12.0,
        end: 12.0,
        top: 16.0,
        bottom: isTablet(context) ? 108.0 : 88.0,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SettingsSectionHeader(
            title: isRtl ? 'جلسة التورنت والبروتوكولات' : 'Session & Protocols',
            accentColor: accent,
            isDark: isDark,
          ),
          SettingsSectionGroup(
            accentColor: accent,
            children: [
              SettingsHighlightTarget(
                settingId: 'torrent.enable_dht',
                child: SwitchTile(
                  accentColor: accent,
                  title: isRtl
                      ? 'تمكين DHT'
                      : 'Enable DHT (Distributed Hash Table)',
                  subtitle: isRtl
                      ? 'البحث عن الأقران بدون خادم تتبع مركزي'
                      : 'Peer discovery via decentralized DHT network',
                  value: settings.enableDht,
                  onChanged: (val) {
                    settings.setEnableDht(val);
                    TorrentService.reconfigureSession();
                    triggerHaptic(settings);
                  },
                ),
              ),
              SwitchTile(
                accentColor: accent,
                title: isRtl ? 'تمكين UPnP' : 'Enable UPnP Port Mapping',
                subtitle: isRtl
                    ? 'فتح المنافذ تلقائياً في الراوتر'
                    : 'Automatic router port forwarding via UPnP',
                value: settings.enableUpnp,
                onChanged: (val) {
                  settings.setEnableUpnp(val);
                  TorrentService.reconfigureSession();
                  triggerHaptic(settings);
                },
              ),
              if (TorrentService.natPmpSupported)
                SwitchTile(
                  accentColor: accent,
                  title: isRtl ? 'تمكين NAT-PMP' : 'Enable NAT-PMP',
                  subtitle: isRtl
                      ? 'توجيه المنافذ لأجهزة الراوتر المدعومة'
                      : 'NAT Port Mapping Protocol for Apple/supported routers',
                  value: settings.enableNatPmp,
                  onChanged: (val) {
                    settings.setEnableNatPmp(val);
                    TorrentService.reconfigureSession();
                    triggerHaptic(settings);
                  },
                ),
              if (kShowExperimentalSettings &&
                  TorrentService.localPeerDiscoverySupported)
                SwitchTile(
                  accentColor: accent,
                  title:
                      isRtl ? 'تمكين LPD' : 'Enable LPD (Local Peer Discovery)',
                  subtitle: isRtl
                      ? 'اكتشاف الأقران المتاحين على الشبكة المحلية'
                      : 'Discover peers on local area network',
                  value: settings.enableLpd,
                  onChanged: (val) {
                    settings.setEnableLpd(val);
                    triggerHaptic(settings);
                  },
                ),
              if (kShowExperimentalSettings && TorrentService.peerExchangeSupported)
                SwitchTile(
                  accentColor: accent,
                  title: isRtl ? 'تمكين PEX' : 'Enable PEX (Peer Exchange)',
                  subtitle: isRtl
                      ? 'تبادل الأقران مباشرة مع المتصلين'
                      : 'Exchange peer list directly with connected swarm peers',
                  value: settings.enablePex,
                  onChanged: (val) {
                    settings.setEnablePex(val);
                    triggerHaptic(settings);
                  },
                ),
              SwitchTile(
                accentColor: accent,
                title: isRtl ? 'إجبار التشفير' : 'Force Encryption',
                subtitle: isRtl
                    ? 'تشفير الاتصالات لحماية الخصوصية وتجاوز حجب ISP'
                    : 'Require protocol encryption to prevent ISP throttling',
                value: settings.forceEncrypt,
                onChanged: (val) {
                  settings.setForceEncrypt(val);
                  TorrentService.reconfigureSession();
                  triggerHaptic(settings);
                },
              ),
              if (TorrentService.sequentialDownloadSupported)
                SwitchTile(
                  accentColor: accent,
                  title: isRtl ? 'التحميل المتسلسل' : 'Sequential Download',
                  subtitle: isRtl
                      ? 'تحميل القطع بترتيب متسلسل لمعاينة الفيديو أثناء التحميل'
                      : 'Download pieces linearly start-to-end for video streaming',
                  value: settings.sequentialDownload,
                  onChanged: (val) {
                    settings.setSequentialDownload(val);
                    TorrentService.reconfigureSession();
                    triggerHaptic(settings);
                  },
                ),
              SwitchTile(
                accentColor: accent,
                title: 'Enable uTP Protocol',
                subtitle: 'Micro Transport Protocol for congestion control',
                value: settings.enableUtp,
                onChanged: (val) {
                  settings.setEnableUtp(val);
                  TorrentService.reconfigureSession();
                  triggerHaptic(settings);
                },
              ),
              if (TorrentService.localPeerDiscoverySupported)
                SwitchTile(
                  accentColor: accent,
                  title: 'Enable LSD (Local Service Discovery)',
                  subtitle: 'Discover local subnet BitTorrent clients',
                  value: settings.enableLsd,
                  onChanged: (val) {
                    settings.setEnableLsd(val);
                    TorrentService.reconfigureSession();
                    triggerHaptic(settings);
                  },
                ),
              SliderTile(
                accentColor: accent,
                title: isRtl ? 'أقصى عدد للاتصالات' : 'Global Connection Limit',
                subtitle: '${settings.torrentConnectionsLimit} peers',
                value: settings.torrentConnectionsLimit.toDouble(),
                min: 10,
                max: 1000,
                divisions: 99,
                onChanged: (val) {
                  settings.setTorrentConnectionsLimit(val.round());
                },
                onChangeEnd: (_) => TorrentService.reconfigureSession(),
              ),
              if (TorrentService.perTorrentConnectionLimitSupported)
                SliderTile(
                  accentColor: accent,
                  title: 'Max Connections per Torrent',
                  subtitle: '${settings.maxPeerConnectionsPerTorrent} peers',
                  value: settings.maxPeerConnectionsPerTorrent.toDouble(),
                  min: 5,
                  max: 500,
                  divisions: 99,
                  onChanged: (val) {
                    settings.setMaxPeerConnectionsPerTorrent(val.round());
                  },
                  onChangeEnd: (_) => TorrentService.reconfigureSession(),
                ),
            ],
          ),
          const SizedBox(height: 12),
          SettingsSectionHeader(
            title: isRtl ? 'إدارة الدور والرفع (Seeding)' : 'Queue & Seeding',
            accentColor: accent,
            isDark: isDark,
          ),
          SettingsSectionGroup(
            accentColor: accent,
            children: [
              SwitchTile(
                accentColor: accent,
                title: isRtl
                    ? 'تفعيل رفع التورنت (Seeding)'
                    : 'Global Torrent Seeding',
                subtitle: isRtl
                    ? 'مشاركة القطع المحملة مع شبكة التورنت'
                    : 'Upload completed pieces to support swarm health',
                value: settings.globalTorrentSeeding,
                onChanged: (val) {
                  settings.setGlobalTorrentSeeding(val);
                  // Apply the master switch immediately: when turned off this
                  // stops active seeds without waiting for the periodic tick.
                  TorrentSeedingManager.instance.checkSeedingPolicies();
                  triggerHaptic(settings);
                },
              ),
              SwitchTile(
                accentColor: accent,
                title: 'Seed Only When Charging',
                subtitle: 'Pause seeding when running on battery',
                value: settings.seedOnlyWhenCharging,
                onChanged: (val) {
                  settings.setSeedOnlyWhenCharging(val);
                  TorrentSeedingManager.instance.checkSeedingPolicies();
                  triggerHaptic(settings);
                },
              ),
              SwitchTile(
                accentColor: accent,
                title: 'Seed Only On Wi-Fi',
                subtitle: 'Prevent seeding over cellular data',
                value: settings.seedOnlyOnWifi,
                onChanged: (val) {
                  settings.setSeedOnlyOnWifi(val);
                  TorrentSeedingManager.instance.checkSeedingPolicies();
                  triggerHaptic(settings);
                },
              ),
              SwitchTile(
                accentColor: accent,
                title: isRtl ? 'تقييد سرعة الرفع' : 'Limit Seeding Speed',
                subtitle: isRtl
                    ? 'تحديد الحد الأقصى لسرعة رفع التورنت'
                    : 'Cap total upload bandwidth for seeding torrents',
                value: settings.globalTorrentSeedingLimited,
                onChanged: (val) {
                  settings.setGlobalTorrentSeedingLimited(val);
                  triggerHaptic(settings);
                },
              ),
              if (settings.globalTorrentSeedingLimited)
                SliderTile(
                  accentColor: accent,
                  title: isRtl
                      ? 'أقصى سرعة رفع (KB/s)'
                      : 'Max Upload Speed (KB/s)',
                  subtitle: '${settings.globalTorrentSeedingLimitKbps} KB/s',
                  value: settings.globalTorrentSeedingLimitKbps.toDouble(),
                  min: 100,
                  max: 10000,
                  divisions: 99,
                  onChanged: (val) {
                    settings.setGlobalTorrentSeedingLimitKbps(val.round());
                  },
                ),
              SwitchTile(
                accentColor: accent,
                title: isRtl ? 'جدولة دور التورنت' : 'Queue Torrents',
                subtitle: isRtl
                    ? 'الالتزام بالحدود القصوى للتحميل والرفع المتزامن'
                    : 'Enforce active torrent & seed concurrency limits',
                value: settings.queueTorrents,
                onChanged: (val) {
                  settings.setQueueTorrents(val);
                  triggerHaptic(settings);
                },
              ),
              DropdownTile<int>(
                accentColor: accent,
                title: isRtl ? 'أقصى تورنت نشط' : 'Max Active Torrents',
                subtitle: '${settings.maxActiveTorrents} active',
                value: settings.maxActiveTorrents,
                items: const [1, 2, 3, 5, 10, 20, 50],
                onChanged: (val) {
                  if (val != null) {
                    settings.setMaxActiveTorrents(val);
                    triggerHaptic(settings);
                  }
                },
              ),
              DropdownTile<int>(
                accentColor: accent,
                title:
                    isRtl ? 'أقصى تحميلات تورنت نشطة' : 'Max Active Downloads',
                subtitle: '${settings.maxActiveDownloads} downloading',
                value: settings.maxActiveDownloads,
                items: const [1, 2, 3, 5, 10, 20],
                onChanged: (val) {
                  if (val != null) {
                    settings.setMaxActiveDownloads(val);
                    triggerHaptic(settings);
                  }
                },
              ),
              DropdownTile<int>(
                accentColor: accent,
                title: isRtl ? 'أقصى عملية رفع نشطة' : 'Max Active Seeds',
                subtitle: '${settings.maxActiveSeeds} seeding',
                value: settings.maxActiveSeeds,
                items: const [0, 1, 2, 3, 5, 10, 20],
                onChanged: (val) {
                  if (val != null) {
                    settings.setMaxActiveSeeds(val);
                    triggerHaptic(settings);
                  }
                },
              ),
              SliderTile(
                accentColor: accent,
                title: isRtl
                    ? 'حد نسبة المشاركة (Share Ratio)'
                    : 'Share Ratio Limit',
                subtitle:
                    'Ratio: ${settings.shareRatioLimit.toStringAsFixed(1)}x',
                value: settings.shareRatioLimit,
                min: 0.5,
                max: 10.0,
                divisions: 19,
                onChanged: (val) {
                  settings.setShareRatioLimit(val);
                },
                onChangeEnd: (_) =>
                    TorrentSeedingManager.instance.checkSeedingPolicies(),
              ),
              DropdownTile<int>(
                accentColor: accent,
                title: isRtl ? 'أقصى زمن للرفع' : 'Max Seeding Time',
                subtitle: settings.maxSeedingTimeMinutes == 0
                    ? (isRtl ? 'غير محدود' : 'Unlimited (0 mins)')
                    : '${settings.maxSeedingTimeMinutes} minutes',
                value: settings.maxSeedingTimeMinutes,
                items: const [0, 15, 30, 60, 120, 240, 1440],
                itemLabels: const {
                  0: 'UNLIMITED',
                  15: '15 MINS',
                  30: '30 MINS',
                  60: '1 HOUR',
                  120: '2 HOURS',
                  240: '4 HOURS',
                  1440: '24 HOURS',
                },
                onChanged: (val) {
                  if (val != null) {
                    settings.setMaxSeedingTime(val);
                    TorrentSeedingManager.instance.checkSeedingPolicies();
                    triggerHaptic(settings);
                  }
                },
              ),
              DropdownTile<int>(
                accentColor: accent,
                title: isRtl ? 'أدنى زمن للرفع' : 'Min Seeding Time',
                subtitle: settings.minSeedTimeMinutes == 0
                    ? (isRtl ? 'بدون حد أدنى' : 'No minimum (0 mins)')
                    : '${settings.minSeedTimeMinutes} minutes',
                value: settings.minSeedTimeMinutes,
                items: const [0, 15, 30, 60, 120, 240, 1440, 10080],
                itemLabels: const {
                  0: 'NONE',
                  15: '15 MINS',
                  30: '30 MINS',
                  60: '1 HOUR',
                  120: '2 HOURS',
                  240: '4 HOURS',
                  1440: '24 HOURS',
                  10080: '7 DAYS',
                },
                onChanged: (val) {
                  if (val != null) {
                    settings.setMinSeedTime(val);
                    TorrentSeedingManager.instance.checkSeedingPolicies();
                    triggerHaptic(settings);
                  }
                },
              ),
            ],
          ),
          const SizedBox(height: 12),
          if (TorrentService.anonymousModeSupported ||
              kShowExperimentalSettings) ...[
            SettingsSectionHeader(
              title: isRtl ? 'الخصوصية' : 'Privacy',
              accentColor: accent,
              isDark: isDark,
            ),
            SettingsSectionGroup(
              accentColor: accent,
              children: [
                if (kShowExperimentalSettings)
                  SliderTile(
                    accentColor: accent,
                    title: 'Disk Cache Size (MB)',
                    subtitle: '${settings.diskCacheSizeMb} MB',
                    value: settings.diskCacheSizeMb.toDouble(),
                    min: 64,
                    max: 2048,
                    divisions: 31,
                    onChanged: (val) {
                      settings.setDiskCacheSizeMb(val.round());
                    },
                    onChangeEnd: (_) => TorrentService.reconfigureSession(),
                  ),
                if (kShowExperimentalSettings &&
                    TorrentService.ipFilterSupported)
                  SwitchTile(
                    accentColor: accent,
                    title: 'Enable IP Filter / Blocklist',
                    subtitle: 'Block known bad/malicious peers via P2P blocklist',
                    value: settings.enableIpFilter,
                    onChanged: (val) {
                      settings.setEnableIpFilter(val);
                      triggerHaptic(settings);
                    },
                  ),
                if (TorrentService.anonymousModeSupported)
                  SwitchTile(
                    accentColor: accent,
                    title: isRtl ? 'الوضع المجهول' : 'Anonymous Mode',
                    subtitle: isRtl
                        ? 'إخفاء هوية العميل وبيانات المتصفح عن الأقران'
                        : 'Conceal client identity & user-agent strings',
                    value: settings.enableAnonymousMode,
                    onChanged: (val) {
                      settings.setEnableAnonymousMode(val);
                      TorrentService.reconfigureSession();
                      triggerHaptic(settings);
                    },
                  ),
              ],
            ),
          ],
          const SizedBox(height: 12),
          SettingsSectionHeader(
            title: isRtl ? 'الأتمتة ونقل الملفات' : 'Automation & Storage',
            accentColor: accent,
            isDark: isDark,
          ),
          SettingsSectionGroup(
            accentColor: accent,
            children: [
              SwitchTile(
                accentColor: accent,
                title: isRtl
                    ? 'نقل التورنت المكتمل تلقائياً'
                    : 'Auto-Move Completed Torrents',
                subtitle: isRtl
                    ? 'نقل ملفات التورنت لمجلد آخر فور اكتمال التحميل'
                    : 'Relocate completed torrent files to a target directory',
                value: settings.autoMoveCompletedTorrents,
                onChanged: (val) {
                  settings.setAutoMoveCompletedTorrents(val);
                  triggerHaptic(settings);
                },
              ),
              if (settings.autoMoveCompletedTorrents)
                ActionTile(
                  accentColor: accent,
                  icon: Icons.drive_file_move_outline,
                  title: isRtl ? 'مجلد النقل بعد الاكتمال' : 'Completed Move Folder',
                  subtitle: settings.completedTorrentMovePath.isEmpty
                      ? (isRtl ? 'لم يتم اختيار مجلد' : 'Not set — tap to choose')
                      : settings.completedTorrentMovePath,
                  onTap: () async {
                    // ignore: deprecated_member_use
                        final picked = await FilePicker.getDirectoryPath();
                    if (picked != null && picked.isNotEmpty) {
                      await settings.setCompletedTorrentMovePath(picked);
                    }
                  },
                ),
              ActionTile(
                accentColor: accent,
                icon: Icons.rss_feed_rounded,
                title: isRtl
                    ? 'تحميل RSS التلقائي (Regex)'
                    : 'RSS Regex Auto-Downloader',
                subtitle: isRtl
                    ? 'مراقبة خلاصات RSS/Atom وتحميل التورنت المطابق تلقائياً'
                    : 'Auto-download matching RSS/Atom torrent feeds with regex filters',
                onTap: () {
                  triggerHaptic(settings);
                  Navigator.push(
                    context,
                    MaterialPageRoute<void>(
                      builder: (_) => const RssRulesScreen(),
                    ),
                  );
                },
              ),
            ],
          ),
        ],
      ),
    );
  }
}
