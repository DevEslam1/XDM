import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:logging/logging.dart';
import '../../../core/services/redirect_guard.dart';
import '../../../core/services/user_script_manager.dart';
import '../../../core/services/youtube_service.dart';
import '../../settings/provider/settings_provider.dart';
import '../models/browser_tab.dart';
import 'ad_blocker_service.dart';
import 'fingerprint_manager.dart';

/// Handles WebScript injection orchestration for the XDM browser feature.
class ScriptInjector {
  static final _log = Logger('ScriptInjector');

  static const List<String> kMediaDomains = [
    'youtube.com',
    'youtu.be',
    'vimeo.com',
    'dailymotion.com',
    'tiktok.com',
    'facebook.com',
    'instagram.com',
    'twitch.tv',
    'bilibili.com',
    'ok.ru',
    'vk.com',
    'rumble.com',
    'bitchute.com',
    'soundcloud.com',
    'mixcloud.com',
    'streamable.com',
    'mp4upload.com',
    'doodstream',
    'ds2play.com',
    'dood',
    'filemoon',
    'voe',
    'vidmoly',
    'fembed',
    'streamtape',
    'mixdrop',
    'twitter.com',
    'x.com',
    'upstream',
    'videopress',
    'wistia',
    'sproutvideo',
    'brightcove',
    'jwplayer',
    'kaltura',
    'peertube',
  ];

  static const String kDesktopModeScript = '''
    (function() {
      try {
        var meta = document.querySelector('meta[name="viewport"]');
        if (!meta) {
          meta = document.createElement('meta');
          meta.name = 'viewport';
          var root = document.head || document.documentElement;
          if (root) root.appendChild(meta);
        }
        meta.content = 'width=1280, initial-scale=0.75, maximum-scale=3.0, user-scalable=yes';
        if (navigator.userAgent && navigator.userAgent.indexOf('Windows NT') !== -1) {
          Object.defineProperty(navigator, 'platform', { get: function() { return 'Win32'; }, configurable: true });
          if ('userAgentData' in navigator) {
            var brands = [
              { brand: 'Chromium', version: '134' },
              { brand: 'Google Chrome', version: '134' },
              { brand: 'Not:A-Brand', version: '24' }
            ];
            Object.defineProperty(navigator, 'userAgentData', {
              get: function() {
                return {
                  brands: brands,
                  mobile: false,
                  platform: 'Windows',
                  toJSON: function() { return { brands: brands, mobile: false, platform: 'Windows' }; },
                  getHighEntropyValues: function() {
                    return Promise.resolve({ brands: brands, mobile: false, platform: 'Windows', architecture: 'x86', bitness: '64', model: '' });
                  }
                };
              },
              configurable: true
            });
          }
        }
      } catch(e) {}
    })();
  ''';

