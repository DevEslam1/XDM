import 'package:material_ui/material_ui.dart';
import '../../../shared/design/dmx_design.dart';

class SettingsSectionHeader extends StatelessWidget {
  final String title;
  final Color? accentColor;
  final bool isDark;
  final EdgeInsetsGeometry padding;

  const SettingsSectionHeader({
    super.key,
    required this.title,
    this.accentColor,
    required this.isDark,
    this.padding =
        const EdgeInsetsDirectional.only(top: 16, bottom: 8, start: 4, end: 4),
  });

  @override
  Widget build(BuildContext context) {
    return DmxSectionHeader(
      title: title,
      accentColor: accentColor,
      isDark: isDark,
      padding: padding,
    );
  }
}
