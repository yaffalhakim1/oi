plugins {
    alias(libs.plugins.android.application)
    alias(libs.plugins.kotlin.android)
    alias(libs.plugins.kotlin.compose)
    alias(libs.plugins.kotlin.serialization)
}

// The release workflow passes the tag without its leading v. A local build
// keeps a development version so it never claims to be a published release.
val oiVersion = providers.gradleProperty("oiVersion").orElse("0.1.0").get()

fun oiVersionCode(value: String): Int {
    val core = value.substringBefore('-')
    val parts = core.split('.').mapNotNull(String::toIntOrNull)
    if (parts.size != 3) return 1
    return parts[0] * 10_000 + parts[1] * 100 + parts[2]
}

android {
    namespace = "dev.oi.android"
    compileSdk = 36

    defaultConfig {
        applicationId = "dev.oi.android"
        minSdk = 26
        targetSdk = 36
        versionCode = oiVersionCode(oiVersion)
        versionName = oiVersion
    }

    // The release workflow decodes the signing key into this path. A local
    // build without the key uses the debug signature so `assembleRelease`
    // stays testable; the workflow sets the secrets for published APKs.
    val releaseKeystore = System.getenv("OI_ANDROID_KEYSTORE")
    signingConfigs {
        if (!releaseKeystore.isNullOrBlank()) {
            create("release") {
                storeFile = file(releaseKeystore)
                storePassword = System.getenv("OI_ANDROID_KEYSTORE_PASSWORD")
                keyAlias = System.getenv("OI_ANDROID_KEY_ALIAS")
                keyPassword = System.getenv("OI_ANDROID_KEY_PASSWORD")
            }
        }
    }

    buildTypes {
        debug {
            // Install beside the release APK from the releases page.
            applicationIdSuffix = ".debug"
            versionNameSuffix = "-debug"
        }
        release {
            signingConfig = signingConfigs.findByName("release") ?: signingConfigs.getByName("debug")
            isMinifyEnabled = true
            isShrinkResources = true
            proguardFiles(getDefaultProguardFile("proguard-android-optimize.txt"), "proguard-rules.pro")
        }
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    buildFeatures {
        compose = true
        buildConfig = true
    }

    packaging {
        resources.excludes += "/META-INF/{AL2.0,LGPL2.1}"
    }
}

kotlin {
    compilerOptions {
        jvmTarget.set(org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17)
    }
}

dependencies {
    implementation(libs.androidx.core.ktx)
    implementation(libs.androidx.activity.compose)
    implementation(libs.androidx.lifecycle.runtime.compose)
    implementation(libs.androidx.lifecycle.viewmodel.compose)
    implementation(libs.androidx.datastore.preferences)

    implementation(platform(libs.androidx.compose.bom))
    implementation(libs.androidx.compose.ui)
    implementation(libs.androidx.compose.ui.graphics)
    implementation(libs.androidx.compose.foundation)
    implementation(libs.androidx.compose.material3)
    implementation(libs.androidx.compose.material.icons.core)
    implementation(libs.androidx.compose.ui.tooling.preview)
    debugImplementation(libs.androidx.compose.ui.tooling)

    implementation(libs.okhttp)
    implementation(libs.okhttp.sse)
    implementation(libs.kotlinx.serialization.json)
    implementation(libs.kotlinx.coroutines.android)
    implementation(libs.markdown)

    implementation(libs.androidx.camera.camera2)
    implementation(libs.androidx.camera.lifecycle)
    implementation(libs.androidx.camera.view)
    implementation(libs.mlkit.barcode)

    implementation(libs.coil.compose)
    implementation(libs.coil.network.okhttp)

    testImplementation(libs.junit)
}