  /// Real-time 1DM-style media sniffing script injected at document-start.
  static const String kMediaSnifferEarlyJs = r'''
    (function() {
      if (window.__dmxSnifferV2Installed) return;
      var _host = (window.location && window.location.hostname) ? window.location.hostname.toLowerCase() : '';
      var _path = (window.location && window.location.pathname) ? window.location.pathname.toLowerCase() : '';
      var _search = (window.location && window.location.search) ? window.location.search.toLowerCase() : '';
      if (_host === 'challenges.cloudflare.com' || _host.endsWith('.challenges.cloudflare.com') ||
          _host.endsWith('turnstile.com') || _host.endsWith('hcaptcha.com') ||
          _host.endsWith('recaptcha.net') || _host.endsWith('arkoselabs.com') ||
          _host.endsWith('funcaptcha.com') || _host.endsWith('geetest.com') ||
          _host.endsWith('datadome.co') || _host.endsWith('captcha-delivery.com') ||
          _host.endsWith('friendlycaptcha.com') ||
          _host === 'accounts.google.com' || _host.endsWith('.accounts.google.com') ||
          _host === 'accounts.youtube.com' || _host === 'myaccount.google.com' ||
          _host === 'apis.google.com' || _host === 'gds.google.com' || _host === 'ogs.google.com' ||
          _host === 'login.microsoftonline.com' || _host === 'login.live.com' || _host === 'account.live.com' ||
          _host === 'appleid.apple.com' || _host === 'idmsa.apple.com' ||
          _host.endsWith('auth0.com') || _host.endsWith('okta.com') ||
          _path.indexOf('/cdn-cgi/challenge-platform') !== -1 ||
      _path === '/sorry' || _path.indexOf('/sorry/') === 0 ||
      _path.indexOf('/recaptcha/') !== -1 ||
          _path.indexOf('/o/oauth2') !== -1 || _path.indexOf('/gsi/') !== -1 ||
          _search.indexOf('__cf_chl_') !== -1) {
        return;
      }
      window.__dmxSnifferV2Installed = true;

      var STREAM_EXT_RE = /\.(m3u8|mpd)(?:[?#]|$)/i;
      var TS_SEGMENT_RE = /\/[^/?#]+\.ts(?:[?#]|$)/i;
      var MP4_EXT_RE = /\.(mp4|m4v|webm|mkv)(?:[?#]|$)/i;

      function reportMedia(url, mime, label) {
        if (!url || typeof url !== 'string') return;
        if (url.startsWith('data:') || url.startsWith('javascript:') || url.startsWith('about:') || url.startsWith('chrome:')) return;
        
        var lower = url.toLowerCase();
        if (lower.endsWith('.png') || lower.endsWith('.jpg') || lower.endsWith('.jpeg') || 
            lower.endsWith('.gif') || lower.endsWith('.svg') || lower.endsWith('.webp') || 
            lower.endsWith('.ico') || lower.endsWith('.woff') || lower.endsWith('.woff2') || 
            lower.endsWith('.ttf') || lower.endsWith('.css') || lower.endsWith('.js')) {
          return;
        }

        try {
          if (window.flutter_inappwebview && window.flutter_inappwebview.callHandler) {
            window.flutter_inappwebview.callHandler('DMX_MediaDetected', JSON.stringify({
              url: url,
              mime: mime || '',
              label: label || 'Media Stream',
              pageTitle: document.title || '',
              pageUrl: location.href
            }));
          }
        } catch(e) {}
      }

      // 1. Hook HTMLMediaElement prototype
      try {
        var origPlay = HTMLMediaElement.prototype.play;
        HTMLMediaElement.prototype.play = function() {
          var src = this.currentSrc || this.src;
          if (src) reportMedia(src, this.getAttribute('type') || '', 'HTML5 Video/Audio');
          return origPlay.apply(this, arguments);
        };
      } catch(e) {}

      // 2. Hook URL.createObjectURL for Blob streams
      try {
        var origCreate = URL.createObjectURL;
        URL.createObjectURL = function(blob) {
          var url = origCreate.apply(this, arguments);
          if (blob && blob.type && (blob.type.indexOf('video') !== -1 || blob.type.indexOf('audio') !== -1 || blob.type.indexOf('mpegurl') !== -1)) {
            reportMedia(url, blob.type, 'Blob Stream (' + Math.round((blob.size || 0)/1024) + ' KB)');
          }
          return url;
        };
      } catch(e) {}

      var SEGMENT_EXT_RE = /\/[^/?#]+\.(?:ts|m4s)(?:[?#]|$)/i;

      // 3. Hook Fetch API for HLS / DASH / Media requests (including extensionless Content-Type)
      try {
        var origFetch = window.fetch;
        if (typeof origFetch === 'function') {
          window.fetch = function(input, init) {
            var url = typeof input === 'string' ? input : (input && input.url ? input.url : '');
            var reportedEarly = false;
            if (url && !url.startsWith('blob:')) {
              var uLower = url.toLowerCase();
              if (!SEGMENT_EXT_RE.test(uLower) && (STREAM_EXT_RE.test(uLower) || MP4_EXT_RE.test(uLower) || uLower.indexOf('googlevideo.com') !== -1)) {
                reportedEarly = true;
                reportMedia(url, uLower.indexOf('.m3u8') !== -1 ? 'application/x-mpegURL' : (uLower.indexOf('.mpd') !== -1 ? 'application/dash+xml' : 'video/mp4'), STREAM_EXT_RE.test(uLower) ? 'Adaptive Stream' : 'Direct Media');
              }
            }
            var promise = origFetch.apply(this, arguments);
            if (!reportedEarly && promise && typeof promise.then === 'function') {
              promise.then(function(res) {
                try {
                  if (!res || !res.headers) return;
                  var ct = (res.headers.get('content-type') || '').toLowerCase();
                  var finalUrl = (res.url || url || '');
                  if (!finalUrl || finalUrl.startsWith('blob:') || SEGMENT_EXT_RE.test(finalUrl.toLowerCase())) return;
                  if (ct.indexOf('mpegurl') !== -1 || ct.indexOf('dash+xml') !== -1 || ct.indexOf('video/') === 0 || ct.indexOf('audio/') === 0) {
                    var lbl = ct.indexOf('mpegurl') !== -1 ? 'HLS Stream' : (ct.indexOf('dash+xml') !== -1 ? 'DASH Stream' : 'Media Stream');
                    reportMedia(finalUrl, ct.split(';')[0].trim(), lbl);
                  }
                } catch(_) {}
              }).catch(function() {});
            }
            return promise;
          };
        }
      } catch(e) {}

      // 4. Hook XMLHttpRequest for HLS / DASH / Media requests
      try {
        var origOpen = XMLHttpRequest.prototype.open;
        XMLHttpRequest.prototype.open = function(method, url) {
          if (url && typeof url === 'string' && !url.startsWith('blob:')) {
            var uLower = url.toLowerCase();
            if (!SEGMENT_EXT_RE.test(uLower) && (STREAM_EXT_RE.test(uLower) || MP4_EXT_RE.test(uLower))) {
              reportMedia(url, uLower.indexOf('.m3u8') !== -1 ? 'application/x-mpegURL' : (uLower.indexOf('.mpd') !== -1 ? 'application/dash+xml' : 'video/mp4'), 'XHR Stream');
            }
          }
          return origOpen.apply(this, arguments);
        };
      } catch(e) {}

      // 5. Hook EME requestMediaKeySystemAccess for honest DRM detection
      try {
        if (navigator && navigator.requestMediaKeySystemAccess) {
          var origRmk = navigator.requestMediaKeySystemAccess.bind(navigator);
          navigator.requestMediaKeySystemAccess = function() {
            window.__dmxDrmDetected = true;
            return origRmk.apply(navigator, arguments);
          };
        }
      } catch(e) {}
    })();
  ''';

