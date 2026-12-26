/**
 * This file is a part of media_kit (https://github.com/media-kit/media-kit).
 * <p>
 * Copyright © 2021 & onwards, Hitesh Kumar Saini <saini123hitesh@gmail.com>.
 * All rights reserved.
 * Use of this source code is governed by MIT license that can be found in the LICENSE file.
 */
package com.alexmercerind.media_kit_video;

import android.app.Activity;
import android.os.Handler;
import android.os.Looper;
import android.view.View;
import android.view.ViewGroup;
import android.view.ViewParent;
import androidx.annotation.NonNull;

import java.util.HashMap;

import io.flutter.embedding.engine.plugins.FlutterPlugin;
import io.flutter.embedding.engine.plugins.activity.ActivityAware;
import io.flutter.embedding.engine.plugins.activity.ActivityPluginBinding;
import io.flutter.plugin.common.MethodCall;
import io.flutter.plugin.common.MethodChannel;
import io.flutter.plugin.common.MethodChannel.MethodCallHandler;
import io.flutter.plugin.common.MethodChannel.Result;

/**
 * MediaKitVideoPlugin
 */
public class MediaKitVideoPlugin implements FlutterPlugin, MethodCallHandler, ActivityAware {
    private MethodChannel channel;
    private VideoOutputManager videoOutputManager;
    private Activity activity;
    private View wakeView;
    private boolean keepScreenOn;
    private Handler pendingRestore;

    // A view contributes its own request to the window. Removing this view
    // leaves other players and the host's window flags alone.
    private void updateScreen() {
        if (activity != null && keepScreenOn) {
            if (wakeView != null && wakeView.getParent() != null) return;
            final View marker = new View(activity);
            marker.setImportantForAccessibility(View.IMPORTANT_FOR_ACCESSIBILITY_NO);
            marker.setKeepScreenOn(true);
            activity.addContentView(marker, new ViewGroup.LayoutParams(0, 0));
            wakeView = marker;
        } else if (wakeView != null) {
            wakeView.setKeepScreenOn(false);
            final ViewParent parent = wakeView.getParent();
            if (parent instanceof ViewGroup) ((ViewGroup) parent).removeView(wakeView);
            wakeView = null;
        }
    }

    @Override public void onAttachedToActivity(@NonNull ActivityPluginBinding binding) {
        if (activity == binding.getActivity()) return;
        onDetachedFromActivity();
        activity = binding.getActivity();
        if (keepScreenOn) {
            // FlutterActivity installs its content after ActivityAware.onAttached.
            // A marker added synchronously here would be removed on rotation.
            pendingRestore = new Handler(Looper.getMainLooper());
            pendingRestore.post(() -> {
                pendingRestore = null;
                updateScreen();
            });
        }
    }

    @Override public void onDetachedFromActivity() {
        if (pendingRestore != null) {
            pendingRestore.removeCallbacksAndMessages(null);
            pendingRestore = null;
        }
        activity = null;
        updateScreen();
    }

    @Override public void onDetachedFromActivityForConfigChanges() {
        onDetachedFromActivity();
    }

    @Override public void onReattachedToActivityForConfigChanges(@NonNull ActivityPluginBinding binding) {
        onAttachedToActivity(binding);
    }

    @Override
    public void onAttachedToEngine(@NonNull FlutterPluginBinding flutterPluginBinding) {
        channel = new MethodChannel(flutterPluginBinding.getBinaryMessenger(), "com.alexmercerind/media_kit_video");
        channel.setMethodCallHandler(this);

        videoOutputManager = new VideoOutputManager(flutterPluginBinding.getTextureRegistry());

    }

    @Override
    public void onMethodCall(@NonNull MethodCall call, @NonNull Result result) {
        switch (call.method) {
            case "VideoOutputManager.SetKeepScreenOn": {
                if (!(call.arguments instanceof Boolean)) {
                    result.error("invalid-arguments", "Expected a boolean", null);
                    break;
                }
                keepScreenOn = (Boolean) call.arguments;
                updateScreen();
                result.success(null);
                break;
            }
            case "VideoOutputManager.Create": {
                final long handle = Long.parseLong(call.argument("handle"));
                videoOutputManager.create(handle, (id, wid, width, height, onDetached) -> channel.invokeMethod("VideoOutput.Resize", new HashMap<String, Object>() {{
                    put("handle", handle);
                    put("id", id);
                    put("wid", wid);
                    put("rect", new HashMap<String, Object>() {{
                        put("left", 0);
                        put("top", 0);
                        put("width", width);
                        put("height", height);
                    }});
                }}, new Result() {
                    @Override public void success(Object value) {
                        if (Boolean.TRUE.equals(value)) onDetached.run();
                    }
                    // Without a confirmed detach the reference stays alive
                    // until native player destruction.
                    @Override public void error(String code, String message, Object details) {}
                    @Override public void notImplemented() {}
                }));
                result.success(null);
                break;
            }
            case "VideoOutputManager.SetSurfaceSize": {
                final long handle = Long.parseLong(call.argument("handle"));
                final int width = Integer.parseInt(call.argument("width"));
                final int height = Integer.parseInt(call.argument("height"));
                videoOutputManager.setSurfaceSize(handle, width, height);
                result.success(null);
                break;
            }
            case "VideoOutputManager.Dispose": {
                final long handle = Long.parseLong(call.argument("handle"));
                videoOutputManager.dispose(handle);
                result.success(null);
                break;
            }
            default: {
                result.notImplemented();
                break;
            }
        }
    }

    @Override
    public void onDetachedFromEngine(@NonNull FlutterPluginBinding binding) {
        keepScreenOn = false;
        onDetachedFromActivity();
        channel.setMethodCallHandler(null);
        videoOutputManager.detach();
        videoOutputManager = null;
        channel = null;
    }
}
