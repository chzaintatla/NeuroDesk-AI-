# Camera QR scanning (mobile_scanner = CameraX + ML Kit) finds its parts by reflection; shrinking removed them and the
# scanner failed with "Attempt to invoke virtual method ... on a null object reference".
-keep class dev.steenbakker.mobile_scanner.** { *; }
-keep class com.google.mlkit.** { *; }
-keep class com.google.android.gms.internal.mlkit_vision_barcode.** { *; }
-keep class com.google.android.gms.internal.mlkit_vision_common.** { *; }
-keep class com.google.android.odml.** { *; }
-keep class androidx.camera.** { *; }
-dontwarn com.google.mlkit.**
