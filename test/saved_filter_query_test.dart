import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:focusflow_mobile/core/saved_filter_query.dart';
import 'package:focusflow_mobile/models/task.dart';
import 'package:focusflow_mobile/providers/filter_provider.dart';
import 'package:focusflow_mobile/providers/today_provider.dart';

/// A saved view is stored as the WEB's canonical query string, because both
/// clients read the same rows. This bridge is lossy on purpose, and these tests
/// pin which losses are intended — an undocumented one would silently change
/// which tasks a saved view shows.
void main() {
  TaskFilter read(String query, {TaskFilter base = const TaskFilter()}) =>
      decodeFilter(query, base: base);

  group('encodeFilter', () {
    test('a default filter encodes to nothing at all', () {
      expect(encodeFilter(const TaskFilter()), '');
    });

    test('omits the search term', () {
      // A view that also pins a search would silently hide tasks when applied.
      expect(encodeFilter(const TaskFilter(search: 'report')), '');
    });

    test('says what the web would have, for the same view', () {
      expect(
        encodeFilter(const TaskFilter(horizon: 'next7days', listId: 'l1', tagId: 'g1', sort: 'due')),
        'horizon=next7days&sort=due&list=l1&tags=g1',
      );
    });

    test('encodes values that need escaping', () {
      expect(encodeFilter(const TaskFilter(listId: 'a b&c')), 'list=a+b%26c');
    });
  });

  group('decodeFilter', () {
    test('round-trips everything it claims to store', () {
      const original = TaskFilter(horizon: 'next7days', listId: 'l1', tagId: 'g1', sort: 'due');
      final restored = read(encodeFilter(original));

      expect(restored.horizon, 'next7days');
      expect(restored.listId, 'l1');
      expect(restored.tagId, 'g1');
      expect(restored.sort, 'due');
    });

    test('is idempotent: keys the view omits are reset, not inherited', () {
      // Applying a view while looking at another one must not leak the previous
      // list/tag through, or the same saved view shows different tasks depending
      // on where you came from.
      const current = TaskFilter(horizon: 'today', listId: 'old', tagId: 'oldtag', sort: 'due');
      final restored = read('horizon=thisMonth', base: current);

      expect(restored.horizon, 'thisMonth');
      expect(restored.listId, isNull);
      expect(restored.tagId, isNull);
      expect(restored.sort, 'manual');
    });

    test('always clears the search term', () {
      const current = TaskFilter(search: 'leftover');
      expect(read('horizon=today', base: current).search, '');
    });

    test('ignores web-only keys rather than pretending they were applied', () {
      expect(read('horizon=today&status=todo,in-progress&priority=high').horizon, 'today');
    });

    test('falls back to defaults for what it does not know, as the web does', () {
      expect(read('sort=bogus').sort, 'manual');
      expect(read('horizon=custom&from=2027-01-01&to=2027-01-31').horizon, 'all');
    });

    test('takes the first tag when the web stored several', () {
      expect(read('tags=a,b,c').tagId, 'a');
    });

    test('knows the name that older versions of this app gave the next 7 days', () {
      expect(read('horizon=next7').horizon, 'next7days');
    });
  });

  group('filterMatchesQuery', () {
    test('recognises the view you are currently looking at, whoever saved it', () {
      const f = TaskFilter(horizon: 'next7days', listId: 'l1', sort: 'due');
      expect(filterMatchesQuery(f, encodeFilter(f)), isTrue);
      expect(filterMatchesQuery(f, 'horizon=next7days&sort=due&view=calendar&list=l1'), isTrue);
      expect(filterMatchesQuery(f, 'horizon=next7&sort=due&list=l1'), isTrue);
    });

    test('a differing search does not break the match, since it is not stored', () {
      const typing = TaskFilter(horizon: 'thisMonth', search: 'abc');
      expect(filterMatchesQuery(typing, 'horizon=thisMonth'), isTrue);
    });

    test('a different horizon does not match', () {
      expect(filterMatchesQuery(const TaskFilter(horizon: 'today'), 'horizon=thisMonth'), isFalse);
    });

    test('nor does a view with something in it that is not applied here', () {
      for (final String more in <String>['priority=high', 'status=todo', 'q=report', 'tags=a,b']) {
        final String query = 'horizon=today&$more';
        expect(filterMatchesQuery(read(query), query), isFalse, reason: query);
      }
    });
  });

  test('a view saved on the web shows the same tasks here, in the same order', () {
    Task task(String title, String? due, String priority, int order) => Task.fromJson(<String, dynamic>{
          'id': title,
          'title': title,
          'dueDate': due,
          'priority': priority,
          'order': order,
        });
    final ProviderContainer app = ProviderContainer(overrides: <Override>[
      todayProvider.overrideWithValue(DateTime(2026, 12, 28)),
      allTasksProvider.overrideWithValue(<Task>[
        task('Someday', null, 'none', 1),
        task('Next month', '2027-01-20', 'high', 2),
        task('Sunday', '2027-01-03', 'low', 3),
        task('Tomorrow', '2026-12-29', 'medium', 4),
      ]),
    ]);
    addTearDown(app.dispose);
    List<String> shown(String query) {
      app.read(taskFilterProvider.notifier).state = read(query);
      return app.read(visibleTasksProvider).map((Task t) => t.title).toList();
    }

    expect(shown('horizon=next7days'), <String>['Sunday', 'Tomorrow']);
    expect(shown('horizon=next7days&sort=due'), <String>['Tomorrow', 'Sunday']);
    expect(shown('sort=due'), <String>['Tomorrow', 'Sunday', 'Next month', 'Someday']);
    expect(shown('sort=priority'), <String>['Next month', 'Tomorrow', 'Sunday', 'Someday']);
    expect(shown('sort=title'), <String>['Next month', 'Someday', 'Sunday', 'Tomorrow']);
    expect(shown(''), <String>['Someday', 'Next month', 'Sunday', 'Tomorrow']);
  });
}