  /// Anti-adblock and window.open popup defuser.
  static const String kWindowOpenDefuserJs = '''
    (function() {
      if (window.__dmxWindowOpenDefuserInstalled) return;
      var _host = (window.location && window.location.hostname) ? window.location.hostname.toLowerCase() : '';
      var _path = (window.location && window.location.pathname) ? window.location.pathname.toLowerCase() : '';
      var _search = (window.location && window.location.search) ? window.location.search.toLowerCase() : '';
      if (_host === 'challenges.cloudflare.com' || _host.endsWith('.challenges.cloudflare.com') ||
          _host.endsWith('turnstile.com') || _host.endsWith('hcaptcha.com') ||
          _host.endsWith('recaptcha.net') || _host.endsWith('arkoselabs.com') ||
          _host.endsWith('funcaptcha.com') || _host.endsWith('geetest.com') ||
          _host.endsWith('datadome.co') || _host.endsWith('captcha-delivery.com') ||
          _host.endsWith('friendlycaptcha.com') ||
          _host === 'accounts.google.com' || _host.endsWith('.accounts.google.com') ||
          _host === 'drive.google.com' || _host === 'drive.usercontent.google.com' || _host === 'docs.google.com' ||
          _host === 'accounts.youtube.com' || _host === 'myaccount.google.com' ||
          _host === 'apis.google.com' || _host === 'gds.google.com' || _host === 'ogs.google.com' ||
          _host === 'login.microsoftonline.com' || _host === 'login.live.com' || _host === 'account.live.com' ||
          _host === 'appleid.apple.com' || _host === 'idmsa.apple.com' ||
          _host.endsWith('auth0.com') || _host.endsWith('okta.com') ||
          _path.indexOf('/cdn-cgi/challenge-platform') !== -1 ||
      _path === '/sorry' || _path.indexOf('/sorry/') === 0 ||
      _path.indexOf('/recaptcha/') !== -1 ||
          _path.indexOf('/o/oauth2') !== -1 || _path.indexOf('/gsi/') !== -1 ||
          _search.indexOf('__cf_chl_') !== -1) {
        return;
      }
      window.__dmxWindowOpenDefuserInstalled = true;
      try {
        var originalOpen = window.open;
        window.open = function(url, target, features) {
          if (url && typeof url === 'string' && url.trim() !== '' && url !== 'about:blank') {
            try {
              var u = new URL(url, window.location.href);
              var host = u.hostname.toLowerCase();
              var dyn = window.__xdmDynamicAdDomains || [];
              for (var i = 0; i < dyn.length; i++) {
                var d = dyn[i];
                if (host === d || host.endsWith('.' + d)) {
                  if (window.flutter_inappwebview && window.flutter_inappwebview.callHandler) {
                    window.flutter_inappwebview.callHandler('XDM_Popups', url);
                  }
                  return null;
                }
              }
            } catch(e) {}
          }
          if (!navigator.userActivation || navigator.userActivation.isActive) {
            return originalOpen.apply(this, arguments);
          }
          try {
            if (window.flutter_inappwebview && window.flutter_inappwebview.callHandler) {
              window.flutter_inappwebview.callHandler('XDM_Popups', url || '');
            }
          } catch(e) {}
          return null;
        };
      } catch(e) {}
    })();
  ''';

  /// High-quality, smart Dark Mode CSS engine for web pages.
  static String buildForceDarkCss() => '''
    :root {
      color-scheme: dark !important;
    }
    html.xdm-dark-applied {
      filter: invert(1) hue-rotate(180deg) !important;
      background-color: #121212 !important;
    }
    html.xdm-dark-applied body {
      background-color: #121212 !important;
      color: #e0e0e0 !important;
    }
    /* Preserve natural appearance of multimedia, embedded objects, canvases and photos */
    html.xdm-dark-applied img,
    html.xdm-dark-applied video,
    html.xdm-dark-applied iframe,
    html.xdm-dark-applied canvas,
    html.xdm-dark-applied svg,
    html.xdm-dark-applied [style*="background-image"] {
      filter: invert(1) hue-rotate(180deg) !important;
    }
    /* Prevent double inversion on nested media */
    html.xdm-dark-applied img img,
    html.xdm-dark-applied video video,
    html.xdm-dark-applied iframe iframe {
      filter: none !important;
    }
    /* Darken scrollbars */
    ::-webkit-scrollbar {
      background-color: #1a1a1a !important;
      color: #b2b2b2 !important;
    }
    ::-webkit-scrollbar-thumb {
      background-color: #333333 !important;
    }
  ''';

