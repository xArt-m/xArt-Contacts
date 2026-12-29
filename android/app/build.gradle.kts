plugins {
    id("com.android.application")
    id("org.jetbrains.kotlin.android")
    id("dev.flutter.flutter-gradle-plugin")
}

android {
    signingConfigs {
        create("release") {
            val keystorePath = System.getenv("XART_KEYSTORE_PATH")
            if (!keystorePath.isNullOrBlank()) {
                storeFile = file(keystorePath)
                storePassword = System.getenv("XART_KEYSTORE_PASSWORD")
                keyAlias = System.getenv("XART_KEY_ALIAS")
                keyPassword = System.getenv("XART_KEY_PASSWORD")
            } else {
                // CI creates this debug keystore as an installable fallback.
                storeFile = file("${System.getProperty("user.home")}/.android/debug.keystore")
                storePassword = "android"
                keyAlias = "androiddebugkey"
                keyPassword = "android"
            }
        }
    }

    namespace = "com.xart.contacts"
    compileSdk = flutter.compileSdkVersion
    // shared_preferences_android requires this NDK; newer NDKs are backward compatible.
    ndkVersion = "27.0.12077973"

    defaultConfig {
        applicationId = "com.xart.contacts"
        minSdk = 23
        targetSdk = 35
        versionCode = 6
        versionName = "5.0.0"
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    kotlinOptions {
        jvmTarget = JavaVersion.VERSION_17.toString()
    }

    buildTypes {
        getByName("release") {
            signingConfig = signingConfigs.getByName("release")
        }
    }

    testOptions {
        unitTests.isIncludeAndroidResources = true
    }
}

flutter {
    source = "../.."
}

dependencies {
    testImplementation("junit:junit:4.13.2")
    testImplementation("org.robolectric:robolectric:4.14.1")
    testImplementation("org.mockito:mockito-core:5.14.2")
}

tasks.withType<org.gradle.api.tasks.testing.Test> {
    testLogging {
        events("passed", "failed", "skipped")
        showStandardStreams = true
        exceptionFormat = org.gradle.api.tasks.testing.logging.TestExceptionFormat.FULL
    }
}
