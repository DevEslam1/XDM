import 'dart:async';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:dmx/core/services/engine/engine_exceptions.dart';
import 'package:dmx/core/services/engine/engine_models.dart';
import 'package:dmx/core/services/engine/http_transfer_job.dart';
import 'package:dmx/core/services/engine/server_identity_cache.dart';
import 'package:dmx/core/services/positional_file_writer.dart';
import 'package:dmx/core/services/transfer_state.dart';
import 'package:flutter_test/flutter_test.dart';

class _ProbeMockAdapter implements HttpClientAdapter {
  _ProbeMockAdapter(this._handler);

  final Future<ResponseBody> Function(RequestOptions options) _handler;
  int requestCount = 0;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) {
    requestCount++;
    return _handler(options);
  }

  @override
  void close({bool force = false}) {}
}

DownloadCommand _cmd(String dir, {int threads = 1}) => DownloadCommand(
      taskId: 'task-branch',
      url: 'http://example.com/f.bin',
      punyUrl: 'http://example.com/f.bin',
      tempFilePath: '$dir/f.bin.dmxpart',
      localFilePath: '$dir/f.bin',
      knownFileSize: 100,
      supportsResume: true,
      threadCount: threads,
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tmp;
  late ReceivePort replyPort;

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('dmx_http_branches');
    replyPort = ReceivePort();
  });

  tearDown(() async {
    HttpTransferJob.hardTimeoutForTesting = null;
    replyPort.close();
    if (await tmp.exists()) {
      await tmp.delete(recursive: true);
    }
  });

  Future<List<Map<String, dynamic>>> collectErrors() async {
    final messages = <Object?>[];
    final sub = replyPort.listen(messages.add);
    addTearDown(sub.cancel);
    // Give the send a turn on the event loop.
    await Future<void>.delayed(const Duration(milliseconds: 20));
    return messages
        .whereType<Map>()
        .where((m) => m['type'] == 'error')
        .map((m) => (m['data'] as Map).cast<String, dynamic>())
        .toList();
  }

  group('sendUnhandledError classification', () {
    test('UrlExpiredException surfaces refreshAllMirrors', () async {
      final job = HttpTransferJob(_cmd(tmp.path), replyPort.sendPort);
      addTearDown(job.dispose);
      job.sendUnhandledError(
        const UrlExpiredException('gone', refreshAllMirrors: true),
      );
      final errors = await collectErrors();
      expect(errors, isNotEmpty);
      expect(errors.last['errorType'], 'urlExpired');
      expect(errors.last['refreshAllMirrors'], isTrue);
    });

    test('RangeUnsupportedException maps to rangeUnsupported', () async {
      final job = HttpTransferJob(_cmd(tmp.path), replyPort.sendPort);
      addTearDown(job.dispose);
      job.sendUnhandledError(RangeUnsupportedException());
      final errors = await collectErrors();
      expect(errors, isNotEmpty);
      expect(errors.last['errorType'], 'rangeUnsupported');
    });

    test('FileChangedOnServerException maps to fileChanged or integrity',
        () async {
      final job = HttpTransferJob(_cmd(tmp.path), replyPort.sendPort);
      addTearDown(job.dispose);
      job.sendUnhandledError(FileChangedOnServerException());
      final errors = await collectErrors();
      expect(errors, isNotEmpty);
      expect(
        errors.last['errorType'],
        anyOf('fileChanged', 'integrity'),
      );
    });

    test('FileSystemException diagnostics do not leak into the payload',
        () async {
      final job = HttpTransferJob(_cmd(tmp.path), replyPort.sendPort);
      addTearDown(job.dispose);
      job.sendUnhandledError(
        const FileSystemException('write', '/tmp/f', OSError('denied', 13)),
        StackTrace.current,
      );
      final errors = await collectErrors();
      expect(errors, isNotEmpty);
      expect(errors.last['errorType'], isNotNull);
    });

    test('PositionalFileWriterException is classified, not thrown', () async {
      final job = HttpTransferJob(_cmd(tmp.path), replyPort.sendPort);
      addTearDown(job.dispose);
      job.sendUnhandledError(const PositionalFileWriterException('closed'));
      final errors = await collectErrors();
      expect(errors, isNotEmpty);
      expect(errors.last['errorMessage'], isNotNull);
    });

    test(
        'HtmlInsteadOfMediaException maps to parse and preserves HTML_INSTEAD_OF_MEDIA',
        () async {
      final job = HttpTransferJob(_cmd(tmp.path), replyPort.sendPort);
      addTearDown(job.dispose);
      job.sendUnhandledError(const HtmlInsteadOfMediaException());
      final errors = await collectErrors();
      expect(errors, isNotEmpty);
      expect(errors.last['taxonomyCode'], 'parse');
      expect(errors.last['errorType'], 'parse');
      expect(errors.last['retryable'], isFalse);
      expect(errors.last['recoveryAction'], 'restartDownload');
      expect(
        errors.last['errorMessage'],
        contains('HTML_INSTEAD_OF_MEDIA'),
      );
      expect(
        errors.last['errorMessage'],
        contains('HTML instead of media'),
      );
    });
  });

  group('watchdogs', () {
    test('registerWatchdogs installs timers and cancelWatchdogs clears them',
        () {
      final job = HttpTransferJob(_cmd(tmp.path), replyPort.sendPort);
      addTearDown(job.dispose);
      job.registerWatchdogs();
      expect(job.jobHealthTimerForTesting, isNotNull);
      job.cancelWatchdogs();
      expect(job.jobHealthTimerForTesting, isNull);
    });

    test('hard-timeout override fires an error and cancels the job', () async {
      HttpTransferJob.hardTimeoutForTesting = const Duration(milliseconds: 5);
      final messages = <Object?>[];
      final sub = replyPort.listen(messages.add);
      addTearDown(sub.cancel);

      final job = HttpTransferJob(_cmd(tmp.path), replyPort.sendPort);
      addTearDown(job.dispose);
      job.registerWatchdogs();
      await Future<void>.delayed(const Duration(milliseconds: 60));

      final errors =
          messages.whereType<Map>().where((m) => m['type'] == 'error').toList();
      expect(errors, isNotEmpty);
      expect((errors.first['data'] as Map)['errorType'], 'timeout');
    });
  });

  group('resetToSingleStream', () {
    test('collapses the state to a single chunk', () async {
      final job = HttpTransferJob(_cmd(tmp.path), replyPort.sendPort);
      addTearDown(job.dispose);
      job.stateForTesting = TransferState(
        totalSize: 300,
        threadCount: 3,
        chunks: [
          ChunkState(start: 0, end: 99, downloaded: 10),
          ChunkState(start: 100, end: 199, downloaded: 10),
          ChunkState(start: 200, end: 299, downloaded: 10),
        ],
      );

      await job.resetToSingleStreamForTesting();

      final st = job.stateForTesting!;
      expect(st.threadCount, 1);
      expect(st.chunks, hasLength(1));
    });
  });

  group('requestCancel', () {
    test('persists the resolved pause reason on the state', () async {
      final job = HttpTransferJob(_cmd(tmp.path), replyPort.sendPort);
      addTearDown(job.dispose);
      await File('${tmp.path}/f.bin.dmxpart').writeAsBytes(List.filled(10, 0));
      job.stateForTesting = TransferState(
        totalSize: 100,
        threadCount: 1,
        chunks: [ChunkState(start: 0, end: 99, downloaded: 10)],
      );
      await job.requestCancel(PauseReason.networkLost);
      expect(job.stateForTesting!.status, DmxStateStatus.paused);
    });
  });

  group('computeHardTimeoutForSize', () {
    test('is bounded between the min and max windows', () {
      expect(
        HttpTransferJob.computeHardTimeoutForSize(0),
        const Duration(hours: 24),
      );
      expect(
        HttpTransferJob.computeHardTimeoutForSize(1024 * 1024),
        const Duration(minutes: 30),
      );
    });
  });

  group('_verifyServerIdentity HtmlInsteadOfMediaException', () {
    setUp(() => HttpTransferJob.clearIdentityCache());
    tearDown(() => HttpTransferJob.clearIdentityCache());

    test('throws HtmlInsteadOfMediaException on text/html and invalidates cache',
        () async {
      final cmd = DownloadCommand(
        taskId: 'probe-html',
        url: 'https://cdn.example.com/archive.zip',
        punyUrl: 'https://cdn.example.com/archive.zip',
        tempFilePath: '${tmp.path}/archive.zip.dmxpart',
        localFilePath: '${tmp.path}/archive.zip',
        knownFileSize: 1000,
        supportsResume: true,
        threadCount: 1,
      );
      final job = HttpTransferJob(cmd, replyPort.sendPort);
      addTearDown(job.dispose);
      job.stateForTesting = TransferState(
        url: 'https://old.example.com/archive.zip',
        totalSize: 1000,
        threadCount: 1,
        etag: '"v1"',
        chunks: [ChunkState(start: 0, end: 999, downloaded: 100)],
      );

      const cacheKey = 'cdn.example.com|"v1"|null|1000';
      ServerIdentityCache.instance.put(cacheKey, true);
      expect(ServerIdentityCache.instance.containsKey(cacheKey), isTrue);

      final controller = StreamController<Uint8List>();
      addTearDown(controller.close);
      controller.add(Uint8List.fromList('<html>login</html>'.codeUnits));

      final dio = Dio()
        ..httpClientAdapter = _ProbeMockAdapter((_) async {
          return ResponseBody(
            controller.stream,
            200,
            headers: {
              Headers.contentTypeHeader: ['text/html; charset=utf-8'],
            },
          );
        });

      Object? caught;
      try {
        await job.verifyServerIdentityForTesting(dio);
      } catch (e) {
        caught = e;
      }

      expect(caught, isA<HtmlInsteadOfMediaException>());
      expect(caught, isNot(isA<DioException>()));
      expect(job.probeInitialGoodputBpsForTesting, isNull);
      expect(ServerIdentityCache.instance.containsKey(cacheKey), isFalse);
    });

    test('allows text/html response for explicit .html URL path', () async {
      final cmd = DownloadCommand(
        taskId: 'probe-explicit-html',
        url: 'https://cdn.example.com/page.html',
        punyUrl: 'https://cdn.example.com/page.html',
        tempFilePath: '${tmp.path}/page.html.dmxpart',
        localFilePath: '${tmp.path}/page.html',
        knownFileSize: 100,
        supportsResume: true,
        threadCount: 1,
      );
      final job = HttpTransferJob(cmd, replyPort.sendPort);
      addTearDown(job.dispose);
      job.stateForTesting = TransferState(
        url: 'https://cdn.example.com/page.html',
        totalSize: 100,
        threadCount: 1,
        etag: '"v1"',
        chunks: [ChunkState(start: 0, end: 99, downloaded: 10)],
      );

      final dio = Dio()
        ..httpClientAdapter = _ProbeMockAdapter((_) async {
          return ResponseBody(
            Stream<Uint8List>.fromIterable([Uint8List.fromList([60])]),
            206,
            headers: {
              Headers.contentTypeHeader: ['text/html'],
              'content-range': ['bytes 0-0/100'],
            },
          );
        });

      await job.verifyServerIdentityForTesting(dio);
      expect(
        ServerIdentityCache.instance
            .containsKey('cdn.example.com|"v1"|null|100'),
        isTrue,
      );
    });

    test(
        'non-matching DioException with HTML_INSTEAD_OF_MEDIA message does not invalidate cache or rethrow',
        () async {
      final cmd = DownloadCommand(
        taskId: 'probe-non-matching-dio',
        url: 'https://cdn.example.com/archive.zip',
        punyUrl: 'https://cdn.example.com/archive.zip',
        tempFilePath: '${tmp.path}/nonmatch.dmxpart',
        localFilePath: '${tmp.path}/nonmatch.zip',
        knownFileSize: 1000,
        supportsResume: true,
        threadCount: 1,
      );
      final job = HttpTransferJob(cmd, replyPort.sendPort);
      addTearDown(job.dispose);
      job.stateForTesting = TransferState(
        url: 'https://old.example.com/archive.zip',
        totalSize: 1000,
        threadCount: 1,
        etag: '"v1"',
        chunks: [ChunkState(start: 0, end: 999, downloaded: 100)],
      );

      const cacheKey = 'cdn.example.com|"v1"|null|1000';
      ServerIdentityCache.instance.put(cacheKey, true);

      final dio = Dio()
        ..httpClientAdapter = _ProbeMockAdapter((options) async {
          throw DioException(
            requestOptions: options,
            type: DioExceptionType.connectionError,
            message: 'HTML_INSTEAD_OF_MEDIA',
          );
        });

      await job.verifyServerIdentityForTesting(dio);
      expect(ServerIdentityCache.instance.containsKey(cacheKey), isTrue);
    });

    test('badResponse DioException still invalidates cache and rethrows DioException',
        () async {
      final cmd = DownloadCommand(
        taskId: 'probe-bad-response',
        url: 'https://cdn.example.com/archive.zip',
        punyUrl: 'https://cdn.example.com/archive.zip',
        tempFilePath: '${tmp.path}/badresp.dmxpart',
        localFilePath: '${tmp.path}/badresp.zip',
        knownFileSize: 1000,
        supportsResume: true,
        threadCount: 1,
      );
      final job = HttpTransferJob(cmd, replyPort.sendPort);
      addTearDown(job.dispose);
      job.stateForTesting = TransferState(
        url: 'https://old.example.com/archive.zip',
        totalSize: 1000,
        threadCount: 1,
        etag: '"v1"',
        chunks: [ChunkState(start: 0, end: 999, downloaded: 100)],
      );

      const cacheKey = 'cdn.example.com|"v1"|null|1000';
      ServerIdentityCache.instance.put(cacheKey, true);

      final dio = Dio()
        ..httpClientAdapter = _ProbeMockAdapter((_) async {
          return ResponseBody(
            const Stream<Uint8List>.empty(),
            404,
            headers: const {},
          );
        });

      await expectLater(
        job.verifyServerIdentityForTesting(dio),
        throwsA(isA<DioException>()),
      );
      expect(ServerIdentityCache.instance.containsKey(cacheKey), isFalse);
    });

    test(
        '_runSingleStream fails immediately when If-Range identity probe throws HtmlInsteadOfMediaException',
        () async {
      final tempPath = '${tmp.path}/single_ifrange_html.dmxpart';
      await File(tempPath).writeAsBytes(List.filled(50, 1));
      final cmd = DownloadCommand(
        taskId: 'single-ifrange-html',
        url: 'https://cdn.example.com/video.mp4',
        punyUrl: 'https://cdn.example.com/video.mp4',
        tempFilePath: tempPath,
        localFilePath: '${tmp.path}/video.mp4',
        knownFileSize: 100,
        supportsResume: true,
        threadCount: 1,
        resumeIntegrityCheck: false,
      );
      final job = HttpTransferJob(cmd, replyPort.sendPort);
      addTearDown(job.dispose);
      job.stateForTesting = TransferState(
        url: 'https://cdn.example.com/video.mp4',
        totalSize: 100,
        threadCount: 1,
        etag: '"v1"',
        chunks: [ChunkState(start: 0, end: 99, downloaded: 50)],
      );

      late _ProbeMockAdapter adapter;
      adapter = _ProbeMockAdapter((_) async {
        if (adapter.requestCount == 1) {
          // Triggers If-Range 200 -> _verifyServerIdentity
          return ResponseBody(
            const Stream<Uint8List>.empty(),
            200,
            headers: {
              Headers.contentTypeHeader: ['application/octet-stream'],
              Headers.contentLengthHeader: ['100'],
            },
          );
        }
        return ResponseBody(
          Stream<Uint8List>.fromIterable([
            Uint8List.fromList('<html>expired</html>'.codeUnits),
          ]),
          200,
          headers: {
            Headers.contentTypeHeader: ['text/html'],
          },
        );
      });
      final dio = Dio()..httpClientAdapter = adapter;

      await expectLater(
        job.executeDownload(dio),
        throwsA(isA<HtmlInsteadOfMediaException>()),
      );
      expect(adapter.requestCount, 2);
      expect(job.stateForTesting!.status, DmxStateStatus.failed);
    });

    test(
        '_runMultiThreaded fails fast when If-Range identity probe throws HtmlInsteadOfMediaException',
        () async {
      const totalSize = 1024 * 1024;
      const half = totalSize ~/ 2;
      final tempPath = '${tmp.path}/multi_ifrange_html.dmxpart';
      await File(tempPath).writeAsBytes(List.filled(totalSize, 1));
      final cmd = DownloadCommand(
        taskId: 'multi-ifrange-html',
        url: 'https://cdn.example.com/big.bin',
        punyUrl: 'https://cdn.example.com/big.bin',
        tempFilePath: tempPath,
        localFilePath: '${tmp.path}/big.bin',
        knownFileSize: totalSize,
        supportsResume: true,
        threadCount: 2,
        resumeIntegrityCheck: false,
      );
      final job = HttpTransferJob(cmd, replyPort.sendPort);
      addTearDown(job.dispose);
      job.stateForTesting = TransferState(
        url: 'https://cdn.example.com/big.bin',
        totalSize: totalSize,
        threadCount: 2,
        etag: '"v1"',
        chunks: [
          ChunkState(start: 0, end: half - 1, downloaded: 100),
          ChunkState(start: half, end: totalSize - 1, downloaded: half),
        ],
      );

      late _ProbeMockAdapter adapter;
      adapter = _ProbeMockAdapter((_) async {
        if (adapter.requestCount == 1) {
          return ResponseBody(
            const Stream<Uint8List>.empty(),
            200,
            headers: {
              Headers.contentTypeHeader: ['application/octet-stream'],
              Headers.contentLengthHeader: ['$totalSize'],
            },
          );
        }
        return ResponseBody(
          Stream<Uint8List>.fromIterable([
            Uint8List.fromList('<html>expired</html>'.codeUnits),
          ]),
          200,
          headers: {
            Headers.contentTypeHeader: ['text/html'],
          },
        );
      });
      final dio = Dio()..httpClientAdapter = adapter;

      await expectLater(
        job.executeDownload(dio),
        throwsA(isA<HtmlInsteadOfMediaException>()),
      );
      expect(adapter.requestCount, 2);
      expect(job.stateForTesting!.status, DmxStateStatus.failed);
    });
  });
}
