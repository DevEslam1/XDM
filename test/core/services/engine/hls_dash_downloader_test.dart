import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:dmx/core/services/engine/hls_dash_downloader.dart';
import 'package:encrypt/encrypt.dart' as enc;
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

class _FakeAdapter implements HttpClientAdapter {
  _FakeAdapter(this.handler);

  final Future<ResponseBody> Function(RequestOptions options) handler;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) =>
      handler(options);

  @override
  void close({bool force = false}) {}
}

void main() {
  group('HlsDashDownloader.isHlsOrDashUrl', () {
    test('detects .m3u8, .mpd, and manifest MIME types', () {
      expect(
        HlsDashDownloader.isHlsOrDashUrl(
            'https://cdn.example.com/hls/master.m3u8?token=abc'),
        isTrue,
      );
      expect(
        HlsDashDownloader.isHlsOrDashUrl('https://cdn.example.com/dash/video.mpd'),
        isTrue,
      );
      expect(
        HlsDashDownloader.isHlsOrDashUrl(
          'https://cdn.example.com/stream',
          contentType: 'application/vnd.apple.mpegurl',
        ),
        isTrue,
      );
      expect(
        HlsDashDownloader.isHlsOrDashUrl('https://cdn.example.com/file.mp4'),
        isFalse,
      );
    });
  });

  group('HLS playlist parsing & AES-128 decryption', () {
    test('picks highest bandwidth variant and resolves relative URIs', () {
      const master = '''
#EXTM3U
#EXT-X-STREAM-INF:BANDWIDTH=800000,RESOLUTION=640x360
low/index.m3u8
#EXT-X-STREAM-INF:BANDWIDTH=4500000,RESOLUTION=1920x1080
hd/1080p.m3u8
#EXT-X-STREAM-INF:BANDWIDTH=1800000,RESOLUTION=1280x720
med/720p.m3u8
''';
      final base = Uri.parse('https://cdn.filemoon.sx/videos/abc/master.m3u8');
      expect(HlsDashDownloader.isHlsMasterPlaylist(master), isTrue);
      final variants = HlsDashDownloader.parseHlsMasterPlaylist(master, base);
      expect(variants.length, 3);
      expect(
        variants.first.uri.toString(),
        'https://cdn.filemoon.sx/videos/abc/hd/1080p.m3u8',
      );
      expect(variants.first.bandwidth, 4500000);
      expect(variants.first.height, 1080);
    });

    test('parses media playlist with #EXT-X-MAP and #EXT-X-KEY AES-128', () {
      const media = '''
#EXTM3U
#EXT-X-TARGETDURATION:6
#EXT-X-MEDIA-SEQUENCE:10
#EXT-X-MAP:URI="init.mp4"
#EXT-X-KEY:METHOD=AES-128,URI="keys/enc.key",IV=0x0000000000000000000000000000000A
#EXTINF:5.5,
seg0.m4s
#EXTINF:6.0,
seg1.m4s
#EXT-X-ENDLIST
''';
      final base = Uri.parse('https://cdn.example.com/hls/1080p/index.m3u8');
      final pl = HlsDashDownloader.parseHlsMediaPlaylist(media, base);
      expect(pl.initSegmentUri.toString(), 'https://cdn.example.com/hls/1080p/init.mp4');
      expect(pl.segments.length, 2);
      expect(pl.segments[0].sequenceNumber, 10);
      expect(pl.segments[1].sequenceNumber, 11);
      expect(pl.segments[0].key?.isAes128, isTrue);
      expect(
        pl.segments[0].key?.uri.toString(),
        'https://cdn.example.com/hls/1080p/keys/enc.key',
      );
      expect(pl.totalDurationSeconds, closeTo(11.5, 0.01));
      expect(pl.isEndList, isTrue);
    });

    test('decryptAes128Cbc round-trips encrypted segment bytes', () {
      final keyBytes = Uint8List.fromList(List.generate(16, (i) => i + 1));
      final ivBytes = HlsDashDownloader.resolveHlsIv(null, 42);
      final plain = Uint8List.fromList(utf8.encode('hello-hls-segment-bytes'));
      final encrypted = enc.Encrypter(
        enc.AES(enc.Key(keyBytes), mode: enc.AESMode.cbc, padding: 'PKCS7'),
      ).encryptBytes(plain, iv: enc.IV(ivBytes));

      final decrypted = HlsDashDownloader.decryptAes128Cbc(
        encrypted.bytes,
        keyBytes,
        ivBytes,
      );
      expect(utf8.decode(decrypted), 'hello-hls-segment-bytes');
    });
  });

  group('DASH MPD parsing', () {
    test('parses SegmentTemplate with Number and RepresentationID', () {
      const mpd = '''
<?xml version="1.0"?>
<MPD mediaPresentationDuration="PT12S">
  <Period>
    <AdaptationSet mimeType="video/mp4">
      <SegmentTemplate timescale="1000" duration="4000" startNumber="1" initialization="init-\$RepresentationID\$.mp4" media="chunk-\$RepresentationID\$-\$Number%03d\$.m4s"/>
      <Representation id="v720" bandwidth="2000000" width="1280" height="720"/>
      <Representation id="v1080" bandwidth="5000000" width="1920" height="1080"/>
    </AdaptationSet>
    <AdaptationSet mimeType="audio/mp4">
      <SegmentTemplate timescale="1000" duration="6000" startNumber="1" initialization="audio_init.mp4" media="audio_\$Number\$.m4s"/>
      <Representation id="a128" bandwidth="128000"/>
    </AdaptationSet>
  </Period>
</MPD>
''';
      final manifest = HlsDashDownloader.parseDashMpd(
        mpd,
        Uri.parse('https://cdn.example.com/dash/stream.mpd'),
      );
      expect(manifest.video?.id, 'v1080');
      expect(
        manifest.video?.initUri.toString(),
        'https://cdn.example.com/dash/init-v1080.mp4',
      );
      expect(manifest.video?.segmentUris.map((u) => u.path).toList(), [
        '/dash/chunk-v1080-001.m4s',
        '/dash/chunk-v1080-002.m4s',
        '/dash/chunk-v1080-003.m4s',
      ]);
      expect(manifest.audio?.id, 'a128');
      expect(manifest.audio?.segmentUris.length, 2);
    });

    test('parses SegmentList with Initialization and SegmentURL', () {
      const mpd = '''
<?xml version="1.0"?>
<MPD mediaPresentationDuration="PT8S">
  <Period>
    <AdaptationSet mimeType="video/mp4">
      <Representation id="v1" bandwidth="3000000" width="1280" height="720">
        <SegmentList>
          <Initialization sourceURL="init.mp4"/>
          <SegmentURL media="s1.m4s"/>
          <SegmentURL media="s2.m4s"/>
        </SegmentList>
      </Representation>
    </AdaptationSet>
  </Period>
</MPD>
''';
      final manifest = HlsDashDownloader.parseDashMpd(
        mpd,
        Uri.parse('https://cdn.example.com/dash/list.mpd'),
      );
      expect(manifest.video?.initUri.toString(), 'https://cdn.example.com/dash/init.mp4');
      expect(manifest.video?.segmentUris.length, 2);
    });
  });

  group('End-to-end header propagation & assembly', () {
    test('forwards Referer, Origin, Cookie, User-Agent to master, variant & segments',
        () async {
      final seenHeaders = <String, Map<String, dynamic>>{};
      final dio = Dio();
      dio.httpClientAdapter = _FakeAdapter((opts) async {
        seenHeaders[opts.uri.path] = Map<String, dynamic>.from(opts.headers);
        if (opts.uri.path == '/master.m3u8') {
          return ResponseBody.fromString(
            '#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=3000000\nmedia.m3u8\n',
            200,
            headers: {
              Headers.contentTypeHeader: ['application/vnd.apple.mpegurl'],
            },
          );
        }
        if (opts.uri.path == '/media.m3u8') {
          return ResponseBody.fromString(
            '#EXTM3U\n#EXTINF:4.0,\nseg0.ts\n#EXTINF:4.0,\nseg1.ts\n#EXT-X-ENDLIST\n',
            200,
          );
        }
        if (opts.uri.path == '/seg0.ts') {
          return ResponseBody.fromBytes(utf8.encode('AAA'), 200);
        }
        if (opts.uri.path == '/seg1.ts') {
          return ResponseBody.fromBytes(utf8.encode('BBB'), 200);
        }
        return ResponseBody.fromString('not found', 404);
      });

      final tmpDir = await Directory.systemTemp.createTemp('hls_test_');
      try {
        final outFile = p.join(tmpDir.path, 'video.mp4');
        final downloader = HlsDashDownloader(
          dio: dio,
          concurrency: 2,
          enableFfmpegRemux: false,
        );
        await downloader.download(
          url: 'https://cdn.filemoon.sx/master.m3u8',
          tempFilePath: p.join(tmpDir.path, 'video.mp4.part'),
          localFilePath: outFile,
          cancelToken: CancelToken(),
          onProgress: (_) {},
          referer: 'https://filemoon.sx/e/abc123',
          cookies: 'cf_clearance=xyz',
          customUserAgent: 'CustomUA/1.0',
        );

        expect(await File(outFile).readAsString(), 'AAABBB');
        for (final path in ['/master.m3u8', '/media.m3u8', '/seg0.ts', '/seg1.ts']) {
          final h = seenHeaders[path]!;
          expect(h['Referer'], 'https://filemoon.sx/e/abc123', reason: path);
          expect(h['Origin'], 'https://filemoon.sx', reason: path);
          expect(h['Cookie'], 'cf_clearance=xyz', reason: path);
          expect(h['User-Agent'], 'CustomUA/1.0', reason: path);
        }
      } finally {
        await tmpDir.delete(recursive: true);
      }
    });
  });

  group('HLS separate audio (#EXT-X-MEDIA) & variant probing', () {
    test('parseHlsMaster resolves default audio rendition for AUDIO group', () {
      const master = '''
#EXTM3U
#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="audio-aac",NAME="English",LANGUAGE="en",DEFAULT=YES,AUTOSELECT=YES,URI="audio/en.m3u8"
#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="audio-aac",NAME="Arabic",LANGUAGE="ar",DEFAULT=NO,AUTOSELECT=YES,URI="audio/ar.m3u8"
#EXT-X-STREAM-INF:BANDWIDTH=4800000,RESOLUTION=1920x1080,AUDIO="audio-aac"
video/1080p.m3u8
#EXT-X-STREAM-INF:BANDWIDTH=1500000,RESOLUTION=1280x720,AUDIO="audio-aac"
video/720p.m3u8
''';
      final base = Uri.parse('https://cdn.example.com/hls/master.m3u8');
      final parsed = HlsDashDownloader.parseHlsMaster(master, base);
      expect(parsed.variants.length, 2);
      expect(parsed.variants.first.height, 1080);
      expect(parsed.variants.first.audioGroupId, 'audio-aac');
      final audio = parsed.resolveAudioFor(parsed.variants.first);
      expect(audio, isNotNull);
      expect(audio!.uri.toString(), 'https://cdn.example.com/hls/audio/en.m3u8');
      expect(audio.isDefault, isTrue);

      final options = HlsDashDownloader.parseMasterVariants(master, base);
      expect(options.length, 2);
      expect(options.first.label, contains('1080p'));
      expect(options.last.label, contains('720p'));
    });

    test('parseDashMpd handles SegmentTimeline with \$Time\$, r > 0, and r < 0', () {
      const mpd = '''
<?xml version="1.0"?>
<MPD mediaPresentationDuration="PT14S">
  <Period>
    <AdaptationSet mimeType="video/mp4">
      <SegmentTemplate timescale="1000" initialization="init-\$RepresentationID\$.mp4" media="chunk-\$RepresentationID\$-\$Time\$.m4s">
        <SegmentTimeline>
          <S t="0" d="4000" r="1"/>
          <S d="3000" r="-1"/>
        </SegmentTimeline>
      </SegmentTemplate>
      <Representation id="v1080" bandwidth="5000000" width="1920" height="1080"/>
      <Representation id="v480" bandwidth="1200000" width="854" height="480"/>
    </AdaptationSet>
  </Period>
</MPD>
''';
      final base = Uri.parse('https://cdn.example.com/dash/live.mpd');
      final manifest = HlsDashDownloader.parseDashMpd(mpd, base);
      expect(manifest.video?.id, 'v1080');
      // t=0 (d=4000), t=4000 (d=4000), then r=-1 fills up to 14000ms: t=8000, t=11000
      expect(
        manifest.video?.segmentUris.map((u) => u.path).toList(),
        [
          '/dash/chunk-v1080-0.m4s',
          '/dash/chunk-v1080-4000.m4s',
          '/dash/chunk-v1080-8000.m4s',
          '/dash/chunk-v1080-11000.m4s',
        ],
      );

      final variants = HlsDashDownloader.parseDashVariants(mpd, base);
      expect(variants.length, 2);
      expect(variants.first.height, 1080);
      expect(variants.last.height, 480);
    });
  });

  group('HLS BYTERANGE, SUBTITLES & DASH SegmentBase', () {
    test('parses #EXT-X-MAP BYTERANGE and explicit/implicit #EXT-X-BYTERANGE', () {
      const media = '''
#EXTM3U
#EXT-X-VERSION:4
#EXT-X-TARGETDURATION:6
#EXT-X-MAP:URI="combined.mp4",BYTERANGE="500@0"
#EXTINF:4.0,
#EXT-X-BYTERANGE:1000@500
combined.mp4
#EXTINF:4.0,
#EXT-X-BYTERANGE:1200
combined.mp4
#EXT-X-ENDLIST
''';
      final base = Uri.parse('https://cdn.example.com/hls/media.m3u8');
      final pl = HlsDashDownloader.parseHlsMediaPlaylist(media, base);
      expect(pl.initSegmentUri.toString(), 'https://cdn.example.com/hls/combined.mp4');
      expect(pl.initByteRangeStart, 0);
      expect(pl.initByteRangeEnd, 499);
      expect(pl.segments.length, 2);
      expect(pl.segments[0].byteRangeStart, 500);
      expect(pl.segments[0].byteRangeEnd, 1499);
      // Implicit offset continues at previous end (500 + 1000 = 1500)
      expect(pl.segments[1].byteRangeStart, 1500);
      expect(pl.segments[1].byteRangeEnd, 2699);
    });

    test('parses #EXT-X-MEDIA:TYPE=SUBTITLES renditions in master playlist', () {
      const master = '''
#EXTM3U
#EXT-X-MEDIA:TYPE=SUBTITLES,GROUP-ID="subs",NAME="Arabic",LANGUAGE="ar",DEFAULT=YES,AUTOSELECT=YES,URI="subs/ar.m3u8"
#EXT-X-MEDIA:TYPE=SUBTITLES,GROUP-ID="subs",NAME="English",LANGUAGE="en",DEFAULT=NO,URI="subs/en.m3u8"
#EXT-X-STREAM-INF:BANDWIDTH=3500000,RESOLUTION=1920x1080,SUBTITLES="subs"
video/1080p.m3u8
''';
      final base = Uri.parse('https://cdn.example.com/hls/master.m3u8');
      final parsed = HlsDashDownloader.parseHlsMaster(master, base);
      expect(parsed.subtitleRenditions.length, 2);
      final subs = parsed.resolveSubtitlesFor(parsed.variants.first);
      expect(subs.length, 2);
      expect(subs.first.language, 'ar');
      expect(subs.first.uri.toString(), 'https://cdn.example.com/hls/subs/ar.m3u8');
      expect(subs.first.isDefault, isTrue);
    });

    test('parses DASH SegmentBase single-file representation', () {
      const mpd = '''
<?xml version="1.0"?>
<MPD mediaPresentationDuration="PT30S">
  <Period>
    <AdaptationSet mimeType="video/mp4">
      <Representation id="v720" bandwidth="2500000" width="1280" height="720">
        <BaseURL>video_720p.mp4</BaseURL>
        <SegmentBase indexRange="800-1500">
          <Initialization range="0-799"/>
        </SegmentBase>
      </Representation>
    </AdaptationSet>
    <AdaptationSet mimeType="audio/mp4">
      <Representation id="a128" bandwidth="128000">
        <BaseURL>audio_128k.m4a</BaseURL>
        <SegmentBase indexRange="500-900">
          <Initialization range="0-499"/>
        </SegmentBase>
      </Representation>
    </AdaptationSet>
  </Period>
</MPD>
''';
      final base = Uri.parse('https://cdn.example.com/dash/sbase.mpd');
      final manifest = HlsDashDownloader.parseDashMpd(mpd, base);
      expect(manifest.video?.id, 'v720');
      expect(manifest.video?.segmentUris.map((u) => u.toString()).toList(), [
        'https://cdn.example.com/dash/video_720p.mp4',
      ]);
      expect(manifest.audio?.id, 'a128');
      expect(manifest.audio?.segmentUris.map((u) => u.toString()).toList(), [
        'https://cdn.example.com/dash/audio_128k.m4a',
      ]);
    });
  });
}
