import '../core/api_client.dart';
import '../core/json.dart';
import '../models/dashboard.dart';

class AnalyticsRepository {
  AnalyticsRepository(this._api);
  final ApiClient _api;

  /// [today] is noted in the copy on disk, so that it is not taken for another day.
  Future<DashboardSummary> dashboard(String today) async {
    final String? askedBy = _api.cache?.scope;
    Map<String, dynamic> data = asMap(await _api.getJson('/analytics'));
    if (data['day'] == null) {
      data = <String, dynamic>{...data, 'day': today};
      if (_api.cache?.scope == askedBy) await _api.saveCopy('/analytics', data);
    }
    return DashboardSummary.fromJson(data);
  }
}
