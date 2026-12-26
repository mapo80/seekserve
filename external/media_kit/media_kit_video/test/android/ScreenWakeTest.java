package com.alexmercerind.media_kit_video;

import android.app.Activity;
import android.os.Handler;
import android.view.View;
import android.view.ViewGroup;
import io.flutter.embedding.engine.plugins.FlutterPlugin.FlutterPluginBinding;
import io.flutter.embedding.engine.plugins.activity.ActivityAware;
import io.flutter.plugin.common.MethodCall;
import io.flutter.plugin.common.MethodChannel.Result;

public final class ScreenWakeTest {
    private static void check(boolean value, String test) {
        if (!value) throw new AssertionError(test);
        System.out.println("PASS " + test);
    }

    private static final class Reply implements Result {
        int successes, errors;
        public void success(Object value) { successes++; }
        public void error(String code, String message, Object details) { errors++; }
        public void notImplemented() { throw new AssertionError("screen method missing"); }
    }

    private static void request(MediaKitVideoPlugin plugin, Object value) {
        Reply reply = new Reply();
        plugin.onMethodCall(new MethodCall("VideoOutputManager.SetKeepScreenOn", value), reply);
        if (reply.successes + reply.errors != 1 || (reply.successes == 1) != (value instanceof Boolean))
            throw new AssertionError("invalid method result");
    }

    public static void main(String[] args) {
        FlutterPluginBinding binding = () -> () -> new VideoOutputTest.Producer();
        MediaKitVideoPlugin a = new MediaKitVideoPlugin(), b = new MediaKitVideoPlugin();
        a.onAttachedToEngine(binding);
        b.onAttachedToEngine(binding);
        check(a instanceof ActivityAware, "activity lifecycle registered");
        ActivityAware first = (ActivityAware) a, second = (ActivityAware) b;
        Activity host = new Activity(), rotated = new Activity();
        View own = new View(host);
        own.setKeepScreenOn(true);
        host.addContentView(own, new ViewGroup.LayoutParams(0, 0));
        request(a, true);
        first.onAttachedToActivity(() -> host);
        first.onAttachedToActivity(() -> host);
        request(a, true);
        request(a, null);
        Handler.drain();
        check(host.content.children.size() == 2, "one marker after delayed and repeated attach");
        View marker = host.content.children.get(1);
        check(marker.keepScreenOn && marker.accessibility == View.IMPORTANT_FOR_ACCESSIBILITY_NO,
              "marker keeps the screen on without an accessibility target");
        second.onAttachedToActivity(() -> host);
        request(b, true);
        check(host.content.children.size() == 3, "two engines share the host without sharing ownership");
        first.onDetachedFromActivityForConfigChanges();
        check(!marker.keepScreenOn && marker.parent == null && host.content.children.size() == 2,
              "rotation releases only the departing engine");
        first.onReattachedToActivityForConfigChanges(() -> rotated);
        // FlutterActivity installs its content after ActivityAware.onAttached.
        rotated.setContentView();
        Handler.drain();
        check(rotated.content.children.size() == 1,
              "rotation restores the active request after Flutter installs its content");
        request(a, false);
        request(a, false);
        check(rotated.content.children.isEmpty(), "pause is idempotent");
        first.onDetachedFromActivity();
        request(a, true);
        request(a, false);
        first.onAttachedToActivity(() -> host);
        check(host.content.children.size() == 2, "cancel while detached does not reactivate");
        request(a, true);
        a.onDetachedFromEngine(binding);
        first.onDetachedFromActivity();
        second.onDetachedFromActivity();
        b.onDetachedFromEngine(binding);
        check(host.content.children.size() == 1 && own.keepScreenOn && own.parent == host.content,
              "both teardown orders preserve the host view");
        a.onAttachedToEngine(binding);
        first.onAttachedToActivity(() -> rotated);
        Handler.drain();
        check(rotated.content.children.isEmpty(), "engine re-registration starts idle");
        first.onDetachedFromActivity();
        request(a, true);
        first.onAttachedToActivity(() -> rotated);
        first.onDetachedFromActivity();
        check(Handler.pending.isEmpty() && rotated.content.children.isEmpty(),
              "detach cancels the queued attachment");
        a.onDetachedFromEngine(binding);
    }
}
