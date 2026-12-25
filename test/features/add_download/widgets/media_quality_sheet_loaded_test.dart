import 'package:dmx/core/services/youtube_service.dart';
import 'package:dmx/features/add_download/widgets/media_quality_sheet.dart';
import 'package:dmx/features/settings/provider/settings_provider.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../helpers/test_helpers.dart';

List<Map<String, dynamic>> _mockStreams() => [
      {
        'title': 'NewPipe Video',
        'thumbnailUrl': 'https://img.example/thumb.jpg',
        'type': 'combined',
        'quality': '1080p',
        'url': 'https://googlevideo.com/c1080',
        'src': 'https://googlevideo.com/c1080',
        'size': 1000,
        'itag': 137,
        'format': 'mp4',
        'ext': 'mp4',
      },
      {
        'title': 'NewPipe Video',
        'thumbnailUrl': 'https://img.example/thumb.jpg',
        'type': 'video_audio',
        'quality': '720p',
        'url': 'https://googlevideo.com/m720',
        'src': 'https://googlevideo.com/m720',
        'audioSrc': 'https://googlevideo.com/a720',
        'audio_url': 'https://googlevideo.com/a720',
        'size': 600,
        'videoSize': 500,
        'audioSize': 100,
        'video_size': 500,
        'audio_size': 100,
        'itag': 22,
        'format': 'mp4',
        'ext': 'mp4',
      },
      {
        'title': 'NewPipe Video',
        'thumbnailUrl': 'https://img.example/thumb.jpg',
        'type': 'audio',
        'quality': '160kbps',
        'url': 'https://googlevideo.com/a160f',
        'src': 'https://googlevideo.com/a160f',
        'size': 50,
        'ext': 'm4a',
      },
      {
        'title': 'NewPipe Video',
        'thumbnailUrl': 'https://img.example/thumb.jpg',
        'type': 'video_only',
        'quality': '480p',
        'url': 'https://googlevideo.com/v480',
        'src': 'https://googlevideo.com/v480',
        'size': 70,
        'ext': 'webm',
        'format': 'webm',
      },
    ];

void _big(WidgetTester tester) {
  tester.view.physicalSize = const Size(1000, 2400);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
}

void _drain(WidgetTester tester) {
  while (tester.takeException() != null) {}
}

Future<void> _openSheet(WidgetTester tester,
    {String videoUrl = 'https://www.youtube.com/watch?v=dQw4w9WgXcQ'}) async {
  await tester.pumpWidget(createTestApp(
    child: Builder(builder: (context) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (context.mounted) {
          showModalBottomSheet<dynamic>(
            context: context,
            isScrollControlled: true,
            backgroundColor: Colors.transparent,
            builder: (_) => MediaQualitySheet(videoUrl: videoUrl),
          );
        }
      });
      return const SizedBox.shrink();
    }),
  ));
  await tester.pump();
}

Future<void> _pumpUntil(WidgetTester tester, Finder target,
    {int maxSeconds = 20}) async {
  for (var i = 0; i < maxSeconds; i++) {
    if (target.evaluate().isNotEmpty) return;
    await tester.pump(const Duration(seconds: 1));
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(setupTestPluginMocks);

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    final settings = SettingsProvider.instance;
    await settings.load();
    YoutubeService.clearStreamCacheForTesting();
    YoutubeService.resetClientCooldowns();
    YoutubeService.mockNewPipeStreams = null;
  });

  tearDown(() {
    YoutubeService.mockNewPipeStreams = null;
  });

  group('MediaQualitySheet fetched', () {
    testWidgets('shows loading then renders fetched streams', (tester) async {
      _big(tester);
      YoutubeService.mockNewPipeStreams = (_) async {
        await Future<void>.delayed(const Duration(milliseconds: 500));
        return _mockStreams();
      };

      await _openSheet(tester);
      await tester.pump(const Duration(milliseconds: 100));

      expect(find.text('Fetching available streams...'), findsOneWidget);

      await tester.pump(const Duration(seconds: 1));
      await tester.pump(const Duration(milliseconds: 200));
      _drain(tester);

      expect(find.text('NewPipe Video'), findsOneWidget);
      expect(find.text('YOUTUBE VIDEO QUALITY'), findsOneWidget);
      expect(find.text('RECOMMENDED'), findsOneWidget);
    });

    testWidgets('switching tabs and refreshing keeps the sheet stable',
        (tester) async {
      _big(tester);
      YoutubeService.mockNewPipeStreams = (_) async => _mockStreams();

      await _openSheet(tester);
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pump(const Duration(milliseconds: 200));
      _drain(tester);

      expect(find.text('NewPipe Video'), findsOneWidget);

      await tester.tap(find.byIcon(Icons.audiotrack_rounded));
      await tester.pump(const Duration(milliseconds: 300));
      _drain(tester);

      expect(find.text('AUDIO'), findsWidgets);

      await tester.tap(find.byIcon(Icons.refresh_rounded));
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pump(const Duration(milliseconds: 200));
      _drain(tester);

      expect(find.byType(MediaQualitySheet), findsOneWidget);
    });

    testWidgets('surfaces an error state when no streams are returned',
        (tester) async {
      _big(tester);
      YoutubeService.mockNewPipeStreams = (_) async =>
          throw Exception('Cannot reach NewPipe extractor');

      await _openSheet(tester,
          videoUrl: 'https://www.youtube.com/watch?v=ERRdQw4w9Wg');
      await _pumpUntil(tester, find.text('RETRY'));
      _drain(tester);

      expect(
        find.textContaining('Could not extract media streams via NewPipe'),
        findsOneWidget,
      );
      expect(find.text('RETRY'), findsOneWidget);

      await tester.tap(find.text('RETRY'));
      await tester.pump();
      await _pumpUntil(tester, find.text('RETRY'));
      _drain(tester);

      expect(
        find.textContaining('Could not extract media streams via NewPipe'),
        findsOneWidget,
      );
    });
  });
}
