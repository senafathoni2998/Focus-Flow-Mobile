import '../core/api_client.dart';
import '../core/json.dart';
import '../models/task.dart';

class TagRepository {
  TagRepository(this._api);
  final ApiClient _api;

  Future<List<Tag>> list() async {
    final data = await _api.getJson('/tags');
    return asMapList(asMap(data)['tags']).map(Tag.fromJson).toList();
  }

  /// Replace what [list] falls back to when there is no signal.
  Future<void> saveCopy(List<Tag> rows) => _api.saveCopy('/tags', <String, dynamic>{
        'tags': rows.map((Tag t) => t.toJson()).toList(),
      });

  Future<Tag> update(String id, {String? name, String? color}) async {
    final data = await _api.patchJson('/tags/$id', body: {
      if (name != null) 'name': name,
      if (color != null) 'color': color,
    });
    return Tag.fromJson(asMap(asMap(data)['tag']));
  }

  Future<void> delete(String id) async {
    await _api.deleteJson('/tags/$id');
  }
}
