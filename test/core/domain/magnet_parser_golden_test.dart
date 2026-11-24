import 'package:dmx/core/domain/magnet_parser.dart';
import 'package:dmx/core/domain/utils/url_specifications.dart';
import 'package:dmx/core/services/clipboard_service.dart';
import 'package:dmx/core/services/share_url_handler.dart';
import 'package:dmx/core/services/site_intelligence/site_intelligence_service.dart';
import 'package:dmx/core/services/torrent_resume_store.dart';
import 'package:dmx/core/utils/url_utils.dart' as url_utils;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../helpers/test_helpers.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  // Golden magnet corpus: v1 hex, v1 base32, v2 (with & without 1220 prefix,
  // plus 64-hex whose digest starts with 1220), hybrid, and tracker-only.
  const v1HexHash = 'DA39A3EE5E6B4B0D3255BFEF95601890AFD80709';
  const v1HexMagnet =
      'magnet:?xt=urn:btih:da39a3ee5e6b4b0d3255bfef95601890afd80709'
      '&dn=Ubuntu+v1&tr=http%3A%2F%2Ftracker.example.com%3A80%2Fannounce';

  // Base32 MR6EKEINW5KJPRFD6GPQPTHKMQEH3P5T -> 647C45110DB75497C4A3F19F07CCEA64087DBFB3
  const v1Base32Upper =
      'magnet:?xt=urn:btih:MR6EKEINW5KJPRFD6GPQPTHKMQEH3P5T&dn=Base32%20Upper';
  const v1Base32Lower =
      'magnet:?xt=urn:btih:mr6ekeinw5kjprfd6gpqpthkmqeh3p5t&dn=Base32%20Lower';
  const expectedBase32Hex = '647C45110DB75497C4A3F19F07CCEA64087DBFB3';

  const v2Hash =
      'E3B0C44298FC1C149AFBF4C8996FB92427AE41E4649B934CA495991B7852B855';
  const v2PrefixedMagnet =
      'magnet:?xt=urn:btmh:1220e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855'
      '&dn=Ubuntu+v2+Prefixed&tr=udp%3A%2F%2Ftracker.opentrackr.org%3A1337%2Fannounce';
  const v2UnprefixedMagnet =
      'magnet:?xt=urn:btmh:e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855'
      '&dn=Ubuntu+v2+Plain';
  // 64-hex hash whose digest itself starts with "1220" (must NOT be truncated to 60 chars)
  const v2DigestStartingWith1220 =
      '1220AABBCCDDEEFF00112233445566778899AABBCCDDEEFF0011223344556677';
  const v2DigestStartingWith1220Magnet =
      'magnet:?xt=urn:btmh:$v2DigestStartingWith1220&dn=Digest1220';

  const hybridMagnet =
      'magnet:?xt=urn:btih:1111111111111111111111111111111111111111'
      '&xt=urn:btmh:12202222222222222222222222222222222222222222222222222222222222222222'
      '&dn=Ubuntu+Hybrid&tr=udp%3A%2F%2Ftracker.example.com%3A6969';

  const trackerOnlyMagnet =
      'magnet:?tr=udp%3A%2F%2Ftracker.opentrackr.org%3A1337%2Fannounce&dn=TrackerOnly';

  const invalidMagnets = <String>[
    'magnet:',
    'magnet:?dn=NoHashOrTracker',
    'magnet:?invalid=true',
    'magnet:?xt=urn:btih:deadbeef',
    'magnet:?xt=urn:btmh:1220deadbeef',
    'magnet:?xt=urn:btmh:zzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzz',
    'magnet:?dn=foo_tr=bar',
    'magnet:?tr=',
    'https://example.com/file.zip',
  ];

  group('Golden magnet parsing - UrlSpecifications & url_utils', () {
    test(
        'accepts v1 hex, v1 base32 (upper/lower), v2 (1220 & plain), hybrid, tracker-only',
        () {
      for (final magnet in [
        v1HexMagnet,
        v1Base32Upper,
        v1Base32Lower,
        v2PrefixedMagnet,
        v2UnprefixedMagnet,
        v2DigestStartingWith1220Magnet,
        hybridMagnet,
      ]) {
        expect(url_utils.isMagnetUrl(magnet), isTrue,
            reason: 'url_utils failed $magnet');
        expect(UrlSpecifications.isMagnetUrl(magnet), isTrue,
            reason: 'UrlSpecifications failed $magnet');
      }

      // Tracker-only accepted by url_utils and lenient UrlSpecifications
      expect(url_utils.isMagnetUrl(trackerOnlyMagnet), isTrue);
      expect(UrlSpecifications.isMagnetUrl(trackerOnlyMagnet, strict: false),
          isTrue);
      // Preserves strict mode contract (P2-7)
      expect(UrlSpecifications.isMagnetUrl(trackerOnlyMagnet, strict: true),
          isFalse);
    });

    test('rejects all invalid magnet inputs across both entry points', () {
      for (final bad in invalidMagnets) {
        expect(url_utils.isMagnetUrl(bad), isFalse,
            reason: 'url_utils accepted $bad');
        expect(UrlSpecifications.isMagnetUrl(bad), isFalse,
            reason: 'UrlSpecifications(strict) accepted $bad');
        expect(UrlSpecifications.isMagnetUrl(bad, strict: false), isFalse,
            reason: 'UrlSpecifications(lenient) accepted $bad');
      }
    });

    test(
        'parseMagnetUrl returns canonical hashes/names/trackers in both utils and UrlSpecifications',
        () {
      // v1 hex
      final uV1 = url_utils.parseMagnetUrl(v1HexMagnet);
      final sV1 = UrlSpecifications.parseMagnetUrl(v1HexMagnet);
      expect(uV1['infoHash'], v1HexHash);
      expect(uV1['infoHashV1'], v1HexHash);
      expect(uV1['name'], 'Ubuntu v1');
      expect(uV1['isV1Only'], 'true');
      expect(sV1['infoHash'], v1HexHash);
      expect(sV1['infoHashV1'], v1HexHash);
      expect(sV1['name'], 'Ubuntu v1');
      expect(sV1['trackers'], ['http://tracker.example.com:80/announce']);

      // v1 base32 (upper & lower)
      final uB32 = url_utils.parseMagnetUrl(v1Base32Lower);
      final sB32 = UrlSpecifications.parseMagnetUrl(v1Base32Lower);
      expect(uB32['infoHash'], expectedBase32Hex);
      expect(uB32['infoHashV1'], expectedBase32Hex);
      expect(uB32['name'], 'Base32 Lower');
      expect(sB32['infoHash'], expectedBase32Hex);
      expect(sB32['infoHashV1'], expectedBase32Hex);
      expect(sB32['name'], 'Base32 Lower');

      // v2 btmh with 1220 prefix
      final uV2p = url_utils.parseMagnetUrl(v2PrefixedMagnet);
      final sV2p = UrlSpecifications.parseMagnetUrl(v2PrefixedMagnet);
      expect(uV2p['infoHashV2'], v2Hash.toUpperCase());
      expect(uV2p['infoHash'], v2Hash.toUpperCase());
      expect(uV2p['isV2Only'], 'true');
      expect(sV2p['infoHashV2'], v2Hash.toUpperCase());
      expect(sV2p['infoHash'], v2Hash.toUpperCase());
      expect(sV2p['isV2Only'], 'true');

      // v2 btmh without 1220 prefix
      final uV2u = url_utils.parseMagnetUrl(v2UnprefixedMagnet);
      final sV2u = UrlSpecifications.parseMagnetUrl(v2UnprefixedMagnet);
      expect(uV2u['infoHashV2'], v2Hash.toUpperCase());
      expect(uV2u['isV2Only'], 'true');
      expect(sV2u['infoHashV2'], v2Hash.toUpperCase());
      expect(sV2u['isV2Only'], 'true');

      // v2 64-hex digest starting with 1220 (must NOT lose first 4 chars)
      final u1220 = url_utils.parseMagnetUrl(v2DigestStartingWith1220Magnet);
      final s1220 =
          UrlSpecifications.parseMagnetUrl(v2DigestStartingWith1220Magnet);
      expect(u1220['infoHashV2'], v2DigestStartingWith1220);
      expect(s1220['infoHashV2'], v2DigestStartingWith1220);

      // Hybrid
      final uHyb = url_utils.parseMagnetUrl(hybridMagnet);
      final sHyb = UrlSpecifications.parseMagnetUrl(hybridMagnet);
      expect(uHyb['infoHashV1'], '1111111111111111111111111111111111111111');
      expect(uHyb['infoHashV2'],
          '2222222222222222222222222222222222222222222222222222222222222222');
      expect(uHyb['isHybrid'], 'true');
      expect(sHyb['infoHashV1'], '1111111111111111111111111111111111111111');
      expect(sHyb['infoHashV2'],
          '2222222222222222222222222222222222222222222222222222222222222222');
      expect(sHyb['isHybrid'], 'true');
      expect(sHyb['trackers'], ['udp://tracker.example.com:6969']);

      // Tracker-only
      final uTr = url_utils.parseMagnetUrl(trackerOnlyMagnet);
      final sTr = UrlSpecifications.parseMagnetUrl(trackerOnlyMagnet);
      expect(uTr['name'], 'TrackerOnly');
      expect(sTr['name'], 'TrackerOnly');
      expect(sTr['trackers'], ['udp://tracker.opentrackr.org:1337/announce']);
    });
  });

  group('Golden magnet entry points - ShareUrlHandler', () {
    test(
        'handleDeepLink accepts v1/v2/hybrid/tracker-only and rejects invalid magnets',
        () async {
      for (final valid in [
        v1HexMagnet,
        v1Base32Upper,
        v2PrefixedMagnet,
        v2UnprefixedMagnet,
        hybridMagnet,
        trackerOnlyMagnet,
      ]) {
        String? received;
        final deepLink = Uri(
          scheme: 'dmx',
          host: 'share',
          queryParameters: {'url': valid},
        );
        await ShareUrlHandler.handleDeepLink(
          deepLink,
          onUrl: (u) => received = u,
        );
        expect(received, equals(valid),
            reason: 'Deep link rejected valid magnet $valid');
      }

      for (final invalid in [
        'magnet:?invalid=true',
        'magnet:?xt=urn:btih:deadbeef',
        'magnet:?dn=NoHash',
      ]) {
        String? received;
        final deepLink = Uri(
          scheme: 'dmx',
          host: 'share',
          queryParameters: {'url': invalid},
        );
        await ShareUrlHandler.handleDeepLink(
          deepLink,
          onUrl: (u) => received = u,
        );
        expect(received, isNull,
            reason: 'Deep link accepted invalid magnet $invalid');
      }
    });

    testWidgets(
        'handle rejects invalid magnet links instead of opening AddDownloadDialog',
        (tester) async {
      await tester.pumpWidget(createTestApp(
        child: Builder(
          builder: (context) => GestureDetector(
            onTap: () => ShareUrlHandler.handle(
              context,
              'magnet:?invalid=true',
              isShareLaunch: false,
            ),
            child: const Text('Trigger'),
          ),
        ),
      ));
      await tester.tap(find.text('Trigger'));
      await tester.pumpAndSettle();

      expect(find.textContaining('Unsupported link'), findsOneWidget);
    });

    testWidgets(
        'handle accepts v2 btmh magnet and prefills dn in AddDownloadDialog',
        (tester) async {
      tester.view.physicalSize = const Size(820, 2400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(createTestApp(
        child: Builder(
          builder: (context) => GestureDetector(
            onTap: () => ShareUrlHandler.handle(
              context,
              v2PrefixedMagnet,
              isShareLaunch: false,
            ),
            child: const Text('TriggerV2'),
          ),
        ),
      ));
      await tester.tap(find.text('TriggerV2'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));

      expect(find.textContaining('Ubuntu v2 Prefixed'), findsWidgets);
    });

    testWidgets('handle accepts v1 base32, hybrid, and tracker-only magnets',
        (tester) async {
      tester.view.physicalSize = const Size(820, 2400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      for (final entry in [
        (magnet: v1Base32Upper, expectedName: 'Base32 Upper'),
        (magnet: hybridMagnet, expectedName: 'Ubuntu Hybrid'),
        (magnet: trackerOnlyMagnet, expectedName: 'TrackerOnly'),
      ]) {
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
        await tester.pumpWidget(createTestApp(
          child: Builder(
            key: ValueKey(entry.magnet),
            builder: (context) => GestureDetector(
              onTap: () => ShareUrlHandler.handle(
                context,
                entry.magnet,
                isShareLaunch: false,
              ),
              child: const Text('TriggerEntry'),
            ),
          ),
        ));
        await tester.tap(find.text('TriggerEntry'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));

        expect(find.textContaining(entry.expectedName), findsWidgets,
            reason:
                'ShareUrlHandler.handle did not prefill dn for ${entry.magnet}');
      }
    });
  });

  group('Golden magnet entry points - ClipboardService', () {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    String? clipboardText;

    setUp(() {
      SharedPreferences.setMockInitialValues({
        'clipboard_monitoring_enabled': true,
      });
      ClipboardService.bypassSecureStorage = true;
      clipboardText = null;
      messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.getData') {
          return <String, dynamic>{'text': clipboardText};
        }
        return null;
      });
    });

    tearDown(() {
      messenger.setMockMethodCallHandler(SystemChannels.platform, null);
    });

    test(
        'detects v1, v2 (1220 & plain), hybrid, and tracker-only magnets and rejects invalid',
        () async {
      final service = ClipboardService();

      for (final valid in [
        v1HexMagnet,
        v1Base32Upper,
        v1Base32Lower,
        v2PrefixedMagnet,
        v2UnprefixedMagnet,
        v2DigestStartingWith1220Magnet,
        hybridMagnet,
        trackerOnlyMagnet,
      ]) {
        service.resetForTesting();
        clipboardText = valid;
        final detected = await service.checkClipboardForUrl();
        expect(detected, equals(valid),
            reason: 'ClipboardService missed $valid');
      }

      for (final invalid in [
        'magnet:?invalid=true',
        'magnet:?xt=urn:btih:deadbeef',
        'magnet:?dn=foo_tr=bar',
      ]) {
        service.resetForTesting();
        clipboardText = invalid;
        final detected = await service.checkClipboardForUrl();
        expect(detected, isNull, reason: 'ClipboardService accepted $invalid');
      }
    });
  });

  group(
      'Golden magnet entry points - MagnetParser, SiteIntelligence & ResumeStore',
      () {
    test(
        'MagnetParser, SiteIntelligenceService, and TorrentResumeStore agree on canonical hashes',
        () {
      expect(MagnetParser.parse(v1Base32Lower).infoHash, expectedBase32Hex);
      expect(MagnetParser.parse(v2PrefixedMagnet).infoHashV2, v2Hash);
      expect(MagnetParser.parse(v2DigestStartingWith1220Magnet).infoHashV2,
          v2DigestStartingWith1220);

      final intelV2 =
          SiteIntelligenceService.instance.analyzeMagnet(v2PrefixedMagnet);
      expect(intelV2.infoHash, v2Hash);
      expect(intelV2.displayName, 'Ubuntu v2 Prefixed');
      expect(intelV2.trackers, ['udp://tracker.opentrackr.org:1337/announce']);

      final intelBase32 =
          SiteIntelligenceService.instance.analyzeMagnet(v1Base32Lower);
      expect(intelBase32.infoHash, expectedBase32Hex);
      expect(intelBase32.displayName, 'Base32 Lower');

      expect(
        TorrentResumeStore.extractCanonicalInfoHash(v2PrefixedMagnet),
        v2Hash.toLowerCase(),
      );
      expect(
        TorrentResumeStore.extractCanonicalInfoHash(v1Base32Lower),
        expectedBase32Hex.toLowerCase(),
      );
      expect(
        TorrentResumeStore.normalizeInfoHash('1220$v2Hash'),
        v2Hash.toLowerCase(),
      );
    });
  });
}
