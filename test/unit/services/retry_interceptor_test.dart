import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:dmx/core/services/retry_interceptor.dart';
import 'package:flutter_test/flutter_test.dart';

class _ScriptedAdapter implements HttpClientAdapter {
  _ScriptedAdapter(this._handler);

  final Future<ResponseBody> Function(RequestOptions options, int attempt)
      _handler;
  int callCount = 0;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    callCount++;
    return _handler(options, callCount);
  }

  @override
  void close({bool force = false}) {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('ProfessionalRetryInterceptor.parseRetryAfter', () {
    test('parses integer delta-seconds and clamps to [1s, 60s]', () {
      expect(
        ProfessionalRetryInterceptor.parseRetryAfter('5'),
        const Duration(seconds: 5),
      );
      expect(
        ProfessionalRetryInterceptor.parseRetryAfter('0'),
        const Duration(seconds: 1),
      );
      expect(
        ProfessionalRetryInterceptor.parseRetryAfter('-10'),
        const Duration(seconds: 1),
      );
      expect(
        ProfessionalRetryInterceptor.parseRetryAfter('999'),
        const Duration(seconds: 60),
      );
      expect(
        ProfessionalRetryInterceptor.parseRetryAfter('  12  '),
        const Duration(seconds: 12),
      );
    });

    test('parses RFC 1123 HTTP-date and clamps to [1s, 60s]', () {
      final now = DateTime.utc(2026, 5, 1, 12, 0, 0);
      expect(
        ProfessionalRetryInterceptor.parseRetryAfter(
          'Fri, 01 May 2026 12:00:15 GMT',
          now: now,
        ),
        const Duration(seconds: 15),
      );
      // Past date clamped to 1s
      expect(
        ProfessionalRetryInterceptor.parseRetryAfter(
          'Fri, 01 May 2026 11:55:00 GMT',
          now: now,
        ),
        const Duration(seconds: 1),
      );
      // Far future clamped to 60s
      expect(
        ProfessionalRetryInterceptor.parseRetryAfter(
          'Fri, 01 May 2026 12:10:00 GMT',
          now: now,
        ),
        const Duration(seconds: 60),
      );
    });

    test('returns null for null, empty, or malformed values', () {
      expect(ProfessionalRetryInterceptor.parseRetryAfter(null), isNull);
      expect(ProfessionalRetryInterceptor.parseRetryAfter(''), isNull);
      expect(ProfessionalRetryInterceptor.parseRetryAfter('   '), isNull);
      expect(ProfessionalRetryInterceptor.parseRetryAfter('not-a-date'), isNull);
    });
  });

  group('ProfessionalRetryInterceptor HTTP behavior', () {
    test('retries GET on 503 and resolves when subsequent attempt returns 200',
        () async {
      final dio = Dio();
      final adapter = _ScriptedAdapter((options, attempt) async {
        if (attempt == 1) {
          return ResponseBody.fromString(
            'unavailable',
            503,
            headers: {
              'retry-after': ['1'],
            },
          );
        }
        return ResponseBody.fromString('ok', 200);
      });
      dio.httpClientAdapter = adapter;
      dio.interceptors.add(ProfessionalRetryInterceptor(dio, maxRetries: 2));

      final res = await dio.get<String>('https://example.com/file.bin');
      expect(res.statusCode, 200);
      expect(res.data, 'ok');
      expect(adapter.callCount, 2);
    });

    test('does NOT retry non-idempotent POST or DELETE on 503', () async {
      final dio = Dio();
      final adapter = _ScriptedAdapter((options, attempt) async {
        return ResponseBody.fromString('unavailable', 503);
      });
      dio.httpClientAdapter = adapter;
      dio.interceptors.add(ProfessionalRetryInterceptor(dio, maxRetries: 2));

      await expectLater(
        dio.post<String>('https://example.com/submit'),
        throwsA(isA<DioException>()),
      );
      expect(adapter.callCount, 1);

      await expectLater(
        dio.delete<String>('https://example.com/item/1'),
        throwsA(isA<DioException>()),
      );
      expect(adapter.callCount, 2);
    });

    test('does NOT retry non-transient 404 responses', () async {
      final dio = Dio();
      final adapter = _ScriptedAdapter((options, attempt) async {
        return ResponseBody.fromString('missing', 404);
      });
      dio.httpClientAdapter = adapter;
      dio.interceptors.add(ProfessionalRetryInterceptor(dio, maxRetries: 2));

      await expectLater(
        dio.get<String>('https://example.com/missing'),
        throwsA(isA<DioException>()),
      );
      expect(adapter.callCount, 1);
    });

    test('stops retrying once maxRetries cap is exhausted', () async {
      final dio = Dio();
      final adapter = _ScriptedAdapter((options, attempt) async {
        return ResponseBody.fromString(
          'rate limited',
          429,
          headers: {
            'retry-after': ['1'],
          },
        );
      });
      dio.httpClientAdapter = adapter;
      dio.interceptors.add(ProfessionalRetryInterceptor(dio, maxRetries: 1));

      await expectLater(
        dio.head<dynamic>('https://example.com/file.bin'),
        throwsA(isA<DioException>()),
      );
      // 1 initial request + 1 retry = 2 total
      expect(adapter.callCount, 2);
    });

    test('never retries when CancelToken is cancelled during backoff', () async {
      final dio = Dio();
      final cancelToken = CancelToken();
      final adapter = _ScriptedAdapter((options, attempt) async {
        Future<void>.delayed(const Duration(milliseconds: 50), () {
          if (!cancelToken.isCancelled) cancelToken.cancel('user aborted');
        });
        return ResponseBody.fromString(
          'busy',
          503,
          headers: {
            'retry-after': ['1'],
          },
        );
      });
      dio.httpClientAdapter = adapter;
      dio.interceptors.add(ProfessionalRetryInterceptor(dio, maxRetries: 2));

      await expectLater(
        dio.get<String>(
          'https://example.com/file.bin',
          cancelToken: cancelToken,
        ),
        throwsA(isA<DioException>()),
      );
      expect(adapter.callCount, 1);
    });
  });
}
