import 'dart:convert';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;
import 'package:dmx/core/services/domain_rule_store.dart';
import 'package:dmx/core/services/rss/rss_feed_service.dart';
import 'package:dmx/core/services/speed_profile_scheduler.dart';
import 'package:dmx/core/utils/crypto_utils.dart';
import 'package:dmx/features/downloads/models/download_task.dart';
import 'package:pointycastle/export.dart' as pc;
import 'package:shared_preferences/shared_preferences.dart';

class BackupRestoreException implements Exception {
  final String message;
  const BackupRestoreException(this.message);

  @override
  String toString() => 'BackupRestoreException: $message';
}

/// Decoded contents of a verified XDM backup archive.
class BackupPayload {
  final int schemaVersion;
  final DateTime createdAt;
  final Map<String, dynamic> settings;
  final Map<String, dynamic> domainRules;
  final Map<String, dynamic> siteSettings;
  final List<SpeedProfile> speedProfiles;
  final List<RssAutoDownloadRule> rssRules;
  final List<DownloadTask> tasks;

  const BackupPayload({
    required this.schemaVersion,
    required this.createdAt,
    this.settings = const {},
    this.domainRules = const {},
    this.siteSettings = const {},
    this.speedProfiles = const [],
    this.rssRules = const [],
    this.tasks = const [],
  });
}

/// Exports and restores app settings, domain rules, site settings, speed
/// profiles, RSS rules, and download task queues as either:
/// - Integrity-checked JSON (`schemaVersion = 1` + SHA-256 digest), or
/// - Passphrase-encrypted JSON using PBKDF2-HMAC-SHA256 + AES-256-GCM.
///
/// Security:
/// - Sensitive keys (passwords, tokens, secrets) are stripped automatically
///   from unencrypted backups.
/// - Active/downloading/queued tasks are normalized to [DownloadStatus.paused]
///   on restore so imported queues do not auto-start unexpectedly.
class BackupRestoreService {
  static const int currentSchemaVersion = 1;
  static const int _pbkdf2Iterations = 100000;
  static const int _saltLength = 16;
  static const int _ivLength = 12;
  static const int _keyLength = 32;
  static const int _gcmTagBits = 128;

  static const List<String> _secretKeySubstrings = [
    'password',
    'secret',
    'token',
    'apikey',
    'api_key',
    'private_key',
    'credential',
  ];

  static const Set<String> _protectedInternalKeys = {
    'dmx_notification_nonce',
    'hive_migration_complete',
    'dmx_opaque_handle_map',
  };

  /// Returns `true` if a `SharedPreferences` key likely stores a secret.
  static bool isSecretKey(String key) {
    final lower = key.toLowerCase();
    return _secretKeySubstrings.any(lower.contains);
  }

  /// Returns `true` if a `SharedPreferences` key is an internal security or
  /// migration key that must never be overwritten by a backup restore.
  static bool isProtectedRestoreKey(String key) {
    final lower = key.toLowerCase();
    if (_protectedInternalKeys.contains(lower)) return true;
    return lower.contains('nonce') || lower.contains('migration_complete');
  }

  static Map<String, dynamic> _sanitizeTaskMap(
    Map<String, dynamic> map, {
    required bool encrypted,
  }) {
    if (encrypted) return map;
    final sanitized = Map<String, dynamic>.from(map);
    sanitized.remove('authPassword');
    sanitized.remove('customHeaders');
    sanitized.remove('cookies');
    sanitized.remove('oauthToken');
    sanitized.remove('proxyPassword');
    return sanitized;
  }

