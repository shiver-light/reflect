plugins {
    id("com.android.application")
    id("org.jetbrains.kotlin.android")
    id("org.jetbrains.kotlin.plugin.compose")
}

android {
    namespace = "com.reflect.app"
    compileSdk = 35

    defaultConfig {
        applicationId = "com.reflect.app"
        minSdk = 26
        targetSdk = 35
        versionCode = 1
        versionName = "0.1.0"
    }

    signingConfigs {
        create("release") {
            val ks = rootProject.file("reflect-release.jks")
            val localPropsFile = rootProject.file("local.properties")
            val localProps = java.util.Properties().apply {
                if (localPropsFile.exists()) localPropsFile.inputStream().use { load(it) }
            }
            val sp = System.getenv("REFLECT_KEYSTORE_PASS") ?: localProps.getProperty("reflect.storePassword")
            val ka = System.getenv("REFLECT_KEY_ALIAS") ?: localProps.getProperty("reflect.keyAlias")
            val kp = System.getenv("REFLECT_KEY_PASS") ?: localProps.getProperty("reflect.keyPassword")
            if (ks.exists() && !sp.isNullOrEmpty() && !ka.isNullOrEmpty() && !kp.isNullOrEmpty()) {
                storeFile = ks
                storePassword = sp
                keyAlias = ka
                keyPassword = kp
            }
        }
    }

    buildTypes {
        release {
            signingConfig = signingConfigs.getByName("release")
            isMinifyEnabled = false
            proguardFiles(
                getDefaultProguardFile("proguard-android-optimize.txt"),
                "proguard-rules.pro"
            )
        }
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
    kotlinOptions {
        jvmTarget = "17"
    }
    buildFeatures {
        compose = true
    }
}

dependencies {
    implementation(platform("androidx.compose:compose-bom:2025.05.00"))
    implementation("androidx.compose.ui:ui")
    implementation("androidx.compose.material3:material3")
    implementation("androidx.compose.ui:ui-tooling-preview")
    implementation("androidx.activity:activity-compose:1.10.1")
    implementation("androidx.fragment:fragment-ktx:1.8.6")
    implementation("androidx.lifecycle:lifecycle-runtime-ktx:2.9.0")

    // Native WebRTC (prebuilt Android AAR)
    implementation("io.getstream:stream-webrtc-android:1.1.3")

    // WebSocket signaling
    implementation("com.squareup.okhttp3:okhttp:4.12.0")

    // QR generation
    implementation("com.google.zxing:core:3.5.3")

    // QR scanning (CameraX + ML Kit)
    implementation("androidx.camera:camera-camera2:1.4.2")
    implementation("androidx.camera:camera-lifecycle:1.4.2")
    implementation("androidx.camera:camera-view:1.4.2")
    implementation("com.google.mlkit:barcode-scanning:17.2.0")
}
