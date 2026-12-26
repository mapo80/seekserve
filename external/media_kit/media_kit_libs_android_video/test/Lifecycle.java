import com.alexmercerind.media_kit_libs_android_video.MediaKitLibsAndroidVideoPlugin;
import com.alexmercerind.mediakitandroidhelper.MediaKitAndroidHelper;
import io.flutter.embedding.engine.plugins.FlutterPlugin.FlutterPluginBinding;
import java.io.File;
import java.lang.reflect.Field;

public class Lifecycle {
    private static native void checkNative(boolean attached);

    public static void main(String[] args) throws Exception {
        Field context = MediaKitAndroidHelper.class.getDeclaredField("applicationContext");
        context.setAccessible(true);
        var binding = new FlutterPluginBinding();
        var a = new MediaKitLibsAndroidVideoPlugin();
        var b = new MediaKitLibsAndroidVideoPlugin();
        for (int i = 0; i < 50; i++) {
            a.onAttachedToEngine(binding);
            b.onAttachedToEngine(binding);
            a.onDetachedFromEngine(binding);
            assert context.get(null) != null : "second engine lost context";
            b.onDetachedFromEngine(binding);
            assert context.get(null) == null : "last detach retained context";
            checkNative(false);
            a.onAttachedToEngine(binding);
            checkNative(true);
            long ref = MediaKitAndroidHelper.newGlobalObjectRef(binding);
            assert ref != 0;
            MediaKitAndroidHelper.deleteGlobalObjectRef(ref);
            assert MediaKitAndroidHelper.openFileDescriptorNative("content://fixture") == 71;
            String path = MediaKitAndroidHelper.copyAssetToFilesDir("fixture/data");
            assert new File(path).length() == 131073;
            assert MediaKitAndroidHelper.copyAssetToFilesDir("missing").isEmpty();
            a.onDetachedFromEngine(binding);
        }
        System.out.println("PASS: 50 two-engine cycles, JNI, descriptors and assets");
    }
}
