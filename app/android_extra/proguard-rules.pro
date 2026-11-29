# Не даём R8 вырезать JNI-классы Tesseract в release-сборке
-keep class com.googlecode.tesseract.android.** { *; }
-keep class com.googlecode.leptonica.android.** { *; }
-keep class **.flutter_tesseract_ocr.** { *; }
-keep class com.tundralabs.fluttertts.** { *; }
-dontwarn com.googlecode.**
# Локальный ИИ (LiteRT-LM / MediaPipe)
-keep class com.google.ai.edge.** { *; }
-keep class com.google.mediapipe.** { *; }
-keep class **.flutter_edge_ai** { *; }
-dontwarn com.google.ai.edge.**
-dontwarn com.google.mediapipe.**
