import java.io.FileInputStream
import java.util.Properties
import org.gradle.api.GradleException

plugins {
    id("com.android.application")
    id("kotlin-android")
    id("dev.flutter.flutter-gradle-plugin")
}

val keystorePropertiesFile = rootProject.file("key.properties")
val hasReleaseKeystore = keystorePropertiesFile.exists()
val keystoreProperties = Properties().apply {
    if (hasReleaseKeystore) {
        FileInputStream(keystorePropertiesFile).use { load(it) }
    }
}

// قناة المعاينة المعزولة للاختبار فقط (ma.hesabati.preview) حتى لا تتعارض مع أي نسخة مثبتة على الهاتف
// ولا تلوّث المعرّف الرسمي الثابت (ma.hesabati.app) بأي مفتاح Debug مؤقت
val isIsolatedPreviewBuild = providers.gradleProperty("hesabatiPreviewBuild").orNull == "true"

android {
    namespace = "ma.hesabati.hesabati"
    compileSdk = 36

    // نسخة المعاينة 64-بت فقط. `ndk.abiFilters` لا يكفي مع المكتبات الأصلية
    // المجهّزة مسبقاً التي تجلبها الملحقات (libsqlcipher لكل معمارية)، فنستثنيها
    // عند التغليف كي يبقى اسم الحزمة (arm64) صادقاً وحجمها أصغر.
    packaging {
        if (isIsolatedPreviewBuild) {
            jniLibs.excludes += setOf(
                "lib/armeabi-v7a/**",
                "lib/x86/**",
                "lib/x86_64/**",
            )
        }
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        // المعرّف الرسمي الثابت والدائم لقناة التحديثات المباشرة: ma.hesabati.app
        // (لا يتعارض مع النسخ القديمة المثبتة على الهاتف ويحافظ على بياناتها سليمة 100%)
        applicationId = if (isIsolatedPreviewBuild) "ma.hesabati.preview" else "ma.hesabati.app"
        minSdk = flutter.minSdkVersion
        targetSdk = 36
        versionCode = flutter.versionCode
        versionName = flutter.versionName
        // نسخة المعاينة تُبنى 64-بت فقط (arm64-v8a): نقصّ المكتبات الأصلية
        // التي تجلبها الملحقات لكل المعماريات (مثل libsqlcipher) كي يبقى
        // اسم الحزمة صادقاً وحجمها أصغر. البناء الرسمي لا يُمسّ.
        if (isIsolatedPreviewBuild) {
            ndk {
                abiFilters += listOf("arm64-v8a")
            }
        }
        manifestPlaceholders["appLabel"] =
            if (isIsolatedPreviewBuild) "حساباتي (معاينة)" else "حساباتي — Hesabati"
        // مخطط روابط العودة: قناة المعاينة تبقى على مخططها القديم، والرسمي
        // يستخدم ma.hesabati.app. Dart يقرأ نفس القيمة عبر --dart-define.
        manifestPlaceholders["authCallbackScheme"] =
            if (isIsolatedPreviewBuild) "ma.hesabati.preview" else "ma.hesabati.app"
    }

    signingConfigs {
        create("release") {
            if (hasReleaseKeystore) {
                keyAlias = keystoreProperties["keyAlias"] as? String
                keyPassword = keystoreProperties["keyPassword"] as? String
                storeFile = (keystoreProperties["storeFile"] as? String)?.let { rootProject.file(it) }
                storePassword = keystoreProperties["storePassword"] as? String
            }
        }
    }

    buildTypes {
        release {
            signingConfig = when {
                hasReleaseKeystore -> signingConfigs.getByName("release")
                isIsolatedPreviewBuild -> signingConfigs.getByName("debug")
                else -> signingConfigs.getByName("release")
            }
        }
    }
}

// منع بناء أي إصدار Release رسمي (ma.hesabati.app) بدون مفتاح توقيع Release ثابت
gradle.taskGraph.whenReady {
    val isRunningReleaseTask = allTasks.any { task ->
        task.path.startsWith(":app:") && task.name.contains("Release", ignoreCase = true)
    }
    if (isRunningReleaseTask && !isIsolatedPreviewBuild && !hasReleaseKeystore) {
        throw GradleException(
            "Official release builds (ma.hesabati.app) strictly require android/key.properties " +
                "backed by a permanent Release Keystore. Temporary debug signing is forbidden."
        )
    }
}

kotlin {
    compilerOptions {
        jvmTarget.set(org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17)
    }
}

flutter {
    source = "../.."
}
