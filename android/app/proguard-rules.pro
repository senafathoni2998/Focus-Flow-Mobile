# Flutter's Gradle plugin adds this file to release builds by itself. Those are
# shrunk; the debug builds of CI and `flutter run` are not, so nothing here is
# missed until a release is out.

# flutter_local_notifications writes a scheduled notification down with Gson and
# reads it back when its time has come, but ships no rules for that. Without these
# the app crashes at the end of a focus session: "Missing type parameter".
# From the plugin's own example app (version 17.2.4).
-keepattributes Signature
-keepattributes *Annotation*
-dontwarn sun.misc.**
-keep class * extends com.google.gson.TypeAdapter
-keep class * implements com.google.gson.TypeAdapterFactory
-keep class * implements com.google.gson.JsonSerializer
-keep class * implements com.google.gson.JsonDeserializer
-keepclassmembers,allowobfuscation class * {
  @com.google.gson.annotations.SerializedName <fields>;
}
-keep,allowobfuscation,allowshrinking class com.google.gson.reflect.TypeToken
-keep,allowobfuscation,allowshrinking class * extends com.google.gson.reflect.TypeToken
