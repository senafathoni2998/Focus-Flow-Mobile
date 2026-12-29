import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:focusflow_mobile/core/api_exception.dart';
import 'package:focusflow_mobile/core/constants.dart';
import 'package:focusflow_mobile/core/offline/queue_flusher.dart';
import 'package:focusflow_mobile/core/theme.dart';
import 'package:focusflow_mobile/features/tasks/tasks_drawer.dart';
import 'package:focusflow_mobile/models/saved_filter.dart';
import 'package:focusflow_mobile/models/task.dart';
import 'package:focusflow_mobile/models/task_list.dart';
import 'package:focusflow_mobile/providers/auth_provider.dart';
import 'package:focusflow_mobile/providers/filter_provider.dart';
import 'package:focusflow_mobile/providers/lists_provider.dart';
import 'package:focusflow_mobile/providers/saved_filters_provider.dart';
import 'package:focusflow_mobile/providers/tags_provider.dart';

/// From the drawer: one dialog for the name, colour and deleting of a list or tag.

class _Lists extends ListsController {
  _Lists(super.ref);
  final List<String> did = <String>[];
  ApiException? fails;

  @override
  Future<void> load() async => state = AsyncValue<List<TaskList>>.data(<TaskList>[
        TaskList(id: 'l1', name: 'Home', color: '#2563eb'),
        TaskList(id: 'local_2', name: 'New one'),
      ]);
  @override
  Future<void> update(String id, {String? name, String? color}) async {
    if (fails != null) throw fails!;
    did.add('update $id $name $color');
  }

  @override
  Future<SubmitOutcome> delete(String id) async {
    did.add('delete $id');
    return SubmitOutcome.sent;
  }
}

class _Tags extends TagsController {
  _Tags(super.ref);
  final List<String> did = <String>[];

  @override
  Future<void> load() async =>
      state = AsyncValue<List<Tag>>.data(<Tag>[Tag(id: 'g1', name: 'shop')]);
  @override
  Future<void> rename(String id, {String? name, String? color}) async =>
      did.add('rename $id $name $color');
  @override
  Future<void> delete(String id) async => did.add('delete $id');
}

class _Views extends SavedFiltersController {
  _Views(super.ref);
  @override
  Future<void> load() async => state = const AsyncValue<List<SavedFilter>>.data(<SavedFilter>[]);
}

