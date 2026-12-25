part of 'browser_screen.dart';

/// The main build() method for the whole browser screen.
mixin _BuildMixin on _BrowserScreenStateBase {
  @override
  Widget build(BuildContext context) {
    _debugBuildCount++;
    final settings = context.watch<SettingsProvider>();
    final downloadProvider = context.read<DownloadProvider>();
    final isDark = settings.isDarkMode;
    final isRtl = L10n.isRtl(context);
    final textClr = isDark ? AppTheme.textPrimary : AppTheme.lightTextPrimary;
    final statusBarHeight = MediaQuery.of(context).padding.top;

    if (_tabs.isEmpty ||
        _currentTabIndex < 0 ||
        _currentTabIndex >= _tabs.length) {
      if (!_hasRestoredTabsOnStartup && !_isRestoring) {
        _ensureTabsExist();
      } else if (!_ensureTabsScheduled) {
        _ensureTabsScheduled = true;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          _ensureTabsScheduled = false;
          if (mounted &&
              (_tabs.isEmpty ||
                  _currentTabIndex < 0 ||
                  _currentTabIndex >= _tabs.length)) {
            _ensureTabsExist();
          }
        });
      }
      return Scaffold(
        backgroundColor: isDark ? AppTheme.surface : AppTheme.lightSurface,
        body: Center(
          child: CircularProgressIndicator(
            color: isDark ? AppTheme.neonBlue : AppTheme.lightNeonBlue,
          ),
        ),
      );
    }

    final activeTab = _tabs[_currentTabIndex];

    return Listener(
      onPointerDown: (_) => _resetInactivityTimer(),
      onPointerMove: (_) => _resetInactivityTimer(),
      child: PopScope(
        canPop: false,
        onPopInvokedWithResult: (didPop, result) async {
          if (didPop) {
            return;
          }
          if (_tabs.isEmpty ||
              _currentTabIndex < 0 ||
              _currentTabIndex >= _tabs.length) {
            if (Navigator.canPop(context)) {
              Navigator.pop(context);
            } else {
              downloadProvider.setActiveTabIndex(0);
            }
            return;
          }
          // _goBack() owns the full decision tree (cases a–d):
          //   (a) WebView history → go back
          //   (b) ad/popup/redirect tab with no history → close + Undo snackbar
          //   (c) not Home → go to Home dashboard
          //   (d) already Home → returns false, fall through to exit
          // The async canGoBack check is done inside _goBack() itself.
          final handled = await _goBack();
          if (handled) return;
          // Fall through: tab is at Home and has no history to go back through.
          final switched = _switchToPreviousTab();
          if (switched) {
            return;
          }
          if (!context.mounted) return;
          if (Navigator.canPop(context)) {
            Navigator.pop(context);
          } else {
            downloadProvider.setActiveTabIndex(0);
          }
        },
        child: Focus(
          autofocus: true,
          onKeyEvent: _handleKeyEvent,
          child: GeometricGridBackground(
            child: Scaffold(
              backgroundColor: Colors.transparent,
              resizeToAvoidBottomInset: false,
              floatingActionButton: ListenableBuilder(
                listenable: _sniffer,
                builder: (context, _) {
                  if (_tabs.isEmpty ||
                      _currentTabIndex < 0 ||
                      _currentTabIndex >= _tabs.length) {
                    return const SizedBox.shrink();
                  }
                  final activeTab = _tabs[_currentTabIndex];
                  final showFab = !activeTab.isHome &&
                      (_sniffer.detectedDownloadUrls[activeTab.id] != null ||
                          (_sniffer.detectedMediaSources[activeTab.id]
                                  ?.isNotEmpty ??
                              false) ||
                          _sniffer.detectedPlaylistUrls
                              .containsKey(activeTab.id) ||
                          (_sniffer.mediaScanFailed[activeTab.id] ?? false));
                  return showFab
                      ? _buildDownloadFab(context, settings)
                      : const SizedBox.shrink();
                },
              ),
              floatingActionButtonLocation:
                  FloatingActionButtonLocation.endFloat,
              body: Builder(
                builder: (context) {
                  final showTabSidebar =
                      (isDesktop(context) || isTabletLandscape(context)) &&
                          !isPhoneLandscape(context) &&
                          MediaQuery.of(context).size.height >= 600;
                  final isBottomBar = settings.bottomAddressBar;
                  final bottomBarPad = isBottomBar
                      ? MediaQuery.paddingOf(context).bottom
                      : 0.0;
                  final barHeight = kToolbarHeight +
                      (isBottomBar ? bottomBarPad : statusBarHeight);
                  final addressBarWidget = ValueListenableBuilder<bool>(
                        valueListenable: _showBarsNotifier,
                        builder: (context, showBars, child) {
                          return AnimatedSlide(
                            offset: showBars
                                ? Offset.zero
                                : Offset(0, isBottomBar ? 1.2 : -1.2),
                            duration: DmxMotion.effectiveDuration(
                                context, DmxMotion.base),
                            curve: DmxMotion.decelerate,
                            child: AnimatedOpacity(
                              opacity: showBars ? 1.0 : 0.0,
                              duration: DmxMotion.effectiveDuration(
                                  context, DmxMotion.fast),
                              child: AnimatedContainer(
                                duration: DmxMotion.effectiveDuration(
                                    context, DmxMotion.base),
                                curve: DmxMotion.standard,
                                height: showBars ? barHeight : 0,
                                clipBehavior: Clip.hardEdge,
                                decoration: const BoxDecoration(),
                                child: child,
                              ),
                            ),
                          );
                        },
                        child: RepaintBoundary(
                          child: DmxBackdropFilter(
                            forceSolid: true,
                            sigmaX: 12,
                            sigmaY: 12,
                            child: Container(
                              padding: isBottomBar
                                  ? EdgeInsets.only(bottom: bottomBarPad)
                                  : EdgeInsets.only(top: statusBarHeight),
                              height: barHeight,
                              decoration: BoxDecoration(
                                color: settings.isAmoledMode
                                    ? AppTheme.amoledBackground
                                    : (settings.classicUi
                                        ? (isDark
                                            ? AppTheme.surface
                                            : AppTheme.lightSurface)
                                        : (isDark
                                                ? AppTheme.surface
                                                : AppTheme.lightSurface)
                                            .withValues(alpha: 0.88)),
                                border: Border(
                                  top: isBottomBar
                                      ? BorderSide(
                                          color: settings.isAmoledMode
                                              ? (isDark
                                                  ? AppTheme.amoledBorder
                                                  : AppTheme.lightBorder)
                                              : (settings.classicUi
                                                  ? (isDark
                                                      ? AppTheme.border
                                                      : AppTheme.lightBorder)
                                                  : (isDark
                                                      ? AppTheme.glassBorder
                                                      : AppTheme.lightGlassBorder)),
                                          width: settings.classicUi ? 1.0 : 0.8,
                                        )
                                      : BorderSide.none,
                                  bottom: isBottomBar
                                      ? BorderSide.none
                                      : BorderSide(
                                    color: settings.isAmoledMode
                                        ? (isDark
                                            ? AppTheme.amoledBorder
                                            : AppTheme.lightBorder)
                                        : (settings.classicUi
                                            ? (isDark
                                                ? AppTheme.border
                                                : AppTheme.lightBorder)
                                            : (isDark
                                                ? AppTheme.glassBorder
                                                : AppTheme.lightGlassBorder)),
                                    width: settings.classicUi ? 1.0 : 0.8,
                                  ),
                                ),
                              ),
                              child: GestureDetector(
                                behavior: HitTestBehavior.translucent,
                                onHorizontalDragEnd: (details) {
                                  if (_isFocused) return;
                                  if (details.primaryVelocity == null) return;
                                  final dir = isRtl ? -1 : 1;
                                  if (details.primaryVelocity! > 0) {
                                    _switchToTabRelative(-1 * dir);
                                  } else if (details.primaryVelocity! < 0) {
                                    _switchToTabRelative(1 * dir);
                                  }
                                },
                                child: LayoutBuilder(
                                  builder: (context, barConstraints) {
                                    final barW = barConstraints.maxWidth;
                                    final isWideBar = barW >= 460;
                                    final isUltraNarrow = barW < 360;
                                    final navBtnWidth = isWideBar ? 48.0 : 40.0;
                                    final trailingBtnWidth =
                                        isWideBar ? 48.0 : 42.0;
                                    final isReaderActiveOnTab =
                                        _readerControlsVisible &&
                                            _readerTabId == activeTab.id;

                                    return Padding(
                                      padding: EdgeInsets.symmetric(
                                          horizontal:
                                              isUltraNarrow ? 4.0 : 8.0),
                                      child: Row(
                                        children: [
                                          IconButton(
                                            padding: EdgeInsets.zero,
                                            constraints: BoxConstraints(
                                              minWidth: navBtnWidth,
                                              minHeight: 48,
                                            ),
                                            icon: Icon(Icons.close,
                                                size: 20, color: textClr),
                                            tooltip: isRtl
                                                ? 'إغلاق المتصفح'
                                                : 'Close browser',
                                            onPressed: _handleCloseOrQuit,
                                          ),
                                          if (!isUltraNarrow)
                                            const SizedBox(width: 2),

                                          // Incognito Mode Visual Indicator
                                          if (activeTab.isIncognito ||
                                              settings.incognitoEnabled)
                                            Semantics(
                                              label: isRtl
                                                  ? 'الوضع المتخفي نشط'
                                                  : 'Incognito mode active',
                                              child: const Tooltip(
                                                message:
                                                    'Incognito mode — cookies isolated, history not saved',
                                                child: Padding(
                                                  padding: EdgeInsets.symmetric(
                                                      horizontal: 4.0),
                                                  child: Icon(
                                                      Icons
                                                          .visibility_off_rounded,
                                                      size: 16,
                                                      color:
                                                          AppTheme.neonViolet),
                                                ),
                                              ),
                                            ),

                                          // Desktop Mode Indicator
                                          if (settings.desktopMode)
                                            Semantics(
                                              label: isRtl
                                                  ? 'وضع سطح المكتب نشط'
                                                  : 'Desktop mode active',
                                              child: const Tooltip(
                                                message: 'Desktop mode active',
                                                child: Padding(
                                                  padding: EdgeInsets.symmetric(
                                                      horizontal: 4.0),
                                                  child: Icon(
                                                      Icons
                                                          .desktop_windows_rounded,
                                                      size: 16,
                                                      color: AppTheme.neonBlue),
                                                ),
                                              ),
                                            ),

                                          // Single unified SmartUrlBar capsule
                                          Expanded(
                                            child: SmartUrlBar(
                                              openUpward: settings.bottomAddressBar,
                                              controller: _urlController,
                                              focusNode: _focusNode,
                                              isDark: isDark,
                                              isLoading: activeTab.isLoading,
                                              progress: activeTab.progress,
                                              progressListenable: activeTab
                                                      .isDisposed
                                                  ? null
                                                  : activeTab.progressNotifier,
                                              onNavigate: _navigateToUrl,
                                              onReload: () {
                                                if (!activeTab.isHome) {
                                                  _safeReloadTab(activeTab);
                                                }
                                              },
                                              onStopLoading: () {
                                                activeTab.controller
                                                    ?.stopLoading();
                                                activeTab.controller
                                                    ?.evaluateJavascript(
                                                        source:
                                                            'window.stop();')
                                                    .catchError((_) => null);
                                                _loadingTimeoutTimers[
                                                        activeTab.id]
                                                    ?.cancel();
                                                _stallCheckTimers[activeTab.id]
                                                    ?.cancel();
                                                setState(() {
                                                  activeTab.isLoading = false;
                                                  activeTab.isTimedOut = false;
                                                });
                                              },
                                              onShieldPressed: () {
                                                if (activeTab.isHome) {
                                                  return;
                                                }
                                                final blockedAds =
                                                    _blockedAdsPerTab[
                                                            activeTab.id] ??
                                                        0;
                                                final blockedPopups =
                                                    _blockedPopupsPerTab[
                                                            activeTab.id] ??
                                                        0;
                                                BrowserShieldSheet.show(
                                                  context: context,
                                                  currentUrl: activeTab.url,
                                                  blockedAdsCount: blockedAds,
                                                  blockedPopupsCount:
                                                      blockedPopups,
                                                  onStartElementPicker: () =>
                                                      _startElementPicker(
                                                          activeTab),
                                                  onReloadTab: () =>
                                                      _safeReloadTab(activeTab),
                                                );
                                              },
                                              isHttps: activeTab.url
                                                  .toLowerCase()
                                                  .startsWith('https://'),
                                            ),
                                          ),

                                          // Live Shield blocked-count indicator pill (wide bars; narrow phones use SmartUrlBar prefix shield)
                                          if (!activeTab.isHome && isWideBar)
                                            ValueListenableBuilder<int>(
                                              valueListenable:
                                                  _blockedAdsNotifierFor(
                                                      activeTab.id),
                                              builder:
                                                  (context, adsBlocked, _) {
                                                final popupsBlocked =
                                                    _blockedPopupsPerTab[
                                                            activeTab.id] ??
                                                        0;
                                                final totalBlocked =
                                                    adsBlocked + popupsBlocked;
                                                if (totalBlocked <= 0) {
                                                  return const SizedBox
                                                      .shrink();
                                                }
                                                final green = isDark
                                                    ? AppTheme.neonGreen
                                                    : AppTheme.lightNeonGreen;
                                                return Semantics(
                                                  button: true,
                                                  label:
                                                      '$totalBlocked ads and popups blocked, tap for shield settings',
                                                  child: Tooltip(
                                                    message:
                                                        '$totalBlocked blocked (Shield)',
                                                    child: InkWell(
                                                      borderRadius:
                                                          BorderRadius.circular(
                                                              10),
                                                      onTap: () {
                                                        BrowserShieldSheet.show(
                                                          context: context,
                                                          currentUrl:
                                                              activeTab.url,
                                                          blockedAdsCount:
                                                              adsBlocked,
                                                          blockedPopupsCount:
                                                              popupsBlocked,
                                                          onStartElementPicker: () =>
                                                              _startElementPicker(
                                                                  activeTab),
                                                          onReloadTab: () =>
                                                              _safeReloadTab(
                                                                  activeTab),
                                                        );
                                                      },
                                                      child: ConstrainedBox(
                                                        constraints:
                                                            const BoxConstraints(
                                                          minWidth: 48,
                                                          minHeight: 48,
                                                        ),
                                                        child: Padding(
                                                          padding:
                                                              const EdgeInsets
                                                                  .symmetric(
                                                                  horizontal:
                                                                      4),
                                                          child: Center(
                                                            child: Container(
                                                              padding:
                                                                  const EdgeInsets
                                                                      .symmetric(
                                                                horizontal: 6,
                                                                vertical: 2,
                                                              ),
                                                              decoration:
                                                                  BoxDecoration(
                                                                color: green
                                                                    .withValues(
                                                                        alpha:
                                                                            0.14),
                                                                borderRadius:
                                                                    BorderRadius
                                                                        .circular(
                                                                            8),
                                                                border:
                                                                    Border.all(
                                                                  color: green
                                                                      .withValues(
                                                                          alpha:
                                                                              0.35),
                                                                  width: 0.8,
                                                                ),
                                                              ),
                                                              child: Row(
                                                                mainAxisSize:
                                                                    MainAxisSize
                                                                        .min,
                                                                children: [
                                                                  Icon(
                                                                    Icons
                                                                        .shield_rounded,
                                                                    size: 11,
                                                                    color:
                                                                        green,
                                                                  ),
                                                                  const SizedBox(
                                                                      width: 3),
                                                                  Text(
                                                                    totalBlocked >
                                                                            99
                                                                        ? '99+'
                                                                        : '$totalBlocked',
                                                                    style:
                                                                        TextStyle(
                                                                      color:
                                                                          green,
                                                                      fontSize:
                                                                          11,
                                                                      fontWeight:
                                                                          FontWeight
                                                                              .w800,
                                                                      fontFamily: AppTheme.fontDisplay,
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

                                          const SizedBox(width: 2),
                                          if (!activeTab.isHome &&
                                              (YoutubeService.isYoutubeVideoUrl(
                                                      activeTab.url) ||
                                                  YoutubeService.isPlaylistUrl(
                                                      activeTab.url))) ...[
                                            _YouTubeGrabButton(
                                              isPlaylist:
                                                  YoutubeService.isPlaylistUrl(
                                                      activeTab.url),
                                              isRtl: isRtl,
                                              isDark: isDark,
                                              enableGlow: settings.enableGlow,
                                              onPressed: () =>
                                                  _handleYouTubeGrab(
                                                      activeTab, settings),
                                            ),
                                          ],
                                          IconButton(
                                            padding: EdgeInsets.zero,
                                            constraints: BoxConstraints(
                                              minWidth: navBtnWidth,
                                              minHeight: 48,
                                            ),
                                            icon: Transform.flip(
                                              flipX: isRtl,
                                              child: Icon(
                                                Icons.arrow_back_ios_new,
                                                size: 15,
                                                color: (activeTab.canGoBack ||
                                                        _tabs.length > 1 ||
                                                        (!activeTab.isHome &&
                                                            activeTab.origin !=
                                                                TabOrigin
                                                                    .userDirect))
                                                    ? textClr
                                                    : (isDark
                                                        ? AppTheme.textMuted
                                                        : AppTheme
                                                            .lightTextMuted),
                                              ),
                                            ),
                                            tooltip: isRtl ? 'رجوع' : 'Go back',
                                            onPressed: (activeTab.canGoBack ||
                                                    _tabs.length > 1 ||
                                                    (!activeTab.isHome &&
                                                        activeTab.origin !=
                                                            TabOrigin
                                                                .userDirect))
                                                ? () async {
                                                    triggerHaptic(settings);
                                                    await _goBack();
                                                  }
                                                : null,
                                          ),
                                          if (isWideBar ||
                                              activeTab.canGoForward)
                                            IconButton(
                                              padding: EdgeInsets.zero,
                                              constraints: BoxConstraints(
                                                minWidth: navBtnWidth,
                                                minHeight: 48,
                                              ),
                                              icon: Transform.flip(
                                                flipX: isRtl,
                                                child: Icon(
                                                  Icons.arrow_forward_ios,
                                                  size: 15,
                                                  color: activeTab.canGoForward
                                                      ? textClr
                                                      : (isDark
                                                          ? AppTheme.textMuted
                                                          : AppTheme
                                                              .lightTextMuted),
                                                ),
                                              ),
                                              tooltip: isRtl
                                                  ? 'تقدّم'
                                                  : 'Go forward',
                                              onPressed: activeTab.canGoForward
                                                  ? () async {
                                                      triggerHaptic(settings);
                                                      await _goForward();
                                                    }
                                                  : null,
                                            ),
                                          // E15: Tab Limit Visual Feedback (accessible 48px touch target)
                                          Semantics(
                                            button: true,
                                            label: isRtl
                                                ? 'التبويبات المفتوحة: ${_tabs.length}'
                                                : '${_tabs.length} open tabs',
                                            child: Tooltip(
                                              message: _tabs.length >=
                                                      settings.maxTabs
                                                  ? (isRtl
                                                      ? 'تم الوصول للحد الأقصى للتبويبات (${_tabs.length})'
                                                      : 'Tab limit reached (${_tabs.length})')
                                                  : (isRtl
                                                      ? 'التبويبات المفتوحة (${_tabs.length})'
                                                      : 'Open tabs (${_tabs.length})'),
                                              child: InkResponse(
                                                key: const Key(
                                                    'browser_tab_counter_button'),
                                                radius: 22,
                                                onTap: () {
                                                  triggerHaptic(settings);
                                                  _showTabSwitcher(context);
                                                },
                                                child: ConstrainedBox(
                                                  constraints: BoxConstraints(
                                                    minWidth: trailingBtnWidth,
                                                    minHeight: 48,
                                                  ),
                                                  child: Center(
                                                    child: Stack(
                                                      clipBehavior: Clip.none,
                                                      children: [
                                                        AnimatedContainer(
                                                          duration:
                                                              const Duration(
                                                                  milliseconds:
                                                                      200),
                                                          width: 24,
                                                          height: 24,
                                                          decoration:
                                                              BoxDecoration(
                                                            border: Border.all(
                                                                color: textClr,
                                                                width: 1.8),
                                                            borderRadius:
                                                                BorderRadius
                                                                    .circular(
                                                                        6),
                                                            color: _tabs.length >
                                                                    1
                                                                ? (isDark
                                                                        ? AppTheme
                                                                            .neonBlue
                                                                        : AppTheme
                                                                            .lightNeonBlue)
                                                                    .withValues(
                                                                        alpha:
                                                                            0.1)
                                                                : Colors
                                                                    .transparent,
                                                          ),
                                                          alignment:
                                                              Alignment.center,
                                                          child: Text(
                                                            '${_tabs.length}',
                                                            style: TextStyle(
                                                              color: textClr,
                                                              fontSize: 11,
                                                              fontWeight:
                                                                  FontWeight
                                                                      .w800,
                                                              fontFamily: AppTheme.fontDisplay,
                                                            ),
                                                          ),
                                                        ),
                                                        if (_tabs.length >=
                                                            settings.maxTabs)
                                                          PositionedDirectional(
                                                            end: -4,
                                                            top: -4,
                                                            child: Icon(
                                                                Icons
                                                                    .warning_amber_rounded,
                                                                size: 12,
                                                                color: isDark
                                                                    ? AppTheme
                                                                        .neonAmber
                                                                    : AppTheme
                                                                        .lightNeonAmber),
                                                          ),
                                                      ],
                                                    ),
                                                  ),
                                                ),
                                              ),
                                            ),
                                          ),
                                          PopupMenuButton<String>(
                                            padding: EdgeInsets.zero,
                                            constraints: BoxConstraints(
                                              minWidth: trailingBtnWidth,
                                              minHeight: 48,
                                            ),
                                            tooltip: isRtl
                                                ? 'قائمة المتصفح'
                                                : 'Browser menu',
                                            icon: Icon(Icons.more_vert,
                                                size: 18, color: textClr),
                                            color: (isDark
                                                ? AppTheme.surface
                                                : AppTheme.lightSurface),
                                            onSelected: (value) async {
                                              triggerHaptic(settings);
                                              await _handleMenuAction(value);
                                            },
                                            itemBuilder: (_) => [
                                              // Section A: Page actions
                                              _menuItem(Icons.refresh, 'Reload',
                                                  'reload', textClr),
                                              _menuItem(
                                                  Icons.bookmark_add_outlined,
                                                  'Bookmark this page',
                                                  'bookmark',
                                                  textClr),
                                              _menuItem(Icons.copy, 'Copy URL',
                                                  'copy', textClr),
                                              _menuItem(
                                                  Icons.share,
                                                  'Share URL',
                                                  'share',
                                                  textClr),
                                              const PopupMenuDivider(),

                                              // Section B: Library
                                              _menuItem(
                                                  Icons.bookmarks_outlined,
                                                  'Bookmarks Manager',
                                                  'show_bookmarks',
                                                  textClr),
                                              _menuItem(
                                                  Icons.history,
                                                  L10n.of(context,
                                                      'browser_history_title'),
                                                  'show_history',
                                                  textClr),
                                              _menuItem(
                                                  Icons.restore_rounded,
                                                  L10n.of(context,
                                                      'browser_recently_closed'),
                                                  'recently_closed',
                                                  textClr),
                                              const PopupMenuDivider(),

                                              // Section C: Page tools
                                              _menuItem(
                                                  isReaderActiveOnTab
                                                      ? Icons.menu_book_rounded
                                                      : Icons
                                                          .menu_book_outlined,
                                                  isReaderActiveOnTab
                                                      ? 'Exit Reader Mode'
                                                      : 'Reader Mode',
                                                  'reader',
                                                  isReaderActiveOnTab
                                                      ? (isDark
                                                          ? AppTheme.neonBlue
                                                          : AppTheme
                                                              .lightNeonBlue)
                                                      : textClr),
                                              _menuItem(
                                                  Icons.search_rounded,
                                                  'Find in page',
                                                  'find',
                                                  textClr),
                                              _menuItem(Icons.zoom_in_rounded,
                                                  'Page zoom', 'zoom', textClr),
                                              _menuItem(
                                                  Icons
                                                      .download_for_offline_outlined,
                                                  'Save page offline',
                                                  'offline',
                                                  textClr),
                                              _menuItem(
                                                  Icons.camera_alt_outlined,
                                                  'Capture page',
                                                  'capture',
                                                  textClr),
                                              _menuItem(
                                                  Icons.translate_rounded,
                                                  'Translate page',
                                                  'translate',
                                                  textClr),
                                              _menuItem(
                                                  Icons.print_outlined,
                                                  'Print / PDF',
                                                  'print',
                                                  textClr),
                                              _menuItem(
                                                  Icons.code_rounded,
                                                  'Custom JS / CSS',
                                                  'injector',
                                                  textClr),
                                              const PopupMenuDivider(),

                                              // Section D: Quick toggles
                                              _menuItem(
                                                settings.desktopMode
                                                    ? Icons
                                                        .desktop_windows_rounded
                                                    : Icons.smartphone_rounded,
                                                settings.desktopMode
                                                    ? 'Desktop site: ON'
                                                    : 'Desktop site: OFF',
                                                'desktop',
                                                settings.desktopMode
                                                    ? (isDark
                                                        ? AppTheme.neonBlue
                                                        : AppTheme
                                                            .lightNeonBlue)
                                                    : textClr,
                                              ),
                                              _menuItem(
                                                _isSnifferEnabled
                                                    ? Icons.radar_rounded
                                                    : Icons.radar_outlined,
                                                _isSnifferEnabled
                                                    ? 'Stream sniffer: ON'
                                                    : 'Stream sniffer: OFF',
                                                'sniffer',
                                                _isSnifferEnabled
                                                    ? (isDark
                                                        ? AppTheme.neonAmber
                                                        : AppTheme
                                                            .lightNeonAmber)
                                                    : textClr,
                                              ),
                                              _menuItem(
                                                settings.blockImages
                                                    ? Icons
                                                        .image_not_supported_rounded
                                                    : Icons.image_rounded,
                                                settings.blockImages
                                                    ? 'Images: BLOCKED'
                                                    : 'Images: VISIBLE',
                                                'block_images',
                                                settings.blockImages
                                                    ? (isDark
                                                        ? AppTheme.neonViolet
                                                        : AppTheme
                                                            .lightNeonViolet)
                                                    : textClr,
                                              ),
                                              _menuItem(
                                                _effectiveForceDark(settings)
                                                    ? Icons.dark_mode_rounded
                                                    : Icons.light_mode_outlined,
                                                _effectiveForceDark(settings)
                                                    ? 'Dark mode: ON'
                                                    : 'Dark mode: OFF',
                                                'force_dark_mode',
                                                _effectiveForceDark(settings)
                                                    ? (isDark
                                                        ? AppTheme.neonBlue
                                                        : AppTheme
                                                            .lightNeonBlue)
                                                    : textClr,
                                              ),
                                              const PopupMenuDivider(),

                                              // Section F: Session
                                              _menuItem(
                                                settings.incognitoEnabled
                                                    ? Icons.visibility_off
                                                    : Icons.visibility,
                                                settings.incognitoEnabled
                                                    ? 'Exit incognito'
                                                    : 'New incognito tab',
                                                'incognito',
                                                textClr,
                                              ),
                                              _menuItem(
                                                Icons
                                                    .cleaning_services_outlined,
                                                'Clear browsing data',
                                                'clear_data',
                                                textClr,
                                              ),
                                              const PopupMenuDivider(),
                                              _menuItem(
                                                Icons.settings_outlined,
                                                'Browser settings',
                                                'browser_settings',
                                                textClr,
                                              ),
                                            ],
                                          ),
                                        ],
                                      ),
                                    );
                                  },
                                ),
                              ),
                            ),
                          ),
                        ),
                      );
                  final mainContent = Column(
                    children: [
                      if (!isBottomBar) addressBarWidget,
                      if (isBottomBar && statusBarHeight > 0)
                        Container(
                          height: statusBarHeight,
                          color: settings.isAmoledMode
                              ? AppTheme.amoledBackground
                              : (isDark
                                  ? AppTheme.surface
                                  : AppTheme.lightSurface),
                        ),
                      // IDM-style link-refresh banner
                      Selector<DownloadProvider, String?>(
                        selector: (_, p) => p.refreshingTaskFileName,
                        builder: (ctx, refreshingFile, _) {
                          if (refreshingFile == null) {
                            return const SizedBox.shrink();
                          }
                          final amber = isDark
                              ? AppTheme.neonAmber
                              : AppTheme.lightNeonAmber;
                          return Material(
                            color: amber.withValues(alpha: 0.16),
                            child: SafeArea(
                              top: false,
                              bottom: false,
                              child: Padding(
                                padding: const EdgeInsetsDirectional.only(
                                    start: 12, end: 4, top: 4, bottom: 4),
                                child: Row(
                                  children: [
                                    Icon(Icons.refresh_rounded,
                                        size: 15, color: amber),
                                    const SizedBox(width: 8),
                                    Expanded(
                                      child: Text(
                                        isRtl
                                            ? 'جارٍ تحديث رابط: $refreshingFile — ابدأ التحميل مرة أخرى لاستكماله'
                                            : 'Refreshing link for $refreshingFile — trigger the download again to resume',
                                        maxLines: 2,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                          color: AppTheme.textPrimaryOf(isDark),
                                          fontSize: 12,
                                          fontWeight: FontWeight.w600,
                                        ),
                                      ),
                                    ),
                                    IconButton(
                                      icon: Icon(Icons.close_rounded,
                                          size: 16, color: amber),
                                      padding: EdgeInsets.zero,
                                      constraints: const BoxConstraints(
                                          minWidth: 28, minHeight: 28),
                                      onPressed: () => ctx
                                          .read<DownloadProvider>()
                                          .cancelLinkRefresh(),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          );
                        },
                      ),
                      // UX 3.15: Incognito banner (below the URL bar)
                      if ((activeTab.isIncognito ||
                              settings.incognitoEnabled) &&
                          !_incognitoBannerDismissed)
                        Material(
                          color: isDark
                              ? AppTheme.surfaceRaised
                              : AppTheme.lightSurfaceRaised,
                          child: SafeArea(
                            top: false,
                            bottom: false,
                            child: Padding(
                              padding: const EdgeInsetsDirectional.only(
                                  start: 12, end: 4, top: 2, bottom: 2),
                              child: Row(
                                children: [
                                  const Icon(Icons.visibility_off_rounded,
                                      size: 14, color: AppTheme.neonViolet),
                                  const SizedBox(width: 8),
                                  Expanded(
                                    child: Text(
                                      isRtl
                                          ? 'الوضع المتخفي — لا يتم حفظ السجل أو ملفات تعريف الارتباط'
                                          : 'Incognito — history and cookies are not saved',
                                      style: TextStyle(
                                        color: AppTheme.textPrimaryOf(isDark)
                                            .withValues(alpha: 0.85),
                                        fontSize: 12,
                                      ),
                                    ),
                                  ),
                                  IconButton(
                                    padding: EdgeInsets.zero,
                                    constraints: const BoxConstraints(
                                      minWidth: 48,
                                      minHeight: 48,
                                    ),
                                    tooltip: isRtl
                                        ? 'إخفاء التنبيه'
                                        : 'Dismiss incognito notice',
                                    icon: const Icon(Icons.close_rounded,
                                        size: 16, color: AppTheme.neonViolet),
                                    onPressed: () => setState(
                                        () => _incognitoBannerDismissed = true),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      // UX 3.7: Tab strip for 2+ tabs
                      if (_tabs.length >= 2)
                        _buildTabStrip(context, settings, isDark, textClr),
                      if (activeTab.isLoading &&
                          !activeTab.isHome &&
                          !activeTab.isDisposed)
                        ValueListenableBuilder<double>(
                          valueListenable: activeTab.progressNotifier,
                          builder: (context, progressValue, child) {
                            return _ScanlineProgress(
                              progress: progressValue,
                              isDark: isDark,
                            );
                          },
                        ),
                      Expanded(
                        child: Stack(
                          children: [
                            GestureDetector(
                              onTap: () {
                                if (_focusNode.hasFocus) {
                                  _focusNode.unfocus();
                                }
                              },
                              behavior: HitTestBehavior.translucent,
                              child: _tabs.isEmpty
                                  ? const SizedBox.shrink()
                                  : Builder(
                                      builder: (context) {
                                        final tabIndexById = <String, int>{
                                          for (var i = 0; i < _tabs.length; i++)
                                            _tabs[i].id: i,
                                        };
                                        // E16: Tab Switch Animation
                                        // Keep one shared Home dashboard instance across Home tabs
                                        // and keep inactive non-live slots as const SizedBox.shrink()
                                        // so tab switching never rebuilds inactive tab subtrees.
                                        return Stack(
                                          fit: StackFit.expand,
                                          children: [
                                            Offstage(
                                              offstage: activeTab.isHome,
                                              child: TickerMode(
                                                enabled: !activeTab.isHome,
                                                child: IndexedStack(
                                                  index: _currentTabIndex >= 0 &&
                                                          _currentTabIndex <
                                                              _tabs.length
                                                      ? _currentTabIndex
                                                      : 0,
                                                  children: _tabs.map((tab) {
                                                    final tabIndex =
                                                        tabIndexById[tab.id] ??
                                                            -1;
                                                    final isActiveTab =
                                                        tabIndex ==
                                                            _currentTabIndex;

                                                  if (tab.isHome) {
                                                    return KeyedSubtree(
                                                      key: ValueKey(
                                                          'tab_home_slot_${tab.id}'),
                                                      child: const SizedBox
                                                          .shrink(),
                                                    );
                                                  }

                                                  final isLive = isActiveTab ||
                                                      _lruTabIds
                                                          .contains(tab.id);
                                                  if (!isLive ||
                                                      tab.isSuspended) {
                                                    if (!isActiveTab) {
                                                      return KeyedSubtree(
                                                        key: ValueKey(
                                                            'tab_suspended_slot_${tab.id}'),
                                                        child: const SizedBox
                                                            .shrink(),
                                                      );
                                                    }
                                                    // Active tab was suspended (e.g. after closing
                                                    // another tab or session restore): auto-wake
                                                    // immediately so it never stays frozen.
                                                    WidgetsBinding.instance
                                                        .addPostFrameCallback(
                                                            (_) {
                                                      if (mounted &&
                                                          !tab.isDisposed &&
                                                          tab.isSuspended) {
                                                        _resumeTab(tab);
                                                      }
                                                    });
                                                    return KeyedSubtree(
                                                      key: ValueKey(
                                                          'tab_suspended_slot_${tab.id}'),
                                                      child: GestureDetector(
                                                        behavior: HitTestBehavior
                                                            .opaque,
                                                        onTap: () =>
                                                            _resumeTab(tab),
                                                        child: SizedBox(
                                                          width:
                                                              double.infinity,
                                                          height:
                                                              double.infinity,
                                                          child: Container(
                                                            color: isDark
                                                                ? AppTheme
                                                                    .surface
                                                                : AppTheme
                                                                    .lightSurface,
                                                            child: Center(
                                                              child: Column(
                                                                mainAxisAlignment:
                                                                    MainAxisAlignment
                                                                        .center,
                                                                children: [
                                                                  Icon(
                                                                      Icons.web,
                                                                      size: 48,
                                                                      color: (isDark
                                                                              ? AppTheme.neonBlue
                                                                              : AppTheme.lightNeonBlue)
                                                                          .withValues(
                                                                              alpha: 0.6)),
                                                                  const SizedBox(
                                                                      height:
                                                                          12),
                                                                  Padding(
                                                                    padding: const EdgeInsets
                                                                        .symmetric(
                                                                        horizontal:
                                                                            24),
                                                                    child: Text(
                                                                      tab.title
                                                                              .isNotEmpty
                                                                          ? tab
                                                                              .title
                                                                          : 'Web Page',
                                                                      style: TextStyle(
                                                                          fontSize:
                                                                              16,
                                                                          fontWeight:
                                                                              FontWeight.w600,
                                                                          color:
                                                                              AppTheme.textPrimaryOf(isDark)),
                                                                      textAlign:
                                                                          TextAlign
                                                                              .center,
                                                                    ),
                                                                  ),
                                                                  if (tab.url
                                                                      .isNotEmpty) ...[
                                                                    const SizedBox(
                                                                        height:
                                                                            4),
                                                                    Padding(
                                                                      padding: const EdgeInsets
                                                                          .symmetric(
                                                                          horizontal:
                                                                              24),
                                                                      child:
                                                                          Text(
                                                                        tab.domain.isNotEmpty
                                                                            ? tab.domain
                                                                            : tab.url,
                                                                        style: TextStyle(
                                                                            fontSize: 12,
                                                                            color: AppTheme.textSecondaryOf(isDark)),
                                                                        maxLines:
                                                                            1,
                                                                        overflow:
                                                                            TextOverflow.ellipsis,
                                                                      ),
                                                                    ),
                                                                  ],
                                                                  const SizedBox(
                                                                      height:
                                                                          16),
                                                                  SizedBox(
                                                                    width: 22,
                                                                    height: 22,
                                                                    child:
                                                                        CircularProgressIndicator(
                                                                      strokeWidth:
                                                                          2.2,
                                                                      color: isDark
                                                                          ? AppTheme
                                                                              .neonBlue
                                                                          : AppTheme
                                                                              .lightNeonBlue,
                                                                    ),
                                                                  ),
                                                                ],
                                                              ),
                                                            ),
                                                          ),
                                                        ),
                                                      ),
                                                    );
                                                  }
                                                  return TickerMode(
                                                    enabled: isActiveTab,
                                                    child: RepaintBoundary(
                                                      key: ValueKey(
                                                          'tab_live_${tab.id}'),
                                                      child: _BrowserTabView(
                                                        key: ValueKey(
                                                            'tab_view_${tab.id}'),
                                                        tab: tab,
                                                        state: this,
                                                        settings: settings,
                                                      ),
                                                    ),
                                                  );
                                                }).toList(),
                                                ),
                                              ),
                                            ),
                                            if (activeTab.isHome)
                                              SizedBox(
                                                key: const ValueKey(
                                                    'browser_active_home_dashboard'),
                                                width: double.infinity,
                                                height: double.infinity,
                                                child: _buildHomeDashboard(
                                                  context,
                                                  settings,
                                                  scrollController:
                                                      _dashboardScrollController,
                                                ),
                                              ),
                                          ],
                                        );
                                      },
                                    ),
                            ),
                            if (!activeTab.isHome && !_isPickerModeActive)
                              Positioned(
                                left: 0,
                                top: 0,
                                bottom: 0,
                                width: 20,
                                child: GestureDetector(
                                  behavior: HitTestBehavior.translucent,
                                  onHorizontalDragEnd: (details) {
                                    if (details.primaryVelocity != null &&
                                        details.primaryVelocity! > 300) {
                                      if (mounted) {
                                        triggerHaptic(settings);
                                        if (isRtl) {
                                          _goForward();
                                        } else {
                                          _goBack();
                                        }
                                      }
                                    }
                                  },
                                ),
                              ),
                            if (!activeTab.isHome && !_isPickerModeActive)
                              Positioned(
                                right: 0,
                                top: 0,
                                bottom: 0,
                                width: 20,
                                child: GestureDetector(
                                  behavior: HitTestBehavior.translucent,
                                  onHorizontalDragEnd: (details) {
                                    if (details.primaryVelocity != null &&
                                        details.primaryVelocity! < -300) {
                                      if (mounted) {
                                        triggerHaptic(settings);
                                        if (isRtl) {
                                          _goBack();
                                        } else {
                                          _goForward();
                                        }
                                      }
                                    }
                                  },
                                ),
                              ),
                            // UX 3.1: Find-in-page bottom panel (offset above soft keyboard)
                            if (_findPanelVisible && !activeTab.isHome)
                              Positioned(
                                left: 0,
                                right: 0,
                                bottom: MediaQuery.viewInsetsOf(context).bottom,
                                child: SafeArea(
                                  top: false,
                                  bottom:
                                      MediaQuery.viewInsetsOf(context).bottom ==
                                              0 &&
                                          !isBottomBar,
                                  child: Container(
                                    padding: const EdgeInsets.symmetric(
                                        horizontal: 8, vertical: 4),
                                    decoration: BoxDecoration(
                                      color: (isDark
                                              ? AppTheme.surface
                                              : AppTheme.lightSurface)
                                          .withValues(alpha: 0.97),
                                      border: Border(
                                        top: BorderSide(
                                          color: isDark
                                              ? AppTheme.border
                                              : AppTheme.lightBorder,
                                        ),
                                      ),
                                      boxShadow: [
                                        BoxShadow(
                                          color: AppTheme.amoledBackground
                                              .withValues(alpha: 0.2),
                                          blurRadius: 12,
                                          offset: const Offset(0, -2),
                                        ),
                                      ],
                                    ),
                                    child: Row(
                                      children: [
                                        Icon(Icons.search_rounded,
                                            size: 18, color: textClr),
                                        const SizedBox(width: 4),
                                        Expanded(
                                          child: TextField(
                                            controller: _findTextController,
                                            autofocus: true,
                                            style: TextStyle(
                                                color: textClr, fontSize: 14),
                                            cursorColor: isDark
                                                ? AppTheme.neonBlue
                                                : AppTheme.lightNeonBlue,
                                            decoration: InputDecoration(
                                              isDense: true,
                                              hintText: isRtl
                                                  ? 'البحث في الصفحة'
                                                  : 'Find in page',
                                              hintStyle: TextStyle(
                                                color: isDark
                                                    ? AppTheme.textMuted
                                                    : AppTheme.lightTextMuted,
                                                fontSize: 14,
                                              ),
                                              border: InputBorder.none,
                                            ),
                                            onChanged: (q) =>
                                                _updateFindQuery(activeTab, q),
                                            onSubmitted: (q) => _findNext(true),
                                          ),
                                        ),
                                        if (_findTextController
                                                .text.isNotEmpty ||
                                            _findMatchCount > 0)
                                          Padding(
                                            padding: const EdgeInsets.symmetric(
                                                horizontal: 6),
                                            child: Text(
                                              _findMatchCount == 0 &&
                                                      _findTextController
                                                          .text.isNotEmpty
                                                  ? (isRtl
                                                      ? 'لا نتائج'
                                                      : 'No matches')
                                                  : '$_findActiveMatch/$_findMatchCount',
                                              style: TextStyle(
                                                color: _findMatchCount == 0 &&
                                                        _findTextController
                                                            .text.isNotEmpty
                                                    ? (isDark
                                                        ? AppTheme.neonRed
                                                        : AppTheme.lightNeonRed)
                                                    : (isDark
                                                        ? AppTheme.textSecondary
                                                        : AppTheme
                                                            .lightTextSecondary),
                                                fontSize: 12,
                                                fontWeight: FontWeight.w600,
                                              ),
                                            ),
                                          ),
                                        IconButton(
                                          icon: const Icon(
                                              Icons.arrow_upward_rounded,
                                              size: 18),
                                          color: textClr,
                                          tooltip: isRtl
                                              ? 'النتيجة السابقة'
                                              : 'Previous match',
                                          onPressed: () => _findNext(false),
                                        ),
                                        IconButton(
                                          icon: const Icon(
                                              Icons.arrow_downward_rounded,
                                              size: 18),
                                          color: textClr,
                                          tooltip: isRtl
                                              ? 'النتيجة التالية'
                                              : 'Next match',
                                          onPressed: () => _findNext(true),
                                        ),
                                        IconButton(
                                          icon: const Icon(Icons.close_rounded,
                                              size: 18),
                                          color: textClr,
                                          tooltip: isRtl
                                              ? 'إغلاق البحث'
                                              : 'Close find',
                                          onPressed: _closeFindPanel,
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                              ),
                            // UX 3.2: Reader-mode controls toolbar (scoped to the originating tab)
                            if (_readerControlsVisible &&
                                _readerArticle != null &&
                                _readerTabId == activeTab.id &&
                                !activeTab.isHome)
                              Positioned(
                                left: 0,
                                right: 0,
                                bottom: MediaQuery.viewInsetsOf(context).bottom +
                                    (_findPanelVisible ? 56.0 : 0.0),
                                child: SafeArea(
                                  top: false,
                                  bottom:
                                      MediaQuery.viewInsetsOf(context).bottom ==
                                              0 &&
                                          !_findPanelVisible &&
                                          !isBottomBar,
                                  child: Container(
                                    padding: const EdgeInsets.symmetric(
                                        horizontal: 12, vertical: 6),
                                    decoration: BoxDecoration(
                                      color: (isDark
                                              ? AppTheme.surface
                                              : AppTheme.lightSurface)
                                          .withValues(alpha: 0.97),
                                      border: Border(
                                        top: BorderSide(
                                          color: isDark
                                              ? AppTheme.border
                                              : AppTheme.lightBorder,
                                        ),
                                      ),
                                      boxShadow: [
                                        BoxShadow(
                                          color: AppTheme.amoledBackground
                                              .withValues(alpha: 0.2),
                                          blurRadius: 12,
                                          offset: const Offset(0, -2),
                                        ),
                                      ],
                                    ),
                                    child: Row(
                                      children: [
                                        const Icon(Icons.format_size_rounded,
                                            size: 16, color: AppTheme.neonBlue),
                                        Expanded(
                                          child: Semantics(
                                            label: 'Reader font size',
                                            child: Slider(
                                              min: 12,
                                              max: 32,
                                              divisions: 20,
                                              value: _readerFontSize,
                                              activeColor: isDark
                                                  ? AppTheme.neonBlue
                                                  : AppTheme.lightNeonBlue,
                                              onChanged: (v) => setState(
                                                  () => _readerFontSize = v),
                                              onChangeEnd: (_) =>
                                                  _updateReaderConfig(),
                                            ),
                                          ),
                                        ),
                                        // Theme toggle: light / dark / sepia
                                        for (final (label, theme, tip) in [
                                          ('L', 'light', 'Light theme'),
                                          ('D', 'dark', 'Dark theme'),
                                          ('S', 'sepia', 'Sepia theme'),
                                        ])
                                          Semantics(
                                            button: true,
                                            selected: _readerTheme == theme,
                                            label: tip,
                                            child: Tooltip(
                                              message: tip,
                                              child: InkWell(
                                                borderRadius:
                                                    BorderRadius.circular(6),
                                                onTap: () {
                                                  if (_readerTheme == theme) {
                                                    return;
                                                  }
                                                  setState(() =>
                                                      _readerTheme = theme);
                                                  _updateReaderConfig();
                                                },
                                                child: ConstrainedBox(
                                                  constraints:
                                                      const BoxConstraints(
                                                    minWidth: 38,
                                                    minHeight: 44,
                                                  ),
                                                  child: Center(
                                                    child: Container(
                                                      margin: const EdgeInsets
                                                          .symmetric(
                                                          horizontal: 2),
                                                      padding: const EdgeInsets
                                                          .symmetric(
                                                          horizontal: 8,
                                                          vertical: 5),
                                                      decoration: BoxDecoration(
                                                        color: _readerTheme ==
                                                                theme
                                                            ? (isDark
                                                                    ? AppTheme
                                                                        .neonBlue
                                                                    : AppTheme
                                                                        .lightNeonBlue)
                                                                .withValues(
                                                                    alpha: 0.18)
                                                            : Colors
                                                                .transparent,
                                                        borderRadius:
                                                            BorderRadius
                                                                .circular(6),
                                                        border: Border.all(
                                                          color: _readerTheme == theme
                                                              ? (isDark
                                                                      ? AppTheme
                                                                          .neonBlue
                                                                      : AppTheme
                                                                          .lightNeonBlue)
                                                                  .withValues(
                                                                      alpha:
                                                                          0.6)
                                                              : Colors
                                                                  .transparent,
                                                        ),
                                                      ),
                                                      child: Text(
                                                        label,
                                                        style: TextStyle(
                                                          color: _readerTheme ==
                                                                  theme
                                                              ? (isDark
                                                                  ? AppTheme
                                                                      .neonBlue
                                                                  : AppTheme
                                                                      .lightNeonBlue)
                                                              : textClr,
                                                          fontSize: 12,
                                                          fontWeight:
                                                              FontWeight.w700,
                                                        ),
                                                      ),
                                                    ),
                                                  ),
                                                ),
                                              ),
                                            ),
                                          ),
                                        const SizedBox(width: 4),
                                        PopupMenuButton<String>(
                                          icon: Icon(
                                              Icons.font_download_rounded,
                                              size: 16,
                                              color: textClr),
                                          tooltip: 'Font family',
                                          color: isDark
                                              ? AppTheme.surface
                                              : AppTheme.lightSurface,
                                          onSelected: (f) {
                                            setState(
                                                () => _readerFontFamily = f);
                                            _updateReaderConfig();
                                          },
                                          itemBuilder: (_) => [
                                            const PopupMenuItem(
                                              value: 'serif',
                                              child: Text('Serif',
                                                  style:
                                                      TextStyle(fontSize: 13)),
                                            ),
                                            const PopupMenuItem(
                                              value: 'sans',
                                              child: Text('Sans-serif',
                                                  style:
                                                      TextStyle(fontSize: 13)),
                                            ),
                                          ],
                                        ),
                                        IconButton(
                                          icon: const Icon(Icons.close_rounded,
                                              size: 18),
                                          color: textClr,
                                          tooltip: 'Exit reader mode',
                                          onPressed: _exitReaderMode,
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ),
                      if (isBottomBar) addressBarWidget,
                    ],
                  );
                  return Row(
                    children: [
                      if (showTabSidebar)
                        _buildVerticalTabSidebar(context, settings),
                      Expanded(
                        child: Stack(
                          children: [
                            mainContent,
                            if (_showTabTooltip)
                              _buildOnboardingTooltip(
                                  context, settings, isDark, isRtl),
                          ],
                        ),
                      ),
                    ],
                  );
                },
              ),
            ),
          ),
        ),
      ),
    );
  }
}
