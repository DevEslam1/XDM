import 'package:flutter/foundation.dart';

/// Pure domain value object representing libtorrent session configuration parameters.
/// Decouples core engine and interface contracts from UI-layer settings providers.
@immutable
class TorrentSessionSettings {
  final bool enableDht;
  final bool enableUpnp;
  final bool forceEncrypt;
  final int torrentConnectionsLimit;
  final int downloadRateLimitKbps;
  final int uploadRateLimitKbps;
  final bool sequentialDownload;
  final double shareRatioLimit;
  final int maxSeedingTimeMinutes;
  final bool enableUtp;
  final bool enableNatPmp;
  final bool enableLsd;
  final bool enablePex;
  final bool enableAnonymousMode;
  final int maxConnectionsPerTorrent;
  final int diskCacheSizeBytes;

  /// Creates a [TorrentSessionSettings] value object.
  ///
  /// For runtime bounds checking that behaves consistently in both debug and
  /// release builds, prefer [TorrentSessionSettings.validated].
  const TorrentSessionSettings({
    this.enableDht = true,
    this.enableUpnp = true,
    this.forceEncrypt = false,
    this.torrentConnectionsLimit = 200,
    this.downloadRateLimitKbps = 0,
    this.uploadRateLimitKbps = 0,
    this.sequentialDownload = false,
    this.shareRatioLimit = 0.0,
    this.maxSeedingTimeMinutes = 0,
    this.enableUtp = true,
    this.enableNatPmp = true,
    this.enableLsd = true,
    this.enablePex = true,
    this.enableAnonymousMode = false,
    this.maxConnectionsPerTorrent = 50,
    this.diskCacheSizeBytes = 64 * 1024 * 1024,
  });

  // FIX(M4): validated factory that throws ArgumentError on negative limits or connectionsLimit <= 0
  factory TorrentSessionSettings.validated({
    bool enableDht = true,
    bool enableUpnp = true,
    bool forceEncrypt = false,
    int torrentConnectionsLimit = 200,
    int downloadRateLimitKbps = 0,
    int uploadRateLimitKbps = 0,
    bool sequentialDownload = false,
    double shareRatioLimit = 0.0,
    int maxSeedingTimeMinutes = 0,
    bool enableUtp = true,
    bool enableNatPmp = true,
    bool enableLsd = true,
    bool enablePex = true,
    bool enableAnonymousMode = false,
    int maxConnectionsPerTorrent = 50,
    int diskCacheSizeBytes = 64 * 1024 * 1024,
  }) {
    if (torrentConnectionsLimit <= 0) {
      throw ArgumentError.value(
        torrentConnectionsLimit,
        'torrentConnectionsLimit',
        'Connections limit must be greater than zero',
      );
    }
    if (downloadRateLimitKbps < 0) {
      throw ArgumentError.value(
        downloadRateLimitKbps,
        'downloadRateLimitKbps',
        'Download rate limit cannot be negative',
      );
    }
    if (uploadRateLimitKbps < 0) {
      throw ArgumentError.value(
        uploadRateLimitKbps,
        'uploadRateLimitKbps',
        'Upload rate limit cannot be negative',
      );
    }
    if (shareRatioLimit.isNaN || shareRatioLimit < 0.0) {
      throw ArgumentError.value(
        shareRatioLimit,
        'shareRatioLimit',
        'Share ratio limit cannot be negative',
      );
    }
    if (maxSeedingTimeMinutes < 0) {
      throw ArgumentError.value(
        maxSeedingTimeMinutes,
        'maxSeedingTimeMinutes',
        'Max seeding time cannot be negative',
      );
    }
    if (diskCacheSizeBytes <= 0) {
      throw ArgumentError.value(
        diskCacheSizeBytes,
        'diskCacheSizeBytes',
        'Disk cache size must be greater than zero',
      );
    }
    return TorrentSessionSettings(
      enableDht: enableDht,
      enableUpnp: enableUpnp,
      forceEncrypt: forceEncrypt,
      torrentConnectionsLimit: torrentConnectionsLimit,
      downloadRateLimitKbps: downloadRateLimitKbps,
      uploadRateLimitKbps: uploadRateLimitKbps,
      sequentialDownload: sequentialDownload,
      shareRatioLimit: shareRatioLimit,
      maxSeedingTimeMinutes: maxSeedingTimeMinutes,
      enableUtp: enableUtp,
      enableNatPmp: enableNatPmp,
      enableLsd: enableLsd,
      enablePex: enablePex,
      enableAnonymousMode: enableAnonymousMode,
      maxConnectionsPerTorrent:
          maxConnectionsPerTorrent < 1 ? 50 : maxConnectionsPerTorrent,
      diskCacheSizeBytes: diskCacheSizeBytes,
    );
  }