class _Auth extends StateNotifier<AuthState> implements AuthController {
  _Auth() : super(const AuthState(status: AuthStatus.authenticated));
  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

void main() {
  late ProviderContainer app;
  _Lists lists() => app.read(listsControllerProvider.notifier) as _Lists;
  _Tags tags() => app.read(tagsControllerProvider.notifier) as _Tags;

  Future<void> show(WidgetTester tester) async {
    tester.view
      ..physicalSize = const Size(400, 2000)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(ProviderScope(
      overrides: <Override>[
        authControllerProvider.overrideWith((Ref ref) => _Auth()),
        listsControllerProvider.overrideWith((Ref ref) => _Lists(ref)),
        tagsControllerProvider.overrideWith((Ref ref) => _Tags(ref)),
        savedFiltersControllerProvider.overrideWith((Ref ref) => _Views(ref)),
        allTasksProvider.overrideWithValue(const <Task>[]),
      ],
      child: MaterialApp(theme: AppTheme.light(), home: const Scaffold(body: TasksDrawer())),
    ));
    await tester.pumpAndSettle();
    app = ProviderScope.containerOf(tester.element(find.byType(TasksDrawer)));
  }

  Future<void> hold(WidgetTester tester, String what) async {
    await tester.longPress(find.text(what));
    await tester.pumpAndSettle();
  }

  Future<void> tap(WidgetTester tester, Finder what) async {
    await tester.tap(what);
    await tester.pumpAndSettle();
  }

  Finder button(String label) => find.widgetWithText(TextButton, label);

  testWidgets('a list is renamed and recoloured', (WidgetTester tester) async {
    final SemanticsHandle semantics = tester.ensureSemantics();
    await show(tester);
    await hold(tester, 'Home');
    expect(find.text('Edit list'), findsOneWidget);
    for (final String colour in <String>[
      'Gray', 'Red', 'Orange', 'Amber', 'Green', 'Teal', 'Blue', 'Purple', 'Pink'
    ]) {
      expect(find.bySemanticsLabel(colour), findsOneWidget);
      expect(tester.getSize(find.byTooltip(colour)).width, greaterThanOrEqualTo(40));
    }
    await tester.enterText(find.byType(TextField), ' House ');
    await tap(tester, find.byTooltip('Red'));
    await tap(tester, find.widgetWithText(FilledButton, 'Save'));
    expect(lists().did, <String>['update l1 House #dc2626']);
    expect(find.text('Edit list'), findsNothing);
    semantics.dispose();
  });

  testWidgets('only what was changed is sent, from the edit icon too', (WidgetTester tester) async {
    await show(tester);
    await tap(tester, find.byTooltip('Edit list Home'));
    await tap(tester, find.widgetWithText(FilledButton, 'Save'));
    expect(lists().did, isEmpty);
    await tap(tester, find.byTooltip('Edit list Home'));
    await tap(tester, find.byTooltip('Green'));
    await tap(tester, find.widgetWithText(FilledButton, 'Save'));
    expect(lists().did, <String>['update l1 null #16a34a']);
  });

  testWidgets('a tag is edited the same way', (WidgetTester tester) async {
    await show(tester);
    await hold(tester, '#shop');
    expect(find.text('Edit tag'), findsOneWidget);
    await tester.enterText(find.byType(TextField), 'errands');
    await tap(tester, find.widgetWithText(FilledButton, 'Save'));
    expect(tags().did, <String>['rename g1 errands null']);
  });

  testWidgets('deleting still asks', (WidgetTester tester) async {
    await show(tester);
    for (final (String held, String what) in <(String, String)>[('#shop', 'tag'), ('Home', 'list')]) {
      await hold(tester, held);
      await tap(tester, button('Delete $what'));
      await tap(tester, button('Cancel'));
    }
    expect(<String>[...tags().did, ...lists().did], isEmpty);

    await hold(tester, '#shop');
    await tap(tester, button('Delete tag'));
    expect(tags().did, isEmpty);
    expect(find.text('Delete #shop? It will be removed from all tasks.'), findsOneWidget);
    await tap(tester, find.widgetWithText(FilledButton, 'Delete'));
    expect(tags().did, <String>['delete g1']);

    await hold(tester, 'Home');
    await tap(tester, button('Delete list'));
    await tap(tester, find.widgetWithText(FilledButton, 'Delete'));
    expect(lists().did, <String>['delete l1']);
  });

  testWidgets('without a connection it says so, and keeps what was typed',
      (WidgetTester tester) async {
    await show(tester);
    lists().fails = ApiException('Could not reach the server.');
    await hold(tester, 'Home');
    await tester.enterText(find.byType(TextField), 'House');
    await tap(tester, find.widgetWithText(FilledButton, 'Save'));
    expect(find.text('No connection, so nothing was changed.'), findsOneWidget);
    expect(find.widgetWithText(TextField, 'House'), findsOneWidget);

    lists().fails = ApiException('List not found', statusCode: 404, hadResponse: true);
    await tap(tester, find.widgetWithText(FilledButton, 'Save'));
    expect(find.text('List not found'), findsOneWidget);
  });

  testWidgets('a list that has not been sent can only be deleted', (WidgetTester tester) async {
    await show(tester);
    await hold(tester, 'New one');
    await tester.enterText(find.byType(TextField), 'Other');
    await tap(tester, find.widgetWithText(FilledButton, 'Save'));
    expect(find.text('This list has not been sent yet, so it cannot be changed.'), findsOneWidget);
    expect(lists().did, isEmpty);
  });

  testWidgets('a colour from the web is shown as it is', (WidgetTester tester) async {
    await show(tester);
    final Icon icon = tester.widget<Icon>(find.descendant(
        of: find.widgetWithText(ListTile, 'Home'), matching: find.byIcon(Icons.list_alt)));
    expect(icon.color, const Color(0xFF2563EB));
    expect(semanticColor('success'), const Color(0xFF10B981));
    expect(semanticColor('#zzz'), semanticColor(null));
  });
}
