import 'dart:async';
import 'dart:math' as math;

import 'package:dmx/core/services/logging_service.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../../core/app_theme.dart';
import '../../../core/services/database_service.dart';
import '../../../core/utils/haptic_helper.dart';
import '../../../core/utils/localization.dart';
import '../../../shared/design/dmx_motion.dart';
import '../../../shared/widgets/dmx_backdrop_filter.dart';
import '../../settings/provider/settings_provider.dart';
import '../services/search_engine_config.dart';

enum SuggestionType { url, search, bookmark, history }

class _Suggestion {
  final SuggestionType type;
  final String title;
  final String url;
  final String fillValue;
  final IconData icon;

  const _Suggestion({
    required this.type,
    required this.title,
    required this.url,
    required this.fillValue,
    required this.icon,
  });
}

/// Ultra-modern, polished URL & search bar capsule with integrated progress,
/// dynamic protocol security badges, frosted glass autocomplete overlay,
/// select-all-on-focus, Paste & Go, and accurate URL/IDN/IP/localhost parsing.
class SmartUrlBar extends StatefulWidget {
  final TextEditingController controller;
  final FocusNode focusNode;
  final bool isDark;
  final void Function(String url) onNavigate;
  final bool isLoading;
  final double progress;
  final ValueListenable<double>? progressListenable;
  final VoidCallback? onReload;
  final VoidCallback? onStopLoading;
  final VoidCallback? onShieldPressed;
  final bool isHttps;
  final bool openUpward;

  const SmartUrlBar({
    super.key,
    required this.controller,
    required this.focusNode,
    required this.isDark,
    required this.onNavigate,
    this.isLoading = false,
    this.progress = 0.0,
    this.progressListenable,
    this.onReload,
    this.onStopLoading,
    this.onShieldPressed,
    this.isHttps = false,
    this.openUpward = false,
  });

  static final RegExp _whitespaceRegex = RegExp(r'\s');
  static final RegExp _dangerousSchemeRegex = RegExp(
    r'^(javascript|vbscript|data):',
    caseSensitive: false,
  );
  static final RegExp _ipv4Regex = RegExp(
    r'^(\d{1,3})\.(\d{1,3})\.(\d{1,3})\.(\d{1,3})$',
  );
  static final RegExp _ipv6HostRegex = RegExp(r'^\[[0-9a-fA-F:]+\]$');
  static final RegExp _singleLabelHostPortRegex = RegExp(
    r'^[a-zA-Z0-9](?:[a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?:\d{1,5}$',
  );

  /// Determines whether [rawText] looks like a navigable URL (including
  /// `localhost`, IPv4/IPv6 literals, custom ports, and IDN/punycode domains)
  /// rather than a natural-language search query.
  static bool looksLikeUrl(String rawText) {
    final text = rawText.trim();
    if (text.isEmpty || _whitespaceRegex.hasMatch(text)) return false;
    if (_dangerousSchemeRegex.hasMatch(text)) return false;

    final lower = text.toLowerCase();
    if (lower.startsWith('magnet:?') ||
        lower.startsWith('file://') ||
        lower == 'about:blank') {
      return true;
    }

    if (lower.startsWith('http://') || lower.startsWith('https://')) {
      final parsed = Uri.tryParse(text);
      return parsed != null &&
          (parsed.host.isNotEmpty || text.contains('://[')) &&
          (!parsed.hasPort || (parsed.port > 0 && parsed.port <= 65535));
    }

    // Reject unknown schemes like `foo:bar` unless it is `host:port`.
    final schemeMatch =
        RegExp(r'^([a-zA-Z][a-zA-Z0-9+.-]*):(.*)$').firstMatch(text);
    if (schemeMatch != null) {
      final afterColon = schemeMatch.group(2)!;
      final portHead = afterColon.split(RegExp(r'[/?#]')).first;
      final portNum = int.tryParse(portHead);
      if (portNum == null || portNum <= 0 || portNum > 65535) {
        return false;
      }
    }

    // Isolate authority (`[userinfo@]host[:port]`) before `/`, `?`, or `#`.
    var authority = text.split(RegExp(r'[/?#]')).first;
    if (authority.isEmpty) return false;
    final atIdx = authority.lastIndexOf('@');
    if (atIdx != -1) {
      authority = authority.substring(atIdx + 1);
      if (authority.isEmpty) return false;
    }

    // IPv6 bracketed literal e.g. `[::1]` or `[::1]:8080`
    if (authority.startsWith('[')) {
      final closeBracket = authority.indexOf(']');
      if (closeBracket == -1) return false;
      final ipv6Part = authority.substring(0, closeBracket + 1);
      if (!_ipv6HostRegex.hasMatch(ipv6Part) || !ipv6Part.contains(':')) {
        return false;
      }
      final rest = authority.substring(closeBracket + 1);
      if (rest.isEmpty) return true;
      if (!rest.startsWith(':')) return false;
      final port = int.tryParse(rest.substring(1));
      return port != null && port > 0 && port <= 65535;
    }

    // Separate optional `:port`
    String host = authority;
    final colonIdx = authority.lastIndexOf(':');
    if (colonIdx != -1) {
      final portStr = authority.substring(colonIdx + 1);
      final port = int.tryParse(portStr);
      if (port == null || port <= 0 || port > 65535) return false;
      host = authority.substring(0, colonIdx);
    }
    if (host.isEmpty) return false;

    final lowerHost = host.toLowerCase();
    if (lowerHost == 'localhost') return true;

    // Single-label intranet host with explicit valid port, e.g. `devserver:3000`
    if (!host.contains('.')) {
      return _singleLabelHostPortRegex.hasMatch(authority);
    }

    // Valid IPv4 check (4 octets 0..255)
    final ipv4Match = _ipv4Regex.firstMatch(host);
    if (ipv4Match != null) {
      for (var i = 1; i <= 4; i++) {
        final octet = int.tryParse(ipv4Match.group(i)!);
        if (octet == null || octet < 0 || octet > 255) return false;
      }
      return true;
    }

    // Reject leading/trailing dots or empty labels (`...`, `.env`, `foo..bar`)
    if (host.startsWith('.') || host.endsWith('.') || host.contains('..')) {
      return false;
    }

    final labels = host.split('.');
    if (labels.length < 2) return false;

    // Validate each domain label (ASCII + IDN Unicode letters/digits/hyphens)
    for (final label in labels) {
      if (label.isEmpty || label.length > 63) return false;
      if (label.startsWith('-') || label.endsWith('-')) return false;
      for (final rune in label.runes) {
        final isAsciiAlnum = (rune >= 0x30 && rune <= 0x39) ||
            (rune >= 0x41 && rune <= 0x5A) ||
            (rune >= 0x61 && rune <= 0x7A);
        final isHyphen = rune == 0x2D;
        final isIdnChar = rune > 0x7F;
        if (!isAsciiAlnum && !isHyphen && !isIdnChar) {
          return false;
        }
      }
    }

    // Validate TLD: must not be purely numeric (blocks `3.14`, `199.99`, `1.2.3`)
    // and must be >= 2 chars (or punycode `xn--...`).
    final tld = labels.last.toLowerCase();
    if (tld.startsWith('xn--')) {
      return tld.length > 4;
    }
    if (tld.runes.length < 2) return false;
    final allDigits = tld.runes.every((r) => r >= 0x30 && r <= 0x39);
    if (allDigits) return false;

    return true;
  }