  TorrentSessionSettings copyWith({
    bool? enableDht,
    bool? enableUpnp,
    bool? forceEncrypt,
    int? torrentConnectionsLimit,
    int? downloadRateLimitKbps,
    int? uploadRateLimitKbps,
    bool? sequentialDownload,
    double? shareRatioLimit,
    int? maxSeedingTimeMinutes,
    bool? enableUtp,
    bool? enableNatPmp,
    bool? enableLsd,
    bool? enablePex,
    bool? enableAnonymousMode,
    int? maxConnectionsPerTorrent,
    int? diskCacheSizeBytes,
  }) {
    return TorrentSessionSettings.validated(
      enableDht: enableDht ?? this.enableDht,
      enableUpnp: enableUpnp ?? this.enableUpnp,
      forceEncrypt: forceEncrypt ?? this.forceEncrypt,
      torrentConnectionsLimit:
          torrentConnectionsLimit ?? this.torrentConnectionsLimit,
      downloadRateLimitKbps:
          downloadRateLimitKbps ?? this.downloadRateLimitKbps,
      uploadRateLimitKbps: uploadRateLimitKbps ?? this.uploadRateLimitKbps,
      sequentialDownload: sequentialDownload ?? this.sequentialDownload,
      shareRatioLimit: shareRatioLimit ?? this.shareRatioLimit,
      maxSeedingTimeMinutes:
          maxSeedingTimeMinutes ?? this.maxSeedingTimeMinutes,
      enableUtp: enableUtp ?? this.enableUtp,
      enableNatPmp: enableNatPmp ?? this.enableNatPmp,
      enableLsd: enableLsd ?? this.enableLsd,
      enablePex: enablePex ?? this.enablePex,
      enableAnonymousMode: enableAnonymousMode ?? this.enableAnonymousMode,
      maxConnectionsPerTorrent:
          maxConnectionsPerTorrent ?? this.maxConnectionsPerTorrent,
      diskCacheSizeBytes: diskCacheSizeBytes ?? this.diskCacheSizeBytes,
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is TorrentSessionSettings &&
          runtimeType == other.runtimeType &&
          enableDht == other.enableDht &&
          enableUpnp == other.enableUpnp &&
          forceEncrypt == other.forceEncrypt &&
          torrentConnectionsLimit == other.torrentConnectionsLimit &&
          downloadRateLimitKbps == other.downloadRateLimitKbps &&
          uploadRateLimitKbps == other.uploadRateLimitKbps &&
          sequentialDownload == other.sequentialDownload &&
          shareRatioLimit == other.shareRatioLimit &&
          maxSeedingTimeMinutes == other.maxSeedingTimeMinutes &&
          enableUtp == other.enableUtp &&
          enableNatPmp == other.enableNatPmp &&
          enableLsd == other.enableLsd &&
          enablePex == other.enablePex &&
          enableAnonymousMode == other.enableAnonymousMode &&
          maxConnectionsPerTorrent == other.maxConnectionsPerTorrent &&
          diskCacheSizeBytes == other.diskCacheSizeBytes;

  @override
  int get hashCode => Object.hash(
        enableDht,
        enableUpnp,
        forceEncrypt,
        torrentConnectionsLimit,
        downloadRateLimitKbps,
        uploadRateLimitKbps,
        sequentialDownload,
        shareRatioLimit,
        maxSeedingTimeMinutes,
        enableUtp,
        enableNatPmp,
        enableLsd,
        enablePex,
        enableAnonymousMode,
        maxConnectionsPerTorrent,
        diskCacheSizeBytes,
      );
}
