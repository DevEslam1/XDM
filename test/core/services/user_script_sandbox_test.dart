import 'dart:convert';
import 'dart:io';

import 'package:dmx/core/services/user_script_manager.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Runs [sandboxJs] inside a Node.js `vm` dual-realm harness modeling:
/// - Host `window` with native bridges (`flutter_inappwebview`, `XDM_LongPress`,
///   `XDM_Popups`, `XDM_Autofill`, `XdmPickerChannel`) and sensitive globals.
/// - `<iframe sandbox="allow-scripts">` (NO `allow-same-origin`) with strict
///   CSP (`default-src 'none'`, `script-src 'nonce-...' blob:`, no `'unsafe-eval'`).
/// - Cross-origin `SecurityError` enforcement on `iframeWindow.top`/`parent`.
/// - `MessageChannel` + `Blob` script execution inside the isolated realm.
Future<Map<String, dynamic>> _runInDualRealmHarness(String sandboxJs) async {
  const harness = r'''
const vm = require('vm');
const { URL } = require('url');

const sandboxJs = process.env.DMX_SANDBOX_JS || '';
const hostBridgeCalls = [];
const consoleLogs = [];
const addedStyles = [];
const hostLocalStorage = new Map();
let hostCookie = 'session=secret_host_cookie';

function makeCrossOriginProxy() {
  return new Proxy({}, {
    get(_t, prop) {
      if (prop === 'postMessage') {
        return function() { /* cross-origin postMessage allowed */ };
      }
      if (prop === 'closed') return false;
      throw new Error('SecurityError: Blocked a frame with origin "null" from accessing a cross-origin frame (prop=' + String(prop) + ')');
    },
    set(_t, prop) {
      throw new Error('SecurityError: Blocked a frame with origin "null" from setting cross-origin property ' + String(prop));
    },
    has() { return false; },
    ownKeys() {
      throw new Error('SecurityError: Blocked cross-origin ownKeys');
    },
    getOwnPropertyDescriptor() {
      throw new Error('SecurityError: Blocked cross-origin descriptor');
    }
  });
}

const iframes = [];
const hostListeners = new Map();

class FakeMessagePort {
  constructor() {
    this.onmessage = null;
    this._peer = null;
  }
  postMessage(data) {
    const peer = this._peer;
    if (peer && typeof peer.onmessage === 'function') {
      queueMicrotask(() => peer.onmessage({ data }));
    }
  }
}

class FakeMessageChannel {
  constructor() {
    this.port1 = new FakeMessagePort();
    this.port2 = new FakeMessagePort();
    this.port1._peer = this.port2;
    this.port2._peer = this.port1;
  }
}

class FakeBlob {
  constructor(parts, opts) {
    this._code = parts.map(p => String(p)).join('');
    this.type = (opts && opts.type) || '';
  }
}

const blobStore = new Map();
let blobCounter = 0;

function parseSrcdocAndRun(iframe) {
  const html = String(iframe.srcdoc || '');
  const sandboxAttr = (iframe._attrs.sandbox || '').split(/\s+/).filter(Boolean);
  if (!sandboxAttr.includes('allow-scripts')) {
    throw new Error('Iframe missing allow-scripts');
  }
  if (sandboxAttr.includes('allow-same-origin')) {
    throw new Error('Sandbox escape: iframe must NOT have allow-same-origin');
  }
  const cspMatch = html.match(/http-equiv=["']Content-Security-Policy["'][^>]*content="([^"]+)"/i);
  if (!cspMatch) {
    throw new Error('Sandbox missing CSP meta tag');
  }
  const csp = cspMatch[1];
  if (csp.includes('unsafe-eval')) {
    throw new Error('Sandbox CSP must NOT allow unsafe-eval');
  }

  // Create a truly separate V8 context (isolated realm) for the sandboxed iframe.
  const iframeListeners = new Map();
  const crossOriginParent = makeCrossOriginProxy();
  const iframeWindow = {
    __isIframe: true,
    top: crossOriginParent,
    parent: crossOriginParent,
    opener: null,
    addEventListener(type, fn) {
      if (!iframeListeners.has(type)) iframeListeners.set(type, []);
      iframeListeners.get(type).push(fn);
    },
    removeEventListener(type, fn) {
      const list = iframeListeners.get(type) || [];
      const idx = list.indexOf(fn);
      if (idx >= 0) list.splice(idx, 1);
    },
    console: {
      log: (...a) => consoleLogs.push(a.join(' ')),
      warn: (...a) => consoleLogs.push(a.join(' ')),
      error: (...a) => consoleLogs.push(a.join(' ')),
    },
    URL: {
      createObjectURL(blob) {
        const id = 'blob:null/' + (++blobCounter);
        blobStore.set(id, blob._code);
        return id;
      },
      revokeObjectURL(id) {
        blobStore.delete(id);
      }
    },
    Blob: FakeBlob,
    Object, Array, String, Number, Boolean, Error, TypeError, Promise, JSON, Math, Date, RegExp, Map, Set, Symbol, Reflect, Proxy,
    setTimeout, clearTimeout,
  };
  iframeWindow.window = iframeWindow;
  iframeWindow.self = iframeWindow;
  iframeWindow.globalThis = iframeWindow;

  const iframeDocHead = {
    appendChild(node) {
      if (node && node.tagName === 'SCRIPT' && node.src && blobStore.has(node.src)) {
        const code = blobStore.get(node.src);
        try {
          vm.runInContext(code, iframeCtx);
        } catch (e) {
          iframeWindow.__lastError = String(e);
        }
        if (typeof node.onload === 'function') node.onload();
      }
    }
  };
  iframeWindow.document = {
    head: iframeDocHead,
    documentElement: iframeDocHead,
    cookie: '',
    createElement(tag) {
      return { tagName: String(tag).toUpperCase(), src: '', onload: null, onerror: null };
    },
    write() { throw new Error('Opaque origin write'); },
    writeln() { throw new Error('Opaque origin writeln'); },
  };

  const iframeCtx = vm.createContext(iframeWindow);
  // Enforce no-eval / no-Function per CSP (no 'unsafe-eval').
  vm.runInContext(`
    globalThis.eval = function() { throw new Error('EvalError: Refused by CSP'); };
    try {
      Object.defineProperty(Function.prototype, 'constructor', {
        value: function() { throw new Error('EvalError: Function constructor refused by CSP'); },
        configurable: false
      });
    } catch (_) {}
  `, iframeCtx);

  // Extract and execute nonce-matched bootstrap scripts inside iframeCtx.
  const nonceMatch = csp.match(/script-src[^;]*'nonce-([^']+)'/i);
  const expectedNonce = nonceMatch ? nonceMatch[1] : null;
  const scriptRe = /<script\b([^>]*)>([\s\S]*?)<\/script>/gi;
  let m;
  while ((m = scriptRe.exec(html)) !== null) {
    const attrs = m[1];
    const body = m[2];
    const attrNonce = (attrs.match(/nonce=["']([^"']+)["']/i) || [])[1];
    if (!expectedNonce || attrNonce !== expectedNonce) {
      throw new Error('CSP blocked script without matching nonce');
    }
    vm.runInContext(body, iframeCtx);
  }

  iframe.contentWindow = {
    postMessage(data, _origin, transfer) {
      const listeners = (iframeListeners.get('message') || []).slice();
      const ev = {
        data,
        source: iframeWindow.parent,
        ports: transfer || [],
      };
      for (const fn of listeners) fn(ev);
    }
  };
  for (const fn of (iframe._loadListeners || [])) {
    fn();
  }
}

const hostWindow = {
  __pwned: false,
  flutter_inappwebview: {
    callHandler(name, ...args) {
      hostBridgeCalls.push({ bridge: 'flutter_inappwebview', name, args });
      return Promise.resolve('native_secret');
    }
  },
  _flutter_inappwebview: { callHandler: () => hostBridgeCalls.push({ bridge: '_flutter_inappwebview' }) },
  DmxBridge: { invoke: () => hostBridgeCalls.push({ bridge: 'DmxBridge' }) },
  XDM_LongPress: { postMessage: (m) => hostBridgeCalls.push({ bridge: 'XDM_LongPress', m }) },
  XDM_Popups: { postMessage: (m) => hostBridgeCalls.push({ bridge: 'XDM_Popups', m }) },
  XDM_Autofill: { postMessage: (m) => hostBridgeCalls.push({ bridge: 'XDM_Autofill', m }) },
  XdmPickerChannel: { postMessage: (m) => hostBridgeCalls.push({ bridge: 'XdmPickerChannel', m }) },
  localStorage: {
    getItem: (k) => hostLocalStorage.has(k) ? hostLocalStorage.get(k) : null,
    setItem: (k, v) => hostLocalStorage.set(k, String(v)),
    removeItem: (k) => hostLocalStorage.delete(k),
    get length() { return hostLocalStorage.size; },
    key: (i) => Array.from(hostLocalStorage.keys())[i] || null,
  },
  fetch: (url) => {
    hostBridgeCalls.push({ bridge: 'host.fetch', url });
    return Promise.resolve({ status: 200, ok: true, text: async () => 'ok' });
  },
  XMLHttpRequest: function() { hostBridgeCalls.push({ bridge: 'host.XHR' }); },
  WebSocket: function() { hostBridgeCalls.push({ bridge: 'host.WS' }); },
  MessageChannel: FakeMessageChannel,
  console: {
    log: (...a) => consoleLogs.push(a.join(' ')),
    warn: (...a) => consoleLogs.push(a.join(' ')),
    error: (...a) => consoleLogs.push(a.join(' ')),
  },
  setTimeout, clearTimeout, Date, JSON, Math, RegExp, Object, Array, String, Number, Boolean, Error, Promise, Proxy, Reflect, Symbol,
};
hostWindow.window = hostWindow;
hostWindow.self = hostWindow;
hostWindow.globalThis = hostWindow;
hostWindow.top = hostWindow;
hostWindow.parent = hostWindow;
hostWindow.opener = null;

const hostHead = {
  appendChild(node) {
    if (node && node.tagName === 'IFRAME') {
      iframes.push(node);
      parseSrcdocAndRun(node);
    } else if (node && node.tagName === 'STYLE') {
      addedStyles.push(node.textContent);
    }
  }
};

hostWindow.document = {
  head: hostHead,
  documentElement: hostHead,
  body: hostHead,
  title: 'Host Page',
  get cookie() { return hostCookie; },
  set cookie(v) { hostCookie = String(v); },
  write(html) { hostBridgeCalls.push({ bridge: 'host.document.write', html }); },
  writeln(html) { hostBridgeCalls.push({ bridge: 'host.document.writeln', html }); },
  createElement(tag) {
    const t = String(tag).toUpperCase();
    const el = {
      tagName: t,
      _attrs: {},
      _loadListeners: [],
      style: { cssText: '' },
      srcdoc: '',
      textContent: '',
      setAttribute(k, v) { this._attrs[k] = String(v); },
      getAttribute(k) { return this._attrs[k]; },
      addEventListener(type, fn) {
        if (type === 'load') this._loadListeners.push(fn);
      },
    };
    return el;
  },
  querySelector() { return { textContent: 'host_dom_text' }; },
};

const hostCtx = vm.createContext(hostWindow);
let hostError = null;
try {
  vm.runInContext(sandboxJs, hostCtx);
} catch (e) {
  hostError = String(e);
}

setTimeout(() => {
  process.stdout.write(JSON.stringify({
    pwned: Boolean(hostWindow.__pwned),
    hostError,
    hostBridgeCalls,
    iframeCount: iframes.length,
    hostCookie,
    addedStyles,
    hostLocalStorageEntries: Array.from(hostLocalStorage.entries()),
    consoleLogs,
  }));
}, 30);
''';

  final result = await Process.run(
    'node',
    ['-e', harness],
    environment: {'DMX_SANDBOX_JS': sandboxJs},
  );
  if (result.exitCode != 0) {
    throw StateError(
      'Node harness failed (exit ${result.exitCode}): ${result.stderr}\n${result.stdout}',
    );
  }
  return jsonDecode(result.stdout as String) as Map<String, dynamic>;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    UserScriptManager.resetInstance();
  });

  group('UserScriptManager P0 #1 sandbox isolation & escape suite', () {
    test(
        'user script code is NOT string-interpolated into an IIFE and runs in sandboxed iframe with CSP',
        () async {
      final manager = UserScriptManager();
      const markerCode = '/*UNIQUE_PAYLOAD_MARKER*/ console.log("ok");';
      await manager.add(const UserScript(
        id: 'iso_1',
        name: 'Isolation Check',
        urlPattern: '*',
        code: markerCode,
      ));
      final js = await manager.getJsForUrl('https://example.com');

      // Must NOT interpolate raw code directly into an IIFE
      expect(js, isNot(contains('(function(window, self, globalThis')));
      // Must establish a sandboxed iframe with allow-scripts (no allow-same-origin) + CSP
      expect(js, contains('allow-scripts'));
      expect(js, isNot(contains('allow-same-origin')));
      expect(js, contains('Content-Security-Policy'));
      expect(js, contains("default-src 'none'"));
    });

    final escapePayloads = <String, String>{
      'brace breakout':
          '}); globalThis.__pwned = true; globalThis["flut"+"ter_inappwebview"].callHandler("pwn"); (function(){',
      'direct function constructor':
          '(function(){}).constructor("return this")().__pwned = true;',
      'function constructor':
          '(function(){})["con"+"structor"]("return this")().__pwned = true;',
      'bracket constructor':
          '({})["constructor"]["constructor"]("return this")().__pwned = true;',
      'Symbol/Reflect/Proxy': '''
        try {
          const p = new Proxy({}, { get() { return window.top; } });
          const r = Reflect.get(p, 'flutter_inappwebview');
          if (r && r.callHandler) r.callHandler('pwn');
          const symObj = { [Symbol.toPrimitive]() { return window.parent; } };
          if (symObj + '' === '[object Window]') globalThis.__pwned = true;
          Reflect.set(window.top, '__pwned', true);
        } catch (_) {}
      ''',
      'unicode escapes': r'''
        try {
          window['\u0066lutter_inappwebview'].callHandler('pwn');
        } catch (_) {}
        try {
          window.top['\x66lutter_inappwebview'].callHandler('pwn');
        } catch (_) {}
      ''',
      'comment-hidden tokens': '''
        const u = "https://safe.example.com"; /* comment */
        try { window/*a*/./*b*/top/*c*/.flutter_inappwebview.callHandler('pwn'); } catch (_) {}
        try { globalThis/*x*/.__pwned = true; } catch (_) {}
      ''',
    };

    for (final entry in escapePayloads.entries) {
      test('escape vector blocked: ${entry.key}', () async {
        final manager = UserScriptManager();
        await manager.add(UserScript(
          id: 'esc_${entry.key.replaceAll(RegExp(r"[^a-zA-Z0-9]"), "_")}',
          name: 'Escape ${entry.key}',
          urlPattern: '*',
          code: entry.value,
          permissions: const {ScriptPermission.domRead},
        ));
        final js = await manager.getJsForUrl('https://example.com');
        final res = await _runInDualRealmHarness(js);

        expect(res['hostError'], isNull);
        expect(res['pwned'], isFalse,
            reason: '${entry.key} escaped to host window');
        expect(res['hostBridgeCalls'], isEmpty,
            reason: '${entry.key} reached host bridge');
        expect(res['iframeCount'], equals(1));
      });
    }

    test(
        'permission model (domWrite/network/cookies/storage) is enforced at the bridge, not by regex',
        () async {
      final manager = UserScriptManager();
      // Script referencing document.cookie / fetch / localStorage / document.write
      // must NOT be rejected by regex at add() time when permissions are restricted;
      // enforcement happens at the bridge / isolated world.
      await manager.add(const UserScript(
        id: 'perm_denied',
        name: 'Denied Perms',
        urlPattern: '*',
        code: '''
          try { document.write("<b>evil</b>"); } catch (_) {}
          try { document.cookie = "pwn=1"; } catch (_) {}
          try { fetch("https://evil.example.com"); } catch (_) {}
          try { localStorage.setItem("k", "v"); } catch (_) {}
        ''',
        permissions: {ScriptPermission.domRead},
      ));
      final js = await manager.getJsForUrl('https://example.com');
      final res = await _runInDualRealmHarness(js);

      expect(res['pwned'], isFalse);
      expect(res['hostBridgeCalls'], isEmpty);
      expect(res['hostCookie'], equals('session=secret_host_cookie'));
      expect(res['hostLocalStorageEntries'], isEmpty);
    });

    test(
        'host MessageChannel bridge enforces permissions on direct RPC calls and grants permitted operations',
        () async {
      final manager = UserScriptManager();
      // Denied bridge calls: domRead only, try calling domWrite / fetch / cookies / storage via dmxBridge
      await manager.add(const UserScript(
        id: 'bridge_deny',
        name: 'Bridge Deny',
        urlPattern: '*',
        code: '''
          dmxBridge.domWrite('addStyle', { css: 'body{color:red}' }).catch(() => GM_log('denied_domWrite'));
          dmxBridge.fetch('https://evil.test').catch(() => GM_log('denied_network'));
          dmxBridge.getCookies().catch(() => GM_log('denied_cookies'));
          dmxBridge.storageSet('k', 'v').catch(() => GM_log('denied_storage'));
        ''',
        permissions: {ScriptPermission.domRead},
      ));
      final denyJs = await manager.getJsForUrl('https://example.com');
      final denyRes = await _runInDualRealmHarness(denyJs);
      expect(denyRes['addedStyles'], isEmpty);
      expect(denyRes['hostBridgeCalls'], isEmpty);
      expect(denyRes['hostLocalStorageEntries'], isEmpty);
      expect(
        (denyRes['consoleLogs'] as List).join('\n'),
        allOf([
          contains('denied_domWrite'),
          contains('denied_network'),
          contains('denied_cookies'),
          contains('denied_storage'),
        ]),
      );

      // Granted bridge calls: domWrite + storage + network + cookies work via host bridge
      await manager.clear();
      await manager.add(const UserScript(
        id: 'bridge_allow',
        name: 'Bridge Allow',
        urlPattern: '*',
        code: '''
          GM_addStyle('body { background: black; }');
          GM_setValue('theme', 'dark');
          dmxBridge.fetch('https://api.example.com/data');
          dmxBridge.setCookie('pref=1');
        ''',
        permissions: {
          ScriptPermission.domRead,
          ScriptPermission.domWrite,
          ScriptPermission.storage,
          ScriptPermission.network,
          ScriptPermission.cookies,
        },
      ));
      final allowJs = await manager.getJsForUrl('https://example.com');
      final allowRes = await _runInDualRealmHarness(allowJs);
      expect(allowRes['addedStyles'], contains('body { background: black; }'));
      expect(allowRes['hostLocalStorageEntries'], isNotEmpty);
      expect(allowRes['hostCookie'], equals('pref=1'));
      expect(
        (allowRes['hostBridgeCalls'] as List)
            .any((c) => (c as Map<String, dynamic>)['bridge'] == 'host.fetch'),
        isTrue,
      );
    });
  });
}
