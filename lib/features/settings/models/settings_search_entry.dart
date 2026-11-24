import 'package:material_ui/material_ui.dart';

/// A single searchable settings entry derived directly from a settings page.
///
/// The [builder] MUST read live provider values at build time (e.g. via
/// `Consumer<SettingsProvider>` or `context.watch<SettingsProvider>()`) rather
/// than capturing a snapshot when the entry is created.
class SettingSearchEntry {
  final String id;
  final String categoryTitle;
  final int categoryIndex;
  final String title;
  final String? subtitle;
  final List<String> keywords;
  final Widget Function(BuildContext context) builder;
  final Color accentColor;

  const SettingSearchEntry({
    required this.id,
    required this.categoryTitle,
    required this.categoryIndex,
    required this.title,
    this.subtitle,
    this.keywords = const [],
    required this.builder,
    required this.accentColor,
  });

  bool matches(String query) {
    final q = query.trim().toLowerCase();
    if (q.isEmpty) return true;
    if (id.toLowerCase().contains(q)) return true;
    if (categoryTitle.toLowerCase().contains(q)) return true;
    if (title.toLowerCase().contains(q)) return true;
    if (subtitle?.toLowerCase().contains(q) ?? false) return true;
    return keywords.any((k) => k.toLowerCase().contains(q));
  }
}
