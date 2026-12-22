import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../../core/app_theme.dart';
import '../../../core/utils/haptic_helper.dart';
import '../../../core/utils/localization.dart';
import '../../../core/utils/responsive.dart';
import '../../../shared/design/dmx_design.dart';
import '../../../shared/design/dmx_motion.dart';
import '../../../shared/widgets/dmx_backdrop_filter.dart';
import '../../../shared/widgets/geometric_grid_background.dart';
import '../../downloads/provider/download_provider.dart';
import '../../subscription/screens/subscription_screen.dart';
import '../provider/settings_provider.dart';
import '../registry/settings_search_registry.dart';
import '../widgets/settings_highlight_target.dart';
import 'advanced_settings_page.dart';
import 'appearance_settings_page.dart';
import 'downloads_settings_page.dart';
import 'network_settings_page.dart';
import 'power_settings_page.dart';
import 'torrent_settings_page.dart';

Color getSettingsTabColor(int tabIndex, bool isDark) {
  return switch (tabIndex) {
    0 => isDark ? AppTheme.neonAmber : AppTheme.lightNeonAmber,
    1 => isDark ? AppTheme.neonBlue : AppTheme.lightNeonBlue,
    2 => isDark ? AppTheme.neonCyan : AppTheme.lightNeonCyan,
    3 => isDark ? AppTheme.neonGreen : AppTheme.lightNeonGreen,
    4 => isDark ? AppTheme.neonViolet : AppTheme.lightNeonViolet,
    _ => isDark ? AppTheme.neonBlue : AppTheme.lightNeonBlue,
  };
}

