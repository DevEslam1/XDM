import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:dmx/core/domain/batch_pattern_expander.dart';
import 'package:dmx/core/domain/curl_parser.dart';
import 'package:dmx/core/services/domain_rule_store.dart';
import 'package:dmx/core/services/post_download_processor.dart';
import 'package:dmx/features/downloads/domain/duplicate_detector.dart';
import 'package:dmx/features/downloads/models/download_task.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

DownloadTask _makeTask({
  required String id,
  required String url,
  String fileName = 'file.bin',
  int fileSize = 0,
  String? expectedSha256,
}) {
  final now = DateTime.now();
  return DownloadTask(
    id: id,
    fileName: fileName,
    url: url,
    fileSize: fileSize,
    downloadedBytes: 0,
    category: 'Other',
    status: DownloadStatus.paused,
    savePath: '/tmp',
    localFilePath: '/tmp/$fileName',
    tempFilePath: '/tmp/$fileName.dmxpart',
    threadCount: 4,
    createdAt: now,
    updatedAt: now,
    expectedSha256: expectedSha256,
  );
}

void main() {
  group('CurlParser', () {
    test('parses multiline browser DevTools curl with headers, cookies, auth, and output', () {
      const cmd = r'''
curl 'https://cdn.example.com/files/archive.zip?sig=abc' \
  -H 'Accept: */*' \
  -H 'Authorization: Bearer secret123' \
  -e 'https://example.com/downloads' \
  -A 'CustomAgent/2.0' \
  -b 'session=xyz' \
  -u 'alice:p@ss:word' \
  -o 'my_archive.zip' \
  --compressed
''';
      expect(CurlParser.looksLikeCurl(cmd), isTrue);
      final parsed = CurlParser.parse(cmd);
      expect(parsed, isNotNull);
      expect(parsed!.url, 'https://cdn.example.com/files/archive.zip?sig=abc');
      expect(parsed.referer, 'https://example.com/downloads');
      expect(parsed.userAgent, 'CustomAgent/2.0');
      expect(parsed.cookies, 'session=xyz');
      expect(parsed.authUsername, 'alice');
      expect(parsed.authPassword, 'p@ss:word');
      expect(parsed.outputFileName, 'my_archive.zip');
      expect(parsed.effectiveHeaders['Authorization'], 'Bearer secret123');
      expect(parsed.effectiveHeaders['Cookie'], 'session=xyz');
      expect(parsed.effectiveHeaders['Referer'], 'https://example.com/downloads');
    });

    test('supports Windows cmd caret continuations and --url= flag', () {
      const cmd = 'curl.exe --url="https://example.org/data.bin" ^\n'
          '  -H "X-Test: ok" -X HEAD';
      final parsed = CurlParser.parse(cmd);
      expect(parsed, isNotNull);
      expect(parsed!.url, 'https://example.org/data.bin');
      expect(parsed.method, 'HEAD');
      expect(parsed.headers['X-Test'], 'ok');
    });

    test('rejects CRLF header injection and non-curl inputs', () {
      expect(CurlParser.looksLikeCurl('https://example.com/file.zip'), isFalse);
      expect(CurlParser.parse('wget https://example.com/file.zip'), isNull);

      final parsed = CurlParser.parse(
        r"curl https://example.com/a.bin -H $'X-Bad: val\r\nEvil: injected' -H 'X-Good: yes'",
      );
      expect(parsed, isNotNull);
      expect(parsed!.headers.containsKey('X-Bad'), isFalse);
      expect(parsed.headers['X-Good'], 'yes');
    });
  });

  group('BatchPatternExpander', () {
    test('expands zero-padded numeric ranges with optional step', () {
      final urls = BatchPatternExpander.expand(
        'https://cdn.example.com/ep[01-05:2].mp4',
      );
      expect(urls, [
        'https://cdn.example.com/ep01.mp4',
        'https://cdn.example.com/ep03.mp4',
        'https://cdn.example.com/ep05.mp4',
      ]);
    });

    test('expands alphabetic ranges and brace sets as Cartesian product', () {
      final urls = BatchPatternExpander.expand(
        'https://example.com/part-[a-b]_{hd,sd}.zip',
      );
      expect(urls, [
        'https://example.com/part-a_hd.zip',
        'https://example.com/part-a_sd.zip',
        'https://example.com/part-b_hd.zip',
        'https://example.com/part-b_sd.zip',
      ]);
    });

    test('enforces maxUrls safety cap', () {
      final urls = BatchPatternExpander.expand(
        'https://example.com/img_[001-999].jpg',
        maxUrls: 25,
      );
      expect(urls.length, 25);
      expect(urls.first, 'https://example.com/img_001.jpg');
      expect(urls.last, 'https://example.com/img_025.jpg');
    });

    test('parses .txt batch list skipping comments, blanks, and duplicates', () {
      const txt = '''
# Batch export
https://example.com/file[1-2].zip

https://example.com/file1.zip
magnet:?xt=urn:btih:0123456789abcdef0123456789abcdef01234567
not-a-url
''';
      final parsed = BatchPatternExpander.parseUrlList(txt);
      expect(parsed, [
        'https://example.com/file1.zip',
        'https://example.com/file2.zip',
        'magnet:?xt=urn:btih:0123456789abcdef0123456789abcdef01234567',
      ]);
    });
  });

  group('DuplicateDetector', () {
    test('matches URLs ignoring tracking params, default port, and query order', () {
      final existing = [
        _makeTask(
          id: 't1',
          url: 'https://Example.com:443/dl/app.apk/?b=2&a=1&utm_source=twitter',
          fileName: 'app.apk',
        ),
      ];
      final match = DuplicateDetector.findDuplicate(
        existingTasks: existing,
        url: 'https://example.com/dl/app.apk?a=1&b=2&fbclid=xyz123#top',
      );
      expect(match, isNotNull);
      expect(match!.reason, DuplicateReason.sameUrl);
      expect(match.existingTask.id, 't1');
    });

    test('matches magnet links by BitTorrent info-hash', () {
      final existing = [
        _makeTask(
          id: 't-mag',
          url: 'magnet:?xt=urn:btih:ABCDEF0123456789ABCDEF0123456789ABCDEF01&dn=Ubuntu',
        ),
      ];
      final match = DuplicateDetector.findDuplicate(
        existingTasks: existing,
        url: 'magnet:?xt=urn:btih:abcdef0123456789abcdef0123456789abcdef01&tr=udp://t.co:80',
      );
      expect(match, isNotNull);
      expect(match!.reason, DuplicateReason.sameInfoHash);
    });

    test('matches by SHA-256 and filename+size fallback', () {
      final existing = [
        _makeTask(
          id: 't-sha',
          url: 'https://mirror1.example.com/iso.img',
          fileName: 'ubuntu.iso',
          fileSize: 4096,
          expectedSha256: 'deadbeef',
        ),
      ];

      final shaMatch = DuplicateDetector.findDuplicate(
        existingTasks: existing,
        url: 'https://mirror2.example.com/different.img',
        expectedSha256: 'DEADBEEF',
      );
      expect(shaMatch?.reason, DuplicateReason.sameSha256);

      final sizeMatch = DuplicateDetector.findDuplicate(
        existingTasks: existing,
        url: 'https://mirror3.example.com/other',
        fileName: 'UBUNTU.ISO',
        fileSize: 4096,
      );
      expect(sizeMatch?.reason, DuplicateReason.sameFileNameAndSize);
    });
  });

  group('DomainRuleStore', () {
    setUp(() {
      SharedPreferences.setMockInitialValues({});
    });

    test('prefers exact host over wildcard subdomain and persists export/import', () async {
      final store = DomainRuleStore();
      await store.setRule(
        const DomainRule(
          host: '*.example.com',
          threadCount: 4,
          speedLimitKbps: 500,
          autoUnarchive: true,
        ),
      );
      await store.setRule(
        const DomainRule(
          host: 'fast.example.com',
          threadCount: 12,
          speedLimitKbps: 0,
        ),
      );

      final exact = await store.matchRule('https://fast.example.com/file.zip');
      expect(exact?.threadCount, 12);
      expect(exact?.speedLimitKbps, 0);

      final wild = await store.matchRule('https://cdn.example.com/archive.zip');
      expect(wild?.threadCount, 4);
      expect(wild?.autoUnarchive, isTrue);

      final exported = await store.exportAll();
      SharedPreferences.setMockInitialValues({});
      store.clearCache();
      await store.importAll(exported);
      expect((await store.listRules()).length, 2);
    });
  });

  group('PostDownloadProcessor', () {
    late Directory tempDir;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('xdm_post_dl_test_');
    });

    tearDown(() async {
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });

    test('extracts valid .zip and deletes archive when requested', () async {
      final archive = Archive()
        ..addFile(ArchiveFile('docs/readme.txt', 5, utf8.encode('hello')))
        ..addFile(ArchiveFile('data.bin', 4, [1, 2, 3, 4]));
      final zipBytes = ZipEncoder().encode(archive);
      final zipPath = p.join(tempDir.path, 'bundle.zip');
      await File(zipPath).writeAsBytes(zipBytes);

      final res = await PostDownloadProcessor.extractArchive(
        zipPath,
        deleteArchiveOnSuccess: true,
      );
      expect(res.extracted, isTrue);
      expect(res.archiveDeleted, isTrue);
      expect(res.extractedFiles.length, 2);
      expect(await File(zipPath).exists(), isFalse);
      expect(
        await File(p.join(res.outputDirectory!, 'docs', 'readme.txt'))
            .readAsString(),
        'hello',
      );
    });

    test('blocks zip-slip path traversal entries', () async {
      final archive = Archive()
        ..addFile(ArchiveFile('../../evil.txt', 4, utf8.encode('pwn!')));
      final zipPath = p.join(tempDir.path, 'slip.zip');
      await File(zipPath).writeAsBytes(ZipEncoder().encode(archive));

      final res = await PostDownloadProcessor.extractArchive(zipPath);
      expect(res.extracted, isFalse);
      expect(res.error, contains('path traversal'));
      expect(await File(p.join(tempDir.path, 'evil.txt')).exists(), isFalse);
    });

    test('blocks zip-bomb exceeding maxExtractedBytes', () async {
      final archive = Archive()
        ..addFile(ArchiveFile('big.bin', 2048, List<int>.filled(2048, 65)));
      final zipPath = p.join(tempDir.path, 'bomb.zip');
      await File(zipPath).writeAsBytes(ZipEncoder().encode(archive));

      final res = await PostDownloadProcessor.extractArchive(
        zipPath,
        maxExtractedBytes: 1024,
      );
      expect(res.extracted, isFalse);
      expect(res.error, contains('max extracted size'));
    });
  });
}
