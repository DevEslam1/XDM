import 'dart:async';
import 'dart:io';

typedef SsrfLookupFn = Future<List<InternetAddress>> Function(String host);
typedef SsrfSocketConnector = Future<ConnectionTask<Socket>> Function(
  Object host,
  int port,
);

/// Thrown when a request URL targets a scheme or host that is not allowed on
/// the download path (SSRF / cleartext guard).
class SsrfBlockedException implements Exception {
  const SsrfBlockedException(this.message, {this.url});
  final String message;
  final String? url;
  @override
  String toString() => 'SsrfBlockedException: $message';
}

/// Validates outbound download / metadata-probe URLs against an SSRF policy:
/// - scheme allowlist (http/https, or https-only when configured)
/// - block requests to loopback / link-local / private / CGNAT / multicast /
///   reserved IP literals, including the integer, hex and octal encodings that
///   bypass a naive dotted-quad check (e.g. `http://2130706433` == 127.0.0.1).
///
/// Non-IP hostnames are allowed: there is no synchronous DNS resolution here,
/// so DNS-rebinding is intentionally out of scope for this layer (the OS
/// resolver still applies, and the connection-time IP is what matters for the
/// well-known metadata endpoints this guard targets, e.g. 169.254.169.254).
class SsrfGuard {
  const SsrfGuard._();

  /// Validates [uri]. Throws [SsrfBlockedException] when disallowed.
  ///
  /// [allowPrivate] relaxes the policy for the *initial*, user-typed download
  /// URL so that LAN / loopback / private-range targets are permitted (matching
  /// 1DM/ADM/FDM, which let users download from their own NAS, router or a
  /// `localhost` dev server). Cloud-metadata / link-local (169.254/16),
  /// 0.0.0.0, and multicast/reserved ranges stay blocked even then, because
  /// those are never a legitimate download source. Redirect hops must keep the
  /// strict default (`allowPrivate: false`) so a remote server cannot pivot a
  /// download into the user's internal network via a 3xx.
  static void validate(Uri uri,
      {bool httpsOnly = false, bool allowPrivate = false}) {
    final scheme = uri.scheme.toLowerCase();
    if (scheme != 'http' && scheme != 'https') {
      throw SsrfBlockedException('Blocked non-web scheme "$scheme".',
          url: uri.toString());
    }
    if (httpsOnly && scheme == 'http') {
      throw SsrfBlockedException(
          'Blocked insecure http:// request (HTTPS-only is enabled).',
          url: uri.toString());
    }
    final host = uri.host;
    if (host.isEmpty) {
      throw SsrfBlockedException('Blocked request with empty host.',
          url: uri.toString());
    }
    if (isBlockedHost(host, allowPrivate: allowPrivate)) {
      throw SsrfBlockedException(
          'Blocked request to non-routable/internal host "$host".',
          url: uri.toString());
    }
  }

  /// Resolves [uri] at most once (when not an IP literal), validates every
  /// returned address against the SSRF policy, and returns the validated
  /// [InternetAddress] list so connection-time callers can pin the exact
  /// resolved IP and prevent DNS-rebinding TOCTOU (FIX P2 #23).
  static Future<List<InternetAddress>> resolveAndValidate(
    Uri uri, {
    bool httpsOnly = false,
    bool allowPrivate = false,
    Duration lookupTimeout = const Duration(seconds: 3),
    SsrfLookupFn? lookupFn,
  }) async {
    validate(uri, httpsOnly: httpsOnly, allowPrivate: allowPrivate);

    var h = uri.host.trim();
    if (h.startsWith('[') && h.endsWith(']')) {
      h = h.substring(1, h.length - 1);
    }
    if (h.endsWith('.')) {
      h = h.substring(0, h.length - 1);
    }
    final literal = _decodeIpv4Literal(h) ?? InternetAddress.tryParse(h);
    if (literal != null) {
      return List<InternetAddress>.unmodifiable([literal]);
    }

    final lookup = lookupFn ?? InternetAddress.lookup;
    final addrs = await lookup(h).timeout(lookupTimeout);
    if (addrs.isEmpty) {
      throw SocketException('DNS lookup returned no addresses for "$h"');
    }
    for (final addr in addrs) {
      _assertAddressAllowed(
        addr,
        host: uri.host,
        uri: uri,
        allowPrivate: allowPrivate,
      );
    }
    return List<InternetAddress>.unmodifiable(addrs);
  }

