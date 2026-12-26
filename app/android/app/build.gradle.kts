import java.net.URI
import java.security.MessageDigest

plugins {
    id("com.android.application")
    id("kotlin-android")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

// Override the wrapper's older Python zipapp with the version used on desktop.
val mediaResources = layout.buildDirectory.dir("generated/musicbox/res")
val prepareDownloader = tasks.register("prepareMusicBoxDownloader") {
    val version = "2026.12.12"
    val sha = "64dc23fcd1838b1c085d20b4e60c63add7d8847f93348f58f28dc91ddf9a07cf"
    val cache = rootProject.layout.buildDirectory.file("media-cache/$sha").get().asFile
    val target = mediaResources.get().file("raw/ytdlp").asFile
    inputs.property("downloaderSha",sha)
    outputs.file(target)
    doLast {
        val bytes = if (cache.isFile) cache.readBytes() else
            URI("https://github.com/yt-dlp/yt-dlp/releases/download/$version/yt-dlp").toURL().readBytes()
        val actual = MessageDigest.getInstance("SHA-256").digest(bytes).joinToString("") { "%02x".format(it) }
        check(actual == sha) { "Invalid yt-dlp package: $cache" }
        cache.parentFile.mkdirs()
        if (!cache.exists()) cache.writeBytes(bytes)
        target.parentFile.mkdirs()
        target.writeBytes(bytes)
    }
}

android {
    sourceSets["main"].res.srcDir(mediaResources)
    namespace = "com.example.musicbox"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = System.getenv("MUSICBOX_NDK_VERSION") ?: flutter.ndkVersion
    packaging {
        jniLibs {
            useLegacyPackaging = true
            keepDebugSymbols += setOf("**/lib*.zip.so")
        }
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    kotlinOptions {
        jvmTarget = JavaVersion.VERSION_17.toString()
    }

    defaultConfig {
        // TODO: Specify your own unique Application ID (https://developer.android.com/studio/build/application-id.html).
        applicationId = "com.example.musicbox"
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
        minSdk = flutter.minSdkVersion
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    buildTypes {
        release {
            // TODO: Add your own signing config for the release build.
            // Signing with the debug keys for now, so `flutter run --release` works.
            signingConfig = signingConfigs.getByName("debug")
        }
    }
}

tasks.named("preBuild") { dependsOn(prepareDownloader) }

dependencies {
    implementation("io.github.junkfood02.youtubedl-android:library:0.18.1")
    implementation("io.github.junkfood02.youtubedl-android:ffmpeg:0.18.1")
}

flutter {
    source = "../.."
}
