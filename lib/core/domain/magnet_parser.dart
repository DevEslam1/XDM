import '../services/logging_service.dart';

/// Immutable domain representation of a parsed BitTorrent magnet URI.
class ParsedMagnet {
  final String rawUrl;
  final bool isMagnetScheme;
  final String? infoHashV1;
  final String? infoHashV2;
  final String? fallbackInfoHash;
  final String? name;
  final List<String> trackers;
  final List<String> webSeeds;
  final bool hasXt;

  const ParsedMagnet({
    required this.rawUrl,
    required this.isMagnetScheme,
    this.infoHashV1,
    this.infoHashV2,
    this.fallbackInfoHash,
    this.name,
    this.trackers = const [],
    this.webSeeds = const [],
    this.hasXt = false,
  });

  const ParsedMagnet.empty([this.rawUrl = ''])
      : isMagnetScheme = false,
        infoHashV1 = null,
        infoHashV2 = null,
        fallbackInfoHash = null,
        name = null,
        trackers = const [],
        webSeeds = const [],
        hasXt = false;

  /// Canonical primary info-hash (uppercase hex): prefers v1 when hybrid, else v2.
  String? get infoHash => infoHashV1 ?? infoHashV2;

  bool get hasValidInfoHash => infoHashV1 != null || infoHashV2 != null;
  bool get isHybrid => infoHashV1 != null && infoHashV2 != null;
  bool get isV1Only => infoHashV1 != null && infoHashV2 == null;
  bool get isV2Only => infoHashV2 != null && infoHashV1 == null;

  /// True when the magnet carries no `xt=` parameter and has at least one `tr=`.
  bool get isTrackerOnly => !hasXt && trackers.isNotEmpty;

  /// Validates whether this parsed magnet represents a usable magnet URI.
  bool isValid({bool allowTrackerOnly = true}) {
    if (!isMagnetScheme) return false;
    if (hasValidInfoHash) return true;
    return allowTrackerOnly && isTrackerOnly;
  }

  /// Legacy string-valued map format expected by `url_utils.parseMagnetUrl`.
  Map<String, String> toLegacyStringMap() {
    if (!isMagnetScheme) return {};
    final map = <String, String>{};
    if (infoHashV1 != null) {
      map['infoHashV1'] = infoHashV1!;
      map['infoHash'] = infoHashV1!;
    }
    if (infoHashV2 != null) {
      map['infoHashV2'] = infoHashV2!;
      map['infoHash'] ??= infoHashV2!;
    }
    if (!map.containsKey('infoHash') && fallbackInfoHash != null) {
      map['infoHash'] = fallbackInfoHash!;
    }
    if (name != null) {
      map['name'] = name!;
    }
    if (isHybrid) {
      map['isHybrid'] = 'true';
    } else if (isV2Only) {
      map['isV2Only'] = 'true';
    } else if (isV1Only) {
      map['isV1Only'] = 'true';
    }
    return map;
  }

  /// Domain map format expected by `UrlSpecifications.parseMagnetUrl`.
  Map<String, dynamic> toSpecificationMap() {
    final map = <String, dynamic>{
      'name': name,
      'infoHash': infoHash,
      'trackers': List<String>.from(trackers),
    };
    if (infoHashV1 != null) map['infoHashV1'] = infoHashV1;
    if (infoHashV2 != null) map['infoHashV2'] = infoHashV2;
    if (webSeeds.isNotEmpty) map['webSeeds'] = List<String>.from(webSeeds);
    if (isHybrid) {
      map['isHybrid'] = 'true';
    } else if (isV2Only) {
      map['isV2Only'] = 'true';
    } else if (isV1Only) {
      map['isV1Only'] = 'true';
    } else if (isTrackerOnly) {
      map['isTrackerOnly'] = 'true';
    }
    return map;
  }
}

/// Canonical magnet URI parser for the entire DMX domain & service layers.
///
/// FIX(7): Consolidates all magnet parsing into `lib/core/domain/` and accepts:
/// - `urn:btih:` with 40-char hex, 32-char base32 (case-insensitive, converted
///   to 40-char uppercase hex), or 64-char hex (with optional `1220` prefix)
/// - `urn:btmh:` with 64-char hex and optional `1220` multihash prefix (only
///   stripped when total length is 68 so 64-char digests starting with `1220`
///   are never truncated)
/// - hybrid magnets carrying both `btih` and `btmh`
/// - tracker-only magnets (`tr=` without `xt=`) when [allowTrackerOnly] is true
class MagnetParser {
  const MagnetParser._();

  static final RegExp _hex40Regex = RegExp(r'^[A-Fa-f0-9]{40}$');
  static final RegExp _hex64Regex = RegExp(r'^[A-Fa-f0-9]{64}$');
  static final RegExp _base32Regex = RegExp(r'^[A-Za-z2-7]{32}$');
  static final RegExp _alnumRegex = RegExp(r'^[A-Za-z0-9]+$');

  static bool isValidMagnet(String value, {bool allowTrackerOnly = true}) {
    return parse(value).isValid(allowTrackerOnly: allowTrackerOnly);
  }