  static void _assertAddressAllowed(
    InternetAddress addr, {
    required String host,
    required Uri uri,
    required bool allowPrivate,
  }) {
    if (addr.isLinkLocal || addr.isMulticast) {
      throw SsrfBlockedException(
        'Blocked request: host "$host" resolved to link-local/metadata address "${addr.address}".',
        url: uri.toString(),
      );
    }
    final raw = addr.rawAddress;
    if (addr.type == InternetAddressType.IPv4 && raw.length == 4) {
      if (_isBlockedIpv4(raw, allowPrivate: allowPrivate)) {
        throw SsrfBlockedException(
          'Blocked request: host "$host" resolved to blocked IP "${addr.address}".',
          url: uri.toString(),
        );
      }
    } else if (addr.type == InternetAddressType.IPv6 && raw.length == 16) {
      if (addr.isLoopback && !allowPrivate) {
        throw SsrfBlockedException(
          'Blocked request: host "$host" resolved to loopback IPv6 "${addr.address}".',
          url: uri.toString(),
        );
      }
      if (_isBlockedIpv6(raw, allowPrivate: allowPrivate)) {
        throw SsrfBlockedException(
          'Blocked request: host "$host" resolved to blocked IPv6 "${addr.address}".',
          url: uri.toString(),
        );
      }
    }
  }

  /// FIX P2 #23: Returns an `HttpClient.connectionFactory` override that
  /// resolves and validates the destination ONCE via [resolveAndValidate] and
  /// connects directly to the pinned [InternetAddress] (with TLS SNI/hostname
  /// preserved on `SecureSocket.secure`), closing the DNS-rebinding TOCTOU gap.
  static Future<ConnectionTask<Socket>> Function(
    Uri uri,
    String? proxyHost,
    int? proxyPort,
  ) createConnectionFactory({
    bool httpsOnly = false,
    bool allowPrivate = false,
    Duration lookupTimeout = const Duration(seconds: 3),
    SsrfLookupFn? lookupFn,
    SsrfSocketConnector? socketConnector,
    SecurityContext? securityContext,
    bool Function(X509Certificate cert)? onBadCertificate,
  }) {
    final connect = socketConnector ?? Socket.startConnect;
    return (Uri uri, String? proxyHost, int? proxyPort) async {
      final targetPort = proxyPort ??
          (uri.hasPort
              ? uri.port
              : (uri.scheme.toLowerCase() == 'https' ? 443 : 80));

      if (proxyHost != null && proxyHost.isNotEmpty) {
        validate(uri, httpsOnly: httpsOnly, allowPrivate: allowPrivate);
        final proxyUri = Uri(scheme: 'http', host: proxyHost, port: targetPort);
        final proxyAddrs = await resolveAndValidate(
          proxyUri,
          allowPrivate: allowPrivate,
          lookupTimeout: lookupTimeout,
          lookupFn: lookupFn,
        );
        return connect(proxyAddrs.first, targetPort);
      }

      final pinnedAddresses = await resolveAndValidate(
        uri,
        httpsOnly: httpsOnly,
        allowPrivate: allowPrivate,
        lookupTimeout: lookupTimeout,
        lookupFn: lookupFn,
      );
      final pinnedIp = pinnedAddresses.first;
      final rawTask = await connect(pinnedIp, targetPort);
      if (uri.scheme.toLowerCase() != 'https') {
        return rawTask;
      }

      final secureFuture = rawTask.socket.then((rawSocket) {
        return SecureSocket.secure(
          rawSocket,
          host: uri.host,
          context: securityContext,
          onBadCertificate: onBadCertificate,
        );
      });
      return ConnectionTask.fromSocket(secureFuture, rawTask.cancel);
    };
  }

