import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// The version of the app that is installed, "1.1.0 (5)". Null when Android does not say.
final appVersionProvider = FutureProvider<String?>((Ref ref) async {
  try {
    return await const MethodChannel('focusflow/app').invokeMethod<String>('version');
  } on PlatformException {
    return null;
  } on MissingPluginException {
    return null;
  }
});