  /// Smart Dark Mode script that dynamically detects background luminance and
  /// only inverts light pages while leaving already-dark pages untouched.
  static String buildSmartForceDarkScript() {
    final css = buildForceDarkCss();
    final jsonCss = jsonEncode(css);
    return '''
(function() {
  if (window.__xdmForceDarkRunning) {
    if (typeof window.__xdmApplySmartDark === 'function') {
      window.__xdmApplySmartDark();
    }
    return;
  }
  window.__xdmForceDarkRunning = true;

  var STYLE_ID = 'xdm-force-dark';

  function parseRgb(colorStr) {
    if (!colorStr || colorStr === 'transparent' || colorStr === 'inherit') return null;
    var m = colorStr.match(/rgba?\\((\\d+),\\s*(\\d+),\\s*(\\d+)(?:,\\s*([\\d.]+))?\\)/i);
    if (!m) return null;
    var r = parseInt(m[1], 10);
    var g = parseInt(m[2], 10);
    var b = parseInt(m[3], 10);
    var a = m[4] !== undefined ? parseFloat(m[4]) : 1.0;
    if (a < 0.1) return null;
    return { r: r, g: g, b: b, a: a };
  }

  function getLuminance(rgb) {
    return 0.299 * rgb.r + 0.587 * rgb.g + 0.114 * rgb.b;
  }

  function isPageAlreadyDark() {
    try {
      var htmlStyle = window.getComputedStyle(document.documentElement);
      var bodyStyle = document.body ? window.getComputedStyle(document.body) : null;

      var htmlBg = parseRgb(htmlStyle.backgroundColor);
      if (htmlBg && getLuminance(htmlBg) < 130) {
        return true;
      }

      if (bodyStyle) {
        var bodyBg = parseRgb(bodyStyle.backgroundColor);
        if (bodyBg && getLuminance(bodyBg) < 130) {
          return true;
        }
      }

      if ((!htmlBg || htmlBg.a < 0.5) && (!bodyStyle || !parseRgb(bodyStyle.backgroundColor))) {
        var mainEl = document.querySelector('main, #app, #root, #__next, .app, #content, body > div:first-child');
        if (mainEl) {
          var mainBg = parseRgb(window.getComputedStyle(mainEl).backgroundColor);
          if (mainBg && getLuminance(mainBg) < 130) {
            return true;
          }
        }
      }

      if (bodyStyle) {
        var textColor = parseRgb(bodyStyle.color);
        if (textColor && getLuminance(textColor) > 190) {
          var bBg = parseRgb(bodyStyle.backgroundColor) || htmlBg;
          if (!bBg || getLuminance(bBg) < 150) {
            return true;
          }
        }
      }

      return false;
    } catch (e) {
      return false;
    }
  }

  function applySmartDark() {
    var style = document.getElementById(STYLE_ID);
    if (!style) {
      style = document.createElement('style');
      style.id = STYLE_ID;
      style.textContent = $jsonCss;
      var root = document.head || document.documentElement;
      if (root) root.appendChild(style);
    }

    if (isPageAlreadyDark()) {
      document.documentElement.classList.remove('xdm-dark-applied');
    } else {
      document.documentElement.classList.add('xdm-dark-applied');
    }
  }

  window.__xdmApplySmartDark = applySmartDark;
  applySmartDark();

  if (document.readyState === 'loading') {
    document.addEventListener('DOMContentLoaded', applySmartDark);
  }
  window.addEventListener('load', applySmartDark);

  try {
    if (window.__xdmForceDarkObserver) {
      try { window.__xdmForceDarkObserver.disconnect(); } catch(e) {}
    }
    var rafScheduled = false;
    var observer = new MutationObserver(function() {
      if (!window.__xdmForceDarkRunning || rafScheduled) return;
      rafScheduled = true;
      (window.requestAnimationFrame || setTimeout)(function() {
        rafScheduled = false;
        if (window.__xdmForceDarkRunning) applySmartDark();
      }, 16);
    });
    window.__xdmForceDarkObserver = observer;
    if (document.body) {
      observer.observe(document.body, { attributes: true, attributeFilter: ['class', 'style', 'data-theme', 'theme'] });
    } else {
      document.addEventListener('DOMContentLoaded', function() {
        if (document.body && window.__xdmForceDarkRunning) {
          observer.observe(document.body, { attributes: true, attributeFilter: ['class', 'style', 'data-theme', 'theme'] });
        }
      });
    }
  } catch(e) {}
})();
''';
  }

