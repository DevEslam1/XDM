import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:dmx/core/services/logging_service.dart';
import 'package:dmx/core/services/update_service.dart';
import 'package:encrypt/encrypt.dart' as encrypt_lib;
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:logging/logging.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:pointycastle/asymmetric/api.dart' show RSAPublicKey;

class DesktopUpdateInfo {
  final String version;
  final int build;
  final String downloadUrl;
  final String sha256;
  final String releaseNotes;
  final bool mandatory;

  const DesktopUpdateInfo({
    required this.version,
    required this.build,
    required this.downloadUrl,
    required this.sha256,
    required this.releaseNotes,
    required this.mandatory,
  });

  factory DesktopUpdateInfo.fromJson(Map<String, dynamic> json) {
    return DesktopUpdateInfo(
      version: json['version'] as String? ?? '1.0.0',
      build: json['build'] as int? ?? 1,
      downloadUrl: json['url'] as String? ?? '',
      sha256: json['sha256'] as String? ?? '',
      releaseNotes: json['notes'] as String? ?? '',
      mandatory: json['mandatory'] as bool? ?? false,
    );
  }
}

typedef DesktopProcessRunner = Future<ProcessResult> Function(
  String executable,
  List<String> arguments,
);
typedef DirectoryRenameFn = Future<void> Function(
  Directory dir,
  String newPath,
);

class DesktopUpdateService {
  static final _log = Logger('DesktopUpdateService');
  static const _manifestUrl =
      'https://raw.githubusercontent.com/DevEslam1/XDM/main/updates/desktop_manifest.json';
  static const _mirrorUrl =
      'https://cdn.jsdelivr.net/gh/DevEslam1/XDM@main/updates/desktop_manifest.json';

  static Future<void> _defaultRenameDir(Directory dir, String newPath) =>
      dir.rename(newPath);

  final Dio? _dioOverride;
  final DesktopProcessRunner _processRunner;
  final DirectoryRenameFn _renameDir;
  final String _macosApplicationsDir;
  final String? _expectedMacosBundleId;
  final String? _publicKeyPemOverride;
  final String? _platformOverride;

  DesktopUpdateService({
    Dio? dio,
    DesktopProcessRunner? processRunner,
    DirectoryRenameFn? renameDir,
    String macosApplicationsDir = '/Applications',
    String? expectedMacosBundleId,
    String? publicKeyPem,
    @visibleForTesting String? platformOverride,
  })  : _dioOverride = dio,
        _processRunner = processRunner ?? Process.run,
        _renameDir = renameDir ?? _defaultRenameDir,
        _macosApplicationsDir = macosApplicationsDir,
        _expectedMacosBundleId = expectedMacosBundleId,
        _publicKeyPemOverride = publicKeyPem,
        _platformOverride = platformOverride;

  bool get _isWindows => _platformOverride != null
      ? _platformOverride == 'windows'
      : Platform.isWindows;
  bool get _isMacOS => _platformOverride != null
      ? _platformOverride == 'macos'
      : Platform.isMacOS;
  bool get _isLinux => _platformOverride != null
      ? _platformOverride == 'linux'
      : Platform.isLinux;

  /// Verifies the RSA-SHA256 `signature` field on [manifest] against
  /// canonical JSON (all keys except `signature`) before trusting update URLs
  /// or hashes (FIX P1 #18).
  @visibleForTesting
  Future<bool> verifyManifestSignature(Map<String, dynamic> manifest) async {
    final signature = manifest['signature'] as String?;
    if (signature == null || signature.trim().isEmpty) {
      _log.severe('Desktop update manifest missing signature; rejecting.');
      return false;
    }

    final canonicalMap = Map<String, dynamic>.from(manifest)
      ..remove('signature');
    final canonical = UpdateService.canonicalizeJson(canonicalMap);

    final overrideKey = _publicKeyPemOverride;
    if (overrideKey != null && overrideKey.trim().isNotEmpty) {
      try {
        final parser = encrypt_lib.RSAKeyParser();
        final publicKey = parser.parse(overrideKey) as RSAPublicKey;
        final signer = encrypt_lib.Signer(
          encrypt_lib.RSASigner(
            encrypt_lib.RSASignDigest.SHA256,
            publicKey: publicKey,
          ),
        );
        return signer.verify64(canonical, signature.trim());
      } catch (e) {
        _log.severe('Desktop manifest signature verification error: $e');
        return false;
      }
    }

    await UpdateService.loadPublicKey();
    return UpdateService.verifyManifestSignature(canonical, signature.trim());
  }

