plugins {
    id("com.android.application")
    id("dev.flutter.flutter-gradle-plugin")
}

kotlin {
    compilerOptions {
        jvmTarget.set(org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17)
    }
}

configure<com.android.build.api.dsl.ApplicationExtension> {
    namespace = "org.seekserve.playerlab"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        applicationId = "org.seekserve.playerlab"
        minSdk = 28
        ndk { abiFilters.add("arm64-v8a") }
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    packaging {
        jniLibs.excludes += setOf("**/libseekserve.so", "**/armeabi-v7a/*.so", "**/x86_64/*.so", "**/x86/*.so")
    }

    buildTypes {
        release {
            // Lab APK only. The swap script uses this same local debug key.
            signingConfig = signingConfigs.getByName("debug")
        }
    }
}

flutter {
    source = "../.."
}
