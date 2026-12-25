import java.io.FileInputStream
import java.util.Properties

plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android Gradle plugin.
    id("dev.flutter.flutter-gradle-plugin")
}

android {
    namespace = "com.xdm.downloadmanager"
    compileSdk = 37
    val ndkOverride = project.findProperty("ndkVersionOverride") as? String
    ndkVersion = if (!ndkOverride.isNullOrBlank()) ndkOverride else flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
        isCoreLibraryDesugaringEnabled = true
    }

    defaultConfig {
        applicationId = "com.xdm.downloadmanager"
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
        minSdk = 24
        targetSdk = 36
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    val keystorePropertiesFile = rootProject.file("keystore.properties")
    val keyPropertiesFile = rootProject.file("key.properties")
    val propFile = if (keystorePropertiesFile.exists()) keystorePropertiesFile else if (keyPropertiesFile.exists()) keyPropertiesFile else null
    val keystoreProperties = Properties()
    var hasValidKeystore = false
    if (propFile != null) {
        keystoreProperties.load(FileInputStream(propFile))
        val storePath = keystoreProperties.getProperty("storeFile")
        if (storePath != null && (file(storePath).exists() || rootProject.file(storePath).exists())) {
            hasValidKeystore = true
        }
    } else {
        val envStoreFile = System.getenv("KEYSTORE_PATH")
        val envStorePassword = System.getenv("STORE_PASSWORD")
        val envKeyAlias = System.getenv("KEY_ALIAS")
        val envKeyPassword = System.getenv("KEY_PASSWORD")
        if (envStoreFile != null && (file(envStoreFile).exists() || rootProject.file(envStoreFile).exists()) && envStorePassword != null && envKeyAlias != null && envKeyPassword != null) {
            hasValidKeystore = true
            keystoreProperties.setProperty("storeFile", envStoreFile)
            keystoreProperties.setProperty("storePassword", envStorePassword)
            keystoreProperties.setProperty("keyAlias", envKeyAlias)
            keystoreProperties.setProperty("keyPassword", envKeyPassword)
        }
    }

    signingConfigs {
        if (hasValidKeystore) {
            create("release") {
                val storePath = keystoreProperties.getProperty("storeFile")
                val keystoreFile = if (file(storePath).exists()) file(storePath) else rootProject.file(storePath)
                storeFile = keystoreFile
                storePassword = keystoreProperties.getProperty("storePassword")
                keyAlias = keystoreProperties.getProperty("keyAlias")
                keyPassword = keystoreProperties.getProperty("keyPassword")
            }
        }
    }

    buildTypes {
        release {
            isMinifyEnabled = true
            isShrinkResources = true
            proguardFiles(getDefaultProguardFile("proguard-android-optimize.txt"), "proguard-rules.pro")
            if (hasValidKeystore && signingConfigs.findByName("release") != null) {
                signingConfig = signingConfigs.getByName("release")
            } else {
                // W-7: Never ship a debug-signed release silently. Require an
                // explicit opt-in via ALLOW_DEBUG_SIGNED_RELEASE=true (env or
                // -P property) before falling back to the debug signing key.
                val isReleaseBuildRequested = gradle.startParameter.taskNames.any {
                    it.contains("Release", ignoreCase = true) ||
                        it.contains("bundle", ignoreCase = true) ||
                        it == "assemble" ||
                        it == "build"
                }
                val allowDebugSignedRelease =
                    System.getenv("ALLOW_DEBUG_SIGNED_RELEASE") == "true" ||
                        (project.findProperty("ALLOW_DEBUG_SIGNED_RELEASE") as? String) == "true"
                if (isReleaseBuildRequested && !allowDebugSignedRelease) {
                    throw org.gradle.api.GradleException(
                        "Release build attempted without a valid keystore configuration. " +
                            "Provide a valid keystore.properties, key.properties, or CI environment variables " +
                            "(KEYSTORE_PATH, STORE_PASSWORD, KEY_ALIAS, KEY_PASSWORD) to sign release artifacts, " +
                            "or explicitly set ALLOW_DEBUG_SIGNED_RELEASE=true to permit a debug-signed release build."
                    )
                }
                if (allowDebugSignedRelease) {
                    println("WARNING: Building release build with debug signing key because no keystore was found.")
                }
                signingConfig = signingConfigs.getByName("debug")
            }
        }
    }

    packaging {
        jniLibs {
            // Pass -PcompressJniLibs=true for ~50% smaller sideloaded GitHub Release APKs;
            // keep false (default) for Play Store AABs / uncompressed 16 KB mmap loading.
            val compressJniLibs = (project.findProperty("compressJniLibs") as? String) == "true"
            useLegacyPackaging = compressJniLibs
        }
        resources {
            excludes += setOf(
                "META-INF/*.version",
                "META-INF/androidx/**/LICENSE.txt",
                "META-INF/jsoup/LICENSE",
                "google/protobuf/*.proto",
                "core/java_features_proto-descriptor-set.proto.bin",
            )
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

dependencies {
    coreLibraryDesugaring("com.android.tools:desugar_jdk_libs_nio:2.1.5")
    implementation("com.github.TeamNewPipe:NewPipeExtractor:v0.27.2")
    implementation("androidx.work:work-runtime-ktx:2.12.0")
}

if (file("google-services.json").exists()) {
    apply(plugin = "com.google.gms.google-services")
}
