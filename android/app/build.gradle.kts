plugins {
    id("com.android.application")
    id("org.jetbrains.kotlin.android")
}

android {
    namespace = "app.screeaner"
    compileSdk = 35

    defaultConfig {
        applicationId = "app.screeaner"
        minSdk = 26
        targetSdk = 35
        versionCode = 13
        versionName = "0.10.0"
    }

    // Updates only install over an app signed with the same key, so releases
    // must always use the same keystore. CI passes it through these variables
    // (see .github/workflows/release.yml); locally, export them before building.
    val keystore = System.getenv("SCREEANER_KEYSTORE")?.let { file(it) }?.takeIf { it.exists() }
    signingConfigs {
        if (keystore != null) {
            create("release") {
                storeFile = keystore
                storePassword = System.getenv("SCREEANER_KEYSTORE_PASSWORD")
                keyAlias = System.getenv("SCREEANER_KEY_ALIAS")
                keyPassword = System.getenv("SCREEANER_KEY_PASSWORD")
            }
        }
    }

    // PyroWave (docs/PYROWAVE.md): compiled only when android/scripts/fetch-pyrowave.sh
    // fetched it (CI does); otherwise the app simply reports it as unavailable.
    val pyrowave = rootProject.file("third_party/pyrowave/CMakeLists.txt")
    if (pyrowave.exists()) {
        // The NDK the CI image has; its folder name is its version, which must match.
        System.getenv("ANDROID_NDK_LATEST_HOME")?.let { home ->
            ndkPath = home
            ndkVersion = File(home).name
        }
        defaultConfig {
            ndk { abiFilters += "arm64-v8a" }
            externalNativeBuild {
                cmake {
                    arguments += listOf(
                        "-DPYROWAVE_DIR=${pyrowave.parentFile.absolutePath}",
                        "-DANDROID_STL=c++_static",
                        "-DCMAKE_BUILD_TYPE=Release",
                    )
                }
            }
        }
        externalNativeBuild {
            cmake {
                path = file("src/main/cpp/CMakeLists.txt")
                version = "3.22.1"
            }
        }
    }

    buildTypes {
        release {
            isMinifyEnabled = false
            // Without the release key, fall back to the debug key so the build still works.
            signingConfig = signingConfigs.findByName("release") ?: signingConfigs.getByName("debug")
        }
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    kotlinOptions {
        jvmTarget = "17"
    }
}

dependencies {
    testImplementation("junit:junit:4.13.2")
}
