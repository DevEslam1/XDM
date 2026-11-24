import 'package:logging/logging.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'ad_blocker_service.dart';

/// Manages user-defined ad-block hostnames with persistence.
class CustomAdBlockStore {
  static final _log = Logger('CustomAdBlockStore');
  CustomAdBlockStore._();
  static final CustomAdBlockStore instance = CustomAdBlockStore._();

  static const String _prefKeyHosts = 'custom_adblock_hosts';
  static const String _prefKeyUseCustomOnly = 'custom_adblock_use_custom_only';

  static final RegExp _ipv4Regex = RegExp(r'^(?:[0-9]{1,3}\.){3}[0-9]{1,3}$');
  static final RegExp _ipv6Regex = RegExp(r'^\[?[0-9a-f:]+\]?$');
  static final RegExp _hostnameRegex = RegExp(
    r'^[a-z0-9](?:[a-z0-9-]*[a-z0-9])?(?:\.[a-z0-9](?:[a-z0-9-]*[a-z0-9])?)*$',
  );
  static final RegExp _splitSeparators = RegExp(r'[,\n\s]+');

  final Set<String> _hosts = {};
  bool _useCustomOnly = false;

  Set<String> get hosts => Set.unmodifiable(_hosts);
  bool get useCustomOnly => _useCustomOnly;

  /// Checks if [input] is a valid host, IPv4, IPv6, or domain name (B-06).
  static bool isValidHost(String input) {
    return CustomAdBlockStore.instance._sanitizeHost(input).isNotEmpty;
  }

  Future<void> init() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      _useCustomOnly = prefs.getBool(_prefKeyUseCustomOnly) ?? false;
      final savedHosts = prefs.getStringList(_prefKeyHosts) ?? [];
      _hosts.clear();
      for (final raw in savedHosts) {
        final clean = _sanitizeHost(raw);
        if (clean.isNotEmpty) {
          _hosts.add(clean);
        }
      }
    } catch (e) {
      _log.warning('[CustomAdBlockStore] Init error: $e');
    }
  }

  Future<void> setUseCustomOnly(bool value) async {
    if (_useCustomOnly != value) {
      _useCustomOnly = value;
      try {
        final prefs = await SharedPreferences.getInstance();
        await prefs.setBool(_prefKeyUseCustomOnly, value);
      } catch (e) {
        _log.warning('[CustomAdBlockStore] Failed to save useCustomOnly: $e');
      }
      AdBlockerService.instance.refresh();
    }
  }

  String _sanitizeHost(String input) {
    var host = input.trim().toLowerCase();
    if (host.isEmpty) return '';

    // Strip scheme or protocol-relative prefix if present
    if (host.contains('://')) {
      try {
        final uri = Uri.parse(host);
        if (uri.host.isNotEmpty) {
          host = uri.host.startsWith('[') ? uri.host : uri.host;
        } else {
          host = host.split('://').last;
        }
      } catch (_) {
        host = host.split('://').last;
      }
    } else if (host.startsWith('//')) {
      host = host.substring(2);
    }

    // Strip path/query/fragment
    for (final sep in const ['/', '?', '#']) {
      final idx = host.indexOf(sep);
      if (idx != -1) host = host.substring(0, idx);
    }

    // Strip userinfo if present (user:pass@host)
    final atIdx = host.lastIndexOf('@');
    if (atIdx != -1) {
      host = host.substring(atIdx + 1);
    }

    // Strip port if present (handling IPv6 brackets gracefully)
    if (host.startsWith('[')) {
      final closingBracket = host.indexOf(']');
      if (closingBracket == -1) return '';
      host = host.substring(0, closingBracket + 1);
    } else if (host.indexOf(':') == host.lastIndexOf(':') &&
        host.contains(':')) {
      final colonIdx = host.indexOf(':');
      host = host.substring(0, colonIdx);
    }

    host = host.trim();
    while (host.endsWith('.')) {
      host = host.substring(0, host.length - 1);
    }

    if (host.isEmpty || host.length > 253) return '';

    // IPv4 Address check with octet range validation (0..255)
    if (_ipv4Regex.hasMatch(host)) {
      final octets = host.split('.');
      final allValid = octets.every((o) {
        final v = int.tryParse(o);
        return v != null && v >= 0 && v <= 255;
      });
      return allValid ? host : '';
    }

    // IPv6 Address check (e.g. [::1], ::1, fe80::1)
    if (_ipv6Regex.hasMatch(host) && host.contains(':')) {
      return host;
    }

    // Hostname check (supports standard domains, .local/.lan, localhost)
    if (_hostnameRegex.hasMatch(host)) {
      return host;
    }
    return '';
  }

  /// Adds one or more hosts from a string (newline, comma, or space separated).
  Future<void> addHosts(String rawInput) async {
    final inputs = rawInput.split(_splitSeparators);
    var changed = false;
    for (final input in inputs) {
      final host = _sanitizeHost(input);
      if (host.isNotEmpty && _hosts.add(host)) {
        changed = true;
      }
    }
    if (changed) {
      await _save();
      AdBlockerService.instance.bumpGen();
      AdBlockerService.instance.refresh();
    }
  }

  Future<void> removeHost(String input) async {
    final sanitized = _sanitizeHost(input);
    final target =
        sanitized.isNotEmpty ? sanitized : input.trim().toLowerCase();
    if (_hosts.remove(target)) {
      await _save();
      AdBlockerService.instance.bumpGen();
      AdBlockerService.instance.refresh();
    }
  }

  Future<void> _save() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setStringList(_prefKeyHosts, _hosts.toList());
    } catch (e) {
      _log.warning('[CustomAdBlockStore] Failed to save hosts: $e');
    }
  }

  /// Checks if [host] (or URL) or any of its parent domains are in the custom list.
  bool contains(String host) {
    if (host.isEmpty || _hosts.isEmpty) return false;
    final sanitized = _sanitizeHost(host);
    final lower = sanitized.isNotEmpty ? sanitized : host.trim().toLowerCase();
    if (lower.isEmpty) return false;

    if (_hosts.contains(lower)) return true;

    final parts = lower.split('.');
    for (var i = 1; i < parts.length - 1; i++) {
      final parent = parts.sublist(i).join('.');
      if (_hosts.contains(parent)) return true;
    }
    return false;
  }
}
