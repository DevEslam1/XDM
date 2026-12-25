part of 'browser_screen.dart';

/// Ad/popup interception, long-press + element-picker message
/// handling, and blocked-count notifiers.
mixin _PopupsAdsMixin on _BrowserScreenStateBase {
  @override
  void _notifyScriptsInjected() {
    if (!_scriptsInjectedSnackbarShown && mounted) {
      _scriptsInjectedSnackbarShown = true;
      final settings = _settings;
      final isRtl = L10n.isRtl(context);
      ThemedSnackbar.show(
        context,
        message: isRtl
            ? 'تم تطبيق البرامج النصية والأنماط المخصصة'
            : 'Custom JS/CSS applied',
        color: settings.isDarkMode ? AppTheme.neonBlue : AppTheme.lightNeonBlue,
        icon: Icons.code_rounded,
        isDarkMode: settings.isDarkMode,
      );
    }
  }

  /// Blocked popups for the currently-active tab.
  // ignore: unused_element — tracked for future snackbar/badge display.
  int get _blockedPopupCount {
    if (_currentTabIndex < 0 || _currentTabIndex >= _tabs.length) return 0;
    return _blockedPopupsPerTab[_tabs[_currentTabIndex].id] ?? 0;
  }

  /// Fallback used by [onLongPressHitTestResult] when the OS hit test gives no
  /// URL. It resolves the element at the point stored by the injected
  /// long-press script (window.__xdmLastTouch) and returns {url, type}.
  @override
  String get _longPressTargetFallbackJs => _longPressTargetFallbackJsStatic;
  static const String _longPressTargetFallbackJsStatic = '''
(function() {
  try {
    var sel = window.getSelection();
    if (sel && sel.rangeCount > 0) {
      var anchor = sel.anchorNode ? (sel.anchorNode.nodeType === 3 ? sel.anchorNode.parentNode : sel.anchorNode) : null;
      var a = anchor ? anchor.closest('a[href]') : null;
      if (a && a.href) return JSON.stringify({ url: a.href, type: 'link' });
    }
  } catch (e) {}
  try {
    var p = window.__xdmLastTouch;
    if (p && typeof p.x === 'number' && typeof p.y === 'number') {
      var el = document.elementFromPoint(p.x, p.y);
      if (el) {
        var a2 = el.closest('a[href], area[href]');
        if (a2 && a2.href && !/^javascript:/i.test(a2.getAttribute('href') || a2.href)) {
          return JSON.stringify({ url: a2.href, type: 'link' });
        }
        var dlEl = el.closest('[data-href], [data-url], [data-link], [data-download-url]');
        if (dlEl) {
          var raw = dlEl.getAttribute('data-download-url') ||
              dlEl.getAttribute('data-href') ||
              dlEl.getAttribute('data-url') ||
              dlEl.getAttribute('data-link') || '';
          if (raw && !/^javascript:/i.test(raw.trim())) {
            try {
              var abs = new URL(raw.trim(), document.baseURI).href;
              if (/^(https?:|magnet:|ftp:)/i.test(abs)) {
                return JSON.stringify({ url: abs, type: 'link' });
              }
            } catch (e) {}
          }
        }
        var img = el.closest('img');
        if (img) return JSON.stringify({ url: img.currentSrc || img.src || '', type: 'image' });
        var v = el.closest('video');
        if (v) return JSON.stringify({ url: v.currentSrc || v.src || '', type: 'video' });
        var au = el.closest('audio');
        if (au) return JSON.stringify({ url: au.currentSrc || au.src || '', type: 'audio' });
      }
    }
  } catch (e) {}
  return '';
})()
''';

  @override
  void _handleLongPressMessageForTab(
    BrowserTab tab,
    BrowserJsMessage message,
  ) {
    if (!mounted) return;
    try {
      final payload = LongPressPayload.tryParse(message.message);
      if (payload == null) return;
      final url = payload.url;
      final type = payload.type;
      final settings = _settings;
      triggerHaptic(settings);
      _showLongPressSheet(context, url, type,
          text: payload.text, tabId: tab.id);
    } catch (e) {
      _log.warning(
        '[DMX Browser] Failed to decode/handle long press message: $e',
      );
    }
  }

  /// Parses the {url, type} JSON returned by [_longPressTargetFallbackJs].
  @override
  (String, String)? _parseLongPressTarget(String? raw) {
    if (raw == null) return null;
    final s = raw.trim();
    if (s.isEmpty || s == 'null') return null;
    try {
      final decoded = jsonDecode(s);
      if (decoded is Map<String, dynamic>) {
        final url = (decoded['url'] as String?)?.trim() ?? '';
        if (url.isEmpty) return null;
        return (url, (decoded['type'] as String?) ?? 'link');
      }
    } on FormatException {
      // Some platforms return the string quoted, unwrap it.
    }
    try {
      final unquoted = jsonDecode(s.substring(1, s.length - 1));
      if (unquoted is Map<String, dynamic>) {
        final url = (unquoted['url'] as String?)?.trim() ?? '';
        if (url.isEmpty) return null;
        return (url, (unquoted['type'] as String?) ?? 'link');
      }
    } catch (_) {}
    return null;
  }

  String _resolvePopupUrl(BrowserTab parentTab, String rawUrl) {
    final trimmed = rawUrl.trim();
    if (trimmed.isEmpty || trimmed == 'about:blank') return '';
    final lower = trimmed.toLowerCase();
    if (lower.startsWith('javascript:') ||
        lower.startsWith('data:') ||
        lower.startsWith('vbscript:')) {
      return '';
    }
    if (trimmed.startsWith('//')) {
      return 'https:$trimmed';
    }
    if (trimmed.startsWith('/')) {
      final base = Uri.tryParse(parentTab.url);
      if (base != null && base.hasAuthority) {
        return '${base.scheme}://${base.authority}$trimmed';
      }
    }
    if (!lower.startsWith('http://') &&
        !lower.startsWith('https://') &&
        !lower.startsWith('magnet:') &&
        !lower.startsWith('file:')) {
      final base = Uri.tryParse(parentTab.url);
      if (base != null && base.hasAuthority) {
        return base.resolve(trimmed).toString();
      }
    }
    return trimmed;
  }

  @override
  void _handlePopupMessageForTab(
    BrowserTab parentTab,
    BrowserJsMessage message,
  ) {
    // Messages from XDM_Popups come from ScriptInjector.kWindowOpenDefuserJs,
    // which only forwards non-gesture (unsolicited script) window.open calls.
    _handlePopupRequestForTab(
      parentTab,
      message.message,
      isUserGesture: false,
    );
  }

  @override
  void _handlePopupRequestForTab(
    BrowserTab parentTab,
    String rawUrl, {
    required bool isUserGesture,
  }) {
    if (!mounted || parentTab.isDisposed) return;
    final url = _resolvePopupUrl(parentTab, rawUrl);
    if (url.isEmpty) return;

    final dedupKey = '${parentTab.id}::$url';
    if (_recentPopupUrls.contains(dedupKey)) {
      _log.fine('[Browser] Duplicate popup URL ignored: $url');
      return;
    }
    _markPopupUrlSeen(dedupKey);

    if (_recentDownloadUrls.contains(url)) {
      _log.info(
          '[Browser] Popup URL ignored because it was already handled as a download: $url');
      return;
    }

    // 1. Magnet URL check
    if (url.startsWith('magnet:') || isMagnetUrl(url)) {
      _log.info('[Browser] Intercepted magnet URL in popup: $url');
      AddDownloadDialog.show(context, prefilledUrl: url);
      return;
    }

    // 2. Direct downloadable file check (APKs, ZIPs, Videos, etc.)
    // Do NOT intercept keyword-only paths like `/download` (e.g. Google Drive's
    // `drive.usercontent.google.com/download` virus-scan HTML confirmation page);
    // let the page load so the second-step confirmation button can be clicked.
    if (BrowserDetector.isAutoDownloadable(url) ||
        _interceptor.shouldIntercept(tabUrl: parentTab.url, requestUrl: url)) {
      _log.info('[Browser] Intercepted downloadable file from popup: $url');
      _showInterceptionSheet(context, url);
      return;
    }

    // 3. Ad-blocker: drop popup ad URLs but silently follow redirect chain
    // to rescue any download that sits behind the ad redirect.
    if (_adBlocker.isEnabled &&
        _adBlocker.shouldBlock(url, pageUrl: parentTab.url)) {
      _log.info('[Browser] Blocked ad popup URL: $url');
      _adBlocker.recordBlocked(url);
      // Fix #8: Increment the per-tab popup counter so the badge in the URL
      // bar reflects the number of blocked popups for this tab.
      setState(() {
        final tabId = parentTab.id;
        _blockedPopupsPerTab[tabId] = (_blockedPopupsPerTab[tabId] ?? 0) + 1;
      });
      if (isUserGesture && mounted) {
        final now = DateTime.now();
        final lastPrompt = _lastAutoPopupTimePerTab[parentTab.id];
        if (lastPrompt == null ||
            now.difference(lastPrompt) >= const Duration(seconds: 3)) {
          _lastAutoPopupTimePerTab[parentTab.id] = now;
          final isDark = _settings.isDarkMode;
          final isRtl = L10n.isRtl(context);
          ThemedSnackbar.show(
            context,
            message: isRtl
                ? 'تم حظر رابط إعلاني وهمي — استخدم زر التحميل الأصلي في الصفحة'
                : 'Blocked fake ad redirect — use the real download button',
            color: isDark ? AppTheme.neonAmber : AppTheme.lightNeonAmber,
            icon: Icons.shield_outlined,
            isDarkMode: isDark,
          );
        }
      }
      _followAndInterceptAdRedirect(url, parentTab);
      return;
    }

    final parentHost = parentTab.host;
    final isHostPopupAllowed =
        parentHost.isNotEmpty && _sessionAllowedPopupHosts.contains(parentHost);

    // 4. Unsolicited script popup (no user gesture) → block zombie popups by
    // default with a one-tap "ALLOW" action so users stay in control.
    if (!isUserGesture && !isHostPopupAllowed) {
      setState(() {
        _blockedPopupsPerTab[parentTab.id] =
            (_blockedPopupsPerTab[parentTab.id] ?? 0) + 1;
      });
      final now = DateTime.now();
      final lastPrompt = _lastAutoPopupTimePerTab[parentTab.id];
      // Rate-limit snackbars so a loop of window.open() calls cannot flood UI.
      if (lastPrompt != null &&
          now.difference(lastPrompt) < const Duration(seconds: 3)) {
        return;
      }
      _lastAutoPopupTimePerTab[parentTab.id] = now;

      if (mounted) {
        final settings = _settings;
        final isDark = settings.isDarkMode;
        final isRtl = L10n.isRtl(context);
        ThemedSnackbar.show(
          context,
          message: isRtl ? 'تم حظر نافذة منبثقة' : 'Popup blocked',
          color: isDark ? AppTheme.neonAmber : AppTheme.lightNeonAmber,
          icon: Icons.web_asset_off_rounded,
          isDarkMode: isDark,
          actionLabel: isRtl ? 'سماح' : 'ALLOW',
          onAction: () {
            if (!mounted) return;
            if (parentHost.isNotEmpty) {
              _sessionAllowedPopupHosts.add(parentHost);
            }
            _openInNewTab(
              url,
              isIncognito: parentTab.isIncognito,
              switchToTab: true,
              origin: TabOrigin.userDirect,
            );
          },
        );
      }
      return;
    }

    // 5. User-initiated target="_blank" / allowed popup.
    _log.info('[Browser] Opening popup URL (gesture=$isUserGesture): $url');
    if (!isUserGesture) {
      _evictStaleAdTabs();
    }
    final newTab = _createNewTab(
      initialUrl: url,
      isIncognito: parentTab.isIncognito,
      origin: isUserGesture ? TabOrigin.userDirect : TabOrigin.adOrPopup,
    );
    _redirectGuard.reset(newTab.id);
    _tabManager.addTab(newTab, switchToTab: isUserGesture);
    _updateLruOrder();
    if (!isUserGesture && mounted) {
      final settings = _settings;
      final isDark = settings.isDarkMode;
      final isRtl = L10n.isRtl(context);
      ThemedSnackbar.show(
        context,
        message: isRtl
            ? 'تم فتح علامة تبويب في الخلفية'
            : 'Opened in background tab',
        color: isDark ? AppTheme.neonBlue : AppTheme.lightNeonBlue,
        icon: Icons.tab_rounded,
        isDarkMode: isDark,
      );
    }
  }

  /// Silently follows HTTP redirects from a blocked ad popup URL.
  /// If the redirect chain ends at a downloadable file (APK, ZIP, video, etc.)
  /// the XDM download sheet is shown instead of opening a tab.
  /// If it ends at a download gateway host/page, opens it in a tab.
  Future<void> _followAndInterceptAdRedirect(
      String adUrl, BrowserTab parentTab) async {
    try {
      final referer = parentTab.url.isNotEmpty ? parentTab.url : adUrl;
      final check =
          await _interceptor.verifyContentType(adUrl, referer: referer);
      final finalUrl = check.finalUrl;
      final contentType = check.contentType;

      // If the server explicitly returned an HTML webpage, never hijack it as a download
      // even when the URL path looks like a file extension.
      final isDownload = !check.isHtmlPage &&
          (check.isBinaryDownload ||
              (check.isInconclusive &&
                  (BrowserDetector.isAutoDownloadable(finalUrl) ||
                      _interceptor.shouldIntercept(
                          tabUrl: parentTab.url, requestUrl: finalUrl))));

      if (isDownload && mounted) {
        _log.info(
            '[Browser] Ad redirect resolved to download: $finalUrl (type: $contentType)');
        _showInterceptionSheet(context, finalUrl);
        return;
      }

      // Allowlist check: if allowlisted, bypass ad blocking and open in tab
      final service = AdBlockerService.instance;
      final isAllowlisted =
          service.isAllowListed(finalUrl) || service.isAllowListed(adUrl);

      // 3. If popup landed on an ad page or blocked domain, drop it (unless allowlisted)
      final isAdBlocked = !isAllowlisted &&
          (_adBlocker.shouldBlock(finalUrl) || _adBlocker.shouldBlock(adUrl));
      if (isAdBlocked) {
        _log.info(
            '[Browser] Ad redirect resolved to blocked ad page: $finalUrl');
        return;
      }

      // 4. If popup landed on a legitimate file host / download gateway, open in tab
      final lowerFinal = finalUrl.toLowerCase();
      final isKnownFileHost = lowerFinal.contains('dlhaven') ||
          lowerFinal.contains('mediafire') ||
          lowerFinal.contains('mega.nz') ||
          lowerFinal.contains('pixeldrain') ||
          lowerFinal.contains('gofile') ||
          lowerFinal.contains('workupload') ||
          lowerFinal.contains('1fichier') ||
          lowerFinal.contains('github.com') ||
          lowerFinal.contains('drive.google.com') ||
          lowerFinal.contains('drive.usercontent.google.com') ||
          lowerFinal.contains('dropbox.com') ||
          lowerFinal.contains('dl.dropboxusercontent.com') ||
          lowerFinal.contains('onedrive.live.com') ||
          lowerFinal.contains('1drv.ms') ||
          lowerFinal.contains('sharepoint.com') ||
          lowerFinal.contains('wetransfer.com') ||
          lowerFinal.contains('we.tl') ||
          lowerFinal.contains('box.com') ||
          lowerFinal.contains('sourceforge.net') ||
          lowerFinal.contains('buzzheavier') ||
          lowerFinal.contains('apkpure.com') ||
          lowerFinal.contains('apkpure.net') ||
          lowerFinal.contains('apkmirror.com') ||
          lowerFinal.contains('uptodown.com') ||
          lowerFinal.contains('uptodown.net') ||
          lowerFinal.contains('softpedia.com') ||
          lowerFinal.contains('filecr.com') ||
          lowerFinal.contains('fuckingfast.co') ||
          lowerFinal.contains('datanodes.to') ||
          lowerFinal.contains('multiup.io') ||
          lowerFinal.contains('sendfile.su') ||
          lowerFinal.contains('rutor.info') ||
          lowerFinal.contains('archive.org') ||
          lowerFinal.contains('uploadhaven') ||
          lowerFinal.contains('turbobit') ||
          lowerFinal.contains('rapidgator') ||
          lowerFinal.contains('nitroflare') ||
          lowerFinal.contains('krakenfiles') ||
          lowerFinal.contains('send.cm') ||
          AdBlockerService.isLikelyDownloadUrl(finalUrl);

      if (isKnownFileHost && mounted) {
        _log.info(
            '[Browser] Ad redirect was legitimate file host, opening background tab: $finalUrl');
        _evictStaleAdTabs();
        final newTab = _createNewTab(
          initialUrl: finalUrl,
          isIncognito: parentTab.isIncognito,
          origin: TabOrigin.redirect,
        );
        _redirectGuard.reset(newTab.id);
        _tabManager.addTab(newTab, switchToTab: false);
        _updateLruOrder();
        if (mounted) {
          final settings = _settings;
          final isDark = settings.isDarkMode;
          final isRtl = L10n.isRtl(context);
          ThemedSnackbar.show(
            context,
            message: isRtl
                ? 'تم فتح علامة تبويب في الخلفية'
                : 'Opened in background tab',
            color: isDark ? AppTheme.neonBlue : AppTheme.lightNeonBlue,
            icon: Icons.tab_rounded,
            isDarkMode: isDark,
          );
        }
      }
    } catch (e) {
      _log.fine('[Browser] Ad redirect follow error: $e');
    }
  }

  @override
  void _cancelElementPicker(BrowserTab? tab) {
    if (mounted && _isPickerModeActive) {
      setState(() {
        _isPickerModeActive = false;
      });
    } else {
      _isPickerModeActive = false;
    }
    if (tab != null && !tab.isDisposed) {
      try {
        tab.controller
            ?.evaluateJavascript(source: ElementPickerService.cancelScript)
            .catchError((_) => null);
      } catch (_) {}
    }
  }

  @override
  void _handlePickerMessageForTab(
    BrowserTab tab,
    BrowserJsMessage message,
  ) {
    if (!mounted || tab.isDisposed) return;
    if (_currentTabIndex < 0 || _currentTabIndex >= _tabs.length) return;
    if (_tabs[_currentTabIndex].id != tab.id) return;

    final raw = message.message.trim();
    if (raw == 'cancel') {
      if (_isPickerModeActive) {
        setState(() {
          _isPickerModeActive = false;
        });
      }
      return;
    }

    String? selector;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map<String, dynamic>) {
        if (decoded['action'] == 'cancel') {
          if (_isPickerModeActive) {
            setState(() {
              _isPickerModeActive = false;
            });
          }
          return;
        }
        selector = decoded['selector'] as String?;
      }
    } catch (e) {
      _log.warning('[DMX Browser] Failed to decode picker message: $e');
      return;
    }

    if (selector == null || selector.trim().isEmpty) return;
    final cleanSelector = ElementPickerService.sanitizeSelector(selector);
    if (cleanSelector.isEmpty) return;
    setState(() {
      _isPickerModeActive = false;
    });
    _confirmBlockElement(tab, cleanSelector);
  }

  void _confirmBlockElement(BrowserTab tab, String selector) {
    final settings = _settings;
    final isDark = settings.isDarkMode;
    final isRtl = L10n.isRtl(context);
    final accent = isDark ? AppTheme.neonBlue : AppTheme.lightNeonBlue;
    final host = tab.host;
    final cssRule = ElementPickerService.blockRule(selector);
    if (cssRule.isEmpty) return;
    var siteOnly = host.isNotEmpty;

    showDialog<void>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (statefulCtx, setDialogState) {
          final displayRule = siteOnly && host.isNotEmpty
              ? ElementPickerService.siteScopedRule(host, selector)
              : cssRule;
          return AlertDialog(
            backgroundColor: isDark ? AppTheme.surface : AppTheme.lightSurface,
            title: Text(L10n.of(statefulCtx, 'block_element')),
            content: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    siteOnly && host.isNotEmpty
                        ? (isRtl
                            ? 'إخفاء هذا العنصر على $host؟'
                            : 'Hide this element on $host?')
                        : (isRtl
                            ? 'إخفاء هذا العنصر على جميع المواقع؟'
                            : 'Hide this element on every page?'),
                    style: TextStyle(
                      color: isDark
                          ? AppTheme.textPrimary
                          : AppTheme.lightTextPrimary,
                    ),
                  ),
                  const SizedBox(height: 8),
                  SelectableText(
                    displayRule,
                    style: TextStyle(
                      fontFamily: 'monospace',
                      fontSize: 12,
                      color: accent,
                    ),
                  ),
                  if (host.isNotEmpty) ...[
                    const SizedBox(height: 8),
                    CheckboxListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      value: siteOnly,
                      title: Text(
                        isRtl ? 'لهذا الموقع فقط ($host)' : 'Only on $host',
                        style: const TextStyle(fontSize: 12),
                      ),
                      onChanged: (val) =>
                          setDialogState(() => siteOnly = val ?? true),
                    ),
                  ],
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialogContext),
                child: Text(L10n.of(context, 'cancel_btn_uppercase')),
              ),
              FilledButton(
                style: FilledButton.styleFrom(
                  backgroundColor: accent,
                  foregroundColor: AppTheme.inkOn(accent),
                ),
                onPressed: () async {
                  Navigator.pop(dialogContext);
                  if (siteOnly && host.isNotEmpty) {
                    final current = await _siteSettingsStore.getForHost(host);
                    final updatedCss = <String>{
                      ...(current.customCss ?? const <String>[]),
                      cssRule,
                    }.toList();
                    await _siteSettingsStore.updateForHost(
                      host,
                      current.copyWith(customCss: updatedCss),
                    );
                  } else {
                    await _adBlocker.addCustomRule(cssRule);
                  }
                  // Apply immediately into the live DOM without needing a reload,
                  // then reload if needed.
                  if (!tab.isDisposed) {
                    try {
                      await tab.controller?.evaluateJavascript(source: '''
                        (function() {
                          var s = document.createElement('style');
                          s.textContent = ${jsonEncode(cssRule)};
                          if (document.head) document.head.appendChild(s);
                        })();
                      ''');
                    } catch (_) {}
                  }
                  if (mounted) {
                    ThemedSnackbar.show(
                      context,
                      message: L10n.of(context, 'element_blocked',
                          args: {'selector': selector}),
                      color: accent,
                      icon: Icons.block,
                      isDarkMode: settings.isDarkMode,
                    );
                    if (!tab.isHome && !tab.isDisposed) {
                      await _safeReloadTab(tab);
                    }
                  }
                },
                child: Text(L10n.of(context, 'block_btn')),
              ),
            ],
          );
        },
      ),
    );
  }

  @override
  void _openInNewTab(
    String url, {
    bool isIncognito = false,
    bool switchToTab = false,
    TabOrigin origin = TabOrigin.userDirect,
    int? windowId,
  }) {
    if (!mounted || (url.isEmpty && windowId == null)) return;
    if (url.startsWith('magnet:') || isMagnetUrl(url)) {
      _log.info('[Browser] Intercepted magnet URL in _openInNewTab: $url');
      AddDownloadDialog.show(context, prefilledUrl: url);
      return;
    }
    final newTab = _createNewTab(
      initialUrl: url.isEmpty ? 'about:blank' : url,
      isIncognito: isIncognito,
      origin: origin,
      windowId: windowId,
    );
    _redirectGuard.reset(newTab.id);
    _tabManager.addTab(newTab, switchToTab: switchToTab);
    _updateLruOrder();
  }

  @override
  void _suggestDownload(String url, PageClassification classification) {
    if (!mounted) return;
    final settings = _settings;
    final isDark = settings.isDarkMode;

    ThemedSnackbar.show(
      context,
      message: classification.detectedFileName != null
          ? 'Download available: ${classification.detectedFileName}'
          : 'Downloadable content detected',
      color: isDark ? AppTheme.neonGreen : AppTheme.lightNeonGreen,
      icon: Icons.download_rounded,
      isDarkMode: isDark,
      actionLabel: 'DOWNLOAD',
      onAction: () => _startDirectDownload(url,
          suggestedName: classification.detectedFileName),
    );
  }

  @override
  void _showAdWarning(BuildContext context, String url) {
    if (!mounted) return;
    final settings = _settings;
    ThemedSnackbar.show(
      context,
      message: 'This page might be an advertisement',
      color: AppTheme.neonAmber,
      icon: Icons.warning_amber_rounded,
      isDarkMode: settings.isDarkMode,
    );
  }

  @override
  void _openInBackgroundTab(String url, {bool isIncognito = false}) {
    if (!mounted || url.isEmpty) return;
    _openInNewTab(url, isIncognito: isIncognito, switchToTab: false);
    final isDark = context.read<SettingsProvider>().isDarkMode;
    ThemedSnackbar.show(
      context,
      message: L10n.of(context, 'redirect_bg_opened'),
      color: isDark ? AppTheme.neonBlue : AppTheme.lightNeonBlue,
      icon: Icons.tab_rounded,
      isDarkMode: isDark,
    );
  }

  @override
  void _onDashboardScroll() {
    if (!_dashboardScrollController.hasClients) return;
    final y = _dashboardScrollController.offset;
    _handleScroll(y);
  }

  @override
  void _handleScroll(double y) {
    if (!mounted) return;
    final now = DateTime.now().millisecondsSinceEpoch;
    if (now - _lastScrollTimeMs < 16) return;
    _lastScrollTimeMs = now;

    final downloadProvider = context.read<DownloadProvider>();
    if (downloadProvider.activeTabIndex != 1) return;

    final activeTab = _tabManager.activeTab;
    final allowAutoHide = _settings.autoHideToolbar &&
        !_isFocused &&
        !_findPanelVisible &&
        activeTab != null &&
        !activeTab.isHome &&
        !_isFullscreenVideo;
    // Ignore synthetic WebView viewport-resize scroll events right after
    // toggling toolbar visibility so the bar never jitters/bounces.
    if (now - _lastBarToggleTimeMs < 250) {
      _lastScrollY = y;
      return;
    }

    final delta = y - _lastScrollY;
    bool shouldShow = _showBarsNotifier.value;
    if (!allowAutoHide || y <= 16) {
      shouldShow = true;
    } else if (delta > 28 && y > 56) {
      shouldShow = false;
    } else if (delta < -18) {
      shouldShow = true;
    }
    if (_showBarsNotifier.value != shouldShow) {
      _lastBarToggleTimeMs = now;
      _showBarsNotifier.value = shouldShow;
    }

    if (_lastNavbarVisible != shouldShow) {
      _lastNavbarVisible = shouldShow;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          downloadProvider.setNavbarVisible(shouldShow);
        }
      });
    }
    _lastScrollY = y;
  }
}
