import 'package:dmx/core/domain/torrent_session_settings.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('TorrentSessionSettings', () {
    test('defaults', () {
      const s = TorrentSessionSettings();
      expect(s.enableDht, isTrue);
      expect(s.enableUpnp, isTrue);
      expect(s.forceEncrypt, isFalse);
      expect(s.torrentConnectionsLimit, 200);
      expect(s.downloadRateLimitKbps, 0);
      expect(s.uploadRateLimitKbps, 0);
      expect(s.sequentialDownload, isFalse);
      expect(s.shareRatioLimit, 0.0);
      expect(s.maxSeedingTimeMinutes, 0);
      expect(s.enableUtp, isTrue);
      expect(s.diskCacheSizeBytes, 64 * 1024 * 1024);
    });

    test('default constructor does not assert on out-of-bounds values', () {
      const s = TorrentSessionSettings(
        torrentConnectionsLimit: 0,
        downloadRateLimitKbps: -1,
        uploadRateLimitKbps: -2,
        shareRatioLimit: -0.5,
        maxSeedingTimeMinutes: -10,
        diskCacheSizeBytes: 0,
      );
      expect(s.torrentConnectionsLimit, 0);
      expect(s.downloadRateLimitKbps, -1);
      expect(s.uploadRateLimitKbps, -2);
      expect(s.shareRatioLimit, -0.5);
      expect(s.maxSeedingTimeMinutes, -10);
      expect(s.diskCacheSizeBytes, 0);
    });

    test('validated factory accepts exact boundary values', () {
      final s = TorrentSessionSettings.validated(
        torrentConnectionsLimit: 1,
        downloadRateLimitKbps: 0,
        uploadRateLimitKbps: 0,
        shareRatioLimit: 0.0,
        maxSeedingTimeMinutes: 0,
        diskCacheSizeBytes: 1,
      );
      expect(s.torrentConnectionsLimit, 1);
      expect(s.downloadRateLimitKbps, 0);
      expect(s.uploadRateLimitKbps, 0);
      expect(s.shareRatioLimit, 0.0);
      expect(s.maxSeedingTimeMinutes, 0);
      expect(s.diskCacheSizeBytes, 1);
    });

    test('validated factory accepts valid values', () {
      final s = TorrentSessionSettings.validated(
        enableDht: false,
        enableUpnp: false,
        forceEncrypt: true,
        torrentConnectionsLimit: 10,
        downloadRateLimitKbps: 1,
        uploadRateLimitKbps: 2,
        sequentialDownload: true,
        shareRatioLimit: 1.5,
        maxSeedingTimeMinutes: 60,
        enableUtp: false,
        diskCacheSizeBytes: 1024,
      );
      expect(s.torrentConnectionsLimit, 10);
      expect(s.shareRatioLimit, 1.5);
      expect(s.sequentialDownload, isTrue);
    });

    test('validated factory throws ArgumentError on invalid values', () {
      expect(
        () => TorrentSessionSettings.validated(torrentConnectionsLimit: 0),
        throwsArgumentError,
      );
      expect(
        () => TorrentSessionSettings.validated(torrentConnectionsLimit: -5),
        throwsArgumentError,
      );
      expect(
        () => TorrentSessionSettings.validated(downloadRateLimitKbps: -1),
        throwsArgumentError,
      );
      expect(
        () => TorrentSessionSettings.validated(uploadRateLimitKbps: -1),
        throwsArgumentError,
      );
      expect(
        () => TorrentSessionSettings.validated(shareRatioLimit: -0.1),
        throwsArgumentError,
      );
      expect(
        () => TorrentSessionSettings.validated(shareRatioLimit: double.nan),
        throwsArgumentError,
      );
      expect(
        () => TorrentSessionSettings.validated(maxSeedingTimeMinutes: -1),
        throwsArgumentError,
      );
      expect(
        () => TorrentSessionSettings.validated(diskCacheSizeBytes: 0),
        throwsArgumentError,
      );
      expect(
        () => TorrentSessionSettings.validated(diskCacheSizeBytes: -1024),
        throwsArgumentError,
      );
    });

    test('copyWith validates bounds via validated factory', () {
      const base = TorrentSessionSettings();
      expect(
        () => base.copyWith(torrentConnectionsLimit: 0),
        throwsArgumentError,
      );
      expect(
        () => base.copyWith(downloadRateLimitKbps: -1),
        throwsArgumentError,
      );
      expect(
        () => base.copyWith(uploadRateLimitKbps: -1),
        throwsArgumentError,
      );
      expect(
        () => base.copyWith(shareRatioLimit: -0.01),
        throwsArgumentError,
      );
      expect(
        () => base.copyWith(maxSeedingTimeMinutes: -1),
        throwsArgumentError,
      );
      expect(
        () => base.copyWith(diskCacheSizeBytes: 0),
        throwsArgumentError,
      );
    });

    test('copyWith overrides and defaults', () {
      const base = TorrentSessionSettings();
      final modified = base.copyWith(
        enableDht: false,
        torrentConnectionsLimit: 5,
        shareRatioLimit: 2.0,
      );
      expect(modified.enableDht, isFalse);
      expect(modified.torrentConnectionsLimit, 5);
      expect(modified.shareRatioLimit, 2.0);
      expect(modified.enableUpnp, base.enableUpnp);

      expect(base.copyWith(), equals(base));
    });

    test('equality and hashCode', () {
      const a = TorrentSessionSettings();
      const b = TorrentSessionSettings();
      expect(a, equals(b));
      expect(a.hashCode, equals(b.hashCode));
      expect(a == Object(), isFalse);
      expect(a.copyWith(forceEncrypt: true) == a, isFalse);
      expect(
        const TorrentSessionSettings(torrentConnectionsLimit: 1).hashCode,
        isNot(equals(a.hashCode)),
      );
    });
  });
}
