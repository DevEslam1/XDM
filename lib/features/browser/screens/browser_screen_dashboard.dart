part of 'browser_screen.dart';

/// The home-dashboard grid, shortcut cards, bookmarks/history entry
/// points.
mixin _DashboardMixin on _BrowserScreenStateBase {
  @override
  Widget _buildHomeDashboard(
    BuildContext context,
    SettingsProvider settings, {
    ScrollController? scrollController,
  }) {
    final isDark = settings.isDarkMode;
    final isRtl = L10n.isRtl(context);
    final accentColor = isDark ? AppTheme.neonBlue : AppTheme.lightNeonBlue;

    return SingleChildScrollView(
      controller: scrollController,
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 24),
      physics: const BouncingScrollPhysics(),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const SizedBox(height: 16),
          BrowserHomePage(
            onSearchTap: () {
              _focusNode.requestFocus();
            },
            onBookmarksTap: _openBookmarks,
            onHistoryTap: () {
              _openHistory();
            },
          ),
          const SizedBox(height: 24),
          _SnifferRadarCard(
            settings: settings,
            isEnabled: _isSnifferEnabled,
            onToggle: (val) {
              triggerHaptic(settings);
              _setSnifferEnabled(val);
            },
          ),
          const SizedBox(height: 16),
          Selector<DownloadProvider, ({int active, String speed})>(
            selector: (_, p) => (
              active: p.downloadingTasksCount,
              speed: p.currentDownloadSpeedFormatted,
            ),
            builder: (context, stats, _) {
              if (stats.active == 0) return const SizedBox.shrink();
              return Container(
                width: double.infinity,
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 12,
                ),
                decoration: BoxDecoration(
                  color: (isDark ? AppTheme.neonGreen : AppTheme.lightNeonGreen)
                      .withValues(alpha: 0.07),
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(
                    color:
                        (isDark ? AppTheme.neonGreen : AppTheme.lightNeonGreen)
                            .withValues(alpha: 0.25),
                    width: 0.8,
                  ),
                ),
                child: Row(
                  children: [
                    _LiveDot(
                      color:
                          isDark ? AppTheme.neonGreen : AppTheme.lightNeonGreen,
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        '${stats.active} ${isRtl ? "تنزيل نشط" : "Active downloads"}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: isDark
                              ? AppTheme.textPrimary
                              : AppTheme.lightTextPrimary,
                          fontSize: 12,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Icon(
                      Icons.speed_rounded,
                      size: 14,
                      color:
                          isDark ? AppTheme.neonGreen : AppTheme.lightNeonGreen,
                    ),
                    const SizedBox(width: 6),
                    Text(
                      stats.speed,
                      style: TextStyle(
                        color: isDark
                            ? AppTheme.neonGreen
                            : AppTheme.lightNeonGreen,
                        fontSize: 12,
                        fontWeight: FontWeight.w800,
                        fontFamily: AppTheme.fontDisplay,
                      ),
                    ),
                  ],
                ),
              );
            },
          ),
          Center(
            child: Wrap(
              alignment: WrapAlignment.center,
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: 8,
              runSpacing: 4,
              children: [
                Text(
                  isRtl ? 'محرك البحث:' : 'Search engine:',
                  style: TextStyle(
                    color: isDark
                        ? AppTheme.textSecondary
                        : AppTheme.lightTextSecondary,
                    fontSize: 12,
                  ),
                ),
                DropdownButton<String>(
                  value: settings.searchEngine,
                  dropdownColor:
                      isDark ? AppTheme.surface : AppTheme.lightSurface,
                  menuMaxHeight: 250,
                  underline: const SizedBox(),
                  style: TextStyle(
                    color: accentColor,
                    fontWeight: FontWeight.bold,
                    fontSize: 12,
                  ),
                  icon:
                      Icon(Icons.arrow_drop_down, color: accentColor, size: 16),
                  items: SearchEngineConfig.engines.map((e) {
                    return DropdownMenuItem<String>(
                      value: e.name,
                      child: Text(e.name),
                    );
                  }).toList(),
                  onChanged: (val) {
                    if (val != null) {
                      triggerHaptic(settings);
                      settings.setSearchEngine(val);
                    }
                  },
                ),
              ],
            ),
          ),
          const SizedBox(height: 24),

          // ── Section 1: Your Shortcuts ───────────────────────────
          Row(
            children: [
              Container(
                width: 3,
                height: 14,
                decoration: BoxDecoration(
                  color: accentColor,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  isRtl ? 'اختصاراتك' : 'Your shortcuts',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: isDark
                        ? AppTheme.textSecondary
                        : AppTheme.lightTextSecondary,
                    fontWeight: FontWeight.w600,
                    letterSpacing: 0.2,
                    fontSize: 12,
                  ),
                ),
              ),
              TextButton.icon(
                onPressed: _showAddShortcutDialog,
                icon: Icon(Icons.add, size: 16, color: accentColor),
                label: Text(
                  isRtl ? 'إضافة' : 'Add',
                  style: TextStyle(
                      fontSize: 12,
                      color: accentColor,
                      fontWeight: FontWeight.bold),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          ShortcutsGridWidget(
            customShortcuts: _userCustomShortcuts,
            isDark: isDark,
            isRtl: isRtl,
            settings: settings,
            onOpenBookmarks: _openBookmarks,
            onOpenHistory: _openHistory,
            onOpenScripts: () {
              Navigator.push(
                context,
                MaterialPageRoute(
                  builder: (_) => const ScriptManagerScreen(),
                ),
              );
            },
            onRemoveShortcut: _removeCustomShortcut,
            onNavigate: (url) => _navigateToUrl(url),
          ),

          const SizedBox(height: 24),

          // ── Section 2: Suggested Sites ──────────────────────────
          Row(
            children: [
              Container(
                width: 3,
                height: 14,
                decoration: BoxDecoration(
                  color: isDark ? AppTheme.neonGreen : AppTheme.lightNeonGreen,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  isRtl ? 'المواقع المقترحة' : 'Suggested sites',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: isDark
                        ? AppTheme.textSecondary
                        : AppTheme.lightTextSecondary,
                    fontWeight: FontWeight.w600,
                    letterSpacing: 0.2,
                    fontSize: 12,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          LayoutBuilder(
            builder: (context, gridConstraints) {
              final maxW = gridConstraints.maxWidth;
              final cols = maxW >= 840
                  ? 4
                  : (maxW > 600 ? 3 : (maxW < 300 ? 1 : 2));
              final textScale =
                  MediaQuery.textScalerOf(context).scale(1.0).clamp(1.0, 1.35);
              return GridView(
                shrinkWrap: true,
                physics: const NeverScrollableScrollPhysics(),
                gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                  crossAxisCount: cols,
                  mainAxisSpacing: 12,
                  crossAxisSpacing: 12,
                  mainAxisExtent: (64.0 * textScale).roundToDouble(),
                ),
                children: [
                  _buildShortcutCard(
                    context,
                    title: 'Google',
                    url: 'https://google.com',
                    icon: Icons.search,
                    color: isDark ? AppTheme.neonBlue : AppTheme.lightNeonBlue,
                    settings: settings,
                  ),
                  _buildShortcutCard(
                    context,
                    title: 'YouTube',
                    url: 'https://youtube.com',
                    icon: Icons.play_circle_fill,
                    color: isDark ? AppTheme.neonRed : AppTheme.lightNeonRed,
                    settings: settings,
                  ),
                  _buildShortcutCard(
                    context,
                    title: 'TikTok',
                    url: 'https://www.tiktok.com',
                    icon: Icons.music_note,
                    color:
                        isDark ? AppTheme.accentMagenta : AppTheme.lightNeonRed,
                    settings: settings,
                  ),
                  _buildShortcutCard(
                    context,
                    title: 'GitHub',
                    url: 'https://github.com',
                    icon: Icons.code,
                    color:
                        isDark ? AppTheme.neonGreen : AppTheme.lightNeonGreen,
                    settings: settings,
                  ),
                  _buildShortcutCard(
                    context,
                    title: 'Wikipedia',
                    url: 'https://wikipedia.org',
                    icon: Icons.menu_book_rounded,
                    color:
                        isDark ? AppTheme.neonViolet : AppTheme.lightNeonViolet,
                    settings: settings,
                  ),
                  _buildShortcutCard(
                    context,
                    title: 'DuckDuckGo',
                    url: 'https://duckduckgo.com',
                    icon: Icons.privacy_tip_outlined,
                    color:
                        isDark ? AppTheme.neonAmber : AppTheme.lightNeonAmber,
                    settings: settings,
                  ),
                ],
              );
            },
          ),
        ],
      ),
    );
  }

  Widget _buildShortcutCard(
    BuildContext context, {
    required String title,
    required String url,
    required IconData icon,
    required Color color,
    required SettingsProvider settings,
    VoidCallback? onTap,
    VoidCallback? onLongPress,
  }) {
    final isDark = settings.isDarkMode;
    final textPrimary =
        isDark ? AppTheme.textPrimary : AppTheme.lightTextPrimary;

    return Semantics(
      button: true,
      label: '$title (${url.replaceAll('https://', '')})',
      child: GlassCard(
        borderRadius: 16,
        padding: EdgeInsets.zero,
        isDarkMode: isDark,
        child: Material(
          color: Colors.transparent,
          borderRadius: BorderRadius.circular(16),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: () {
              triggerHaptic(settings);
              if (onTap != null) {
                onTap();
              } else {
                final activeTab = _tabs[_currentTabIndex];
                setState(() {
                  activeTab.isHome = false;
                });
                _navigateToUrl(url);
              }
            },
            onLongPress: onLongPress,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              child: Row(
                children: [
                  Container(
                    padding: const EdgeInsets.all(8),
                    decoration: BoxDecoration(
                      color: color.withValues(alpha: 0.1),
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(
                        color: color.withValues(alpha: 0.2),
                        width: 0.7,
                      ),
                    ),
                    child: Icon(icon, color: color, size: 20),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Text(
                          title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style:
                              Theme.of(context).textTheme.bodyMedium?.copyWith(
                                    fontWeight: FontWeight.bold,
                                    color: textPrimary,
                                    fontSize: 13,
                                  ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          url.replaceAll('https://', ''),
                          style:
                              Theme.of(context).textTheme.bodySmall?.copyWith(
                                    color: isDark
                                        ? AppTheme.textMuted
                                        : AppTheme.lightTextMuted,
                                    fontSize: 11,
                                    fontFamily: 'monospace',
                                  ),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ],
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

  @override
  void _openBookmarks() async {
    final settings = _settings;
    triggerHaptic(settings);
    final url = await Navigator.push<String>(
      context,
      MaterialPageRoute(builder: (_) => const BookmarkManagerScreen()),
    );
    if (url != null && url.isNotEmpty && mounted) {
      _navigateToUrl(url);
    }
  }

  @override
  void _openHistory() async {
    final settings = _settings;
    triggerHaptic(settings);
    final url = await BrowserHistorySheet.show(context);
    if (url != null && url.isNotEmpty && mounted) {
      _navigateToUrl(url);
    }
  }
}
