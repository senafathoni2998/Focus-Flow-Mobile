import 'dart:io';

import 'package:focusflow_mobile/background.dart';
import 'package:focusflow_mobile/core/l10n.dart';
import 'package:focusflow_mobile/core/offline/write_queue_store.dart';
import 'package:focusflow_mobile/core/response_cache.dart';
import 'package:focusflow_mobile/core/token_storage.dart';
import 'package:focusflow_mobile/providers/language_provider.dart';

import 'fake_server.dart';

/// What the check in the background finds on a phone whose app is closed: `u1` is signed
/// in to [server], and [App] kept its files in [disk].
Future<void> checkClosed(
  FakeServer server,
  Directory disk, {
  bool signedIn = true,
  LanguageChoice? language,
  DateTime Function() clock = DateTime.now,
}) =>
    checkReminders(
      storage: _Keys(server.base, signedIn: signedIn),
      queue: WriteQueueStore(directory: Directory('${disk.path}/write_queue')..createSync()),
      copies: ResponseCache(directory: Directory('${disk.path}/response_cache')..createSync()),
      language: _Language(language),
      clock: clock,
    );

class _Keys extends TokenStorage {
  _Keys(this.url, {required this.signedIn});
  final String url;
  final bool signedIn;
  @override
  Future<String?> getAccessToken() async => signedIn ? 'u1' : null;
  @override
  Future<String?> getRefreshToken() async => signedIn ? 'u1' : null;
  @override
  Future<String?> getUserId() async => signedIn ? 'u1' : null;
  @override
  Future<String?> getBaseUrl() async => url;

  // They are for the app to change, which can be there as well.
  @override
  Future<void> saveTokens({required String access, required String refresh}) => throw StateError('saved');
  @override
  Future<void> clearTokens() => throw StateError('cleared');
}

class _Language extends LanguageStore {
  const _Language(this.choice);
  final LanguageChoice? choice;
  @override
  Future<LanguageChoice?> read() async => choice;
}
