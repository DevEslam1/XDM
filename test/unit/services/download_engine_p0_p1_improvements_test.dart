import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dmx/core/interfaces/i_torrent_native.dart';
import 'package:dmx/core/services/torrent/fake_torrent_native.dart';
import 'package:dmx/core/services/torrent/libtorrent_native_impl.dart';
import 'package:dmx/core/services/torrent_resume_store.dart';
import 'package:dmx/core/services/torrent_service_ffi.dart';
import 'package:dmx/core/services/tracker_manager.dart';
import 'package:dmx/features/browser/services/ad_blocker_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

class _CapturingFakeNative extends FakeTorrentNative {
  final List<String> addedMagnets = [];

  @override
  int addMagnet(String magnetUri, String savePath,
      {bool streamOnly = false, List<int>? resumeData}) {
    addedMagnets.add(magnetUri);
    return super.addMagnet(
      magnetUri,
      savePath,
      streamOnly: streamOnly,
      resumeData: resumeData,
    );
  }
}

class _TempPathProvider extends PathProviderPlatform {
  final String dirPath;
  _TempPathProvider(this.dirPath);

  @override
  Future<String?> getApplicationSupportPath() async => dirPath;

  @override
  Future<String?> getApplicationDocumentsPath() async => dirPath;

  @override
  Future<String?> getTemporaryPath() async => dirPath;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  group('Torrent & Direct Download P0/P1 Improvements', () {
    test(
        'NativeBtConfig.copyWith and setDownloadLimit/setUploadLimit preserve privacy & connection settings',
        () {
      const initial = NativeBtConfig(
        anonymousMode: true,
        disableNatPmp: true,
        disableLsd: true,
        maxConnectionsPerTorrent: 85,
        connectionsLimit: 250,
        downloadRateLimit: 1000,
        uploadRateLimit: 500,
      );

      final updated = initial.copyWith(downloadRateLimit: 2048);
      expect(updated.downloadRateLimit, 2048);
      expect(updated.uploadRateLimit, 500);
      expect(updated.anonymousMode, isTrue);
      expect(updated.disableNatPmp, isTrue);
      expect(updated.disableLsd, isTrue);
      expect(updated.maxConnectionsPerTorrent, 85);

      final native = LibtorrentNativeImpl();
      native.configureSession(initial);
      native.setDownloadLimit(4096);
      native.setUploadLimit(1024);
      final after = native.currentConfigForTesting;
      expect(after.downloadRateLimit, 4096);
      expect(after.uploadRateLimit, 1024);
      expect(after.anonymousMode, isTrue);
      expect(after.disableNatPmp, isTrue);
      expect(after.disableLsd, isTrue);
      expect(after.maxConnectionsPerTorrent, 85);
    });

    test('TrackerManager includes reliable HTTP/HTTPS trackers alongside UDP',
        () {
      final hasHttps = TrackerManager.defaultTrackers
          .any((t) => t.startsWith('https://'));
      final hasHttp =
          TrackerManager.defaultTrackers.any((t) => t.startsWith('http://'));
      final hasUdp =
          TrackerManager.defaultTrackers.any((t) => t.startsWith('udp://'));
      expect(hasHttps, isTrue);
      expect(hasHttp, isTrue);
      expect(hasUdp, isTrue);
    });

    test('TorrentService enriches magnets with < 5 trackers (UDP + HTTP/HTTPS)',
        () async {
      final fake = _CapturingFakeNative();
      TorrentService.setNativeForTesting(fake);
      addTearDown(() async {
        await TorrentService.dispose();
      });

      const sparseMagnet =
          'magnet:?xt=urn:btih:0123456789abcdef0123456789abcdef01234567'
          '&dn=TestFile&tr=udp%3A%2F%2Fdead.tracker.invalid%3A80%2Fannounce';
      final id = TorrentService.addMagnet(sparseMagnet, '/tmp/test_dl');
      expect(id, greaterThanOrEqualTo(0));
      expect(fake.addedMagnets, isNotEmpty);
      final enriched = Uri.parse(fake.addedMagnets.last);
      final trackers = enriched.queryParametersAll['tr'] ?? const [];
      expect(trackers.length, greaterThanOrEqualTo(5));
      expect(
        trackers.any((t) => t.startsWith('https://') || t.startsWith('http://')),
        isTrue,
      );
    });

    test(
        'TorrentResumeStore omits redundant nativeResumeBlob base64 from .meta.json while keeping .resume valid',
        () async {
      final tmpDir =
          await Directory.systemTemp.createTemp('xdm_resume_meta_test_');
      final prevPlatform = PathProviderPlatform.instance;
      PathProviderPlatform.instance = _TempPathProvider(tmpDir.path);
      addTearDown(() async {
        PathProviderPlatform.instance = prevPlatform;
        if (await tmpDir.exists()) {
          await tmpDir.delete(recursive: true);
        }
      });

      const magnet =
          'magnet:?xt=urn:btih:abcdef0123456789abcdef0123456789abcdef01&dn=Demo';
      final blob = Uint8List.fromList(List<int>.generate(128, (i) => i % 251));

      final ok = await TorrentResumeStore.saveAndWait(
        torrentId: 7,
        sourceUrl: magnet,
        fetchResumeData: () => blob,
        infoHash: 'abcdef0123456789abcdef0123456789abcdef01',
      );
      expect(ok, isTrue);

      final loaded = await TorrentResumeStore.loadResumeDataForSource(
        magnet,
        infoHash: 'abcdef0123456789abcdef0123456789abcdef01',
      );
      expect(loaded, equals(blob));

      final metaFiles = tmpDir
          .listSync(recursive: true)
          .whereType<File>()
          .where((f) => f.path.endsWith('.meta.json'))
          .toList();
      expect(metaFiles, isNotEmpty);
      final metaJson =
          jsonDecode(await metaFiles.first.readAsString()) as Map<String, dynamic>;
      expect(metaJson['hasNativeResumeData'], isTrue);
      expect(metaJson.containsKey('nativeResumeBlob'), isFalse);
    });

    test(
        'AdBlockerService hides external-domain fake buttons on uploadrar.com without hiding form submit buttons',
        () {
      final adBlocker = AdBlockerService.instance;
      final css = adBlocker.cssRulesForUrl('https://uploadrar.com/quwfdmx6smi5');
      expect(css, contains('not([href*="uploadrar.com"])'));
      expect(css, contains('display: none !important;'));
      expect(css, isNot(contains('button[type="submit"]')));
    });
  });
}
