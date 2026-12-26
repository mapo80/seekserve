/**
 * This file is a part of media_kit (https://github.com/media-kit/media-kit).
 *
 * Copyright © 2021 & onwards, Hitesh Kumar Saini <saini123hitesh@gmail.com>.
 * All rights reserved.
 * Use of this source code is governed by MIT license that can be found in the LICENSE file.
 */
package com.alexmercerind.mediakitandroidhelper;

import android.content.Context;
import android.net.Uri;
import android.os.Build;
import android.os.ParcelFileDescriptor;
import androidx.annotation.Keep;
import java.io.File;
import java.io.FileOutputStream;
import java.io.IOException;
import java.io.InputStream;

@Keep
public final class MediaKitAndroidHelper {
    static {
        System.loadLibrary("mediakitandroidhelper");
    }

    private static volatile Context applicationContext;
    private static int engines;

    public static native long newGlobalObjectRef(Object obj);
    public static native void deleteGlobalObjectRef(long ref);
    public static native String copyAssetToFilesDir(String assetName);
    public static native int openFileDescriptorNative(String uri);
    private static native void setApplicationContextNative(Context context);

    // Every engine gets one attachment. The last detach also releases the
    // JNI class reference. A pending read retains its own local references.
    public static synchronized void setApplicationContextJava(Context context) {
        if (context == null) {
            if (engines > 0 && --engines == 0) {
                applicationContext = null;
                setApplicationContextNative(null);
            }
        } else {
            if (engines == 0) {
                setApplicationContextNative(context);
                applicationContext = context;
            }
            engines++;
        }
    }

    public static int openFileDescriptorJava(String uri) {
        Context context = applicationContext;
        if (context == null) return -1;
        try (ParcelFileDescriptor descriptor =
                 context.getContentResolver().openFileDescriptor(Uri.parse(uri), "r")) {
            return descriptor == null ? -1 : descriptor.detachFd();
        } catch (IOException | RuntimeException e) {
            return -1;
        }
    }

    private static File filesDir(Context context) {
        File dir = context.getFilesDir();
        return dir != null ? dir : context.getDataDir();
    }

    private static String filesDirJava() {
        Context context = applicationContext;
        return context == null ? "" : filesDir(context).getAbsolutePath();
    }

    private static String copyAssetJava(String asset) {
        Context context = applicationContext;
        if (context == null) return "";
        File dir = new File(filesDir(context), "com.alexmercerind.media_kit");
        if (!dir.isDirectory() && !dir.mkdirs()) return "";
        File dest = new File(dir, asset.replace('/', '_'));
        if (dest.isFile()) return dest.getAbsolutePath();
        File tmp = null;
        try (InputStream input = context.getAssets().open(asset)) {
            tmp = File.createTempFile("asset", ".tmp", dir);
            try (FileOutputStream stream = new FileOutputStream(tmp)) {
                byte[] buffer = new byte[32768];
                for (int n; (n = input.read(buffer)) != -1; ) stream.write(buffer, 0, n);
            }
            return tmp.renameTo(dest) ? dest.getAbsolutePath() : "";
        } catch (IOException e) {
            return "";
        } finally {
            if (tmp != null) tmp.delete();
        }
    }

    private static int apiLevelJava() {
        return Build.VERSION.SDK_INT;
    }

    private static int emulatorJava() {
        return (Build.BRAND.startsWith("generic") && Build.DEVICE.startsWith("generic"))
            || Build.FINGERPRINT.startsWith("generic") || Build.FINGERPRINT.startsWith("unknown")
            || Build.HARDWARE.contains("goldfish") || Build.HARDWARE.contains("ranchu")
            || Build.MODEL.contains("google_sdk") || Build.MODEL.contains("Emulator")
            || Build.MODEL.contains("Android SDK built for x86")
            || Build.MANUFACTURER.contains("Genymotion") || Build.PRODUCT.contains("sdk")
            || Build.PRODUCT.contains("vbox86p") || Build.PRODUCT.contains("emulator")
            || Build.PRODUCT.contains("simulator") ? 1 : 0;
    }
}
