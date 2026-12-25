import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:dmx/core/services/engine/hls_dash_downloader.dart';
import 'package:dmx/core/services/retry_interceptor.dart';
import 'package:dmx/features/browser/services/download_interceptor.dart';
import 'package:encrypt/encrypt.dart' as enc;
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  HttpOverrides.global = null;
  group('Real HTTP Server Integration Tests', () {
    late Directory tempDir;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('xdm_real_net_test_');
    });

    tearDown(() async {
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });

    test(
      'HLS AES-128-CBC + fMP4 init segment downloads, decrypts & forwards headers over real HTTP',
      () async {
        final keyBytes = Uint8List.fromList(List<int>.generate(16, (i) => i + 1));
        final ivBytes = Uint8List.fromList(List<int>.generate(16, (i) => 0xA0 + i));
        final ivHex = ivBytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();

        Uint8List encryptSegment(Uint8List plain) {
          final encrypter = enc.Encrypter(
            enc.AES(enc.Key(keyBytes), mode: enc.AESMode.cbc),
          );
          return Uint8List.fromList(
            encrypter.encryptBytes(plain, iv: enc.IV(ivBytes)).bytes,
          );
        }

        final initPlain = Uint8List.fromList(utf8.encode('FTYP_INIT_HEADER_'));
        final seg0Plain = Uint8List.fromList(utf8.encode('SEGMENT_ZERO_PAYLOAD_123456'));
        final seg1Plain = Uint8List.fromList(utf8.encode('SEGMENT_ONE_PAYLOAD_ABCDEF'));
        final seg2Plain = Uint8List.fromList(utf8.encode('SEGMENT_TWO_FINAL_XYZ'));

        final seg0Enc = encryptSegment(seg0Plain);
        final seg1Enc = encryptSegment(seg1Plain);
        final seg2Enc = encryptSegment(seg2Plain);

        final seenRequests = <String, Map<String, String>>{};
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(() => server.close(force: true));

        server.listen((req) async {
          final path = req.uri.path;
          seenRequests[path] = {
            'referer': req.headers.value('referer') ?? '',
            'origin': req.headers.value('origin') ?? '',
            'cookie': req.headers.value('cookie') ?? '',
            'user-agent': req.headers.value('user-agent') ?? '',
          };

          if (path == '/master.m3u8') {
            req.response
              ..statusCode = HttpStatus.ok
              ..headers.contentType = ContentType('application', 'vnd.apple.mpegurl')
              ..write('''#EXTM3U
#EXT-X-STREAM-INF:BANDWIDTH=800000,RESOLUTION=640x360
low/index.m3u8
#EXT-X-STREAM-INF:BANDWIDTH=4500000,RESOLUTION=1920x1080
high/index.m3u8
''');
          } else if (path == '/high/index.m3u8') {
            req.response
              ..statusCode = HttpStatus.ok
              ..headers.contentType = ContentType('application', 'vnd.apple.mpegurl')
              ..write('''#EXTM3U
#EXT-X-VERSION:7
#EXT-X-TARGETDURATION:4
#EXT-X-MEDIA-SEQUENCE:0
#EXT-X-MAP:URI="init.mp4"
#EXT-X-KEY:METHOD=AES-128,URI="/keys/aes.key",IV=0x$ivHex
#EXTINF:4.0,
seg0.m4s
#EXTINF:4.0,
seg1.m4s
#EXTINF:4.0,
seg2.m4s
#EXT-X-ENDLIST
''');
          } else if (path == '/keys/aes.key') {
            req.response
              ..statusCode = HttpStatus.ok
              ..add(keyBytes);
          } else if (path == '/high/init.mp4') {
            req.response
              ..statusCode = HttpStatus.ok
              ..add(initPlain);
          } else if (path == '/high/seg0.m4s') {
            req.response
              ..statusCode = HttpStatus.ok
              ..add(seg0Enc);
          } else if (path == '/high/seg1.m4s') {
            req.response
              ..statusCode = HttpStatus.ok
              ..add(seg1Enc);
          } else if (path == '/high/seg2.m4s') {
            req.response
              ..statusCode = HttpStatus.ok
              ..add(seg2Enc);
          } else {
            req.response.statusCode = HttpStatus.notFound;
          }
          await req.response.close();
        });

        final baseUrl = 'http://127.0.0.1:${server.port}';
        final tempFilePath = p.join(tempDir.path, 'hls_out.part');
        final localFilePath = p.join(tempDir.path, 'hls_out.mp4');
        final progressEvents = <int>[];

        final downloader = HlsDashDownloader();
        await downloader.download(
          url: '$baseUrl/master.m3u8',
          tempFilePath: tempFilePath,
          localFilePath: localFilePath,
          cancelToken: CancelToken(),
          customUserAgent: 'XDM-Integration-UA/3.0.7',
          referer: 'https://player.example.com/watch/99',
          cookies: 'sid=secret_session_42',
          onProgress: (progress) {
            progressEvents.add(progress.downloadedBytes);
          },
        );

        // Verify highest quality variant was selected (never low)
        expect(seenRequests.containsKey('/high/index.m3u8'), isTrue);
        expect(seenRequests.containsKey('/low/index.m3u8'), isFalse);

        // Verify headers propagated to master, variant, key, init, and every segment
        for (final expectedPath in [
          '/master.m3u8',
          '/high/index.m3u8',
          '/keys/aes.key',
          '/high/init.mp4',
          '/high/seg0.m4s',
          '/high/seg1.m4s',
          '/high/seg2.m4s',
        ]) {
          final h = seenRequests[expectedPath];
          expect(h, isNotNull, reason: 'Missing request for $expectedPath');
          expect(h!['referer'], 'https://player.example.com/watch/99');
          expect(h['origin'], 'https://player.example.com');
          expect(h['cookie'], 'sid=secret_session_42');
          expect(h['user-agent'], 'XDM-Integration-UA/3.0.7');
        }

        // Verify exact decrypted + assembled output bytes
        final outFile = File(localFilePath);
        expect(await outFile.exists(), isTrue);
        final actualBytes = await outFile.readAsBytes();
        final expectedBytes = Uint8List.fromList([
          ...initPlain,
          ...seg0Plain,
          ...seg1Plain,
          ...seg2Plain,
        ]);
        expect(actualBytes, equals(expectedBytes));
        expect(progressEvents, isNotEmpty);
      },
    );

    test(
      'DASH MPD SegmentTemplate downloads video & audio representations over real HTTP',
      () async {
        final vInit = Uint8List.fromList(utf8.encode('VIDEO_INIT_'));
        final vSeg1 = Uint8List.fromList(utf8.encode('VIDEO_SEG_1_'));
        final vSeg2 = Uint8List.fromList(utf8.encode('VIDEO_SEG_2'));
        final aInit = Uint8List.fromList(utf8.encode('AUDIO_INIT_'));
        final aSeg1 = Uint8List.fromList(utf8.encode('AUDIO_SEG_1'));

        final requestedPaths = <String>[];
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(() => server.close(force: true));

        server.listen((req) async {
          final path = req.uri.path;
          requestedPaths.add(path);
          if (path == '/manifest.mpd') {
            req.response
              ..statusCode = HttpStatus.ok
              ..headers.contentType = ContentType('application', 'dash+xml')
              ..write('''<?xml version="1.0" encoding="UTF-8"?>
<MPD mediaPresentationDuration="PT8S" type="static">
  <Period>
    <AdaptationSet mimeType="video/mp4">
      <SegmentTemplate initialization="v_\$RepresentationID\$_init.mp4" media="v_\$RepresentationID\$_\$Number\$.m4s" timescale="1000" duration="4000" startNumber="1"/>
      <Representation id="1080p" bandwidth="5000000" width="1920" height="1080"/>
      <Representation id="360p" bandwidth="500000" width="640" height="360"/>
    </AdaptationSet>
    <AdaptationSet mimeType="audio/mp4">
      <SegmentTemplate initialization="a_\$RepresentationID\$_init.mp4" media="a_\$RepresentationID\$_\$Number\$.m4s" timescale="1000" duration="8000" startNumber="1"/>
      <Representation id="aac128" bandwidth="128000"/>
    </AdaptationSet>
  </Period>
</MPD>''');
          } else if (path == '/v_1080p_init.mp4') {
            req.response.add(vInit);
          } else if (path == '/v_1080p_1.m4s') {
            req.response.add(vSeg1);
          } else if (path == '/v_1080p_2.m4s') {
            req.response.add(vSeg2);
          } else if (path == '/a_aac128_init.mp4') {
            req.response.add(aInit);
          } else if (path == '/a_aac128_1.m4s') {
            req.response.add(aSeg1);
          } else {
            req.response.statusCode = HttpStatus.notFound;
          }
          await req.response.close();
        });

        final baseUrl = 'http://127.0.0.1:${server.port}';
        final tempFilePath = p.join(tempDir.path, 'dash_out.part');
        final localFilePath = p.join(tempDir.path, 'dash_out.mp4');

        await HlsDashDownloader().download(
          url: '$baseUrl/manifest.mpd',
          tempFilePath: tempFilePath,
          localFilePath: localFilePath,
          cancelToken: CancelToken(),
          onProgress: (_) {},
        );

        expect(requestedPaths, contains('/v_1080p_init.mp4'));
        expect(requestedPaths, contains('/v_1080p_1.m4s'));
        expect(requestedPaths, contains('/v_1080p_2.m4s'));
        expect(requestedPaths, contains('/a_aac128_init.mp4'));
        expect(requestedPaths, contains('/a_aac128_1.m4s'));
        expect(requestedPaths, isNot(contains('/v_360p_init.mp4')));

        final outFile = File(localFilePath);
        expect(await outFile.exists(), isTrue);
        expect(await outFile.length(), greaterThan(0));
      },
    );

    test(
      'ProfessionalRetryInterceptor honors real HTTP 429 Retry-After delay and succeeds',
      () async {
        int attempts = 0;
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(() => server.close(force: true));

        server.listen((req) async {
          attempts++;
          if (attempts == 1) {
            req.response
              ..statusCode = 429
              ..headers.set('Retry-After', '1')
              ..write('Rate limited');
          } else {
            req.response
              ..statusCode = 200
              ..write('OK_AFTER_RETRY');
          }
          await req.response.close();
        });

        final dio = Dio();
        dio.interceptors.add(ProfessionalRetryInterceptor(dio, maxRetries: 2));

        final sw = Stopwatch()..start();
        final resp = await dio.get<String>('http://127.0.0.1:${server.port}/file');
        sw.stop();

        expect(attempts, 2);
        expect(resp.statusCode, 200);
        expect(resp.data, 'OK_AFTER_RETRY');
        expect(sw.elapsedMilliseconds, greaterThanOrEqualTo(900));
      },
    );

    test(
      'DownloadInterceptor.verifyContentType follows cross-site 302 redirect and strips Origin/Cookie',
      () async {
        // Server B simulates cross-site CDN on localhost
        String? cdnOriginHeader;
        String? cdnCookieHeader;
        final cdnServer = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(() => cdnServer.close(force: true));

        cdnServer.listen((req) async {
          cdnOriginHeader = req.headers.value('origin');
          cdnCookieHeader = req.headers.value('cookie');
          req.response
            ..statusCode = HttpStatus.ok
            ..headers.set('content-type', 'application/zip')
            ..headers.set(
              'content-disposition',
              'attachment; filename="verified_release.zip"',
            )
            ..headers.set('content-length', '4096');
          await req.response.close();
        });

        // Server A simulates origin site on 127.0.0.1 redirecting to localhost
        final originServer = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(() => originServer.close(force: true));

        originServer.listen((req) async {
          req.response
            ..statusCode = HttpStatus.found
            ..headers.set(
              'location',
              'http://localhost:${cdnServer.port}/dl/verified_release.zip',
            );
          await req.response.close();
        });

        final interceptor = DownloadInterceptor(
          resolveDownloadProvider: () => throw UnimplementedError(),
          resolveActiveTab: () => null,
        );
        addTearDown(interceptor.dispose);

        final result = await interceptor.verifyContentType(
          'http://127.0.0.1:${originServer.port}/start',
          referer: 'http://127.0.0.1:${originServer.port}/page',
          timeout: const Duration(seconds: 5),
        );

        expect(result.isInconclusive, isFalse);
        expect(result.contentType, 'application/zip');
        expect(result.suggestedFileName, 'verified_release.zip');
        expect(
          result.finalUrl,
          'http://localhost:${cdnServer.port}/dl/verified_release.zip',
        );
        // Cross-site hop (127.0.0.1 -> localhost) must have stripped Origin & Cookie
        expect(cdnOriginHeader, isNull);
        expect(cdnCookieHeader, isNull);
      },
    );
  });
}
