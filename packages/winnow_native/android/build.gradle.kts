group = "net.jamespate.winnow_native"
version = "1.0-SNAPSHOT"

buildscript {
    val kotlinVersion = "2.3.20"
    repositories {
        google()
        mavenCentral()
    }

    dependencies {
        classpath("com.android.tools.build:gradle:9.0.1")
        classpath("org.jetbrains.kotlin:kotlin-gradle-plugin:$kotlinVersion")
    }
}

allprojects {
    repositories {
        google()
        mavenCentral()
    }
}

plugins {
    id("com.android.library")
}

android {
    namespace = "net.jamespate.winnow_native"

    compileSdk = 36

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    sourceSets {
        getByName("main") {
            java.srcDirs("src/main/kotlin")
        }
    }

    defaultConfig {
        minSdk = 24
    }

}

kotlin {
    compilerOptions {
        jvmTarget = org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17
    }
}

dependencies {
    // Google Identity AuthorizationClient (Google Photos access tokens, no client secret on the phone).
    implementation("com.google.android.gms:play-services-auth:21.3.0")
    // Lossless rotation: writes just the EXIF orientation of JPEG, PNG and WebP.
    implementation("androidx.exifinterface:exifinterface:1.3.7")
    // The upload notification (NotificationCompat, ServiceCompat).
    implementation("androidx.core:core:1.17.0")
}
