#!/bin/sh
set -eu
cd "$(dirname "$0")/../.."
d=$(mktemp -d "${TMPDIR:-/tmp}/media-kit.XXXXXX")
trap 'rm -rf "$d"' EXIT
if [ -n "${JAVA_HOME:-}" ]; then
  PATH="$JAVA_HOME/bin:$PATH"
elif [ -x "/Applications/Android Studio.app/Contents/jbr/Contents/Home/bin/javac" ]; then
  PATH="/Applications/Android Studio.app/Contents/jbr/Contents/Home/bin:$PATH"
fi
src=android/src/main/java/com/alexmercerind/media_kit_video
mkdir -p "$d"/android/util "$d"/android/view "$d"/io/flutter/view "$d"/com/alexmercerind/mediakitandroidhelper
cat > "$d/android/util/Log.java" <<'JAVA'
package android.util;
public class Log {
    public static void i(String tag,String message) {}
    public static void e(String tag,String message,Throwable cause) {
        throw new AssertionError(message, cause);
    }
}
JAVA
cat > "$d/android/view/Surface.java" <<'JAVA'
package android.view;
public class Surface {}
JAVA
cat > "$d/io/flutter/view/TextureRegistry.java" <<'JAVA'
package io.flutter.view;
import android.view.Surface;
public interface TextureRegistry {
    SurfaceProducer createSurfaceProducer();
    interface SurfaceProducer {
        interface Callback {void onSurfaceAvailable(); void onSurfaceCleanup();}
        void setCallback(Callback callback);
        void setSize(int width,int height);
        int getWidth();
        int getHeight();
        Surface getSurface();
        long id();
        void release();
    }
}
JAVA
cat > "$d/com/alexmercerind/mediakitandroidhelper/MediaKitAndroidHelper.java" <<'JAVA'
package com.alexmercerind.mediakitandroidhelper;
import java.util.ArrayList;
public class MediaKitAndroidHelper {
    public static final ArrayList<Long> deleted = new ArrayList<>();
    public static long next;
    public static long newGlobalObjectRef(Object obj) { return next++; }
    public static void deleteGlobalObjectRef(long ref) { deleted.add(ref); }
}
JAVA
javac -d "$d" -sourcepath "$d" "$d"/com/alexmercerind/mediakitandroidhelper/MediaKitAndroidHelper.java "$src"/VideoOutput*.java "$src"/TextureUpdateCallback.java test/android/VideoOutputTest.java
java -cp "$d" com.alexmercerind.media_kit_video.VideoOutputTest
sh test/android/screen.sh "$d" "$src"