  Future<DesktopUpdateInfo?> checkForUpdate({int? currentBuild}) async {
    try {
      final manifest = await _fetchManifest();
      if (manifest == null) return null;

      if (!await verifyManifestSignature(manifest)) {
        _log.severe('Desktop update manifest signature invalid or tampered.');
        return null;
      }

      final platformKey = _currentPlatform();
      final platformData = manifest[platformKey] as Map<String, dynamic>?;
      if (platformData == null) return null;

      final info = DesktopUpdateInfo.fromJson(platformData);
      final parsedUrl = Uri.tryParse(info.downloadUrl);
      if (parsedUrl == null || parsedUrl.scheme.toLowerCase() != 'https') {
        _log.severe(
            'Rejected non-HTTPS desktop update URL: ${info.downloadUrl}');
        return null;
      }
      final current = currentBuild ?? 1;

      if (info.build > current) {
        return info;
      }
      return null;
    } catch (e) {
      _log.warning('Desktop update check failed', e);
      return null;
    }
  }

  Future<Map<String, dynamic>?> _fetchManifest() async {
    final dio = _dioOverride ??
        Dio(BaseOptions(connectTimeout: const Duration(seconds: 5)));
    try {
      final response = await dio.get(_manifestUrl);
      if (response.data is Map<String, dynamic>) {
        return response.data as Map<String, dynamic>;
      } else if (response.data is String) {
        return jsonDecode(response.data as String) as Map<String, dynamic>;
      }
    } catch (e) {
      _log.info(
        '[DesktopUpdateService] primary manifest fetch failed, falling back to mirror: $e',
      );
      try {
        final response = await dio.get(_mirrorUrl);
        if (response.data is Map<String, dynamic>) {
          return response.data as Map<String, dynamic>;
        } else if (response.data is String) {
          return jsonDecode(response.data as String) as Map<String, dynamic>;
        }
      } catch (e) {
        _log.severe(
            'Failed to fetch update manifest from both primary and mirror URLs',
            e);
      }
    }
    return null;
  }

  Future<bool> downloadAndApply(
    DesktopUpdateInfo info, {
    void Function(double progress)? onProgress,
  }) async {
    try {
      final tempDir = await getTemporaryDirectory();
      final fileName = p.basename(Uri.parse(info.downloadUrl).path);
      final downloadPath = p.join(tempDir.path, fileName);

      final dio = _dioOverride ?? Dio();
      await dio.download(
        info.downloadUrl,
        downloadPath,
        onReceiveProgress: (received, total) {
          if (total > 0 && onProgress != null) {
            onProgress(received / total);
          }
        },
      );

      if (info.sha256.isNotEmpty) {
        final valid = await _verifySha256(downloadPath, info.sha256);
        if (!valid) {
          _log.severe('SHA-256 mismatch for desktop update file');
          try {
            await File(downloadPath).delete();
          } catch (e, st) {
            LoggingService.logger('DesktopUpdateService')
                .warning('Operation failed', e, st);
          }
          return false;
        }
      }

      final sigValid = await _verifyCodeSignature(downloadPath);
      if (!sigValid) {
        _log.severe(
          'Code signature verification failed for desktop update file',
        );
        try {
          await File(downloadPath).delete();
        } catch (e, st) {
          LoggingService.logger('DesktopUpdateService')
              .warning('Operation failed', e, st);
        }
        return false;
      }

      if (_isWindows) {
        final result = await _processRunner(downloadPath, ['/S']);
        return result.exitCode == 0;
      } else if (_isMacOS) {
        return await _installMacosUpdate(downloadPath);
      } else if (_isLinux) {
        await _processRunner('chmod', ['+x', downloadPath]);
        final targetDir = '${Platform.environment['HOME']}/.local/bin';
        await _processRunner('mkdir', ['-p', targetDir]);
        final result =
            await _processRunner('mv', [downloadPath, '$targetDir/dmx']);
        return result.exitCode == 0;
      }
      return false;
    } catch (e) {
      _log.severe('Desktop update download or install failed', e);
      return false;
    }
  }

