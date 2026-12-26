/**
 * This file is a part of media_kit (https://github.com/media-kit/media-kit).
 * <p>
 * Copyright © 2021 & onwards, Hitesh Kumar Saini <saini123hitesh@gmail.com>.
 * All rights reserved.
 * Use of this source code is governed by MIT license that can be found in the LICENSE file.
 */
package com.alexmercerind.media_kit_video;

import android.util.Log;

import java.util.HashMap;

import io.flutter.view.TextureRegistry;

public class VideoOutputManager {
    private static final String TAG = "VideoOutputManager";

    private final HashMap<Long, VideoOutput> videoOutputs = new HashMap<>();
    private final TextureRegistry textureRegistryReference;

    VideoOutputManager(TextureRegistry registry) {
        textureRegistryReference = registry;
    }

    public synchronized void create(long handle, TextureUpdateCallback callback) {
        if (!videoOutputs.containsKey(handle)) {
            videoOutputs.put(handle, new VideoOutput(textureRegistryReference, callback));
        }
    }

    public synchronized void dispose(long handle) {
        VideoOutput output = videoOutputs.remove(handle);
        if (output != null) output.dispose();
    }

    public synchronized void detach() {
        for (VideoOutput output : videoOutputs.values()) {
            try {
                output.detach();
            } catch (RuntimeException error) {
                Log.e(TAG, "detach", error);
            }
        }
        videoOutputs.clear();
    }

    public synchronized void setSurfaceSize(long handle, int width, int height) {
        VideoOutput output = videoOutputs.get(handle);
        if (output != null) output.setSurfaceSize(width, height);
    }
}