  /// Exports a JSON backup string. If [passphrase] is non-empty, encrypts the
  /// payload with PBKDF2-HMAC-SHA256 + AES-256-GCM.
  Future<String> exportBackup({
    List<DownloadTask> tasks = const [],
    Map<String, dynamic> siteSettings = const {},
    String? passphrase,
    bool includeSettings = true,
  }) async {
    final encrypted = passphrase != null && passphrase.isNotEmpty;

    final settingsMap = <String, dynamic>{};
    if (includeSettings) {
      final prefs = await SharedPreferences.getInstance();
      for (final key in prefs.getKeys()) {
        if (!encrypted && isSecretKey(key)) continue;
        final val = prefs.get(key);
        if (val is bool ||
            val is int ||
            val is double ||
            val is String ||
            val is List<String>) {
          settingsMap[key] = val;
        }
      }
    }

    final domainRules = await DomainRuleStore().exportAll();
    final speedProfiles = await SpeedProfileScheduler().loadProfiles();
    final rssRules = await RssFeedService().loadRules();

    final innerPayload = <String, dynamic>{
      'schemaVersion': currentSchemaVersion,
      'createdAt': DateTime.now().toUtc().toIso8601String(),
      'settings': settingsMap,
      'domainRules': domainRules,
      'siteSettings': siteSettings,
      'speedProfiles': speedProfiles.map((p) => p.toJson()).toList(),
      'rssRules': rssRules.map((r) => r.toJson()).toList(),
      'tasks': tasks
          .map((t) => _sanitizeTaskMap(t.toMap(), encrypted: encrypted))
          .toList(),
    };

    final canonicalJson = jsonEncode(innerPayload);

    if (!encrypted) {
      final digest =
          crypto.sha256.convert(utf8.encode(canonicalJson)).toString();
      return jsonEncode({
        'format': 'dmx_backup',
        'schemaVersion': currentSchemaVersion,
        'encrypted': false,
        'sha256': digest,
        'payload': innerPayload,
      });
    }

    final rng = Random.secure();
    final salt = Uint8List.fromList(
      List<int>.generate(_saltLength, (_) => rng.nextInt(256)),
    );
    final iv = Uint8List.fromList(
      List<int>.generate(_ivLength, (_) => rng.nextInt(256)),
    );
    final plaintext = Uint8List.fromList(utf8.encode(canonicalJson));
    final ciphertext = await Isolate.run(() {
      final key = _deriveKey(passphrase, salt, _pbkdf2Iterations);
      return _aesGcmEncrypt(key, iv, plaintext);
    });

    return jsonEncode({
      'format': 'dmx_backup',
      'schemaVersion': currentSchemaVersion,
      'encrypted': true,
      'kdf': 'pbkdf2-hmac-sha256',
      'iterations': _pbkdf2Iterations,
      'cipher': 'aes-256-gcm',
      'salt': base64Encode(salt),
      'iv': base64Encode(iv),
      'ciphertext': base64Encode(ciphertext),
    });
  }

  /// Async version of [parseBackup] that runs PBKDF2 + AES-256-GCM decryption
  /// on a background isolate so the UI never freezes.
  Future<BackupPayload> parseBackupAsync(
    String rawJson, {
    String? passphrase,
  }) =>
      Isolate.run(() => parseBackup(rawJson, passphrase: passphrase));

  /// Parses, verifies (and decrypts if encrypted) a backup JSON string.
  ///
  /// Throws [BackupRestoreException] on malformed input, unsupported schema
  /// version, checksum mismatch, missing/wrong passphrase, or tampered data.
  BackupPayload parseBackup(String rawJson, {String? passphrase}) {
    final dynamic decoded;
    try {
      decoded = jsonDecode(rawJson);
    } catch (e) {
      throw BackupRestoreException('Invalid backup JSON: $e');
    }
    if (decoded is! Map<String, dynamic> || decoded['format'] != 'dmx_backup') {
      throw const BackupRestoreException('Unrecognized backup file format');
    }

    final version = (decoded['schemaVersion'] as num?)?.toInt() ?? 0;
    if (version < 1 || version > currentSchemaVersion) {
      throw BackupRestoreException('Unsupported backup schema version: $version');
    }

    final isEncrypted = decoded['encrypted'] == true;
    Map<String, dynamic> inner;

    if (!isEncrypted) {
      final payload = decoded['payload'];
      if (payload is! Map<String, dynamic>) {
        throw const BackupRestoreException('Missing backup payload');
      }
      final expectedHash = decoded['sha256'] as String? ?? '';
      final computedHash =
          crypto.sha256.convert(utf8.encode(jsonEncode(payload))).toString();
      if (expectedHash.isEmpty ||
          !timingSafeEqual(expectedHash, computedHash)) {
        throw const BackupRestoreException(
          'Backup integrity check failed (SHA-256 mismatch)',
        );
      }
      inner = payload;
    } else {
      if (passphrase == null || passphrase.isEmpty) {
        throw const BackupRestoreException(
          'Passphrase required to decrypt backup',
        );
      }
      try {
        final iterations =
            (decoded['iterations'] as num?)?.toInt() ?? _pbkdf2Iterations;
        if (iterations < 100000 || iterations > 1000000) {
          throw const BackupRestoreException(
            'Invalid PBKDF2 iteration count in backup file',
          );
        }
        final salt = base64Decode(decoded['salt'] as String);
        final iv = base64Decode(decoded['iv'] as String);
        if (salt.length != 16 || iv.length != 12) {
          throw const BackupRestoreException(
            'Invalid encryption metadata (salt/iv length) in backup file',
          );
        }
        final ciphertext = base64Decode(decoded['ciphertext'] as String);
        final key = _deriveKey(passphrase, salt, iterations);
        final plaintext = _aesGcmDecrypt(key, iv, ciphertext);
        inner = jsonDecode(utf8.decode(plaintext)) as Map<String, dynamic>;
      } catch (e) {
        throw BackupRestoreException(
          'Failed to decrypt backup (wrong passphrase or corrupted data): $e',
        );
      }
    }

    final createdAt = DateTime.tryParse(inner['createdAt'] as String? ?? '') ??
        DateTime.now().toUtc();

    final settings = inner['settings'] is Map
        ? Map<String, dynamic>.from(inner['settings'] as Map)
        : <String, dynamic>{};
    final domainRules = inner['domainRules'] is Map
        ? Map<String, dynamic>.from(inner['domainRules'] as Map)
        : <String, dynamic>{};
    final siteSettings = inner['siteSettings'] is Map
        ? Map<String, dynamic>.from(inner['siteSettings'] as Map)
        : <String, dynamic>{};

    final speedProfiles = (inner['speedProfiles'] as List? ?? const [])
        .whereType<Map>()
        .map((e) => SpeedProfile.fromJson(Map<String, dynamic>.from(e)))
        .toList();

    final rssRules = (inner['rssRules'] as List? ?? const [])
        .whereType<Map>()
        .map((e) => RssAutoDownloadRule.fromJson(Map<String, dynamic>.from(e)))
        .toList();

    final tasks = (inner['tasks'] as List? ?? const [])
        .whereType<Map>()
        .map((e) {
          final task = DownloadTask.fromMap(Map<String, dynamic>.from(e));
          // Normalize active/in-flight statuses to paused so restored tasks
          // never auto-start unexpectedly.
          if (task.status == DownloadStatus.downloading ||
              task.status == DownloadStatus.queued ||
              task.status == DownloadStatus.merging) {
            return task.copyWith(status: DownloadStatus.paused);
          }
          return task;
        })
        .toList();

    return BackupPayload(
      schemaVersion: version,
      createdAt: createdAt,
      settings: settings,
      domainRules: domainRules,
      siteSettings: siteSettings,
      speedProfiles: speedProfiles,
      rssRules: rssRules,
      tasks: tasks,
    );
  }

