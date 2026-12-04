# FairLedger ProGuard / R8 Release Keep Rules

-keepattributes *Annotation*
-keepattributes Signature,InnerClasses,EnclosingMethod

# App classes & Widget receiver
-keep class dev.fairledger.fairledger.** { *; }

# Google ML Kit (Receipt OCR & QR scanner) + Play Services Auth
-keep class com.google.mlkit.** { *; }
-keep class com.google.android.gms.** { *; }
-dontwarn com.google.mlkit.**
-dontwarn com.google.android.gms.**
-dontwarn com.google.errorprone.annotations.**

# flutter_local_notifications (Gson type adapters & notification payloads)
-keep class com.dexterous.flutterlocalnotifications.** { *; }
-keepclassmembers class * {
    @com.google.gson.annotations.SerializedName <fields>;
}

# WorkManager & HomeWidget
-keep class androidx.work.** { *; }
-keep class es.antonborri.home_widget.** { *; }

# Suppress optional reflection warnings from third-party libraries
-dontwarn javax.annotation.**
-dontwarn org.slf4j.**
-dontwarn org.conscrypt.**
-dontwarn org.bouncycastle.**
-dontwarn org.openjsse.**
