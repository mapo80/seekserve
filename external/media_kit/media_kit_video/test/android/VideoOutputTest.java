package com.alexmercerind.media_kit_video;

import android.view.Surface;
import com.alexmercerind.mediakitandroidhelper.MediaKitAndroidHelper;
import io.flutter.view.TextureRegistry;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.List;

public final class VideoOutputTest {
    static final class Producer implements TextureRegistry.SurfaceProducer {
        int width, height, releases;
        Callback listener;
        Surface surface = new Surface();
        public long id() { return 100; }
        public void setCallback(Callback callback) { listener = callback; }
        public void setSize(int w, int h) { width = w; height = h; }
        public int getWidth() { return width; }
        public int getHeight() { return height; }
        public Surface getSurface() { return surface; }
        public void release() { releases++; }
    }
    private static int failures;
    private static void equal(String name, Object actual, Object expected) {
        System.out.println(name + ": " + actual + " expected " + expected);
        if (!expected.equals(actual)) failures++;
    }
    public static void main(String[] args) {
        Producer producer = new Producer();
        List<Runnable> replies = new ArrayList<>();
        List<Long> updates = new ArrayList<>();
        MediaKitAndroidHelper.next = 41;
        List<Long> deleted = MediaKitAndroidHelper.deleted;
        VideoOutput output = new VideoOutput(() -> producer, (id, wid, w, h, done) -> { updates.add(wid); replies.add(done); });
        output.setSurfaceSize(320, 180);
        output.onSurfaceAvailable();
        equal("Duplicate surface", updates, Arrays.asList(41L));
        producer.surface = new Surface();
        output.onSurfaceAvailable();
        output.onSurfaceCleanup();
        output.onSurfaceCleanup();
        equal("Cleanup published once", updates, Arrays.asList(41L, 42L, 0L));
        equal("No release before acknowledgement", deleted.size(), 0);
        replies.get(1).run();
        replies.get(1).run();
        equal("Release only the retired reference", deleted, Arrays.asList(41L));
        output.dispose();
        output.dispose();
        equal("Every allocation released once", deleted, Arrays.asList(41L,42L));
        equal("Producer released once", producer.releases, 1);
        MediaKitAndroidHelper.next = 42;
        Producer next = new Producer();
        VideoOutput replacement = new VideoOutput(() -> next, (id, wid, w, h, done) -> {});
        replacement.setSurfaceSize(640, 360);
        replies.get(2).run();
        equal("Late callback cannot delete a reused value", deleted.size(), 2);
        replacement.dispose();
        equal("JNI value may be reused", deleted, Arrays.asList(41L,42L,42L));
        Producer third = new Producer();
        VideoOutputManager manager = new VideoOutputManager(() -> third);
        manager.create(77, (id, wid, w, h, done) -> replies.add(done));
        manager.setSurfaceSize(77, 640, 360);
        manager.detach();
        manager.detach();
        equal("Engine detach releases producer once", third.releases, 1);
        equal("Detach alone does not invalidate JNI", deleted.size(), 3);
        replies.get(replies.size() - 1).run();
        equal("Detach with acknowledgement", deleted.size(), 4);
        if (failures != 0) throw new AssertionError(failures + " checks failed");
    }
}
