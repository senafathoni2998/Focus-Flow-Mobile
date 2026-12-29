import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import '../core/l10n.dart';

/// Where the choice of language is kept: on the phone, not in the account. Signing
/// out clears the tokens, and leaves this.
class LanguageStore {
  const LanguageStore([this._storage = const FlutterSecureStorage()]);
  final FlutterSecureStorage _storage;

  static const String _key = 'language';

  Future<LanguageChoice?> read() async {
    try {
      final String? kept = await _storage.read(key: _key);
      return LanguageChoice.values.where((LanguageChoice c) => c.name == kept).firstOrNull;
    } catch (e) {
      debugPrint('[language] read failed: $e');
      return null;
    }
  }

  Future<void> write(LanguageChoice choice) async {
    try {
      await _storage.write(key: _key, value: choice.name);
    } catch (e) {
      debugPrint('[language] write failed: $e');
    }
  }
}

final languageStoreProvider = Provider<LanguageStore>((ref) => const LanguageStore());

class LanguageController extends StateNotifier<LanguageChoice> {
  LanguageController(this._store) : super(L10n.choice) {
    unawaited(_load());
  }

  final LanguageStore _store;
  bool _chosen = false;

  Future<void> _load() async {
    final LanguageChoice? kept = await _store.read();
    // Not over what has been chosen meanwhile.
    if (kept != null && mounted && !_chosen) _set(kept);
  }

  Future<void> choose(LanguageChoice choice) {
    _chosen = true;
    _set(choice);
    return _store.write(choice);
  }

  void _set(LanguageChoice choice) {
    L10n.choice = choice; // first: whoever hears of the change asks for the texts
    state = choice;
  }
}

final languageProvider = StateNotifierProvider<LanguageController, LanguageChoice>(
    (ref) => LanguageController(ref.watch(languageStoreProvider)));
