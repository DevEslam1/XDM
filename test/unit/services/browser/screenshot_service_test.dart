import 'dart:convert';
import 'dart:typed_data';
import 'package:dmx/features/browser/services/screenshot_service.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:flutter_test/flutter_test.dart';

class _MockWebViewController implements InAppWebViewController {
  Uint8List? screenshotBytes;
  Object? jsResult;
  bool throwOnTakeScreenshot = false;

  @override
  Future<Uint8List?> takeScreenshot({
    ScreenshotConfiguration? screenshotConfiguration,
  }) async {
    if (throwOnTakeScreenshot) throw Exception('surface unavailable');
    return screenshotBytes;
  }

  @override
  Future<dynamic> evaluateJavascript({
    required String source,
    ContentWorld? contentWorld,
  }) async {
    return jsResult;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('ScreenshotService Tests [Browser 10/10]', () {
    late _MockWebViewController mockController;

    setUp(() {
      mockController = _MockWebViewController();
    });

    test('capturePage calls takeScreenshot and returns bytes', () async {
      final sample = Uint8List.fromList([1, 2, 3, 4]);
      mockController.screenshotBytes = sample;

      final result = await ScreenshotService.capturePage(mockController);
      expect(result, equals(sample));
    });

    test('capturePage blocks incognito screenshots unless allowIncognito is set',
        () async {
      final sample = Uint8List.fromList([1, 2, 3]);
      mockController.screenshotBytes = sample;

      expect(
        await ScreenshotService.capturePage(mockController, isIncognito: true),
        isNull,
      );
      expect(
        await ScreenshotService.capturePage(
          mockController,
          isIncognito: true,
          allowIncognito: true,
        ),
        equals(sample),
      );
    });

    test('capturePage swallows platform exceptions gracefully', () async {
      mockController.throwOnTakeScreenshot = true;
      expect(await ScreenshotService.capturePage(mockController), isNull);
    });

    test('captureFullPage decodes base64 PNG when JS rasterization succeeds',
        () async {
      final expected = Uint8List.fromList([137, 80, 78, 71, 1, 2]);
      mockController.jsResult =
          'data:image/png;base64,${base64Encode(expected)}';

      final result = await ScreenshotService.captureFullPage(mockController);
      expect(result, equals(expected));
    });

    test('captureFullPage falls back to takeScreenshot when JS returns null',
        () async {
      mockController.jsResult = null;
      final sample = Uint8List.fromList([5, 6, 7]);
      mockController.screenshotBytes = sample;

      final result = await ScreenshotService.captureFullPage(mockController);
      expect(result, equals(sample));
    });
  });
}
