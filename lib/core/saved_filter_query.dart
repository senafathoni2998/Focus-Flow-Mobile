import '../providers/filter_provider.dart';
import 'horizons.dart';

/// Translate between the app's [TaskFilter] and the URL query string that a
/// saved view is stored as.
///
/// The stored form is the WEB's query string, because both clients read the same
/// rows, and the names in it are the web's too. It says more than this app can
/// filter by, so this is a lossy bridge and has to be explicit about it:
///
///  - `q` (search) is deliberately NOT saved. On the web it is part of the URL,
///    but a saved view that also pins a search term is almost never what someone
///    means by "save this view", and restoring it would silently hide tasks.
///  - The web's `status` / `priority` multi-selects, date range and second tag have
///    no mobile equivalent yet. They are preserved on round-trip only in the sense
///    that mobile does not rewrite a saved view it did not create — applying one
///    just ignores the keys it cannot honour, rather than pretending they were
///    applied.
///  - `list=inbox` is the web's own encoding for "no list", so it maps straight
///    onto the mobile sentinel of the same name.

/// Build the canonical query string for [filter], with its keys in the order the
/// web has them in (`SAVED_FILTER_KEYS`).
String encodeFilter(TaskFilter filter) => <String, String?>{
      'horizon': filter.horizon == 'all' ? null : filter.horizon,
      'sort': filter.sort == 'manual' ? null : filter.sort,
      'list': filter.listId,
      'tags': filter.tagId,
    }
        .entries
        .where((MapEntry<String, String?> e) => e.value != null)
        .map((MapEntry<String, String?> e) => '${e.key}=${Uri.encodeQueryComponent(e.value!)}')
        .join('&');

/// Apply a stored query on top of the CURRENT filter.
///
/// Keys the saved view does not mention are reset to their defaults, so applying
/// a view is idempotent — otherwise leftovers from the previous view would leak
/// in and the same saved view would show different tasks depending on what you
/// were looking at before.
TaskFilter decodeFilter(String query, {required TaskFilter base}) {
  final params = Uri.splitQueryString(query);
  // What this app called it until it took over the web's names.
  final horizon = params['horizon'] == 'next7' ? 'next7days' : params['horizon'];
  final sort = params['sort'];
  return base.copyWith(
    horizon: kHorizons.any((h) => h.key == horizon) ? horizon : 'all',
    listId: params['list'],
    tagId: params['tags']?.split(',').first,
    sort: kSortOptions.containsKey(sort) ? sort : 'manual',
    // Search is never stored, so applying a view always clears it.
    search: '',
  );
}

/// True when [filter] is exactly what [query] describes — used to highlight the
/// saved view you are currently looking at. One that asks for something this app
/// leaves out is not what you are looking at. `view` is only how the web shows it.
bool filterMatchesQuery(TaskFilter filter, String query) {
  final params = Uri.splitQueryString(query);
  return params.keys.every(const {'horizon', 'sort', 'list', 'tags', 'view'}.contains) &&
      !(params['tags'] ?? '').contains(',') &&
      encodeFilter(decodeFilter(query, base: filter)) == encodeFilter(filter);
}
