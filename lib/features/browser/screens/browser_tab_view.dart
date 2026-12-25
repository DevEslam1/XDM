part of 'browser_screen.dart';

class _BrowserTabView extends StatefulWidget {
  final BrowserTab tab;
  final _BrowserScreenStateBase state;
  final SettingsProvider settings;

  const _BrowserTabView({
    super.key,
    required this.tab,
    required this.state,
    required this.settings,
  });

  @override
  State<_BrowserTabView> createState() => _BrowserTabViewState();
}

/// Core web infrastructure, CDN, CAPTCHA, and OAuth domains that must never
/// be blocked in `shouldInterceptRequest`. Stored as a `Set` for O(1) suffix lookup.
const Set<String> _kWhitelistedInfraDomains = <String>{
  'google.com',
  'googleapis.com',
  'gstatic.com',
  'googlevideo.com',
  'ggpht.com',
  'youtube.com',
  'youtu.be',
  'ytimg.com',
  'accounts.google.com',
  'accounts.youtube.com',
  'apis.google.com',
  'gds.google.com',
  'ogs.google.com',
  'login.microsoftonline.com',
  'login.live.com',
  'appleid.apple.com',
  'idmsa.apple.com',
  'auth0.com',
  'okta.com',
  'cloudflare.com',
  'cdnjs.cloudflare.com',
  'challenges.cloudflare.com',
  'static.cloudflareinsights.com',
  'cloudflareinsights.com',
  'cloudflarestream.com',
  'turnstile.com',
  'jsdelivr.net',
  'jsdelivr.com',
  'unpkg.com',
  'skypack.dev',
  'esm.sh',
  'jspm.io',
  'bootstrapcdn.com',
  'maxcdn.bootstrapcdn.com',
  'stackpath.bootstrapcdn.com',
  'jquery.com',
  'code.jquery.com',
  'fontawesome.com',
  'use.fontawesome.com',
  'recaptcha.net',
  'hcaptcha.com',
  'arkoselabs.com',
  'funcaptcha.com',
  'geetest.com',
  'geevisit.com',
  'datadome.co',
  'captcha-delivery.com',
  'perimeterx.net',
  'px-cdn.net',
  'pxchk.net',
  'friendlycaptcha.com',
  'mtcaptcha.com',
  'kasada.io',
  'githubassets.com',
  'github.com',
  'wordpress.org',
  'wp.com',
  's.w.org',
  'gravatar.com',
  'vjs.zencdn.net',
  'vimeo.com',
  'player.vimeo.com',
  'cdn.embedly.com',
  'twemoji.maxcdn.com',
  'akamaihd.net',
  'fastly.net',
  'cloudfront.net',
};

/// O(label_count) host/suffix lookup against [_kWhitelistedInfraDomains].
@visibleForTesting
bool isBrowserWhitelistedInfraHost(String host) {
  if (host.isEmpty) return false;
  final normalized = host.toLowerCase();
  if (_kWhitelistedInfraDomains.contains(normalized)) return true;
  var dot = normalized.indexOf('.');
  while (dot != -1 && dot + 1 < normalized.length) {
    final suffix = normalized.substring(dot + 1);
    if (_kWhitelistedInfraDomains.contains(suffix)) return true;
    dot = normalized.indexOf('.', dot + 1);
  }
  return false;
}

