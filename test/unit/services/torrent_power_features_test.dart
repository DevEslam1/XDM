import 'dart:io';
import 'dart:typed_data';

import 'package:dmx/core/interfaces/i_torrent_native.dart';
import 'package:dmx/core/services/rss/rss_feed_service.dart';
import 'package:dmx/core/services/torrent/fake_torrent_native.dart';
import 'package:dmx/core/services/torrent/torrent_streaming_server.dart';
import 'package:dmx/core/services/torrent_service_ffi.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

class _FakeStreamSource implements TorrentStreamSource {
  final Map<(int, int), TorrentStreamFileDescriptor> descriptors = {};
  final List<(int, bool)> sequentialCalls = [];
  final List<(int, int, int)> deadlineCalls = [];

  @override
  TorrentStreamFileDescriptor? getFileDescriptor(int torrentId, int fileIndex) =>
      descriptors[(torrentId, fileIndex)];

  @override
  void setSequentialDownload(int torrentId, bool enabled) {
    sequentialCalls.add((torrentId, enabled));
  }

  @override
  void setPieceDeadline(int torrentId, int pieceIndex, int deadlineMs) {
    deadlineCalls.add((torrentId, pieceIndex, deadlineMs));
  }
}

void main() {
  group('Per-Torrent Speed Limits', () {
    test('capabilities matrix advertises perTorrentSpeedLimits on v2011 only', () {
      expect(
        const TorrentNativeCapabilities.v192().perTorrentSpeedLimits,
        isFalse,
      );
      expect(
        const TorrentNativeCapabilities.v2011().perTorrentSpeedLimits,
        isTrue,
      );
      expect(
        const TorrentNativeCapabilities.all().perTorrentSpeedLimits,
        isTrue,
      );
    });

    test('TorrentService forwards per-torrent download/upload limits and clamps negatives', () async {
      final fake = FakeTorrentNative()
        ..capabilities = const TorrentNativeCapabilities.v2011();
      await fake.init();
      TorrentService.setNativeForTesting(fake);

      TorrentService.setTorrentDownloadLimit(7, 512 * 1024);
      TorrentService.setTorrentUploadLimit(7, 128 * 1024);
      expect(fake.torrentDownloadLimits[7], 512 * 1024);
      expect(fake.torrentUploadLimits[7], 128 * 1024);

      // Negative values clamp to 0 (unlimited)
      TorrentService.setTorrentDownloadLimit(7, -100);
      TorrentService.setTorrentUploadLimit(7, -50);
      expect(fake.torrentDownloadLimits[7], 0);
      expect(fake.torrentUploadLimits[7], 0);
    });
  });

  group('TorrentStreamingServer', () {
    late Directory tempDir;
    late _FakeStreamSource source;
    late TorrentStreamingServer server;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('xdm_stream_test_');
      source = _FakeStreamSource();
      server = TorrentStreamingServer(
        source: source,
        lookaheadPieces: 2,
        pieceWaitTimeout: const Duration(milliseconds: 500),
        piecePollInterval: const Duration(milliseconds: 20),
      );
      await server.start();
    });

    tearDown(() async {
      await server.stop();
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });

    test('serves HEAD, full GET, 206 Range, 416 invalid range, and 403 bad token', () async {
      final payload = Uint8List.fromList(List<int>.generate(1024, (i) => i % 256));
      final mediaFile = File(p.join(tempDir.path, 'video.mp4'));
      await mediaFile.writeAsBytes(payload);

      source.descriptors[(1, 0)] = TorrentStreamFileDescriptor(
        torrentId: 1,
        fileIndex: 0,
        savePath: tempDir.path,
        relativePath: 'video.mp4',
        fileSize: payload.length,
        fileOffset: 0,
        pieceLength: 256,
        numPieces: 4,
        pieces: const [true, true, true, true],
      );

      final url = server.buildStreamUrl(1, 0)!;
      expect(url.host, '127.0.0.1');
      expect(source.sequentialCalls, contains((1, true)));

      final client = HttpClient();
      try {
        // 1. HEAD
        final headReq = await client.headUrl(url);
        final headRes = await headReq.close();
        expect(headRes.statusCode, HttpStatus.ok);
        expect(headRes.headers.value(HttpHeaders.acceptRangesHeader), 'bytes');
        expect(headRes.headers.value(HttpHeaders.contentTypeHeader), 'video/mp4');
        expect(headRes.headers.value(HttpHeaders.contentLengthHeader), '1024');
        await headRes.drain<void>();

        // 2. Range 206 Partial Content
        final rangeReq = await client.getUrl(url);
        rangeReq.headers.set(HttpHeaders.rangeHeader, 'bytes=100-199');
        final rangeRes = await rangeReq.close();
        expect(rangeRes.statusCode, HttpStatus.partialContent);
        expect(
          rangeRes.headers.value(HttpHeaders.contentRangeHeader),
          'bytes 100-199/1024',
        );
        final rangeBytes = await rangeRes.fold<List<int>>(
          <int>[],
          (acc, chunk) => acc..addAll(chunk),
        );
        expect(rangeBytes, payload.sublist(100, 200));

        // 3. Invalid range -> 416
        final badRangeReq = await client.getUrl(url);
        badRangeReq.headers.set(HttpHeaders.rangeHeader, 'bytes=5000-6000');
        final badRangeRes = await badRangeReq.close();
        expect(badRangeRes.statusCode, HttpStatus.requestedRangeNotSatisfiable);
        await badRangeRes.drain<void>();

        // 4. Wrong session token -> 403
        final badUrl = url.replace(path: '/stream/wrongtoken/1/0');
        final badTokReq = await client.getUrl(badUrl);
        final badTokRes = await badTokReq.close();
        expect(badTokRes.statusCode, HttpStatus.forbidden);
        await badTokRes.drain<void>();
      } finally {
        client.close(force: true);
      }
    });

    test('blocks path traversal relativePath with 403', () async {
      source.descriptors[(2, 0)] = TorrentStreamFileDescriptor(
        torrentId: 2,
        fileIndex: 0,
        savePath: tempDir.path,
        relativePath: '../../etc/passwd',
        fileSize: 100,
        fileOffset: 0,
        pieceLength: 100,
        numPieces: 1,
        pieces: const [true],
      );

      final url = server.buildStreamUrl(2, 0)!;
      final client = HttpClient();
      try {
        final req = await client.getUrl(url);
        final res = await req.close();
        expect(res.statusCode, HttpStatus.forbidden);
        await res.drain<void>();
      } finally {
        client.close(force: true);
      }
    });
  });

  group('RssFeedService', () {
    setUp(() {
      SharedPreferences.setMockInitialValues({});
    });

    test('parses RSS 2.0 and Atom feeds, evaluates regex/size rules, and deduplicates seen GUIDs', () async {
      const rssXml = '''<?xml version="1.0" encoding="UTF-8"?>
<rss version="2.0">
  <channel>
    <title>Linux ISOs</title>
    <item>
      <title><![CDATA[Ubuntu 24.04 LTS 1080p x265]]></title>
      <guid>guid-1</guid>
      <enclosure url="https://mirror.example.com/ubuntu-24.04.torrent" length="2000000000" type="application/x-bittorrent" />
    </item>
    <item>
      <title>Ubuntu 24.04 CAM Sample</title>
      <guid>guid-2</guid>
      <link>magnet:?xt=urn:btih:0123456789abcdef0123456789abcdef01234567&amp;dn=Sample</link>
    </item>
    <item>
      <title>Tiny File 1080p</title>
      <guid>guid-3</guid>
      <enclosure url="https://mirror.example.com/tiny.torrent" length="500" type="application/x-bittorrent" />
    </item>
  </channel>
</rss>''';

      final items = RssFeedService.parseFeedXml(rssXml);
      expect(items.length, 3);
      expect(items[0].title, 'Ubuntu 24.04 LTS 1080p x265');
      expect(items[0].sizeBytes, 2000000000);
      expect(items[1].downloadUrl, contains('&dn=Sample'));

      const rule = RssAutoDownloadRule(
        id: 'r1',
        name: 'Ubuntu 1080p',
        feedUrl: 'https://feeds.example.com/rss.xml',
        includeRegex: r'Ubuntu.*1080p',
        excludeRegex: r'CAM|Sample',
        minSizeBytes: 1000000,
      );

      final service = RssFeedService();
      final firstPass = await service.evaluateAndRecordMatches(
        feedUrl: 'https://feeds.example.com/rss.xml',
        items: items,
        rules: [rule],
      );
      expect(firstPass.length, 1);
      expect(firstPass.first.item.guid, 'guid-1');

      // Second pass must skip already-seen guid-1
      final secondPass = await service.evaluateAndRecordMatches(
        feedUrl: 'https://feeds.example.com/rss.xml',
        items: items,
        rules: [rule],
      );
      expect(secondPass, isEmpty);

      // Atom XML parsing check
      const atomXml = '''<?xml version="1.0" encoding="utf-8"?>
<feed xmlns="http://www.w3.org/2005/Atom">
  <entry>
    <title>Fedora 41 Workstation</title>
    <id>urn:uuid:fedora-41</id>
    <link rel="enclosure" href="https://mirror.example.com/fedora.torrent" length="1500000000" />
  </entry>
</feed>''';
      final atomItems = RssFeedService.parseFeedXml(atomXml);
      expect(atomItems.length, 1);
      expect(atomItems.first.guid, 'urn:uuid:fedora-41');
      expect(atomItems.first.sizeBytes, 1500000000);
    });
  });
}