  /// Configures [client] with an SSRF-pinning `connectionFactory` (FIX P2 #23).
  static void configureHttpClient(
    HttpClient client, {
    bool httpsOnly = false,
    bool allowPrivate = false,
    Duration lookupTimeout = const Duration(seconds: 3),
    SsrfLookupFn? lookupFn,
    SsrfSocketConnector? socketConnector,
    SecurityContext? securityContext,
    bool Function(X509Certificate cert)? onBadCertificate,
  }) {
    client.connectionFactory = createConnectionFactory(
      httpsOnly: httpsOnly,
      allowPrivate: allowPrivate,
      lookupTimeout: lookupTimeout,
      lookupFn: lookupFn,
      socketConnector: socketConnector,
      securityContext: securityContext,
      onBadCertificate: onBadCertificate,
    );
  }

  /// Creates an [HttpClient] with SSRF IP-pinned connections (FIX P2 #23) and
  /// strict TLS validation (`badCertificateCallback = false`).
  static HttpClient createPinnedHttpClient({
    bool httpsOnly = false,
    bool allowPrivate = false,
    Duration lookupTimeout = const Duration(seconds: 3),
    SsrfLookupFn? lookupFn,
    SsrfSocketConnector? socketConnector,
    SecurityContext? securityContext,
    bool Function(X509Certificate cert)? onBadCertificate,
  }) {
    final client = HttpClient(context: securityContext);
    client.badCertificateCallback =
        (X509Certificate cert, String host, int port) => false;
    configureHttpClient(
      client,
      httpsOnly: httpsOnly,
      allowPrivate: allowPrivate,
      lookupTimeout: lookupTimeout,
      lookupFn: lookupFn,
      socketConnector: socketConnector,
      securityContext: securityContext,
      onBadCertificate: onBadCertificate,
    );
    return client;
  }

  /// Asynchronously validates [uri], including DNS resolution for non-IP hostnames
  /// to prevent DNS rebinding attacks targeting loopback, link-local (cloud metadata),
  /// or internal addresses.
  static Future<void> validateAsync(
    Uri uri, {
    bool httpsOnly = false,
    bool allowPrivate = false,
    Duration lookupTimeout = const Duration(seconds: 3),
    Future<List<InternetAddress>> Function(String host)? lookupFn,
  }) async {
    try {
      await resolveAndValidate(
        uri,
        httpsOnly: httpsOnly,
        allowPrivate: allowPrivate,
        lookupTimeout: lookupTimeout,
        lookupFn: lookupFn,
      );
    } on SsrfBlockedException {
      rethrow;
    } on SocketException catch (_) {
      // DNS resolution failure will be handled by network client
    } on TimeoutException catch (_) {
      // Timed out DNS lookup fallback
    } catch (_) {}
  }

  /// True when [host] is an IP literal in a blocked range. Returns false for
  /// ordinary hostnames (which are not resolved here). When [allowPrivate] is
  /// true, private / loopback / CGNAT / unique-local ranges are permitted, but
  /// link-local (incl. 169.254/16 cloud metadata), multicast, reserved and
  /// 0.0.0.0 stay blocked.
  static bool isBlockedHost(String host, {bool allowPrivate = false}) {
    // Uri.host may keep the brackets around an IPv6 literal on some platforms.
    var h = host.trim();
    if (h.startsWith('[') && h.endsWith(']')) {
      h = h.substring(1, h.length - 1);
    }
    if (h.endsWith('.')) {
      h = h.substring(0, h.length - 1);
    }
    final addr = _decodeIpv4Literal(h) ?? InternetAddress.tryParse(h);
    if (addr == null) return false; // hostname, not an IP literal
    // Link-local (169.254/16 + fe80::/10) and multicast are ALWAYS blocked —
    // they are never a legitimate download target, even in allowPrivate mode.
    if (addr.isLinkLocal || addr.isMulticast) return true;
    final raw = addr.rawAddress;
    if (addr.type == InternetAddressType.IPv4 && raw.length == 4) {
      return _isBlockedIpv4(raw, allowPrivate: allowPrivate);
    }
    if (addr.type == InternetAddressType.IPv6 && raw.length == 16) {
      // IPv6 loopback (::1) is private, not link-local, so gate it here.
      if (addr.isLoopback) return !allowPrivate;
      return _isBlockedIpv6(raw, allowPrivate: allowPrivate);
    }
    return false;
  }