  /// Mounts the DMG, verifies `codesign --verify --deep --strict` and bundle
  /// identity on the mounted `.app` BEFORE staging/swapping, copies via `ditto`,
  /// performs an atomic swap with rollback, and detaches the DMG on ALL paths.
  @visibleForTesting
  Future<bool> installMacosUpdateForTesting(String dmgPath) =>
      _installMacosUpdate(dmgPath);

  Future<bool> _installMacosUpdate(String dmgPath) async {
    String? mountPoint;
    try {
      final mountResult = await _processRunner(
        'hdiutil',
        ['attach', '-nobrowse', '-plist', dmgPath],
      );
      if (mountResult.exitCode != 0) {
        _log.severe('Failed to mount DMG: ${mountResult.stderr}');
        return false;
      }

      // Parse mount point from plist XML output.
      final stdout = mountResult.stdout.toString();
      final keyedMountMatch = RegExp(
        r'<key>mount-point</key>\s*<string>([^<]+)</string>',
      ).firstMatch(stdout);
      final volumeMatches =
          RegExp(r'<string>(/Volumes/[^<]+)</string>').allMatches(stdout);
      if (keyedMountMatch != null) {
        mountPoint = keyedMountMatch.group(1);
      } else if (volumeMatches.isNotEmpty) {
        mountPoint = volumeMatches.last.group(1);
      }
      if (mountPoint == null || mountPoint.isEmpty) {
        _log.severe('Could not parse mount point from hdiutil output');
        return false;
      }

      // Find .app bundle inside the mounted volume.
      final entities = Directory(mountPoint).listSync();
      Directory? appBundle;
      for (final entity in entities) {
        if (entity is Directory && entity.path.endsWith('.app')) {
          appBundle = entity;
          break;
        }
      }
      if (appBundle == null) {
        _log.severe('No .app bundle found inside mounted DMG');
        return false;
      }

      final appName = p.basename(appBundle.path);
      if (appName.contains('..') ||
          appName.contains('/') ||
          appName.contains('\\')) {
        _log.severe('Rejected unsafe .app bundle name: $appName');
        return false;
      }

      final targetPath = p.join(_macosApplicationsDir, appName);
      final stagingPath = p.join(_macosApplicationsDir, '$appName.new');

      // FIX P1 #18: Verify codesign --verify --deep --strict and bundle
      // identity on the mounted .app BEFORE staging or atomic swap.
      final verifyResult = await _processRunner(
        'codesign',
        ['--verify', '--deep', '--strict', appBundle.path],
      );
      if (verifyResult.exitCode != 0) {
        _log.severe(
          'Mounted .app failed codesign --verify --deep --strict: ${verifyResult.stderr}',
        );
        return false;
      }

      final identityValid = await _verifyMacosBundleIdentity(
        appBundle.path,
        existingTargetPath: targetPath,
      );
      if (!identityValid) {
        _log.severe('Mounted .app bundle identity/team mismatch; rejecting.');
        return false;
      }

      // Remove leftover staging dir if any
      final stagingDir = Directory(stagingPath);
      if (await stagingDir.exists()) {
        await stagingDir.delete(recursive: true);
      }

      // Use ditto to copy to staging path first — preserves resource forks,
      // extended attributes, and HFS metadata without touching active app.
      final copyResult =
          await _processRunner('ditto', [appBundle.path, stagingPath]);
      if (copyResult.exitCode != 0) {
        _log.severe('Failed to copy app bundle: ${copyResult.stderr}');
        if (await stagingDir.exists()) {
          await stagingDir.delete(recursive: true);
        }
        return false;
      }

      // Atomic swap with rollback: backup current version, move staging to target,
      // and delete backup only on success.
      final oldApp = Directory(targetPath);
      final backupPath = p.join(_macosApplicationsDir, '$appName.old');
      final backupDir = Directory(backupPath);
      if (await backupDir.exists()) {
        await backupDir.delete(recursive: true);
      }
      if (await oldApp.exists()) {
        await _renameDir(oldApp, backupPath);
      }
      try {
        await _renameDir(stagingDir, targetPath);
        if (await backupDir.exists()) {
          await backupDir.delete(recursive: true);
        }
      } catch (e) {
        _log.severe('Failed to rename staging to target, rolling back: $e');
        if (await backupDir.exists() && !await oldApp.exists()) {
          await _renameDir(backupDir, targetPath);
        }
        if (await stagingDir.exists()) {
          try {
            await stagingDir.delete(recursive: true);
          } catch (_) {}
        }
        return false;
      }

      // Clean up the downloaded DMG.
      try {
        await File(dmgPath).delete();
      } catch (e, st) {
        LoggingService.logger('DesktopUpdateService')
            .warning('Operation failed', e, st);
      }

      return true;
    } catch (e) {
      _log.severe('macOS update installation failed', e);
      return false;
    } finally {
      // Always detach the mounted volume, even on failure.
      if (mountPoint != null && mountPoint.isNotEmpty) {
        try {
          final detach =
              await _processRunner('hdiutil', ['detach', mountPoint]);
          if (detach.exitCode != 0) {
            await _processRunner('hdiutil', ['detach', '-force', mountPoint]);
          }
        } catch (e) {
          _log.warning('Failed to detach DMG volume: $e');
        }
      }
    }
  }

