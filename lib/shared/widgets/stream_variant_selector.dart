import 'package:dio/dio.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/app_theme.dart';
import '../../core/services/engine/hls_dash_downloader.dart';
import '../../core/utils/localization.dart';

/// Non-blocking inline HLS/DASH quality & audio-language selector.
/// Automatically collapses to [SizedBox.shrink] for non-streaming URLs or
/// when a manifest has no selectable variants.
class StreamVariantSelector extends StatefulWidget {
  const StreamVariantSelector({
    super.key,
    required this.url,
    required this.isDarkMode,
    required this.onSelected,
    this.referer,
    this.cookies,
    this.customUserAgent,
    this.headers,
  });

  final String url;
  final bool isDarkMode;
  final String? referer;
  final String? cookies;
  final String? customUserAgent;
  final Map<String, String>? headers;
  final ValueChanged<({String url, String? audioUrl})> onSelected;

  @override
  State<StreamVariantSelector> createState() => _StreamVariantSelectorState();
}

class _StreamVariantSelectorState extends State<StreamVariantSelector> {
  CancelToken? _cancelToken;
  int _reqId = 0;
  bool _loading = false;
  List<StreamVariantOption> _variants = const [];
  List<HlsAudioRendition> _allAudio = const [];
  int _selectedVariantIdx = 0;
  String? _selectedAudioUri;

  @override
  void initState() {
    super.initState();
    _probeIfStream();
  }

  @override
  void didUpdateWidget(covariant StreamVariantSelector oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.url != widget.url || oldWidget.referer != widget.referer) {
      _probeIfStream();
    }
  }

  @override
  void dispose() {
    _cancelToken?.cancel('disposed');
    super.dispose();
  }

  List<HlsAudioRendition> _audioForSelectedVariant() {
    if (_variants.isEmpty || _allAudio.isEmpty) return const [];
    final v = _variants[_selectedVariantIdx.clamp(0, _variants.length - 1)];
    final group = v.audioGroupId;
    if (group != null && group.isNotEmpty) {
      final matched = _allAudio.where((a) => a.groupId == group).toList();
      if (matched.isNotEmpty) return matched;
    }
    return _allAudio;
  }

  void _emitCurrent() {
    if (_variants.isEmpty) return;
    final v = _variants[_selectedVariantIdx.clamp(0, _variants.length - 1)];
    final audioUrl = _selectedAudioUri ?? v.audioUri?.toString();
    widget.onSelected((url: v.uri.toString(), audioUrl: audioUrl));
  }

  Future<void> _probeIfStream() async {
    _cancelToken?.cancel('url_changed');
    final trimmed = widget.url.trim();
    if (!HlsDashDownloader.isHlsOrDashUrl(trimmed)) {
      if (mounted) {
        setState(() {
          _loading = false;
          _variants = const [];
          _allAudio = const [];
          _selectedVariantIdx = 0;
          _selectedAudioUri = null;
        });
      }
      return;
    }

    final reqId = ++_reqId;
    final token = CancelToken();
    _cancelToken = token;
    if (mounted) {
      setState(() {
        _loading = true;
        _variants = const [];
        _allAudio = const [];
        _selectedVariantIdx = 0;
        _selectedAudioUri = null;
      });
    }

    try {
      final info = await HlsDashDownloader.inspectStream(
        trimmed,
        referer: widget.referer,
        cookies: widget.cookies,
        customUserAgent: widget.customUserAgent,
        headers: widget.headers,
        cancelToken: token,
      );
      if (!mounted || reqId != _reqId) return;
      final variants = info.variants;
      final audio = info.audioRenditions;
      String? defaultAudio;
      if (variants.isNotEmpty) {
        defaultAudio = variants.first.audioUri?.toString();
      }
      setState(() {
        _loading = false;
        _variants = variants;
        _allAudio = audio;
        _selectedVariantIdx = 0;
        _selectedAudioUri = defaultAudio;
      });
      if (variants.isNotEmpty) {
        _emitCurrent();
      }
    } catch (_) {
      if (!mounted || reqId != _reqId) return;
      setState(() {
        _loading = false;
        _variants = const [];
        _allAudio = const [];
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!_loading && _variants.isEmpty) {
      return const SizedBox.shrink();
    }
    final isRtl = L10n.isRtl(context);
    final isDark = widget.isDarkMode;
    final accent = isDark ? AppTheme.neonBlue : AppTheme.lightNeonBlue;
    final textPrimary = isDark ? AppTheme.textPrimary : AppTheme.lightTextPrimary;
    final textSecondary =
        isDark ? AppTheme.textSecondary : AppTheme.lightTextSecondary;

    if (_loading) {
      return Padding(
        padding: const EdgeInsets.only(top: 10, bottom: 4),
        child: Row(
          children: [
            SizedBox(
              width: 14,
              height: 14,
              child: CircularProgressIndicator(strokeWidth: 2, color: accent),
            ),
            const SizedBox(width: 8),
            Text(
              isRtl ? 'جارٍ فحص جودات البث...' : 'Probing stream qualities...',
              style: TextStyle(color: textSecondary, fontSize: 12),
            ),
          ],
        ),
      );
    }

    final audioOptions = _audioForSelectedVariant();

    return Padding(
      padding: const EdgeInsets.only(top: 12, bottom: 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            isRtl ? 'جودة البث' : 'Stream Quality',
            style: TextStyle(
              color: textSecondary,
              fontSize: 12,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 6),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: List.generate(_variants.length, (i) {
              final v = _variants[i];
              final selected = i == _selectedVariantIdx;
              return ChoiceChip(
                label: Text(v.label),
                selected: selected,
                selectedColor: accent.withValues(alpha: 0.2),
                labelStyle: TextStyle(
                  color: selected ? accent : textPrimary,
                  fontSize: 11.5,
                  fontWeight: selected ? FontWeight.bold : FontWeight.normal,
                ),
                onSelected: (_) {
                  setState(() {
                    _selectedVariantIdx = i;
                    _selectedAudioUri = v.audioUri?.toString();
                  });
                  _emitCurrent();
                },
              );
            }),
          ),
          if (audioOptions.length > 1) ...[
            const SizedBox(height: 10),
            Text(
              isRtl ? 'لغة الصوت' : 'Audio Track',
              style: TextStyle(
                color: textSecondary,
                fontSize: 12,
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 6),
            Wrap(
              spacing: 8,
              runSpacing: 6,
              children: audioOptions.map((a) {
                final uriStr = a.uri?.toString();
                final selected = uriStr != null && uriStr == _selectedAudioUri;
                final label = (a.language != null && a.language!.isNotEmpty)
                    ? '${a.name} (${a.language})'
                    : a.name;
                return ChoiceChip(
                  label: Text(label),
                  selected: selected,
                  selectedColor: accent.withValues(alpha: 0.2),
                  labelStyle: TextStyle(
                    color: selected ? accent : textPrimary,
                    fontSize: 11.5,
                    fontWeight: selected ? FontWeight.bold : FontWeight.normal,
                  ),
                  onSelected: uriStr == null
                      ? null
                      : (_) {
                          setState(() => _selectedAudioUri = uriStr);
                          _emitCurrent();
                        },
                );
              }).toList(),
            ),
          ],
        ],
      ),
    );
  }
}