  static int? _parseIpv4Part(String p) {
    if (p.isEmpty) return null;
    if (p.startsWith('0x') || p.startsWith('0X')) {
      return int.tryParse(p.substring(2), radix: 16);
    } else if (p.length > 1 && p.startsWith('0')) {
      return int.tryParse(p, radix: 8);
    } else {
      return int.tryParse(p, radix: 10);
    }
  }

  /// Decodes integer / hex / octal IPv4 encodings into an
  /// [InternetAddress]. Supports 1-, 2-, 3-, and 4-part BSD notation (e.g.
  /// `127.1`, `0x7f.1`, `0177.0.0.1`). Returns null for hostnames.
  static InternetAddress? _decodeIpv4Literal(String host) {
    final h = host.trim();
    if (h.contains('.')) {
      final parts = h.split('.');
      if (parts.length >= 2 && parts.length <= 4) {
        final vals = <int>[];
        for (final p in parts) {
          final v = _parseIpv4Part(p);
          if (v == null || v < 0) return null;
          vals.add(v);
        }
        int b0, b1, b2, b3;
        if (parts.length == 4) {
          if (vals.any((v) => v > 255)) return null;
          b0 = vals[0];
          b1 = vals[1];
          b2 = vals[2];
          b3 = vals[3];
        } else if (parts.length == 3) {
          if (vals[0] > 255 || vals[1] > 255 || vals[2] > 0xFFFF) return null;
          b0 = vals[0];
          b1 = vals[1];
          b2 = (vals[2] >> 8) & 0xFF;
          b3 = vals[2] & 0xFF;
        } else {
          // parts.length == 2: a.b where b is 24-bit host number (e.g. 127.1 -> 127.0.0.1)
          if (vals[0] > 255 || vals[1] > 0xFFFFFF) return null;
          b0 = vals[0];
          b1 = (vals[1] >> 16) & 0xFF;
          b2 = (vals[1] >> 8) & 0xFF;
          b3 = vals[1] & 0xFF;
        }
        return InternetAddress.tryParse('$b0.$b1.$b2.$b3');
      }
    }
    int? value;
    if (RegExp(r'^[0-9]+$').hasMatch(h)) {
      // A leading zero denotes octal (0177...), otherwise decimal.
      value = h.length > 1 && h.startsWith('0')
          ? int.tryParse(h, radix: 8)
          : int.tryParse(h);
    } else if (RegExp(r'^0[xX][0-9a-fA-F]+$').hasMatch(h)) {
      value = int.tryParse(h.substring(2), radix: 16);
    }
    if (value == null || value < 0 || value > 0xFFFFFFFF) return null;
    final b0 = (value >> 24) & 0xFF;
    final b1 = (value >> 16) & 0xFF;
    final b2 = (value >> 8) & 0xFF;
    final b3 = value & 0xFF;
    return InternetAddress.tryParse('$b0.$b1.$b2.$b3');
  }

  static bool _isBlockedIpv4(List<int> b, {required bool allowPrivate}) {
    final a = b[0];
    final c = b[1];
    // Always blocked — never a legitimate download target, even for a
    // user-typed initial URL.
    if (a == 0) return true; // 0.0.0.0/8 "this network"
    if (a == 169 && c == 254) {
      return true; // 169.254.0.0/16 link-local + metadata
    }
    if (a >= 224) return true; // 224/4 multicast, 240/4 reserved, 255 broadcast
    // Private / loopback / CGNAT — permitted only when the caller opted in
    // (the initial user-typed URL), blocked on redirect hops.
    if (allowPrivate) return false;
    if (a == 10) return true; // 10.0.0.0/8 private
    if (a == 127) return true; // 127.0.0.0/8 loopback
    if (a == 172 && c >= 16 && c <= 31) return true; // 172.16.0.0/12 private
    if (a == 192 && c == 168) return true; // 192.168.0.0/16 private
    if (a == 100 && c >= 64 && c <= 127) return true; // 100.64.0.0/10 CGNAT
    return false;
  }