class _BrowserTabViewState extends State<_BrowserTabView> {
  /// Opens a real linked child WebView modal (via `windowId`) for OAuth /
  /// Google Sign-In / Cloudflare verification popups so `window.opener.postMessage`
  /// and `window.close()` work natively.
  Future<void> _openLinkedAuthPopup(
    BuildContext context,
    BrowserTab parentTab,
    CreateWindowAction action,
  ) async {
    if (!mounted) return;
    final settings = widget.state._settings;
    final isDark = settings.isDarkMode;
    final isRtl = L10n.isRtl(context);
    var popupClosed = false;
    void closePopup(BuildContext ctx) {
      if (popupClosed) return;
      popupClosed = true;
      if (ctx.mounted) {
        Navigator.of(ctx).maybePop();
      }
    }

    await showDialog<void>(
      context: context,
      barrierDismissible: true,
      builder: (dialogContext) {
        return Dialog(
          insetPadding:
              const EdgeInsets.symmetric(horizontal: 12, vertical: 24),
          backgroundColor: isDark ? AppTheme.surface : AppTheme.lightSurface,
          shape:
              RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
          clipBehavior: Clip.antiAlias,
          child: SizedBox(
            width: double.maxFinite,
            height: MediaQuery.of(dialogContext).size.height * 0.82,
            child: Column(
              children: [
                Container(
                  height: 44,
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  color: isDark ? AppTheme.surface : AppTheme.lightSurface,
                  child: Row(
                    children: [
                      Icon(
                        Icons.lock_outline_rounded,
                        size: 16,
                        color: isDark
                            ? AppTheme.neonBlue
                            : AppTheme.lightNeonBlue,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          isRtl ? 'تسجيل الدخول / التحقق' : 'Sign in / Verify',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: AppTheme.textPrimaryOf(isDark),
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                      IconButton(
                        icon: Icon(
                          Icons.close_rounded,
                          size: 20,
                          color: AppTheme.textSecondaryOf(isDark),
                        ),
                        onPressed: () => closePopup(dialogContext),
                      ),
                    ],
                  ),
                ),
                const Divider(height: 1),
                Expanded(
                  child: InAppWebView(
                    windowId: action.windowId,
                    initialSettings: InAppWebViewSettings(
                      javaScriptEnabled: true,
                      domStorageEnabled: true,
                      databaseEnabled: true,
                      thirdPartyCookiesEnabled: true,
                      sharedCookiesEnabled: !parentTab.isIncognito,
                      incognito: parentTab.isIncognito,
                      safeBrowsingEnabled: true,
                      allowFileAccess: false,
                      allowContentAccess: false,
                      allowFileAccessFromFileURLs: false,
                      allowUniversalAccessFromFileURLs: false,
                      useHybridComposition: true,
                      userAgent: settings.desktopMode
                          ? FingerprintManager.desktopUserAgent
                          : FingerprintManager.mobileUserAgent,
                    ),
                    onReceivedHttpAuthRequest: (controller, challenge) =>
                        widget.state._promptHttpAuth(parentTab, challenge),
                    onReceivedServerTrustAuthRequest:
                        (controller, challenge) async =>
                            ServerTrustAuthResponse(
                              action: ServerTrustAuthResponseAction.CANCEL,
                            ),
                    onDownloadStartRequest:
                        (controller, downloadStartRequest) async {
                      final dlUrl = downloadStartRequest.url.toString();
                      if (DownloadInterceptor.isSupportedDownloadScheme(dlUrl)) {
                        await widget.state._interceptor.startDirectDownload(
                          dlUrl,
                          downloadPageUrl: parentTab.url,
                          suggestedName: downloadStartRequest.suggestedFilename,
                          mimeType: downloadStartRequest.mimeType,
                          contentLength: downloadStartRequest.contentLength,
                          contentDisposition:
                              downloadStartRequest.contentDisposition,
                        );
                      }
                    },
                    onCloseWindow: (_) => closePopup(dialogContext),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
  @override
  Widget build(BuildContext context) {
    final settings = widget.settings;
    final isDark = settings.isDarkMode;
    final tab = widget.tab;

    return RefreshIndicator(
      color: isDark ? AppTheme.neonBlue : AppTheme.lightNeonBlue,
      onRefresh: () async {
        tab.hasCrashed = false;
        await widget.state._refreshTabForPull(tab);
      },
      child: tab.hasCrashed
          ? AnimatedOpacity(
              opacity: 1.0,
              duration: AppTheme.motionBase,
              child: Container(
                color: isDark ? AppTheme.surface : AppTheme.lightSurface,
                child: Center(
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      TweenAnimationBuilder<double>(
                        tween: Tween(begin: 0.0, end: 1.0),
                        duration: DmxMotion.effectiveDuration(
                            context, DmxMotion.reveal),
                        curve: DmxMotion.spring,
                        builder: (context, value, child) {
                          final offset = sin(value * pi * 4) * (1 - value) * 4;
                          return Transform.translate(
                              offset: Offset(offset, 0), child: child);
                        },
                        child: Icon(Icons.error_outline_rounded,
                            size: 54,
                            color: isDark
                                ? AppTheme.neonAmber
                                : AppTheme.lightNeonAmber),
                      ),
                      const SizedBox(height: 12),
                      Text('This tab crashed unexpectedly',
                          style: TextStyle(
                              fontSize: 16,
                              fontWeight: FontWeight.bold,
                              color: AppTheme.textPrimaryOf(isDark))),
                      const SizedBox(height: 8),
                      Text(tab.url,
                          style: TextStyle(
                              fontSize: 12,
                              color: AppTheme.textSecondaryOf(isDark)),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis),
                      const SizedBox(height: 16),
                      ElevatedButton.icon(
                        style: ElevatedButton.styleFrom(
                            backgroundColor: isDark
                                ? AppTheme.neonBlue
                                : AppTheme.lightNeonBlue,
                            foregroundColor: AppTheme.inkOn(isDark
                                ? AppTheme.neonBlue
                                : AppTheme.lightNeonBlue)),
                        onPressed: () {
                          widget.state._safeReloadTab(tab);
                        },
                        icon: const Icon(Icons.refresh_rounded, size: 18),
                        label: const Text('Reload Tab'),
                      ),
                    ],
                  ),
                ),
              ),
            )
          : tab.hasError
              ? Container(
                  color: isDark ? AppTheme.surface : AppTheme.lightSurface,
                  child: Center(
                    child: SingleChildScrollView(
                      padding: const EdgeInsets.all(24),
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Icon(
                            Icons.wifi_off_rounded,
                            size: 48,
                            color: isDark
                                ? AppTheme.neonAmber
                                : AppTheme.lightNeonAmber,
                          ),
                          const SizedBox(height: 16),
                          Text(
                            L10n.isRtl(context)
                                ? 'تعذّر تحميل الصفحة'
                                : 'Failed to load page',
                            style: TextStyle(
                              fontSize: 16,
                              fontWeight: FontWeight.bold,
                              color: AppTheme.textPrimaryOf(isDark),
                            ),
                          ),
                          if (tab.url.isNotEmpty) ...[
                            const SizedBox(height: 6),
                            Text(
                              tab.url,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 11,
                                fontFamily: 'monospace',
                                color: AppTheme.textSecondaryOf(isDark),
                              ),
                            ),
                          ],
                          const SizedBox(height: 8),
                          Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 16),
                            child: Text(
                              tab.errorDescription ??
                                  (L10n.isRtl(context)
                                      ? 'تحقق من اتصال الإنترنت وحاول مرة أخرى.'
                                      : 'Check your connection and try again.'),
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                fontSize: 12,
                                color: AppTheme.textSecondaryOf(isDark),
                              ),
                            ),
                          ),
                          const SizedBox(height: 20),
                          Wrap(
                            spacing: 12,
                            runSpacing: 8,
                            alignment: WrapAlignment.center,
                            children: [
                              OutlinedButton.icon(
                                style: OutlinedButton.styleFrom(
                                  minimumSize: const Size(112, 48),
                                ),
                                onPressed: () {
                                  widget.state._goBack();
                                },
                                icon: const Icon(Icons.arrow_back_rounded,
                                    size: 18),
                                label: Text(
                                    L10n.isRtl(context) ? 'رجوع' : 'Go Back'),
                              ),
                              ElevatedButton.icon(
                                style: ElevatedButton.styleFrom(
                                  minimumSize: const Size(112, 48),
                                  backgroundColor: isDark
                                      ? AppTheme.neonBlue
                                      : AppTheme.lightNeonBlue,
                                  foregroundColor: AppTheme.inkOn(isDark
                                      ? AppTheme.neonBlue
                                      : AppTheme.lightNeonBlue),
                                ),
                                onPressed: () {
                                  widget.state.setState(() {
                                    tab.hasError = false;
                                    tab.errorDescription = null;
                                  });
                                  widget.state._safeReloadTab(tab);
                                },
                                icon: const Icon(Icons.refresh, size: 18),
                                label: Text(L10n.isRtl(context)
                                    ? 'إعادة المحاولة'
                                    : 'Retry'),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ),
                )
              : Stack(
                  children: [
                    RepaintBoundary(
                      child: InAppWebView(
                        windowId: tab.windowId,
                        findInteractionController:
                            tab.findInteractionController,
                        initialUrlRequest:
                            (tab.windowId != null || tab.url.isEmpty)
                                ? null
                                : URLRequest(url: WebUri(tab.url)),
                        onWebViewCreated: (controller) {
                          widget.state._configureController(tab, controller);
                          widget.state._hideWebViewFingerprints(tab);
                        },
                        initialUserScripts: UnmodifiableListView<UserScript>([
                          UserScript(
                            source: '''
                  window.XDM_LongPress = { postMessage: function(msg) { window.flutter_inappwebview.callHandler('XDM_LongPress', msg); } };
                  window.XDM_Popups = { postMessage: function(msg) { window.flutter_inappwebview.callHandler('XDM_Popups', msg); } };
                  window.XDM_Autofill = { postMessage: function(msg) { window.flutter_inappwebview.callHandler('XDM_Autofill', msg); } };
                  window.XdmPickerChannel = { postMessage: function(msg) { window.flutter_inappwebview.callHandler('XdmPickerChannel', msg); } };
                  ${ScriptInjector.kLongPressScript}
                ''',
                            injectionTime:
                                UserScriptInjectionTime.AT_DOCUMENT_START,
                          ),
                          if (widget.state._adBlocker.isEnabled) ...[
                            UserScript(
                              source: AdBlockerService.youtubeEarlyJs,
                              injectionTime:
                                  UserScriptInjectionTime.AT_DOCUMENT_START,
                            ),
                            UserScript(
                              source: widget.state._adBlocker.antiDetectJs,
                              injectionTime:
                                  UserScriptInjectionTime.AT_DOCUMENT_START,
                            ),
                            UserScript(
                              source:
                                  'window.__xdmDynamicAdDomains = ${widget.state._adBlocker.dynamicDomainsJson};\n${widget.state._adBlocker.earlyJs}',
                              injectionTime:
                                  UserScriptInjectionTime.AT_DOCUMENT_START,
                            ),
                          ],
                          if (widget.state._isSnifferEnabled)
                            UserScript(
                              source: ScriptInjector.kMediaSnifferEarlyJs,
                              injectionTime:
                                  UserScriptInjectionTime.AT_DOCUMENT_START,
                              forMainFrameOnly: false,
                            ),
                          UserScript(
                            source: ScriptInjector.kWindowOpenDefuserJs,
                            injectionTime:
                                UserScriptInjectionTime.AT_DOCUMENT_START,
                          ),
                        ]),
                        initialSettings: InAppWebViewSettings(
                          useShouldOverrideUrlLoading: true,
                          useOnDownloadStart: true,
                          useHybridComposition: true,
                          useShouldInterceptRequest: true,
                          transparentBackground: true,
                          allowsInlineMediaPlayback: true,
                          allowsBackForwardNavigationGestures: true,
                          mediaPlaybackRequiresUserGesture: false,
                          javaScriptEnabled: true,
                          domStorageEnabled: true,
                          databaseEnabled: true,
                          thirdPartyCookiesEnabled: true,
                          sharedCookiesEnabled: !tab.isIncognito,
                          cacheEnabled: true,
                          safeBrowsingEnabled: true,
                          allowFileAccess: false,
                          allowContentAccess: false,
                          allowFileAccessFromFileURLs: false,
                          allowUniversalAccessFromFileURLs: false,
                          blockNetworkImage: settings.blockImages,
                          mixedContentMode: settings.httpsOnly
                              ? MixedContentMode.MIXED_CONTENT_NEVER_ALLOW
                              : MixedContentMode
                                  .MIXED_CONTENT_COMPATIBILITY_MODE,
                          userAgent: settings.desktopMode
                              ? FingerprintManager.desktopUserAgent
                              : widget.state._resolveUserAgent(
                                  isIncognito: tab.isIncognito,
                                  settings: settings,
                                ),
                          preferredContentMode: settings.desktopMode
                              ? UserPreferredContentMode.DESKTOP
                              : UserPreferredContentMode.RECOMMENDED,
                          forceDark: widget.state._effectiveForceDark(settings)
                              ? ForceDark.ON
                              : ForceDark.OFF,
                          supportZoom:
                              settings.desktopMode || settings.pinchToZoom,
                          contentBlockers: (widget.state._adBlocker.isEnabled &&
                                  !widget.state._adBlocker
                                      .isUserAllowListed(tab.url))
                              ? widget.state._adBlocker.contentBlockers
                              : <ContentBlocker>[],
                          incognito: tab.isIncognito,
                          supportMultipleWindows: true,
                          javaScriptCanOpenWindowsAutomatically: true,
                          isFindInteractionEnabled: true,
                        ),
                        onPermissionRequest: (controller, request) =>
                            widget.state._handleWebPermissionRequest(
                          tab,
                          request,
                        ),
                        onGeolocationPermissionsShowPrompt:
                            (controller, origin) =>
                                widget.state._handleGeolocationPrompt(
                          tab,
                          origin.toString(),
                        ),
                        onEnterFullscreen: (controller) {
                          widget.state._enterFullscreenVideo(tab);
                        },
                        onExitFullscreen: (controller) {
                          widget.state._exitFullscreenVideo();
                        },
                        onReceivedHttpAuthRequest: (controller, challenge) =>
                            widget.state._promptHttpAuth(tab, challenge),
                        onReceivedServerTrustAuthRequest:
                            (controller, challenge) async {
                          if (!mounted || tab.isDisposed) {
                            return ServerTrustAuthResponse(
                                action: ServerTrustAuthResponseAction.CANCEL);
                          }
                          final currentSettings = widget.state._settings;
                          if (currentSettings.bypassSSL) {
                            return ServerTrustAuthResponse(
                                action: ServerTrustAuthResponseAction.PROCEED);
                          }
                          final host = challenge.protectionSpace.host;
                          final errMsg =
                              challenge.protectionSpace.sslError?.message ?? '';
                          final allow =
                              await widget.state._promptSslTrust(host, errMsg);
                          return ServerTrustAuthResponse(
                            action: allow
                                ? ServerTrustAuthResponseAction.PROCEED
                                : ServerTrustAuthResponseAction.CANCEL,
                          );
                        },
                        onCreateWindow: (controller, createWindowAction) async {
                          final reqUrl =
                              createWindowAction.request.url?.toString() ?? '';
                          final isAuthOrChallengePopup =
                              RedirectGuard.isSensitiveAuthOrChallengeUrl(
                                    reqUrl,
                                  ) ||
                                  (createWindowAction.hasGesture == true &&
                                      (reqUrl.isEmpty ||
                                          reqUrl == 'about:blank') &&
                                      RedirectGuard.isSensitiveAuthOrChallengeUrl(
                                        tab.url,
                                      ));
                          if (isAuthOrChallengePopup) {
                            unawaited(
                              _openLinkedAuthPopup(
                                context,
                                tab,
                                createWindowAction,
                              ),
                            );
                            return true;
                          }
                          final isUserGesture =
                              createWindowAction.hasGesture == true;
                          final parentHost = tab.host;
                          final isHostPopupAllowed = parentHost.isNotEmpty &&
                              widget.state._sessionAllowedPopupHosts
                                  .contains(parentHost);

                          // Block known ad popup URLs while rescuing any download behind them.
                          if (reqUrl.isNotEmpty &&
                              reqUrl != 'about:blank' &&
                              widget.state._adBlocker.isEnabled &&
                              widget.state._adBlocker
                                  .shouldBlock(reqUrl, pageUrl: tab.url)) {
                            widget.state._handlePopupRequestForTab(
                              tab,
                              reqUrl,
                              isUserGesture: isUserGesture,
                            );
                            return false;
                          }

                          // Direct binary file link opened in a new window -> show download sheet immediately.
                          if (reqUrl.isNotEmpty &&
                              reqUrl != 'about:blank' &&
                              (reqUrl.startsWith('magnet:') ||
                                  isMagnetUrl(reqUrl) ||
                                  BrowserDetector.isAutoDownloadable(reqUrl))) {
                            widget.state._handlePopupRequestForTab(
                              tab,
                              reqUrl,
                              isUserGesture: isUserGesture,
                            );
                            return false;
                          }

                          // User-initiated new window / target="_blank" / Google Drive 2nd-step page:
                          // For direct HTTP(S) GET links (e.g. <a target="_blank" rel="noopener">),
                          // open a normal tab with initialUrlRequest (no windowId) and return false
                          // so Android WebView never stalls on a blank page when windowId transport
                          // drops. Reserve windowId handoff for empty/about:blank or POST popups.
                          if (isUserGesture || isHostPopupAllowed) {
                            final reqMethod =
                                (createWindowAction.request.method ?? 'GET')
                                    .toUpperCase();
                            final hasDirectHttpUrl = reqUrl.isNotEmpty &&
                                reqUrl != 'about:blank' &&
                                (reqUrl.startsWith('http://') ||
                                    reqUrl.startsWith('https://'));
                            if (hasDirectHttpUrl && reqMethod != 'POST') {
                              widget.state._openInNewTab(
                                reqUrl,
                                isIncognito: tab.isIncognito,
                                switchToTab: true,
                                origin: TabOrigin.userDirect,
                              );
                              return false;
                            }
                            widget.state._openInNewTab(
                              reqUrl.isEmpty ? 'about:blank' : reqUrl,
                              isIncognito: tab.isIncognito,
                              switchToTab: true,
                              origin: TabOrigin.userDirect,
                              windowId: createWindowAction.windowId,
                            );
                            return true;
                          }

                          if (reqUrl.isNotEmpty) {
                            widget.state._handlePopupRequestForTab(
                              tab,
                              reqUrl,
                              isUserGesture: false,
                            );
                          }
                          return false;
                        },
                        onConsoleMessage: (controller, consoleMessage) {
                          final msg = consoleMessage.message;
                          if (msg.contains('recaptcha') ||
                              msg.contains("reading 'e3'")) {
                            return;
                          }
                          widget.state._log.fine(
                              '[WebView Console] ${consoleMessage.messageLevel}: $msg');
                        },
                        onLongPressHitTestResult:
                            (controller, hitTestResult) async {
                          triggerHaptic(settings);
                          var targetUrl = hitTestResult.extra;
                          String typeOverride = '';
                          if (targetUrl == null || targetUrl.trim().isEmpty) {
                            try {
                              final jsUrl = await controller.evaluateJavascript(
                                source: widget.state._longPressTargetFallbackJs,
                              );
                              final resolved = widget.state
                                  ._parseLongPressTarget(jsUrl?.toString());
                              if (resolved != null) {
                                targetUrl = resolved.$1;
                                typeOverride = resolved.$2;
                              }
                            } catch (_) {}
                          }
                          if (targetUrl != null &&
                              targetUrl.trim().isNotEmpty) {
                            if (!mounted || !context.mounted) {
                              return;
                            }
                            String type =
                                typeOverride.isNotEmpty ? typeOverride : 'link';
                            final hType = hitTestResult.type;
                            if (hType ==
                                    InAppWebViewHitTestResultType.IMAGE_TYPE ||
                                hType ==
                                    InAppWebViewHitTestResultType
                                        .SRC_IMAGE_ANCHOR_TYPE) {
                              type = 'image';
                            }
                            if (!mounted || !context.mounted) {
                              return;
                            }
                            widget.state._showLongPressSheet(
                                context, targetUrl.trim(), type,
                                tabId: tab.id);
                          }
                        },
                        gestureRecognizers: const <Factory<
                            OneSequenceGestureRecognizer>>{},
                        pullToRefreshController: tab.pullToRefreshController,
                        onScrollChanged: (controller, x, y) {
                          if (mounted &&
                              widget.state._currentTabIndex >= 0 &&
                              widget.state._currentTabIndex <
                                  widget.state._tabs.length &&
                              widget.state._tabs[widget.state._currentTabIndex]
                                      .id ==
                                  tab.id) {
                            widget.state._handleScroll(y.toDouble());
                          }
                        },
                        onLoadStart: (controller, url) {
                          widget.state._onPageStart(tab, url?.toString() ?? '');
                        },
                        onLoadStop: (controller, url) async {
                          widget.state._onPageStop(tab, url?.toString() ?? '');
                          if (url == null) {
                            return;
                          }
                          final res =
                              await widget.state._redirectGuard.extractFromPage(
                            tabId: tab.id,
                            controller: controller,
                          );
                          switch (res.decision) {
                            case RedirectDecision.autoFollow:
                              await Future.delayed(
                                  const Duration(milliseconds: 400));
                              if (tab.isDisposed || !mounted) {
                                break;
                              }
                              try {
                                await controller.loadUrl(
                                    urlRequest: URLRequest(
                                        url: WebUri(res.targetUrl!)));
                              } catch (e) {
                                widget.state._log.warning(
                                    '[Browser] autoFollow loadUrl failed: $e');
                              }
                              break;
                            case RedirectDecision.promptUser:
                              if (context.mounted && !tab.isDisposed) {
                                RedirectSheet.show(
                                  context,
                                  candidates: res.candidates,
                                  onSelected: (u) {
                                    if (tab.isDisposed || !mounted) return;
                                    try {
                                      controller.loadUrl(
                                          urlRequest:
                                              URLRequest(url: WebUri(u)));
                                    } catch (e) {
                                      widget.state._log.warning(
                                          '[Browser] promptUser loadUrl failed: $e');
                                    }
                                  },
                                );
                              }
                              break;
                            case RedirectDecision.block:
                            case RedirectDecision.ignore:
                              break;
                          }
                        },
                        onProgressChanged: (controller, progress) {
                          if (!mounted || tab.isDisposed) return;
                          final prevRendered = tab.lastRenderedProgress;
                          if (progress == 0 ||
                              progress == 100 ||
                              (progress - prevRendered).abs() >= 2) {
                            tab.lastRenderedProgress = progress;
                            // Updates tab.progressNotifier without triggering a
                            // whole-screen BrowserScreen setState().
                            tab.progress = progress / 100;
                          }
                          if (progress >= 100 && tab.isLoading) {
                            widget.state._stallCheckTimers[tab.id]?.cancel();
                            widget.state._stallCheckTimers[tab.id] = Timer(
                              const Duration(milliseconds: 800),
                              () {
                                if (mounted &&
                                    !tab.isDisposed &&
                                    tab.isLoading) {
                                  widget.state._loadingTimeoutTimers[tab.id]
                                      ?.cancel();
                                  widget.state.setState(() {
                                    tab.isLoading = false;
                                    tab.isTimedOut = false;
                                    tab.progress = 1.0;
                                  });
                                }
                              },
                            );
                          }
                        },
                        onUpdateVisitedHistory: (controller, url, isReload) {
                          if (url != null) {
                            widget.state._onUrlChange(tab, url.toString());
                          }
                        },
                        onDownloadStartRequest:
                            (controller, downloadStartRequest) async {
                          final url = downloadStartRequest.url.toString();
                          final lowerMime =
                              (downloadStartRequest.mimeType ?? '')
                                  .toLowerCase();
                          final lowerCd =
                              (downloadStartRequest.contentDisposition ?? '')
                                  .toLowerCase();
                          final suggestedLower =
                              (downloadStartRequest.suggestedFilename ?? '')
                                  .toLowerCase();
                          final isNonAttachmentWebPage =
                              !lowerCd.contains('attachment') &&
                                  (lowerMime.contains('text/html') ||
                                      lowerMime
                                          .contains('application/xhtml+xml') ||
                                      lowerMime.contains('application/json') ||
                                      lowerMime.contains('application/xml') ||
                                      lowerMime.contains('text/xml') ||
                                      suggestedLower.endsWith('.html') ||
                                      suggestedLower.endsWith('.htm') ||
                                      suggestedLower.endsWith('.xhtml'));
                          final reqScheme =
                              downloadStartRequest.url.scheme.toLowerCase();
                          if (isNonAttachmentWebPage &&
                              (reqScheme == 'http' || reqScheme == 'https')) {
                            widget.state._log.info(
                                '[Browser] Loading web page instead of downloading: $url');
                            widget.state._interceptor.addBypass(url);
                            await controller.loadUrl(
                              urlRequest:
                                  URLRequest(url: downloadStartRequest.url),
                            );
                            return;
                          }
                          final currentSettings =
                              context.read<SettingsProvider>();
                          final isDark = currentSettings.isDarkMode;

                          // Feature 1: Support blob: and data: URI downloads
                          if (BlobDownloadBridge.isBlobOrDataUrl(url)) {
                            widget.state._log.info(
                                '[Browser] Handling blob/data download: ${url.length > 64 ? url.substring(0, 64) : url}');
                            final downloadProvider =
                                context.read<DownloadProvider>();
                            final targetDir = await downloadProvider
                                .resolveEffectiveDownloadDirectory();
                            var suggestedName =
                                downloadStartRequest.suggestedFilename ??
                                    widget.state._interceptor
                                        .parseFilenameFromContentDispositionString(
                                            downloadStartRequest
                                                    .contentDisposition ??
                                                '');
                            String? chosenCategory;
                            if (currentSettings.askBeforeDownloading &&
                                context.mounted) {
                              final initialName =
                                  BlobDownloadBridge.resolveFileName(
                                suggestedName: suggestedName,
                                mimeType: downloadStartRequest.mimeType,
                              );
                              final confirm = await DownloadConfirmSheet.show(
                                context,
                                url: tab.url.isNotEmpty ? tab.url : url,
                                initialFileName: initialName,
                                initialCategory: resolveCategorySmart(
                                  url: url,
                                  fileName: initialName,
                                ),
                                contentLength:
                                    downloadStartRequest.contentLength,
                                defaultSavePath: targetDir,
                                isDarkMode: isDark,
                              );
                              if (confirm == null) return;
                              suggestedName = confirm.fileName;
                              chosenCategory = confirm.category;
                            }
                            if (!tab.isDisposed) tab.isDownloading = true;
                            late final BlobDownloadResult blobResult;
                            try {
                              if (url.trimLeft().toLowerCase().startsWith('data:')) {
                                blobResult = await widget.state
                                    ._blobDownloadBridge
                                    .saveDataUri(
                                  dataUri: url,
                                  targetDirectory: targetDir,
                                  suggestedName: suggestedName,
                                  fallbackMimeType:
                                      downloadStartRequest.mimeType,
                                );
                              } else {
                                final prepared = await widget.state
                                    ._blobDownloadBridge
                                    .prepareBlobTransfer(
                                  targetDirectory: targetDir,
                                  suggestedName: suggestedName,
                                  mimeType: downloadStartRequest.mimeType,
                                );
                                await controller.evaluateJavascript(
                                  source:
                                      BlobDownloadBridge.buildFetchBlobScript(
                                    transferId: prepared.transferId,
                                    blobUrl: url,
                                  ),
                                );
                                blobResult = await prepared.future;
                              }
                            } finally {
                              if (!tab.isDisposed) tab.isDownloading = false;
                            }
                            if (blobResult.success &&
                                blobResult.filePath != null) {
                              await downloadProvider.registerCompletedLocalFile(
                                filePath: blobResult.filePath!,
                                fileName: blobResult.fileName ?? 'download',
                                byteCount: blobResult.byteCount,
                                url: tab.url.isNotEmpty ? tab.url : url,
                                category: chosenCategory,
                                downloadPageUrl: tab.isHome ? null : tab.url,
                              );
                              if (context.mounted) {
                                ThemedSnackbar.show(
                                  context,
                                  message:
                                      'Download completed: ${blobResult.fileName}',
                                  icon: Icons.download_done_rounded,
                                  color: AppTheme.neonGreen,
                                  isDarkMode: isDark,
                                );
                              }
                            } else if (context.mounted) {
                              ThemedSnackbar.show(
                                context,
                                message: blobResult.errorMessage ??
                                    'Blob download failed',
                                icon: Icons.error_outline_rounded,
                                color: AppTheme.neonRed,
                                isDarkMode: isDark,
                              );
                            }
                            return;
                          }

                          if (!DownloadInterceptor.isSupportedDownloadScheme(
                              url)) {
                            widget.state._log.warning(
                                '[Browser] Ignoring unsupported download scheme: $url');
                            return;
                          }
                          widget.state._log
                              .info('[Browser] onDownloadStartRequest: $url');

                          // Feature 2: Optional Pre-Download Confirmation Sheet
                          String? confirmedName =
                              downloadStartRequest.suggestedFilename;
                          String? confirmedCategory;
                          String? confirmedSavePath;
                          String? confirmedStreamUrl;
                          String? confirmedAudioUrl;
                          if (currentSettings.askBeforeDownloading &&
                              context.mounted) {
                            var initialName = (confirmedName != null &&
                                    confirmedName.trim().isNotEmpty)
                                ? confirmedName.trim()
                                : (widget.state._interceptor
                                        .parseFilenameFromContentDispositionString(
                                            downloadStartRequest
                                                    .contentDisposition ??
                                                '') ??
                                    fileNameFromUrl(url));
                            final cleanMime = (downloadStartRequest.mimeType ?? '')
                                .split(';')
                                .first
                                .trim()
                                .toLowerCase();
                            final isTorrentMime =
                                cleanMime == 'application/x-bittorrent' ||
                                    cleanMime == 'application/x-torrent' ||
                                    cleanMime == 'application/bittorrent';
                            final lowerInitial = initialName.toLowerCase();
                            if (isTorrentMime &&
                                !lowerInitial.endsWith('.torrent')) {
                              initialName = (lowerInitial.endsWith('.bin') ||
                                      lowerInitial.endsWith('.php'))
                                  ? '${initialName.substring(0, initialName.length - 4)}.torrent'
                                  : '$initialName.torrent';
                            } else if (cleanMime ==
                                    'application/vnd.android.package-archive' &&
                                !RegExp(r'\.(apk|xapk|apks|apkm)$',
                                        caseSensitive: false)
                                    .hasMatch(initialName)) {
                              initialName = (lowerInitial.endsWith('.php') ||
                                      lowerInitial.endsWith('.bin'))
                                  ? '${initialName.substring(0, initialName.length - 4)}.apk'
                                  : '$initialName.apk';
                            } else if (url.toLowerCase().contains('/b/xapk/') &&
                                !RegExp(r'\.(xapk|apk|zip)$',
                                        caseSensitive: false)
                                    .hasMatch(initialName)) {
                              initialName = '$initialName.xapk';
                            }
                            final initialCat = resolveCategorySmart(
                              url: url,
                              fileName: initialName,
                            );
                            final confirm = await DownloadConfirmSheet.show(
                              context,
                              url: url,
                              initialFileName: initialName,
                              initialCategory: initialCat,
                              contentLength:
                                  downloadStartRequest.contentLength,
                              defaultSavePath:
                                  currentSettings.customDownloadPath,
                              isDarkMode: isDark,
                            );
                            if (confirm == null) {
                              return;
                            }
                            confirmedName = confirm.fileName;
                            confirmedCategory = confirm.category;
                            confirmedSavePath = confirm.savePath;
                            confirmedStreamUrl = confirm.selectedUrl;
                            confirmedAudioUrl = confirm.mergedAudioUrl;
                          }

                          if (!tab.isDisposed) {
                            tab.isDownloading = true;
                          }
                          late final InterceptDownloadResult result;
                          try {
                            result = await widget.state._interceptor
                                .startDirectDownload(
                              confirmedStreamUrl ?? url,
                              suggestedName: confirmedName,
                              audioUrl: confirmedAudioUrl,
                              downloadPageUrl:
                                  tab.isHome ? null : tab.url,
                              userAgent: downloadStartRequest.userAgent,
                              mimeType: downloadStartRequest.mimeType,
                              contentLength: downloadStartRequest.contentLength,
                              contentDisposition:
                                  downloadStartRequest.contentDisposition,
                              categoryOverride: confirmedCategory,
                              savePathOverride: confirmedSavePath,
                            );
                            if (result.status ==
                                    InterceptDownloadStatus.queued ||
                                result.status ==
                                    InterceptDownloadStatus.resumed ||
                                result.status ==
                                    InterceptDownloadStatus.alreadyInProgress) {
                              widget.state._markUrlAsDownloaded(url);
                            }
                          } finally {
                            if (!tab.isDisposed) {
                              tab.isDownloading = false;
                            }
                          }
                          if (!context.mounted) {
                            return;
                          }
                          final displayFilename = confirmedName ??
                              widget.state._interceptor
                                  .parseFilenameFromContentDispositionString(
                                      downloadStartRequest.contentDisposition ??
                                          '') ??
                              downloadStartRequest.suggestedFilename ??
                              fileNameFromUrl(url);
                          if (result.status == InterceptDownloadStatus.queued) {
                            ThemedSnackbar.show(
                              context,
                              message: 'Download started: $displayFilename',
                              icon: Icons.download_done_rounded,
                              color: AppTheme.neonGreen,
                              isDarkMode: isDark,
                            );
                          } else if (result.status ==
                              InterceptDownloadStatus.resumed) {
                            final filename = displayFilename;
                            ThemedSnackbar.show(
                              context,
                              message: 'Download resumed: $filename',
                              icon: Icons.play_arrow_rounded,
                              color: AppTheme.neonGreen,
                              isDarkMode: isDark,
                            );
                          } else if (result.status ==
                              InterceptDownloadStatus.alreadyInProgress) {
                            ThemedSnackbar.show(
                              context,
                              message: 'Download already in progress',
                              icon: Icons.info_outline,
                              color: AppTheme.neonAmber,
                              isDarkMode: isDark,
                            );
                          } else if (result.status ==
                              InterceptDownloadStatus.alreadyCompleted) {
                            ThemedSnackbar.show(
                              context,
                              message: 'File already downloaded',
                              icon: Icons.check_circle_outline,
                              color: AppTheme.neonGreen,
                              isDarkMode: isDark,
                            );
                          } else if (result.status ==
                              InterceptDownloadStatus.failed) {
                            ThemedSnackbar.show(
                              context,
                              message: result.errorMessage ?? 'Download failed',
                              icon: Icons.error_outline_rounded,
                              color: AppTheme.neonRed,
                              isDarkMode: isDark,
                            );
                          }
                        },
                        onReceivedError: (controller, request, error) async {
                          if (!mounted || tab.isDisposed) return;
                          widget.state._log.warning(
                              '[Browser] WebResourceError on tab ${tab.id}: ${error.description}');
                          final errUrl = request.url.toString();
                          if (errUrl.startsWith('magnet:') ||
                              isMagnetUrl(errUrl)) {
                            widget.state._log.info(
                                '[Browser] WebResourceError handled for magnet link: $errUrl');
                            controller.stopLoading();
                            if (await controller.canGoBack()) {
                              await controller.goBack();
                            }
                            if (mounted && !tab.isDisposed) {
                              widget.state.setState(() {
                                tab.isLoading = false;
                              });
                            }
                            return;
                          }
                          if (request.isForMainFrame != true) {
                            return;
                          }
                          // Ignore cancelled/aborted main-frame loads (e.g.
                          // intercepted downloads, HTTPS upgrades, or stop()).
                          final desc = error.description.toUpperCase();
                          final isBenignCancel =
                              error.type == WebResourceErrorType.CANCELLED ||
                                  desc.contains('ERR_ABORTED') ||
                                  desc.contains('ERR_BLOCKED_BY_ORB') ||
                                  desc.contains(
                                      'NSURLErrorCancelled'.toUpperCase());
                          widget.state._loadingTimeoutTimers[tab.id]?.cancel();
                          widget.state._stallCheckTimers[tab.id]?.cancel();
                          if (mounted && !tab.isDisposed) {
                            widget.state.setState(() {
                              tab.isLoading = false;
                              tab.isTimedOut = false;
                              if (!isBenignCancel) {
                                tab.hasError = true;
                                tab.errorDescription =
                                    error.description.isNotEmpty
                                        ? error.description
                                        : 'Failed to connect to the server.';
                              }
                            });
                          }
                        },
                        onRenderProcessGone: (controller, detail) async {
                          widget.state._log.warning(
                              '[Browser] Render process gone on tab ${tab.id}: didCrash=${detail.didCrash}');
                          widget.state._loadingTimeoutTimers[tab.id]?.cancel();
                          widget.state._stallCheckTimers[tab.id]?.cancel();
                          if (mounted && !tab.isDisposed) {
                            widget.state.setState(() {
                              tab.isLoading = false;
                              tab.isTimedOut = false;
                              tab.hasCrashed = true;
                              tab.controller = null;
                            });
                          }
                        },
                        shouldInterceptRequest: (controller, request) async {
                          // Never block main-frame requests
                          if (request.isForMainFrame == true) {
                            return null;
                          }

                          final adBlockEnabled =
                              widget.state._adBlocker.isEnabled;
                          final snifferEnabled = widget.state._isSnifferEnabled;
                          if (!adBlockEnabled && !snifferEnabled) {
                            return null;
                          }

                          final requestHost = request.url.host.toLowerCase();
                          final url = request.url.toString();

                          // 1DM Parity: Real-time network stream sniffer (only when enabled).
                          // Run BEFORE infra/same-site early returns so CDN & first-party media are detected.
                          if (snifferEnabled) {
                            final lowerUrl = url.toLowerCase();
                            final parsedPath =
                                (Uri.tryParse(url)?.path ?? '').toLowerCase();
                            final isHls = parsedPath.endsWith('.m3u8') ||
                                lowerUrl.contains('.m3u8');
                            final isDash = parsedPath.endsWith('.mpd') ||
                                lowerUrl.contains('.mpd');
                            final isDirectVideo = parsedPath.endsWith('.mp4') ||
                                parsedPath.endsWith('.mkv') ||
                                parsedPath.endsWith('.webm');
                            if (isHls || isDash || isDirectVideo) {
                              final reqHeaders = request.headers;
                              final reqReferer = reqHeaders?['Referer'] ??
                                  reqHeaders?['referer'] ??
                                  '';
                              widget.state._sniffer.recordDetectedMedia(
                                tab.id,
                                url: url,
                                label: isHls
                                    ? 'HLS Stream'
                                    : (isDash
                                        ? 'DASH Stream'
                                        : 'Network Video Stream'),
                                pageUrl: reqReferer.isNotEmpty
                                    ? reqReferer
                                    : tab.url,
                                headers: reqHeaders,
                              );
                            }
                          }

                          if (!adBlockEnabled) {
                            return null;
                          }

                          // Never block bot-verification / Cloudflare / Google /sorry/ / reCAPTCHA / OAuth
                          // subresources, and record that a challenge/auth flow is active on this tab.
                          // Must run BEFORE infra-host and same-site fast-paths so www.google.com/recaptcha/...
                          // marks challengeSeen and prevents loop-guard from blocking post-CAPTCHA redirects.
                          if (RedirectGuard.isSensitiveAuthOrChallengeUrl(url)) {
                            widget.state._redirectGuard.markChallengeSeen(tab.id);
                            return null;
                          }

                          // Instant O(1) fast-path: Never block core web infrastructure, CDNs, CAPTCHA, or OAuth
                          if (isBrowserWhitelistedInfraHost(requestHost)) {
                            return null;
                          }

                          // Never block same-origin or same-site requests (e.g. static.example.com when browsing m.example.com)
                          final pageHost = tab.host;
                          if (pageHost.isNotEmpty &&
                              AdBlockerService.isSameSite(
                                  requestHost, pageHost)) {
                            return null;
                          }

                          // Never block downloadable files or media
                          if (AdBlockerService.isLikelyDownloadUrl(url) ||
                              BrowserDetector.isAutoDownloadable(url)) {
                            return null;
                          }

                          if (widget.state._adBlocker
                              .shouldBlock(url, pageUrl: tab.url)) {
                            widget.state._adBlocker.recordBlocked(url);
                            final count =
                                (widget.state._blockedAdsPerTab[tab.id] ?? 0) +
                                    1;
                            widget.state._blockedAdsPerTab[tab.id] = count;
                            widget.state._blockedAdsNotifierFor(tab.id).value =
                                count;

                            // Return non-hanging surrogate response (200 empty
                            // JS/CSS, 2x2 transparent PNG for ad/bait images,
                            // or 403 for other blocked subresources).
                            return AdBlockerService.buildBlockedResponse(
                              url,
                              requestHeaders: request.headers,
                            );
                          }
                          return null;
                        },
                        shouldOverrideUrlLoading:
                            (controller, navigationAction) async {
                          final url =
                              navigationAction.request.url?.toString() ?? '';
                          if (url.isEmpty) {
                            return NavigationActionPolicy.ALLOW;
                          }
                          if ((widget
                                  .state._navigatingBackForwardTabIds[tab.id] ??
                              false)) {
                            return NavigationActionPolicy.ALLOW;
                          }
                          if (widget.state._recentDownloadUrls.contains(url)) {
                            widget.state._log.info(
                                '[Browser] shouldOverrideUrlLoading: ignoring $url (already downloading)');
                            return NavigationActionPolicy.CANCEL;
                          }

                          // Always allow Cloudflare / CAPTCHA / OAuth / sign-in
                          // navigations (including Turnstile iframes and Google Sign-In)
                          // without loop-blocking or tab-hijacking them.
                          if (RedirectGuard.isSensitiveAuthOrChallengeUrl(url)) {
                            widget.state._redirectGuard.markChallengeSeen(tab.id);
                            return NavigationActionPolicy.ALLOW;
                          }

                          final method =
                              (navigationAction.request.method ?? 'GET')
                                  .toUpperCase();

                          // HTTPS-only upgrade check (run before RedirectGuard so
                          // pre-upgrade http:// URLs never poison the redirect chain).
                          if (navigationAction.isForMainFrame == true &&
                              settings.httpsOnly &&
                              url.startsWith('http://') &&
                              !RedirectGuard.shouldSkipHttpsUpgrade(url)) {
                            final upgraded =
                                url.replaceFirst('http://', 'https://');
                            widget.state._log.warning(
                                '[Browser] HTTPS-only: upgrading $url -> $upgraded');
                            if (mounted && !tab.isDisposed) {
                              unawaited(controller
                                  .loadUrl(
                                      urlRequest:
                                          URLRequest(url: WebUri(upgraded)))
                                  .catchError((_) {}));
                            }
                            return NavigationActionPolicy.CANCEL;
                          }

                          if (navigationAction.isForMainFrame == true &&
                              method == 'GET') {
                            final res =
                                await widget.state._redirectGuard.evaluate(
                              tabId: tab.id,
                              navigatingTo: url,
                              hasGesture: navigationAction.hasGesture == true,
                            );
                            if (res.decision == RedirectDecision.block) {
                              widget.state._closeAdBlockedTabIfAppropriate(
                                tab,
                                blockedUrl: url,
                              );
                              return NavigationActionPolicy.CANCEL;
                            }
                          }

                          // 0. Ad-blocker: cancel navigation-level ad redirects
                          // - Block sub-frame ad redirects.
                          // - Also block & auto-close tabs spawned for ads (blank popup tabs,
                          //   ad/redirect tabs, or fresh redirect chains) so dead ad tabs
                          //   don't linger open.
                          final isMainFrame =
                              navigationAction.isForMainFrame == true;
                          final targetHost =
                              Uri.tryParse(url)?.host.toLowerCase() ?? '';
                          final isCrossSiteFromCurrentPage =
                              tab.host.isNotEmpty &&
                                  targetHost.isNotEmpty &&
                                  !AdBlockerService.isSameSite(
                                      targetHost, tab.host);
                          final isAdBlockedUrl =
                              widget.state._adBlocker.isEnabled &&
                                  !AdBlockerService.isLikelyDownloadUrl(url) &&
                                  !BrowserDetector.isAutoDownloadable(url) &&
                                  widget.state._adBlocker
                                      .shouldBlock(url, pageUrl: tab.url);
                          if (isAdBlockedUrl &&
                              (!isMainFrame ||
                                  navigationAction.hasGesture != true ||
                                  navigationAction.isRedirect == true ||
                                  isCrossSiteFromCurrentPage ||
                                  tab.windowId != null ||
                                  tab.origin != TabOrigin.userDirect ||
                                  tab.url.isEmpty ||
                                  tab.url == 'about:blank')) {
                            widget.state._adBlocker.recordBlocked(url);
                            final count =
                                (widget.state._blockedAdsPerTab[tab.id] ?? 0) +
                                    1;
                            widget.state._blockedAdsPerTab[tab.id] = count;
                            widget.state._blockedAdsNotifierFor(tab.id).value =
                                count;
                            if (isMainFrame) {
                              widget.state._closeAdBlockedTabIfAppropriate(
                                tab,
                                blockedUrl: url,
                              );
                            }
                            return NavigationActionPolicy.CANCEL;
                          }

                          // 1. Magnet link check
                          if (url.startsWith('magnet:') || isMagnetUrl(url)) {
                            widget.state._log.info(
                                '[Browser] Intercepted magnet link in navigation: $url');
                            if (context.mounted) {
                              widget.state._showInterceptionSheet(context, url);
                            }
                            return NavigationActionPolicy.CANCEL;
                          }

                          // 2b. UX 3.10: Open in external app (user-initiated main-frame only).
                          if (navigationAction.isForMainFrame == true &&
                              navigationAction.hasGesture == true &&
                              await widget.state._maybeOpenInApp(url)) {
                            return NavigationActionPolicy.CANCEL;
                          }

                          // 2c. Never intercept or rewrite main-frame POST form
                          // submissions (e.g. XFileSharing / Uploadrar multi-step
                          // download forms) into GET requests or new tabs — doing so
                          // drops the POST body. If the POST responds with a file,
                          // WebView fires onDownloadStartRequest automatically.
                          if (navigationAction.isForMainFrame == true &&
                              method == 'POST') {
                            return NavigationActionPolicy.ALLOW;
                          }

                          // 3. Bypass check — user tapped "Continue browsing" on the
                          // interception sheet. The URL was marked via addBypass; a
                          // one-shot consume lets it load without re-interception.
                          if (widget.state._interceptor.consumeBypass(url)) {
                            widget.state._log.info(
                                '[Browser] Bypassing download interception for: $url');
                            return NavigationActionPolicy.ALLOW;
                          }
                          final classification = await PageIntentClassifier
                              .instance
                              .classifyWithContextAsync(
                            currentUrl: tab.url,
                            targetUrl: url,
                            interceptor: widget.state._interceptor,
                            isUserInitiated: navigationAction.isForMainFrame,
                            isFromClick: navigationAction.hasGesture == true,
                          );
                          if (!mounted || tab.isDisposed) {
                            return NavigationActionPolicy.CANCEL;
                          }

                          widget.state._log.info(
                              '[Browser] Classification for $url: ${classification.action.name} (intent: ${classification.intent.name}, confidence: ${classification.confidence})');

                          switch (classification.action) {
                            case PageAction.block:
                              // Never silently cancel a user-tapped top-level HTTP(S) page.
                              if (navigationAction.isForMainFrame == true &&
                                  navigationAction.hasGesture == true &&
                                  (url.startsWith('http://') ||
                                      url.startsWith('https://'))) {
                                return NavigationActionPolicy.ALLOW;
                              }
                              AdBlockerService.instance
                                  .recordBlockedRequest(url);
                              widget.state._log
                                  .warning('[AdBlocker] Blocked: $url');
                              if (navigationAction.isForMainFrame == true) {
                                widget.state._closeAdBlockedTabIfAppropriate(
                                  tab,
                                  blockedUrl: url,
                                );
                              }
                              return NavigationActionPolicy.CANCEL;

                            case PageAction.openNewTab:
                            case PageAction.openNewTabWithWarning:
                            case PageAction.openNewTabWithDownloadSuggestion:
                              // Browser redirects (e.g. http→https, www→non-www)
                              // must navigate inside the current tab, not open a
                              // new one — guard with isRedirect.
                              if (navigationAction.isRedirect == true) {
                                return NavigationActionPolicy.ALLOW;
                              }
                              // User-triggered tap → open in foreground.
                              if (navigationAction.hasGesture == true) {
                                widget.state._openInNewTab(url,
                                    isIncognito: tab.isIncognito,
                                    switchToTab: true,
                                    origin: TabOrigin.userDirect);
                                if (classification.action ==
                                    PageAction.openNewTabWithDownloadSuggestion) {
                                  widget.state
                                      ._suggestDownload(url, classification);
                                } else if (classification.action ==
                                    PageAction.openNewTabWithWarning) {
                                  if (context.mounted) {
                                    widget.state._showAdWarning(context, url);
                                  }
                                }
                                return NavigationActionPolicy.CANCEL;
                              }
                              // Auto/ad navigation → background tab.
                              widget.state._evictStaleAdTabs();
                              widget.state._openInNewTab(url,
                                  isIncognito: tab.isIncognito,
                                  switchToTab: false,
                                  origin: TabOrigin.adOrPopup);
                              if (context.mounted) {
                                final bgSettings =
                                    context.read<SettingsProvider>();
                                final bgDark = bgSettings.isDarkMode;
                                final bgRtl = L10n.isRtl(context);
                                ThemedSnackbar.show(
                                  context,
                                  message: bgRtl
                                      ? 'تم فتح علامة تبويب في الخلفية'
                                      : 'Opened in background tab',
                                  color: bgDark
                                      ? AppTheme.neonBlue
                                      : AppTheme.lightNeonBlue,
                                  icon: Icons.tab_rounded,
                                  isDarkMode: bgDark,
                                );
                              }
                              if (classification.action ==
                                  PageAction.openNewTabWithDownloadSuggestion) {
                                widget.state
                                    ._suggestDownload(url, classification);
                              }
                              if (classification.action ==
                                  PageAction.openNewTabWithWarning) {
                                if (context.mounted) {
                                  widget.state._showAdWarning(context, url);
                                }
                              }
                              return NavigationActionPolicy.CANCEL;

                            case PageAction.openBackgroundTab:
                              widget.state._openInBackgroundTab(url,
                                  isIncognito: tab.isIncognito);
                              return NavigationActionPolicy.CANCEL;

                            case PageAction.directDownload:
                              if (context.mounted) {
                                widget.state
                                    ._showInterceptionSheet(context, url);
                              }
                              return NavigationActionPolicy.CANCEL;

                            case PageAction.openSameTab:
                              if (classification.reason?.contains('HTML') == true ||
                                  classification.reason?.contains('Inconclusive') == true) {
                                return NavigationActionPolicy.ALLOW;
                              }
                              if (widget.state._interceptor.shouldIntercept(
                                  tabUrl: tab.url, requestUrl: url)) {
                                widget.state.setState(() {
                                  widget.state._detectedDownloadUrls[tab.id] =
                                      url;
                                });
                                if (context.mounted) {
                                  widget.state
                                      ._showInterceptionSheet(context, url);
                                }
                                return NavigationActionPolicy.CANCEL;
                              }
                              return NavigationActionPolicy.ALLOW;
                          }
                        },
                      ),
                    ),
                    // E13: Tab Suspension/Resume Visual Feedback
                    if (widget.state._restoringTabId == tab.id)
                      Positioned.fill(
                        child: AnimatedOpacity(
                          opacity: 1.0,
                          duration: AppTheme.motionBase,
                          child: Container(
                            color: AppTheme.overlayScrim,
                            child: const Center(
                                child: Text('Restoring tab...',
                                    style: TextStyle(
                                        color: AppTheme.textPrimary,
                                        fontSize: 16))),
                          ),
                        ),
                      ),
                    // E5: Media Sniffer Detection Feedback (interactive 48x48 target)
                    ListenableBuilder(
                      listenable: widget.state._sniffer,
                      builder: (context, child) {
                        final detectedSources =
                            widget.state._sniffer.detectedMediaSources[tab.id];
                        if (detectedSources == null ||
                            detectedSources.isEmpty) {
                          return const SizedBox.shrink();
                        }
                        final count = detectedSources.length;
                        final isRtl = L10n.isRtl(context);
                        final label = isRtl
                            ? 'تم اكتشاف $count وسائط قابلة للتنزيل'
                            : '$count media streams detected';
                        return Positioned(
                          top: 8,
                          right: isRtl ? null : 8,
                          left: isRtl ? 8 : null,
                          child: Semantics(
                            button: true,
                            label: label,
                            child: Tooltip(
                              message: label,
                              child: Material(
                                color: Colors.transparent,
                                child: InkWell(
                                  customBorder: const CircleBorder(),
                                  onTap: () {
                                    HapticHelper.triggerHaptic(settings);
                                    widget.state._showDetectedMediaSheet(
                                      context,
                                      tab.id,
                                    );
                                  },
                                  child: SizedBox(
                                    width: 48,
                                    height: 48,
                                    child: Center(
                                      child: Stack(
                                        clipBehavior: Clip.none,
                                        alignment: Alignment.center,
                                        children: [
                                          Container(
                                            width: 30,
                                            height: 30,
                                            decoration: BoxDecoration(
                                              shape: BoxShape.circle,
                                              color: AppTheme.neonBlue
                                                  .withValues(alpha: 0.25),
                                            ),
                                          ),
                                          CircleAvatar(
                                            backgroundColor: AppTheme.neonBlue,
                                            radius: 12,
                                            child: Icon(
                                              Icons.download_rounded,
                                              size: 14,
                                              color: AppTheme.inkOn(
                                                  AppTheme.neonBlue),
                                            ),
                                          ),
                                          Positioned(
                                            top: -4,
                                            right: -4,
                                            child: Container(
                                              padding:
                                                  const EdgeInsets.symmetric(
                                                horizontal: 4,
                                                vertical: 1.5,
                                              ),
                                              decoration: const BoxDecoration(
                                                color: AppTheme.neonRed,
                                                shape: BoxShape.circle,
                                              ),
                                              constraints: const BoxConstraints(
                                                minWidth: 18,
                                                minHeight: 18,
                                              ),
                                              alignment: Alignment.center,
                                              child: Text(
                                                '$count',
                                                style: TextStyle(
                                                  color: AppTheme.inkOn(
                                                      AppTheme.neonRed),
                                                  fontSize: 11,
                                                  fontWeight: FontWeight.bold,
                                                ),
                                              ),
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ),
                        );
                      },
                    ),
                    // E6: Element Picker Mode Indicator
                    if (widget.state._isPickerModeActive)
                      Positioned(
                        top: 0,
                        left: 0,
                        right: 0,
                        child: Material(
                          color: AppTheme.lightNeonBlue,
                          elevation: 4,
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                                vertical: 4.0, horizontal: 12.0),
                            child: Row(
                              children: [
                                Icon(Icons.touch_app_rounded,
                                    color:
                                        AppTheme.inkOn(AppTheme.lightNeonBlue),
                                    size: 16),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: Text(
                                    L10n.isRtl(context)
                                        ? 'وضع اختيار العناصر — اضغط على أي عنصر لحجبه'
                                        : 'Element Picker Mode — Tap an element to block it',
                                    style: TextStyle(
                                      color: AppTheme.inkOn(
                                          AppTheme.lightNeonBlue),
                                      fontSize: 12,
                                    ),
                                  ),
                                ),
                                TextButton(
                                  style: TextButton.styleFrom(
                                    minimumSize: const Size(48, 48),
                                    foregroundColor:
                                        AppTheme.inkOn(AppTheme.lightNeonBlue),
                                  ),
                                  onPressed: () =>
                                      widget.state._cancelElementPicker(tab),
                                  child: Text(
                                    L10n.isRtl(context) ? 'تم' : 'Done',
                                    style: TextStyle(
                                      color: AppTheme.inkOn(
                                          AppTheme.lightNeonBlue),
                                      fontWeight: FontWeight.bold,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    if (widget.state._isPickerModeActive)
                      Positioned.fill(
                        child: IgnorePointer(
                          ignoring: true,
                          child: Container(
                              decoration: BoxDecoration(
                                  border: Border.all(
                                      color: AppTheme.neonBlue
                                          .withValues(alpha: 0.5),
                                      width: 2))),
                        ),
                      ),
                    // E12: Tab Timeout Visual Feedback
                    if (tab.isTimedOut && tab.isLoading)
                      Positioned(
                        top: 0,
                        left: 0,
                        right: 0,
                        child: Material(
                          color:
                              AppTheme.lightNeonOrange.withValues(alpha: 0.95),
                          elevation: 2,
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 12, vertical: 4),
                            child: Row(
                              children: [
                                Icon(Icons.warning_amber_rounded,
                                    size: 16,
                                    color: AppTheme.inkOn(
                                        AppTheme.lightNeonOrange)),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: Text(
                                    L10n.isRtl(context)
                                        ? 'يستغرق التحميل وقتاً طويلاً...'
                                        : 'Page load taking long...',
                                    style: TextStyle(
                                      fontSize: 12,
                                      color: AppTheme.inkOn(
                                          AppTheme.lightNeonOrange),
                                      fontWeight: FontWeight.bold,
                                    ),
                                  ),
                                ),
                                TextButton(
                                  style: TextButton.styleFrom(
                                    minimumSize: const Size(48, 48),
                                    padding: const EdgeInsets.symmetric(
                                        horizontal: 8),
                                    foregroundColor: AppTheme.inkOn(
                                        AppTheme.lightNeonOrange),
                                  ),
                                  onPressed: () {
                                    tab.controller?.stopLoading();
                                    tab.controller
                                        ?.evaluateJavascript(
                                            source: 'window.stop();')
                                        .catchError((_) => null);
                                    widget.state._loadingTimeoutTimers[tab.id]
                                        ?.cancel();
                                    widget.state._stallCheckTimers[tab.id]
                                        ?.cancel();
                                    widget.state.setState(() {
                                      tab.isLoading = false;
                                      tab.isTimedOut = false;
                                    });
                                  },
                                  child: Text(
                                    L10n.of(context, 'stop_loading'),
                                    style: TextStyle(
                                      color: AppTheme.inkOn(
                                          AppTheme.lightNeonOrange),
                                      fontWeight: FontWeight.bold,
                                      fontSize: 12,
                                    ),
                                  ),
                                ),
                                TextButton(
                                  style: TextButton.styleFrom(
                                    minimumSize: const Size(48, 48),
                                    padding: const EdgeInsets.symmetric(
                                        horizontal: 8),
                                    foregroundColor: AppTheme.inkOn(
                                        AppTheme.lightNeonOrange),
                                  ),
                                  onPressed: () {
                                    tab.isTimedOut = false;
                                    widget.state._safeReloadTab(tab);
                                  },
                                  child: Text(
                                    L10n.of(context, 'reload_page'),
                                    style: TextStyle(
                                      color: AppTheme.inkOn(
                                          AppTheme.lightNeonOrange),
                                      fontWeight: FontWeight.bold,
                                      fontSize: 12,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
    );
  }
}
