part of 'browser_screen.dart';

/// WebView wiring: controller setup, page start/stop/url events,
/// script injection, favicon fetch, autofill, and background suspension.
mixin _WebViewMixin on _BrowserScreenStateBase {
  @override
  Future<void> _safeReloadTab(BrowserTab tab) async {
    if (!mounted || tab.isDisposed) return;

    if (tab.hasCrashed) {
      setState(() {
        tab.hasCrashed = false;
        tab.hasError = false;
        tab.errorDescription = null;
        tab.isTimedOut = false;
        tab.isLoading = true;
        tab.controller = null;
      });
      return;
    }

    setState(() {
      tab.hasError = false;
      tab.errorDescription = null;
      tab.isTimedOut = false;
      tab.isLoading = true;
    });

    final controller = tab.controller;
    if (controller != null) {
      try {
        await controller.reload();
        return;
      } catch (e) {
        _log.warning('[Browser] controller.reload() failed: $e');
        try {
          if (!tab.isDisposed &&
              tab.url.isNotEmpty &&
              tab.url != 'about:blank') {
            await controller.loadUrl(
              urlRequest: URLRequest(url: WebUri(tab.url)),
            );
            return;
          }
        } catch (e2) {
          _log.warning('[Browser] controller.loadUrl() failed: $e2');
        }
      }
    }

    if (mounted && !tab.isDisposed) {
      setState(() {
        tab.controller = null;
      });
    }
  }

  @override
  Future<void> _refreshTabForPull(BrowserTab tab) async {
    await _safeReloadTab(tab);

    // Keep the native indicator visible until loading completes or at most 3 seconds.
    int elapsed = 0;
    while (mounted && !tab.isDisposed && tab.isLoading && elapsed < 3000) {
      await Future<void>.delayed(const Duration(milliseconds: 200));
      elapsed += 200;
    }

    if (tab.isDisposed) return;
    final pullToRefresh = tab.pullToRefreshController;
    if (pullToRefresh != null) {
      try {
        await pullToRefresh.endRefreshing();
      } catch (_) {
        // The controller may be disposed during tab eviction.
      }
    }
  }

  @override
  Future<void> _applySiteSettings(BrowserTab tab, String url) async {
    if (!mounted || tab.isDisposed || tab.controller == null) return;
    final settings = _settings;
    final host = Uri.tryParse(url)?.host.toLowerCase() ?? '';
    final siteSettings = await _siteSettingsStore.getForHost(host);
    if (!mounted || tab.isDisposed || tab.controller == null) return;
    final isSensitiveAuth = RedirectGuard.isSensitiveAuthOrChallengeUrl(url);
    final isDesktop = siteSettings.desktopMode ?? settings.desktopMode;
    final isUserAllowListed = _adBlocker.isUserAllowListed(url);
    final isAdBlock = !isSensitiveAuth &&
        (siteSettings.adBlockEnabled ?? AdBlockerService.instance.isEnabled) &&
        !isUserAllowListed;
    // Always present a clean standard Chrome UA (never WebView `; wv)` or iOS
    // Safari) on Google Sign-In / OAuth pages so BotGuard allows login.
    final userAgent = isDesktop
        ? FingerprintManager.desktopUserAgent
        : (isSensitiveAuth
            ? FingerprintManager.mobileUserAgent
            : _resolveUserAgent(
                isIncognito: tab.isIncognito,
                settings: settings,
              ));
    final pinchZoom = isDesktop || settings.pinchToZoom;
    final preferredContentMode = isDesktop
        ? UserPreferredContentMode.DESKTOP
        : UserPreferredContentMode.RECOMMENDED;
    final desiredBlockers =
        isAdBlock ? _adBlocker.contentBlockers : <ContentBlocker>[];
    final desiredForceDark =
        _effectiveForceDark(settings) ? ForceDark.ON : ForceDark.OFF;
    final desiredMixedContent = settings.httpsOnly
        ? MixedContentMode.MIXED_CONTENT_NEVER_ALLOW
        : MixedContentMode.MIXED_CONTENT_COMPATIBILITY_MODE;
    final desiredBlockImages = settings.blockImages;
    try {
      final currentSettings = await tab.controller?.getSettings();
      if (!mounted || tab.isDisposed || tab.controller == null) return;
      if (currentSettings != null) {
        final hasBlockers =
            currentSettings.contentBlockers?.isNotEmpty ?? false;
        final wantsBlockers = desiredBlockers.isNotEmpty;
        // Fast-path: Avoid disruptive mid-load setSettings() calls when all
        // effective settings already match.
        if (currentSettings.userAgent == userAgent &&
            currentSettings.supportZoom == pinchZoom &&
            currentSettings.incognito == tab.isIncognito &&
            currentSettings.preferredContentMode == preferredContentMode &&
            currentSettings.blockNetworkImage == desiredBlockImages &&
            currentSettings.forceDark == desiredForceDark &&
            currentSettings.mixedContentMode == desiredMixedContent &&
            currentSettings.safeBrowsingEnabled == true &&
            currentSettings.allowFileAccess == false &&
            currentSettings.allowContentAccess == false &&
            hasBlockers == wantsBlockers &&
            currentSettings.useShouldInterceptRequest == true) {
          return;
        }
        currentSettings.useShouldOverrideUrlLoading = true;
        currentSettings.useOnDownloadStart = true;
        currentSettings.useHybridComposition = true;
        currentSettings.useShouldInterceptRequest = true;
        currentSettings.userAgent = userAgent;
        currentSettings.preferredContentMode = preferredContentMode;
        currentSettings.supportZoom = pinchZoom;
        currentSettings.incognito = tab.isIncognito;
        currentSettings.contentBlockers = desiredBlockers;
        currentSettings.blockNetworkImage = desiredBlockImages;
        currentSettings.forceDark = desiredForceDark;
        currentSettings.mixedContentMode = desiredMixedContent;
        currentSettings.safeBrowsingEnabled = true;
        currentSettings.allowFileAccess = false;
        currentSettings.allowContentAccess = false;
        currentSettings.allowFileAccessFromFileURLs = false;
        currentSettings.allowUniversalAccessFromFileURLs = false;
        currentSettings.sharedCookiesEnabled = !tab.isIncognito;
        currentSettings.javaScriptEnabled = true;
        currentSettings.domStorageEnabled = true;
        currentSettings.databaseEnabled = true;
        currentSettings.thirdPartyCookiesEnabled = true;
        currentSettings.cacheEnabled = true;
        currentSettings.supportMultipleWindows = true;
        currentSettings.javaScriptCanOpenWindowsAutomatically = true;
        await tab.controller?.setSettings(settings: currentSettings);
      } else {
        await tab.controller?.setSettings(
          settings: InAppWebViewSettings(
            useShouldOverrideUrlLoading: true,
            useOnDownloadStart: true,
            useHybridComposition: true,
            useShouldInterceptRequest: true,
            userAgent: userAgent,
            preferredContentMode: preferredContentMode,
            supportZoom: pinchZoom,
            incognito: tab.isIncognito,
            contentBlockers: desiredBlockers,
            blockNetworkImage: desiredBlockImages,
            forceDark: desiredForceDark,
            mixedContentMode: desiredMixedContent,
            safeBrowsingEnabled: true,
            allowFileAccess: false,
            allowContentAccess: false,
            allowFileAccessFromFileURLs: false,
            allowUniversalAccessFromFileURLs: false,
            sharedCookiesEnabled: !tab.isIncognito,
            javaScriptEnabled: true,
            domStorageEnabled: true,
            databaseEnabled: true,
            thirdPartyCookiesEnabled: true,
            cacheEnabled: true,
            supportMultipleWindows: true,
            javaScriptCanOpenWindowsAutomatically: true,
          ),
        );
      }
    } catch (e) {
      _log.warning('[Browser] Failed to apply site settings: $e');
    }
  }

  @override
  void _configureController(BrowserTab tab, InAppWebViewController controller) {
    if (tab.isDisposed) return;
    tab.controller = controller;

    // Register JS handlers (channels)
    controller.addJavaScriptHandler(
      handlerName: _longPressChannel,
      callback: (args) {
        if (!mounted || tab.isDisposed) return;
        final msg = args.isNotEmpty ? args.first.toString() : '';
        _handleLongPressMessageForTab(tab, BrowserJsMessage(message: msg));
      },
    );
    controller.addJavaScriptHandler(
      handlerName: _popupsChannel,
      callback: (args) {
        if (!mounted || tab.isDisposed) return;
        final msg = args.isNotEmpty ? args.first.toString() : '';
        _handlePopupMessageForTab(tab, BrowserJsMessage(message: msg));
      },
    );
    controller.addJavaScriptHandler(
      handlerName: _pickerChannel,
      callback: (args) {
        if (!mounted || tab.isDisposed) return;
        final msg = args.isNotEmpty ? args.first.toString() : '';
        _handlePickerMessageForTab(tab, BrowserJsMessage(message: msg));
      },
    );

    // UX 3.19: Form autofill — persist submitted form values per host.
    controller.addJavaScriptHandler(
      handlerName: _autofillChannel,
      callback: (args) {
        if (!mounted || tab.isDisposed) return;
        final msg = args.isNotEmpty ? args.first.toString() : '';
        _handleAutofillMessage(tab, msg);
      },
    );

    // 1DM Parity: Real-time event-driven media sniffer bridge
    controller.addJavaScriptHandler(
      handlerName: 'DMX_MediaDetected',
      callback: (args) {
        if (!mounted || tab.isDisposed) return;
        final msg = args.isNotEmpty ? args.first.toString() : '';
        if (msg.isEmpty) return;
        try {
          final data = jsonDecode(msg) as Map<String, dynamic>;
          final url = data['url'] as String? ?? '';
          final mime = data['mime'] as String? ?? '';
          final label = data['label'] as String? ?? '';
          final title = data['pageTitle'] as String? ?? '';
          final pageUrl = data['pageUrl'] as String? ?? '';
          if (url.isNotEmpty) {
            if (label == 'HTML5 Video/Audio') {
              tab.isPlayingAudio = true;
            }
            _sniffer.recordDetectedMedia(
              tab.id,
              url: url,
              mime: mime,
              label: label,
              pageTitle: title,
              pageUrl: pageUrl,
            );
          }
        } catch (e) {
          _log.fine('[MediaDetected] Failed to parse message: $e');
        }
      },
    );

    // Feature 1: Chunked blob: URI download bridge
    controller.addJavaScriptHandler(
      handlerName: BlobDownloadBridge.jsHandlerName,
      callback: (args) {
        if (!mounted || tab.isDisposed) return;
        final msg = args.isNotEmpty ? args.first.toString() : '';
        if (msg.isNotEmpty) {
          unawaited(_blobDownloadBridge.handleJsMessage(msg));
        }
      },
    );
  }

  Future<void> _handleAutofillMessage(BrowserTab tab, String message) async {
    if (!mounted || tab.isDisposed) return;
    final settings = _settings;
    // Privacy guard: NEVER persist form autofill data in Incognito mode.
    if (!settings.formAutofill ||
        tab.isIncognito ||
        settings.incognitoEnabled ||
        message.isEmpty) {
      return;
    }
    try {
      final data = jsonDecode(message) as Map<String, dynamic>;
      final fields = data['fields'] as Map<String, dynamic>?;
      final url = data['url'] as String? ?? tab.url;
      if (fields == null || fields.isEmpty) return;
      final host = Uri.tryParse(url)?.host.toLowerCase() ?? '';
      if (host.isEmpty) return;
      final prefs = await SharedPreferences.getInstance();
      final key = 'browser_autofill_$host';
      final existing = prefs.getString(key);
      final Map<String, dynamic> stored =
          existing == null ? {} : jsonDecode(existing) as Map<String, dynamic>;
      for (final entry in fields.entries) {
        final name = entry.key.toLowerCase();
        final value = entry.value.toString();
        if (value.length > 200 || value.length < 2) continue;
        const sensitiveKeywords = [
          'password',
          'token',
          'secret',
          'card',
          'cvv',
          'pan',
          'ssn',
          'social_security',
          'credit',
          'debit',
          'iban',
          'swift',
          'routing',
        ];
        if (sensitiveKeywords.any((kw) => name.contains(kw))) {
          continue;
        }
        if (name.contains('email') ||
            name.contains('user') ||
            name.contains('name')) {
          stored[name] = value;
        } else if (stored.length < 12) {
          stored[name] = value;
        }
      }
      if (stored.isNotEmpty) {
        await prefs.setString(key, jsonEncode(stored));
      }
    } catch (e, st) {
      Logger('browser_screen')
          .warning('[browser_screen] autofill save failed', e, st);
    }
  }

  @override
  void _onPageStart(BrowserTab tab, String url) async {
    if (!mounted || tab.isDisposed) return;
    // Do NOT reset (_navigatingBackForwardTabIds[tab.id] ?? false) here. Page lifecycle callbacks
    // (onLoadStart/onLoadStop/onUrlChange) fire BEFORE client-side redirects
    // (e.g. Google search meta-refresh / JS redirects). Resetting the flag
    // here causes shouldOverrideUrlLoading to intercept the redirect and
    // dismiss the page the user is trying to navigate back/forward to.
    // The flag is managed solely by the timed reset in _goBack/_goForward.
    if (url.startsWith('magnet:') || isMagnetUrl(url)) {
      _log.info(
          '[Browser] Stopped webview from navigating to magnet scheme: $url');
      tab.controller?.stopLoading();
      if (await tab.controller?.canGoBack() == true) {
        await tab.controller?.goBack();
      }
      if (mounted && !tab.isDisposed) {
        setState(() {
          tab.isLoading = false;
        });
        AddDownloadDialog.show(context, prefilledUrl: url);
      }
      return;
    }
    if (url.isNotEmpty &&
        url != 'about:blank' &&
        _adBlocker.isEnabled &&
        !RedirectGuard.isSensitiveAuthOrChallengeUrl(url) &&
        !AdBlockerService.isLikelyDownloadUrl(url) &&
        !BrowserDetector.isAutoDownloadable(url) &&
        _adBlocker.shouldBlock(url, pageUrl: tab.url)) {
      _adBlocker.recordBlocked(url);
      tab.controller?.stopLoading();
      if (_closeAdBlockedTabIfAppropriate(tab, blockedUrl: url)) {
        return;
      }
    }
    tab.hasCrashed = false;
    tab.hasError = false;
    tab.errorDescription = null;
    tab.isTimedOut = false;

    // Exit reader mode overlay if navigating to a normal web URL on the reader tab.
    if (_readerTabId == tab.id &&
        (url.startsWith('http://') || url.startsWith('https://'))) {
      _readerControlsVisible = false;
      _readerArticle = null;
      _readerTabId = null;
      _readerOriginalUrl = null;
    }

    _loadingTimeoutTimers[tab.id]?.cancel();
    _loadingTimeoutTimers[tab.id] = Timer(
      const Duration(seconds: 25),
      () {
        if (mounted && !tab.isDisposed && tab.isLoading) {
          setState(() {
            tab.isTimedOut = true;
          });
        }
      },
    );

    // Watchdog: If Chromium reaches >= 45% progress but stalls waiting for
    // non-critical lingering subresources, check if the DOM is already ready.
    _stallCheckTimers[tab.id]?.cancel();
    _stallCheckTimers[tab.id] = Timer(
      const Duration(seconds: 5),
      () async {
        if (!mounted ||
            tab.isDisposed ||
            !tab.isLoading ||
            tab.progress < 0.45) {
          return;
        }
        try {
          final state = await tab.controller?.evaluateJavascript(
            source: 'document.readyState',
          );
          if (state == 'interactive' || state == 'complete') {
            if (mounted && !tab.isDisposed && tab.isLoading) {
              setState(() {
                tab.isLoading = false;
                tab.isTimedOut = false;
                tab.progress = 1.0;
              });
            }
          }
        } catch (_) {}
      },
    );

    if (mounted && !tab.isDisposed) {
      final downloadProvider = context.read<DownloadProvider>();
      setState(() {
        tab.isLoading = true;
        tab.progress = 0.0;
        tab.lastRenderedProgress = 0;
        tab.updateUrl(_cleanUrl(url));
        if (_currentTabIndex >= 0 &&
            _currentTabIndex < _tabs.length &&
            _tabs[_currentTabIndex].id == tab.id &&
            !_isFocused) {
          _urlController.text = tab.url;
        }
        _detectedDownloadUrls.remove(tab.id);
        _detectedPlaylistUrls.remove(tab.id);
        _detectedMediaSources.remove(tab.id);
        _mediaScanFailed.remove(tab.id);
        _mediaScanTimers[tab.id]?.cancel();
      });
      downloadProvider.setNavbarVisible(true);
    } else {
      return;
    }

    // Apply UA (including clean Chrome UA on Google Auth), desktop mode,
    // image blocking, force-dark, HTTPS mixed-content, and content blockers in
    // one coalesced setSettings() call instead of racing _applyUserAgent vs
    // _applySiteSettings.
    unawaited(_applySiteSettings(tab, url));

    // Skip aggressive/duplicate JS injections on sensitive auth/challenge pages;
    // early user scripts (long-press, antiDetect, earlyJs, media sniffer,
    // window.open defuser) are already injected at AT_DOCUMENT_START via
    // initialUserScripts, avoiding 5 redundant IPC calls per navigation.
    if (!RedirectGuard.isSensitiveAuthOrChallengeUrl(url)) {
      tab.controller
          ?.evaluateJavascript(source: AdBlockerService.intervalCleanupJs)
          .catchError((_) {});
      if (_customJs.isNotEmpty || _customCss.isNotEmpty) {
        _injectCustomJsCss(tab);
      }
      final settings = _settings;
      if (settings.desktopMode) {
        _injectDesktopModeScript(tab, settings);
      }
    }

    _updateNavState();
    _delayed(const Duration(milliseconds: 500), _updateNavState);
  }

  @override
  void _onPageStop(BrowserTab tab, String url) {
    if (!mounted || tab.isDisposed) return;
    _navStateDebounceTimer?.cancel();
    _navStateDebounceTimer = Timer(const Duration(milliseconds: 400), () {
      if (mounted) _updateNavState();
    });
    _loadingTimeoutTimers[tab.id]?.cancel();
    _stallCheckTimers[tab.id]?.cancel();
    _backForwardResetTimers[tab.id]?.cancel();
    _backForwardResetTimers.remove(tab.id);
    _navigatingBackForwardTabIds[tab.id] = false;
    final settings = _settings;
    // _injectAllScripts already injects cosmetic adblock CSS, scriptlets,
    // force-dark, image-blocking CSS, and anti-fingerprinting in batched groups.
    unawaited(_injectAllScripts(tab, url));
    // UX 3.6: Tab favicons — fetch after page load.
    unawaited(_fetchFavicon(tab));
    // UX 3.19: Autofill saved form data for this host.
    unawaited(_autofillFormFields(tab));

    // Fix #6: Corrected operator precedence — previously evaluated as
    // (mounted && _customJs.isNotEmpty) || _customCss.isNotEmpty, which
    // showed the snackbar even when unmounted if CSS was non-empty.
    if (mounted && (_customJs.isNotEmpty || _customCss.isNotEmpty)) {
      _notifyScriptsInjected();
    }

    if (mounted && !tab.isDisposed) {
      setState(() {
        tab.isLoading = false;
        tab.isTimedOut = false;
        tab.progress = 1.0;
      });
      tab.controller?.getTitle().then((t) {
        if (!mounted || tab.isDisposed) return;
        final effectiveTitle = (t != null && t.trim().isNotEmpty)
            ? t.trim()
            : (Uri.tryParse(url)?.host.isNotEmpty == true
                ? Uri.tryParse(url)!.host
                : (tab.title.isNotEmpty ? tab.title : url));
        setState(() {
          tab.title = effectiveTitle;
        });
        if (!tab.isIncognito &&
            !settings.incognitoEnabled &&
            settings.saveBrowserHistory) {
          _recordHistory(url, title: effectiveTitle);
        }
      }).catchError((_) {
        if (!mounted || tab.isDisposed) return;
        final fallbackTitle = Uri.tryParse(url)?.host.isNotEmpty == true
            ? Uri.tryParse(url)!.host
            : (tab.title.isNotEmpty ? tab.title : url);
        if (!tab.isIncognito &&
            !settings.incognitoEnabled &&
            settings.saveBrowserHistory) {
          _recordHistory(url, title: fallbackTitle);
        }
      });
    }

    if (url.contains('accounts.google.com') ||
        url.contains('google.com/ServiceLogin') ||
        url.contains('google.com/accounts')) {
      tab.controller?.evaluateJavascript(source: '''
        (function() {
          var style = document.createElement('style');
          style.textContent = 'body, html { padding-bottom: 350px !important; }';
          document.head.appendChild(style);
          document.addEventListener('focusin', function(e) {
            if (e.target && e.target.scrollIntoView) {
              setTimeout(function() {
                e.target.scrollIntoView({behavior:'smooth', block:'center'});
              }, 350);
            }
          });
          if (window.visualViewport) {
            window.visualViewport.addEventListener('resize', function() {
              var el = document.activeElement;
              if (el && (el.tagName === 'INPUT' || el.tagName === 'TEXTAREA')) {
                setTimeout(function() {
                  el.scrollIntoView({behavior:'smooth', block:'center'});
                }, 100);
              }
            });
          }
        })();
      ''').catchError((_) => null);
    }

    if (!tab.isIncognito && !settings.incognitoEnabled) {
      final isYoutubeDomain = url.contains('youtube.com') ||
          url.contains('accounts.google.com') ||
          url.contains('google.com');
      if (isYoutubeDomain) {
        final now = DateTime.now();
        final lastAuth = _lastYoutubeAuthTimes[tab.id];
        if (lastAuth == null ||
            now.difference(lastAuth) > _youtubeAuthCooldown) {
          _lastYoutubeAuthTimes[tab.id] = now;
          YoutubeService.authenticateFromBrowser();
        }
      }
    }

    _navDebounce?.cancel();
    _navDebounce = Timer(const Duration(milliseconds: 300), () {
      if (mounted) _updateNavState();
    });

    if (!_isYoutubeHost(tab.url)) {
      _scheduleMediaScan(tab);
    }
  }

  @override
  void _onUrlChange(BrowserTab tab, String url) {
    if (!mounted || tab.isDisposed) return;
    if (url.startsWith('magnet:') || isMagnetUrl(url)) return;
    final cleanUrl = _cleanUrl(url);
    if (tab.url == cleanUrl) return;
    if (mounted) {
      // Bug #12 fix: capture the OLD url before setState overwrites tab.url.
      // After the setState below, tab.url == cleanUrl (the new URL), so using
      // tab.url here would remove the new URL's failure entry instead of the
      // old one — a minor memory leak that accumulates stale entries.
      final previousUrl = tab.url;
      setState(() {
        tab.updateUrl(cleanUrl);
        if (cleanUrl.isNotEmpty) {
          tab.isHome = false;
        }
        if (_currentTabIndex >= 0 &&
            _currentTabIndex < _tabs.length &&
            _tabs[_currentTabIndex].id == tab.id &&
            !_isFocused) {
          _urlController.text = tab.url;
        }
      });
      _saveTabs();
      _detectedDownloadUrls.remove(tab.id);
      _detectedPlaylistUrls.remove(tab.id);
      _detectedMediaSources.remove(tab.id);
      _mediaScanFailed.remove(tab.id);
      _ytDetectionFailed.remove(previousUrl);

      if (!_isYoutubeHost(tab.url)) {
        _scheduleMediaScan(tab);
      }

      _delayed(const Duration(milliseconds: 1000), () {
        if (mounted && !tab.isDisposed) {
          tab.controller?.getTitle().then((t) {
            if (t != null && t.isNotEmpty && mounted && !tab.isDisposed) {
              setState(() {
                tab.title = t;
              });
              _saveTabs();
            }
          }).catchError((_) {});
        }
      });
    }
    _updateNavState();
    _delayed(const Duration(milliseconds: 500), _updateNavState);
  }

  void _scheduleMediaScan(BrowserTab tab) {
    // per-tab media scan debounce used
    final tabId = tab.id;
    _mediaScanDebouncePerTab[tabId]?.cancel();
    _mediaScanDebouncePerTab[tabId] = Timer(const Duration(seconds: 3), () {
      if (mounted && !tab.isSuspended && !tab.isTimedOut) {
        _scanPageMedia(tab);
      }
    });
  }

  @override
  void _suspendBackgroundTabs() {
    for (var i = 0; i < _tabs.length; i++) {
      if (i == _currentTabIndex) continue;
      final tab = _tabs[i];
      if (tab.isHome || tab.isSuspended) continue;
      // Fix #3: Keep recently-used tabs (top 3 in the LRU list) alive.
      // Only suspend tabs that haven't been visited recently, so switching
      // back to a recent tab is instant rather than requiring a full reload.
      if (_lruTabIds.contains(tab.id)) continue;
      if (tab.isPlayingAudio || tab.isDownloading || tab.isPinned) continue;
      try {
        tab.controller?.evaluateJavascript(source: '''
          try { window.stop(); } catch(e) {}
          var media = document.querySelectorAll('video, audio');
          for (var m = 0; m < media.length; m++) { try { media[m].pause(); } catch(e) {} }
          if (window.__xdmScrollFixInterval) { clearInterval(window.__xdmScrollFixInterval); window.__xdmScrollFixInterval = null; }
          if (window.__xdmYtAdInterval) { clearInterval(window.__xdmYtAdInterval); window.__xdmYtAdInterval = null; }
        ''').catchError((_) => null);
      } catch (_) {}
      // Cancel pending loading timeout to prevent setState on a suspended tab.
      _loadingTimeoutTimers[tab.id]?.cancel();
      _loadingTimeoutTimers.remove(tab.id);
      _stallCheckTimers[tab.id]?.cancel();
      _stallCheckTimers.remove(tab.id);
      // Cancel pending media scan debounce.
      _mediaScanDebouncePerTab[tab.id]?.cancel();
      _mediaScanDebouncePerTab.remove(tab.id);
      tab.isSuspended = true;
      tab.isTimedOut = false;
      tab.isLoading = false;
      tab.controller = null;
      final ptr = tab.pullToRefreshController;
      tab.pullToRefreshController = null;
      if (ptr != null) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          try {
            ptr.dispose();
          } catch (_) {}
        });
      }
    }
  }

  @override
  void _resumeTab(BrowserTab tab) {
    if (!mounted || tab.isDisposed) return;
    final wasSuspended = tab.isSuspended;
    tab.isSuspended = false;
    _updateLruOrder();
    if (!wasSuspended && tab.controller != null) return;
    try {
      tab.pullToRefreshController ??= PullToRefreshController(
        settings: PullToRefreshSettings(color: AppTheme.neonBlue),
        onRefresh: () => _refreshTabForPull(tab),
      );
    } catch (_) {}

    // E13: Tab Suspension/Resume Visual Feedback
    setState(() {
      _restoringTabId = tab.id;
    });
    _delayed(const Duration(milliseconds: 300), () {
      if (mounted) {
        setState(() {
          _restoringTabId = null;
        });
      }
    });

    if (tab.controller != null) {
      _safeReloadTab(tab);
    }
  }

  @override
  Future<void> _enterFullscreenVideo(BrowserTab tab) async {
    if (!mounted || tab.isDisposed) return;
    _isFullscreenVideo = true;
    _fullscreenTabId = tab.id;
    _showBarsNotifier.value = false;
    try {
      await SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
      await SystemChrome.setPreferredOrientations(const [
        DeviceOrientation.landscapeLeft,
        DeviceOrientation.landscapeRight,
        DeviceOrientation.portraitUp,
      ]);
    } catch (e) {
      _log.fine('[Browser] Failed to enter fullscreen system UI: $e');
    }
  }

  @override
  Future<void> _exitFullscreenVideo({bool exitDomFullscreen = false}) async {
    final tabId = _fullscreenTabId;
    _isFullscreenVideo = false;
    _fullscreenTabId = null;
    if (mounted) {
      _showBarsNotifier.value = true;
    }
    if (exitDomFullscreen && tabId != null) {
      final idx = _tabs.indexWhere((t) => t.id == tabId);
      if (idx != -1 && !_tabs[idx].isDisposed) {
        try {
          await _tabs[idx].controller?.evaluateJavascript(source: '''
            try {
              if (document.fullscreenElement && document.exitFullscreen) {
                document.exitFullscreen();
              } else if (document.webkitExitFullscreen) {
                document.webkitExitFullscreen();
              }
            } catch (e) {}
          ''');
        } catch (_) {}
      }
    }
    try {
      await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
      await SystemChrome.setPreferredOrientations(const []);
    } catch (e) {
      _log.fine('[Browser] Failed to restore system UI after fullscreen: $e');
    }
  }

  @override
  Future<HttpAuthResponse> _promptHttpAuth(
    BrowserTab tab,
    URLAuthenticationChallenge challenge,
  ) async {
    if (!mounted || tab.isDisposed) {
      return HttpAuthResponse(action: HttpAuthResponseAction.CANCEL);
    }
    final space = challenge.protectionSpace;
    final host = space.host.trim().toLowerCase();
    final port = space.port;
    final realm = (space.realm ?? '').trim();
    final key = '$host:${port ?? 0}:$realm';
    final isIncognito = tab.isIncognito || _settings.incognitoEnabled;
    final prevFailures = challenge is HttpAuthenticationChallenge
        ? challenge.previousFailureCount
        : (_httpAuthAttempts[key] ?? 0);

    if (prevFailures > 0) {
      _sessionHttpAuthCache.remove(key);
    }

    final attempts = _httpAuthAttempts[key] ?? 0;
    if (prevFailures >= 3 || attempts >= 3) {
      _httpAuthAttempts.remove(key);
      return HttpAuthResponse(action: HttpAuthResponseAction.CANCEL);
    }

    if (!isIncognito && prevFailures == 0) {
      final cached = _sessionHttpAuthCache[key];
      if (cached != null) {
        return HttpAuthResponse(
          username: cached.username,
          password: cached.password,
          action: HttpAuthResponseAction.PROCEED,
          permanentPersistence: false,
        );
      }
    }

    if (_pendingHttpAuthPrompts.containsKey(key)) {
      final creds = await _pendingHttpAuthPrompts[key];
      if (creds == null) {
        return HttpAuthResponse(action: HttpAuthResponseAction.CANCEL);
      }
      return HttpAuthResponse(
        username: creds.username,
        password: creds.password,
        action: HttpAuthResponseAction.PROCEED,
        permanentPersistence: false,
      );
    }

    final completer = Completer<HttpAuthCredentials?>();
    _pendingHttpAuthPrompts[key] = completer.future;

    try {
      final creds = await HttpAuthDialog.show(
        context,
        host: host.isNotEmpty ? host : tab.host,
        realm: realm.isNotEmpty ? realm : null,
        port: port,
        isIncognito: isIncognito,
        isDarkMode: _settings.isDarkMode,
        previousFailureCount: prevFailures,
      );
      if (creds != null) {
        _httpAuthAttempts[key] = attempts + 1;
        if (!isIncognito && creds.rememberForSession) {
          _sessionHttpAuthCache[key] = creds;
        }
      } else {
        _httpAuthAttempts.remove(key);
      }
      if (!completer.isCompleted) completer.complete(creds);
      if (creds == null) {
        return HttpAuthResponse(action: HttpAuthResponseAction.CANCEL);
      }
      return HttpAuthResponse(
        username: creds.username,
        password: creds.password,
        action: HttpAuthResponseAction.PROCEED,
        permanentPersistence: false,
      );
    } catch (_) {
      if (!completer.isCompleted) completer.complete(null);
      return HttpAuthResponse(action: HttpAuthResponseAction.CANCEL);
    } finally {
      _pendingHttpAuthPrompts.remove(key);
    }
  }

  @override
  Future<bool> _promptSslTrust(String host, String errorSummary) async {
    if (!mounted) return false;
    final cleanHost = host.trim().toLowerCase();
    if (cleanHost.isNotEmpty && _sessionAllowedSslHosts.contains(cleanHost)) {
      return true;
    }
    if (cleanHost.isNotEmpty && _pendingSslPrompts.containsKey(cleanHost)) {
      return _pendingSslPrompts[cleanHost]!;
    }

    final completer = Completer<bool>();
    if (cleanHost.isNotEmpty) {
      _pendingSslPrompts[cleanHost] = completer.future;
    }

    try {
      final isDark = _settings.isDarkMode;
      final isRtl = L10n.isRtl(context);
      final red = isDark ? AppTheme.neonRed : AppTheme.lightNeonRed;
      final decision = await showDialog<bool>(
        context: context,
        barrierDismissible: false,
        builder: (dialogContext) {
          return AlertDialog(
            backgroundColor: isDark ? AppTheme.surface : AppTheme.lightSurface,
            shape:
                RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
            title: Row(
              children: [
                Icon(Icons.gpp_bad_rounded, color: red, size: 22),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    isRtl
                        ? 'تحذير: الاتصال غير خاص'
                        : 'Connection is not private',
                    style: TextStyle(
                      color: isDark
                          ? AppTheme.textPrimary
                          : AppTheme.lightTextPrimary,
                      fontSize: 16,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ),
              ],
            ),
            content: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    isRtl
                        ? 'شهادة الأمان (SSL/TLS) الخاصة بـ "${cleanHost.isEmpty ? "هذا الموقع" : cleanHost}" غير صالحة أو غير موثوقة. قد يحاول مهاجمون سرقة معلوماتك.'
                        : 'The security certificate for "${cleanHost.isEmpty ? "this site" : cleanHost}" is not trusted. Attackers might be trying to steal your information.',
                    style: TextStyle(
                      color: isDark
                          ? AppTheme.textSecondary
                          : AppTheme.lightTextSecondary,
                      fontSize: 13,
                      height: 1.4,
                    ),
                  ),
                  if (errorSummary.isNotEmpty) ...[
                    const SizedBox(height: 10),
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(8),
                      decoration: BoxDecoration(
                        color: red.withValues(alpha: 0.08),
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(color: red.withValues(alpha: 0.25)),
                      ),
                      child: Text(
                        errorSummary,
                        style: TextStyle(
                          fontFamily: 'monospace',
                          fontSize: 11,
                          color: red,
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(dialogContext).pop(true),
                child: Text(
                  isRtl ? 'المتابعة على مسؤوليتي' : 'Proceed anyway (unsafe)',
                  style: TextStyle(color: red, fontSize: 12),
                ),
              ),
              FilledButton(
                style: FilledButton.styleFrom(
                  backgroundColor:
                      isDark ? AppTheme.neonBlue : AppTheme.lightNeonBlue,
                  foregroundColor: AppTheme.inkOn(
                      isDark ? AppTheme.neonBlue : AppTheme.lightNeonBlue),
                ),
                onPressed: () => Navigator.of(dialogContext).pop(false),
                child: Text(isRtl ? 'العودة للأمان' : 'Go back to safety'),
              ),
            ],
          );
        },
      );
      final allow = decision == true;
      if (allow && cleanHost.isNotEmpty) {
        _sessionAllowedSslHosts.add(cleanHost);
      }
      completer.complete(allow);
      return allow;
    } catch (_) {
      completer.complete(false);
      return false;
    } finally {
      if (cleanHost.isNotEmpty) {
        _pendingSslPrompts.remove(cleanHost);
      }
    }
  }

  @override
  Future<PermissionResponse> _handleWebPermissionRequest(
    BrowserTab tab,
    PermissionRequest request,
  ) async {
    if (!mounted || tab.isDisposed) {
      return PermissionResponse(
        resources: request.resources,
        action: PermissionResponseAction.DENY,
      );
    }

    // Auto-allow Protected Media ID (EME/DRM playback) for non-incognito tabs
    // when that is the sole requested resource, otherwise ask user explicitly.
    if (request.resources.length == 1 &&
        request.resources.first == PermissionResourceType.PROTECTED_MEDIA_ID &&
        !tab.isIncognito &&
        !_settings.incognitoEnabled) {
      return PermissionResponse(
        resources: request.resources,
        action: PermissionResponseAction.GRANT,
      );
    }

    final isDark = _settings.isDarkMode;
    final isRtl = L10n.isRtl(context);
    final accent = isDark ? AppTheme.neonBlue : AppTheme.lightNeonBlue;
    final originHost = request.origin.host.isNotEmpty
        ? request.origin.host
        : request.origin.toString();
    final labels = request.resources.map((r) {
      if (r == PermissionResourceType.CAMERA) {
        return isRtl ? 'الكاميرا' : 'Camera';
      }
      if (r == PermissionResourceType.MICROPHONE) {
        return isRtl ? 'الميكروفون' : 'Microphone';
      }
      if (r == PermissionResourceType.CAMERA_AND_MICROPHONE) {
        return isRtl ? 'الكاميرا والميكروفون' : 'Camera & Microphone';
      }
      if (r == PermissionResourceType.PROTECTED_MEDIA_ID) {
        return isRtl ? 'تشغيل الوسائط المحمية (DRM)' : 'Protected media (DRM)';
      }
      if (r == PermissionResourceType.MIDI_SYSEX) {
        return 'MIDI devices';
      }
      return r.toString();
    }).join(', ');

    final granted = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: isDark ? AppTheme.surface : AppTheme.lightSurface,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: Row(
          children: [
            Icon(Icons.perm_device_information_rounded,
                color: accent, size: 20),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                isRtl ? 'طلب إذن للموقع' : 'Site permission request',
                style: const TextStyle(fontSize: 15),
              ),
            ),
          ],
        ),
        content: Text(
          isRtl
              ? 'يريد "$originHost" الوصول إلى: $labels'
              : '"$originHost" wants to access: $labels',
          style: TextStyle(
            color:
                isDark ? AppTheme.textSecondary : AppTheme.lightTextSecondary,
            fontSize: 13,
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: Text(isRtl ? 'رفض' : 'Deny'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: accent),
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: Text(isRtl ? 'سماح' : 'Allow'),
          ),
        ],
      ),
    );

    return PermissionResponse(
      resources: request.resources,
      action: granted == true
          ? PermissionResponseAction.GRANT
          : PermissionResponseAction.DENY,
    );
  }

  @override
  Future<GeolocationPermissionShowPromptResponse> _handleGeolocationPrompt(
    BrowserTab tab,
    String origin,
  ) async {
    if (!mounted || tab.isDisposed) {
      return GeolocationPermissionShowPromptResponse(
        origin: origin,
        allow: false,
        retain: false,
      );
    }
    final isDark = _settings.isDarkMode;
    final isRtl = L10n.isRtl(context);
    final accent = isDark ? AppTheme.neonBlue : AppTheme.lightNeonBlue;
    final host = Uri.tryParse(origin)?.host.isNotEmpty == true
        ? Uri.parse(origin).host
        : origin;

    final granted = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: isDark ? AppTheme.surface : AppTheme.lightSurface,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: Row(
          children: [
            Icon(Icons.location_on_outlined, color: accent, size: 20),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                isRtl ? 'الوصول إلى الموقع الجغرافي' : 'Location access',
                style: const TextStyle(fontSize: 15),
              ),
            ),
          ],
        ),
        content: Text(
          isRtl
              ? 'هل تسمح لـ "$host" بمعرفة موقعك الجغرافي؟'
              : 'Allow "$host" to access your device location?',
          style: TextStyle(
            color:
                isDark ? AppTheme.textSecondary : AppTheme.lightTextSecondary,
            fontSize: 13,
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: Text(isRtl ? 'رفض' : 'Deny'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: accent),
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: Text(isRtl ? 'سماح' : 'Allow'),
          ),
        ],
      ),
    );

    return GeolocationPermissionShowPromptResponse(
      origin: origin,
      allow: granted == true,
      retain: false,
    );
  }

  Future<void> _injectAllScripts(BrowserTab tab, String url) async {
    final settings = _settings;
    // Per-site custom JS/CSS from the per-host settings store.
    final host = Uri.tryParse(url)?.host.toLowerCase() ?? '';
    var siteCustomJs = '';
    var siteCustomCss = '';
    if (host.isNotEmpty) {
      try {
        final siteSettings = await _siteSettingsStore.getForHost(host);
        siteCustomJs = (siteSettings.customJs ?? const []).join('\n');
        siteCustomCss = (siteSettings.customCss ?? const []).join('\n');
        // Re-apply persisted per-host zoom on navigation.
        final zoom = siteSettings.zoomLevel;
        if (zoom != null && tab.controller != null) {
          final target = zoom.round();
          try {
            final currentSettings = await tab.controller?.getSettings();
            if (currentSettings != null && currentSettings.textZoom != target) {
              currentSettings.textZoom = target;
              await tab.controller?.setSettings(settings: currentSettings);
            }
          } catch (_) {}
        }
      } catch (e) {
        _log.warning('[Browser] Failed to load per-site settings: $e');
      }
    }
    await _scriptInjector.injectAllScripts(
      tab,
      url,
      settings: settings,
      adBlocker: AdBlockerService.instance,
      customJs: _customJs,
      customCss: _customCss,
      siteCustomJs: siteCustomJs,
      siteCustomCss: siteCustomCss,
    );
  }

  /// UX 3.6: Resolves the tab's favicon URL and downloads its bytes so the
  /// tab switcher / strip can render a favicon instead of a generic icon.
  Future<void> _fetchFavicon(BrowserTab tab) async {
    if (tab.isHome || tab.isIncognito) return;
    final controller = tab.controller;
    if (controller == null) return;
    final reqUrl = tab.url;
    String? faviconUrl;
    try {
      final favicons = await controller.getFavicons();
      if (favicons.isNotEmpty) {
        faviconUrl = favicons.first.url.toString();
      }
    } catch (_) {}
    if (faviconUrl == null) {
      try {
        final res = await controller.evaluateJavascript(source: '''
          (function() {
            var l = document.querySelector('link[rel~="icon"]') ||
                    document.querySelector('link[rel="shortcut icon"]');
            return l ? (l.href || '') : '';
          })();
        ''');
        final s = res?.toString().trim() ?? '';
        if (s.isNotEmpty && s != 'null') {
          if (s.startsWith('//')) {
            faviconUrl = 'https:$s';
          } else if (s.startsWith('/')) {
            final base = Uri.tryParse(tab.url);
            if (base != null && base.host.isNotEmpty) {
              faviconUrl = '${base.scheme}://${base.host}$s';
            } else {
              faviconUrl = s;
            }
          } else {
            faviconUrl = s;
          }
        }
      } catch (_) {}
    }
    if (faviconUrl == null ||
        faviconUrl.isEmpty ||
        tab.isDisposed ||
        tab.url != reqUrl) {
      return;
    }
    tab.faviconUrl = faviconUrl;
    try {
      final req = await _faviconHttpClient.getUrl(Uri.parse(faviconUrl));
      final resp = await req.close().timeout(const Duration(seconds: 5));
      if (resp.statusCode == 200) {
        if (resp.contentLength > BrowserTabUiState.maxFaviconBytes) {
          await resp.drain<void>();
          return;
        }
        final chunks = <int>[];
        var oversized = false;
        await for (final chunk in resp) {
          if (chunks.length + chunk.length >
              BrowserTabUiState.maxFaviconBytes) {
            oversized = true;
            break;
          }
          chunks.addAll(chunk);
        }
        if (oversized || chunks.isEmpty) return;
        final bytes = Uint8List.fromList(chunks);
        if (mounted && !tab.isDisposed && !tab.isIncognito && tab.url == reqUrl) {
          setState(() {
            tab.faviconBytes = bytes;
          });
        }
      }
    } catch (_) {
      // Favicon download is best-effort; the tab falls back to the globe icon.
    }
  }

  /// UX 3.19: Injects saved autofill data (if any) into the current page.
  Future<void> _autofillFormFields(BrowserTab tab) async {
    final settings = _settings;
    if (!settings.formAutofill || tab.isIncognito || tab.isHome || tab.url.isEmpty) return;
    final host = Uri.tryParse(tab.url)?.host.toLowerCase() ?? '';
    if (host.isEmpty) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString('browser_autofill_$host');
      if (raw == null || raw.isEmpty) return;
      final stored = jsonDecode(raw) as Map<String, dynamic>;
      final fields = stored.map((k, v) => MapEntry(k, v.toString()));
      if (fields.isEmpty) return;
      final script = ScriptInjector.buildAutofillScript(fields);
      if (script.isEmpty) return;
      await tab.controller?.evaluateJavascript(source: script);
    } catch (e, st) {
      Logger('browser_screen')
          .warning('[browser_screen] autofill injection failed', e, st);
    }
  }
}