class SettingsScreen extends StatefulWidget {
  final String? initialSection;
  const SettingsScreen({super.key, this.initialSection});

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen>
    with HapticHelper, SingleTickerProviderStateMixin {
  late int _selectedCategoryIndex;
  late final TextEditingController _searchController;
  late final FocusNode _searchFocusNode;
  String _searchQuery = '';
  Timer? _searchDebounce;
  late final PageController _pageController;
  late final ScrollController _chipScrollController;
  // FIX-H8: Set of loaded tab indices for lazy loading
  final Set<int> _loadedTabs = {};
  final ValueNotifier<String?> _highlightedSettingId =
      ValueNotifier<String?>(null);
  Timer? _highlightTimer;

  final Map<int, Widget> _cachedTabs = {};

  void _navigateToSetting(int categoryIndex, String settingId) {
    _searchDebounce?.cancel();
    _searchController.clear();
    _highlightTimer?.cancel();
    _highlightedSettingId.value = settingId;
    setState(() => _searchQuery = '');
    _onCategorySelected(categoryIndex);
    _highlightTimer = Timer(const Duration(milliseconds: 1200), () {
      if (mounted && _highlightedSettingId.value == settingId) {
        _highlightedSettingId.value = null;
      }
    });
  }

  Widget _buildLazyTab(int index) {
    return _cachedTabs.putIfAbsent(index, () {
      return switch (index) {
        0 => const AppearanceSettingsPage(),
        1 => const DownloadsSettingsPage(),
        2 => const NetworkSettingsPage(),
        3 => const TorrentSettingsPage(),
        4 => const AdvancedSettingsPage(),
        5 => const PowerSettingsPage(),
        _ => const SizedBox.shrink(),
      };
    });
  }

  Widget _buildLazyTabStack() {
    _loadedTabs.add(_selectedCategoryIndex);
    return SettingsHighlightScope(
      highlightedIdListenable: _highlightedSettingId,
      child: IndexedStack(
        index: _selectedCategoryIndex,
        children: List.generate(6, (i) {
          if (_loadedTabs.contains(i)) {
            return TickerMode(
              enabled: i == _selectedCategoryIndex,
              child: _buildLazyTab(i),
            );
          }
          return const SizedBox.shrink();
        }),
      ),
    );
  }

  @override
  void initState() {
    super.initState();
    _selectedCategoryIndex = _mapSectionToIndex(widget.initialSection);
    _loadedTabs.add(_selectedCategoryIndex);
    _searchController = TextEditingController();
    _searchFocusNode = FocusNode();
    _pageController = PageController(initialPage: _selectedCategoryIndex);
    _chipScrollController = ScrollController();

    _searchController.addListener(() {
      _searchDebounce?.cancel();
      _searchDebounce = Timer(const Duration(milliseconds: 300), () {
        if (mounted) {
          setState(() {
            _searchQuery = _searchController.text.trim().toLowerCase();
          });
        }
      });
    });

    _searchFocusNode.addListener(() {
      if (mounted) setState(() {});
    });

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        context
            .read<SettingsProvider>()
            .setActiveSettingsTabIndex(_selectedCategoryIndex);
      }
    });
  }

  int _mapSectionToIndex(String? section) {
    if (section == null) return 0;
    final s = section.toLowerCase().trim();
    if (s.contains('appear') ||
        s.contains('visual') ||
        s.contains('theme') ||
        s.contains('notif') ||
        s.contains('gen')) {
      return 0;
    }
    if (s.contains('download') || s.contains('engine') || s.contains('store')) {
      return 1;
    }
    if (s.contains('net') || s.contains('dns') || s.contains('sec')) {
      return 2;
    }
    if (s.contains('torrent')) return 3;
    if (s.contains('power') || s.contains('battery') || s.contains('thermal')) {
      return 5;
    }
    if (s.contains('adv') || s.contains('back') || s.contains('appear')) {
      return 4;
    }
    return 0;
  }

  void _onCategorySelected(int index) {
    _loadedTabs.add(index);
    if (index == _selectedCategoryIndex) return;
    setState(() => _selectedCategoryIndex = index);
    if (_pageController.hasClients) {
      final duration = DmxMotion.effectiveDuration(context, DmxMotion.base);
      if (duration == Duration.zero) {
        _pageController.jumpToPage(index);
      } else {
        _pageController.animateToPage(
          index,
          duration: duration,
          curve: DmxMotion.standard,
        );
      }
    }
    if (_chipScrollController.hasClients) {
      final targetOffset = (index * 110.0).clamp(
        0.0,
        _chipScrollController.position.maxScrollExtent,
      );
      final duration = DmxMotion.effectiveDuration(context, DmxMotion.base);
      if (duration == Duration.zero) {
        _chipScrollController.jumpTo(targetOffset);
      } else {
        _chipScrollController.animateTo(
          targetOffset,
          duration: duration,
          curve: DmxMotion.standard,
        );
      }
    }
    final settings = Provider.of<SettingsProvider>(context, listen: false);
    settings.setActiveSettingsTabIndex(index);
    HapticHelper.selectionClick(settings);
  }

  @override
  void dispose() {
    _searchDebounce?.cancel();
    _highlightTimer?.cancel();
    _highlightedSettingId.dispose();
    _searchController.dispose();
    _searchFocusNode.dispose();
    _pageController.dispose();
    _chipScrollController.dispose();
    // FIX-3.6: Clean up cached tab instances on dispose
    _cachedTabs.clear();
    _loadedTabs.clear();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final (isDark, classicUi, isAmoled) =
        context.select<SettingsProvider, (bool, bool, bool)>(
      (s) => (s.isDarkMode, s.classicUi, s.isAmoledMode),
    );
    final isRtl = L10n.isRtl(context);
    final screenType = getScreenType(context);
    final isDesktop = screenType == ScreenType.desktop;

    final categories = [
      _CategoryMeta(
        id: 'general',
        title: isRtl ? 'عام والمظهر' : 'General',
        icon: Icons.tune_outlined,
        color: isDark ? AppTheme.neonAmber : AppTheme.lightNeonAmber,
      ),
      _CategoryMeta(
        id: 'downloads',
        title: isRtl ? 'التحميلات' : 'Downloads',
        icon: Icons.download_rounded,
        color: isDark ? AppTheme.neonBlue : AppTheme.lightNeonBlue,
      ),
      _CategoryMeta(
        id: 'network',
        title: isRtl ? 'الشبكة والأمان' : 'Network & Security',
        icon: Icons.security_rounded,
        color: isDark ? AppTheme.neonCyan : AppTheme.lightNeonCyan,
      ),
      _CategoryMeta(
        id: 'torrent',
        title: isRtl ? 'التورنت' : 'Torrent',
        icon: Icons.cloud_download_outlined,
        color: isDark ? AppTheme.neonGreen : AppTheme.lightNeonGreen,
      ),
      _CategoryMeta(
        id: 'advanced',
        title: isRtl ? 'متقدم والنظام' : 'Advanced',
        icon: Icons.settings_applications_outlined,
        color: isDark ? AppTheme.neonViolet : AppTheme.lightNeonViolet,
      ),
      _CategoryMeta(
        id: 'performance',
        title: isRtl ? 'الأداء والموارد' : 'Performance & Resources',
        icon: Icons.speed_rounded,
        color: isDark ? AppTheme.neonOrange : AppTheme.lightNeonOrange,
      ),
    ];

    final activeTabColor = categories[_selectedCategoryIndex].color;
    final filterAccentClr = activeTabColor;

    return GeometricGridBackground(
      child: Scaffold(
        backgroundColor: Colors.transparent,
        appBar: AppBar(
          backgroundColor: classicUi
              ? (isDark
                  ? (isAmoled ? AppTheme.amoledBackground : AppTheme.surface)
                  : AppTheme.lightSurface)
              : (isAmoled ? AppTheme.amoledBackground : Colors.transparent),
          elevation: 0,
          flexibleSpace: (classicUi || isAmoled)
              ? null
              : ClipRect(
                  child: DmxBackdropFilter(
                    sigmaX: 12,
                    sigmaY: 12,
                    child: Container(
                      color: (isDark ? AppTheme.surface : AppTheme.lightSurface)
                          .withValues(alpha: 0.5),
                    ),
                  ),
                ),
          title: Text(
            L10n.of(context, 'config_header'),
            style: TextStyle(
              fontWeight: FontWeight.bold,
              letterSpacing: 2.0,
              fontSize: 14,
              fontFamily: 'Space Grotesk',
              color: isDark ? AppTheme.textPrimary : AppTheme.lightTextPrimary,
            ),
          ),
          centerTitle: true,
          automaticallyImplyLeading: false,
          leading: isDesktop
              ? null
              : IconButton(
                  icon: Icon(
                    isRtl
                        ? Icons.arrow_forward_rounded
                        : Icons.arrow_back_rounded,
                    color: isDark
                        ? AppTheme.textPrimary
                        : AppTheme.lightTextPrimary,
                  ),
                  onPressed: () {
                    triggerHaptic(context.read<SettingsProvider>());
                    context.read<DownloadProvider>().setActiveTabIndex(0);
                  },
                ),
          actions: [
            IconButton(
              icon: Icon(
                Icons.workspace_premium_rounded,
                color: isDark ? AppTheme.neonCyan : AppTheme.lightNeonCyan,
              ),
              onPressed: () {
                Navigator.of(context).push(
                  MaterialPageRoute(
                    builder: (_) => const SubscriptionScreen(),
                  ),
                );
              },
              tooltip: L10n.of(context, 'subscription_title'),
            ),
          ],
        ),
        body: Directionality(
          textDirection: isRtl ? TextDirection.rtl : TextDirection.ltr,
          child: SafeArea(
            child: Column(
              children: [
                // Global Search Bar
                Padding(
                  padding: const EdgeInsetsDirectional.fromSTEB(16, 8, 16, 8),
                  child: Theme(
                    data: Theme.of(context).copyWith(
                      primaryColor: filterAccentClr,
                      colorScheme: Theme.of(context).colorScheme.copyWith(
                            primary: filterAccentClr,
                          ),
                      textSelectionTheme: TextSelectionThemeData(
                        cursorColor: filterAccentClr,
                        selectionColor: filterAccentClr.withValues(alpha: 0.3),
                        selectionHandleColor: filterAccentClr,
                      ),
                    ),
                    child: AnimatedContainer(
                      duration: DmxMotion.effectiveDuration(
                        context,
                        DmxMotion.fast,
                      ),
                      curve: DmxMotion.standard,
                      constraints: const BoxConstraints(minHeight: 48),
                      decoration: BoxDecoration(
                        color:
                            isDark ? AppTheme.surface : AppTheme.lightSurface,
                        borderRadius: BorderRadius.circular(14),
                        border: Border.all(
                          color: _searchFocusNode.hasFocus
                              ? filterAccentClr
                              : filterAccentClr.withValues(alpha: 0.35),
                          width: _searchFocusNode.hasFocus ? 1.8 : 1.0,
                        ),
                        boxShadow: _searchFocusNode.hasFocus
                            ? [
                                BoxShadow(
                                  color: filterAccentClr.withValues(alpha: 0.3),
                                  blurRadius: 10,
                                  spreadRadius: 1,
                                ),
                              ]
                            : null,
                      ),
                      child: TextField(
                        focusNode: _searchFocusNode,
                        controller: _searchController,
                        cursorColor: filterAccentClr,
                        style: TextStyle(
                          color: isDark
                              ? AppTheme.textPrimary
                              : AppTheme.lightTextPrimary,
                          fontSize: 14,
                          fontFamily: 'Inter',
                        ),
                        decoration: InputDecoration(
                          isDense: true,
                          prefixIcon: Icon(
                            Icons.search_rounded,
                            size: 20,
                            color: filterAccentClr,
                          ),
                          suffixIcon: _searchQuery.isNotEmpty
                              ? IconButton(
                                  icon: Icon(Icons.clear_rounded,
                                      size: 18, color: filterAccentClr),
                                  onPressed: () {
                                    _searchController.clear();
                                  },
                                )
                              : null,
                          hintText: isRtl
                              ? 'ابحث في الإعدادات (مثلاً: dht, speed)...'
                              : 'Search all settings (e.g. dht, speed)...',
                          hintStyle: TextStyle(
                            color: isDark
                                ? AppTheme.textMuted
                                : AppTheme.lightTextMuted,
                            fontSize: 13,
                          ),
                          border: InputBorder.none,
                          contentPadding:
                              const EdgeInsets.symmetric(vertical: 14),
                        ),
                      ),
                    ),
                  ),
                ),

                // Search Overlay Mode vs Nav Mode
                if (_searchQuery.isNotEmpty)
                  Expanded(
                    child: _buildSearchResultsView(context),
                  )
                else
                  Expanded(
                    child: (isDesktop ||
                            isTablet(context) ||
                            isLandscape(context))
                        ? Row(
                            children: [
                              // Side NavigationRail for Desktop / Tablet / Landscape
                              LayoutBuilder(
                                builder: (context, constraints) {
                                  final isCompactHeight =
                                      constraints.maxHeight < 520 ||
                                          isPhoneLandscape(context);
                                  return SingleChildScrollView(
                                    physics: const BouncingScrollPhysics(),
                                    child: ConstrainedBox(
                                      constraints: BoxConstraints(
                                        minHeight: constraints.maxHeight,
                                      ),
                                      child: IntrinsicHeight(
                                        child: NavigationRail(
                                          selectedIndex: _selectedCategoryIndex,
                                          onDestinationSelected:
                                              _onCategorySelected,
                                          backgroundColor: isDark
                                              ? AppTheme.surface
                                                  .withValues(alpha: 0.7)
                                              : AppTheme.lightSurface
                                                  .withValues(alpha: 0.7),
                                          labelType: isCompactHeight
                                              ? NavigationRailLabelType.selected
                                              : NavigationRailLabelType.all,
                                          useIndicator: true,
                                          indicatorColor:
                                              categories[_selectedCategoryIndex]
                                                  .color
                                                  .withValues(alpha: 0.18),
                                          selectedIconTheme: IconThemeData(
                                            color: categories[
                                                    _selectedCategoryIndex]
                                                .color,
                                          ),
                                          unselectedIconTheme: IconThemeData(
                                            color: isDark
                                                ? AppTheme.textMuted
                                                : AppTheme.lightTextMuted,
                                          ),
                                          selectedLabelTextStyle: TextStyle(
                                            color: categories[
                                                    _selectedCategoryIndex]
                                                .color,
                                            fontWeight: FontWeight.bold,
                                            fontFamily: 'Space Grotesk',
                                            fontSize: 12,
                                          ),
                                          unselectedLabelTextStyle: TextStyle(
                                            color: isDark
                                                ? AppTheme.textMuted
                                                : AppTheme.lightTextMuted,
                                            fontFamily: 'Inter',
                                            fontSize: 11,
                                          ),
                                          destinations: categories
                                              .map(
                                                (cat) =>
                                                    NavigationRailDestination(
                                                  icon: Tooltip(
                                                    message: cat.title,
                                                    child: Icon(cat.icon,
                                                        size: 20),
                                                  ),
                                                  selectedIcon: Tooltip(
                                                    message: cat.title,
                                                    child: Icon(cat.icon,
                                                        size: 22),
                                                  ),
                                                  label: Text(cat.title),
                                                ),
                                              )
                                              .toList(),
                                        ),
                                      ),
                                    ),
                                  );
                                },
                              ),
                              const VerticalDivider(width: 1, thickness: 1),
                              Expanded(
                                child: _buildLazyTabStack(),
                              ),
                            ],
                          )
                        : Column(
                            children: [
                              // Phone/Tablet Horizontal Chip Strip
                              SingleChildScrollView(
                                controller: _chipScrollController,
                                scrollDirection: Axis.horizontal,
                                physics: const BouncingScrollPhysics(),
                                padding: const EdgeInsets.symmetric(
                                    horizontal: 16, vertical: 8),
                                child: Row(
                                  children:
                                      List.generate(categories.length, (i) {
                                    final cat = categories[i];
                                    final selected =
                                        i == _selectedCategoryIndex;
                                    return Padding(
                                      padding: const EdgeInsetsDirectional.only(
                                          end: 10.0),
                                      child: Semantics(
                                        button: true,
                                        selected: selected,
                                        label: cat.title,
                                        child: GestureDetector(
                                          onTap: () => _onCategorySelected(i),
                                          child: ConstrainedBox(
                                            constraints: const BoxConstraints(
                                              minHeight: 48,
                                            ),
                                            child: AnimatedContainer(
                                              duration:
                                                  DmxMotion.effectiveDuration(
                                                context,
                                                DmxMotion.base,
                                              ),
                                              curve: DmxMotion.standard,
                                              padding:
                                                  const EdgeInsets.symmetric(
                                                horizontal: 16,
                                                vertical: 10,
                                              ),
                                              decoration: BoxDecoration(
                                                color: selected
                                                    ? cat.color
                                                    : (isDark
                                                        ? AppTheme.surface
                                                        : AppTheme
                                                            .lightSurface),
                                                borderRadius:
                                                    BorderRadius.circular(12),
                                                border: Border.all(
                                                  color: selected
                                                      ? cat.color
                                                      : cat.color.withValues(
                                                          alpha: 0.3),
                                                  width: 1.2,
                                                ),
                                                boxShadow: selected
                                                    ? [
                                                        BoxShadow(
                                                          color: cat.color
                                                              .withValues(
                                                                  alpha: 0.3),
                                                          blurRadius: 8,
                                                          spreadRadius: -2,
                                                          offset: const Offset(
                                                              0, 2),
                                                        )
                                                      ]
                                                    : null,
                                              ),
                                              child: Row(
                                                children: [
                                                  Icon(
                                                    cat.icon,
                                                    size: 18,
                                                    color: selected
                                                        ? AppTheme.inkOn(
                                                            cat.color)
                                                        : cat.color,
                                                  ),
                                                  const SizedBox(width: 8),
                                                  Text(
                                                    cat.title,
                                                    style: TextStyle(
                                                      color: selected
                                                          ? AppTheme.inkOn(
                                                              cat.color)
                                                          : cat.color,
                                                      fontFamily:
                                                          'Space Grotesk',
                                                      fontSize: 13,
                                                      fontWeight: selected
                                                          ? FontWeight.bold
                                                          : FontWeight.w600,
                                                    ),
                                                  ),
                                                ],
                                              ),
                                            ),
                                          ),
                                        ),
                                      ),
                                    );
                                  }),
                                ),
                              ),
                              const Divider(height: 1, thickness: 1),
                              Expanded(
                                child: _buildLazyTabStack(),
                              ),
                            ],
                          ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildSearchResultsView(BuildContext context) {
    final results = SettingsSearchRegistry.entries(context)
        .where((e) => e.matches(_searchQuery))
        .toList();

    if (results.isEmpty) {
      return Padding(
        padding: const EdgeInsets.all(24.0),
        child: DmxEmptyState(
          icon: Icons.search_off_rounded,
          title: 'No settings found for "$_searchQuery"',
          subtitle: 'Try keywords like "threads", "schedule", or "dht".',
        ),
      );
    }

    return ListView.builder(
      physics: const BouncingScrollPhysics(),
      padding: EdgeInsetsDirectional.only(
        start: 16.0,
        end: 16.0,
        top: 16.0,
        bottom: isTablet(context) ? 108.0 : 88.0,
      ),
      itemCount: results.length,
      itemBuilder: (ctx, i) {
        final entry = results[i];
        return Padding(
          padding: const EdgeInsets.only(bottom: 12.0),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              InkWell(
                onTap: () => _navigateToSetting(entry.categoryIndex, entry.id),
                child: Padding(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
                  child: Row(
                    children: [
                      Text(
                        entry.categoryTitle.toUpperCase(),
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.bold,
                          letterSpacing: 1.2,
                          color: entry.accentColor,
                        ),
                      ),
                      const SizedBox(width: 6),
                      Icon(
                        L10n.isRtl(ctx)
                            ? Icons.arrow_back_ios_rounded
                            : Icons.arrow_forward_ios_rounded,
                        size: 11,
                        color: entry.accentColor,
                      ),
                    ],
                  ),
                ),
              ),
              entry.builder(ctx),
            ],
          ),
        );
      },
    );
  }
}

class _CategoryMeta {
  final String id;
  final String title;
  final IconData icon;
  final Color color;

  const _CategoryMeta({
    required this.id,
    required this.title,
    required this.icon,
    required this.color,
  });
}
