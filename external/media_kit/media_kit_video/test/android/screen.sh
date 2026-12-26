#!/bin/sh
set -eu
d=$1
src=$2
flutter=$d/io/flutter/embedding/engine/plugins
common=$d/io/flutter/plugin/common
mkdir -p "$d/android/app" "$d/androidx/annotation" "$flutter/activity" "$common"
mkdir -p "$d/android/os"
cat > "$d/android/os/Looper.java" <<'JAVA'
package android.os;
public class Looper {
    public static Looper getMainLooper() { return new Looper(); }
}
JAVA
cat > "$d/android/os/Handler.java" <<'JAVA'
package android.os;
import java.util.ArrayList;
public class Handler {
    public static final ArrayList<Handler> pending = new ArrayList<>();
    private Runnable task;
    public Handler(Looper looper) {}
    public boolean post(Runnable task) { this.task = task; pending.add(this); return true; }
    public void removeCallbacksAndMessages(Object token) { pending.removeIf(h -> h == this); }
    public static void drain() { while (!pending.isEmpty()) pending.remove(0).task.run(); }
}
JAVA
cat > "$d/androidx/annotation/NonNull.java" <<'JAVA'
package androidx.annotation;
public @interface NonNull {}
JAVA
cat > "$d/android/view/ViewParent.java" <<'JAVA'
package android.view;
public interface ViewParent {}
JAVA
cat > "$d/android/view/View.java" <<'JAVA'
package android.view;
public class View {
    public static final int IMPORTANT_FOR_ACCESSIBILITY_NO = 2;
    public ViewGroup parent;
    public boolean keepScreenOn;
    public int accessibility;
    public View(android.app.Activity activity) {}
    public void setKeepScreenOn(boolean value) { keepScreenOn = value; }
    public void setImportantForAccessibility(int value) { accessibility = value; }
    public ViewParent getParent() { return parent; }
}
JAVA
cat > "$d/android/view/ViewGroup.java" <<'JAVA'
package android.view;
import java.util.ArrayList;
public class ViewGroup implements ViewParent {
    public final ArrayList<View> children = new ArrayList<>();
    public static final class LayoutParams {
        public final int width, height;
        public LayoutParams(int w, int h) { width = w; height = h; }
    }
    public void removeView(View view) {
        if (!children.remove(view)) throw new AssertionError("double removal");
        view.parent = null;
    }
}
JAVA
cat > "$d/android/app/Activity.java" <<'JAVA'
package android.app;
import android.view.View;
import android.view.ViewGroup;
public class Activity {
    public final ViewGroup content = new ViewGroup();
    public void setContentView() {
        while (!content.children.isEmpty()) content.removeView(content.children.get(0));
    }
    public void addContentView(View view, ViewGroup.LayoutParams size) {
        if (size.width != 0 || size.height != 0) throw new AssertionError("visible view");
        view.parent = content;
        content.children.add(view);
    }
}
JAVA
cat > "$flutter/FlutterPlugin.java" <<'JAVA'
package io.flutter.embedding.engine.plugins;
import io.flutter.view.TextureRegistry;
public interface FlutterPlugin {
    interface FlutterPluginBinding {
        default Object getBinaryMessenger() { return null; }
        TextureRegistry getTextureRegistry();
    }
    void onAttachedToEngine(FlutterPluginBinding binding);
    void onDetachedFromEngine(FlutterPluginBinding binding);
}
JAVA
cat > "$flutter/activity/ActivityPluginBinding.java" <<'JAVA'
package io.flutter.embedding.engine.plugins.activity;
public interface ActivityPluginBinding { android.app.Activity getActivity(); }
JAVA
cat > "$flutter/activity/ActivityAware.java" <<'JAVA'
package io.flutter.embedding.engine.plugins.activity;
public interface ActivityAware {
    void onAttachedToActivity(ActivityPluginBinding binding);
    void onDetachedFromActivityForConfigChanges();
    void onReattachedToActivityForConfigChanges(ActivityPluginBinding binding);
    void onDetachedFromActivity();
}
JAVA
cat > "$common/MethodCall.java" <<'JAVA'
package io.flutter.plugin.common;
public class MethodCall {
    public final String method;
    public final Object arguments;
    public MethodCall(String method, Object args) { this.method = method; arguments = args; }
    @SuppressWarnings("unchecked")
    public <T> T argument(String name) { return (T)((java.util.Map<?,?>)arguments).get(name); }
}
JAVA
cat > "$common/MethodChannel.java" <<'JAVA'
package io.flutter.plugin.common;
public class MethodChannel {
    public interface Result {
        void success(Object value);
        void error(String code,String message,Object details);
        void notImplemented();
    }
    public interface MethodCallHandler { void onMethodCall(MethodCall call, Result result); }
    public MethodChannel(Object messenger, String name) {}
    public void setMethodCallHandler(MethodCallHandler handler) {}
    public void invokeMethod(String method,Object data,Result callback) {}
}
JAVA
javac -cp "$d" -d "$d" -sourcepath "$d" "$src"/MediaKitVideoPlugin.java test/android/ScreenWakeTest.java
java -cp "$d" com.alexmercerind.media_kit_video.ScreenWakeTest
