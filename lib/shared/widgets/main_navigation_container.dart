import 'dart:async';

import 'package:dmx/core/services/logging_service.dart';
import 'package:dmx/core/utils/localization.dart';
import 'package:dmx/features/add_download/widgets/add_download_dialog.dart';
import 'package:dmx/features/downloads/provider/download_provider.dart';
import 'package:dmx/features/settings/provider/settings_provider.dart';
import 'package:dmx/shared/widgets/dmx_app_icon.dart';
import 'package:dmx/shared/widgets/dmx_backdrop_filter.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../core/app_theme.dart';
import '../../core/services/app_lock_service.dart';
import '../../core/services/background_service.dart';
import '../../core/services/clipboard_service.dart';
import '../../core/services/power_monitor.dart';
import '../../core/services/share_service.dart';
import '../../core/services/share_url_handler.dart';
import '../../core/services/single_instance_service.dart';
import '../../core/services/update_service.dart';
import '../../core/utils/responsive.dart';
import '../../features/browser/screens/browser_screen.dart';
import '../../features/downloads/widgets/filter_chips_bar.dart';
import '../../features/home/screens/home_screen.dart';
import '../../features/settings/screens/settings_screen.dart';
import '../../features/settings/widgets/app_lock_screen.dart';
import '../../features/settings/widgets/update_dialogs.dart';
import '../design/dmx_tokens.dart';
import 'themed_snackbar.dart';

class MainNavigationContainer extends StatefulWidget {
  final String? initialUrl;
  final bool isShareLaunch;
  const MainNavigationContainer({
    super.key,
    this.initialUrl,
    this.isShareLaunch = false,
  });

  @override
  State<MainNavigationContainer> createState() =>
      _MainNavigationContainerState();
}

