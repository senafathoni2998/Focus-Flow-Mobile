import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:focusflow_mobile/core/offline/queue_flusher.dart';
import 'package:focusflow_mobile/features/tasks/task_editor_screen.dart';
import 'package:focusflow_mobile/models/task.dart';
import 'package:focusflow_mobile/providers/filter_provider.dart';
import 'package:focusflow_mobile/providers/tags_provider.dart';
import 'package:focusflow_mobile/providers/tasks_provider.dart';

/// Save takes what is on the screen — including a tag that was typed but never
/// confirmed with the plus button, which used to vanish without a word.

class _RecordingTasks extends TasksController {
  _RecordingTasks(super.ref, this.saved);
  final List<Map<String, dynamic>> saved;

  @override
  Future<void> load() async {}

  @override
  Future<SubmitOutcome> create(Map<String, dynamic> body) async {
    saved.add(body);
    return SubmitOutcome.sent;
  }

  @override
  Future<SubmitOutcome> update(String id, Map<String, dynamic> body, {DateTime? basedOn}) async {
    saved.add(<String, dynamic>{...body, 'basedOn': basedOn});
    return SubmitOutcome.sent;
  }
}

class _NoTags extends TagsController {
  _NoTags(super.ref);
  @override
  Future<void> load() async {}
}

void main() {
  late List<Map<String, dynamic>> saved;

  Future<void> open(WidgetTester tester, {Task? task}) async {
    saved = <Map<String, dynamic>>[];
    // Tall enough for the whole form: it is a lazy list, and a field that is off
    // screen does not exist yet.
    tester.view.physicalSize = const Size(800, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(ProviderScope(
      overrides: <Override>[
        tasksControllerProvider.overrideWith((Ref ref) => _RecordingTasks(ref, saved)),
        tagsControllerProvider.overrideWith((Ref ref) => _NoTags(ref)),
        allListsProvider.overrideWithValue(const []),
        allGoalsProvider.overrideWithValue(const []),
      ],
      child: MaterialApp(
        home: Builder(
          builder: (BuildContext context) => TextButton(
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute<void>(builder: (_) => TaskEditorScreen(task: task)),
            ),
            child: const Text('open'),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
  }

  Finder field(String hint) => find.widgetWithText(TextField, hint);

  testWidgets('a new task keeps a tag left in the input', (WidgetTester tester) async {
    await open(tester);
    await tester.enterText(field('Title'), 'Buy milk');
    await tester.enterText(field('Add a tag'), 'errands');
    await tester.tap(find.text('Create task'));
    await tester.pumpAndSettle();

    expect(saved.single['tags'], <String>['errands']);
  });

  testWidgets('an edited task keeps it too, next to the tags it had', (WidgetTester tester) async {
    await open(
      tester,
      task: Task.fromJson(<String, dynamic>{
        'id': 't1',
        'title': 'Buy milk',
        'tags': <Map<String, dynamic>>[
          <String, dynamic>{'id': 'tag1', 'name': 'errands'},
        ],
      }),
    );
    await tester.enterText(field('Add a tag'), 'urgent');
    await tester.tap(find.text('Save changes'));
    await tester.pumpAndSettle();

    expect(saved.single['tags'], <String>['errands', 'urgent']);
  });

  testWidgets('an edit says which version it was made on', (WidgetTester tester) async {
    await open(
      tester,
      task: Task.fromJson(<String, dynamic>{
        'id': 't1',
        'title': 'Buy milk',
        'updatedAt': '2026-12-27T09:00:00.000Z',
      }),
    );
    await tester.tap(find.text('Save changes'));
    await tester.pumpAndSettle();

    expect((saved.single['basedOn'] as DateTime).toUtc(), DateTime.utc(2026, 12, 27, 9));
  });
}
