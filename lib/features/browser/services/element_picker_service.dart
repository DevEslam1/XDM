class ElementPickerService {
  /// Cleanup snippet invoked by the host UI (e.g. "Done/Cancel" button) to tear
  /// down the in-page picker overlay, highlight box, HUD, and listeners without
  /// echoing a duplicate cancel callback.
  static const String cancelScript = r'''
(function() {
  try {
    if (typeof window.__xdmPickerCleanup === 'function') {
      window.__xdmPickerCleanup(false);
    } else {
      window.__xdmPicker = false;
      var ids = ['__xdm_picker_hl', '__xdm_picker_hud'];
      for (var i = 0; i < ids.length; i++) {
        var node = document.getElementById(ids[i]);
        if (node) node.remove();
      }
    }
  } catch (e) {}
})();
''';

  /// Interactive mobile + desktop element picker script:
  /// - Uses `position:fixed` highlight box so `getBoundingClientRect()` aligns
  ///   accurately regardless of document scroll or pinch-zoom.
  /// - Never blocks page scrolling on touch devices (`touchstart`/`touchmove`
  ///   movement threshold separates scroll/pan from tap-to-select).
  /// - Resolves target elements via `document.elementsFromPoint` (and pierces
  ///   open Shadow DOM roots) while ignoring picker UI nodes so an overlay can
  ///   never intercept `elementFromPoint`.
  /// - Renders an accessible floating HUD (`Parent ↑`, `Block`, `Cancel ✕`)
  ///   with >=48x48px touch targets and protects root/app-shell/download nodes.
  static const String pickerScript = r'''
(function() {
  if (window.__xdmPicker) return;
  window.__xdmPicker = true;

  var selectedEl = null;
  var historyStack = [];
  var touchStartX = 0;
  var touchStartY = 0;
  var touchMoved = false;
  var MOVE_THRESHOLD = 10;

  var FORBIDDEN_TAGS = {
    'html': true, 'body': true, 'head': true, 'main': true,
    'script': true, 'style': true, 'link': true, 'meta': true
  };
  var FORBIDDEN_IDS = {
    'app': true, 'root': true, '__next': true, '__nuxt': true,
    'content': true, 'page': true, 'main': true, 'wrapper': true
  };
  var UTILITY_CLASSES = {
    'flex': true, 'grid': true, 'block': true, 'inline': true, 'inline-block': true,
    'hidden': true, 'relative': true, 'absolute': true, 'fixed': true, 'sticky': true,
    'container': true, 'row': true, 'col': true, 'clearfix': true, 'active': true,
    'open': true, 'show': true, 'visible': true, 'w-full': true, 'h-full': true
  };

  var hl = document.createElement('div');
  hl.id = '__xdm_picker_hl';
  hl.setAttribute('aria-hidden', 'true');
  hl.style.cssText = 'position:fixed;border:2px solid #3B82F6;background:rgba(59,130,246,.22);border-radius:4px;box-sizing:border-box;pointer-events:none;z-index:2147483646;display:none;transition:top 60ms ease,left 60ms ease,width 60ms ease,height 60ms ease;';

  var hud = document.createElement('div');
  hud.id = '__xdm_picker_hud';
  hud.setAttribute('role', 'region');
  hud.setAttribute('aria-label', 'Element Picker');
  hud.style.cssText = 'position:fixed;left:12px;right:12px;bottom:calc(16px + env(safe-area-inset-bottom, 0px));max-width:460px;margin:0 auto;padding:8px 10px;background:rgba(15,23,42,.95);color:#F8FAFC;border:1px solid rgba(59,130,246,.55);border-radius:14px;box-shadow:0 10px 28px rgba(0,0,0,.45);z-index:2147483647;display:flex;align-items:center;gap:6px;font:600 12px/1.3 -apple-system,BlinkMacSystemFont,"Segoe UI",Roboto,sans-serif;backdrop-filter:blur(10px);touch-action:manipulation;';

  var labelEl = document.createElement('div');
  labelEl.style.cssText = 'flex:1;min-width:0;overflow:hidden;text-overflow:ellipsis;white-space:nowrap;padding:0 6px;font-family:ui-monospace,SFMono-Regular,Menlo,monospace;font-size:11px;color:#93C5FD;';
  labelEl.textContent = 'Tap an element to preview';

  function makeBtn(text, ariaLabel, bg, color) {
    var b = document.createElement('button');
    b.type = 'button';
    b.textContent = text;
    b.setAttribute('aria-label', ariaLabel);
    b.style.cssText = 'min-width:48px;min-height:48px;padding:0 12px;border:none;border-radius:10px;font:700 12px/1 inherit;cursor:pointer;display:inline-flex;align-items:center;justify-content:center;background:' + bg + ';color:' + color + ';';
    return b;
  }

  var parentBtn = makeBtn('\u2191', 'Select parent container', 'rgba(148,163,184,.2)', '#E2E8F0');
  var childBtn = makeBtn('\u2193', 'Select child element', 'rgba(148,163,184,.2)', '#E2E8F0');
  var blockBtn = makeBtn('Block', 'Block selected element', '#3B82F6', '#0B1120');
  var cancelBtn = makeBtn('\u2715', 'Cancel element picker', 'rgba(239,68,68,.2)', '#FCA5A5');
  parentBtn.disabled = true;
  childBtn.disabled = true;
  blockBtn.disabled = true;
  blockBtn.style.opacity = '0.5';

  hud.appendChild(labelEl);
  hud.appendChild(parentBtn);
  hud.appendChild(childBtn);
  hud.appendChild(blockBtn);
  hud.appendChild(cancelBtn);

  var mountRoot = document.body || document.documentElement;
  if (mountRoot) {
    mountRoot.appendChild(hl);
    mountRoot.appendChild(hud);
  }

  function isPickerUi(node) {
    if (!node) return true;
    return node === hl || node === hud || hud.contains(node);
  }

  function isForbiddenElement(el) {
    if (!el || el.nodeType !== 1) return true;
    if (isPickerUi(el)) return true;
    var tag = (el.tagName || '').toLowerCase();
    if (!tag || FORBIDDEN_TAGS[tag]) return true;
    var id = (el.id || '').trim().toLowerCase();
    if (id && FORBIDDEN_IDS[id]) return true;
    // Never allow picking core page shell wrapping >=92% of viewport height & width
    try {
      var r = el.getBoundingClientRect();
      var vw = window.innerWidth || document.documentElement.clientWidth || 1;
      var vh = window.innerHeight || document.documentElement.clientHeight || 1;
      if (r.width >= vw * 0.96 && r.height >= vh * 0.92 && el.children && el.children.length > 3) {
        if (el.parentElement === document.body) return true;
      }
    } catch (e) {}
    return false;
  }

  function resolveElementAt(x, y) {
    var candidate = null;
    try {
      if (typeof document.elementsFromPoint === 'function') {
        var stack = document.elementsFromPoint(x, y);
        for (var i = 0; i < stack.length; i++) {
          if (!isPickerUi(stack[i])) {
            candidate = stack[i];
            break;
          }
        }
      } else {
        hud.style.pointerEvents = 'none';
        candidate = document.elementFromPoint(x, y);
        hud.style.pointerEvents = 'auto';
      }
      // Pierce open Shadow DOM if present
      var guard = 0;
      while (candidate && candidate.shadowRoot && typeof candidate.shadowRoot.elementFromPoint === 'function' && guard < 5) {
        var inner = candidate.shadowRoot.elementFromPoint(x, y);
        if (!inner || inner === candidate) break;
        candidate = inner;
        guard++;
      }
      // Walk up from tiny inline leaf if direct hit is forbidden
      while (candidate && isForbiddenElement(candidate)) {
        candidate = candidate.parentElement;
      }
    } catch (e) {
      hud.style.pointerEvents = 'auto';
    }
    return (candidate && !isForbiddenElement(candidate)) ? candidate : null;
  }

  function cssEscapeIdent(str) {
    if (window.CSS && typeof window.CSS.escape === 'function') {
      return window.CSS.escape(str);
    }
    return String(str).replace(/[^a-zA-Z0-9_-]/g, '\\$&');
  }

  function isStableId(id) {
    if (!id || id.length > 80) return false;
    var lower = id.toLowerCase();
    if (FORBIDDEN_IDS[lower]) return false;
    // Skip ephemeral numeric/React `:r0:` IDs
    if (/^[:0-9]/.test(id) || /[0-9a-f]{12,}/i.test(id)) return false;
    return true;
  }

  function buildSegment(el) {
    var tag = el.tagName.toLowerCase();
    var id = (el.id && typeof el.id === 'string') ? el.id.trim() : '';
    if (isStableId(id)) {
      return '#' + cssEscapeIdent(id);
    }

    var seg = tag;
    if (el.className && typeof el.className === 'string') {
      var rawClasses = el.className.trim().split(/\s+/);
      var picked = [];
      for (var i = 0; i < rawClasses.length && picked.length < 3; i++) {
        var c = rawClasses[i].replace(/[\{\}\(\)\<\>\"\'\\\[\];]/g, '');
        if (!c || c.length > 50 || UTILITY_CLASSES[c.toLowerCase()]) continue;
        picked.push(cssEscapeIdent(c));
      }
      if (picked.length > 0) {
        seg += '.' + picked.join('.');
      }
    }

    if (seg === tag) {
      if (tag === 'iframe' && el.getAttribute('src')) {
        try {
          var u = new URL(el.getAttribute('src'), window.location.href);
          if (u.hostname) return 'iframe[src*="' + u.hostname.replace(/["\\]/g, '') + '"]';
        } catch (e) {}
      }
      var dataAd = el.getAttribute('data-ad-slot') || el.getAttribute('data-ad-client') || el.getAttribute('data-testid');
      if (dataAd && dataAd.length < 50) {
        var attrName = el.hasAttribute('data-ad-slot') ? 'data-ad-slot' : (el.hasAttribute('data-ad-client') ? 'data-ad-client' : 'data-testid');
        seg += '[' + attrName + '="' + dataAd.replace(/["\\]/g, '') + '"]';
      }
    }

    var parent = el.parentElement;
    if (parent) {
      var sameTagCount = 0;
      var index = 0;
      var siblings = parent.children;
      for (var s = 0; s < siblings.length; s++) {
        if (siblings[s].tagName === el.tagName && !isPickerUi(siblings[s])) {
          sameTagCount++;
          if (siblings[s] === el) index = sameTagCount;
        }
      }
      if (sameTagCount > 1 && index > 0 && seg.indexOf('#') !== 0) {
        seg += ':nth-of-type(' + index + ')';
      }
    }
    return seg;
  }

  function selectorFor(el) {
    if (!el || isForbiddenElement(el)) return '';
    var parts = [];
    var cur = el;
    var depth = 0;
    while (cur && cur.nodeType === 1 && !FORBIDDEN_TAGS[cur.tagName.toLowerCase()] && depth < 4) {
      var seg = buildSegment(cur);
      parts.unshift(seg);
      if (seg.charAt(0) === '#') break;
      var candidateSel = parts.join(' > ');
      try {
        if (parts.length >= 2 && document.querySelectorAll(candidateSel).length === 1) {
          break;
        }
      } catch (e) {}
      var parent = cur.parentElement;
      if (parent && parent.id && isStableId(parent.id.trim())) {
        parts.unshift('#' + cssEscapeIdent(parent.id.trim()));
        break;
      }
      cur = parent;
      depth++;
    }
    var full = parts.join(' > ');
    if (full.length > 195) {
      full = parts.slice(-2).join(' > ');
    }
    return full;
  }

  function updateHighlight() {
    if (!selectedEl || !document.contains(selectedEl)) {
      hl.style.display = 'none';
      return;
    }
    var r = selectedEl.getBoundingClientRect();
    if (r.width <= 0 && r.height <= 0) {
      hl.style.display = 'none';
      return;
    }
    hl.style.display = 'block';
    hl.style.top = r.top + 'px';
    hl.style.left = r.left + 'px';
    hl.style.width = r.width + 'px';
    hl.style.height = r.height + 'px';
  }

  function selectElement(el, resetStack) {
    if (!el || isForbiddenElement(el)) return;
    selectedEl = el;
    if (resetStack) historyStack = [];
    updateHighlight();
    var sel = selectorFor(el);
    labelEl.textContent = sel || el.tagName.toLowerCase();
    var hasValidParent = !!(el.parentElement && !isForbiddenElement(el.parentElement));
    parentBtn.disabled = !hasValidParent;
    parentBtn.style.opacity = hasValidParent ? '1' : '0.4';
    childBtn.disabled = historyStack.length === 0;
    childBtn.style.opacity = historyStack.length > 0 ? '1' : '0.4';
    blockBtn.disabled = !sel;
    blockBtn.style.opacity = sel ? '1' : '0.5';
  }

  function confirmSelection() {
    if (!selectedEl) return;
    var selector = selectorFor(selectedEl);
    if (selector && window.XdmPickerChannel && typeof window.XdmPickerChannel.postMessage === 'function') {
      window.XdmPickerChannel.postMessage(JSON.stringify({ selector: selector }));
    }
    cleanup(false);
  }

  parentBtn.addEventListener('click', function(e) {
    e.preventDefault();
    e.stopPropagation();
    if (selectedEl && selectedEl.parentElement && !isForbiddenElement(selectedEl.parentElement)) {
      historyStack.push(selectedEl);
      selectElement(selectedEl.parentElement, false);
    }
  });

  childBtn.addEventListener('click', function(e) {
    e.preventDefault();
    e.stopPropagation();
    if (historyStack.length > 0) {
      var child = historyStack.pop();
      selectElement(child, false);
    }
  });

  blockBtn.addEventListener('click', function(e) {
    e.preventDefault();
    e.stopPropagation();
    confirmSelection();
  });

  cancelBtn.addEventListener('click', function(e) {
    e.preventDefault();
    e.stopPropagation();
    cleanup(true);
  });

  function onMouseMove(e) {
    if (isPickerUi(e.target)) return;
    // Only live-follow mouse hover before an element is locked on touch
    if (e.sourceCapabilities && e.sourceCapabilities.firesTouchEvents) return;
    var el = resolveElementAt(e.clientX, e.clientY);
    if (el) {
      var r = el.getBoundingClientRect();
      hl.style.display = 'block';
      hl.style.top = r.top + 'px';
      hl.style.left = r.left + 'px';
      hl.style.width = r.width + 'px';
      hl.style.height = r.height + 'px';
    }
  }

  function onTouchStart(e) {
    if (!e.touches || e.touches.length !== 1) return;
    touchStartX = e.touches[0].clientX;
    touchStartY = e.touches[0].clientY;
    touchMoved = false;
  }

  function onTouchMove(e) {
    if (!e.touches || !e.touches.length) return;
    var dx = Math.abs(e.touches[0].clientX - touchStartX);
    var dy = Math.abs(e.touches[0].clientY - touchStartY);
    if (dx > MOVE_THRESHOLD || dy > MOVE_THRESHOLD) {
      touchMoved = true;
    }
  }

  function onClickCapture(e) {
    if (isPickerUi(e.target)) return;
    e.preventDefault();
    e.stopPropagation();
    if (e.stopImmediatePropagation) e.stopImmediatePropagation();
    if (touchMoved) {
      touchMoved = false;
      return;
    }
    var el = resolveElementAt(e.clientX, e.clientY);
    if (!el) return;
    if (selectedEl === el) {
      confirmSelection();
    } else {
      selectElement(el, true);
    }
  }

  function onKeyDown(e) {
    if (e.key === 'Escape') {
      e.preventDefault();
      cleanup(true);
    }
  }

  window.addEventListener('mousemove', onMouseMove, true);
  window.addEventListener('touchstart', onTouchStart, { capture: true, passive: true });
  window.addEventListener('touchmove', onTouchMove, { capture: true, passive: true });
  window.addEventListener('click', onClickCapture, true);
  window.addEventListener('scroll', updateHighlight, { capture: true, passive: true });
  window.addEventListener('resize', updateHighlight, { passive: true });
  document.addEventListener('keydown', onKeyDown, true);

  var autoCancelTimer = setTimeout(function() {
    if (window.__xdmPicker) cleanup(true);
  }, 60000);

  function cleanup(notifyCancel) {
    if (!window.__xdmPicker) return;
    window.__xdmPicker = false;
    window.__xdmPickerCleanup = null;
    clearTimeout(autoCancelTimer);
    window.removeEventListener('mousemove', onMouseMove, true);
    window.removeEventListener('touchstart', onTouchStart, true);
    window.removeEventListener('touchmove', onTouchMove, true);
    window.removeEventListener('click', onClickCapture, true);
    window.removeEventListener('scroll', updateHighlight, true);
    window.removeEventListener('resize', updateHighlight);
    document.removeEventListener('keydown', onKeyDown, true);
    hl.remove();
    hud.remove();
    if (notifyCancel && window.XdmPickerChannel && typeof window.XdmPickerChannel.postMessage === 'function') {
      window.XdmPickerChannel.postMessage('cancel');
    }
  }

  window.__xdmPickerCleanup = cleanup;
})();
''';

  static const Set<String> _dangerousBareSelectors = {
    '*',
    'html',
    'body',
    'head',
    'main',
    'div',
    'span',
    'p',
    'a',
    'img',
    'section',
    'article',
    'header',
    'footer',
    'nav',
    'aside',
    'ul',
    'ol',
    'li',
    'table',
    'tr',
    'td',
    'form',
    'input',
    'button',
    'select',
    'textarea',
    'video',
    'audio',
    'canvas',
    'svg',
    'iframe',
    '#app',
    '#root',
    '#__next',
    '#__nuxt',
  };

  /// Sanitizes CSS selector to prevent CSS escape breakouts, injection, and
  /// catastrophic root/bare-tag page nuking.
  static String sanitizeSelector(String selector) {
    var clean = selector
        .trim()
        .replaceAll(RegExp(r'/\*[\s\S]*?\*/'), '')
        .replaceAll(RegExp(r'<[^>]*>'), '')
        .replaceAll(RegExp(r'[\r\n{}<;]'), '');

    // Strip dangerous function calls and URI schemes
    clean =
        clean.replaceAll(RegExp(r'url\s*\([^)]*\)', caseSensitive: false), '');
    clean = clean.replaceAll(
        RegExp(r'expression\s*\([^)]*\)', caseSensitive: false), '');
    clean = clean.replaceAll(
        RegExp(
            r'@(import|media|supports|charset|namespace|keyframes|font-face)[^;{]*',
            caseSensitive: false),
        '');
    clean = clean.replaceAll(
        RegExp(r'(javascript|data|vbscript)\s*:', caseSensitive: false), '');
    clean = clean.replaceAll(
        RegExp(r'behavior\s*:[^;}]*', caseSensitive: false), '');

    // Collapse whitespace
    clean = clean.replaceAll(RegExp(r'\s+'), ' ').trim();

    if (clean.isEmpty || clean.length > 200) return '';

    // Reject bare HTML tag selectors and root SPA mount containers
    if (_dangerousBareSelectors.contains(clean.toLowerCase())) {
      return '';
    }

    return clean;
  }

  /// Generates a CSS rule hiding the targeted selector.
  static String blockRule(String selector) {
    final clean = sanitizeSelector(selector);
    if (clean.isEmpty) return '';
    return '$clean { display: none !important; }';
  }

  /// Generates a site-scoped AdBlock cosmetic rule string.
  static String siteScopedRule(String host, String selector) {
    final cleanHost = host.trim().toLowerCase();
    final cleanSelector = sanitizeSelector(selector);
    if (cleanSelector.isEmpty) return '';
    if (cleanHost.isEmpty) return blockRule(cleanSelector);
    return '$cleanHost##$cleanSelector { display: none !important; }';
  }
}