  static bool _isBlockedIpv6(List<int> b, {required bool allowPrivate}) {
    // Block IPv6 unspecified address (:: / all zeros) - always blocked
    var allZero = true;
    for (var i = 0; i < 16; i++) {
      if (b[i] != 0) {
        allZero = false;
        break;
      }
    }
    if (allZero) return true;

    // IPv4-mapped (::ffff:a.b.c.d) — validate the embedded v4 address with the
    // same policy (this also enforces the always-blocked v4 ranges).
    var prefixZero = true;
    for (var i = 0; i < 10; i++) {
      if (b[i] != 0) {
        prefixZero = false;
        break;
      }
    }
    if (prefixZero && b[10] == 0xFF && b[11] == 0xFF) {
      return _isBlockedIpv4([b[12], b[13], b[14], b[15]],
          allowPrivate: allowPrivate);
    }
    // Deprecated IPv4-compatible IPv6 (::a.b.c.d, excluding ::1 loopback handled elsewhere).
    if (prefixZero && b[10] == 0x00 && b[11] == 0x00) {
      final isLoopback = b[12] == 0 && b[13] == 0 && b[14] == 0 && b[15] == 1;
      if (!isLoopback &&
          _isBlockedIpv4([b[12], b[13], b[14], b[15]],
              allowPrivate: allowPrivate)) {
        return true;
      }
    }
    // NAT64 well-known prefix (64:ff9b::/96) and local-use (64:ff9b:1::/48)
    if (b[0] == 0x00 &&
        b[1] == 0x64 &&
        b[2] == 0xFF &&
        b[3] == 0x9B &&
        ((b[4] == 0 && b[5] == 0) || (b[4] == 0 && b[5] == 1)) &&
        b[6] == 0 &&
        b[7] == 0 &&
        b[8] == 0 &&
        b[9] == 0 &&
        b[10] == 0 &&
        b[11] == 0) {
      return _isBlockedIpv4([b[12], b[13], b[14], b[15]],
          allowPrivate: allowPrivate);
    }
    // IPv4-translated (::ffff:0:a.b.c.d, RFC 2765)
    if (b[0] == 0 &&
        b[1] == 0 &&
        b[2] == 0 &&
        b[3] == 0 &&
        b[4] == 0 &&
        b[5] == 0 &&
        b[6] == 0 &&
        b[7] == 0 &&
        b[8] == 0xFF &&
        b[9] == 0xFF &&
        b[10] == 0 &&
        b[11] == 0) {
      return _isBlockedIpv4([b[12], b[13], b[14], b[15]],
          allowPrivate: allowPrivate);
    }
    // 6to4 (2002::/16) — embedded IPv4 in bytes 2..5.
    if (b[0] == 0x20 && b[1] == 0x02) {
      return _isBlockedIpv4([b[2], b[3], b[4], b[5]],
          allowPrivate: allowPrivate);
    }
    // Teredo (2001:0000::/32) — obfuscated IPv4 client in bytes 12..15 (XOR 0xFF).
    if (b[0] == 0x20 && b[1] == 0x01 && b[2] == 0x00 && b[3] == 0x00) {
      return _isBlockedIpv4(
          [b[12] ^ 0xFF, b[13] ^ 0xFF, b[14] ^ 0xFF, b[15] ^ 0xFF],
          allowPrivate: allowPrivate);
    }
    if (allowPrivate) return false;
    // fc00::/7 unique-local (first 7 bits 1111 110x).
    if ((b[0] & 0xFE) == 0xFC) return true;
    return false; // loopback/link-local/multicast handled via address flags
  }
}
