# Flutter
-keep class io.flutter.** { *; }
-keep class io.flutter.plugins.** { *; }

# Flutter references Play Core for deferred components but we don't use it
-dontwarn com.google.android.play.core.**

# Keep our app code
-keep class com.remotetouchpad.app.** { *; }

# sensors_plus / wakelock_plus / shared_preferences
-keep class dev.fluttercommunity.plus.** { *; }
-keep class androidx.** { *; }

# Kotlin
-keep class kotlin.** { *; }
-dontwarn kotlin.**