  static bool _isLocalOrLoopbackHost(String host) {
    final lower = host.toLowerCase();
    if (lower == 'localhost' ||
        lower == '[::1]' ||
        lower == '0.0.0.0' ||
        lower.endsWith('.local') ||
        lower.endsWith('.localhost')) {
      return true;
    }
    if (!lower.contains('.')) return true;
    final ipv4 = _ipv4Regex.firstMatch(lower);
    if (ipv4 != null) {
      final a = int.parse(ipv4.group(1)!);
      final b = int.parse(ipv4.group(2)!);
      if (a == 127 || a == 10 || a == 0) return true;
      if (a == 192 && b == 168) return true;
      if (a == 172 && b >= 16 && b <= 31) return true;
    }
    return false;
  }

  /// Normalizes a URL-like input by prepending `http://` for local/loopback/
  /// intranet hosts and `https://` for public domains when no scheme is given.
  static String normalizeUrl(String rawText) {
    final text = rawText.trim();
    final lower = text.toLowerCase();
    if (lower.startsWith('http://') ||
        lower.startsWith('https://') ||
        lower.startsWith('magnet:') ||
        lower.startsWith('file://') ||
        lower == 'about:blank') {
      return text;
    }

    var authority = text.split(RegExp(r'[/?#]')).first;
    final atIdx = authority.lastIndexOf('@');
    if (atIdx != -1) authority = authority.substring(atIdx + 1);

    String host = authority;
    if (authority.startsWith('[')) {
      final end = authority.indexOf(']');
      if (end != -1) host = authority.substring(0, end + 1);
    } else {
      final colon = authority.lastIndexOf(':');
      if (colon != -1) host = authority.substring(0, colon);
    }

    if (_isLocalOrLoopbackHost(host)) {
      return 'http://$text';
    }
    return 'https://$text';
  }

  /// Formats a search URL for [query] using [engineName].
  static String formatSearchUrl(String query, String engineName) {
    final prefix = SearchEngineConfig.prefixFor(engineName);
    return '$prefix${Uri.encodeQueryComponent(query)}';
  }

  @override
  State<SmartUrlBar> createState() => _SmartUrlBarState();
}

