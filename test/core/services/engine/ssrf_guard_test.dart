import 'dart:convert';
import 'dart:io';
import 'package:dmx/core/services/engine/ssrf_guard.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('SsrfGuard.validate — scheme policy', () {
    test('allows http and https', () {
      expect(() => SsrfGuard.validate(Uri.parse('https://example.com')),
          returnsNormally);
      expect(() => SsrfGuard.validate(Uri.parse('http://example.com')),
          returnsNormally);
    });

    test('blocks non-web schemes', () {
      for (final u in [
        'ftp://example.com/file',
        'file:///etc/passwd',
        'data:text/plain,hi',
        'gopher://example.com',
      ]) {
        expect(() => SsrfGuard.validate(Uri.parse(u)),
            throwsA(isA<SsrfBlockedException>()),
            reason: u);
      }
    });

    test('httpsOnly blocks cleartext http but allows https', () {
      expect(
          () => SsrfGuard.validate(Uri.parse('http://example.com'),
              httpsOnly: true),
          throwsA(isA<SsrfBlockedException>()));
      expect(
          () => SsrfGuard.validate(Uri.parse('https://example.com'),
              httpsOnly: true),
          returnsNormally);
    });

    test('blocks empty host', () {
      expect(() => SsrfGuard.validate(Uri.parse('http:///only/path')),
          throwsA(isA<SsrfBlockedException>()));
    });
  });

  group('SsrfGuard.validate — blocked hosts on the download path', () {
    test('refuses the cloud metadata endpoint and loopback (acceptance #4)',
        () {
      expect(
          () => SsrfGuard.validate(
              Uri.parse('http://169.254.169.254/latest/meta-data/')),
          throwsA(isA<SsrfBlockedException>()));
      expect(() => SsrfGuard.validate(Uri.parse('http://127.0.0.1:8080/')),
          throwsA(isA<SsrfBlockedException>()));
      expect(() => SsrfGuard.validate(Uri.parse('http://localhost/')),
          returnsNormally,
          reason: 'hostnames are not resolved at this layer');
    });

    test('refuses integer-encoded loopback (http://2130706433)', () {
      expect(() => SsrfGuard.validate(Uri.parse('http://2130706433/')),
          throwsA(isA<SsrfBlockedException>()));
    });
  });

  group('SsrfGuard.isBlockedHost — IPv4 literal ranges', () {
    test('blocks non-routable / internal ranges', () {
      for (final ip in [
        '0.0.0.0', // this-network
        '10.0.0.1', // private
        '10.255.255.255',
        '127.0.0.1', // loopback
        '169.254.169.254', // link-local + cloud metadata
        '172.16.0.1', // private /12 lower bound
        '172.31.255.255', // private /12 upper bound
        '192.168.1.1', // private
        '100.64.0.1', // CGNAT lower bound
        '100.127.255.255', // CGNAT upper bound
        '224.0.0.1', // multicast
        '239.255.255.255', // multicast
        '240.0.0.1', // reserved
        '255.255.255.255', // broadcast
      ]) {
        expect(SsrfGuard.isBlockedHost(ip), isTrue, reason: ip);
      }
    });

    test('allows ordinary public IPv4 addresses', () {
      for (final ip in [
        '8.8.8.8',
        '1.1.1.1',
        '172.15.0.1', // just below the private /12
        '172.32.0.1', // just above the private /12
        '100.63.255.255', // just below CGNAT
        '100.128.0.1', // just above CGNAT
        '223.255.255.255', // just below multicast
      ]) {
        expect(SsrfGuard.isBlockedHost(ip), isFalse, reason: ip);
      }
    });

    test('allows ordinary hostnames (no DNS resolution here)', () {
      for (final h in ['example.com', 'download.cdn.net', 'localhost']) {
        expect(SsrfGuard.isBlockedHost(h), isFalse, reason: h);
      }
    });
  });

  group('SsrfGuard.isBlockedHost — alternate IPv4 encodings', () {
    test('decimal integer form maps to dotted quad', () {
      expect(SsrfGuard.isBlockedHost('2130706433'), isTrue,
          reason: '2130706433 == 127.0.0.1');
      expect(SsrfGuard.isBlockedHost('134744072'), isFalse,
          reason: '134744072 == 8.8.8.8 (public)');
    });

    test('hex integer form maps to dotted quad', () {
      expect(SsrfGuard.isBlockedHost('0x7f000001'), isTrue,
          reason: '0x7f000001 == 127.0.0.1');
      expect(SsrfGuard.isBlockedHost('0xA9FEA9FE'), isTrue,
          reason: '0xA9FEA9FE == 169.254.169.254');
      expect(SsrfGuard.isBlockedHost('0x08080808'), isFalse,
          reason: '0x08080808 == 8.8.8.8 (public)');
    });

    test('octal integer form maps to dotted quad', () {
      expect(SsrfGuard.isBlockedHost('017700000001'), isTrue,
          reason: '017700000001 (octal) == 127.0.0.1');
    });

    test(
        'shorthand BSD dotted forms (127.1, 127.0.1, 0x7f.1) map to dotted quad',
        () {
      expect(SsrfGuard.isBlockedHost('127.1'), isTrue,
          reason: '127.1 == 127.0.0.1');
      expect(SsrfGuard.isBlockedHost('127.0.1'), isTrue,
          reason: '127.0.1 == 127.0.0.1');
      expect(SsrfGuard.isBlockedHost('0x7f.1'), isTrue,
          reason: '0x7f.1 == 127.0.0.1');
      expect(SsrfGuard.isBlockedHost('0177.1'), isTrue,
          reason: '0177.1 == 127.0.0.1');
      expect(SsrfGuard.isBlockedHost('8.1'), isFalse,
          reason: '8.1 == 8.0.0.1 (public)');
    });

    test('out-of-range integers are treated as hostnames, not blocked', () {
      expect(SsrfGuard.isBlockedHost('4294967296'), isFalse,
          reason: '> 0xFFFFFFFF');
    });
  });

  group('SsrfGuard.isBlockedHost — IPv6 literals', () {
    test('blocks loopback, link-local, unique-local and IPv4-mapped internals',
        () {
      for (final ip in [
        '::1', // loopback
        '[::1]', // bracketed form
        'fe80::1', // link-local
        'fc00::1', // unique-local (fc00::/7)
        'fd12:3456::1', // unique-local
        'ff02::1', // multicast
        '::ffff:169.254.169.254', // IPv4-mapped metadata endpoint
        '::ffff:127.0.0.1', // IPv4-mapped loopback
      ]) {
        expect(SsrfGuard.isBlockedHost(ip), isTrue, reason: ip);
      }
    });

    test('allows public IPv6 and IPv4-mapped public addresses', () {
      expect(SsrfGuard.isBlockedHost('2606:4700:4700::1111'), isFalse,
          reason: 'Cloudflare public IPv6');
      expect(SsrfGuard.isBlockedHost('::ffff:8.8.8.8'), isFalse,
          reason: 'IPv4-mapped public');
    });
  });

  group('SsrfGuard — allowPrivate (initial user-typed URL policy)', () {
    test('permits LAN / loopback / private / CGNAT targets', () {
      for (final ip in [
        '127.0.0.1', // loopback (localhost dev server)
        '10.0.0.5', // private
        '172.16.0.1', // private /12
        '192.168.1.100', // private (home NAS/router)
        '100.64.0.1', // CGNAT
      ]) {
        expect(SsrfGuard.isBlockedHost(ip, allowPrivate: true), isFalse,
            reason: ip);
        expect(
            () => SsrfGuard.validate(Uri.parse('http://$ip/'),
                allowPrivate: true),
            returnsNormally,
            reason: ip);
      }
    });

    test('permits IPv6 loopback and unique-local targets', () {
      expect(SsrfGuard.isBlockedHost('::1', allowPrivate: true), isFalse);
      expect(SsrfGuard.isBlockedHost('fc00::1', allowPrivate: true), isFalse);
      expect(SsrfGuard.isBlockedHost('::ffff:127.0.0.1', allowPrivate: true),
          isFalse,
          reason: 'IPv4-mapped loopback follows the v4 policy');
    });

    test('STILL blocks metadata / 0.0.0.0 / multicast / link-local', () {
      for (final ip in [
        '169.254.169.254', // cloud metadata (link-local)
        '0.0.0.0', // this-network
        '224.0.0.1', // multicast
        '240.0.0.1', // reserved
        '255.255.255.255', // broadcast
      ]) {
        expect(SsrfGuard.isBlockedHost(ip, allowPrivate: true), isTrue,
            reason: ip);
        expect(
            () => SsrfGuard.validate(Uri.parse('http://$ip/'),
                allowPrivate: true),
            throwsA(isA<SsrfBlockedException>()),
            reason: ip);
      }
    });

    test('STILL blocks link-local / metadata even via IPv6 forms', () {
      expect(SsrfGuard.isBlockedHost('fe80::1', allowPrivate: true), isTrue,
          reason: 'IPv6 link-local');
      expect(SsrfGuard.isBlockedHost('ff02::1', allowPrivate: true), isTrue,
          reason: 'IPv6 multicast');
      expect(
          SsrfGuard.isBlockedHost('::ffff:169.254.169.254', allowPrivate: true),
          isTrue,
          reason: 'IPv4-mapped metadata endpoint');
      expect(SsrfGuard.isBlockedHost('0xA9FEA9FE', allowPrivate: true), isTrue,
          reason: 'hex-encoded 169.254.169.254');
    });
  });

  group('SsrfGuard.validateAsync — DNS rebinding protection', () {
    test('blocks hostname resolving to cloud metadata IP (169.254.169.254)',
        () async {
      expect(
        () => SsrfGuard.validateAsync(
          Uri.parse('http://rebind.attacker.com/secret'),
          lookupFn: (host) async => [InternetAddress('169.254.169.254')],
        ),
        throwsA(isA<SsrfBlockedException>()),
      );
    });

    test('blocks hostname resolving to 127.0.0.1 when allowPrivate is false',
        () async {
      expect(
        () => SsrfGuard.validateAsync(
          Uri.parse('http://local.attacker.com/secret'),
          allowPrivate: false,
          lookupFn: (host) async => [InternetAddress('127.0.0.1')],
        ),
        throwsA(isA<SsrfBlockedException>()),
      );
    });

    test('allows hostname resolving to legitimate public IP', () async {
      await expectLater(
        SsrfGuard.validateAsync(
          Uri.parse('https://cdn.example.com/file.zip'),
          lookupFn: (host) async => [InternetAddress('93.184.216.34')],
        ),
        completes,
      );
    });
  });

  group('SsrfGuard P2 #23 — connectionFactory IP pinning (TOCTOU defense)', () {
    test(
        'pins single validated InternetAddress per connection so dual-answer DNS rebinding cannot pivot socket',
        () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      server.listen((req) async {
        req.response.statusCode = 200;
        req.response.write('pinned-ok');
        await req.response.close();
      });

      var lookupCount = 0;
      final connectedHosts = <Object>[];

      final client = SsrfGuard.createPinnedHttpClient(
        allowPrivate: true, // permits loopback in test, metadata stays blocked
        lookupFn: (host) async {
          lookupCount++;
          // Dual-answer rebinding stub: lookup #1 returns loopback test server,
          // lookup #2 (if a TOCTOU second lookup ever happened) returns 169.254.169.254.
          if (lookupCount == 1) {
            return [InternetAddress.loopbackIPv4];
          }
          return [InternetAddress('169.254.169.254')];
        },
        socketConnector: (host, port) {
          connectedHosts.add(host);
          return Socket.startConnect(host, port);
        },
      );
      addTearDown(() => client.close(force: true));

      final req = await client
          .getUrl(Uri.parse('http://rebind.example.com:${server.port}/'));
      final resp = await req.close();
      final body = await utf8.decodeStream(resp);

      expect(body, equals('pinned-ok'));
      expect(lookupCount, equals(1),
          reason: 'Connection must resolve host ONCE and pin the validated IP');
      expect(connectedHosts, hasLength(1));
      expect(connectedHosts.first, isA<InternetAddress>());
      expect((connectedHosts.first as InternetAddress).address,
          equals('127.0.0.1'));
    });

    test(
        'dual-answer resolver returning public on preflight then metadata on connect is blocked before socket open',
        () async {
      var lookupCount = 0;
      Future<List<InternetAddress>> dualAnswerLookup(String host) async {
        lookupCount++;
        if (lookupCount == 1) {
          return [InternetAddress('93.184.216.34')];
        }
        return [InternetAddress('169.254.169.254')];
      }

      // Preflight sees public IP
      await SsrfGuard.validateAsync(
        Uri.parse('http://evil-rebind.example/secret'),
        lookupFn: dualAnswerLookup,
      );

      var socketOpened = false;
      final factory = SsrfGuard.createConnectionFactory(
        lookupFn: dualAnswerLookup,
        socketConnector: (host, port) {
          socketOpened = true;
          return Socket.startConnect(host, port);
        },
      );

      // Connect-time lookup #2 sees 169.254.169.254 and aborts BEFORE opening socket
      await expectLater(
        factory(Uri.parse('http://evil-rebind.example/secret'), null, null),
        throwsA(isA<SsrfBlockedException>()),
      );
      expect(socketOpened, isFalse);
    });
  });

  group('SsrfGuard Gate D — full SSRF encoding & tunneling matrix', () {
    const blockedLiterals = <String, String>{
      'decimal int 127.0.0.1': '2130706433',
      'decimal int 169.254.169.254': '2852039166',
      'decimal int 10.0.0.1': '167772161',
      'hex 127.0.0.1': '0x7f000001',
      'hex 169.254.169.254': '0xA9FEA9FE',
      'hex dotted 0x7f.1': '0x7f.1',
      'hex dotted 0x7f.0.0.1': '0x7f.0.0.1',
      'octal 127.0.0.1': '017700000001',
      'octal dotted 0177.0.0.1': '0177.0.0.1',
      'octal dotted 0177.1': '0177.1',
      'octal metadata 169.254.169.254': '0251.0376.0251.0376',
      'trailing dot 127.0.0.1.': '127.0.0.1.',
      'IPv4-mapped loopback': '::ffff:127.0.0.1',
      'IPv4-mapped metadata': '::ffff:169.254.169.254',
      'IPv4-mapped hex': '::ffff:a9fe:a9fe',
      'IPv4-translated metadata': '::ffff:0:169.254.169.254',
      'NAT64 loopback': '64:ff9b::127.0.0.1',
      'NAT64 metadata': '64:ff9b::169.254.169.254',
      'NAT64 local-use metadata': '64:ff9b:1::169.254.169.254',
      '6to4 loopback': '2002:7f00:0001::1',
      '6to4 metadata': '2002:a9fe:a9fe::1',
      'Teredo loopback (127.0.0.1 xor 0xff)': '2001:0000::80ff:fffe',
      'Teredo metadata (169.254.169.254 xor 0xff)': '2001:0000::5601:5601',
      'Teredo private (10.0.0.1 xor 0xff)': '2001:0000::f5ff:fffe',
    };

    for (final entry in blockedLiterals.entries) {
      test('blocks ${entry.key} (${entry.value})', () {
        expect(SsrfGuard.isBlockedHost(entry.value), isTrue,
            reason: '${entry.key} (${entry.value})');
        final hostForUri =
            entry.value.contains(':') ? '[${entry.value}]' : entry.value;
        expect(
          () => SsrfGuard.validate(Uri.parse('http://$hostForUri/')),
          throwsA(isA<SsrfBlockedException>()),
          reason: entry.key,
        );
      });
    }

    test('blocks DNS resolution returning mapped/NAT64/6to4/Teredo IPv6',
        () async {
      for (final ip in [
        '::ffff:169.254.169.254',
        '64:ff9b::169.254.169.254',
        '2002:a9fe:a9fe::1',
        '2001:0000::5601:5601',
      ]) {
        await expectLater(
          SsrfGuard.resolveAndValidate(
            Uri.parse('https://rebind-v6.example/'),
            lookupFn: (_) async => [InternetAddress(ip)],
          ),
          throwsA(isA<SsrfBlockedException>()),
          reason: ip,
        );
      }
    });
  });
}
