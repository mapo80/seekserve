#include <jni.h>
#include <assert.h>
#include <pthread.h>
#include <string.h>
#include <stdint.h>

extern void *MediaKitAndroidHelperGetJavaVM(void);
extern int32_t MediaKitAndroidHelperOpenFileDescriptor(const char *);
extern char *MediaKitAndroidHelperGetFilesDir(void);
extern int32_t MediaKitAndroidHelperGetAPILevel(void);
extern int8_t MediaKitAndroidHelperIsEmulator(void);
extern void MediaKitAndroidHelperCopyAssetToFilesDir(const char *, char *);

static void *worker(void *opaque) {
    JavaVM *vm = opaque;
    JNIEnv *env = NULL;
    assert((*vm)->GetEnv(vm, (void **)&env, JNI_VERSION_1_6) == JNI_EDETACHED);
    assert(MediaKitAndroidHelperOpenFileDescriptor("content://fixture") == 71);
    assert((*vm)->GetEnv(vm, (void **)&env, JNI_VERSION_1_6) == JNI_EDETACHED);
    return NULL;
}

JNIEXPORT void JNICALL Java_Lifecycle_checkNative(JNIEnv *env, jclass type, jboolean attached) {
    (void)type;
    JavaVM *vm = MediaKitAndroidHelperGetJavaVM();
    assert((vm != NULL) == attached);
    assert(MediaKitAndroidHelperOpenFileDescriptor("content://fixture") == (attached ? 71 : -1));
    assert((*MediaKitAndroidHelperGetFilesDir() != 0) == attached);
    if (attached) {
        JNIEnv *original = NULL;
        assert((*vm)->GetEnv(vm, (void **)&original, JNI_VERSION_1_6) == JNI_OK && original == env);
        assert(MediaKitAndroidHelperGetAPILevel() == 28);
        assert(MediaKitAndroidHelperIsEmulator() == 1);
        char out[4096];
        MediaKitAndroidHelperCopyAssetToFilesDir("fixture/data", out);
        assert(strstr(out, "fixture_data"));
        MediaKitAndroidHelperCopyAssetToFilesDir("missing", out);
        assert(!*out);
        pthread_t thread;
        assert(pthread_create(&thread, NULL, worker, vm) == 0);
        assert(pthread_join(thread, NULL) == 0);
    }
}
