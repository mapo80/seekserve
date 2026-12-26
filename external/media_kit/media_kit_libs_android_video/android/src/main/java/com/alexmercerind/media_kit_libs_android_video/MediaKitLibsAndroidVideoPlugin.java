/**
 * This file is a part of media_kit (https://github.com/media-kit/media-kit).
 *
 * Copyright © 2021 & onwards, Hitesh Kumar Saini <saini123hitesh@gmail.com>.
 * All rights reserved.
 * Use of this source code is governed by MIT license that can be found in the LICENSE file.
 */
package com.alexmercerind.media_kit_libs_android_video;

import androidx.annotation.NonNull;
import io.flutter.embedding.engine.plugins.FlutterPlugin;
import com.alexmercerind.mediakitandroidhelper.MediaKitAndroidHelper;

public final class MediaKitLibsAndroidVideoPlugin implements FlutterPlugin {
    static {
        System.loadLibrary("mpv");
    }

    @Override
    public void onAttachedToEngine(@NonNull FlutterPluginBinding binding) {
        MediaKitAndroidHelper.setApplicationContextJava(binding.getApplicationContext());
    }

    @Override
    public void onDetachedFromEngine(@NonNull FlutterPluginBinding binding) {
        MediaKitAndroidHelper.setApplicationContextJava(null);
    }
}
