import 'package:material_ui/material_ui.dart';

import '../design/dmx_design.dart';

/// Thin forwarding alias to [DmxEmptyState] for backward compatibility.
class EmptyStateView extends StatelessWidget {
  final IconData icon;
  final String title;
  final String? subtitle;
  final Widget? action;
  final Color? accentColor;
  final bool compact;

  const EmptyStateView({
    super.key,
    required this.icon,
    required this.title,
    this.subtitle,
    this.action,
    this.accentColor,
    this.compact = false,
  });

  @override
  Widget build(BuildContext context) {
    return DmxEmptyState(
      icon: icon,
      title: title,
      subtitle: subtitle ?? '',
      action: action,
      accentColor: accentColor,
    );
  }
}
