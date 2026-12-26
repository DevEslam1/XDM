import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:dmx/core/services/desktop_update_service.dart';
import 'package:dmx/core/services/update_service.dart';
import 'package:encrypt/encrypt.dart' as encrypt_lib;
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:pointycastle/asymmetric/api.dart' show RSAPrivateKey;

const _testPrivateKeyPem = '''
-----BEGIN PRIVATE KEY-----
MIIEvQIBADANBgkqhkiG9w0BAQEFAASCBKcwggSjAgEAAoIBAQDfQpoOk+vWrwo4
igDpcW/5QhIna8TxO6QpYkI/MbYUK8tv3ckxfIZEHBqC2bOIvzBgj60XunqHdoDy
k6Tf+TSyB7fFJhZgvEj8EfAgcWnpHHe0E/hqUHExQYaR7K6nxoh66gc68Hxa17T9
l1gzO1hYHdlSLNpM7vcJPhhxCgtDsBDAF/3vc4uv0Q2ZtIhdOtn3o6Qa0Nl0XbkF
wiiCKdfwcn7S+YFNHbZo+kydpgDivRFLcFmVYEIWHuvNiobs2zPYimjYq1awtP20
pDYStVpzeyi3kf0pEUnbOZkmz2hWK+BFRTpszwOWiMAk5khpJir1wiOrq6axHL7+
9SAl+p5ZAgMBAAECggEAF2UfxqJKhtsdy5HuiYfZD3oUc+wPnaW9zJZe0cdwSInU
ThskD5r4aN+3CXotnYlHVP8JSODCITrSRVkiYFP5aSR05eRZWPayATQSARxRWFui
0Yx8LgvS6LHwm479OFiOCa9HZa44ob5T2XUICYpQ9h7enIVVtNUfrujCX+oJByUU
aRFSjF2qKFL/uEKmrCYNVUgEX64lXHKy54KgvzJglkeO7gygheGhk9eHMP5LaYd1
opmUJPNmmkvtTERU4smaHY+E+c3soIV1NjkN5cNBt+OILAwuAwHs9UFKAQi+GxeR
c/6g/6kxx2XA+cm5LCWvce07DAP4wzGDPhW/YmC5NwKBgQDxO194UVOhfLCRWeC/
YMufG5ICfiU8uz+K+fppw+GzC78wUtdxkHODBFy8ELpjg1S9/JuQT09qso5Kyk18
vAKYug2oGFdbLEHhY5ecefWJryqs14R3cfw+WOSINxD5MYH8lZ8OYIVT279sGP8V
VZQ8rqbUWA8Dx/OV81Brq0/3BwKBgQDs7ZKIRqVr8V1IVNZz8izIx42u9+x9x5kI
JWgxyWeFUryeO2klZQVTc8iGcpWtEqitlzcYZKGazm/lbWrPcBGDT8f6A+8FLJWj
m1ne643whX5GxWe/ySn1am2yVYBAN7SpKKp6Uac3fTjicXT78tPVR4KbAikt1gvJ
1hhlOTkHnwKBgGHyi5cc3mopaL/70Gekc8kMtsJQWepI1Uomqeib4l6CnISQfm3c
CyrdcJHj8OpK/vONR9TWfxaBnYj8j23gIOXGVZk1GPMqCy3q9DpSwsG+4AMCFwUw
wQzHpzMvuLKVyYO3dLevtTMRfK31kE0nTGM/PvnlL2OHon32J2cwTe2tAoGAG+86
2qRxtpNjqzaNfmgsTZPxqZKDqKTS7znx2gTkFr0VjhZ1JDqP8THyj5+M9DYB+02b
6l1bDHSQjt1ivYh6GCBc9KZoFRUXo42agAUH3DbxF4kI3XzrXIsq2d7o2yl2PIeV
6gwcihdSkKhN4bLUtQ3UYVBU6JmXFDoQ8EZZ6gMCgYEArRmuALeWPc+caP7LqR+l
BOclc8rHiR6l3adWfL+P8OyjKOe9Y8FXI33NWpK+sNZpTNNR1RIIPgX8jGMwP8Ug
qS6mLUBfdtwGwOWMo/yNAPP435YdQ83fAnPGsEDJsptUfkpc36hghhbWUnpuoFBg
DwgyCJJNvewsi6cEnzJ4jZE=
-----END PRIVATE KEY-----
''';

