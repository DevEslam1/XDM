import 'package:dmx/core/services/undo_service.dart';
import 'package:dmx/features/settings/provider/settings_provider.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

void main() {
  Widget wrap(Builder builder) {
    return ChangeNotifierProvider<SettingsProvider>.value(
      value: SettingsProvider.instance,
      child: MaterialApp(home: Scaffold(body: builder)),
    );
  }

  group('UndoService', () {
    test('UndoAction exposes its label and restore callback', () async {
      var restored = false;
      final action = UndoAction(
        label: 'Delete',
        restore: () async => restored = true,
      );
      expect(action.label, 'Delete');
      await action.restore();
      expect(restored, isTrue);
    });

    testWidgets('commits the action when undo is not tapped', (tester) async {
      late BuildContext ctx;
      await tester.pumpWidget(
        wrap(Builder(builder: (context) {
          ctx = context;
          return const SizedBox.shrink();
        })),
      );

      var actionCalled = false;
      var undoCalled = false;

      final future = UndoService.instance.execute(
        context: ctx,
        message: 'Deleted item A',
        action: () async => actionCalled = true,
        undo: () async => undoCalled = true,
        duration: const Duration(milliseconds: 30),
      );
      await tester.pump(const Duration(milliseconds: 40));
      await future;

      expect(actionCalled, isTrue);
      expect(undoCalled, isFalse);
    });

    testWidgets(
        'P2-26: pre-commit UNDO cancels pending action without calling restore',
        (tester) async {
      late BuildContext ctx;
      await tester.pumpWidget(
        wrap(Builder(builder: (context) {
          ctx = context;
          return const SizedBox.shrink();
        })),
      );

      var actionCalled = false;
      var restoreCalled = false;

      final future = UndoService.instance.execute(
        context: ctx,
        message: 'Deleted item B',
        action: () async => actionCalled = true,
        undo: () async => restoreCalled = true,
        duration: const Duration(seconds: 5),
        isDarkMode: false,
      );

      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('UNDO'), findsOneWidget);
      final actionButton = tester.widget<TextButton>(
        find.ancestor(
          of: find.text('UNDO'),
          matching: find.byType(TextButton),
        ),
      );
      actionButton.onPressed!();
      await tester.pump();
      await tester.pump(const Duration(seconds: 5));
      await future;

      expect(actionCalled, isFalse);
      expect(restoreCalled, isFalse);
    });

    testWidgets('P2-26: post-commit UNDO calls restore (alreadyCommitted)',
        (tester) async {
      late BuildContext ctx;
      await tester.pumpWidget(
        wrap(Builder(builder: (context) {
          ctx = context;
          return const SizedBox.shrink();
        })),
      );

      var actionCalled = false;
      var restoreCalled = false;

      final future = UndoService.instance.execute(
        context: ctx,
        message: 'Cleared history',
        action: () async => actionCalled = true,
        undo: () async => restoreCalled = true,
        duration: const Duration(seconds: 5),
        alreadyCommitted: true,
      );

      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('UNDO'), findsOneWidget);
      final actionButton = tester.widget<TextButton>(
        find.ancestor(
          of: find.text('UNDO'),
          matching: find.byType(TextButton),
        ),
      );
      actionButton.onPressed!();
      await tester.pump();
      await tester.pump(const Duration(seconds: 5));
      await future;

      expect(actionCalled, isFalse);
      expect(restoreCalled, isTrue);
    });

    testWidgets(
        'P2-26: post-commit UNDO calls restore when tapped after commit window',
        (tester) async {
      late BuildContext ctx;
      await tester.pumpWidget(
        wrap(Builder(builder: (context) {
          ctx = context;
          return const SizedBox.shrink();
        })),
      );

      var actionCalled = false;
      var restoreCalled = false;

      final future = UndoService.instance.execute(
        context: ctx,
        message: 'Deleted item C',
        action: () async => actionCalled = true,
        undo: () async => restoreCalled = true,
        duration: const Duration(milliseconds: 200),
        snackbarDuration: const Duration(seconds: 5),
      );

      // Advance past the 200ms commit window so action() commits while snackbar stays visible.
      await tester.pump(const Duration(milliseconds: 250));
      await future;
      expect(actionCalled, isTrue);
      expect(restoreCalled, isFalse);

      expect(find.text('UNDO'), findsOneWidget);
      final actionButton = tester.widget<TextButton>(
        find.ancestor(
          of: find.text('UNDO'),
          matching: find.byType(TextButton),
        ),
      );
      actionButton.onPressed!();
      await tester.pump();
      await tester.pump(const Duration(seconds: 5));

      expect(restoreCalled, isTrue);
    });
  });
}
