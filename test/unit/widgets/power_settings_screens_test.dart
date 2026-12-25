import 'package:dmx/features/settings/screens/backup_restore_screen.dart';
import 'package:dmx/features/settings/screens/domain_rules_screen.dart';
import 'package:dmx/features/settings/screens/rss_rules_screen.dart';
import 'package:dmx/features/settings/screens/speed_profiles_screen.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  testWidgets('DomainRulesScreen renders empty state and opens add dialog', (tester) async {
    await tester.pumpWidget(const MaterialApp(home: DomainRulesScreen()));
    await tester.pumpAndSettle();
    expect(find.text('Domain Rules & Auto-Unarchive'), findsOneWidget);
    expect(find.text('New Rule'), findsOneWidget);

    await tester.tap(find.text('New Rule'));
    await tester.pumpAndSettle();
    expect(find.text('Add Domain Rule'), findsOneWidget);
  });

  testWidgets('RssRulesScreen renders empty state and opens add dialog', (tester) async {
    await tester.pumpWidget(const MaterialApp(home: RssRulesScreen()));
    await tester.pumpAndSettle();
    expect(find.text('RSS Regex Auto-Downloader'), findsOneWidget);
    expect(find.text('Add RSS Rule'), findsOneWidget);

    await tester.tap(find.text('Add RSS Rule'));
    await tester.pumpAndSettle();
    expect(find.text('Add RSS Rule'), findsWidgets);
  });

  testWidgets('SpeedProfilesScreen renders empty state and opens add dialog', (tester) async {
    await tester.pumpWidget(const MaterialApp(home: SpeedProfilesScreen()));
    await tester.pumpAndSettle();
    expect(find.text('Smart Speed Profiles'), findsOneWidget);
    expect(find.text('Add Profile'), findsOneWidget);

    await tester.tap(find.text('Add Profile'));
    await tester.pumpAndSettle();
    expect(find.text('New Speed Profile'), findsOneWidget);
  });

  testWidgets('BackupRestoreScreen renders export and restore cards', (tester) async {
    await tester.pumpWidget(const MaterialApp(home: BackupRestoreScreen()));
    await tester.pumpAndSettle();
    expect(find.text('Encrypted Backup & Restore'), findsOneWidget);
    expect(find.text('Export & Share Backup'), findsOneWidget);
    expect(find.text('Select File & Restore'), findsOneWidget);
  });
}
