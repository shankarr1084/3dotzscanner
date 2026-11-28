import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:scanner/app.dart';
import 'package:scanner/app/providers.dart';
import 'package:scanner/data/document_store.dart';
import 'package:scanner/data/settings_repository.dart';
import 'package:scanner/features/lock/app_lock.dart';
import 'package:scanner/features/lock/authenticator.dart';

import 'features/lock/app_lock_test.dart' show FakeAuth;

/// Widget tests use in-memory fakes: drift's real database is covered by its
/// own tests and deadlocks under the widget tester's fake clock.
class MemorySettings implements SettingsRepository {
  final _values = <String, String>{};

  @override
  Future<String?> read(String key) async => _values[key];
  @override
  Future<void> write(String key, String value) async => _values[key] = value;
  @override
  Future<bool?> readBool(String key) async => switch (_values[key]) {
    'true' => true,
    'false' => false,
    _ => null,
  };
  @override
  Future<int?> readInt(String key) async => int.tryParse(_values[key] ?? '');
  @override
  Future<void> delete(String key) async => _values.remove(key);
}

void main() {
  late FakeAuth auth;

  setUp(() => auth = FakeAuth());

  Future<void> pumpApp(
    WidgetTester tester, {
    List<DocumentSummary> documents = const [],
    List<String> tags = const [],
  }) async {
    final settings = MemorySettings();
    final lock = await AppLockController.load(
      authenticator: auth,
      settings: settings,
    );
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appLockProvider.overrideWithValue(lock),
          settingsRepositoryProvider.overrideWithValue(settings),
          documentListProvider.overrideWith((ref) => Stream.value(documents)),
          allTagsProvider.overrideWith((ref) => Stream.value(tags)),
        ],
        child: const ScannerApp(),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('starts locked, unlocks, then shows the empty list', (
    tester,
  ) async {
    auth.next = AuthOutcome.failed;
    await pumpApp(tester);
    expect(find.text('3dotz Scanner is locked'), findsOneWidget);
    expect(find.text('Not unlocked. Try again.'), findsOneWidget);
    expect(find.text('Documents'), findsNothing); // offstage while locked

    auth.next = AuthOutcome.success;
    await tester.tap(find.text('Unlock'));
    await tester.pumpAndSettle();
    expect(find.text('3dotz Scanner is locked'), findsNothing);
    expect(find.text('No documents yet'), findsOneWidget);
    expect(find.text('Scan'), findsOneWidget);
  });

  testWidgets('lists documents', (tester) async {
    auth.supported = false; // no lock
    await pumpApp(
      tester,
      documents: [
        DocumentSummary(
          id: 'a' * 32,
          title: 'Lease',
          createdAt: DateTime(2026, 11, 21),
          updatedAt: DateTime(2026, 11, 21),
          pageCount: 1,
          coverThumbnailId: null,
        ),
      ],
    );
    expect(find.text('Lease'), findsOneWidget);
    expect(find.text('21 Nov 2026 · 1 page'), findsOneWidget);
  });

  DocumentSummary summary(String id, String title) => DocumentSummary(
    id: id * 32,
    title: title,
    createdAt: DateTime(2026, 11, 21),
    updatedAt: DateTime(2026, 11, 21),
    pageCount: 1,
    coverThumbnailId: null,
  );

  testWidgets('shows tag filter chips when documents are tagged', (
    tester,
  ) async {
    auth.supported = false;
    await pumpApp(
      tester,
      documents: [summary('a', 'Lease')],
      tags: ['home', 'work'],
    );
    expect(find.widgetWithText(FilterChip, 'All'), findsOneWidget);
    expect(find.widgetWithText(FilterChip, 'home'), findsOneWidget);
    expect(find.widgetWithText(FilterChip, 'work'), findsOneWidget);
  });

  testWidgets('long-press selects documents; merge needs two', (tester) async {
    auth.supported = false;
    await pumpApp(
      tester,
      documents: [summary('a', 'Lease'), summary('b', 'Deposit')],
    );
    await tester.longPress(find.text('Lease'));
    await tester.pumpAndSettle();
    expect(find.text('1 selected'), findsOneWidget);
    expect(find.byTooltip('Merge into one document'), findsNothing);
    expect(find.text('Scan'), findsNothing);

    await tester.tap(find.text('Deposit'));
    await tester.pumpAndSettle();
    expect(find.text('2 selected'), findsOneWidget);
    expect(find.byTooltip('Merge into one document'), findsOneWidget);

    await tester.tap(find.byTooltip('Cancel selection'));
    await tester.pumpAndSettle();
    expect(find.text('Documents'), findsOneWidget);
  });

  testWidgets('sort choice is remembered', (tester) async {
    auth.supported = false;
    await pumpApp(tester, documents: [summary('a', 'Lease')]);
    await tester.tap(find.byTooltip('Sort'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Name (A–Z)'));
    await tester.pumpAndSettle();
    final container = ProviderScope.containerOf(
      tester.element(find.text('Lease')),
    );
    expect(container.read(documentSortProvider), DocumentSort.name);
    expect(
      await container
          .read(settingsRepositoryProvider)
          .read(SettingKeys.documentSort),
      'name',
    );
  });
}