class _MainNavigationContainerState extends State<MainNavigationContainer>
    with WidgetsBindingObserver {
  String? _lastClipboardUrl;
  bool _lockScreenVisible = false;
  DateTime _lastClipboardCheckTime = DateTime.fromMillisecondsSinceEpoch(
    0,
    isUtc: true,
  );

  Widget _buildScreen(int index) {
    switch (index) {
      case 0:
        return const HomeScreen();
      case 1:
        return const BrowserScreen();
      case 2:
        return const SettingsScreen();
      default:
        return const SizedBox.shrink();
    }
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    ShareService().init(
      onUrlReceived: (url, {bool isInitial = false}) =>
          _onUrlReceived(url, isShareLaunch: widget.isShareLaunch || isInitial),
    );
    SingleInstanceService().setListener(
      (url) => _onUrlReceived(url, isShareLaunch: false),
    );
    if (widget.initialUrl != null && widget.initialUrl!.trim().isNotEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          _onUrlReceived(
            widget.initialUrl!,
            isShareLaunch: widget.isShareLaunch,
          );
        }
      });
    }
    _checkClipboard();
    BackgroundService.onIosBackgroundUnavailable = () {
      if (!mounted) return;
      final isDark = Theme.of(context).brightness == Brightness.dark;
      ThemedSnackbar.show(
        context,
        message:
            'iOS background execution is limited. Keep app open while downloading.',
        color: AppTheme.neonAmber,
        icon: Icons.info_outline,
        isDarkMode: isDark,
      );
    };
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      await _showAppLockIfNeeded();
      if (mounted) _checkAppUpdates();
    });
  }

  Future<void> _checkAppUpdates() async {
    try {
      final update = await UpdateService().checkForUpdate();
      if (update != null && mounted) {
        final provider = context.read<DownloadProvider>();
        final settings = context.read<SettingsProvider>();
        if (update.mandatory) {
          showMandatoryUpdateDialog(context, update, provider);
        } else {
          final isDark = settings.isDarkMode;
          ThemedSnackbar.show(
            context,
            message:
                '${L10n.of(context, 'new_update_available')}${update.latestVersion}',
            color: isDark ? AppTheme.neonGreen : AppTheme.lightNeonGreen,
            icon: Icons.system_update_rounded,
            isDarkMode: isDark,
            actionLabel: L10n.of(context, 'download_action'),
            onAction: () =>
                showUpdateInfoDialog(context, update, provider, settings),
          );
        }
      }
    } catch (e, st) {
      LoggingService.logger('MainNavigationContainer')
          .warning('Update check error', e, st);
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    ShareService().dispose();
    SingleInstanceService().clearListener();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _checkClipboard();
      _showAppLockIfNeeded();
    }
  }

  Future<void> _showAppLockIfNeeded() async {
    if (_lockScreenVisible || !mounted) return;
    if (!await AppLockService.isLockEnabled() || !mounted) return;
    _lockScreenVisible = true;
    await Navigator.of(context).push(
      MaterialPageRoute(
        fullscreenDialog: true,
        builder: (_) => const AppLockScreen(),
      ),
    );
    _lockScreenVisible = false;
  }

  void _onUrlReceived(String url, {bool isShareLaunch = false}) {
    if (!mounted) return;
    ShareUrlHandler.handle(context, url, isShareLaunch: isShareLaunch);
  }

  bool _isShowingClipboardDialog = false;
  bool _isCheckingClipboard = false;

  Future<void> _checkClipboard() async {
    if (_isCheckingClipboard || _isShowingClipboardDialog) return;
    _isCheckingClipboard = true;
    try {
      final now = DateTime.now();
      if (now.difference(_lastClipboardCheckTime).inSeconds < 2) return;
      _lastClipboardCheckTime = now;
      final url = await ClipboardService().checkClipboardForUrl();
      if (url != null && mounted && url != _lastClipboardUrl) {
        _isShowingClipboardDialog = true;
        _lastClipboardUrl = url;
        _showClipboardSnackbar(url);
        Future.delayed(const Duration(seconds: 3), () {
          _isShowingClipboardDialog = false;
        });
      }
    } finally {
      _isCheckingClipboard = false;
    }
  }

  void _showClipboardSnackbar(String url) {
    final settings = context.read<SettingsProvider>();
    final isDark = settings.isDarkMode;
    if (settings.vibration) HapticFeedback.mediumImpact();
    String preview = url;
    try {
      final uri = Uri.parse(url);
      if (uri.userInfo.isNotEmpty) {
        preview = uri.replace(userInfo: '').toString();
      }
    } catch (_) {}
    final safePreview =
        preview.length > 40 ? '${preview.substring(0, 40)}…' : preview;
    ThemedSnackbar.show(
      context,
      message: L10n.of(context, 'clipboard_link_detected'),
      subtitle: safePreview,
      color: isDark ? AppTheme.neonBlue : AppTheme.lightNeonBlue,
      icon: Icons.content_paste_go_rounded,
      isDarkMode: isDark,
      actionLabel: L10n.of(context, 'download_action'),
      onAction: () {
        // Open the Add Download dialog instead of the browser so the user
        // can start the download directly from the clipboard prompt.
        AddDownloadDialog.show(context, prefilledUrl: url);
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    // PERF: Use Selector so this shell only rebuilds when the navigation
    // state actually changes — not on every download-progress tick.
    return Selector<SettingsProvider,
        ({bool isDark, bool isAmoled, bool classicUi, bool vibration})>(
      selector: (_, s) => (
        isDark: s.isDarkMode,
        isAmoled: s.isAmoledMode,
        classicUi: s.classicUi,
        vibration: s.vibration,
      ),
      builder: (context, settingsTuple, _) {
        final isDark = settingsTuple.isDark;
        final isRtl = L10n.isRtl(context);
        final screenType = getScreenType(context);
        final showSideNav = shouldShowSideNavigation(context);

        return Selector<DownloadProvider,
            ({int activeTabIndex, bool isNavbarVisible, bool isSelectionMode})>(
          selector: (_, p) => (
            activeTabIndex: p.activeTabIndex,
            isNavbarVisible: p.isNavbarVisible,
            isSelectionMode: p.isSelectionMode,
          ),
          builder: (context, navState, _) {
            final currentIndex = navState.activeTabIndex;
            final isBarShowing = navState.isNavbarVisible &&
                currentIndex != 1 &&
                !navState.isSelectionMode;

            final bodyWithShortcuts = CallbackShortcuts(
              bindings: {
                const SingleActivator(LogicalKeyboardKey.keyN, control: true):
                    () {
                  AddDownloadDialog.show(context);
                },
                const SingleActivator(LogicalKeyboardKey.keyN, meta: true): () {
                  AddDownloadDialog.show(context);
                },
                const SingleActivator(LogicalKeyboardKey.digit1, control: true):
                    () {
                  context.read<DownloadProvider>().setActiveTabIndex(0);
                },
                const SingleActivator(LogicalKeyboardKey.digit1, meta: true):
                    () {
                  context.read<DownloadProvider>().setActiveTabIndex(0);
                },
                const SingleActivator(LogicalKeyboardKey.digit2, control: true):
                    () {
                  context.read<DownloadProvider>().setActiveTabIndex(1);
                },
                const SingleActivator(LogicalKeyboardKey.digit2, meta: true):
                    () {
                  context.read<DownloadProvider>().setActiveTabIndex(1);
                },
                const SingleActivator(LogicalKeyboardKey.digit3, control: true):
                    () {
                  context.read<DownloadProvider>().setActiveTabIndex(2);
                },
                const SingleActivator(LogicalKeyboardKey.digit3, meta: true):
                    () {
                  context.read<DownloadProvider>().setActiveTabIndex(2);
                },
              },
              child: Directionality(
                textDirection: isRtl ? TextDirection.rtl : TextDirection.ltr,
                child: _FadeIndexedStack(
                  index: currentIndex,
                  itemCount: 3,
                  itemBuilder: (ctx, i) => _buildScreen(i),
                ),
              ),
            );

            return PopScope(
              canPop: currentIndex == 0,
              onPopInvokedWithResult: (didPop, result) async {
                if (didPop) return;
                if (currentIndex != 0) {
                  // Only switch back to main home tab if we're not on the Browser tab (which has its own inner back navigation pop scope)
                  if (currentIndex != 1) {
                    Provider.of<DownloadProvider>(context, listen: false)
                        .setActiveTabIndex(0);
                  }
                }
              },
              child: Scaffold(
                backgroundColor: AppTheme.getBackground(
                  isDark,
                  isAmoled: settingsTuple.isAmoled,
                ),
                extendBody: true,
                body: Stack(
                  children: [
                    (showSideNav && currentIndex != 1)
                        ? Row(
                            children: [
                              RepaintBoundary(
                                child: _NavigationRailWidget(
                                  settingsTuple: settingsTuple,
                                  isDark: isDark,
                                  isRtl: isRtl,
                                  currentIndex: currentIndex,
                                ),
                              ),
                              Expanded(child: bodyWithShortcuts),
                            ],
                          )
                        : bodyWithShortcuts,
                    if (!showSideNav)
                      Positioned(
                        left: 0,
                        right: 0,
                        bottom: 0,
                        child: RepaintBoundary(
                          child: IgnorePointer(
                            ignoring: !isBarShowing,
                            child: _DmxFloatingDock(
                              settingsTuple: settingsTuple,
                              isDark: isDark,
                              isRtl: isRtl,
                              isTabletLayout: screenType != ScreenType.phone,
                              navState: navState,
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            );
          },
        );
      },
    );
  }
}

// Smooth fade when switching tabs with lazy item construction
class _FadeIndexedStack extends StatefulWidget {
  final int index;
  final int itemCount;
  final Widget Function(BuildContext context, int index) itemBuilder;

  const _FadeIndexedStack({
    required this.index,
    required this.itemCount,
    required this.itemBuilder,
  });

  @override
  State<_FadeIndexedStack> createState() => _FadeIndexedStackState();
}

class _FadeIndexedStackState extends State<_FadeIndexedStack>
    with SingleTickerProviderStateMixin {
  late AnimationController _c;
  final Set<int> _activatedIndices = {};
  final Map<int, Widget> _cachedWidgets = {};

  @override
  void initState() {
    super.initState();
    _activatedIndices.add(widget.index);
    _c = AnimationController(vsync: this, duration: AppTheme.motionBase)
      ..forward();
  }

  @override
  void didUpdateWidget(_FadeIndexedStack old) {
    super.didUpdateWidget(old);
    _activatedIndices.add(widget.index);
    if (old.index != widget.index) {
      _c.reset();
      _c.forward();
    }
    // FIX-3.5: Clean up stale cached widgets if item count changes
    if (old.itemCount != widget.itemCount) {
      _cachedWidgets.removeWhere((key, _) => key >= widget.itemCount);
      _activatedIndices.removeWhere((key) => key >= widget.itemCount);
    }
  }

  @override
  void dispose() {
    _c.dispose();
    _cachedWidgets.clear();
    _activatedIndices.clear();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    _activatedIndices.add(widget.index);
    return FadeTransition(
      opacity: _c,
      child: IndexedStack(
        index: widget.index,
        children: List.generate(widget.itemCount, (i) {
          final isCurrent = i == widget.index;
          final isActivated = _activatedIndices.contains(i);
          if (isActivated && !_cachedWidgets.containsKey(i)) {
            _cachedWidgets[i] = Builder(
              builder: (ctx) => widget.itemBuilder(ctx, i),
            );
          }
          return TickerMode(
            enabled: isCurrent,
            child: isActivated
                ? (_cachedWidgets[i] ?? const SizedBox.shrink())
                : const SizedBox.shrink(),
          );
        }),
      ),
    );
  }
}

class _DmxFloatingDock extends StatelessWidget {
  final ({
    bool isDark,
    bool isAmoled,
    bool classicUi,
    bool vibration
  }) settingsTuple;
  final ({
    int activeTabIndex,
    bool isNavbarVisible,
    bool isSelectionMode
  }) navState;
  final bool isDark;
  final bool isRtl;
  final bool isTabletLayout;

  const _DmxFloatingDock({
    required this.settingsTuple,
    required this.navState,
    required this.isDark,
    required this.isRtl,
    required this.isTabletLayout,
  });

  @override
  Widget build(BuildContext context) {
    final currentIndex = navState.activeTabIndex.clamp(0, 2);
    final isShowing = navState.isNavbarVisible &&
        currentIndex != 1 &&
        !navState.isSelectionMode;

    final activeColor = switch (currentIndex) {
      0 => context.select(
          (DownloadProvider p) => getActiveFilterColor(p, isDark),
        ),
      2 => context.select(
          (SettingsProvider s) =>
              getSettingsTabColor(s.activeSettingsTabIndex, isDark),
        ),
      _ => isDark ? AppTheme.neonBlue : AppTheme.lightNeonBlue,
    };

    final navBg = AppTheme.surfaceColor(
      isDark,
      isAmoled: settingsTuple.isAmoled,
      elevated: true,
    );
    final borderStrong = AppTheme.hairlineBorder(
      isDark,
      isAmoled: settingsTuple.isAmoled,
      strong: true,
    );

    final dockHeight = isTabletLayout ? 68.0 : 64.0;
    final maxWidth = isTabletLayout ? 440.0 : 420.0;
    const outerRadius = 24.0;
    const innerPad = 6.0;
    const innerRadius = 18.0;
    const itemGap = 6.0;

    final dockContent = Container(
      height: dockHeight,
      decoration: BoxDecoration(
        color: settingsTuple.classicUi ? navBg : null,
        borderRadius: BorderRadius.circular(outerRadius),
        gradient: settingsTuple.classicUi
            ? null
            : LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [
                  AppTheme.textPrimary.withValues(alpha: isDark ? 0.08 : 0.35),
                  navBg.withValues(
                    alpha:
                        settingsTuple.isAmoled ? 0.54 : (isDark ? 0.46 : 0.60),
                  ),
                ],
              ),
        border: Border.all(
          color: isDark
              ? AppTheme.textPrimary.withValues(alpha: 0.13)
              : borderStrong,
          width: 1.0,
        ),
      ),
      child: Padding(
        padding: const EdgeInsets.all(innerPad),
        child: Directionality(
          textDirection: isRtl ? TextDirection.rtl : TextDirection.ltr,
          child: LayoutBuilder(
            builder: (context, constraints) {
              const count = 3;
              const totalGap = itemGap * (count - 1);
              final slotWidth = (constraints.maxWidth - totalGap) / count;
              final visualIndex =
                  isRtl ? (count - 1 - currentIndex) : currentIndex;
              final indicatorLeft = visualIndex * (slotWidth + itemGap);

              return Stack(
                children: [
                  // Sliding translucent glass active squircle
                  AnimatedPositioned(
                    duration: AppTheme.motionBase,
                    curve: Curves.easeOutCubic,
                    left: indicatorLeft,
                    top: 0,
                    bottom: 0,
                    width: slotWidth,
                    child: IgnorePointer(
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(innerRadius),
                          gradient: LinearGradient(
                            begin: Alignment.topCenter,
                            end: Alignment.bottomCenter,
                            colors: [
                              activeColor.withValues(
                                alpha: isDark ? 0.26 : 0.18,
                              ),
                              activeColor.withValues(
                                alpha: isDark ? 0.12 : 0.08,
                              ),
                            ],
                          ),
                          border: Border.all(
                            color: activeColor.withValues(
                              alpha: isDark ? 0.45 : 0.34,
                            ),
                            width: 1.0,
                          ),
                        ),
                      ),
                    ),
                  ),
                  // Interactive tab items
                  Row(
                    children: [
                      _NavItem(
                        index: 0,
                        icon: Icons.file_download_outlined,
                        activeIcon: Icons.file_download,
                        label: L10n.of(
                          context,
                          'title_transmissions',
                        ),
                        settingsTuple: settingsTuple,
                        isDark: isDark,
                        currentIndex: currentIndex,
                        activeColor: activeColor,
                        isTabletLayout: isTabletLayout,
                      ),
                      const SizedBox(width: itemGap),
                      _NavItem(
                        index: 1,
                        icon: Icons.language_outlined,
                        activeIcon: Icons.language,
                        label: L10n.of(context, 'title_browser'),
                        settingsTuple: settingsTuple,
                        isDark: isDark,
                        currentIndex: currentIndex,
                        activeColor: activeColor,
                        isTabletLayout: isTabletLayout,
                      ),
                      const SizedBox(width: itemGap),
                      _NavItem(
                        index: 2,
                        icon: Icons.settings_outlined,
                        activeIcon: Icons.settings_rounded,
                        label: L10n.of(context, 'title_config'),
                        settingsTuple: settingsTuple,
                        isDark: isDark,
                        currentIndex: currentIndex,
                        activeColor: activeColor,
                        isTabletLayout: isTabletLayout,
                      ),
                    ],
                  ),
                ],
              );
            },
          ),
        ),
      ),
    );

    return AnimatedSlide(
      offset: isShowing ? Offset.zero : const Offset(0, 1.8),
      duration: AppTheme.motionBase,
      curve: AppTheme.motionCurve,
      child: RepaintBoundary(
        child: SafeArea(
          top: false,
          child: Container(
            margin: EdgeInsets.fromLTRB(
              isTabletLayout ? 28 : 14,
              0,
              isTabletLayout ? 28 : 14,
              isTabletLayout ? 18 : 10,
            ),
            alignment: Alignment.bottomCenter,
            child: ConstrainedBox(
              constraints: BoxConstraints(maxWidth: maxWidth),
              child: DecoratedBox(
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(outerRadius),
                  boxShadow: settingsTuple.classicUi
                      ? null
                      : [
                          BoxShadow(
                            color: AppTheme.amoledBackground
                                .withValues(alpha: isDark ? 0.50 : 0.14),
                            blurRadius: 24,
                            offset: const Offset(0, 10),
                          ),
                        ],
                ),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(outerRadius),
                  child: DmxBackdropFilter(
                    sigmaX: 8,
                    sigmaY: 8,
                    forceSolid: settingsTuple.classicUi,
                    child: dockContent,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _NavigationRailWidget extends StatelessWidget {
  final ({
    bool isDark,
    bool isAmoled,
    bool classicUi,
    bool vibration
  }) settingsTuple;
  final bool isDark;
  final bool isRtl;
  final int currentIndex;

  const _NavigationRailWidget({
    required this.settingsTuple,
    required this.isDark,
    required this.isRtl,
    required this.currentIndex,
  });

  @override
  Widget build(BuildContext context) {
    final downloadProvider = context.read<DownloadProvider>();
    final activeColor = context.select(
      (DownloadProvider p) => getActiveFilterColor(p, isDark),
    );
    final settingsTabColor = context.select(
      (SettingsProvider s) =>
          getSettingsTabColor(s.activeSettingsTabIndex, isDark),
    );
    final inactiveColor = AppTheme.textSecondaryOf(isDark);
    final navBg = AppTheme.surfaceColor(
      isDark,
      isAmoled: settingsTuple.isAmoled,
    );
    final sideBorderColor = AppTheme.hairlineBorder(
      isDark,
      isAmoled: settingsTuple.isAmoled,
    );

    final isPhoneLandscapeMode = isPhoneLandscape(context);
    final baseRailWidth = isPhoneLandscapeMode ? 76.0 : 84.0;

    final mediaPadding = MediaQuery.paddingOf(context);
    final sideInset = isRtl ? mediaPadding.right : mediaPadding.left;
    final totalRailWidth = baseRailWidth + sideInset;

    final useSolidNav = settingsTuple.classicUi || PowerMonitor.isLowEndDevice;
    return Container(
      width: totalRailWidth,
      height: double.infinity,
      decoration: BoxDecoration(
        color: useSolidNav
            ? navBg
            : navBg.withValues(
                alpha: settingsTuple.isAmoled ? 1.0 : 0.90,
              ),
        border: Border(
          right: isRtl
              ? BorderSide.none
              : BorderSide(color: sideBorderColor, width: DmxTokens.borderThin),
          left: isRtl
              ? BorderSide(color: sideBorderColor, width: DmxTokens.borderThin)
              : BorderSide.none,
        ),
      ),
      child: DmxBackdropFilter(
        sigmaX: useSolidNav ? 0 : 14,
        sigmaY: useSolidNav ? 0 : 14,
        forceSolid: useSolidNav,
        child: SafeArea(
          top: true,
          bottom: true,
          left: true,
          right: true,
          child: Column(
            children: [
              SizedBox(height: isPhoneLandscapeMode ? 8 : 16),
              Padding(
                padding: EdgeInsets.symmetric(
                  vertical: isPhoneLandscapeMode ? 4 : 10,
                ),
                child: DmxAppIcon(
                  size: isPhoneLandscapeMode ? 26 : 32,
                  showGlow: false,
                ),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 18),
                child: Divider(
                  height: isPhoneLandscapeMode ? 8 : 16,
                  thickness: 0.8,
                  color: sideBorderColor,
                ),
              ),
              Expanded(
                child: Center(
                  child: SingleChildScrollView(
                    physics: const BouncingScrollPhysics(),
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        _RailItem(
                          index: 0,
                          icon: Icons.file_download_outlined,
                          selectedIcon: Icons.file_download,
                          label: L10n.of(context, 'title_transmissions'),
                          isSelected: currentIndex == 0,
                          activeColor: activeColor,
                          inactiveColor: inactiveColor,
                          onTap: () {
                            if (settingsTuple.vibration) {
                              HapticFeedback.lightImpact();
                            }
                            downloadProvider.setActiveTabIndex(0);
                          },
                        ),
                        _RailItem(
                          index: 1,
                          icon: Icons.language_outlined,
                          selectedIcon: Icons.language,
                          label: L10n.of(context, 'title_browser'),
                          isSelected: currentIndex == 1,
                          activeColor: activeColor,
                          inactiveColor: inactiveColor,
                          onTap: () {
                            if (settingsTuple.vibration) {
                              HapticFeedback.lightImpact();
                            }
                            downloadProvider.setActiveTabIndex(1);
                          },
                        ),
                        _RailItem(
                          index: 2,
                          icon: Icons.settings_outlined,
                          selectedIcon: Icons.settings_rounded,
                          label: L10n.of(context, 'title_config'),
                          isSelected: currentIndex == 2,
                          activeColor: settingsTabColor,
                          inactiveColor: inactiveColor,
                          onTap: () {
                            if (settingsTuple.vibration) {
                              HapticFeedback.lightImpact();
                            }
                            downloadProvider.setActiveTabIndex(2);
                          },
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _RailItem extends StatelessWidget {
  final int index;
  final IconData icon;
  final IconData selectedIcon;
  final String label;
  final bool isSelected;
  final Color activeColor;
  final Color inactiveColor;
  final VoidCallback onTap;

  const _RailItem({
    required this.index,
    required this.icon,
    required this.selectedIcon,
    required this.label,
    required this.isSelected,
    required this.activeColor,
    required this.inactiveColor,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final color = isSelected ? activeColor : inactiveColor;
    final displayIcon = isSelected ? selectedIcon : icon;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final isLandscapeMode = isPhoneLandscape(context);

    return Semantics(
      selected: isSelected,
      label: label,
      button: true,
      hint: 'Double tap to switch tab',
      child: Padding(
        padding: EdgeInsets.symmetric(
          vertical: isLandscapeMode ? 3 : 5,
          horizontal: 6,
        ),
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            onTap: onTap,
            focusColor: AppTheme.focusRingColor(isDark).withValues(alpha: 0.25),
            borderRadius: BorderRadius.circular(DmxTokens.radiusMd),
            child: AnimatedContainer(
              duration: AppTheme.motionBase,
              curve: AppTheme.motionCurve,
              padding: EdgeInsets.symmetric(
                vertical: isLandscapeMode ? 8 : 10,
                horizontal: isLandscapeMode ? 4 : 6,
              ),
              decoration: BoxDecoration(
                color: isSelected
                    ? activeColor.withValues(alpha: isDark ? 0.14 : 0.10)
                    : Colors.transparent,
                borderRadius: BorderRadius.circular(DmxTokens.radiusMd),
                border: isSelected
                    ? Border.all(
                        color:
                            activeColor.withValues(alpha: isDark ? 0.28 : 0.22),
                        width: DmxTokens.borderThin,
                      )
                    : null,
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Stack(
                    clipBehavior: Clip.none,
                    children: [
                      AnimatedSwitcher(
                        duration: DmxMotion.effectiveDuration(
                          context,
                          const Duration(milliseconds: 120),
                        ),
                        switchInCurve: DmxMotion.decelerate,
                        switchOutCurve: DmxMotion.standard,
                        child: Icon(
                          displayIcon,
                          key: ValueKey<IconData>(displayIcon),
                          color: color,
                          size: isLandscapeMode ? 21 : 23,
                        ),
                      ),
                      if (index == 0)
                        PositionedDirectional(
                          top: -4,
                          end: -6,
                          child: _ActiveCountBadge(isDark: isDark),
                        ),
                    ],
                  ),
                  const SizedBox(height: 4),
                  SizedBox(
                    width: double.infinity,
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Text(
                        label,
                        style: TextStyle(
                          fontFamily: AppTheme.fontDisplay,
                          color: color,
                          fontSize: 11,
                          fontWeight:
                              isSelected ? FontWeight.w700 : FontWeight.w500,
                        ),
                        maxLines: 1,
                        textAlign: TextAlign.center,
                      ),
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
}

class _NavItem extends StatelessWidget {
  final int index;
  final IconData icon;
  final IconData activeIcon;
  final String label;
  final ({
    bool isDark,
    bool isAmoled,
    bool classicUi,
    bool vibration
  }) settingsTuple;
  final bool isDark;
  final int currentIndex;
  final Color activeColor;
  final bool isTabletLayout;

  const _NavItem({
    required this.index,
    required this.icon,
    required this.activeIcon,
    required this.label,
    required this.settingsTuple,
    required this.isDark,
    required this.currentIndex,
    required this.activeColor,
    required this.isTabletLayout,
  });

  @override
  Widget build(BuildContext context) {
    final isSelected = currentIndex == index;
    final inactiveColor = AppTheme.textSecondaryOf(isDark);
    final fgColor = isSelected ? activeColor : inactiveColor;
    final displayIcon = isSelected ? activeIcon : icon;

    return Expanded(
      child: Semantics(
        selected: isSelected,
        label: label,
        button: true,
        hint: 'Double tap to switch tab',
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            onTap: () {
              if (settingsTuple.vibration) HapticFeedback.selectionClick();
              context.read<DownloadProvider>().setActiveTabIndex(index);
            },
            focusColor: AppTheme.focusRingColor(isDark).withValues(alpha: 0.25),
            borderRadius: BorderRadius.circular(18),
            child: SizedBox.expand(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 6),
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    AnimatedContainer(
                      duration: DmxMotion.effectiveDuration(
                        context,
                        DmxMotion.fast,
                      ),
                      curve: DmxMotion.standard,
                      width: isSelected ? 16 : 0,
                      height: 2.5,
                      margin: EdgeInsets.only(bottom: isSelected ? 3 : 0),
                      decoration: BoxDecoration(
                        color: isSelected ? activeColor : Colors.transparent,
                        borderRadius: BorderRadius.circular(
                          DmxTokens.radiusFull,
                        ),
                      ),
                    ),
                    Stack(
                      clipBehavior: Clip.none,
                      children: [
                        AnimatedSwitcher(
                          key: ValueKey<String>('dock_icon_switcher_$index'),
                          duration: DmxMotion.effectiveDuration(
                            context,
                            const Duration(milliseconds: 120),
                          ),
                          switchInCurve: DmxMotion.decelerate,
                          switchOutCurve: DmxMotion.standard,
                          child: Icon(
                            displayIcon,
                            key: ValueKey<IconData>(displayIcon),
                            color: fgColor,
                            size: isTabletLayout ? 22 : 20,
                          ),
                        ),
                        if (index == 0)
                          PositionedDirectional(
                            top: -4,
                            end: -10,
                            child: _ActiveCountBadge(isDark: isDark),
                          ),
                      ],
                    ),
                    const SizedBox(height: 3),
                    FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Text(
                        label,
                        maxLines: 1,
                        style: TextStyle(
                          fontFamily: AppTheme.fontDisplay,
                          color: fgColor,
                          fontSize: isTabletLayout ? 11.5 : 11,
                          fontWeight:
                              isSelected ? FontWeight.w700 : FontWeight.w500,
                          letterSpacing: 0.15,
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
    );
  }
}

class _ActiveCountBadge extends StatelessWidget {
  final bool isDark;
  const _ActiveCountBadge({required this.isDark});

  @override
  Widget build(BuildContext context) {
    return Selector<DownloadProvider, int>(
      selector: (_, p) => p.downloadingTasksCount,
      builder: (_, count, __) {
        if (count <= 0) return const SizedBox.shrink();
        final badgeBg = isDark ? AppTheme.neonGreen : AppTheme.lightNeonGreen;
        final badgeFg = AppTheme.inkOn(badgeBg);
        return Container(
          padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1.5),
          decoration: BoxDecoration(
            color: badgeBg,
            borderRadius: BorderRadius.circular(DmxTokens.radiusFull),
          ),
          child: Text(
            '$count',
            style: TextStyle(
              fontFamily: AppTheme.fontDisplay,
              color: badgeFg,
              fontSize: 11,
              fontWeight: FontWeight.w700,
            ),
          ),
        );
      },
    );
  }
}