  Future<bool> _verifyMacosBundleIdentity(
    String mountedAppPath, {
    required String existingTargetPath,
  }) async {
    final infoResult = await _processRunner(
      'codesign',
      ['-dv', '--verbose=2', mountedAppPath],
    );
    if (infoResult.exitCode != 0) {
      _log.severe(
        'Failed to inspect mounted .app signature metadata: ${infoResult.stderr}',
      );
      return false;
    }
    final meta = _parseCodesignMetadata(
      '${infoResult.stderr}\n${infoResult.stdout}',
    );
    final mountedIdentifier = meta.identifier;
    if (mountedIdentifier == null || mountedIdentifier.isEmpty) {
      _log.severe('Mounted .app lacks codesign Identifier');
      return false;
    }

    // If Info.plist is present, its CFBundleIdentifier must match codesign Identifier.
    final plistBundleId = await _readPlistBundleId(mountedAppPath);
    if (plistBundleId != null && plistBundleId != mountedIdentifier) {
      _log.severe(
        'Mounted .app CFBundleIdentifier ($plistBundleId) != codesign Identifier ($mountedIdentifier)',
      );
      return false;
    }

    if (_expectedMacosBundleId != null &&
        _expectedMacosBundleId!.isNotEmpty &&
        mountedIdentifier != _expectedMacosBundleId) {
      _log.severe(
        'Mounted .app Identifier ($mountedIdentifier) != expected ($_expectedMacosBundleId)',
      );
      return false;
    }

    // If an installed app already exists at targetPath, verify bundle & team match.
    if (await Directory(existingTargetPath).exists()) {
      final existingInfo = await _processRunner(
        'codesign',
        ['-dv', '--verbose=2', existingTargetPath],
      );
      if (existingInfo.exitCode == 0) {
        final existingMeta = _parseCodesignMetadata(
          '${existingInfo.stderr}\n${existingInfo.stdout}',
        );
        if (existingMeta.identifier != null &&
            existingMeta.identifier!.isNotEmpty &&
            existingMeta.identifier != mountedIdentifier) {
          _log.severe(
            'Mounted .app Identifier ($mountedIdentifier) != installed (${existingMeta.identifier})',
          );
          return false;
        }
        if (existingMeta.teamId != null &&
            existingMeta.teamId!.isNotEmpty &&
            existingMeta.teamId != 'not set' &&
            existingMeta.teamId != meta.teamId) {
          _log.severe(
            'Mounted .app TeamIdentifier (${meta.teamId}) != installed (${existingMeta.teamId})',
          );
          return false;
        }
      }
    }
    return true;
  }