  static ParsedMagnet parse(String magnetUrl) {
    final trimmed = magnetUrl.trim();
    if (!trimmed.toLowerCase().startsWith('magnet:')) {
      return ParsedMagnet.empty(trimmed);
    }

    final queryStart = trimmed.indexOf('?');
    if (queryStart == -1 || queryStart + 1 >= trimmed.length) {
      return ParsedMagnet(rawUrl: trimmed, isMagnetScheme: true);
    }

    var query = trimmed.substring(queryStart + 1);
    final hashIdx = query.indexOf('#');
    if (hashIdx != -1) {
      query = query.substring(0, hashIdx);
    }

    String? infoHashV1;
    String? infoHashV2;
    String? fallbackInfoHash;
    String? name;
    final trackers = <String>[];
    final webSeeds = <String>[];
    var hasXt = false;

    for (final part in query.split('&')) {
      if (part.isEmpty) continue;
      final eqIdx = part.indexOf('=');
      final rawKey = eqIdx == -1 ? part : part.substring(0, eqIdx);
      final rawVal = eqIdx == -1 ? '' : part.substring(eqIdx + 1);
      final key = rawKey.trim().toLowerCase();

      switch (key) {
        case 'xt':
          hasXt = true;
          final decodedXt = _decodeComponentSafe(rawVal).trim();
          final lowerXt = decodedXt.toLowerCase();
          if (lowerXt.startsWith('urn:btih:')) {
            final rawHash = decodedXt.substring('urn:btih:'.length).trim();
            final normalized = _normalizeBtih(rawHash);
            if (normalized != null) {
              infoHashV1 ??= normalized;
            } else if (_alnumRegex.hasMatch(rawHash)) {
              fallbackInfoHash ??= rawHash.toUpperCase();
            }
          } else if (lowerXt.startsWith('urn:btmh:')) {
            final rawHash = decodedXt.substring('urn:btmh:'.length).trim();
            final normalized = _normalizeBtmh(rawHash);
            if (normalized != null) {
              infoHashV2 ??= normalized;
            } else if (_alnumRegex.hasMatch(rawHash)) {
              fallbackInfoHash ??= rawHash.toUpperCase();
            }
          }
          break;

        case 'dn':
          name ??= _decodeComponentSafe(rawVal.replaceAll('+', ' '));
          break;

        case 'tr':
          final tr = _decodeComponentSafe(rawVal).trim();
          if (tr.isNotEmpty) {
            trackers.add(tr);
          }
          break;

        case 'ws':
          final ws = _decodeComponentSafe(rawVal).trim();
          if (ws.isNotEmpty) {
            webSeeds.add(ws);
          }
          break;
      }
    }

    return ParsedMagnet(
      rawUrl: trimmed,
      isMagnetScheme: true,
      infoHashV1: infoHashV1,
      infoHashV2: infoHashV2,
      fallbackInfoHash: fallbackInfoHash,
      name: name,
      trackers: List.unmodifiable(trackers),
      webSeeds: List.unmodifiable(webSeeds),
      hasXt: hasXt,
    );
  }

  /// Normalizes a `btih` hash (40-hex, 32-base32, or 64-hex with optional
  /// `1220` multihash prefix) to uppercase hex, or `null` if invalid.
  static String? _normalizeBtih(String raw) {
    final clean = raw.trim();
    if (_hex40Regex.hasMatch(clean)) {
      return clean.toUpperCase();
    }
    if (_base32Regex.hasMatch(clean)) {
      try {
        final hex = _base32ToHex(clean.toUpperCase());
        if (_hex40Regex.hasMatch(hex)) {
          return hex.toUpperCase();
        }
      } catch (e) {
        LoggingService.logger('MagnetParser').info(
          '[MagnetParser] base32-to-hex conversion failed: $e',
        );
      }
      return null;
    }
    return _normalizeBtmh(clean);
  }

  /// Normalizes a `btmh` hash (64-hex with optional `1220` prefix) to
  /// uppercase hex, or `null` if invalid.
  static String? _normalizeBtmh(String raw) {
    final clean = raw.trim();
    if (clean.length == 68 && clean.startsWith('1220')) {
      final digest = clean.substring(4);
      if (_hex64Regex.hasMatch(digest)) {
        return digest.toUpperCase();
      }
      return null;
    }
    if (_hex64Regex.hasMatch(clean)) {
      return clean.toUpperCase();
    }
    return null;
  }

  /// Normalizes a raw infoHash string (40-hex, 32-base32, or 64-hex with
  /// optional `1220` prefix) to lowercase hex, or `null` if invalid.
  static String? normalizeInfoHashLower(String? raw) {
    if (raw == null) return null;
    final clean = raw.trim();
    if (clean.isEmpty) return null;
    final normalized = _normalizeBtih(clean);
    return normalized?.toLowerCase();
  }

  static String _decodeComponentSafe(String raw) {
    try {
      return Uri.decodeComponent(raw);
    } catch (_) {
      return raw;
    }
  }

  static String _base32ToHex(String base32) {
    const alphabet = 'ABCDEFGHIJKLMNOPQRSTUVWXYZ234567';
    final clean = base32.toUpperCase().replaceAll(RegExp(r'[^A-Z2-7]'), '');
    if (clean.isEmpty) return '';

    var bits = 0;
    var value = BigInt.zero;
    final hex = StringBuffer();

    for (var i = 0; i < clean.length; i++) {
      final idx = alphabet.indexOf(clean[i]);
      if (idx == -1) continue;
      value = (value << 5) | BigInt.from(idx);
      bits += 5;
      while (bits >= 4) {
        bits -= 4;
        final hexDigit = (value >> bits) & BigInt.from(0x0F);
        hex.write(hexDigit.toInt().toRadixString(16));
      }
    }
    final result = hex.toString();
    final targetLen = ((clean.length * 5) ~/ 8) * 2;
    return result.length < targetLen ? result.padLeft(targetLen, '0') : result;
  }
}
