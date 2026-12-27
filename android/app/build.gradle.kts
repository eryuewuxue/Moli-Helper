import java.io.File
import java.util.Properties

plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

// Release signing (1.0.5): the keystore and its passwords live OUTSIDE the
// project (never in the source package). Location resolution order:
//   1. Gradle property:  -Pmoli.keystoreProperties=/abs/path/keystore.properties
//   2. Environment:      MOLI_KEYSTORE_PROPERTIES=/abs/path/keystore.properties
//   3. Default sibling:  <workspace>/moli-reader-signing/keystore.properties
//      (../../../ from android/app/, i.e. next to the moli-reader/ project)
// The properties file holds: storeFile, storePassword, keyAlias, keyPassword.
// If it (or the keystore it points to) is missing, release falls back to the
// debug key with a loud warning so local builds keep working — such an APK
// must NOT be shipped as an official release.
val keystorePropertiesFile: File = run {
    val configured = providers.gradleProperty("moli.keystoreProperties").orNull
        ?: System.getenv("MOLI_KEYSTORE_PROPERTIES")
    if (configured != null) file(configured)
    else file("../../../moli-reader-signing/keystore.properties")
}
val keystoreProperties = Properties()
val hasReleaseSigning: Boolean = run {
    if (!keystorePropertiesFile.isFile) {
        logger.warn(
            "WARNING: release signing properties not found at " +
                "${keystorePropertiesFile.absolutePath}; release build will " +
                "fall back to the DEBUG key. Do not ship this APK."
        )
        return@run false
    }
    keystorePropertiesFile.inputStream().use { keystoreProperties.load(it) }
    val storeFilePath = keystoreProperties.getProperty("storeFile")
    val storeFile: File? = storeFilePath?.let { file(it) }
    if (storeFile == null || !storeFile.isFile) {
        logger.warn(
            "WARNING: keystore file '$storeFilePath' from " +
                "${keystorePropertiesFile.absolutePath} does not exist; " +
                "release build will fall back to the DEBUG key. " +
                "Do not ship this APK."
        )
        return@run false
    }
    true
}

android {
    namespace = "com.moli.reader.moli_reader"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        applicationId = "com.moli.reader.moli_reader"
        minSdk = flutter.minSdkVersion
        targetSdk = flutter.targetSdkVersion
        // Uses the version code from pubspec.yaml. When using split APKs, 1000 * ABI_VERSION
        // is added automatically by Flutter. (https://developer.android.com/studio/build/configure-apk-splits#configure-APK-versions)
        // You can force using the value of versionCode by specifying the `-P force-version-code-ignoring-abi=true`
        // flag during build.
        versionCode = flutter.versionCode
        versionName = flutter.versionName

        // 1.0.5 slimming: single universal APK for real devices only.
        // x86_64 (emulator-only) native libs are dropped (~24MB); build with
        // --target-platform android-arm,android-arm64 so Flutter does not
        // even compile the x64 engine/app libs.
        ndk {
            abiFilters += listOf("arm64-v8a", "armeabi-v7a")
        }
    }

    signingConfigs {
        if (hasReleaseSigning) {
            create("release") {
                storeFile = file(keystoreProperties.getProperty("storeFile"))
                storePassword = keystoreProperties.getProperty("storePassword")
                keyAlias = keystoreProperties.getProperty("keyAlias")
                keyPassword = keystoreProperties.getProperty("keyPassword")
            }
        }
    }

    packaging {
        jniLibs {
            // abiFilters alone does not stop native-assets hooks (e.g. the
            // jni/sqlite3 libdartjni.so) from packaging an x86_64 copy.
            excludes += listOf("lib/x86_64/**")
        }
    }

    buildTypes {
        release {
            signingConfig = if (hasReleaseSigning) {
                signingConfigs.getByName("release")
            } else {
                signingConfigs.getByName("debug")
            }
        }
    }
}

kotlin {
    compilerOptions {
        jvmTarget = org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17
    }
}

dependencies {
    // Extension HTTP native channel (ExtensionHttpChannel): OkHttp's
    // TLS fingerprint matches the Android/Legado stack; Dart
    // HttpClient is WAF-blocked by some extension sites (ixdzs 403).
    implementation("com.squareup.okhttp3:okhttp:4.12.0")
}

flutter {
    source = "../.."
}