  static ({String? identifier, String? teamId}) _parseCodesignMetadata(
      String output) {
    final idMatch =
        RegExp(r'^Identifier=(.+)$', multiLine: true).firstMatch(output);
    final teamMatch =
        RegExp(r'^TeamIdentifier=(.+)$', multiLine: true).firstMatch(output);
    return (
      identifier: idMatch?.group(1)?.trim(),
      teamId: teamMatch?.group(1)?.trim(),
    );
  }

  static Future<String?> _readPlistBundleId(String appBundlePath) async {
    final plistFile = File(p.join(appBundlePath, 'Contents', 'Info.plist'));
    if (!await plistFile.exists()) return null;
    try {
      final content = await plistFile.readAsString();
      final match = RegExp(
        r'<key>CFBundleIdentifier</key>\s*<string>([^<]+)</string>',
      ).firstMatch(content);
      return match?.group(1)?.trim();
    } catch (_) {
      return null;
    }
  }

  Future<bool> _verifyCodeSignature(String filePath) async {
    try {
      if (_isWindows) {
        final result = await _processRunner('powershell', [
          '-Command',
          '(Get-AuthenticodeSignature "$filePath").Status',
        ]);
        return result.stdout.toString().trim() == 'Valid';
      } else if (_isMacOS) {
        final result = await _processRunner('codesign', [
          '--verify',
          '--deep',
          '--strict',
          filePath,
        ]);
        return result.exitCode == 0;
      } else if (_isLinux) {
        final sigFile = '$filePath.sig';
        if (!await File(sigFile).exists()) {
          _log.severe(
              '[DesktopUpdateService] Linux update signature file missing ($sigFile) — rejecting unsigned update package');
          return false;
        }
        try {
          final gpgCheck = await _processRunner('which', ['gpg']);
          if (gpgCheck.exitCode != 0) {
            _log.severe(
                '[DesktopUpdateService] GPG binary missing on Linux system — cannot verify update signature');
            return false;
          }
          final result = await _processRunner('gpg', [
            '--verify',
            sigFile,
            filePath,
          ]);
          if (result.exitCode != 0) {
            _log.severe(
                '[DesktopUpdateService] GPG signature verification failed: ${result.stderr}');
            return false;
          }
          return true;
        } catch (e) {
          _log.severe(
              '[DesktopUpdateService] Failed to execute gpg verification on Linux: $e');
          return false;
        }
      }
    } catch (e) {
      _log.warning('Code signature verification failed: $e');
    }
    return false;
  }

  /// Streaming SHA-256 verification — reads the file in 1MB chunks instead
  /// of loading the entire file into memory. Prevents OOM on large update
  /// files (e.g., 500MB+ desktop installers).
  Future<bool> _verifySha256(String filePath, String expectedSha256) async {
    try {
      Digest? digest;
      final innerSink = ChunkedConversionSink<Digest>.withCallback((results) {
        digest = results.single;
      });
      final sink = sha256.startChunkedConversion(innerSink);
      final file = File(filePath);
      final raf = await file.open(mode: FileMode.read);
      try {
        const bufferSize = 1024 * 1024; // 1MB chunks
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
        throw StateError('SHA-256 computation produced no digest');
      }
      final actual = digest!.toString();
      return actual.toLowerCase() == expectedSha256.toLowerCase();
    } catch (e) {
      _log.warning('SHA-256 verification failed', e);
      return false;
    }
  }

  String _currentPlatform() {
    if (_isWindows) return 'windows';
    if (_isMacOS) return 'macos';
    if (_isLinux) return 'linux';
    return 'unknown';
  }
}