  /// Restores settings, domain rules, speed profiles, and RSS rules from
  /// [payload] into persistent storage. Returns the normalized [BackupPayload]
  /// so callers can import [BackupPayload.tasks] and [BackupPayload.siteSettings].
  Future<BackupPayload> applyBackup(
    BackupPayload payload, {
    bool restoreSettings = true,
  }) async {
    if (restoreSettings && payload.settings.isNotEmpty) {
      final prefs = await SharedPreferences.getInstance();
      for (final entry in payload.settings.entries) {
        if (isProtectedRestoreKey(entry.key)) continue;
        final v = entry.value;
        if (v is bool) {
          await prefs.setBool(entry.key, v);
        } else if (v is int) {
          await prefs.setInt(entry.key, v);
        } else if (v is double) {
          await prefs.setDouble(entry.key, v);
        } else if (v is String) {
          await prefs.setString(entry.key, v);
        } else if (v is List) {
          await prefs.setStringList(
            entry.key,
            v.map((e) => e.toString()).toList(),
          );
        }
      }
    }

    if (payload.domainRules.isNotEmpty) {
      await DomainRuleStore().importAll(
        payload.domainRules,
        replaceExisting: true,
      );
      DomainRuleStore.invalidateCache();
    }

    if (payload.speedProfiles.isNotEmpty) {
      await SpeedProfileScheduler().saveProfiles(payload.speedProfiles);
    }

    if (payload.rssRules.isNotEmpty) {
      await RssFeedService().saveRules(payload.rssRules);
    }

    return payload;
  }

  static Uint8List _deriveKey(
    String passphrase,
    Uint8List salt,
    int iterations,
  ) {
    final derivator = pc.PBKDF2KeyDerivator(pc.HMac(pc.SHA256Digest(), 64));
    derivator.init(pc.Pbkdf2Parameters(salt, iterations, _keyLength));
    return derivator.process(Uint8List.fromList(utf8.encode(passphrase)));
  }

  static Uint8List _aesGcmEncrypt(
    Uint8List key,
    Uint8List iv,
    Uint8List plaintext,
  ) {
    final cipher = pc.GCMBlockCipher(pc.AESEngine())
      ..init(
        true,
        pc.AEADParameters(
          pc.KeyParameter(key),
          _gcmTagBits,
          iv,
          Uint8List(0),
        ),
      );
    return cipher.process(plaintext);
  }

  static Uint8List _aesGcmDecrypt(
    Uint8List key,
    Uint8List iv,
    Uint8List ciphertext,
  ) {
    final cipher = pc.GCMBlockCipher(pc.AESEngine())
      ..init(
        false,
        pc.AEADParameters(
          pc.KeyParameter(key),
          _gcmTagBits,
          iv,
          Uint8List(0),
        ),
      );
    return cipher.process(ciphertext);
  }
}
