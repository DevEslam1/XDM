import 'dart:convert';

import 'package:dmx/core/services/logging_service.dart';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../domain/models/user_script.dart';
import '../domain/repositories/script_repository.dart';

export '../domain/models/user_script.dart';

enum UserScriptRunAt {
  documentStart,
  documentEnd,
  documentIdle,
}

class UserScriptMetadata {
  final List<String> matches;
  final List<String> includes;
  final List<String> excludes;
  final UserScriptRunAt runAt;

  const UserScriptMetadata({
    this.matches = const [],
    this.includes = const [],
    this.excludes = const [],
    this.runAt = UserScriptRunAt.documentEnd,
  });
}

class UserScriptManager extends ChangeNotifier implements ScriptRepository {
  static const _storeKey = 'browser_user_scripts';
  static final _log = LoggingService.logger('UserScriptManager');

  static UserScriptManager? _instance;
  static UserScriptManager get instance => _instance ??= UserScriptManager();
  UserScriptManager();

  @visibleForTesting
  static void resetInstance() {
    _instance = null;
  }

  List<UserScript> _scripts = [];
  bool _loaded = false;

  @override
  List<UserScript> get scripts => List.unmodifiable(_scripts);
  bool get isLoaded => _loaded;

  @override
  Future<void> load() async {
    if (_loaded) return;
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_storeKey);
    if (raw != null) {
      try {
        final list = jsonDecode(raw) as List<dynamic>;
        _scripts = list
            .map((e) => UserScript.fromJson(e as Map<String, dynamic>))
            .toList();
      } catch (e) {
        debugPrint('[DMX] Failed to load user scripts: $e');
        _scripts = [];
      }
    }
    _loaded = true;
    notifyListeners();
  }

  Future<void> _persist() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = jsonEncode(_scripts.map((s) => s.toJson()).toList());
    await prefs.setString(_storeKey, raw);
  }

  static String _decodeUnicodeEscapes(String input) {
    return input.replaceAllMapped(
      RegExp(r'\\u([0-9a-fA-F]{4})|\\u\{([0-9a-fA-F]+)\}|\\x([0-9a-fA-F]{2})'),
      (match) {
        final hex = match.group(1) ?? match.group(2) ?? match.group(3);
        if (hex != null) {
          final code = int.tryParse(hex, radix: 16);
          if (code != null && code >= 0 && code <= 0x10FFFF) {
            return String.fromCharCodes([code]);
          }
        }
        return match.group(0)!;
      },
    );
  }

  /// Strips `//` and `/* ... */` comments WITHOUT corrupting `//` inside string
  /// literals (`"https://..."`), preventing attackers from hiding forbidden
  /// tokens after `"https://"` on the same line.
  static String _stripJsCommentsPreservingStrings(String src) {
    final out = StringBuffer();
    final len = src.length;
    var i = 0;
    while (i < len) {
      final c = src.codeUnitAt(i);
      // String or template literal: '"', "'", '`'
      if (c == 34 || c == 39 || c == 96) {
        final quote = c;
        out.writeCharCode(c);
        i++;
        while (i < len) {
          final sc = src.codeUnitAt(i);
          out.writeCharCode(sc);
          if (sc == 92) {
            // '\' escape
            i++;
            if (i < len) {
              out.writeCharCode(src.codeUnitAt(i));
            }
          } else if (sc == quote) {
            break;
          }
          i++;
        }
        i++;
        continue;
      }

      // Check for '//' or '/*' comments
      if (c == 47 && i + 1 < len) {
        final next = src.codeUnitAt(i + 1);
        if (next == 47) {
          // Single-line comment
          i += 2;
          while (i < len && src.codeUnitAt(i) != 10 && src.codeUnitAt(i) != 13) {
            i++;
          }
          continue;
        }
        if (next == 42) {
          // Multi-line comment
          i += 2;
          while (i + 1 < len &&
              !(src.codeUnitAt(i) == 42 && src.codeUnitAt(i + 1) == 47)) {
            i++;
          }
          i += 2;
          out.write(' ');
          continue;
        }
      }

      out.writeCharCode(c);
      i++;
    }
    return out.toString();
  }

  /// Parses `// ==UserScript== ... // ==/UserScript==` headers (`@match`,
  /// `@include`, `@exclude`, `@exclude-match`, `@run-at`).
  static UserScriptMetadata parseMetadata(String code) {
    final startIdx = code.indexOf('==UserScript==');
    if (startIdx == -1) return const UserScriptMetadata();
    final endIdx = code.indexOf('==/UserScript==', startIdx);
    if (endIdx == -1) return const UserScriptMetadata();

    final block = code.substring(startIdx, endIdx);
    final matches = <String>[];
    final includes = <String>[];
    final excludes = <String>[];
    var runAt = UserScriptRunAt.documentEnd;

    final directiveRegex = RegExp(r'^\s*//\s*@([a-zA-Z0-9_-]+)\s+(.+?)\s*$');
    for (final line in block.split(RegExp(r'\r?\n'))) {
      final m = directiveRegex.firstMatch(line);
      if (m == null) continue;
      final key = m.group(1)!.toLowerCase();
      final val = m.group(2)!.trim();
      if (val.isEmpty) continue;
      switch (key) {
        case 'match':
          matches.add(val);
          break;
        case 'include':
          includes.add(val);
          break;
        case 'exclude':
        case 'exclude-match':
          excludes.add(val);
          break;
        case 'run-at':
          switch (val.toLowerCase()) {
            case 'document-start':
              runAt = UserScriptRunAt.documentStart;
              break;
            case 'document-idle':
              runAt = UserScriptRunAt.documentIdle;
              break;
            default:
              runAt = UserScriptRunAt.documentEnd;
          }
          break;
      }
    }

    return UserScriptMetadata(
      matches: matches,
      includes: includes,
      excludes: excludes,
      runAt: runAt,
    );
  }

  void _validateScript(UserScript script) {
    if (script.isCss) return;
    final code = script.code;
    if (code.length > 50000) {
      _log.warning(
          'Security Rejection: Script "${script.name}" exceeds 50,000 characters');
      throw Exception('Script too large (max 50,000 characters)');
    }

    final decoded = _decodeUnicodeEscapes(code);
    final stripped = _stripJsCommentsPreservingStrings(decoded);

    if (stripped.contains('flutter_inappwebview') ||
        stripped.contains('callHandler') ||
        stripped.contains('postMessage') ||
        stripped.contains('XDM_LongPress') ||
        stripped.contains('XDM_Popups') ||
        stripped.contains('XDM_Autofill') ||
        stripped.contains('XdmPickerChannel')) {
      _log.warning(
          'Security Violation: Native bridge access detected in script "${script.name}"');
      throw Exception(
          'Scripts are not allowed to access native application bridges.');
    }

    if (RegExp(r'\beval\b').hasMatch(stripped) ||
        stripped.contains('eval(') ||
        stripped.contains('eval ') ||
        RegExp(r'\bnew\s+Function\b').hasMatch(stripped) ||
        RegExp(r'\bFunction\s*\(').hasMatch(stripped) ||
        stripped.contains('importScripts(') ||
        stripped.contains('importScripts ') ||
        (stripped.contains('Function.prototype.bind') &&
            (stripped.contains('eval') || stripped.contains('Function')))) {
      _log.warning(
          'Security Violation: Dynamic code execution (eval/Function) detected in script "${script.name}"');
      throw Exception(
          'Dynamic code execution (eval, new Function) is prohibited for security.');
    }

    if (!script.permissions.contains(ScriptPermission.cookies) &&
        (stripped.contains('document.cookie') ||
            RegExp(r'document\s*\[\s*["\x27`]cookie["\x27`]\s*\]')
                .hasMatch(stripped))) {
      _log.warning(
          'Security Violation: Cookie access in script "${script.name}"');
      throw Exception('Cookie access is prohibited in UserScripts.');
    }

    if (stripped.contains('window.open(') ||
        stripped.contains('window.open ')) {
      _log.warning(
          'Security Violation: window.open in script "${script.name}"');
      throw Exception('Opening new windows is prohibited in UserScripts.');
    }

    if (stripped.contains('Symbol.toPrimitive') ||
        stripped.contains('Symbol.iterator') ||
        stripped.contains('Symbol.hasInstance')) {
      _log.warning(
          'Security Violation: Symbol-based sandbox escape in script "${script.name}"');
      throw Exception('Symbol-based sandbox escape blocked.');
    }

    if (RegExp(r'\bwith\s*\(').hasMatch(stripped)) {
      _log.warning(
          'Security Violation: "with" statement in script "${script.name}"');
      throw Exception('"with" statement is prohibited.');
    }

    if (stripped.contains('__proto__') ||
        stripped.contains('constructor.prototype') ||
        stripped.contains('Object.prototype') ||
        stripped.contains('Function.prototype') ||
        stripped.contains('Object.defineProperty') ||
        stripped.contains('Object.defineProperties') ||
        stripped.contains('Object.create')) {
      _log.warning(
          'Security Violation: Prototype pollution in script "${script.name}"');
      throw Exception(
          'Prototype access or property redefinition is prohibited.');
    }

    if (stripped.contains('navigator.sendBeacon')) {
      _log.warning('Security Violation: sendBeacon in script "${script.name}"');
      throw Exception('Beacon transmission is prohibited in UserScripts.');
    }

    if (RegExp(r'\bimport\s*\(').hasMatch(stripped) ||
        RegExp(r'(?:^|[;\r\n])\s*import\s+').hasMatch(stripped)) {
      _log.warning(
          'Security Violation: dynamic import in script "${script.name}"');
      throw Exception('Dynamic imports are prohibited in UserScripts.');
    }

    final hasWindowComputed = (stripped.contains('window[') ||
            RegExp(r'window\s*\[').hasMatch(stripped)) &&
        (stripped.contains('eval') || stripped.contains('Function'));
    final hasObfuscatedEval = hasWindowComputed ||
        RegExp(r'window\s*\[\s*["\x27`]ev').hasMatch(stripped);
    final hasObfuscatedFunction =
        RegExp(r'window\s*\[\s*["\x27`]Function').hasMatch(stripped);
    final hasGlobalThis = stripped.contains('globalThis[') ||
        RegExp(r'globalThis\s*\[').hasMatch(stripped);
    final hasConstructorCall = RegExp(r'\.constructor\s*\(').hasMatch(stripped) ||
        RegExp(r'\[\s*["\x27`]constructor["\x27`]\s*\]').hasMatch(stripped);
    final hasCharCode = stripped.contains('String.fromCharCode');
    final hasAtob = stripped.contains('atob(');
    final hasBtoa = stripped.contains('btoa(');
    final hasReflect = stripped.contains('Reflect.') ||
        stripped.contains('Reflect[');
    final hasProxy =
        stripped.contains('Proxy(') || stripped.contains('new Proxy');
    final hasProtoGetSet = stripped.contains('getPrototypeOf') ||
        stripped.contains('setPrototypeOf');

    if (hasObfuscatedEval ||
        hasObfuscatedFunction ||
        hasGlobalThis ||
        hasConstructorCall ||
        hasCharCode ||
        hasAtob ||
        hasBtoa ||
        hasReflect ||
        hasProxy ||
        hasProtoGetSet) {
      _log.warning(
          'Security Violation: Obfuscated dynamic execution / reflection in script "${script.name}"');
      throw Exception('Obfuscated dynamic execution or reflection detected');
    }
  }

  @override
  Future<void> add(UserScript script) async {
    _validateScript(script);
    _scripts.add(script);
    await _persist();
    notifyListeners();
  }

  @override
  Future<void> update(UserScript script) async {
    _validateScript(script);
    final index = _scripts.indexWhere((s) => s.id == script.id);
    if (index >= 0) {
      _scripts[index] = script;
      await _persist();
      notifyListeners();
    }
  }

  Future<void> remove(String id) async {
    _scripts.removeWhere((s) => s.id == id);
    await _persist();
    notifyListeners();
  }

  @override
  Future<void> delete(String id) => remove(id);

  @override
  Future<void> toggle(String id, bool enabled) async {
    final index = _scripts.indexWhere((s) => s.id == id);
    if (index >= 0) {
      _scripts[index] = _scripts[index].copyWith(enabled: enabled);
      await _persist();
      notifyListeners();
    }
  }

  Future<void> clear() async {
    _scripts = [];
    await _persist();
    notifyListeners();
  }

  bool _scriptMatchesUrl(UserScript script, String url,
      {UserScriptRunAt? runAt}) {
    if (!script.enabled) return false;
    final meta = parseMetadata(script.code);
    if (runAt != null && meta.runAt != runAt) {
      return false;
    }

    // Check `@exclude` / `@exclude-match` directives from metadata header first
    for (final exc in meta.excludes) {
      if (_matchesSinglePattern(exc, url)) return false;
    }

    // Check `urlPattern` (supports comma/newline lists and `!exclude` prefixes)
    final primaryMatches = matchesPattern(script.urlPattern, url);
    if (primaryMatches) return true;

    // Also support `@match` / `@include` from `==UserScript==` block when present
    for (final m in meta.matches) {
      if (_matchesSinglePattern(m, url)) return true;
    }
    for (final inc in meta.includes) {
      if (_matchesSinglePattern(inc, url)) return true;
    }
    return false;
  }

  @override
  List<UserScript> scriptsForUrl(String url, {UserScriptRunAt? runAt}) {
    if (url.isEmpty) return const [];
    return _scripts
        .where((s) => _scriptMatchesUrl(s, url, runAt: runAt))
        .toList();
  }

  /// Builds an isolated IIFE + Proxy sandbox for [script] that enforces
  /// `permissions` (`domWrite`, `cookies`, `network`, `storage`) ON THE PROXY
  /// WITHOUT mutating host-page globals (`window.fetch`, `document.cookie`,
  /// `Object.prototype`) so host SPAs never break!
  String _buildSandbox(UserScript script, {UserScriptRunAt? runAt}) {
    final safeId = script.id.replaceAll(RegExp('[^A-Za-z0-9_]'), '_');
    final marker = 'xdm_user_script_$safeId';
    final storagePrefix = jsonEncode('__dmx_gm_${safeId}_');
    final scriptNameJson = jsonEncode(script.name);
    final perms = script.permissions;

    final hasNetwork = perms.contains(ScriptPermission.network);
    final hasCookies = perms.contains(ScriptPermission.cookies);
    final hasDomWrite = perms.contains(ScriptPermission.domWrite);
    final hasStorage = perms.contains(ScriptPermission.storage);
    final effectiveRunAt = runAt ?? parseMetadata(script.code).runAt;
    final deferIdle = effectiveRunAt == UserScriptRunAt.documentIdle;

    return '''
if (!window['$marker']) {
  window['$marker'] = true;
  (function() {
    'use strict';
    const _sandboxTimeoutMs = 5000;
    const _startTime = Date.now();
    const _gmPrefix = $storagePrefix;

    const _denyDomWrite = function() {
      throw new Error('[DMX Sandbox] document.write denied by permission policy');
    };
    const _denyCookieSet = function() {
      throw new Error('[DMX Sandbox] Cookie access denied');
    };
    const _denyFetch = function() {
      throw new Error('[DMX Sandbox] Network fetch denied by permission policy');
    };
    const _denyXhr = function() {
      throw new Error('[DMX Sandbox] XMLHttpRequest denied by permission policy');
    };
    const _denyWs = function() {
      throw new Error('[DMX Sandbox] WebSocket denied by permission policy');
    };

    // Isolated document proxy: enforces domWrite & cookies policies without
    // breaking the host page's real document.cookie or document.write.
    const _isolatedDocument = new Proxy(document, {
      get(target, prop) {
        if ((prop === 'write' || prop === 'writeln') && !$hasDomWrite) {
          return _denyDomWrite;
        }
        if (prop === 'cookie' && !$hasCookies) {
          return '';
        }
        if (prop === 'defaultView') {
          return _isolatedWindow;
        }
        if (prop === '__proto__' || prop === 'constructor') {
          return null;
        }
        const val = target[prop];
        return typeof val === 'function' ? val.bind(target) : val;
      },
      set(target, prop, value) {
        if (prop === 'cookie' && !$hasCookies) {
          _denyCookieSet();
        }
        if ((prop === 'write' || prop === 'writeln') && !$hasDomWrite) {
          _denyDomWrite();
        }
        if (prop === '__proto__' || prop === 'constructor') {
          return false;
        }
        target[prop] = value;
        return true;
      }
    });

    // Isolated window proxy: blocks native bridges, parent/top/opener, eval/Function,
    // and enforces network/storage permissions without mutating global window['fetch'].
    const _localScope = Object.create(null);
    const _isolatedWindow = new Proxy(window, {
      get(target, prop) {
        if (prop in _localScope) {
          return _localScope[prop];
        }
        if (prop === 'document') {
          return _isolatedDocument;
        }
        if (prop === 'window' || prop === 'self' || prop === 'globalThis') {
          return _isolatedWindow;
        }
        if (prop === 'parent' || prop === 'top' || prop === 'opener') {
          return null;
        }
        if (prop === 'open' || prop === 'close' || prop === 'postMessage') {
          return function() {
            throw new Error('[DMX Sandbox] Access to ' + String(prop) + ' is prohibited');
          };
        }
        if (prop === 'eval' || prop === 'Function' || prop === 'importScripts' || prop === 'Reflect' || prop === 'Proxy') {
          throw new Error('[DMX Sandbox] Dynamic execution / reflection prohibited: ' + String(prop));
        }
        if (!$hasNetwork) {
          if (prop === 'fetch') return _denyFetch;
          if (prop === 'XMLHttpRequest') return _denyXhr;
          if (prop === 'WebSocket' || prop === 'EventSource') return _denyWs;
        }
        if (!$hasStorage && (prop === 'localStorage' || prop === 'sessionStorage' || prop === 'indexedDB')) {
          return undefined;
        }
        if (typeof prop === 'symbol') {
          if (prop === Symbol.toPrimitive || prop === Symbol.iterator || prop === Symbol.hasInstance) {
            return undefined;
          }
        }
        if (prop === 'setTimeout' || prop === 'setInterval') {
          return function(fn, delay, ...args) {
            if (typeof fn !== 'function') {
              throw new Error('[DMX Sandbox] String timer callbacks are prohibited');
            }
            const safeDelay = Math.max(50, Number(delay) || 0);
            return target[prop](fn, safeDelay, ...args);
          };
        }
        if (prop === 'flutter_inappwebview' || prop === '_flutter_inappwebview' || prop === 'DmxBridge' ||
            prop === 'XDM_LongPress' || prop === 'XDM_Popups' || prop === 'XDM_Autofill' || prop === 'XdmPickerChannel') {
          return undefined;
        }
        if (prop === '__proto__' || prop === 'prototype' || prop === 'constructor') {
          return null;
        }
        const val = target[prop];
        return typeof val === 'function' ? val.bind(target) : val;
      },
      set(target, prop, value) {
        if (prop === 'parent' || prop === 'top' || prop === 'opener' || prop === '__proto__' ||
            prop === 'prototype' || prop === 'constructor' ||
            prop === 'open' || prop === 'close' || prop === 'postMessage' ||
            prop === 'flutter_inappwebview' || prop === 'XdmPickerChannel') {
          return false;
        }
        // Store script globals in isolated scope so user scripts never leak globals to host page
        _localScope[prop] = value;
        return true;
      }
    });

    // Safe Greasemonkey / Tampermonkey GM_* API shims
    const _GM_addStyle = function(cssText) {
      const s = document.createElement('style');
      s.textContent = String(cssText || '');
      (document.head || document.documentElement).appendChild(s);
      return s;
    };
    const _GM_getValue = function(key, defaultValue) {
      try {
        const raw = window.localStorage.getItem(_gmPrefix + String(key));
        return raw === null ? defaultValue : JSON.parse(raw);
      } catch (e) {
        return defaultValue;
      }
    };
    const _GM_setValue = function(key, value) {
      try {
        window.localStorage.setItem(_gmPrefix + String(key), JSON.stringify(value));
      } catch (e) {}
    };
    const _GM_deleteValue = function(key) {
      try {
        window.localStorage.removeItem(_gmPrefix + String(key));
      } catch (e) {}
    };
    const _GM_listValues = function() {
      const keys = [];
      try {
        for (let i = 0; i < window.localStorage.length; i++) {
          const k = window.localStorage.key(i);
          if (k && k.indexOf(_gmPrefix) === 0) {
            keys.push(k.slice(_gmPrefix.length));
          }
        }
      } catch (e) {}
      return keys;
    };
    const _GM_log = function(...args) {
      console.log('[UserScript:' + $scriptNameJson + ']', ...args);
    };
    const _GM_info = Object.freeze({
      script: Object.freeze({ name: $scriptNameJson }),
      scriptHandler: 'DMX',
      version: '1.0'
    });

    const _runUserScript = function() {
      try {
        (function(window, self, globalThis, document, parent, top, opener,
                  GM_addStyle, GM_getValue, GM_setValue, GM_deleteValue, GM_listValues, GM_log, GM_info, unsafeWindow) {
          if (Date.now() - _startTime > _sandboxTimeoutMs) {
            throw new Error('[DMX Sandbox] Script execution timeout exceeded (5s)');
          }
          ${script.code}
        })(_isolatedWindow, _isolatedWindow, _isolatedWindow, _isolatedDocument, null, null, null,
           _GM_addStyle, _GM_getValue, _GM_setValue, _GM_deleteValue, _GM_listValues, _GM_log, _GM_info, _isolatedWindow);
      } catch(e) {
        console.error('[DMX UserScript Sandbox Error] ' + $scriptNameJson + ':', e);
      }
    };

    if ($deferIdle && typeof window.requestIdleCallback === 'function') {
      window.requestIdleCallback(_runUserScript, { timeout: 2000 });
    } else if ($deferIdle) {
      window.setTimeout(_runUserScript, 150);
    } else {
      _runUserScript();
    }
  })();
}
''';
  }

  Future<String> getJsForUrl(String url, {UserScriptRunAt? runAt}) async {
    final matches = scriptsForUrl(url, runAt: runAt);
    if (matches.isEmpty) return '';
    final sb = StringBuffer();
    for (final script in matches) {
      if (script.isCss) {
        final safeId = script.id.replaceAll(RegExp('[^A-Za-z0-9_]'), '_');
        final styleId = 'xdm-user-css-$safeId';
        final jsonCss = jsonEncode(script.code);
        sb.writeln('''
(function() {
  var style = document.getElementById('$styleId');
  if (!style) {
    style = document.createElement('style');
    style.id = '$styleId';
    var root = document.head || document.documentElement;
    if (root) root.appendChild(style);
  }
  style.textContent = $jsonCss;
})();
''');
      } else {
        sb.writeln(_buildSandbox(script, runAt: runAt));
      }
    }
    return sb.toString();
  }

  /// Matches [pattern] (supporting `<all_urls>`, comma/newline-separated
  /// patterns, `!exclude` negations, and WebExtension `*://*.domain/*` root +
  /// subdomain semantics) against [url].
  static bool matchesPattern(String pattern, String url) {
    final trimmed = pattern.trim();
    if (trimmed.isEmpty || url.trim().isEmpty) return false;

    final rawParts = trimmed
        .split(RegExp(r'[,\r\n]+'))
        .map((p) => p.trim())
        .where((p) => p.isNotEmpty)
        .toList();
    if (rawParts.isEmpty) return false;

    var matchedInclude = false;
    for (final part in rawParts) {
      if (part.startsWith('!')) {
        final excludeGlob = part.substring(1).trim();
        if (excludeGlob.isNotEmpty && _matchesSinglePattern(excludeGlob, url)) {
          return false;
        }
      } else if (!matchedInclude && _matchesSinglePattern(part, url)) {
        matchedInclude = true;
      }
    }
    return matchedInclude;
  }

  static bool _matchesSinglePattern(String singlePattern, String url) {
    final pat = singlePattern.trim().toLowerCase();
    if (pat.isEmpty) return false;

    final normalizedUrl = url.trim().toLowerCase();
    if (pat == '<all_urls>' || pat == '*') {
      return normalizedUrl.startsWith('http://') ||
          normalizedUrl.startsWith('https://') ||
          pat == '*';
    }

    final candidates = <String>{normalizedUrl};
    try {
      final uri = Uri.parse(url);
      final host = uri.host.toLowerCase();
      if (host.isNotEmpty) {
        candidates.add(host);
        candidates.add('$host/*');
        if (uri.path.isEmpty) {
          candidates.add('$normalizedUrl/');
          candidates.add('$host/');
        } else {
          candidates.add('$host${uri.path.toLowerCase()}');
        }
      }
    } catch (e) {
      LoggingService.logger('UserScriptManager').info(
        '[UserScriptManager] host extraction failed, matching full URL only: $e',
      );
    }

    final regex = _globToRegex(pat);
    return candidates.any(regex.hasMatch);
  }

  static RegExp _globToRegex(String glob) {
    // Collapse consecutive '*' to prevent catastrophic backtracking on long URLs
    final collapsed = glob.replaceAll(RegExp(r'\*+'), '*');
    final buffer = StringBuffer('^');
    var i = 0;
    while (i < collapsed.length) {
      // WebExtension `@match` semantics: `://*.example.com` matches BOTH
      // `://example.com` AND `://sub.example.com`!
      if (collapsed.startsWith('://*.', i)) {
        buffer.write(r'://(?:[^/?#]+\.)?');
        i += 5;
        continue;
      }
      if (i == 0 && collapsed.startsWith('*.')) {
        buffer.write(r'(?:[^/?#]+\.)?');
        i += 2;
        continue;
      }

      final char = collapsed[i];
      switch (char) {
        case '*':
          buffer.write('.*');
          break;
        case '?':
          buffer.write('.');
          break;
        case '.':
        case '(':
        case ')':
        case '+':
        case '[':
        case ']':
        case '{':
        case '}':
        case '^':
        case '\$':
        case '|':
        case '\\':
          buffer.write('\\$char');
          break;
        default:
          buffer.write(char);
      }
      i++;
    }
    buffer.write('\$');
    return RegExp(buffer.toString());
  }
}
