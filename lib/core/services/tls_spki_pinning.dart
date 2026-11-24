import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

/// ASN.1 DER SubjectPublicKeyInfo (SPKI) extractor and pre-request TLS
/// pinning helper for `dart:io` [HttpClient].
///
/// FIX P0 #8: Replaces post-request `IOHttpClientAdapter.validateCertificate`
/// (which hashed the entire leaf `cert.der` and ran after HTTP headers were
/// already sent) with pre-request SPKI verification inside
/// `HttpClient.connectionFactory` paired with `badCertificateCallback = false`.
class TlsSpkiPinning {
  const TlsSpkiPinning._();

  /// Parses an X.509 certificate in DER format and returns the raw DER bytes
  /// (tag + length + value) of `TBSCertificate.subjectPublicKeyInfo`.
  ///
  /// Throws [FormatException] if [certDer] is not a valid X.509 DER structure.
  static Uint8List extractSpkiDer(Uint8List certDer) {
    final certTlv = _readTlv(certDer, 0);
    if (certTlv.tag != 0x30) {
      throw const FormatException('X.509 Certificate must start with SEQUENCE');
    }

    // TBSCertificate is the first element inside Certificate SEQUENCE.
    final tbsTlv = _readTlv(certDer, certTlv.valueStart);
    if (tbsTlv.tag != 0x30) {
      throw const FormatException('TBSCertificate must be a SEQUENCE');
    }

    var cursor = tbsTlv.valueStart;
    final tbsEnd = tbsTlv.nextOffset;

    // Optional explicit [0] Version (tag 0xA0)
    if (cursor < tbsEnd && certDer[cursor] == 0xA0) {
      cursor = _readTlv(certDer, cursor).nextOffset;
    }

    // serialNumber (INTEGER), signature (SEQUENCE), issuer (SEQUENCE),
    // validity (SEQUENCE), subject (SEQUENCE) — 5 required fields before SPKI.
    for (var i = 0; i < 5; i++) {
      if (cursor >= tbsEnd) {
        throw const FormatException('Truncated TBSCertificate before SPKI');
      }
      cursor = _readTlv(certDer, cursor).nextOffset;
    }

    if (cursor >= tbsEnd) {
      throw const FormatException(
          'Missing subjectPublicKeyInfo in certificate');
    }
    final spkiTlv = _readTlv(certDer, cursor);
    if (spkiTlv.tag != 0x30) {
      throw const FormatException('subjectPublicKeyInfo must be a SEQUENCE');
    }
    return Uint8List.sublistView(certDer, cursor, spkiTlv.nextOffset);
  }

  /// Returns the lowercase SHA-256 hex digest of the certificate's DER-encoded
  /// `SubjectPublicKeyInfo`.
  static String spkiSha256Hex(Uint8List certDer) {
    final spki = extractSpkiDer(certDer);
    return sha256.convert(spki).toString().toLowerCase();
  }

  /// Creates an [HttpClient] that:
  /// 1. Unconditionally rejects untrusted/self-signed certificates via
  ///    `badCertificateCallback = false`.
  /// 2. When [spkiPinsByHost] contains pins for a target HTTPS host, verifies
  ///    the leaf certificate's SPKI SHA-256 during the TLS handshake inside
  ///    `connectionFactory` BEFORE any HTTP request bytes are written.
  /// 3. When [spkiPinsByHost] has no entry for a host, relies on strict OS /
  ///    [securityContext] CA + hostname TLS validation (`TLS-only`).
  static HttpClient createPinnedHttpClient({
    Map<String, Set<String>> spkiPinsByHost = const {},
    SecurityContext? securityContext,
  }) {
    final normalizedPins = <String, Set<String>>{
      for (final entry in spkiPinsByHost.entries)
        entry.key.toLowerCase(): entry.value
            .map((p) => p.toLowerCase().trim())
            .where((p) => p.isNotEmpty)
            .toSet(),
    }..removeWhere((_, pins) => pins.isEmpty);

    final client = HttpClient(context: securityContext);

    // FIX-0.1: Never bypass TLS certificate validation in badCertificateCallback.
    client.badCertificateCallback =
        (X509Certificate cert, String host, int port) => false;

    if (normalizedPins.isNotEmpty) {
      client.connectionFactory =
          (Uri uri, String? proxyHost, int? proxyPort) async {
        final targetHost = proxyHost ?? uri.host;
        final targetPort = proxyPort ??
            (uri.hasPort
                ? uri.port
                : (uri.scheme.toLowerCase() == 'https' ? 443 : 80));

        final pins = normalizedPins[uri.host.toLowerCase()];
        if (uri.scheme.toLowerCase() != 'https' ||
            pins == null ||
            proxyHost != null) {
          return Socket.startConnect(targetHost, targetPort);
        }

        final rawTask = await Socket.startConnect(uri.host, targetPort);
        final secureFuture = rawTask.socket.then((rawSocket) async {
          SecureSocket? secure;
          try {
            secure = await SecureSocket.secure(
              rawSocket,
              host: uri.host,
              context: securityContext,
              onBadCertificate: (_) => false,
            );
            final cert = secure.peerCertificate;
            if (cert == null) {
              throw TlsException(
                'TLS handshake for ${uri.host} did not present a peer certificate',
              );
            }
            final actualSpki = spkiSha256Hex(cert.der);
            if (!pins.contains(actualSpki)) {
              throw TlsException(
                'SPKI pin mismatch for ${uri.host}: got $actualSpki',
              );
            }
            return secure;
          } catch (e) {
            secure?.destroy();
            rawSocket.destroy();
            rethrow;
          }
        });

        return ConnectionTask.fromSocket(secureFuture, rawTask.cancel);
      };
    }

    return client;
  }

  static _DerTlv _readTlv(Uint8List bytes, int offset) {
    if (offset >= bytes.length) {
      throw const FormatException('Unexpected end of ASN.1 DER data');
    }
    final tag = bytes[offset];
    if ((tag & 0x1F) == 0x1F) {
      throw const FormatException('High-tag-number form not expected in X.509');
    }
    if (offset + 1 >= bytes.length) {
      throw const FormatException('Truncated ASN.1 DER length');
    }
    final lenByte = bytes[offset + 1];
    late final int valueStart;
    late final int contentLength;
    if ((lenByte & 0x80) == 0) {
      contentLength = lenByte;
      valueStart = offset + 2;
    } else {
      final numOctets = lenByte & 0x7F;
      if (numOctets == 0 ||
          numOctets > 4 ||
          offset + 2 + numOctets > bytes.length) {
        throw const FormatException(
            'Unsupported or truncated ASN.1 DER length');
      }
      var len = 0;
      for (var i = 0; i < numOctets; i++) {
        len = (len << 8) | bytes[offset + 2 + i];
      }
      contentLength = len;
      valueStart = offset + 2 + numOctets;
    }
    final nextOffset = valueStart + contentLength;
    if (nextOffset > bytes.length || nextOffset < valueStart) {
      throw const FormatException('ASN.1 DER element extends past buffer');
    }
    return _DerTlv(tag: tag, valueStart: valueStart, nextOffset: nextOffset);
  }
}

class _DerTlv {
  final int tag;
  final int valueStart;
  final int nextOffset;

  const _DerTlv({
    required this.tag,
    required this.valueStart,
    required this.nextOffset,
  });
}
