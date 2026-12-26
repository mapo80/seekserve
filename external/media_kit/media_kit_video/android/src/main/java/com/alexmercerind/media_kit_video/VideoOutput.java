/**
 * This file is a part of media_kit (https://github.com/media-kit/media-kit).
 * <p>
 * Copyright © 2021 & onwards, Hitesh Kumar Saini <saini123hitesh@gmail.com>.
 * All rights reserved.
 * Use of this source code is governed by MIT license that can be found in the LICENSE file.
 */
package com.alexmercerind.media_kit_video;

import android.view.Surface;
import android.util.Log;

import java.lang.reflect.Method;
import java.util.HashSet;
import java.util.Objects;

import io.flutter.view.TextureRegistry;

public class VideoOutput implements TextureRegistry.SurfaceProducer.Callback {
    private static final String TAG = "VideoOutput";
    private static final Method newGlobalObjectRef;
    private static final Method deleteGlobalObjectRef;
    static {
        try {
            // com.alexmercerind.mediakitandroidhelper.MediaKitAndroidHelper is part of package:media_kit_libs_android_video & package:media_kit_libs_android_audio packages.
            // Use reflection to invoke methods of com.alexmercerind.mediakitandroidhelper.MediaKitAndroidHelper.
            Class<?> mediaKitAndroidHelperClass = Class.forName("com.alexmercerind.mediakitandroidhelper.MediaKitAndroidHelper");
            newGlobalObjectRef = mediaKitAndroidHelperClass.getDeclaredMethod("newGlobalObjectRef", Object.class);
            deleteGlobalObjectRef = mediaKitAndroidHelperClass.getDeclaredMethod("deleteGlobalObjectRef", long.class);
            newGlobalObjectRef.setAccessible(true);
            deleteGlobalObjectRef.setAccessible(true);
        } catch (Throwable e) {
            Log.i("media_kit", "package:media_kit_libs_android_video missing. Make sure you have added it to pubspec.yaml.");
            throw new RuntimeException("Failed to initialize com.alexmercerind.media_kit_video.VideoOutput.");
        }
    }

    // A JNI value can be reused after deletion. Each delayed acknowledgement
    // must release the specific allocation it retired, never a later owner.
    private static final class Reference {
        final long value;
        Reference(long value) { this.value = value; }
    }

    private final HashSet<Reference> retired = new HashSet<>();
    private final TextureUpdateCallback callback;
    private final TextureRegistry.SurfaceProducer producer;
    private Reference current;
    private Surface surface;
    private int width, height;
    private boolean closed;

    VideoOutput(TextureRegistry registry, TextureUpdateCallback callback) {
        this.callback = callback;
        producer = registry.createSurfaceProducer();
        producer.setCallback(this);
    }

    // SurfaceProducer owns the Surface. Calling getSurface() at teardown can
    // allocate another surface and releasing it separately can free it twice.
    private void closeProducer() {
        if (closed) return;
        closed = true;
        producer.setCallback(null);
        producer.release();
    }

    // NativePlayer invokes Dispose only after mpv_terminate_destroy returns.
    public synchronized void dispose() {
        try {
            closeProducer();
        } finally {
            surface = null;
            if (current != null) {
                retired.add(current);
                current = null;
            }
            for (Reference ref : retired) deleteGlobalObjectRef(ref.value);
            retired.clear();
        }
    }

    // Detaching a Flutter engine is not proof of native player destruction.
    // Ask Dart to disconnect mpv before releasing a still-published JNI ref.
    public synchronized void detach() {
        try {
            onSurfaceCleanup();
        } finally {
            closeProducer();
        }
    }

    public synchronized void setSurfaceSize(int width, int height) {
        if (closed || width <= 0 || height <= 0) return;
        if (current != null && this.width == width && this.height == height) return;
        producer.setSize(width, height);
        onSurfaceAvailable();
    }

    @Override
    public synchronized void onSurfaceAvailable() {
        if (closed) return;
        Surface next = producer.getSurface();
        if (next == null) return;
        int w = producer.getWidth(), h = producer.getHeight();
        if (next == surface && w == width && h == height) return;
        long value = newGlobalObjectRef(next);
        if (value == 0) return;
        surface = next;
        width = w;
        height = h;
        publish(new Reference(value));
    }

    @Override
    public synchronized void onSurfaceCleanup() {
        if (closed || current == null) return;
        surface = null;
        publish(null);
    }

    private void publish(Reference next) {
        Reference previous = current;
        current = next;
        if (previous != null) retired.add(previous);
        callback.onTextureUpdate(producer.id(), next == null ? 0 : next.value,
                width, height, () -> acknowledge(previous));
    }

    private synchronized void acknowledge(Reference ref) {
        if (ref != null && retired.remove(ref)) deleteGlobalObjectRef(ref.value);
    }

    private static long newGlobalObjectRef(Object object) {
        try {
            return (long) Objects.requireNonNull(newGlobalObjectRef.invoke(null, object));
        } catch (Throwable e) {
            Log.e(TAG, "newGlobalRef", e);
            return 0;
        }
    }

    private static void deleteGlobalObjectRef(long ref) {
        try {
            deleteGlobalObjectRef.invoke(null, ref);
        } catch (Throwable e) {
            Log.e(TAG, "deleteGlobalObjectRef", e);
        }
    }
}
