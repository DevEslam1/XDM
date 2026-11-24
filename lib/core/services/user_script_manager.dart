import 'dart:convert';
import 'dart:math';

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
          while (
              i < len && src.codeUnitAt(i) != 10 && src.codeUnitAt(i) != 13) {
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

  static final _secureRandom = Random.secure();

  static String _randomToken(int byteLength) {
    final bytes =
        List<int>.generate(byteLength, (_) => _secureRandom.nextInt(256));
    return base64UrlEncode(bytes).replaceAll('=', '');
  }

  void _validateScript(UserScript script) {
    if (script.isCss) return;
    final code = script.code;
    if (code.length > 50000) {
      _log.warning(
          'Security Rejection: Script "${script.name}" exceeds 50,000 characters');
      throw Exception('Script too large (max 50,000 characters)');
    }

    // Defense-in-depth static check for obvious dynamic eval/Function forms;
    // primary isolation is enforced structurally via sandboxed iframe + CSP +
    // permission-gated MessageChannel bridge (not by regex blacklists).
    final decoded = _decodeUnicodeEscapes(code);
    final stripped = _stripJsCommentsPreservingStrings(decoded);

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

  /// FIX P0 #1: Executes [script] inside a `<iframe sandbox="allow-scripts">`
  /// (explicitly WITHOUT `allow-same-origin`) with a strict nonce+blob CSP and
  /// a `MessageChannel` bridge that enforces `domRead`/`domWrite`/`network`/
  /// `cookies`/`storage` permissions on the host side. `script.code` is never
  /// string-interpolated into an IIFE or HTML, making brace-breakout and
  /// prototype-chain escapes to host `window` / native bridges structurally
  /// impossible.
  String _buildSandbox(UserScript script, {UserScriptRunAt? runAt}) {
    final safeId = script.id.replaceAll(RegExp('[^A-Za-z0-9_]'), '_');
    final marker = 'xdm_user_script_$safeId';
    final storagePrefix = jsonEncode('__dmx_gm_${safeId}_');
    final scriptNameJson = jsonEncode(script.name);
    final encodedCode = jsonEncode(script.code);
    final perms = script.permissions;

    final hasDomRead = perms.contains(ScriptPermission.domRead);
    final hasDomWrite = perms.contains(ScriptPermission.domWrite);
    final hasNetwork = perms.contains(ScriptPermission.network);
    final hasCookies = perms.contains(ScriptPermission.cookies);
    final hasStorage = perms.contains(ScriptPermission.storage);
    final effectiveRunAt = runAt ?? parseMetadata(script.code).runAt;
    final deferIdle = effectiveRunAt == UserScriptRunAt.documentIdle;

    final cspNonce = _randomToken(18);
    final initToken = _randomToken(18);
    final initTokenJson = jsonEncode(initToken);

    final srcdocHtml = '''
<!DOCTYPE html>
<html>
<head>
<meta charset="utf-8">
<meta http-equiv="Content-Security-Policy" content="default-src 'none'; script-src 'nonce-$cspNonce' blob:; connect-src 'none'; img-src 'none'; media-src 'none'; style-src 'none'; font-src 'none'; frame-src 'none'; object-src 'none'; base-uri 'none'; form-action 'none';">
</head>
<body>
<script nonce="$cspNonce">
(function() {
  'use strict';
  const _initToken = $initTokenJson;
  let _initialized = false;

  function _onInit(ev) {
    if (_initialized) return;
    if (ev.source !== window.parent || !ev.data || ev.data.type !== 'dmx-sandbox-init') return;
    if (ev.data.token !== _initToken || !ev.ports || !ev.ports[0]) return;
    _initialized = true;
    window.removeEventListener('message', _onInit);

    const _port = ev.ports[0];
    let _reqSeq = 0;
    const _pending = new Map();

    _port.onmessage = function(replyEv) {
      const msg = replyEv && replyEv.data;
      if (!msg || typeof msg.id !== 'number') return;
      const entry = _pending.get(msg.id);
      if (!entry) return;
      _pending.delete(msg.id);
      if (msg.ok) {
        entry.resolve(msg.result);
      } else {
        entry.reject(new Error(msg.error || '[DMX Sandbox] Bridge error'));
      }
    };

    function _bridgeCall(method, params) {
      const id = ++_reqSeq;
      return new Promise(function(resolve, reject) {
        _pending.set(id, { resolve: resolve, reject: reject });
        _port.postMessage({ id: id, method: method, params: params || {} });
      });
    }

    // Permission-checked shims inside the isolated opaque-origin realm
    if (!$hasDomWrite) {
      const _denyDomWrite = function() {
        throw new Error('[DMX Sandbox] document.write denied by permission policy');
      };
      try {
        Object.defineProperty(document, 'write', { value: _denyDomWrite, configurable: false });
        Object.defineProperty(document, 'writeln', { value: _denyDomWrite, configurable: false });
      } catch (_) {}
    } else {
      try {
        Object.defineProperty(document, 'write', {
          value: function(html) { return _bridgeCall('dom.write', { op: 'write', html: String(html || '') }); },
          configurable: false
        });
        Object.defineProperty(document, 'writeln', {
          value: function(html) { return _bridgeCall('dom.write', { op: 'write', html: String(html || '') + '\\n' }); },
          configurable: false
        });
      } catch (_) {}
    }

    try {
      Object.defineProperty(document, 'cookie', {
        configurable: false,
        get: function() { return ''; },
        set: function(val) {
          if (!$hasCookies) {
            throw new Error('[DMX Sandbox] Cookie access denied');
          }
          _bridgeCall('cookies.set', { value: String(val || '') }).catch(function() {});
        }
      });
    } catch (_) {}

    if (!$hasNetwork) {
      const _denyFetch = function() {
        throw new Error('[DMX Sandbox] Network fetch denied by permission policy');
      };
      const _denyXhr = function() {
        throw new Error('[DMX Sandbox] XMLHttpRequest denied by permission policy');
      };
      const _denyWs = function() {
        throw new Error('[DMX Sandbox] WebSocket denied by permission policy');
      };
      try {
        Object.defineProperty(window, 'fetch', { value: _denyFetch, configurable: false });
        Object.defineProperty(window, 'XMLHttpRequest', { value: _denyXhr, configurable: false });
        Object.defineProperty(window, 'WebSocket', { value: _denyWs, configurable: false });
        Object.defineProperty(window, 'EventSource', { value: _denyWs, configurable: false });
      } catch (_) {}
    } else {
      try {
        Object.defineProperty(window, 'fetch', {
          value: function(url, init) {
            return _bridgeCall('net.fetch', { url: String(url || ''), init: init || null });
          },
          configurable: false
        });
      } catch (_) {}
    }

    if (!$hasStorage) {
      for (const k of ['localStorage', 'sessionStorage', 'indexedDB']) {
        try {
          Object.defineProperty(window, k, { get: function() { return undefined; }, configurable: false });
        } catch (_) {}
      }
    }

    const _GM_addStyle = function(cssText) {
      return _bridgeCall('dom.write', { op: 'addStyle', css: String(cssText || '') });
    };
    const _GM_getValue = function(key, defaultValue) {
      return _bridgeCall('storage.get', { key: String(key) }).then(function(raw) {
        return raw === null || raw === undefined ? defaultValue : JSON.parse(raw);
      }).catch(function() { return defaultValue; });
    };
    const _GM_setValue = function(key, value) {
      return _bridgeCall('storage.set', { key: String(key), value: JSON.stringify(value) });
    };
    const _GM_deleteValue = function(key) {
      return _bridgeCall('storage.remove', { key: String(key) });
    };
    const _GM_listValues = function() {
      return _bridgeCall('storage.keys', {});
    };
    const _GM_log = function() {
      const args = Array.prototype.slice.call(arguments);
      return _bridgeCall('log', { args: args });
    };
    const _GM_info = Object.freeze({
      script: Object.freeze({ name: $scriptNameJson }),
      scriptHandler: 'DMX',
      version: '1.0'
    });

    window.GM_addStyle = _GM_addStyle;
    window.GM_getValue = _GM_getValue;
    window.GM_setValue = _GM_setValue;
    window.GM_deleteValue = _GM_deleteValue;
    window.GM_listValues = _GM_listValues;
    window.GM_log = _GM_log;
    window.GM_info = _GM_info;
    window.unsafeWindow = window;
    window.dmxBridge = Object.freeze({
      domRead: function(op, selector) { return _bridgeCall('dom.read', { op: op, selector: selector || '' }); },
      domWrite: function(op, payload) { return _bridgeCall('dom.write', Object.assign({ op: op }, payload || {})); },
      fetch: function(url, init) { return _bridgeCall('net.fetch', { url: String(url || ''), init: init || null }); },
      getCookies: function() { return _bridgeCall('cookies.get', {}); },
      setCookie: function(value) { return _bridgeCall('cookies.set', { value: String(value || '') }); },
      storageGet: _GM_getValue,
      storageSet: _GM_setValue,
      storageRemove: _GM_deleteValue,
      storageKeys: _GM_listValues
    });

    // Execute user code as a Blob script inside the isolated CSP realm without
    // string-interpolating into an IIFE or enabling unsafe-eval.
    const _blob = new Blob([String(ev.data.code || '')], { type: 'text/javascript' });
    const _blobUrl = URL.createObjectURL(_blob);
    const _s = document.createElement('script');
    _s.src = _blobUrl;
    _s.onload = _s.onerror = function() {
      try { URL.revokeObjectURL(_blobUrl); } catch (_) {}
    };
    (document.head || document.documentElement).appendChild(_s);
  }

  window.addEventListener('message', _onInit);
})();
</script>
</body>
</html>
''';
    final encodedSrcdoc = jsonEncode(srcdocHtml);

    return '''
if (!window['$marker']) {
  window['$marker'] = true;
  (function() {
    'use strict';
    const _gmPrefix = $storagePrefix;
    const _userCode = $encodedCode;
    const _initToken = $initTokenJson;
    const _mc = new MessageChannel();

    _mc.port1.onmessage = function(ev) {
      const req = (ev && ev.data) || {};
      const reqId = req.id;
      const method = req.method;
      const params = req.params || {};

      function reply(ok, payload) {
        try {
          _mc.port1.postMessage({
            id: reqId,
            ok: ok,
            result: ok ? payload : undefined,
            error: ok ? undefined : String(payload || 'Bridge error')
          });
        } catch (_) {}
      }

      try {
        switch (method) {
          case 'log':
            console.log('[UserScript:' + $scriptNameJson + ']', ...(Array.isArray(params.args) ? params.args : []));
            return reply(true, null);
          case 'dom.read':
            if (!$hasDomRead) return reply(false, 'Permission denied: domRead');
            if (params.op === 'title') return reply(true, document.title || '');
            if (params.op === 'url') return reply(true, typeof location !== 'undefined' ? location.href : '');
            if (params.op === 'queryText') {
              const el = document.querySelector(String(params.selector || ''));
              return reply(true, el ? (el.textContent || '') : null);
            }
            return reply(false, 'Unsupported dom.read op');
          case 'dom.write':
            if (!$hasDomWrite) return reply(false, 'Permission denied: domWrite');
            if (params.op === 'addStyle') {
              const s = document.createElement('style');
              s.textContent = String(params.css || '');
              const root = document.head || document.documentElement;
              if (root) root.appendChild(s);
              return reply(true, true);
            }
            if (params.op === 'write') {
              document.write(String(params.html || ''));
              return reply(true, true);
            }
            if (params.op === 'setText') {
              const el = document.querySelector(String(params.selector || ''));
              if (el) el.textContent = String(params.text || '');
              return reply(true, Boolean(el));
            }
            return reply(false, 'Unsupported dom.write op');
          case 'net.fetch':
            if (!$hasNetwork) return reply(false, 'Permission denied: network');
            return Promise.resolve(window.fetch(String(params.url || ''), params.init || undefined))
              .then(function(res) {
                return res.text().then(function(body) {
                  reply(true, { status: res.status, ok: res.ok, body: body });
                });
              })
              .catch(function(err) { reply(false, String(err)); });
          case 'cookies.get':
            if (!$hasCookies) return reply(false, 'Permission denied: cookies');
            return reply(true, document.cookie || '');
          case 'cookies.set':
            if (!$hasCookies) return reply(false, 'Permission denied: cookies');
            document.cookie = String(params.value || '');
            return reply(true, true);
          case 'storage.get':
            if (!$hasStorage) return reply(false, 'Permission denied: storage');
            return reply(true, window.localStorage.getItem(_gmPrefix + String(params.key || '')));
          case 'storage.set':
            if (!$hasStorage) return reply(false, 'Permission denied: storage');
            window.localStorage.setItem(_gmPrefix + String(params.key || ''), String(params.value || ''));
            return reply(true, true);
          case 'storage.remove':
            if (!$hasStorage) return reply(false, 'Permission denied: storage');
            window.localStorage.removeItem(_gmPrefix + String(params.key || ''));
            return reply(true, true);
          case 'storage.keys':
            if (!$hasStorage) return reply(false, 'Permission denied: storage');
            const keys = [];
            for (let i = 0; i < window.localStorage.length; i++) {
              const k = window.localStorage.key(i);
              if (k && k.indexOf(_gmPrefix) === 0) keys.push(k.slice(_gmPrefix.length));
            }
            return reply(true, keys);
          default:
            return reply(false, 'Forbidden bridge method: ' + String(method));
        }
      } catch (err) {
        return reply(false, String(err));
      }
    };

    const _mountSandbox = function() {
      const _iframe = document.createElement('iframe');
      _iframe.setAttribute('sandbox', 'allow-scripts');
      _iframe.setAttribute('referrerpolicy', 'no-referrer');
      _iframe.style.cssText = 'display:none!important;width:0!important;height:0!important;border:0!important;position:absolute!important;';
      _iframe.addEventListener('load', function() {
        try {
          _iframe.contentWindow.postMessage(
            { type: 'dmx-sandbox-init', token: _initToken, code: _userCode },
            '*',
            [_mc.port2]
          );
        } catch (e) {
          console.error('[DMX UserScript Sandbox Init Error] ' + $scriptNameJson + ':', e);
        }
      }, { once: true });
      _iframe.srcdoc = $encodedSrcdoc;
      const _root = document.head || document.documentElement || document.body;
      if (_root) _root.appendChild(_iframe);
    };

    if ($deferIdle && typeof window.requestIdleCallback === 'function') {
      window.requestIdleCallback(_mountSandbox, { timeout: 2000 });
    } else if ($deferIdle) {
      window.setTimeout(_mountSandbox, 150);
    } else {
      _mountSandbox();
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
