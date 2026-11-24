import 'package:material_ui/material_ui.dart';

import '../models/settings_search_entry.dart';
import '../screens/advanced_settings_page.dart';
import '../screens/appearance_settings_page.dart';
import '../screens/downloads_settings_page.dart';
import '../screens/network_settings_page.dart';
import '../screens/power_settings_page.dart';
import '../screens/torrent_settings_page.dart';

/// Auto-derived search registry aggregating every settings page's live entries.
class SettingsSearchRegistry {
  const SettingsSearchRegistry._();

  static List<SettingSearchEntry> entries(BuildContext context) {
    return [
      ...AppearanceSettingsPage.searchEntries(context),
      ...DownloadsSettingsPage.searchEntries(context),
      ...NetworkSettingsPage.searchEntries(context),
      ...TorrentSettingsPage.searchEntries(context),
      ...AdvancedSettingsPage.searchEntries(context),
      ...PowerSettingsPage.searchEntries(context),
    ];
  }
}
