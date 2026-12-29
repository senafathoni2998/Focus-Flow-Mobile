import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// What the end of a focus session needs from the Android project. Each of these
/// fails without a word: the tests run without Android, and CI builds a debug APK.

void main() {
  final String manifest = File('android/app/src/main/AndroidManifest.xml').readAsStringSync();

  test('Android knows whom to wake when the time is up', () {
    expect(manifest,
        contains('com.dexterous.flutterlocalnotifications.ScheduledNotificationReceiver'));
  });

  test('and may be asked to do so on the second', () {
    expect(manifest, contains('android.permission.SCHEDULE_EXACT_ALARM'));
  });

  test('a release build keeps what the plugin reads the notification back with', () {
    final String rules = File('android/app/proguard-rules.pro').readAsStringSync();
    expect(rules, contains('-keepattributes Signature'));
    expect(rules, contains('extends com.google.gson.reflect.TypeToken'));
    expect(rules, contains('@com.google.gson.annotations.SerializedName <fields>;'));
  });

  // Android draws it, and knows neither the theme of the app nor its texts.
  group('the home-screen widget', () {
    test('asks to be drawn again when the day is over, and answers to it', () {
      final String provider =
          File('android/app/src/main/kotlin/com/focusflow/mobile/FocusFlowWidgetProvider.kt')
              .readAsStringSync();
      expect(provider, contains('AlarmManager.RTC, midnight'));
      expect(provider, contains('if (intent.action == NEW_DAY) refreshAll(context)'));
    });
  });
}
