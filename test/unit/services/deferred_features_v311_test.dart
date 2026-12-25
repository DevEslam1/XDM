import 'dart:io';

import 'package:dio/dio.dart';
import 'package:dmx/core/domain/torrent_session_settings.dart';
import 'package:dmx/core/interfaces/i_torrent_native.dart';
import 'package:dmx/core/services/engine/http_transfer_job.dart';
import 'package:dmx/core/services/expired_url_refresher.dart';
import 'package:dmx/core/services/protocol_cache.dart';
import 'package:dmx/core/services/torrent/fake_torrent_native.dart';
import 'package:dmx/core/services/torrent_metadata_cache.dart';
import 'package:dmx/core/services/torrent_service_ffi.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('ExpiredUrlRefresher', () {
    tearDown(() {
      ExpiredUrlRefresher.testRunnerOverride = null;
      ExpiredUrlRefresher.testHeadProbeOverride = null;
    });

    test('isValidRefreshPageUrl accepts public http/https and blocks SSRF/private/non-http', () {
      expect(ExpiredUrlRefresher.isValidRefreshPageUrl('https://example.com/download/123'), isTrue);
      expect(ExpiredUrlRefresher.isValidRefreshPageUrl('http://cdn.example.org/page'), isTrue);

      expect(ExpiredUrlRefresher.isValidRefreshPageUrl(null), isFalse);
      expect(ExpiredUrlRefresher.isValidRefreshPageUrl(''), isFalse);
      expect(ExpiredUrlRefresher.isValidRefreshPageUrl('   '), isFalse);
      expect(ExpiredUrlRefresher.isValidRefreshPageUrl('file:///etc/passwd'), isFalse);
      expect(ExpiredUrlRefresher.isValidRefreshPageUrl('javascript:alert(1)'), isFalse);
      expect(ExpiredUrlRefresher.isValidRefreshPageUrl('http://localhost:8080/dl'), isFalse);
      expect(ExpiredUrlRefresher.isValidRefreshPageUrl('http://127.0.0.1/dl'), isFalse);
      expect(ExpiredUrlRefresher.isValidRefreshPageUrl('http://169.254.169.254/latest/meta-data/'), isFalse);
      expect(ExpiredUrlRefresher.isValidRefreshPageUrl('http://192.168.1.5/file'), isFalse);
    });

    test('isAcceptableCandidateUrl filters non-http schemes, SSRF, and ad HTML/JS redirects', () {
      expect(
        ExpiredUrlRefresher.isAcceptableCandidateUrl(
          'https://cdn.example.com/files/archive.zip?token=fresh',
          expectedFileName: 'archive.zip',
        ),
        isTrue,
      );
      expect(
        ExpiredUrlRefresher.isAcceptableCandidateUrl(
          'blob:https://example.com/1234',
          expectedFileName: 'archive.zip',
        ),
        isFalse,
      );
      expect(
        ExpiredUrlRefresher.isAcceptableCandidateUrl(
          'data:application/octet-stream;base64,AAAA',
          expectedFileName: 'archive.zip',
        ),
        isFalse,
      );
      expect(
        ExpiredUrlRefresher.isAcceptableCandidateUrl(
          'https://ads.example.com/popup.html',
          expectedFileName: 'archive.zip',
        ),
        isFalse,
      );
      expect(
        ExpiredUrlRefresher.isAcceptableCandidateUrl(
          'https://ads.example.com/tracker.js',
          expectedFileName: 'movie.mp4',
        ),
        isFalse,
      );
      expect(
        ExpiredUrlRefresher.isAcceptableCandidateUrl(
          'http://127.0.0.1/archive.zip',
          expectedFileName: 'archive.zip',
        ),
        isFalse,
      );
    });

    test('refresh returns fresh link via testRunnerOverride and rejects invalid pageUrl', () async {
      ExpiredUrlRefresher.testRunnerOverride = ({
        required String pageUrl,
        required String expiredUrl,
        String? expectedFileName,
        String? userAgent,
        required Duration timeout,
      }) async {
        return const RefreshedDownloadLink(
          url: 'https://cdn.example.com/release.zip?sig=newtoken',
          headers: {'Cookie': 'sid=fresh', 'Referer': 'https://example.com/dl'},
        );
      };

      final refresher = ExpiredUrlRefresher();
      final blocked = await refresher.refresh(
        pageUrl: 'http://127.0.0.1/private',
        expiredUrl: 'https://cdn.example.com/release.zip?sig=old',
      );
      expect(blocked, isNull);

      final refreshed = await refresher.refresh(
        pageUrl: 'https://example.com/dl',
        expiredUrl: 'https://cdn.example.com/release.zip?sig=old',
        expectedFileName: 'release.zip',
      );
      expect(refreshed, isNotNull);
      expect(refreshed!.url, 'https://cdn.example.com/release.zip?sig=newtoken');
      expect(refreshed.headers['Cookie'], 'sid=fresh');
    });

    test('refresh rejects SSRF candidate returned by runner', () async {
      ExpiredUrlRefresher.testRunnerOverride = ({
        required String pageUrl,
        required String expiredUrl,
        String? expectedFileName,
        String? userAgent,
        required Duration timeout,
      }) async {
        return const RefreshedDownloadLink(
          url: 'http://169.254.169.254/latest/meta-data/',
        );
      };

      final refreshed = await ExpiredUrlRefresher().refresh(
        pageUrl: 'https://example.com/dl',
        expiredUrl: 'https://cdn.example.com/release.zip?sig=old',
      );
      expect(refreshed, isNull);
    });
  });

  group('TorrentMetadataCache', () {
    late Directory tempDir;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('xdm_meta_cache_test_');
      TorrentMetadataCache.configureForTesting(
        directory: tempDir,
        maxEntries: 3,
        maxTotalBytes: 1024 * 1024,
      );
    });

    tearDown(() async {
      TorrentMetadataCache.configureForTesting();
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });

    test('extractNormalizedKey supports v1 hex, v1 base32, v2 multihash, and magnet URIs', () {
      const hexV1 = '0123456789abcdef0123456789abcdef01234567';
      expect(
        TorrentMetadataCache.extractNormalizedKey(hexV1.toUpperCase()),
        hexV1,
      );
      expect(
        TorrentMetadataCache.extractNormalizedKey(
          'magnet:?xt=urn:btih:${hexV1.toUpperCase()}&dn=Ubuntu',
        ),
        hexV1,
      );

      // 32-char RFC 4648 base32 for 20 zero bytes -> 40 hex '0's
      const base32Zeros = 'AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA';
      expect(
        TorrentMetadataCache.extractNormalizedKey('magnet:?xt=urn:btih:$base32Zeros'),
        '0' * 40,
      );

      // v2 multihash (64 hex chars)
      final v2Hex = 'a' * 64;
      expect(
        TorrentMetadataCache.extractNormalizedKey('magnet:?xt=urn:btmh:1220$v2Hex&dn=V2'),
        v2Hex,
      );

      expect(TorrentMetadataCache.extractNormalizedKey(''), isNull);
      expect(TorrentMetadataCache.extractNormalizedKey('short'), isNull);
      expect(TorrentMetadataCache.extractNormalizedKey('magnet:?dn=NoHash'), isNull);
    });

    test('put and get round-trip metadata and reject zero-size or empty files', () async {
      const magnet = 'magnet:?xt=urn:btih:abcdef0123456789abcdef0123456789abcdef01&dn=Test';
      const files = [
        NativeFileInfo(index: 0, name: 'video.mkv', path: 'Test/video.mkv', size: 102400, isStreamable: true),
        NativeFileInfo(index: 1, name: 'readme.txt', path: 'Test/readme.txt', size: 512, isStreamable: false),
      ];

      // Reject empty files or zero size
      expect(
        await TorrentMetadataCache.put(
          infoHashOrMagnet: magnet,
          name: 'Empty',
          files: const [],
        ),
        isFalse,
      );
      expect(
        await TorrentMetadataCache.put(
          infoHashOrMagnet: magnet,
          name: 'Zero',
          files: const [
            NativeFileInfo(index: 0, name: 'a', path: 'a', size: 0, isStreamable: false),
          ],
        ),
        isFalse,
      );

      final saved = await TorrentMetadataCache.put(
        infoHashOrMagnet: magnet,
        name: 'Test Release',
        files: files,
      );
      expect(saved, isTrue);

      final loaded = await TorrentMetadataCache.get(magnet);
      expect(loaded, isNotNull);
      expect(loaded!.name, 'Test Release');
      expect(loaded.totalSize, 102912);
      expect(loaded.files.length, 2);
      expect(loaded.files.first.name, 'video.mkv');
      expect(loaded.toMetadataFileMaps().first['length'], 102400);
    });

    test('enforces bounded LRU eviction keeping recently accessed entries', () async {
      final t0 = DateTime.utc(2026, 1, 1, 0, 0, 0);
      const sampleFiles = [
        NativeFileInfo(index: 0, name: 'a.bin', path: 'a.bin', size: 1000, isStreamable: false),
      ];

      final h1 = '1' * 40;
      final h2 = '2' * 40;
      final h3 = '3' * 40;
      final h4 = '4' * 40;

      await TorrentMetadataCache.put(infoHashOrMagnet: h1, name: 'T1', files: sampleFiles, now: t0);
      await TorrentMetadataCache.put(infoHashOrMagnet: h2, name: 'T2', files: sampleFiles, now: t0.add(const Duration(seconds: 1)));
      await TorrentMetadataCache.put(infoHashOrMagnet: h3, name: 'T3', files: sampleFiles, now: t0.add(const Duration(seconds: 2)));

      // Access h1 so h2 becomes the least recently used entry
      expect(
        await TorrentMetadataCache.get(h1, now: t0.add(const Duration(seconds: 3))),
        isNotNull,
      );

      // Adding h4 exceeds maxEntries=3 -> h2 must be evicted, h1/h3/h4 retained
      await TorrentMetadataCache.put(infoHashOrMagnet: h4, name: 'T4', files: sampleFiles, now: t0.add(const Duration(seconds: 4)));

      expect(await TorrentMetadataCache.get(h2), isNull);
      expect(await TorrentMetadataCache.get(h1), isNotNull);
      expect(await TorrentMetadataCache.get(h3), isNotNull);
      expect(await TorrentMetadataCache.get(h4), isNotNull);
    });

    test('auto-cleans corrupt JSON entries on get', () async {
      final hash = 'f' * 40;
      final corruptFile = File(p.join(tempDir.path, '$hash.meta.json'));
      await corruptFile.writeAsString('{not-valid-json');

      expect(await TorrentMetadataCache.get(hash), isNull);
      expect(await corruptFile.exists(), isFalse);
    });
  });

  group('BitTorrent PEX & Live Move Storage', () {
    late FakeTorrentNative fakeNative;

    setUp(() async {
      fakeNative = FakeTorrentNative();
      TorrentService.setNativeForTesting(fakeNative);
      await TorrentService.init();
    });

    tearDown(() {
      TorrentService.setNativeForTesting(FakeTorrentNative());
    });

    test('TorrentNativeCapabilities exposes peerExchange and moveStorage on v2011 and hides on v192', () {
      const v192 = TorrentNativeCapabilities.v192();
      const v2011 = TorrentNativeCapabilities.v2011();

      expect(v192.peerExchange, isFalse);
      expect(v192.moveStorage, isFalse);

      expect(v2011.peerExchange, isTrue);
      expect(v2011.moveStorage, isTrue);
    });

    test('TorrentSessionSettings propagates enablePex through validated, copyWith, and equality', () {
      const defaults = TorrentSessionSettings();
      expect(defaults.enablePex, isTrue);

      final disabled = defaults.copyWith(enablePex: false);
      expect(disabled.enablePex, isFalse);
      expect(disabled == defaults, isFalse);

      final validated = TorrentSessionSettings.validated(enablePex: false);
      expect(validated, equals(disabled));
    });

    test('TorrentService.moveStorage relocates files and updates savePath when supported', () async {
      fakeNative.capabilities = const TorrentNativeCapabilities.v2011();
      fakeNative.seedTorrent(
        id: 7,
        name: 'ISO',
        files: const [
          NativeFileInfo(index: 0, name: 'ubuntu.iso', path: 'ubuntu.iso', size: 5000, isStreamable: false),
        ],
      );

      final alerts = <NativeAlertEvent>[];
      final sub = fakeNative.alertStream.listen(alerts.add);
      addTearDown(sub.cancel);

      expect(TorrentService.moveStorageSupported, isTrue);
      final moved = await TorrentService.moveStorage(7, '/mnt/sdcard/Downloads');
      expect(moved, isTrue);
      expect(fakeNative.getTorrentStatus(7)?.savePath, '/mnt/sdcard/Downloads');

      await Future<void>.delayed(Duration.zero);
      expect(alerts.any((a) => a.type == TorrentAlertType.storageMoved && a.torrentId == 7), isTrue);

      // Empty path is rejected
      expect(await TorrentService.moveStorage(7, '   '), isFalse);
    });

    test('TorrentService.moveStorage returns false when bridge capability is unsupported', () async {
      fakeNative.capabilities = const TorrentNativeCapabilities.v192();
      fakeNative.seedTorrent(
        id: 8,
        name: 'ISO',
        files: const [
          NativeFileInfo(index: 0, name: 'a.iso', path: 'a.iso', size: 1000, isStreamable: false),
        ],
      );

      expect(TorrentService.moveStorageSupported, isFalse);
      expect(await TorrentService.moveStorage(8, '/new/path'), isFalse);
      expect(fakeNative.getTorrentStatus(8)?.savePath, '/downloads/');
    });
  });

  group('ProtocolDetector & ProtocolCache', () {
    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      await ProtocolCache.init();
    });

    test('parseFromHeaders detects HTTP/3, HTTP/2, and falls back to HTTP/1.1', () {
      expect(
        ProtocolDetector.parseFromHeaders({
          'alt-svc': ['h3=":443"; ma=86400'],
        }),
        ProtocolSupport.http3,
      );
      expect(
        ProtocolDetector.parseFromHeaders({
          'Alt-Svc': ['quic=":443"'],
        }),
        ProtocolSupport.http3,
      );
      expect(
        ProtocolDetector.parseFromHeaders({
          'alt-svc': ['h2=":443"; ma=3600'],
        }),
        ProtocolSupport.http2,
      );
      expect(
        ProtocolDetector.parseFromHeaders({'content-type': ['application/octet-stream']}),
        ProtocolSupport.http11,
      );
    });

    test('ProtocolCache records, retrieves, and invalidates host protocol capabilities', () async {
      const url = 'https://cdn.example.com/archive.tar.gz';
      expect(ProtocolCache.get(url), isNull);

      await ProtocolCache.record(url, ProtocolSupport.http3);
      expect(ProtocolCache.get('https://cdn.example.com/other.bin'), ProtocolSupport.http3);

      await ProtocolCache.recordFailure(url);
      expect(ProtocolCache.get(url), isNull);
    });
  });

  group('v3.0.11+ Upgrades (HEAD verify, LRU RAM index/TTL, moveStorageAndWait, ProtocolCache cap)', () {
    tearDown(() {
      ExpiredUrlRefresher.testRunnerOverride = null;
      ExpiredUrlRefresher.testHeadProbeOverride = null;
      TorrentMetadataCache.configureForTesting();
      TorrentService.setNativeForTesting(FakeTorrentNative());
    });

    test('ExpiredUrlRefresher.verifyRefreshedIdentity guards status, HTML, Content-Length, and strong ETag', () {
      expect(
        ExpiredUrlRefresher.verifyRefreshedIdentity(
          probe: const RefreshedLinkProbeResult(
            statusCode: 200,
            contentLength: 50000,
            etag: '"abc123"',
            contentType: 'application/zip',
          ),
          expectedFileSize: 50000,
          expectedFileName: 'archive.zip',
          expectedEtag: '"abc123"',
        ),
        isTrue,
      );
      // Rejects HTML landing page when expecting binary archive
      expect(
        ExpiredUrlRefresher.verifyRefreshedIdentity(
          probe: const RefreshedLinkProbeResult(
            statusCode: 200,
            contentLength: 50000,
            contentType: 'text/html; charset=utf-8',
          ),
          expectedFileSize: 50000,
          expectedFileName: 'archive.zip',
        ),
        isFalse,
      );
      // Rejects mismatched Content-Length
      expect(
        ExpiredUrlRefresher.verifyRefreshedIdentity(
          probe: const RefreshedLinkProbeResult(
            statusCode: 200,
            contentLength: 12345,
            contentType: 'application/octet-stream',
          ),
          expectedFileSize: 50000,
          expectedFileName: 'archive.zip',
        ),
        isFalse,
      );
      // Rejects conflicting strong ETag
      expect(
        ExpiredUrlRefresher.verifyRefreshedIdentity(
          probe: const RefreshedLinkProbeResult(
            statusCode: 200,
            contentLength: 50000,
            etag: '"different"',
            contentType: 'application/zip',
          ),
          expectedFileSize: 50000,
          expectedFileName: 'archive.zip',
          expectedEtag: '"original"',
        ),
        isFalse,
      );
      // Rejects non-2xx
      expect(
        ExpiredUrlRefresher.verifyRefreshedIdentity(
          probe: const RefreshedLinkProbeResult(statusCode: 403),
          expectedFileSize: 50000,
        ),
        isFalse,
      );
    });

    test('ExpiredUrlRefresher.refresh with verifyIdentity rejects mismatched probe and accepts matching probe', () async {
      ExpiredUrlRefresher.testRunnerOverride = ({
        required String pageUrl,
        required String expiredUrl,
        String? expectedFileName,
        String? userAgent,
        required Duration timeout,
      }) async =>
          const RefreshedDownloadLink(
            url: 'https://cdn.example.com/archive.zip?sig=v2',
          );

      ExpiredUrlRefresher.testHeadProbeOverride = (url, headers, timeout) async =>
          const RefreshedLinkProbeResult(
            statusCode: 200,
            contentLength: 999,
            contentType: 'application/zip',
          );

      final rejected = await ExpiredUrlRefresher().refresh(
        pageUrl: 'https://example.com/dl',
        expiredUrl: 'https://cdn.example.com/archive.zip?sig=v1',
        expectedFileName: 'archive.zip',
        expectedFileSize: 50000,
        verifyIdentity: true,
      );
      expect(rejected, isNull);

      ExpiredUrlRefresher.testHeadProbeOverride = (url, headers, timeout) async =>
          const RefreshedLinkProbeResult(
            statusCode: 200,
            contentLength: 50000,
            contentType: 'application/zip',
          );

      final accepted = await ExpiredUrlRefresher().refresh(
        pageUrl: 'https://example.com/dl',
        expiredUrl: 'https://cdn.example.com/archive.zip?sig=v1',
        expectedFileName: 'archive.zip',
        expectedFileSize: 50000,
        verifyIdentity: true,
      );
      expect(accepted, isNotNull);
      expect(accepted!.url, 'https://cdn.example.com/archive.zip?sig=v2');
    });

    test('TorrentMetadataCache keeps LRU updates in RAM (lazy flush), stores pieceLength/trackers, enforces TTL, and supports invalidate', () async {
      final dir = await Directory.systemTemp.createTemp('xdm_meta_v2_test_');
      addTearDown(() async {
        if (await dir.exists()) await dir.delete(recursive: true);
      });
      TorrentMetadataCache.configureForTesting(
        directory: dir,
        flushDebounce: const Duration(minutes: 5),
      );

      final t0 = DateTime.utc(2026, 6, 1, 12, 0, 0);
      final h1 = 'a' * 40;
      await TorrentMetadataCache.put(
        infoHashOrMagnet: h1,
        name: 'Arch ISO',
        files: const [
          NativeFileInfo(index: 0, name: 'arch.iso', path: 'arch.iso', size: 800000, isStreamable: false),
        ],
        pieceLength: 262144,
        trackers: const ['udp://tracker.opentrackr.org:1337/announce'],
        now: t0,
      );
      final writesAfterPut = TorrentMetadataCache.indexDiskWriteCountForTesting;
      expect(writesAfterPut, 1);

      // Reading updates RAM index without immediate disk write
      final hit = await TorrentMetadataCache.get(
        h1,
        now: t0.add(const Duration(minutes: 10)),
        maxAge: const Duration(hours: 24),
      );
      expect(hit, isNotNull);
      expect(hit!.pieceLength, 262144);
      expect(hit.trackers, ['udp://tracker.opentrackr.org:1337/announce']);
      expect(TorrentMetadataCache.indexDiskWriteCountForTesting, writesAfterPut);

      // Explicit flush persists dirty RAM index
      await TorrentMetadataCache.flushIndex();
      expect(TorrentMetadataCache.indexDiskWriteCountForTesting, writesAfterPut + 1);

      // Expired by TTL -> returns null and deletes entry
      final expired = await TorrentMetadataCache.get(
        h1,
        now: t0.add(const Duration(days: 8)),
        maxAge: const Duration(days: 7),
      );
      expect(expired, isNull);

      // Put again and verify invalidate()
      await TorrentMetadataCache.put(
        infoHashOrMagnet: h1,
        name: 'Arch ISO',
        files: const [
          NativeFileInfo(index: 0, name: 'arch.iso', path: 'arch.iso', size: 800000, isStreamable: false),
        ],
        now: t0,
      );
      expect(await TorrentMetadataCache.invalidate(h1), isTrue);
      expect(await TorrentMetadataCache.get(h1), isNull);
    });

    test('TorrentService.moveStorageAndWait checks free space and waits for storageMoved confirmation', () async {
      final fakeNative = FakeTorrentNative()
        ..capabilities = const TorrentNativeCapabilities.v2011();
      TorrentService.setNativeForTesting(fakeNative);
      await TorrentService.init();

      fakeNative.seedTorrent(
        id: 21,
        name: 'Movie',
        files: const [
          NativeFileInfo(index: 0, name: 'movie.mkv', path: 'movie.mkv', size: 5000000, isStreamable: true),
        ],
      );

      // Insufficient free space aborts before relocating
      final blocked = await TorrentService.moveStorageAndWait(
        21,
        '/mnt/low_space',
        freeSpaceChecker: (path, requiredBytes) async {
          expect(requiredBytes, 5000000);
          return false;
        },
      );
      expect(blocked, isFalse);
      expect(fakeNative.getTorrentStatus(21)?.savePath, '/downloads/');

      // Sufficient free space succeeds after storageMoved alert
      final confirmed = await TorrentService.moveStorageAndWait(
        21,
        '/mnt/sdcard/Movies',
        flags: TorrentMoveStorageFlags.dontReplace,
        freeSpaceChecker: (path, requiredBytes) async => true,
      );
      expect(confirmed, isTrue);
      expect(fakeNative.getTorrentStatus(21)?.savePath, '/mnt/sdcard/Movies');
    });

    test('HttpTransferJob.computeProtocolConcurrencyCap and isProtocolFallbackError enforce H2/H3 limits and fallback', () {
      expect(HttpTransferJob.computeProtocolConcurrencyCap(ProtocolSupport.http2, 16), 6);
      expect(HttpTransferJob.computeProtocolConcurrencyCap(ProtocolSupport.http3, 12), 6);
      expect(HttpTransferJob.computeProtocolConcurrencyCap(ProtocolSupport.http2, 4), 4);
      expect(HttpTransferJob.computeProtocolConcurrencyCap(ProtocolSupport.http11, 16), 16);
      expect(HttpTransferJob.computeProtocolConcurrencyCap(null, 12), 12);

      expect(HttpTransferJob.isProtocolFallbackError(const HandshakeException('TLS fail')), isTrue);
      expect(
        HttpTransferJob.isProtocolFallbackError(
          DioException(
            requestOptions: RequestOptions(path: '/'),
            error: const HandshakeException('bad cert'),
          ),
        ),
        isTrue,
      );
      expect(HttpTransferJob.isProtocolFallbackError(Exception('HTTP/2 RST_STREAM PROTOCOL_ERROR')), isTrue);
      expect(HttpTransferJob.isProtocolFallbackError(Exception('connection timeout')), isFalse);
    });
  });
}
