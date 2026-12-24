# Amazon's SDK answers through reflection and must not be obfuscated.
-dontwarn com.amazon.**
-keep class com.amazon.** { *; }
-keepattributes *Annotation*
