import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:dmx/core/services/checksum_service.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('ChecksumService Unit Tests', () {
    late File testFile;

    setUp(() {
      final tempDir = Directory.systemTemp.createTempSync('checksum_test_');
      testFile = File('${tempDir.path}/sample.txt');
      testFile.writeAsStringSync('Hello DMX Downloader');
    });

    tearDown(() {
      if (testFile.parent.existsSync()) {
        testFile.parent.deleteSync(recursive: true);
      }
    });

    test('sha256File calculates correct SHA-256 hash', () async {
      final hash = await ChecksumService.sha256File(testFile.path);
      final expected = sha256.convert(testFile.readAsBytesSync()).toString();
      expect(hash, equals(expected));
    });

    test('sha1File calculates correct SHA-1 hash', () async {
      final hash = await ChecksumService.sha1File(testFile.path);
      final expected = sha1.convert(testFile.readAsBytesSync()).toString();
      expect(hash, equals(expected));
    });

    test('md5File calculates correct MD5 hash', () async {
      final hash = await ChecksumService.md5File(testFile.path);
      final expected = md5.convert(testFile.readAsBytesSync()).toString();
      expect(hash, equals(expected));
    });

    test('verify returns true for matching hashes and false for mismatch',
        () async {
      final sha256Val = await ChecksumService.sha256File(testFile.path);
      final ok =
          await ChecksumService.verify(testFile.path, sha256Val, 'sha256');
      expect(ok, isTrue);

      final okMd5 = await ChecksumService.verify(
        testFile.path,
        await ChecksumService.md5File(testFile.path),
        'md5',
      );
      expect(okMd5, isTrue);

      final fail =
          await ChecksumService.verify(testFile.path, 'invalid_hash', 'sha256');
      expect(fail, isFalse);

      final unknownAlgo =
          await ChecksumService.verify(testFile.path, sha256Val, 'crc64');
      expect(unknownAlgo, isFalse);
    });

    test('parseDigestHeader parses hex and base64 digest headers', () {
      final nullRes = ChecksumService.parseDigestHeader(null);
      expect(nullRes, isNull);

      final emptyRes = ChecksumService.parseDigestHeader('   ');
      expect(emptyRes, isNull);

      final sha256Header = ChecksumService.parseDigestHeader(
          'SHA-256=9f86d081884c7d659a2feaa0c55ad015a3bf4f1b2b0b822cd15d6c15b0f00a08');
      expect(sha256Header, isNotNull);
      expect(sha256Header!.key, equals('sha256'));

      final base64Header = ChecksumService.parseDigestHeader('MD5=4g5g2g==');
      expect(base64Header, isNotNull);

      // Selects strongest algorithm (sha256) even when md5 is first
      final mixedHeader = ChecksumService.parseDigestHeader(
          'MD5=4g5g2g==, SHA-256="9f86d081884c7d659a2feaa0c55ad015a3bf4f1b2b0b822cd15d6c15b0f00a08"');
      expect(mixedHeader, isNotNull);
      expect(mixedHeader!.key, equals('sha256'));
      expect(
          mixedHeader.value,
          equals(
              '9f86d081884c7d659a2feaa0c55ad015a3bf4f1b2b0b822cd15d6c15b0f00a08'));
    });

    test(
        'parseDigestHeader handles RFC 9530 alg=:base64: conformance vectors and legacy forms',
        () {
      // RFC 9530 / NIST empty-string SHA-256 in Structured Fields byte sequence
      final emptySha256 = ChecksumService.parseDigestHeader(
        'sha-256=:47DEQpj8HBSa+/TImW+5JCeuQeRkm5NMpJWZG3hSuFU=:',
      );
      expect(emptySha256?.key, equals('sha256'));
      expect(
        emptySha256?.value,
        equals(
            'e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855'),
      );

      // RFC 9530 Section 2 conformance vector: {"hello": "world"}\n
      final rfc9530Dict = ChecksumService.parseDigestHeader(
        'sha-512=:WZDPaVn/7XgHaAySMd4rK4h8o0J2uB5z8fP3lZ3P2X2w9M4Z4K7R3K1H2Z3K4J5H6G7F8D9S0A1P2O3I4U5Y6w==:, '
        'sha-256=:X48E9qOokqqrvdts8nOJRJN3OWDUoyWxBf7kbu9DBPE=:',
      );
      expect(rfc9530Dict?.key, equals('sha256'));
      expect(
        rfc9530Dict?.value,
        equals(
            '5f8f04f6a3a892aaabbddb6cf273894493773960d4a325b105fee46eef4304f1'),
      );

      // RFC 9530 byte sequence with optional dictionary parameter (`;foo=bar`)
      final withParam = ChecksumService.parseDigestHeader(
        'sha-256=:LPJNul+wow4m6DsqxbninhsWHlwfp0JecwQzYpOLmCQ=:;sf=1',
      );
      expect(withParam?.key, equals('sha256'));
      expect(
        withParam?.value,
        equals(
            '2cf24dba5fb0a30e26e83b2ac5b9e29e1b161e5c1fa7425e73043362938b9824'),
      );

      // Hex-looking characters inside RFC 9530 :...: MUST decode as Base64, not hex
      final base64HexChars = ChecksumService.parseDigestHeader(
        'sha-256=:deadbeef:',
      );
      expect(base64HexChars?.key, equals('sha256'));
      expect(base64HexChars?.value, equals('75e69d6de79f'));

      // Legacy RFC 3230 bare `SHA=` algorithm maps to sha1
      final legacySha = ChecksumService.parseDigestHeader(
        'SHA=2jmj7l5rSw0yVb/vlWAYkK/YBwk=',
      );
      expect(legacySha?.key, equals('sha1'));
      expect(
        legacySha?.value,
        equals('da39a3ee5e6b4b0d3255bfef95601890afd80709'),
      );

      // Malformed / unclosed byte sequence tokens are ignored safely
      final partialValid = ChecksumService.parseDigestHeader(
        'sha-256=:unclosed, md5=:1B2M2Y8AsgTpgAmY7PhCfg==:',
      );
      expect(partialValid?.key, equals('md5'));
      expect(partialValid?.value, equals('d41d8cd98f00b204e9800998ecf8427e'));
      expect(ChecksumService.parseDigestHeader('sha-256=::'), isNull);
      expect(ChecksumService.parseDigestHeader('sha-512=:AAAA:'), isNull);
    });
  });
}