  /// Script to remove force dark mode styles and classes cleanly.
  static String buildRemoveForceDarkScript() => '''
(function() {
  window.__xdmForceDarkRunning = false;
  if (window.__xdmForceDarkObserver) {
    try { window.__xdmForceDarkObserver.disconnect(); } catch(e) {}
    window.__xdmForceDarkObserver = null;
  }
  var s = document.getElementById('xdm-force-dark');
  if (s) s.remove();
  document.documentElement.classList.remove('xdm-dark-applied');
})();
''';

  /// CSS that hides all `<img>` and `<picture>` elements (image blocking).
  static String buildBlockImagesCss() => '''
    img, picture { display: none !important; }
  ''';

  /// Injects saved form data into inputs that match stored field name or id.
  static String buildAutofillScript(Map<String, String> fields) {
    if (fields.isEmpty) return '';
    final buf = StringBuffer()
      ..writeln('(function() {')
      ..writeln('  function xdmFill() {')
      ..writeln('    var data = ${jsonEncode(fields)};')
      ..writeln(
          '    document.querySelectorAll("input, textarea").forEach(function(el) {')
      ..writeln('      if (el.disabled || el.readOnly) return;')
      ..writeln('      var name = (el.name || el.id || "").toLowerCase();')
      ..writeln('      var hit = null;')
      ..writeln('      Object.keys(data).forEach(function(k) {')
      ..writeln('        if (k.toLowerCase() === name) hit = data[k];')
      ..writeln('      });')
      ..writeln('      if (hit == null) return;')
      ..writeln('      var tag = el.tagName.toLowerCase();')
      ..writeln('      if (tag === "textarea") { el.value = hit; }')
      ..writeln(
          '      else if (el.type === "email" || el.type === "text" || el.type === "tel" || el.type === "url" || el.type === "search") { el.value = hit; }')
      ..writeln('      else return;')
      ..writeln(
          '      el.dispatchEvent(new Event("input", { bubbles: true }));')
      ..writeln(
          '      el.dispatchEvent(new Event("change", { bubbles: true }));')
      ..writeln('    });')
      ..writeln('  }')
      ..writeln('  if (document.readyState === "loading") {')
      ..writeln('    document.addEventListener("DOMContentLoaded", xdmFill);')
      ..writeln('  } else { xdmFill(); }')
      ..writeln('  setTimeout(xdmFill, 1500);')
      ..writeln('})();');
    return buf.toString();
  }

  /// Captures submitted form values (excluding password/card fields at source)
  /// and posts them to the XDM_Autofill handler.
  static const String kAutofillCaptureScript = '''
    (function() {
      if (window.__xdmAutofillCaptureInjected) return;
      window.__xdmAutofillCaptureInjected = true;
      document.addEventListener('submit', function(e) {
        try {
          var form = e.target;
          if (!form || !form.querySelectorAll) return;
          var fields = {};
          Array.prototype.slice.call(form.querySelectorAll('input, textarea, select')).forEach(function(el) {
            if (el.type === 'password' || el.type === 'hidden' || el.type === 'file') return;
            var name = el.name || el.id;
            if (!name) return;
            var val = '';
            if (el.type === 'checkbox') val = el.checked ? 'true' : 'false';
            else if (el.tagName === 'SELECT') val = el.options[el.selectedIndex] ? el.options[el.selectedIndex].value : '';
            else val = el.value || '';
            if (val.length > 0) fields[name] = val;
          });
          var keys = Object.keys(fields);
          if (keys.length > 0 && window.XDM_Autofill && typeof window.XDM_Autofill.postMessage === 'function') {
            window.XDM_Autofill.postMessage(JSON.stringify({ url: window.location.href, fields: fields }));
          }
        } catch (err) {}
      }, true);
    })();
  ''';

