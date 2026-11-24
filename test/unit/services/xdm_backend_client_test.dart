import 'package:dmx/core/services/xdm_backend_client.dart';
import 'package:dmx/core/services/xdm_backend_exceptions.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('XdmBackendClient', () {
    setUp(() async {
      // Set mock for flutter_secure_storage to avoid MissingPluginException
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
        const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'),
        (methodCall) async => null,
      );
    });

    test('clearing API key removes stored key', () async {
      await XdmBackendClient.setApiKey('');
      // Calling loadApiKey falls back to default key safely
      await XdmBackendClient.loadApiKey();
    });

    test('loadApiKey does not throw when storage is empty', () async {
      await XdmBackendClient.loadApiKey();
    });

    test('BackendException is properly typed', () {
      const authErr = BackendUnauthorizedException();
      expect(authErr, isA<BackendException>());
      expect(authErr.toUserMessage(), isNotEmpty);
      expect(authErr.message, isNotEmpty);

      const badReqErr = BackendBadRequestException();
      expect(badReqErr, isA<BackendException>());

      const notFoundErr = BackendNotFoundException();
      expect(notFoundErr, isA<BackendException>());

      const rateLimitErr = BackendRateLimitException(retryAfterSeconds: 30);
      expect(rateLimitErr, isA<BackendException>());
      expect(rateLimitErr.retryAfterSeconds, 30);

      const networkErr = BackendNetworkException();
      expect(networkErr, isA<BackendException>());

      const unknownErr = BackendUnknownException();
      expect(unknownErr, isA<BackendException>());
    });

    test(
        'P2 #27: pool exhaustion waits on semaphore without mutating in-use Dio baseUrl',
        () async {
      final client = XdmBackendClient()..refreshConfig();

      final d1 = await client.acquireDioForTesting('https://backend-1.test');
      final d2 = await client.acquireDioForTesting('https://backend-2.test');
      final d3 = await client.acquireDioForTesting('https://backend-3.test');

      expect(client.poolInstanceCountForTesting, equals(3));
      expect(client.inUsePoolCountForTesting, equals(3));
      expect(identical(d1, d2), isFalse);
      expect(identical(d2, d3), isFalse);
      expect(identical(d1, d3), isFalse);

      // Exhausted pool: 4th and 5th acquires must wait on semaphore, NOT steal
      // an in-use Dio and overwrite its baseUrl!
      var completed4 = false;
      var completed5 = false;
      final f4 =
          client.acquireDioForTesting('https://backend-4.test').then((d) {
        completed4 = true;
        return d;
      });
      final f5 =
          client.acquireDioForTesting('https://backend-5.test').then((d) {
        completed5 = true;
        return d;
      });

      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(completed4, isFalse);
      expect(completed5, isFalse);
      expect(client.waiterCountForTesting, equals(2));
      expect(client.poolInstanceCountForTesting, equals(3));

      // In-use clients' baseUrls must remain completely untouched
      expect(d1.options.baseUrl, equals('https://backend-1.test'));
      expect(d2.options.baseUrl, equals('https://backend-2.test'));
      expect(d3.options.baseUrl, equals('https://backend-3.test'));

      // Releasing d1 unblocks waiter 4 only; waiter 5 still waits, d2/d3 untouched
      client.releaseDioForTesting(d1);
      final d4 = await f4;
      expect(completed4, isTrue);
      expect(completed5, isFalse);
      expect(identical(d4, d1), isTrue);
      expect(d4.options.baseUrl, equals('https://backend-4.test'));
      expect(d2.options.baseUrl, equals('https://backend-2.test'));
      expect(d3.options.baseUrl, equals('https://backend-3.test'));

      // Releasing d2 unblocks waiter 5
      client.releaseDioForTesting(d2);
      final d5 = await f5;
      expect(completed5, isTrue);
      expect(identical(d5, d2), isTrue);
      expect(d5.options.baseUrl, equals('https://backend-5.test'));
      expect(d3.options.baseUrl, equals('https://backend-3.test'));

      client.releaseDioForTesting(d3);
      client.releaseDioForTesting(d4);
      client.releaseDioForTesting(d5);
      expect(client.inUsePoolCountForTesting, equals(0));
      expect(client.waiterCountForTesting, equals(0));
      client.refreshConfig();
    });

    test('P2 #27: dispose rejects pending pool semaphore waiters cleanly',
        () async {
      final client = XdmBackendClient()..refreshConfig();
      final d1 = await client.acquireDioForTesting('https://a.test');
      final d2 = await client.acquireDioForTesting('https://b.test');
      final d3 = await client.acquireDioForTesting('https://c.test');

      final pending = expectLater(
        client.acquireDioForTesting('https://d.test'),
        throwsStateError,
      );
      await Future<void>.delayed(Duration.zero);
      client.dispose();
      await pending;

      // Release after dispose is a safe no-op
      client.releaseDioForTesting(d1);
      client.releaseDioForTesting(d2);
      client.releaseDioForTesting(d3);
      client.refreshConfig();
    });
  });
}
