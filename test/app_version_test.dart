import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:focusflow_mobile/core/app_version.dart';

/// Settings said "v1.0.0" whatever was installed.
void main() {
  const MethodChannel android = MethodChannel('focusflow/app');

  Future<String?> ask(Future<Object?> Function(MethodCall)? answer) {
    TestWidgetsFlutterBinding.ensureInitialized()
        .defaultBinaryMessenger
        .setMockMethodCallHandler(android, answer);
    final ProviderContainer app = ProviderContainer();
    addTearDown(app.dispose);
    return app.read(appVersionProvider.future);
  }

  test('is what Android says of the app that is installed', () async {
    expect(await ask((MethodCall call) async => call.method == 'version' ? '1.1.0 (5)' : null),
        '1.1.0 (5)');
  });

  test('is left out when it cannot be asked', () async {
    expect(await ask(null), isNull);
    expect(await ask((_) async => throw PlatformException(code: 'gone')), isNull);
  });
}