  static const String kLongPressScript = '''
    (function() {
      if (window.__xdmLongPressInjected) return;
      window.__xdmLongPressInjected = true;

      var LONG_PRESS_MS = 480;
      var FIRE_AFTER_CANCEL_MS = 430;
      var MOVE_TOLERANCE = 18;

      var longPressTimer = null;
      var pressStartTime = 0;
      var startX = 0, startY = 0;
      var pressedInfo = null;

      function nowMs() {
        return (typeof performance !== 'undefined' && performance.now) ? performance.now() : Date.now();
      }

      function resolveHttpAttrUrl(raw) {
        try {
          if (!raw) return '';
          var trimmed = String(raw).trim();
          if (!trimmed || trimmed === '#' || /^javascript:/i.test(trimmed)) return '';
          var abs = new URL(trimmed, document.baseURI).href;
          return /^(https?:|magnet:|ftp:)/i.test(abs) ? abs : '';
        } catch (e) { return ''; }
      }

      function resolveInfo(el) {
        try {
          if (!el) return null;
          if (el.nodeType === 3) el = el.parentElement;
          if (!el || el.nodeType !== 1) return null;
          var link = el.closest('a[href], area[href]');
          if (link && link.href) {
            var resolvedLink = resolveHttpAttrUrl(link.getAttribute('href') || link.href);
            if (resolvedLink) {
              return { type: 'link', url: resolvedLink, text: (link.innerText || '').trim() };
            }
          }
          var dataLinkEl = el.closest('[data-href], [data-url], [data-link], [data-download-url]');
          if (dataLinkEl) {
            var rawDataUrl = dataLinkEl.getAttribute('data-download-url') ||
                dataLinkEl.getAttribute('data-href') ||
                dataLinkEl.getAttribute('data-url') ||
                dataLinkEl.getAttribute('data-link') || '';
            var resolvedDataUrl = resolveHttpAttrUrl(rawDataUrl);
            if (resolvedDataUrl) {
              return { type: 'link', url: resolvedDataUrl, text: (dataLinkEl.innerText || '').trim() };
            }
          }
          var img = el.closest('img');
          var video = el.closest('video');
          var audio = el.closest('audio');
          var source = el.closest('source[src]');
          if (img) return { type: 'image', url: img.currentSrc || img.src || '', text: img.alt || '' };
          if (video) return { type: 'video', url: video.currentSrc || video.src || '', text: '' };
          if (audio) return { type: 'audio', url: audio.currentSrc || audio.src || '', text: '' };
          if (source && source.src) {
            var parent = source.parentNode;
            if (parent && parent.tagName === 'VIDEO') return { type: 'video', url: source.src, text: '' };
            if (parent && parent.tagName === 'AUDIO') return { type: 'audio', url: source.src, text: '' };
          }
        } catch (e) {}
        return null;
      }

      function elementAtPoint(x, y) {
        try {
          var el = document.elementFromPoint(x, y);
          return (el && el.nodeType === 1) ? el : null;
        } catch (e) { return null; }
      }

      function rememberPoint(x, y) {
        try { window.__xdmLastTouch = { x: x, y: y }; } catch (e) {}
      }

      function postLongPress() {
        if (!pressedInfo) return;
        var info = pressedInfo;
        clearLongPress();
        try {
          if (window.XDM_LongPress && window.XDM_LongPress.postMessage) {
            window.XDM_LongPress.postMessage(JSON.stringify(info));
          }
        } catch (e) {}
      }

      function clearLongPress() {
        if (longPressTimer) {
          clearTimeout(longPressTimer);
          longPressTimer = null;
        }
        pressedInfo = null;
        pressStartTime = 0;
      }

      function beginLongPress(clientX, clientY, target) {
        clearLongPress();
        rememberPoint(clientX, clientY);
        startX = clientX;
        startY = clientY;
        var info = resolveInfo(target);
        if (!info && typeof clientX === 'number' && typeof clientY === 'number') {
          info = resolveInfo(elementAtPoint(clientX, clientY));
        }
        if (!info) return;
        pressedInfo = info;
        pressStartTime = nowMs();
        longPressTimer = setTimeout(postLongPress, LONG_PRESS_MS);
      }

      function endLongPress() {
        if (longPressTimer) {
          if (pressStartTime > 0 && nowMs() - pressStartTime >= FIRE_AFTER_CANCEL_MS) {
            postLongPress();
            return;
          }
        }
        clearLongPress();
      }

      function moveLongPress(clientX, clientY) {
        if (!longPressTimer) return;
        if (Math.abs(clientX - startX) > MOVE_TOLERANCE || Math.abs(clientY - startY) > MOVE_TOLERANCE) {
          clearLongPress();
        }
      }

      var capPassive = { passive: true, capture: true };

      document.addEventListener('touchstart', function(e) {
        if (!e.touches || e.touches.length !== 1) return;
        var t = e.touches[0];
        beginLongPress(t.clientX, t.clientY, e.target);
      }, capPassive);

      document.addEventListener('touchmove', function(e) {
        if (!e.touches || !e.touches.length) return;
        var t = e.touches[0];
        moveLongPress(t.clientX, t.clientY);
      }, capPassive);

      document.addEventListener('touchend', endLongPress, capPassive);
      document.addEventListener('touchcancel', endLongPress, capPassive);

      document.addEventListener('mousedown', function(e) {
        if (e.button !== 2) return;
        beginLongPress(e.clientX, e.clientY, e.target);
      }, capPassive);

      document.addEventListener('mousemove', function(e) {
        moveLongPress(e.clientX, e.clientY);
      }, capPassive);

      document.addEventListener('mouseup', endLongPress, capPassive);
      document.addEventListener('contextmenu', endLongPress, capPassive);
    })();
  ''';

  /// Checks whether [url] belongs to a known media/streaming domain using
  /// strict domain/label boundaries (preventing substring false positives such
  /// as `book.run` matching `ok.ru`).
  bool isMediaDomain(String url) {
    final host = Uri.tryParse(url)?.host.toLowerCase() ?? '';
    if (host.isEmpty) return false;
    final labels = host.split('.');
    for (final d in kMediaDomains) {
      if (d.contains('.')) {
        if (host == d || host.endsWith('.$d')) return true;
      } else {
        if (labels.any((l) => l == d)) return true;
      }
    }
    return false;
  }