const _testPublicKeyPem = '''
-----BEGIN PUBLIC KEY-----
MIIBIjANBgkqhkiG9w0BAQEFAAOCAQ8AMIIBCgKCAQEA30KaDpPr1q8KOIoA6XFv
+UISJ2vE8TukKWJCPzG2FCvLb93JMXyGRBwagtmziL8wYI+tF7p6h3aA8pOk3/k0
sge3xSYWYLxI/BHwIHFp6Rx3tBP4alBxMUGGkeyup8aIeuoHOvB8Wte0/ZdYMztY
WB3ZUizaTO73CT4YcQoLQ7AQwBf973OLr9ENmbSIXTrZ96OkGtDZdF25BcIoginX
8HJ+0vmBTR22aPpMnaYA4r0RS3BZlWBCFh7rzYqG7Nsz2Ipo2KtWsLT9tKQ2ErVa
c3sot5H9KRFJ2zmZJs9oVivgRUU6bM8DlojAJOZIaSYq9cIjq6umsRy+/vUgJfqe
WQIDAQAB
-----END PUBLIC KEY-----
''';

String _signManifest(Map<String, dynamic> payload) {
  final parser = encrypt_lib.RSAKeyParser();
  final priv = parser.parse(_testPrivateKeyPem) as RSAPrivateKey;
  final signer = encrypt_lib.Signer(
    encrypt_lib.RSASigner(encrypt_lib.RSASignDigest.SHA256, privateKey: priv),
  );
  return signer.sign(UpdateService.canonicalizeJson(payload)).base64;
}

