#!/usr/bin/env bash
# Host JVM with real JNI and only the Android/Flutter types replaced by fixtures.
set -euo pipefail
plugin="$(cd "$(dirname "$0")/.." && pwd)"
root="$(cd "$plugin/../../.." && pwd)"
mkdir -p "$root/build/media-lab"
work="$(mktemp -d "$root/build/media-lab/jni.XXXXXXXX")"
jdk="${JAVA_HOME:-$(/usr/libexec/java_home)}"
case "$(uname)" in Darwin) host=darwin; suffix=dylib ;; Linux) host=linux; suffix=so ;; esac
cd "$work"
mkdir -p android/{content,net,os} androidx/annotation io/flutter/embedding/engine/plugins
echo 'package androidx.annotation; public @interface Keep {}' >androidx/annotation/Keep.java
echo 'package androidx.annotation; public @interface NonNull {}' >androidx/annotation/NonNull.java
echo 'package android.net; public class Uri { public static Uri parse(String s) { return new Uri(); } }' >android/net/Uri.java
mkdir -p android/{util,content/res}
echo 'package android.util; public class Log { public static int i(String a,String b){return 0;} }' >android/util/Log.java
cat >android/content/res/AssetManager.java <<'JAVA'
package android.content.res;
import java.io.*;
public class AssetManager {
  public InputStream open(String name) throws IOException {
    if (name.equals("missing")) throw new FileNotFoundException();
    return new ByteArrayInputStream(new byte[131073]);
  }
}
JAVA
cat >android/os/Build.java <<'JAVA'
package android.os;
public class Build {
  public static String BRAND="generic",DEVICE="generic",FINGERPRINT="",HARDWARE="",MODEL="",MANUFACTURER="",PRODUCT="";
  public static class VERSION { public static int SDK_INT=28; }
}
JAVA
cat >android/os/ParcelFileDescriptor.java <<'JAVA'
package android.os;
import java.io.*;
public class ParcelFileDescriptor implements Closeable {
  public int detachFd(){ return 71; }
  public void close() throws IOException {}
}
JAVA
cat >android/content/Context.java <<'JAVA'
package android.content;
import android.content.res.AssetManager;
import android.os.ParcelFileDescriptor;
import java.io.*;
public class Context {
  public Context getApplicationContext(){return this;}
  public File getFilesDir(){return new File(".");}
  public File getDataDir(){return getFilesDir();}
  public AssetManager getAssets(){return new AssetManager();}
  public Context getContentResolver(){return this;}
  public ParcelFileDescriptor openFileDescriptor(android.net.Uri u,String mode) throws IOException {
    return new ParcelFileDescriptor();
  }
}
JAVA
cat >io/flutter/embedding/engine/plugins/FlutterPlugin.java <<'JAVA'
package io.flutter.embedding.engine.plugins;
public interface FlutterPlugin {
  class FlutterPluginBinding {
    public android.content.Context getApplicationContext(){return new android.content.Context();}
  }
  void onAttachedToEngine(FlutterPluginBinding b);
  void onDetachedFromEngine(FlutterPluginBinding b);
}
JAVA
cp -R "$plugin/android/src/main/java/com" .
cp "$plugin/test/Lifecycle.java" .
find . -name '*.java' -print > sources.txt
"$jdk/bin/javac" @sources.txt
cc -shared -fPIC -std=c11 -Wall -Wextra -Werror -I"$jdk/include" -I"$jdk/include/$host" \
   "$plugin/android/src/main/cpp/helper.c" "$plugin/test/bridge.c" -pthread -o "libmediakitandroidhelper.$suffix"
ln -s "libmediakitandroidhelper.$suffix" "libmpv.$suffix"
"$jdk/bin/java" -ea -Xcheck:jni -Djava.library.path=. Lifecycle
