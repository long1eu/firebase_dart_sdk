import java.util.Properties

plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

// Facebook Login (secure_flow_flutter_facebook, used with --dart-define=FACEBOOK_LOGIN=true): the
// app id and the client token come from android/local.properties (ignored by git), as
// facebook.appId and facebook.clientToken. Without them the placeholders leave the SDK
// unconfigured (no client token), and the Facebook button stays off.
val facebookProperties = Properties()
rootProject.file("local.properties").takeIf { it.exists() }?.inputStream()?.use {
    facebookProperties.load(it)
}
val facebookAppId: String = facebookProperties.getProperty("facebook.appId") ?: "000000000000000"
val facebookClientToken: String = facebookProperties.getProperty("facebook.clientToken") ?: ""

android {
    namespace = "dev.upcode.secure_flow_flutter_example"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    buildFeatures {
        // The Facebook string resources below.
        resValues = true
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        // TODO: Specify your own unique Application ID (https://developer.android.com/studio/build/application-id.html).
        applicationId = "dev.upcode.secure_flow_flutter_example"
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
        minSdk = flutter.minSdkVersion
        targetSdk = flutter.targetSdkVersion
        // Uses the version code from pubspec.yaml. When using split APKs, 1000 * ABI_VERSION
        // is added automatically by Flutter. (https://developer.android.com/studio/build/configure-apk-splits#configure-APK-versions)
        // You can force using the value of versionCode by specifying the `-P force-version-code-ignoring-abi=true`
        // flag during build.
        versionCode = flutter.versionCode
        versionName = flutter.versionName
        resValue("string", "facebook_app_id", facebookAppId)
        resValue("string", "fb_login_protocol_scheme", "fb$facebookAppId")
        resValue("string", "facebook_client_token", facebookClientToken)
    }

    // Every Android example is signed with the shared demo keystore of the repository (password "android"), so a
    // build from any machine has the SHA-1 registered for the examples in the flutter-sdk project.
    signingConfigs {
        getByName("debug") {
            storeFile = file("../../../../../tool/android/demo.keystore")
            storePassword = "android"
            keyAlias = "demo"
            keyPassword = "android"
        }
    }

    buildTypes {
        release {
            // The demo keystore as well: these apps are never published.
            signingConfig = signingConfigs.getByName("debug")
        }
    }
}

kotlin {
    compilerOptions {
        jvmTarget = org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17
    }
}

flutter {
    source = "../.."
}
