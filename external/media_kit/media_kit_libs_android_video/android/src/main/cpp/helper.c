// SeekServe adaptation of media-kit-android-helper (MIT, see LICENSE).
// Copyright 2021 & onwards, Hitesh Kumar Saini.

#include <jni.h>
#include <pthread.h>
#include <stdbool.h>
#include <stdint.h>
#include <string.h>
#include <unistd.h>

#define HELPER(name) Java_com_alexmercerind_mediakitandroidhelper_MediaKitAndroidHelper_##name

// The VM lives for the process. The class is held only while an engine is
// attached. Never cache JNIEnv across threads or retain an AssetManager.
static pthread_mutex_t lock = PTHREAD_MUTEX_INITIALIZER;
static JavaVM *vm;
static jclass helper;

JNIEXPORT void JNICALL HELPER(setApplicationContextNative)(JNIEnv *env, jclass type, jobject context) {
    pthread_mutex_lock(&lock);
    if (!context && helper) {
        (*env)->DeleteGlobalRef(env, helper);
        helper = NULL;
    } else if (context && !helper && (*env)->GetJavaVM(env, &vm) == JNI_OK) {
        helper = (*env)->NewGlobalRef(env, type);
    }
    pthread_mutex_unlock(&lock);
}

JNIEXPORT jlong JNICALL HELPER(newGlobalObjectRef)(JNIEnv *env, jclass type, jobject object) {
    (void)type;
    return (jlong)(intptr_t)(*env)->NewGlobalRef(env, object);
}

JNIEXPORT void JNICALL HELPER(deleteGlobalObjectRef)(JNIEnv *env, jclass type, jlong ref) {
    (void)type;
    (*env)->DeleteGlobalRef(env, (jobject)(intptr_t)ref);
}

JNIEXPORT void *MediaKitAndroidHelperGetJavaVM(void) {
    pthread_mutex_lock(&lock);
    JavaVM *result = helper ? vm : NULL;
    pthread_mutex_unlock(&lock);
    return result;
}

typedef struct {
    JavaVM *jvm;
    JNIEnv *env;
    jclass type;
    bool attached;
} Call;

static Call begin(void) {
    Call call = {.jvm = MediaKitAndroidHelperGetJavaVM()};
    if (!call.jvm) return call;
    jint state = (*call.jvm)->GetEnv(call.jvm, (void **)&call.env, JNI_VERSION_1_6);
    if (state == JNI_EDETACHED) {
        if ((*call.jvm)->AttachCurrentThread(call.jvm, (void *)&call.env, NULL) != JNI_OK)
            return call;
        call.attached = true;
    } else if (state != JNI_OK) {
        return call;
    }
    pthread_mutex_lock(&lock);
    if (helper) call.type = (*call.env)->NewLocalRef(call.env, helper);
    pthread_mutex_unlock(&lock);
    return call;
}

static bool failed(JNIEnv *env) {
    if (!(*env)->ExceptionCheck(env)) return false;
    (*env)->ExceptionClear(env);
    return true;
}

static void end(Call call) {
    if (call.type) (*call.env)->DeleteLocalRef(call.env, call.type);
    if (call.attached) (*call.jvm)->DetachCurrentThread(call.jvm);
}

static jint number(const char *method, const char *uri) {
    Call call = begin();
    JNIEnv *env = call.env;
    jint result = -1;
    if (call.type) {
        jmethodID id = (*env)->GetStaticMethodID(env, call.type, method,
                                                 uri ? "(Ljava/lang/String;)I" : "()I");
        if (id && uri) {
            jstring value = (*env)->NewStringUTF(env, uri);
            if (value) {
                result = (*env)->CallStaticIntMethod(env, call.type, id, value);
                (*env)->DeleteLocalRef(env, value);
            }
        } else if (id) {
            result = (*env)->CallStaticIntMethod(env, call.type, id);
        }
    }
    if (env && failed(env)) result = -1;
    end(call);
    return result;
}

JNIEXPORT int8_t MediaKitAndroidHelperIsEmulator(void) {
    return (int8_t)number("emulatorJava", NULL);
}

JNIEXPORT int32_t MediaKitAndroidHelperGetAPILevel(void) {
    return number("apiLevelJava", NULL);
}

JNIEXPORT int32_t MediaKitAndroidHelperOpenFileDescriptor(const char *uri) {
    return uri ? number("openFileDescriptorJava", uri) : -1;
}

JNIEXPORT void MediaKitAndroidHelperCloseFileDescriptor(int32_t fd) {
    if (fd >= 0) close(fd);
}

JNIEXPORT jint JNICALL HELPER(openFileDescriptorNative)(JNIEnv *env, jclass type, jstring uri) {
    jmethodID id = (*env)->GetStaticMethodID(env, type, "openFileDescriptorJava", "(Ljava/lang/String;)I");
    return id ? (*env)->CallStaticIntMethod(env, type, id, uri) : -1;
}

JNIEXPORT jstring JNICALL HELPER(copyAssetToFilesDir)(JNIEnv *env, jclass type, jstring asset) {
    jmethodID id = (*env)->GetStaticMethodID(env, type, "copyAssetJava", "(Ljava/lang/String;)Ljava/lang/String;");
    return id ? (*env)->CallStaticObjectMethod(env, type, id, asset) : NULL;
}

// Dart media_kit 1.2.6 supplies 4096 bytes for the result of an asset copy.
static void path(const char *asset, char *out) {
    out[0] = 0;
    Call call = begin();
    JNIEnv *env = call.env;
    jstring value = NULL;
    if (call.type && asset) {
        jstring name = (*env)->NewStringUTF(env, asset);
        if (name) {
            value = HELPER(copyAssetToFilesDir)(env, call.type, name);
            (*env)->DeleteLocalRef(env, name);
        }
    } else if (call.type) {
        jmethodID id = (*env)->GetStaticMethodID(env, call.type, "filesDirJava", "()Ljava/lang/String;");
        if (id) value = (*env)->CallStaticObjectMethod(env, call.type, id);
    }
    if (env && !failed(env) && value) {
        const char *bytes = (*env)->GetStringUTFChars(env, value, NULL);
        if (bytes) {
            size_t length = strlen(bytes);
            if (length < 4096) memcpy(out, bytes, length + 1);
            (*env)->ReleaseStringUTFChars(env, value, bytes);
        } else {
            failed(env);
        }
        (*env)->DeleteLocalRef(env, value);
    }
    end(call);
}

JNIEXPORT char *MediaKitAndroidHelperGetFilesDir(void) {
    static _Thread_local char dir[4096];
    path(NULL, dir);
    return dir;
}

JNIEXPORT void MediaKitAndroidHelperCopyAssetToFilesDir(const char *asset, char *out) {
    path(asset, out);
}
