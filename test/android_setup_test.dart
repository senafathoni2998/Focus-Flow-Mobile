import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:focusflow_mobile/core/theme.dart';

/// What reminders and the end of a focus session need from the Android project. Each of these
/// fails without a word: the tests run without Android, and CI builds a debug APK.

String _kotlin(String file) =>
    File('android/app/src/main/kotlin/com/focusflow/mobile/$file').readAsStringSync();

void main() {
  final String manifest = File('android/app/src/main/AndroidManifest.xml').readAsStringSync();

  test('Android knows whom to wake when the time is up', () {
    expect(manifest,
        contains('com.dexterous.flutterlocalnotifications.ScheduledNotificationReceiver'));
  });

  test('and may be asked to do so on the second', () {
    expect(manifest, contains('android.permission.SCHEDULE_EXACT_ALARM'));
  });

  test('what is still to ring is set again after a restart', () {
    // Android forgets every alarm then. The plugin knows them, if it is told.
    expect(manifest, contains('android.permission.RECEIVE_BOOT_COMPLETED'));
    final String? told = RegExp(
            r'<receiver[^>]*flutterlocalnotifications\.ScheduledNotificationBootReceiver"[^>]*[^/]>(.*?)</receiver>',
            dotAll: true)
        .firstMatch(manifest)?[1];
    expect(told, isNotNull);
    expect(told, contains('android.intent.action.BOOT_COMPLETED'));
  });

  test('the closed app asks which reminders are to come', () {
    final String? job = RegExp(r'<service[^>]*RefreshJob"[^>]*/>').firstMatch(manifest)?[0];
    expect(job, contains('android.permission.BIND_JOB_SERVICE'));
    expect(manifest, contains('android.permission.ACCESS_NETWORK_STATE'), reason: 'or Android refuses it');
    // By name, and nothing checks that until it runs on a phone.
    final String kotlin = _kotlin('RefreshJob.kt'), dart = File('lib/background.dart').readAsStringSync();
    expect(kotlin, contains('"package:focusflow_mobile/background.dart"'));
    expect(kotlin, contains('"refreshReminders"'));
    expect(dart, contains("@pragma('vm:entry-point')\nFuture<void> refreshReminders()"));
  });

  test('a release build keeps what the plugin reads the notification back with', () {
    final String rules = File('android/app/proguard-rules.pro').readAsStringSync();
    expect(rules, contains('-keepattributes Signature'));
    expect(rules, contains('extends com.google.gson.reflect.TypeToken'));
    expect(rules, contains('@com.google.gson.annotations.SerializedName <fields>;'));
  });

  test('Android answers everything that is asked over a channel', () {
    final String kotlin = _kotlin('MainActivity.kt') + _kotlin('RefreshJob.kt');
    final RegExp channel = RegExp(r"MethodChannel\('([^']+)'\)");
    final RegExp call = RegExp(r"invokeMethod(?:<[^>]*>)?\(\s*'([^']+)'");
    int channels = 0;
    for (final File file in Directory('lib').listSync(recursive: true).whereType<File>()) {
      if (!file.path.endsWith('.dart')) continue;
      final String dart = file.readAsStringSync();
      for (final RegExpMatch m in <RegExpMatch>[...channel.allMatches(dart), ...call.allMatches(dart)]) {
        expect(kotlin, contains('"${m[1]}"'), reason: file.path);
      }
      channels += channel.allMatches(dart).length;
    }
    expect(channels, 5); // or the pattern has gone blind
  });

  // Android draws it, and knows neither the theme of the app nor its texts.
  group('the home-screen widget', () {
    String res(String path) => File('android/app/src/main/res/$path').readAsStringSync();
    Map<String, String> named(String path, String kind) => <String, String>{
          for (final RegExpMatch m
              in RegExp('<$kind name="([^"]+)"[^>]*>([^<]*)<').allMatches(res(path)))
            m[1]!: m[2]!,
        };

    for (final (String folder, ThemeData theme) in <(String, ThemeData)>[
      ('values', AppTheme.light()),
      ('values-night', AppTheme.dark()),
    ]) {
      test('has the colours of the app: $folder', () {
        String hex(Color c) =>
            '#${(c.toARGB32() & 0xffffff).toRadixString(16).padLeft(6, '0').toUpperCase()}';
        expect(named('$folder/widget.xml', 'color'), <String, String>{
          'widget_card': hex(theme.colorScheme.surfaceContainerLow),
          'widget_text': hex(theme.colorScheme.onSurface),
          'widget_muted': hex(theme.colorScheme.onSurfaceVariant),
        });
      });
    }

    test('has no others, which would stay as they are in the dark', () {
      for (final String path in <String>[
        'layout/focusflow_widget.xml',
        'layout/focusflow_widget_preview.xml',
        'drawable/widget_background.xml',
      ]) {
        expect(res(path), isNot(contains('"#')), reason: path);
      }
    });

    test('asks to be drawn again when the day is over, and answers to it', () {
      final String provider =
          File('android/app/src/main/kotlin/com/focusflow/mobile/FocusFlowWidgetProvider.kt')
              .readAsStringSync();
      expect(provider, contains('AlarmManager.RTC, midnight'));
      expect(provider, contains('if (intent.action == NEW_DAY) refreshAll(context)'));
    });

    test('says everything in Indonesian as well', () {
      expect(named('values-in/strings.xml', 'string').keys,
          named('values/strings.xml', 'string').keys);
    });

    test('shows what it is for where one chooses it', () {
      expect(res('xml/focusflow_widget_info.xml'), contains('@layout/focusflow_widget_preview"'));
      expect('@string/widget_sample'.allMatches(res('layout/focusflow_widget_preview.xml')),
          hasLength(4));
    });
  });
}
