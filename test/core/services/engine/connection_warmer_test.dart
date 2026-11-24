import 'dart:io';

import 'package:dio/dio.dart';
import 'package:dmx/core/di/injection.dart';
import 'package:dmx/core/services/dio_client_pool.dart';
import 'package:dmx/core/services/engines/connection_warmer.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('P2 #21: ConnectionWarmer shared DioClientPool client & zero leaks',
      () {
    late HttpOverrides? prevOverrides;
    late DioClientPool pool;

    setUp(() {
      prevOverrides = HttpOverrides.current;
      HttpOverrides.global = null;
      pool = DioClientPool();
    });

    tearDown(() async {
      await pool.dispose();
      HttpOverrides.global = prevOverrides;
    });

    test(
        'reuses shared DioClientPool client and keep-alive socket with zero leaked clients',
        () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(server.close);

      final clientPorts = <int>{};
      final methods = <String>[];
      server.listen((HttpRequest req) async {
        methods.add(req.method);
        final remotePort = req.connectionInfo?.remotePort;
        if (remotePort != null) {
          clientPorts.add(remotePort);
        }
        req.response.statusCode = 200;
        if (req.method != 'HEAD') {
          req.response.write('ok');
        }
        await req.response.close();
      });

      final warmer = ConnectionWarmer(dioPool: pool);
      addTearDown(warmer.dispose);

      final url = 'http://127.0.0.1:${server.port}/payload.bin';
      await warmer.warmConnection(url);

      expect(methods, equals(['HEAD']));
      // Client was released cleanly back to idle host cache, not leaked as active/reserved.
      expect(pool.activeClientsCount, equals(0));
      expect(pool.reservedClientsCount, equals(0));
      expect(pool.idleClientsByHostForTesting.length, equals(1));
      final warmedClient = pool.idleClientsByHostForTesting['127.0.0.1'];
      expect(warmedClient, isNotNull);

      // Subsequent download acquires the exact same Dio instance and reuses the warm socket.
      final downloadClient = pool.acquireClient(url: url);
      expect(identical(downloadClient, warmedClient), isTrue);

      final res = await downloadClient.get<String>(url);
      expect(res.statusCode, equals(200));
      expect(methods, equals(['HEAD', 'GET']));
      expect(clientPorts.length, equals(1));
      pool.releaseClient(downloadClient);

      // Re-warming after TTL/clear reuses the same pooled client without creating extra Dio instances.
      await warmer.clear();
      await warmer.warmConnection(url);
      expect(pool.activeClientsCount, equals(0));
      expect(pool.reservedClientsCount, equals(0));
      expect(pool.idleClientsByHostForTesting.length, equals(1));
      expect(
        identical(pool.idleClientsByHostForTesting['127.0.0.1'], warmedClient),
        isTrue,
      );
    });

    test('releases pooled client on HEAD error without leaking', () async {
      // Bind and immediately close a port so connection fails deterministically.
      final tempSocket =
          await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final closedPort = tempSocket.port;
      await tempSocket.close();

      final warmer = ConnectionWarmer(dioPool: pool);
      addTearDown(warmer.dispose);

      await warmer.warmConnection('http://127.0.0.1:$closedPort/unreachable');

      expect(pool.activeClientsCount, equals(0));
      expect(pool.reservedClientsCount, equals(0));
      expect(
        pool.activeDownloadsPerClient.values.every((tags) => tags.isEmpty),
        isTrue,
      );
    });

    test('uses registered getIt<DioClientPool> when no pool is passed',
        () async {
      await resetDependenciesForTesting();
      getIt.registerSingleton<DioClientPool>(pool);
      addTearDown(resetDependenciesForTesting);

      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(server.close);
      server.listen((HttpRequest req) async {
        req.response.statusCode = 200;
        await req.response.close();
      });

      final warmer = ConnectionWarmer();
      addTearDown(warmer.dispose);

      final url = 'http://127.0.0.1:${server.port}/di.bin';
      await warmer.warmConnection(url);

      final cached = pool.idleClientsByHostForTesting['127.0.0.1'];
      expect(cached, isA<Dio>());
      expect(pool.activeClientsCount, equals(0));
    });
  });
}