  static const String kTimerSpeedScript = '''
    (function() {
      if (window.__xdmTimerSpeed) return;
      window.__xdmTimerSpeed = true;
      var _origSetTimeout = window.setTimeout;
      var _origSetInterval = window.setInterval;
      function accel(delay) {
        try {
          delay = Number(delay) || 0;
          if (delay >= 1000) return Math.max(50, Math.floor(delay / 10));
        } catch (e) {}
        return delay;
      }
      window.setTimeout = function(fn, delay) {
        var args = Array.prototype.slice.call(arguments);
        args[1] = accel(delay);
        return _origSetTimeout.apply(window, args);
      };
      window.setInterval = function(fn, delay) {
        var args = Array.prototype.slice.call(arguments);
        args[1] = accel(delay);
        return _origSetInterval.apply(window, args);
      };
    })();
  ''';

  /// Evaluates [source] on [controller] if [tab] is still attached and active.
  /// Returns `false` if the WebView was disposed or detached (`MissingPluginException`
  /// or controller mismatch), so callers can stop injecting further script groups.
  Future<bool> _evaluateSafe(
    BrowserTab tab,
    InAppWebViewController? controller,
    String source, {
    ContentWorld? contentWorld,
    required String label,
  }) async {
    if (controller == null ||
        tab.controller != controller ||
        tab.isSuspended ||
        tab.hasCrashed) {
      return false;
    }
    try {
      await controller.evaluateJavascript(
        source: source,
        contentWorld: contentWorld,
      );
      return true;
    } on MissingPluginException catch (e) {
      _log.fine('[Browser] $label skipped (WebView disposed): $e');
      return false;
    } catch (e) {
      _log.warning('[Browser] $label failed: $e');
      return true;
    }
  }

  Future<void> injectTimerSpeedScript(BrowserTab tab) async {
    final url = tab.url;
    if (url.isEmpty || !isMediaDomain(url)) return;
    await _evaluateSafe(
      tab,
      tab.controller,
      kTimerSpeedScript,
      label: 'Timer speed script injection',
    );
  }

  Future<void> injectLongPressScriptToTab(BrowserTab tab) async {
    await _evaluateSafe(
      tab,
      tab.controller,
      kLongPressScript,
      label: 'Long press script injection',
    );
  }

  void injectDesktopModeScript(BrowserTab tab, SettingsProvider settings) {
    if (!settings.desktopMode) return;
    _evaluateSafe(
      tab,
      tab.controller,
      kDesktopModeScript,
      label: 'Desktop script injection',
    );
  }

  Future<void> injectCustomJsCss(
    BrowserTab tab, {
    required String customJs,
    required String customCss,
  }) async {
    if (tab.isHome) return;
    final controller = tab.controller;
    if (customJs.isNotEmpty) {
      final jsWrapper = '''
if (!window._xdmCustomJsInjected) {
  window._xdmCustomJsInjected = true;
  (function() {
$customJs
  })();
}
''';
      final ok = await _evaluateSafe(
        tab,
        controller,
        jsWrapper,
        label: 'Custom JS injection',
      );
      if (!ok) return;
    }
    if (customCss.isNotEmpty) {
      final jsonCss = jsonEncode(customCss);
      final cssWrapper = '''
(function() {
  var style = document.getElementById('xdm-custom-css');
  if (!style) {
    style = document.createElement('style');
    style.id = 'xdm-custom-css';
    var root = document.head || document.documentElement;
    if (root) root.appendChild(style);
  }
  style.textContent = $jsonCss;
})();
''';
      await _evaluateSafe(
        tab,
        controller,
        cssWrapper,
        label: 'Custom CSS injection',
      );
    }
  }

