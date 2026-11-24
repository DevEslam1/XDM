import 'dart:convert';
import 'dart:io';
import 'package:crypto/crypto.dart';
import 'package:logging/logging.dart';

class ChecksumService {
  static final _log = Logger('ChecksumService');

  /// Generic chunked file hasher — used by all specific algorithm methods
  /// to avoid code duplication. Reads the file in 1MB chunks to avoid
  /// high memory usage on large files.
  static Future<String> _hashFile(String path, Hash algorithm) async {
    Digest? digest;
    final innerSink = ChunkedConversionSink<Digest>.withCallback((results) {
      digest = results.single;
    });
    final sink = algorithm.startChunkedConversion(innerSink);
    final file = File(path);
    final raf = await file.open(mode: FileMode.read);
    try {
      const bufferSize = 1024 * 1024; // 1MB buffer for high-throughput hashing
      while (true) {
        final bytes = await raf.read(bufferSize);
        if (bytes.isEmpty) break;
        sink.add(bytes);
      }
    } finally {
      await raf.close();
    }
    sink.close();
    if (digest == null) {
      throw StateError('Failed to compute file hash digest for $path');
    }
    return digest!.toString();
  }

  static Future<String> sha256File(String path) => _hashFile(path, sha256);

  static Future<String> sha1File(String path) => _hashFile(path, sha1);

  static Future<String> md5File(String path) => _hashFile(path, md5);

  static Future<bool> verify(
    String path,
    String expectedHash,
    String algorithm,
  ) async {
    final String actual;
    switch (algorithm.toLowerCase()) {
      case 'sha256':
      case 'sha-256':
        actual = await sha256File(path);
        break;
      case 'sha1':
      case 'sha-1':
        actual = await sha1File(path);
        break;
      case 'md5':
        actual = await md5File(path);
        break;
      default:
        _log.warning('Unknown checksum algorithm: $algorithm');
        return false;
    }
    final match = actual.toLowerCase() == expectedHash.toLowerCase().trim();
    if (!match) {
      _log.warning(
        'Checksum mismatch for $path: '
        'expected=$expectedHash actual=$actual',
      );
    }
    return match;
  }

  /// Parses an HTTP `Repr-Digest` / `Content-Digest` (RFC 9530) or legacy
  /// RFC 3230 `Digest` header, returning the highest-priority supported
  /// algorithm (`sha256`, `sha1`, `md5`) paired with its lowercase hex digest.
  ///
  /// Supports:
  /// - RFC 9530 Structured Fields byte-sequence delimiters (`sha-256=:base64:`)
  ///   with optional dictionary parameters (`;...`),
  /// - Legacy RFC 3230 base64 (`SHA-256=base64`, `SHA=base64`, `MD5=base64`),
  /// - Quoted or unquoted hex forms (`SHA-256="..."`, `sha256=...`).
  static MapEntry<String, String>? parseDigestHeader(String? header) {
    if (header == null || header.trim().isEmpty) return null;

    final candidates = <String, String>{};
    final parts = header.split(',');

    for (final part in parts) {
      final trimmed = part.trim();
      if (trimmed.isEmpty) continue;
      final eqIndex = trimmed.indexOf('=');
      if (eqIndex <= 0) continue;

      final rawAlgo = trimmed.substring(0, eqIndex).trim().toLowerCase();
      var normalizedAlgo = rawAlgo.replaceAll(RegExp(r'[-_]'), '');
      if (normalizedAlgo == 'sha') {
        // RFC 3230 / IANA HTTP Digest Algorithms: bare "SHA" denotes SHA-1.
        normalizedAlgo = 'sha1';
      }

      final rawValue = trimmed.substring(eqIndex + 1).trim();
      final hexValue = _decodeDigestValue(rawValue);
      if (hexValue != null && hexValue.isNotEmpty) {
        candidates[normalizedAlgo] = hexValue;
      }
    }

    const priority = ['sha256', 'sha1', 'md5'];
    for (final algo in priority) {
      if (candidates.containsKey(algo)) {
        return MapEntry(algo, candidates[algo]!);
      }
    }

    return null;
  }

  static String? _decodeDigestValue(String rawValue) {
    if (rawValue.isEmpty) return null;

    // FIX P2 #24: RFC 9530 byte-sequence syntax `:base64:` (RFC 8941 §3.3.5)
    // must be decoded strictly as Base64 before checking hex so Base64 strings
    // whose characters happen to fall in [0-9a-fA-F] are never misread as hex.
    if (rawValue.startsWith(':')) {
      final closeColon = rawValue.indexOf(':', 1);
      if (closeColon <= 1) return null;
      final trailing = rawValue.substring(closeColon + 1).trim();
      if (trailing.isNotEmpty && !trailing.startsWith(';')) return null;
      final b64Token = rawValue.substring(1, closeColon);
      return _decodeBase64ToHex(b64Token);
    }

    var token = rawValue;
    if (token.startsWith('"')) {
      final closeQuote = token.indexOf('"', 1);
      if (closeQuote < 1) return null;
      final trailing = token.substring(closeQuote + 1).trim();
      if (trailing.isNotEmpty && !trailing.startsWith(';')) return null;
      token = token.substring(1, closeQuote).trim();
    } else {
      final semiIndex = token.indexOf(';');
      if (semiIndex >= 0) {
        token = token.substring(0, semiIndex).trim();
      }
    }

    if (token.isEmpty) return null;
    if (_isHex(token)) {
      return token.toLowerCase();
    }
    return _decodeBase64ToHex(token);
  }

  static String? _decodeBase64ToHex(String b64) {
    if (b64.isEmpty) return null;
    try {
      final bytes = base64Decode(b64);
      if (bytes.isEmpty) return null;
      return bytes
          .map((b) => b.toRadixString(16).padLeft(2, '0'))
          .join()
          .toLowerCase();
    } catch (e, st) {
      _log.warning(
          '[checksum_service] failed to decode digest token: $b64', e, st);
      return null;
    }
  }

  static bool _isHex(String s) {
    if (s.isEmpty) return false;
    return RegExp(r'^[0-9a-fA-F]+$').hasMatch(s);
  }
}