class _SmartUrlBarState extends State<SmartUrlBar>
    with SingleTickerProviderStateMixin, HapticHelper {
  List<_Suggestion> _suggestions = [];
  Timer? _debounce;
  final LayerLink _layerLink = LayerLink();
  final Object _tapGroupId = Object();
  OverlayEntry? _overlayEntry;
  int _searchCount = 0;
  late AnimationController _progressAnimController;

  bool _wasFocused = false;
  bool _pendingSelectAllOnTap = false;

  String _lastCachedQuery = '';
  bool _lastCacheComplete = false;
  List<_Suggestion> _cachedSuggestions = [];

  void _onProgressListenableChanged() {
    if (!mounted) return;
    final p = widget.progressListenable?.value ?? widget.progress;
    if (widget.isLoading) {
      if (DmxMotion.shouldReduceMotion(context)) {
        _progressAnimController.value = p.clamp(0.05, 1.0);
      } else {
        _progressAnimController.animateTo(
          p.clamp(0.05, 1.0),
          curve: DmxMotion.decelerate,
        );
      }
    }
  }

  @override
  void initState() {
    super.initState();
    final initialProgress = widget.progressListenable?.value ?? widget.progress;
    _progressAnimController = AnimationController(
      vsync: this,
      duration: DmxMotion.base,
      value: widget.isLoading ? initialProgress.clamp(0.05, 1.0) : 0.0,
    );
    widget.progressListenable?.addListener(_onProgressListenableChanged);
    _wasFocused = widget.focusNode.hasFocus;
    widget.controller.addListener(_onTextChanged);
    widget.focusNode.addListener(_onFocusChanged);
  }

  @override
  void didUpdateWidget(SmartUrlBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.progressListenable != widget.progressListenable) {
      oldWidget.progressListenable
          ?.removeListener(_onProgressListenableChanged);
      widget.progressListenable?.addListener(_onProgressListenableChanged);
    }
    if (oldWidget.controller != widget.controller) {
      try {
        oldWidget.controller.removeListener(_onTextChanged);
      } catch (_) {}
      _debounce?.cancel();
      _searchCount++;
      _lastCachedQuery = '';
      _lastCacheComplete = false;
      _cachedSuggestions = [];
      widget.controller.addListener(_onTextChanged);
      if (!widget.focusNode.hasFocus) {
        _removeOverlay();
      }
    }
    if (oldWidget.focusNode != widget.focusNode) {
      try {
        oldWidget.focusNode.removeListener(_onFocusChanged);
      } catch (_) {}
      _wasFocused = widget.focusNode.hasFocus;
      widget.focusNode.addListener(_onFocusChanged);
    }
    final effectiveProgress =
        widget.progressListenable?.value ?? widget.progress;
    final oldProgress =
        oldWidget.progressListenable?.value ?? oldWidget.progress;
    if (widget.isLoading != oldWidget.isLoading ||
        effectiveProgress != oldProgress) {
      if (widget.isLoading) {
        _progressAnimController.animateTo(
          effectiveProgress.clamp(0.05, 1.0),
          curve: DmxMotion.decelerate,
        );
      } else {
        _progressAnimController.animateTo(1.0).then((_) {
          if (mounted && !widget.isLoading) {
            _progressAnimController.reset();
          }
        });
      }
    }
  }

  @override
  void dispose() {
    try {
      widget.progressListenable?.removeListener(_onProgressListenableChanged);
    } catch (_) {}
    _progressAnimController.dispose();
    _debounce?.cancel();
    _searchCount++;
    _removeOverlay();
    try {
      widget.controller.removeListener(_onTextChanged);
    } catch (_) {}
    try {
      widget.focusNode.removeListener(_onFocusChanged);
    } catch (_) {}
    super.dispose();
  }

  SettingsProvider? _tryReadSettings() {
    try {
      return context.read<SettingsProvider>();
    } catch (_) {
      return null;
    }
  }

  void _triggerHapticSafely() {
    final settings = _tryReadSettings();
    if (settings != null) {
      HapticHelper.triggerHaptic(settings);
    }
  }

  void _selectAllControllerText() {
    final text = widget.controller.text;
    if (text.isEmpty) return;
    widget.controller.selection = TextSelection(
      baseOffset: 0,
      extentOffset: text.length,
    );
  }

  void _onFocusChanged() {
    if (!mounted) return;
    final hasFocus = widget.focusNode.hasFocus;
    final gainedFocus = !_wasFocused && hasFocus;
    _wasFocused = hasFocus;

    if (gainedFocus) {
      _triggerHapticSafely();
      if (widget.controller.text.isNotEmpty) {
        _selectAllControllerText();
        _pendingSelectAllOnTap = true;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          _pendingSelectAllOnTap = false;
        });
      }
    }

    if (!hasFocus) {
      _pendingSelectAllOnTap = false;
      _debounce?.cancel();
      _searchCount++;
      _removeOverlay();
    } else if (widget.controller.text.trim().isNotEmpty) {
      _generateSuggestions(widget.controller.text);
    }
    if (mounted) setState(() {});
  }

  void _onTextChanged() {
    if (!mounted) return;
    _debounce?.cancel();

    // Ignore programmatic URL bar updates when the URL bar does not have focus
    // (e.g. rapid tab switching or WebView redirect updates).
    if (!widget.focusNode.hasFocus) {
      if (_overlayEntry != null) _removeOverlay();
      return;
    }

    final currentText = widget.controller.text;
    if (currentText.trim().isEmpty) {
      _searchCount++;
      _suggestions = [];
      _removeOverlay();
      return;
    }

    _debounce = Timer(const Duration(milliseconds: 220), () {
      if (mounted && widget.focusNode.hasFocus) {
        _generateSuggestions(widget.controller.text);
      }
    });
  }

  Future<void> _generateSuggestions(String rawQuery) async {
    final query = rawQuery.trim();
    if (query.isEmpty || !widget.focusNode.hasFocus) {
      _suggestions = [];
      _removeOverlay();
      return;
    }

    final lowerQuery = query.toLowerCase();
    final currentId = ++_searchCount;
    final suggestions = <_Suggestion>[];

    // 1. Direct URL match if query looks like a URL
    if (SmartUrlBar.looksLikeUrl(query)) {
      final normalized = SmartUrlBar.normalizeUrl(query);
      suggestions.add(_Suggestion(
        type: SuggestionType.url,
        title: query,
        url: normalized,
        fillValue: normalized,
        icon: Icons.public_rounded,
      ));
    }

    // 2. Reuse cached DB suggestions ONLY if the previous query returned fewer
    // rows than the DB limit (meaning no results were truncated at the cap),
    // and match case-insensitively.
    final canFilterCache = _lastCacheComplete &&
        lowerQuery.length > _lastCachedQuery.length &&
        _lastCachedQuery.isNotEmpty &&
        lowerQuery.startsWith(_lastCachedQuery);

    if (canFilterCache) {
      for (final cached in _cachedSuggestions) {
        if (cached.type == SuggestionType.bookmark ||
            cached.type == SuggestionType.history) {
          final title = cached.title.toLowerCase();
          final url = cached.url.toLowerCase();
          if (title.contains(lowerQuery) || url.contains(lowerQuery)) {
            suggestions.add(cached);
          }
        }
      }
    } else {
      var bookmarkCount = 0;
      var historyCount = 0;
      try {
        final db = context.read<DatabaseService>();

        final matchingBookmarks =
            await db.searchBookmarks(lowerQuery, limit: 3);
        bookmarkCount = matchingBookmarks.length;

        for (final bm in matchingBookmarks) {
          if (!suggestions
              .any((s) => s.url.toLowerCase() == bm.url.toLowerCase())) {
            suggestions.add(_Suggestion(
              type: SuggestionType.bookmark,
              title: bm.title.isNotEmpty ? bm.title : bm.url,
              url: bm.url,
              fillValue: bm.url,
              icon: Icons.bookmark_rounded,
            ));
          }
        }

        if (!mounted || currentId != _searchCount) return;

        final historyRows = await db.loadBrowserHistory(
          searchQuery: query,
          max: 5,
        );
        historyCount = historyRows.length;

        for (final h in historyRows) {
          final url = h['url'] as String? ?? '';
          final title = h['title'] as String? ?? url;
          if (url.isNotEmpty &&
              !suggestions
                  .any((s) => s.url.toLowerCase() == url.toLowerCase())) {
            suggestions.add(_Suggestion(
              type: SuggestionType.history,
              title: title.isNotEmpty ? title : url,
              url: url,
              fillValue: url,
              icon: Icons.history_rounded,
            ));
          }
        }

        if (currentId == _searchCount && mounted) {
          _lastCachedQuery = lowerQuery;
          _lastCacheComplete = bookmarkCount < 3 && historyCount < 5;
          _cachedSuggestions = List<_Suggestion>.from(suggestions);
        }
      } catch (e, st) {
        LoggingService.logger('SmartUrlBar').warning('Operation failed', e, st);
      }
    }

    if (!mounted || currentId != _searchCount) return;

    final settings = _tryReadSettings();
    final engine = settings?.searchEngine ?? 'Google';
    final searchUrl = SmartUrlBar.formatSearchUrl(query, engine);

    suggestions.add(_Suggestion(
      type: SuggestionType.search,
      title: 'Search $engine for "$query"',
      url: searchUrl,
      fillValue: query,
      icon: Icons.search_rounded,
    ));

    _suggestions = suggestions.take(5).toList();

    if (_suggestions.isNotEmpty && widget.focusNode.hasFocus) {
      _showOrUpdateOverlay();
    } else {
      _removeOverlay();
    }
  }

  void _submitInput(String rawInput) {
    _debounce?.cancel();
    _searchCount++;
    _removeOverlay();
    widget.focusNode.unfocus();

    final trimmed = rawInput.trim();
    if (trimmed.isEmpty) return;

    if (SmartUrlBar._dangerousSchemeRegex.hasMatch(trimmed)) {
      final engine = _tryReadSettings()?.searchEngine ?? 'Google';
      widget.onNavigate(SmartUrlBar.formatSearchUrl(trimmed, engine));
      return;
    }

    widget.onNavigate(trimmed);
  }

  Future<void> _pasteAndGo() async {
    _triggerHapticSafely();
    try {
      final data = await Clipboard.getData(Clipboard.kTextPlain);
      final clipText = data?.text?.trim() ?? '';
      if (clipText.isEmpty || !mounted) return;
      widget.controller.value = TextEditingValue(
        text: clipText,
        selection: TextSelection.collapsed(offset: clipText.length),
      );
      _submitInput(clipText);
    } catch (e, st) {
      LoggingService.logger('SmartUrlBar')
          .warning('Clipboard read failed', e, st);
    }
  }

  void _showOrUpdateOverlay() {
    if (!mounted) return;
    if (_overlayEntry != null) {
      _overlayEntry!.markNeedsBuild();
      return;
    }
    final overlayState = Overlay.maybeOf(context);
    if (overlayState == null) return;

    _overlayEntry = OverlayEntry(
      builder: (ctx) {
        if (!mounted || _suggestions.isEmpty) {
          return const SizedBox.shrink();
        }
        final isDark = widget.isDark;
        final isRtl = L10n.isRtl(context);
        final settings = _tryReadSettings();
        final isAmoled = isDark && (settings?.isAmoledMode ?? false);

        final renderBox = context.findRenderObject() as RenderBox?;
        final targetOffset = renderBox != null && renderBox.attached
            ? renderBox.localToGlobal(Offset.zero)
            : Offset.zero;
        final barTop = targetOffset.dy;
        final barBottom = barTop + (renderBox?.size.height ?? 42) + 8;

        final mq = MediaQuery.of(ctx);
        final viewInsets = mq.viewInsets.bottom;
        final minTop = mq.padding.top + 8.0;
        final visibleBottom =
            math.max(minTop + 72.0, mq.size.height - viewInsets - 8.0);
        final effectiveTop = barBottom
            .clamp(minTop, math.max(minTop, visibleBottom - 72.0))
            .toDouble();
        final upwardBottom = math.max(
          viewInsets + 8.0,
          mq.size.height - barTop + 8.0,
        );
        final availableUpward = math.max(64.0, barTop - minTop - 8.0);
        final maxDropdownHeight = widget.openUpward
            ? math
                .min(mq.size.height * 0.45, availableUpward)
                .clamp(64.0, mq.size.height * 0.45)
                .toDouble()
            : math
                .min(mq.size.height * 0.45, visibleBottom - effectiveTop)
                .clamp(64.0, mq.size.height * 0.45)
                .toDouble();

        return Directionality(
          textDirection: isRtl ? TextDirection.rtl : TextDirection.ltr,
          child: Stack(
            children: [
              Positioned(
                top: widget.openUpward ? null : effectiveTop,
                bottom: widget.openUpward ? upwardBottom : null,
                left: 12,
                right: 12,
                child: Center(
                  child: TapRegion(
                    groupId: _tapGroupId,
                    onTapOutside: (_) {
                      widget.focusNode.unfocus();
                      _removeOverlay();
                    },
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 680),
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(20),
                        child: DmxBackdropFilter(
                          sigmaX: 16,
                          sigmaY: 16,
                          child: Material(
                            elevation: 20,
                            shadowColor: AppTheme.amoledBackground
                                .withValues(alpha: 0.5),
                            borderRadius: BorderRadius.circular(20),
                            color: isDark
                                ? (isAmoled
                                    ? AppTheme.amoledSurface
                                        .withValues(alpha: 0.98)
                                    : AppTheme.surfaceRaised
                                        .withValues(alpha: 0.94))
                                : AppTheme.lightSurface.withValues(alpha: 0.96),
                            child: Container(
                              constraints: BoxConstraints(
                                maxHeight: maxDropdownHeight,
                              ),
                              decoration: BoxDecoration(
                                borderRadius: BorderRadius.circular(20),
                                border: Border.all(
                                  color: isDark
                                      ? (isAmoled
                                          ? AppTheme.amoledBorder
                                          : AppTheme.glassBorder)
                                      : AppTheme.lightGlassBorder,
                                  width: 1.0,
                                ),
                              ),
                              child: ListView.separated(
                                padding: const EdgeInsets.symmetric(
                                    horizontal: 8, vertical: 8),
                                shrinkWrap: true,
                                itemCount: _suggestions.length,
                                separatorBuilder: (_, __) =>
                                    const SizedBox(height: 4),
                                itemBuilder: (context, index) {
                                  final s = _suggestions[index];
                                  final badgeColor = switch (s.type) {
                                    SuggestionType.search => isDark
                                        ? AppTheme.neonViolet
                                        : AppTheme.lightNeonViolet,
                                    SuggestionType.bookmark => isDark
                                        ? AppTheme.neonAmber
                                        : AppTheme.lightNeonAmber,
                                    SuggestionType.history => isDark
                                        ? AppTheme.neonBlue
                                        : AppTheme.lightNeonBlue,
                                    SuggestionType.url => isDark
                                        ? AppTheme.neonGreen
                                        : AppTheme.lightNeonGreen,
                                  };

                                  return Container(
                                    decoration: BoxDecoration(
                                      color: isDark
                                          ? (isAmoled
                                              ? AppTheme.amoledCardBg
                                              : AppTheme.glassSurface)
                                          : AppTheme.lightGlassBg,
                                      borderRadius: BorderRadius.circular(14),
                                      border: Border.all(
                                        color: isDark
                                            ? AppTheme.borderSubtle
                                            : AppTheme.lightBorderSubtle,
                                        width: 0.5,
                                      ),
                                    ),
                                    child: Material(
                                      color: Colors.transparent,
                                      borderRadius: BorderRadius.circular(14),
                                      clipBehavior: Clip.antiAlias,
                                      child: InkWell(
                                        borderRadius: BorderRadius.circular(14),
                                        onTap: () {
                                          widget.focusNode.unfocus();
                                          _removeOverlay();
                                          widget.onNavigate(s.url);
                                        },
                                        child: ConstrainedBox(
                                          constraints: const BoxConstraints(
                                            minHeight: 48,
                                          ),
                                          child: Padding(
                                            padding: const EdgeInsetsDirectional
                                                .fromSTEB(12, 8, 4, 8),
                                            child: Row(
                                              children: [
                                                Container(
                                                  padding:
                                                      const EdgeInsets.all(8),
                                                  decoration: BoxDecoration(
                                                    color:
                                                        badgeColor.withValues(
                                                            alpha: 0.14),
                                                    shape: BoxShape.circle,
                                                  ),
                                                  child: Icon(
                                                    s.icon,
                                                    size: 16,
                                                    color: badgeColor,
                                                  ),
                                                ),
                                                const SizedBox(width: 12),
                                                Expanded(
                                                  child: Column(
                                                    crossAxisAlignment:
                                                        CrossAxisAlignment
                                                            .start,
                                                    mainAxisSize:
                                                        MainAxisSize.min,
                                                    children: [
                                                      Text(
                                                        s.title,
                                                        maxLines: 1,
                                                        overflow: TextOverflow
                                                            .ellipsis,
                                                        style: TextStyle(
                                                          fontSize: 13,
                                                          fontWeight:
                                                              FontWeight.w600,
                                                          color: isDark
                                                              ? AppTheme
                                                                  .textPrimary
                                                              : AppTheme
                                                                  .lightTextPrimary,
                                                        ),
                                                      ),
                                                      if (s.title != s.url &&
                                                          s.type !=
                                                              SuggestionType
                                                                  .search) ...[
                                                        const SizedBox(
                                                            height: 2),
                                                        Text(
                                                          s.url,
                                                          maxLines: 1,
                                                          overflow: TextOverflow
                                                              .ellipsis,
                                                          style: TextStyle(
                                                            fontSize: 11,
                                                            color: isDark
                                                                ? AppTheme
                                                                    .textMuted
                                                                : AppTheme
                                                                    .lightTextMuted,
                                                          ),
                                                        ),
                                                      ],
                                                    ],
                                                  ),
                                                ),
                                                Tooltip(
                                                  message: isRtl
                                                      ? 'ملء شريط العنوان'
                                                      : 'Fill into address bar',
                                                  child: IconButton(
                                                    constraints:
                                                        const BoxConstraints(
                                                      minWidth: 48,
                                                      minHeight: 48,
                                                    ),
                                                    padding: EdgeInsets.zero,
                                                    icon: Icon(
                                                      Icons.north_west_rounded,
                                                      size: 15,
                                                      color: isDark
                                                          ? AppTheme.textMuted
                                                          : AppTheme
                                                              .lightTextMuted,
                                                    ),
                                                    onPressed: () {
                                                      widget.controller.value =
                                                          TextEditingValue(
                                                        text: s.fillValue,
                                                        selection: TextSelection
                                                            .collapsed(
                                                          offset: s
                                                              .fillValue.length,
                                                        ),
                                                      );
                                                      _generateSuggestions(
                                                          s.fillValue);
                                                    },
                                                  ),
                                                ),
                                              ],
                                            ),
                                          ),
                                        ),
                                      ),
                                    ),
                                  );
                                },
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );

    overlayState.insert(_overlayEntry!);
  }

  void _removeOverlay() {
    _overlayEntry?.remove();
    _overlayEntry?.dispose();
    _overlayEntry = null;
  }

  @override
  Widget build(BuildContext context) {
    final isDark = widget.isDark;
    final isRtl = L10n.isRtl(context);
    final highContrast = MediaQuery.highContrastOf(context);
    final accent = isDark ? AppTheme.neonBlue : AppTheme.lightNeonBlue;
    final muted = isDark ? AppTheme.textMuted : AppTheme.lightTextMuted;
    final isFocused = widget.focusNode.hasFocus;

    final settings = _tryReadSettings();
    final isAmoled = isDark && (settings?.isAmoledMode ?? false);

    final capsuleBg = isDark
        ? (isAmoled
            ? (isFocused ? AppTheme.amoledSurfaceRaised : AppTheme.amoledCardBg)
            : (isFocused
                ? AppTheme.surfaceRaised
                : AppTheme.surfaceRaised.withValues(alpha: 0.78)))
        : (isFocused
            ? AppTheme.lightSurface
            : AppTheme.lightSurfaceRaised.withValues(alpha: 0.88));

    final capsuleBorder = highContrast
        ? (isDark ? AppTheme.hcBorderDark : AppTheme.hcBorderLight)
        : (isFocused
            ? accent.withValues(alpha: isAmoled ? 0.85 : 0.65)
            : (isDark
                ? (isAmoled ? AppTheme.amoledBorder : AppTheme.glassBorder)
                : AppTheme.lightBorder));

    return NotificationListener<ScrollNotification>(
      onNotification: (notification) {
        if (_overlayEntry != null && notification is UserScrollNotification) {
          _removeOverlay();
        }
        return false;
      },
      child: TapRegion(
        groupId: _tapGroupId,
        child: CompositedTransformTarget(
          link: _layerLink,
          child: AnimatedContainer(
            duration: DmxMotion.effectiveDuration(context, DmxMotion.base),
            curve: DmxMotion.standard,
            height: 50,
            decoration: BoxDecoration(
              color: capsuleBg,
              borderRadius: BorderRadius.circular(20),
              border: Border.all(
                color: capsuleBorder,
                width: highContrast ? 1.6 : (isFocused ? 1.4 : 0.9),
              ),
              boxShadow: isFocused && !highContrast
                  ? [
                      BoxShadow(
                        color: accent.withValues(alpha: 0.16),
                        blurRadius: 8,
                        spreadRadius: 0.5,
                      ),
                    ]
                  : [
                      BoxShadow(
                        color: AppTheme.amoledBackground.withValues(
                            alpha: isDark ? (isAmoled ? 0.0 : 0.15) : 0.03),
                        blurRadius: 3,
                        offset: const Offset(0, 1),
                      ),
                    ],
            ),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(20),
              child: Stack(
                children: [
                  // Bottom Progress Bar
                  if (widget.isLoading || _progressAnimController.value > 0.0)
                    Positioned(
                      left: 0,
                      right: 0,
                      bottom: 0,
                      child: AnimatedBuilder(
                        animation: _progressAnimController,
                        builder: (context, _) {
                          final val = _progressAnimController.value;
                          if (val <= 0.0) return const SizedBox.shrink();
                          return Container(
                            height: 2.5,
                            alignment: AlignmentDirectional.centerStart,
                            child: FractionallySizedBox(
                              widthFactor: val.clamp(0.0, 1.0),
                              child: Container(
                                decoration: BoxDecoration(
                                  gradient: LinearGradient(
                                    colors: [
                                      accent,
                                      isDark
                                          ? AppTheme.neonGreen
                                          : AppTheme.lightNeonGreen,
                                    ],
                                  ),
                                ),
                              ),
                            ),
                          );
                        },
                      ),
                    ),

                  // Interactive Text Field & Icons
                  Center(
                    child: ValueListenableBuilder<TextEditingValue>(
                      valueListenable: widget.controller,
                      builder: (context, value, child) {
                        final trimmedText = value.text.trim();
                        final lowerText = trimmedText.toLowerCase();
                        final hasText = value.text.isNotEmpty;

                        // Accurate SSL / protocol security badge resolution
                        final isExplicitHttp = lowerText.startsWith('http://');
                        final isExplicitHttps =
                            lowerText.startsWith('https://');
                        final isSecureHttps = !isExplicitHttp &&
                            (isExplicitHttps || widget.isHttps);

                        final IconData prefixIconData;
                        final String prefixKey;
                        final Color prefixColor;
                        final String prefixTooltip;

                        if (isFocused) {
                          prefixIconData = Icons.search_rounded;
                          prefixKey = 'search';
                          prefixColor = accent;
                          prefixTooltip = isRtl
                              ? 'ابحث أو أدخل عنوان URL'
                              : 'Search or enter URL';
                        } else if (isSecureHttps) {
                          prefixIconData = Icons.lock_rounded;
                          prefixKey = 'https';
                          prefixColor = isDark
                              ? AppTheme.neonGreen
                              : AppTheme.lightNeonGreen;
                          prefixTooltip = isRtl
                              ? 'اتصال HTTPS آمن — إعدادات الحماية'
                              : 'Secure HTTPS connection — Site Shield';
                        } else if (isExplicitHttp) {
                          prefixIconData = Icons.lock_open_rounded;
                          prefixKey = 'http_insecure';
                          prefixColor = isDark
                              ? AppTheme.neonAmber
                              : AppTheme.lightNeonAmber;
                          prefixTooltip = isRtl
                              ? 'اتصال HTTP غير مشفر — إعدادات الحماية'
                              : 'Not secure (HTTP) — Site Shield';
                        } else {
                          prefixIconData = Icons.shield_outlined;
                          prefixKey = 'http';
                          prefixColor = muted;
                          prefixTooltip = isRtl
                              ? 'إعدادات حماية الموقع'
                              : 'Site Shield settings';
                        }

                        final String suffixKey;
                        final IconData suffixIcon;
                        final String suffixTooltip;

                        if (widget.isLoading) {
                          suffixKey = 'close';
                          suffixIcon = Icons.close_rounded;
                          suffixTooltip =
                              isRtl ? 'إلغاء التحميل' : 'Stop loading';
                        } else if (isFocused && hasText) {
                          suffixKey = 'clear';
                          suffixIcon = Icons.close_rounded;
                          suffixTooltip = isRtl ? 'مسح' : 'Clear';
                        } else if (isFocused && !hasText) {
                          suffixKey = 'paste_go';
                          suffixIcon = Icons.content_paste_go_rounded;
                          suffixTooltip =
                              isRtl ? 'لصق والانتقال' : 'Paste & Go';
                        } else {
                          suffixKey = 'refresh';
                          suffixIcon = Icons.refresh_rounded;
                          suffixTooltip = isRtl ? 'إعادة تحميل' : 'Refresh';
                        }

                        return TextField(
                          controller: widget.controller,
                          focusNode: widget.focusNode,
                          keyboardType: TextInputType.url,
                          textInputAction: TextInputAction.go,
                          autocorrect: false,
                          enableSuggestions: false,
                          textAlignVertical: TextAlignVertical.center,
                          onTap: () {
                            if (_pendingSelectAllOnTap &&
                                widget.controller.text.isNotEmpty) {
                              _pendingSelectAllOnTap = false;
                              _selectAllControllerText();
                            }
                            if (widget.controller.text.trim().isNotEmpty) {
                              _generateSuggestions(widget.controller.text);
                            }
                          },
                          contextMenuBuilder: (ctx, editableTextState) {
                            final items =
                                editableTextState.contextMenuButtonItems;
                            final pasteAndGoItem = ContextMenuButtonItem(
                              label: isRtl ? 'لصق والانتقال' : 'Paste & Go',
                              onPressed: () {
                                ContextMenuController.removeAny();
                                _pasteAndGo();
                              },
                            );
                            return AdaptiveTextSelectionToolbar.buttonItems(
                              anchors: editableTextState.contextMenuAnchors,
                              buttonItems: [...items, pasteAndGoItem],
                            );
                          },
                          cursorColor: accent,
                          cursorWidth: 1.8,
                          cursorRadius: const Radius.circular(2),
                          style: TextStyle(
                            color: isDark
                                ? AppTheme.textPrimary
                                : AppTheme.lightTextPrimary,
                            fontSize: 13.5,
                            fontWeight:
                                isFocused ? FontWeight.w500 : FontWeight.w400,
                            letterSpacing: -0.1,
                          ),
                          decoration: InputDecoration(
                            isDense: true,
                            hintText: isRtl
                                ? 'ابحث أو أدخل عنوان URL...'
                                : 'Search or enter URL...',
                            hintStyle: TextStyle(
                              color: muted.withValues(alpha: 0.8),
                              fontSize: 12.5,
                              fontWeight: FontWeight.normal,
                            ),
                            filled: false,
                            border: InputBorder.none,
                            enabledBorder: InputBorder.none,
                            focusedBorder: InputBorder.none,
                            contentPadding: const EdgeInsets.symmetric(
                                horizontal: 2, vertical: 8),
                            prefixIconConstraints: const BoxConstraints(
                                minWidth: 48, minHeight: 48),
                            prefixIcon: Semantics(
                              button:
                                  widget.onShieldPressed != null && !isFocused,
                              label: prefixTooltip,
                              child: Tooltip(
                                message: prefixTooltip,
                                child: GestureDetector(
                                  behavior: HitTestBehavior.opaque,
                                  onTap: () {
                                    if (!isFocused &&
                                        widget.onShieldPressed != null) {
                                      _triggerHapticSafely();
                                      widget.onShieldPressed!();
                                    } else {
                                      widget.focusNode.requestFocus();
                                    }
                                  },
                                  child: Container(
                                    margin: const EdgeInsetsDirectional.only(
                                        start: 4, end: 2),
                                    padding: const EdgeInsets.all(4),
                                    child: Icon(
                                      prefixIconData,
                                      key: ValueKey(prefixKey),
                                      size: 16,
                                      color: prefixColor,
                                    ),
                                  ),
                                ),
                              ),
                            ),
                            suffixIconConstraints: const BoxConstraints(
                                minWidth: 48, minHeight: 48),
                            suffixIcon: IconButton(
                              key: ValueKey(suffixKey),
                              padding: EdgeInsets.zero,
                              constraints: const BoxConstraints(
                                  minWidth: 48, minHeight: 48),
                                style: IconButton.styleFrom(
                                  tapTargetSize: MaterialTapTargetSize.padded,
                                ),
                                icon: Container(
                                  padding: const EdgeInsets.all(4),
                                  decoration: (isFocused && hasText)
                                      ? BoxDecoration(
                                          color: muted.withValues(alpha: 0.15),
                                          shape: BoxShape.circle,
                                        )
                                      : null,
                                  child: Icon(
                                    suffixIcon,
                                    size: (isFocused && hasText) ? 14 : 17,
                                    color: isFocused
                                        ? (hasText ? textClr(isDark) : accent)
                                        : muted,
                                  ),
                                ),
                                tooltip: suffixTooltip,
                                onPressed: () {
                                  if (widget.isLoading) {
                                    _triggerHapticSafely();
                                    widget.onStopLoading?.call();
                                  } else if (isFocused && hasText) {
                                    _triggerHapticSafely();
                                    _debounce?.cancel();
                                    _searchCount++;
                                    widget.controller.clear();
                                    _suggestions = [];
                                    _removeOverlay();
                                    widget.focusNode.requestFocus();
                                  } else if (isFocused && !hasText) {
                                    _pasteAndGo();
                                  } else {
                                    _triggerHapticSafely();
                                    widget.onReload?.call();
                                  }
                                },
                              ),
                          ),
                          onSubmitted: _submitInput,
                        );
                      },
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

  Color textClr(bool isDark) =>
      isDark ? AppTheme.textPrimary : AppTheme.lightTextPrimary;
}
