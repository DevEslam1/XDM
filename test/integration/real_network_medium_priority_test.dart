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

    test(
      'HLS segment-level checkpoint/resume skips already-downloaded segments over real HTTP',
      () async {
        final seg0 = Uint8List.fromList(utf8.encode('SEG_ZERO_BYTES_'));
        final seg1 = Uint8List.fromList(utf8.encode('SEG_ONE_BYTES_'));
        final seg2 = Uint8List.fromList(utf8.encode('SEG_TWO_BYTES'));

        final hitCount = <String, int>{};
        final firstRunCancel = CancelToken();
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(() => server.close(force: true));

        server.listen((req) async {
          final path = req.uri.path;
          hitCount[path] = (hitCount[path] ?? 0) + 1;
          if (path == '/playlist.m3u8') {
            req.response
              ..statusCode = HttpStatus.ok
              ..headers.contentType = ContentType('application', 'vnd.apple.mpegurl')
              ..write('''#EXTM3U
#EXT-X-TARGETDURATION:4
#EXTINF:4.0,
seg0.ts
#EXTINF:4.0,
seg1.ts
#EXTINF:4.0,
seg2.ts
#EXT-X-ENDLIST
''');
          } else if (path == '/seg0.ts') {
            req.response.add(seg0);
          } else if (path == '/seg1.ts') {
            // Cancel right before finishing seg1 on the first attempt so seg0 is checkpointed
            if (hitCount[path] == 1 && !firstRunCancel.isCancelled) {
              firstRunCancel.cancel('simulated pause');
              req.response.statusCode = HttpStatus.internalServerError;
            } else {
              req.response.add(seg1);
            }
          } else if (path == '/seg2.ts') {
            req.response.add(seg2);
          } else {
            req.response.statusCode = HttpStatus.notFound;
          }
          await req.response.close();
        });

        final baseUrl = 'http://127.0.0.1:${server.port}';
        final tempFilePath = p.join(tempDir.path, 'resume_hls.part');
        final localFilePath = p.join(tempDir.path, 'resume_hls.mp4');
        final segsDir = Directory('$tempFilePath.segs');

        // Run 1: concurrency 1 so seg0 completes cleanly and seg1 triggers cancel
        final downloader = HlsDashDownloader(concurrency: 1, enableFfmpegRemux: false);
        await expectLater(
          downloader.download(
            url: '$baseUrl/playlist.m3u8',
            tempFilePath: tempFilePath,
            localFilePath: localFilePath,
            cancelToken: firstRunCancel,
            onProgress: (_) {},
          ),
          throwsA(anything),
        );

        // Checkpoint directory must persist after cancel with seg0 on disk
        expect(await segsDir.exists(), isTrue);
        expect(hitCount['/seg0.ts'], 1);

        // Run 2: resume — seg0 MUST NOT be re-requested from the server
        await downloader.download(
          url: '$baseUrl/playlist.m3u8',
          tempFilePath: tempFilePath,
          localFilePath: localFilePath,
          cancelToken: CancelToken(),
          onProgress: (_) {},
        );

        expect(hitCount['/seg0.ts'], 1, reason: 'seg0 should be reused from checkpoint');
        expect(hitCount['/seg2.ts'], 1);
        expect(await segsDir.exists(), isFalse, reason: 'checkpoint dir cleaned on completion');
        expect(
          await File(localFilePath).readAsBytes(),
          equals(Uint8List.fromList([...seg0, ...seg1, ...seg2])),
        );
      },
    );

    test(
      'HLS master with #EXT-X-MEDIA:TYPE=AUDIO fetches both video and separate audio segments over real HTTP',
      () async {
        final requested = <String>[];
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(() => server.close(force: true));

        server.listen((req) async {
          final path = req.uri.path;
          requested.add(path);
          if (path == '/master.m3u8') {
            req.response
              ..statusCode = HttpStatus.ok
              ..headers.contentType = ContentType('application', 'vnd.apple.mpegurl')
              ..write('''#EXTM3U
#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="aud",NAME="Default",DEFAULT=YES,URI="audio/a.m3u8"
#EXT-X-STREAM-INF:BANDWIDTH=4000000,RESOLUTION=1920x1080,AUDIO="aud"
video/v.m3u8
''');
          } else if (path == '/video/v.m3u8') {
            req.response.write('#EXTM3U\n#EXTINF:4.0,\nv0.m4s\n#EXT-X-ENDLIST\n');
          } else if (path == '/audio/a.m3u8') {
            req.response.write('#EXTM3U\n#EXTINF:4.0,\na0.m4s\n#EXT-X-ENDLIST\n');
          } else if (path == '/video/v0.m4s') {
            req.response.add(utf8.encode('VIDEO_TRACK_BYTES'));
          } else if (path == '/audio/a0.m4s') {
            req.response.add(utf8.encode('AUDIO_TRACK_BYTES'));
          } else {
            req.response.statusCode = HttpStatus.notFound;
          }
          await req.response.close();
        });

        final baseUrl = 'http://127.0.0.1:${server.port}';
        final tempFilePath = p.join(tempDir.path, 'hls_audio.part');
        final localFilePath = p.join(tempDir.path, 'hls_audio.mp4');

        await HlsDashDownloader(concurrency: 2).download(
          url: '$baseUrl/master.m3u8',
          tempFilePath: tempFilePath,
          localFilePath: localFilePath,
          cancelToken: CancelToken(),
          onProgress: (_) {},
        );

        expect(requested, contains('/video/v.m3u8'));
        expect(requested, contains('/video/v0.m4s'));
        expect(requested, contains('/audio/a.m3u8'));
        expect(requested, contains('/audio/a0.m4s'));
        expect(await File(localFilePath).exists(), isTrue);
      },
    );

    test(
      'HLS #EXT-X-BYTERANGE fetches Range (206) and falls back to slicing HTTP 200',
      () async {
        final fullBlob = Uint8List.fromList(utf8.encode('INIT__SEG_ONE__SEG_TWO__'));
        final seenRanges = <String>[];
        var forceHttp200OnSecond = false;

        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(() => server.close(force: true));

        server.listen((req) async {
          final path = req.uri.path;
          if (path == '/byterange.m3u8') {
            req.response
              ..statusCode = HttpStatus.ok
              ..headers.contentType = ContentType('application', 'vnd.apple.mpegurl')
              ..write('''#EXTM3U
#EXT-X-VERSION:4
#EXT-X-MAP:URI="media.mp4",BYTERANGE="6@0"
#EXTINF:4.0,
#EXT-X-BYTERANGE:9@6
media.mp4
#EXTINF:4.0,
#EXT-X-BYTERANGE:9
media.mp4
#EXT-X-ENDLIST
''');
          } else if (path == '/media.mp4') {
            final rangeHdr = req.headers.value(HttpHeaders.rangeHeader);
            if (rangeHdr != null) seenRanges.add(rangeHdr);
            if (rangeHdr != null && !forceHttp200OnSecond) {
              final m = RegExp(r'bytes=(\d+)-(\d+)').firstMatch(rangeHdr);
              final start = int.parse(m!.group(1)!);
              final end = int.parse(m.group(2)!);
              if (start == 15) forceHttp200OnSecond = true;
              req.response
                ..statusCode = HttpStatus.partialContent
                ..headers.set(HttpHeaders.contentRangeHeader, 'bytes \$start-\$end/\${fullBlob.length}')
                ..add(fullBlob.sublist(start, end + 1));
            } else {
              // Simulate origin ignoring Range and returning HTTP 200 full body
              req.response
                ..statusCode = HttpStatus.ok
                ..add(fullBlob);
            }
          } else {
            req.response.statusCode = HttpStatus.notFound;
          }
          await req.response.close();
        });

        final baseUrl = 'http://127.0.0.1:${server.port}';
        final tempFilePath = p.join(tempDir.path, 'br.part');
        final localFilePath = p.join(tempDir.path, 'br.mp4');

        // Run once with 206, then run again forcing HTTP 200 fallback
        await HlsDashDownloader(concurrency: 1, enableFfmpegRemux: false).download(
          url: '$baseUrl/byterange.m3u8',
          tempFilePath: tempFilePath,
          localFilePath: localFilePath,
          cancelToken: CancelToken(),
          onProgress: (_) {},
        );
        expect(await File(localFilePath).readAsString(), 'INIT__SEG_ONE__SEG_TWO__');
        expect(seenRanges, containsAll(['bytes=0-5', 'bytes=6-14', 'bytes=15-23']));

        // Now force HTTP 200 full-body responses for all ranges
        forceHttp200OnSecond = true;
        final localFilePath2 = p.join(tempDir.path, 'br_200.mp4');
        await HlsDashDownloader(concurrency: 1, enableFfmpegRemux: false).download(
          url: '$baseUrl/byterange.m3u8',
          tempFilePath: p.join(tempDir.path, 'br_200.part'),
          localFilePath: localFilePath2,
          cancelToken: CancelToken(),
          onProgress: (_) {},
        );
        expect(await File(localFilePath2).readAsString(), 'INIT__SEG_ONE__SEG_TWO__');
      },
    );

    test(
      'HLS master with #EXT-X-MEDIA:TYPE=SUBTITLES downloads sidecar .vtt file',
      () async {
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(() => server.close(force: true));

        server.listen((req) async {
          final path = req.uri.path;
          if (path == '/master.m3u8') {
            req.response
              ..statusCode = HttpStatus.ok
              ..headers.contentType = ContentType('application', 'vnd.apple.mpegurl')
              ..write('''#EXTM3U
#EXT-X-MEDIA:TYPE=SUBTITLES,GROUP-ID="subs",NAME="Arabic",LANGUAGE="ar",DEFAULT=YES,URI="subs/ar.m3u8"
#EXT-X-STREAM-INF:BANDWIDTH=2000000,RESOLUTION=1280x720,SUBTITLES="subs"
video/v.m3u8
''');
          } else if (path == '/video/v.m3u8') {
            req.response.write('#EXTM3U\n#EXTINF:4.0,\nv0.ts\n#EXT-X-ENDLIST\n');
          } else if (path == '/video/v0.ts') {
            req.response.add(utf8.encode('VIDEO_BYTES'));
          } else if (path == '/subs/ar.m3u8') {
            req.response.write('#EXTM3U\n#EXTINF:4.0,\ns0.vtt\n#EXT-X-ENDLIST\n');
          } else if (path == '/subs/s0.vtt') {
            req.response.write('WEBVTT\n\n00:00:00.000 --> 00:00:03.000\nمرحبا بالعالم\n');
          } else {
            req.response.statusCode = HttpStatus.notFound;
          }
          await req.response.close();
        });

        final baseUrl = 'http://127.0.0.1:${server.port}';
        final localFilePath = p.join(tempDir.path, 'movie.mp4');

        await HlsDashDownloader(concurrency: 2, enableFfmpegRemux: false).download(
          url: '$baseUrl/master.m3u8',
          tempFilePath: p.join(tempDir.path, 'movie.mp4.part'),
          localFilePath: localFilePath,
          cancelToken: CancelToken(),
          onProgress: (_) {},
        );

        expect(await File(localFilePath).readAsString(), 'VIDEO_BYTES');
        final subFile = File(p.join(tempDir.path, 'movie.ar.vtt'));
        expect(await subFile.exists(), isTrue);
        expect(await subFile.readAsString(), contains('مرحبا بالعالم'));
      },
    );
  });
}