  Future<void> injectAllScripts(
    BrowserTab tab,
    String url, {
    required SettingsProvider settings,
    required AdBlockerService adBlocker,
    required String customJs,
    required String customCss,
    String siteCustomJs = '',
    String siteCustomCss = '',
  }) async {
    final controller = tab.controller;
    if (controller == null) return;
    final scripts = <String>[];

    final isSensitiveAuthOrChallenge =
        RedirectGuard.isSensitiveAuthOrChallengeUrl(url);
    final effectiveAdBlock =
        adBlocker.isEnabled &&
        !adBlocker.isUserAllowListed(url) &&
        !isSensitiveAuthOrChallenge;

    // Dynamic ad blocker MutationObserver + YouTube early script + CSS + scriptlets
    if (effectiveAdBlock) {
      scripts.add(AdBlockerService.dynamicAdBlockJs);
      if (YoutubeService.isYoutubeUrl(url)) {
        scripts.add(AdBlockerService.youtubeEarlyJs);
      }
      final css = adBlocker.cssRulesForUrl(url);
      if (css.isNotEmpty) {
        scripts.add('''
(function() {
  var s = document.getElementById('xdm-adblock-css');
  if (!s) {
    s = document.createElement('style');
    s.id = 'xdm-adblock-css';
    var root = document.head || document.documentElement;
    if (root) root.appendChild(s);
  }
  s.textContent = ${jsonEncode(css)};
})();
''');
      }
      final scriptlets = adBlocker.scriptletJsForUrl(url);
      if (scriptlets.isNotEmpty) {
        scripts.add(scriptlets);
      }
    } else {
      scripts.add(
        "(function(){var s=document.getElementById('xdm-adblock-css');if(s)s.remove();})();",
      );
    }

    // Scroll unblock (all pages)
    scripts.add(AdBlockerService.scrollUnblockJs);

    // Desktop mode script
    if (settings.desktopMode) {
      scripts.add(kDesktopModeScript);
    }

    // Smart Force-dark
    if (settings.forceDarkMode) {
      scripts.add(buildSmartForceDarkScript());
    } else {
      scripts.add(buildRemoveForceDarkScript());
    }

    // Image blocking (idempotent style element)
    if (settings.blockImages) {
      final css = buildBlockImagesCss();
      scripts.add('''
(function() {
  var s = document.getElementById('xdm-block-images-css');
  if (!s) {
    s = document.createElement('style');
    s.id = 'xdm-block-images-css';
    var root = document.head || document.documentElement;
    if (root) root.appendChild(s);
  }
  s.textContent = ${jsonEncode(css)};
})();
''');
    } else {
      scripts.add(
        "(function(){var s=document.getElementById('xdm-block-images-css');if(s)s.remove();})();",
      );
    }

    // Form autofill capture (skip in incognito tabs/mode and sensitive auth/challenge flows)
    if (!tab.isIncognito && !settings.incognitoEnabled && !isSensitiveAuthOrChallenge) {
      scripts.add(kAutofillCaptureScript);
    }

    // Custom JS/CSS
    if (customJs.isNotEmpty) {
      scripts.add('''
if (!window._xdmCustomJsInjected) {
  window._xdmCustomJsInjected = true;
  (function() {
$customJs
  })();
}
''');
    }
    if (customCss.isNotEmpty) {
      final jsonCss = jsonEncode(customCss);
      scripts.add('''
(function() {
  var style = document.getElementById('xdm-custom-css');
  if (!style) {
    style = document.createElement('style');
    style.id = 'xdm-custom-css';
    var root = document.head || document.documentElement;
    if (root) root.appendChild(style);
  }
  style.textContent = $jsonCss;
})();
''');
    }

    // Per-site custom JS/CSS
    if (siteCustomJs.isNotEmpty) {
      scripts.add('''
if (!window._xdmSiteJsInjected) {
  window._xdmSiteJsInjected = true;
  (function() {
$siteCustomJs
  })();
}
''');
    }
    if (siteCustomCss.isNotEmpty) {
      final jsonSiteCss = jsonEncode(siteCustomCss);
      scripts.add('''
(function() {
  var style = document.getElementById('xdm-site-css');
  if (!style) {
    style = document.createElement('style');
    style.id = 'xdm-site-css';
    var root = document.head || document.documentElement;
    if (root) root.appendChild(style);
  }
  style.textContent = $jsonSiteCss;
})();
''');
    }

    // Fingerprint hiding (only when the user has opted in and not on an auth/challenge page)
    if (settings.antiFingerprinting && !isSensitiveAuthOrChallenge) {
      scripts.add(FingerprintManager.fingerprintHideJs);
    }

    // Long-press handler
    scripts.add(kLongPressScript);

    const groupSize = 4;
    for (var start = 0; start < scripts.length; start += groupSize) {
      final end = (start + groupSize > scripts.length)
          ? scripts.length
          : start + groupSize;
      final group = scripts.sublist(start, end);
      final safeGroup = group.map((s) => '''
try {
$s
} catch(e) {
  console.warn('[DMX Script Injection Error]', e);
}
''').join('\n;\n');

      final ok = await _evaluateSafe(
        tab,
        controller,
        safeGroup,
        label: 'Script group ${start ~/ groupSize} injection',
      );
      if (!ok) return;
    }

    // FIX P0 #1: Inject user scripts separately from internal browser scripts
    // and isolate into WKContentWorld on Apple platforms in addition to the
    // sandboxed iframe + CSP isolation generated by UserScriptManager.
    final userJs = await UserScriptManager.instance.getJsForUrl(url);
    if (userJs.isNotEmpty) {
      final useIsolatedWorld = defaultTargetPlatform == TargetPlatform.iOS ||
          defaultTargetPlatform == TargetPlatform.macOS;
      await _evaluateSafe(
        tab,
        controller,
        '''
try {
$userJs
} catch(e) {
  console.warn('[DMX UserScript Injection Error]', e);
}
''',
        contentWorld: useIsolatedWorld
            ? ContentWorld.world(name: 'dmx_userscript_world')
            : null,
        label: 'UserScript injection',
      );
    }
  }
}