class _MockManifestAdapter implements HttpClientAdapter {
  _MockManifestAdapter(this.handler);
  final Map<String, dynamic> Function(RequestOptions options) handler;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    final data = handler(options);
    final bytes = utf8.encode(jsonEncode(data));
    return ResponseBody.fromBytes(
      bytes,
      200,
      headers: {
        HttpHeaders.contentTypeHeader: ['application/json'],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

Future<void> _copyDirectorySync(Directory src, Directory dst) async {
  await dst.create(recursive: true);
  for (final entity in src.listSync(recursive: false)) {
    final target = p.join(dst.path, p.basename(entity.path));
    if (entity is Directory) {
      await _copyDirectorySync(entity, Directory(target));
    } else if (entity is File) {
      await entity.copy(target);
    }
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('DesktopUpdateService Gate D: manifest signature verification', () {
    Map<String, dynamic> validPayload() => {
          'macos': {
            'version': '3.5.0',
            'build': 120,
            'url': 'https://updates.example.com/dmx-3.5.0.dmg',
            'sha256': 'abcd1234',
            'notes': 'Security patch',
            'mandatory': true,
          },
        };

    Dio dioFor(Map<String, dynamic> manifest) {
      return Dio()..httpClientAdapter = _MockManifestAdapter((_) => manifest);
    }

    test('accepts validly signed HTTPS manifest', () async {
      final payload = validPayload();
      final signed = {
        ...payload,
        'signature': _signManifest(payload),
      };

      final service = DesktopUpdateService(
        dio: dioFor(signed),
        publicKeyPem: _testPublicKeyPem,
        platformOverride: 'macos',
      );
      final info = await service.checkForUpdate(currentBuild: 100);
      expect(info, isNotNull);
      expect(info!.version, equals('3.5.0'));
      expect(info.build, equals(120));
    });

    test('rejects manifest with missing signature', () async {
      final service = DesktopUpdateService(
        dio: dioFor(validPayload()),
        publicKeyPem: _testPublicKeyPem,
        platformOverride: 'macos',
      );
      expect(await service.checkForUpdate(currentBuild: 100), isNull);
    });

    test('rejects tampered manifest (modified url/sha256/build)', () async {
      final payload = validPayload();
      final sig = _signManifest(payload);

      final tamperedUrl = {
        'macos': {
          ...(payload['macos'] as Map<String, dynamic>),
          'url': 'https://evil.attacker.example/trojan.dmg',
        },
        'signature': sig,
      };
      expect(
        await DesktopUpdateService(
          dio: dioFor(tamperedUrl),
          publicKeyPem: _testPublicKeyPem,
          platformOverride: 'macos',
        ).checkForUpdate(currentBuild: 100),
        isNull,
      );

      final tamperedSha = {
        'macos': {
          ...(payload['macos'] as Map<String, dynamic>),
          'sha256': '00000000',
        },
        'signature': sig,
      };
      expect(
        await DesktopUpdateService(
          dio: dioFor(tamperedSha),
          publicKeyPem: _testPublicKeyPem,
          platformOverride: 'macos',
        ).checkForUpdate(currentBuild: 100),
        isNull,
      );
    });

    test('rejects signed manifest with non-HTTPS download URL', () async {
      final payload = {
        'macos': {
          'version': '3.5.0',
          'build': 120,
          'url': 'http://insecure.example.com/dmx.dmg',
          'sha256': 'abcd',
          'notes': '',
          'mandatory': false,
        },
      };
      final signed = {
        ...payload,
        'signature': _signManifest(payload),
      };

      final service = DesktopUpdateService(
        dio: dioFor(signed),
        publicKeyPem: _testPublicKeyPem,
        platformOverride: 'macos',
      );
      expect(await service.checkForUpdate(currentBuild: 100), isNull);
    });
  });

  group('DesktopUpdateService Gate F: macOS DMG codesign & rollback', () {
    late Directory tempRoot;
    late Directory appsDir;
    late Directory mountedDir;
    late File dmgFile;

    setUp(() async {
      tempRoot = await Directory.systemTemp.createTemp('dmx_macos_upd_');
      appsDir = Directory(p.join(tempRoot.path, 'Applications'));
      mountedDir = Directory(p.join(tempRoot.path, 'Volumes', 'DMXUpdate'));
      await appsDir.create(recursive: true);
      await mountedDir.create(recursive: true);
      dmgFile = File(p.join(tempRoot.path, 'dmx.dmg'));
      await dmgFile.writeAsString('fake-dmg');
    });

    tearDown(() async {
      if (await tempRoot.exists()) {
        await tempRoot.delete(recursive: true);
      }
    });

    Future<void> createAppBundle(
      Directory parent,
      String name, {
      required String versionMarker,
      String bundleId = 'com.example.dmx',
    }) async {
      final contents = Directory(p.join(parent.path, name, 'Contents'));
      await contents.create(recursive: true);
      await File(p.join(contents.path, 'Info.plist')).writeAsString('''
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>$bundleId</string>
</dict></plist>
''');
      await File(p.join(contents.path, 'marker.txt'))
          .writeAsString(versionMarker);
    }

    String attachPlistFor(String mountPath) => '''
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
  <key>system-entities</key>
  <array><dict>
    <key>mount-point</key>
    <string>$mountPath</string>
  </dict></array>
</dict></plist>
''';

    test(
        'runs codesign --verify --deep --strict on mounted .app before ditto/swap and detaches on unsigned rejection',
        () async {
      await createAppBundle(appsDir, 'DMX.app', versionMarker: 'v1');
      await createAppBundle(mountedDir, 'DMX.app', versionMarker: 'v2-evil');

      final commands = <String>[];
      final service = DesktopUpdateService(
        macosApplicationsDir: appsDir.path,
        expectedMacosBundleId: 'com.example.dmx',
        platformOverride: 'macos',
        processRunner: (exe, args) async {
          commands.add('$exe ${args.join(' ')}');
          if (exe == 'hdiutil' && args.first == 'attach') {
            return ProcessResult(0, 0, attachPlistFor(mountedDir.path), '');
          }
          if (exe == 'codesign' && args.contains('--verify')) {
            return ProcessResult(0, 1, '', 'code object is not signed at all');
          }
          if (exe == 'hdiutil' && args.first == 'detach') {
            return ProcessResult(0, 0, '', '');
          }
          fail('Unexpected command after failed codesign: $exe $args');
        },
      );

      final ok = await service.installMacosUpdateForTesting(dmgFile.path);
      expect(ok, isFalse);
      expect(
        commands.any((c) => c.startsWith('codesign --verify --deep --strict')),
        isTrue,
      );
      expect(commands.any((c) => c.startsWith('ditto ')), isFalse);
      expect(
        commands.any((c) => c == 'hdiutil detach ${mountedDir.path}'),
        isTrue,
      );
      expect(
        await File(p.join(appsDir.path, 'DMX.app', 'Contents', 'marker.txt'))
            .readAsString(),
        equals('v1'),
      );
    });

    test(
        'rejects bundle ID / team ID mismatch on mounted .app and detaches DMG',
        () async {
      await createAppBundle(appsDir, 'DMX.app', versionMarker: 'v1');
      await createAppBundle(
        mountedDir,
        'DMX.app',
        versionMarker: 'v2-hijack',
        bundleId: 'com.attacker.hijack',
      );

      final commands = <String>[];
      final service = DesktopUpdateService(
        macosApplicationsDir: appsDir.path,
        expectedMacosBundleId: 'com.example.dmx',
        platformOverride: 'macos',
        processRunner: (exe, args) async {
          commands.add('$exe ${args.join(' ')}');
          if (exe == 'hdiutil' && args.first == 'attach') {
            return ProcessResult(0, 0, attachPlistFor(mountedDir.path), '');
          }
          if (exe == 'codesign' && args.contains('--verify')) {
            return ProcessResult(0, 0, '', '');
          }
          if (exe == 'codesign' && args.contains('-dv')) {
            return ProcessResult(
              0,
              0,
              '',
              'Identifier=com.attacker.hijack\nTeamIdentifier=EVIL1234',
            );
          }
          if (exe == 'hdiutil' && args.first == 'detach') {
            return ProcessResult(0, 0, '', '');
          }
          fail('Unexpected command on bundle mismatch: $exe $args');
        },
      );

      final ok = await service.installMacosUpdateForTesting(dmgFile.path);
      expect(ok, isFalse);
      expect(commands.any((c) => c.startsWith('ditto ')), isFalse);
      expect(
        commands.any((c) => c == 'hdiutil detach ${mountedDir.path}'),
        isTrue,
      );
      expect(
        await File(p.join(appsDir.path, 'DMX.app', 'Contents', 'marker.txt'))
            .readAsString(),
        equals('v1'),
      );
    });

    test('detaches DMG when no .app bundle exists in mounted volume', () async {
      final commands = <String>[];
      final service = DesktopUpdateService(
        macosApplicationsDir: appsDir.path,
        platformOverride: 'macos',
        processRunner: (exe, args) async {
          commands.add('$exe ${args.join(' ')}');
          if (exe == 'hdiutil' && args.first == 'attach') {
            return ProcessResult(0, 0, attachPlistFor(mountedDir.path), '');
          }
          if (exe == 'hdiutil' && args.first == 'detach') {
            return ProcessResult(0, 0, '', '');
          }
          return ProcessResult(0, 1, '', 'unexpected');
        },
      );

      expect(await service.installMacosUpdateForTesting(dmgFile.path), isFalse);
      expect(
        commands.any((c) => c == 'hdiutil detach ${mountedDir.path}'),
        isTrue,
      );
    });

    test(
        'rolls back previous .app when atomic swap fails and forces DMG detach',
        () async {
      await createAppBundle(appsDir, 'DMX.app', versionMarker: 'v1-stable');
      await createAppBundle(mountedDir, 'DMX.app', versionMarker: 'v2-new');

      final commands = <String>[];
      var renameCalls = 0;
      final service = DesktopUpdateService(
        macosApplicationsDir: appsDir.path,
        expectedMacosBundleId: 'com.example.dmx',
        platformOverride: 'macos',
        processRunner: (exe, args) async {
          commands.add('$exe ${args.join(' ')}');
          if (exe == 'hdiutil' && args.first == 'attach') {
            return ProcessResult(0, 0, attachPlistFor(mountedDir.path), '');
          }
          if (exe == 'codesign' && args.contains('--verify')) {
            return ProcessResult(0, 0, '', '');
          }
          if (exe == 'codesign' && args.contains('-dv')) {
            return ProcessResult(
              0,
              0,
              '',
              'Identifier=com.example.dmx\nTeamIdentifier=TEAM12345',
            );
          }
          if (exe == 'ditto') {
            await _copyDirectorySync(Directory(args[0]), Directory(args[1]));
            return ProcessResult(0, 0, '', '');
          }
          if (exe == 'hdiutil' &&
              args.first == 'detach' &&
              !args.contains('-force')) {
            // Simulate busy mount requiring -force fallback
            return ProcessResult(0, 1, '', 'resource busy');
          }
          if (exe == 'hdiutil' && args.contains('-force')) {
            return ProcessResult(0, 0, '', '');
          }
          return ProcessResult(0, 1, '', 'unexpected');
        },
        renameDir: (dir, newPath) async {
          renameCalls++;
          // First rename moves active DMX.app -> DMX.app.old.
          // Second rename (staging -> DMX.app) fails!
          if (renameCalls == 2) {
            throw const FileSystemException('Simulated atomic swap failure');
          }
          await dir.rename(newPath);
        },
      );

      final ok = await service.installMacosUpdateForTesting(dmgFile.path);
      expect(ok, isFalse);

      // Original v1-stable app must be restored via rollback!
      expect(
        await File(p.join(appsDir.path, 'DMX.app', 'Contents', 'marker.txt'))
            .readAsString(),
        equals('v1-stable'),
      );
      // Staging and backup directories must be cleaned up.
      expect(await Directory(p.join(appsDir.path, 'DMX.app.new')).exists(),
          isFalse);
      expect(await Directory(p.join(appsDir.path, 'DMX.app.old')).exists(),
          isFalse);
      // Both detach and detach -force must have been attempted.
      expect(
        commands.any((c) => c == 'hdiutil detach ${mountedDir.path}'),
        isTrue,
      );
      expect(
        commands.any((c) => c == 'hdiutil detach -force ${mountedDir.path}'),
        isTrue,
      );
    });

    test('succeeds on valid signed matching bundle and detaches DMG', () async {
      await createAppBundle(appsDir, 'DMX.app', versionMarker: 'v1');
      await createAppBundle(mountedDir, 'DMX.app', versionMarker: 'v2');

      final commands = <String>[];
      final service = DesktopUpdateService(
        macosApplicationsDir: appsDir.path,
        expectedMacosBundleId: 'com.example.dmx',
        platformOverride: 'macos',
        processRunner: (exe, args) async {
          commands.add('$exe ${args.join(' ')}');
          if (exe == 'hdiutil' && args.first == 'attach') {
            return ProcessResult(0, 0, attachPlistFor(mountedDir.path), '');
          }
          if (exe == 'codesign' && args.contains('--verify')) {
            return ProcessResult(0, 0, '', '');
          }
          if (exe == 'codesign' && args.contains('-dv')) {
            return ProcessResult(
              0,
              0,
              '',
              'Identifier=com.example.dmx\nTeamIdentifier=TEAM12345',
            );
          }
          if (exe == 'ditto') {
            await _copyDirectorySync(Directory(args[0]), Directory(args[1]));
            return ProcessResult(0, 0, '', '');
          }
          if (exe == 'hdiutil' && args.first == 'detach') {
            return ProcessResult(0, 0, '', '');
          }
          return ProcessResult(0, 1, '', 'unexpected');
        },
      );

      final ok = await service.installMacosUpdateForTesting(dmgFile.path);
      expect(ok, isTrue);
      expect(
        await File(p.join(appsDir.path, 'DMX.app', 'Contents', 'marker.txt'))
            .readAsString(),
        equals('v2'),
      );
      expect(await dmgFile.exists(), isFalse);
      expect(
        commands.any((c) => c == 'hdiutil detach ${mountedDir.path}'),
        isTrue,
      );
      // Verify codesign ran BEFORE ditto
      final codesignIdx = commands
          .indexWhere((c) => c.startsWith('codesign --verify --deep --strict'));
      final dittoIdx = commands.indexWhere((c) => c.startsWith('ditto '));
      expect(codesignIdx, greaterThan(-1));
      expect(dittoIdx, greaterThan(codesignIdx));
    });
  });
}
