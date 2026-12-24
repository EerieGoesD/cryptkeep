import groovy.json.JsonSlurper
import java.util.Properties
import java.io.FileInputStream

plugins {
    id("com.android.application")
    id("kotlin-android")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

val keystoreProperties = Properties()
val keystorePropertiesFile = file(System.getProperty("user.home") + "/.cryptkeep-signing/key.properties")
if (keystorePropertiesFile.exists()) {
    keystoreProperties.load(FileInputStream(keystorePropertiesFile))
}

// CRYPTKEEP_STORE=huawei makes the AppGallery build: HUAWEI IAP instead of
// Google Play (src/huawei). Every other build uses src/standard and carries no
// Huawei code. Build it together with --dart-define=STORE=huawei.
val huawei = System.getenv("CRYPTKEEP_STORE") == "huawei"
if (huawei) {
    // Both files come from AppGallery Connect and never go to git.
    val agcFile = file("src/huawei/assets/agconnect-services.json")
    if (!agcFile.exists()) throw GradleException("Huawei build: put agconnect-services.json in ${agcFile.parentFile}")
    @Suppress("UNCHECKED_CAST")
    val agc = (JsonSlurper().parse(agcFile) as Map<String, Any?>)["client"] as Map<String, Any?>
    // HMS Core reads these two. Written on every build so they always match.
    file("src/huawei/AndroidManifest.xml").writeText(
        """
        <?xml version="1.0" encoding="utf-8"?>
        <manifest xmlns:android="http://schemas.android.com/apk/res/android"
            xmlns:tools="http://schemas.android.com/tools">
            <uses-permission android:name="com.android.vending.BILLING" tools:node="remove" />
            <application>
                <meta-data android:name="com.huawei.hms.client.appid" android:value="appid=${agc["app_id"]}" />
                <meta-data android:name="com.huawei.hms.client.cpid" android:value="cpid=${agc["cp_id"]}" />
            </application>
        </manifest>
        """.trimIndent()
    )
}

// CRYPTKEEP_STORE=amazon makes the Amazon Appstore build (Fire tablets) the
// same way, from src/amazon, with --dart-define=STORE=amazon.
val amazon = System.getenv("CRYPTKEEP_STORE") == "amazon"
if (amazon) {
    // The app's public key from Amazon's console. Never in git.
    val pemFile = file("src/amazon/assets/AppstoreAuthenticationKey.pem")
    if (!pemFile.exists()) throw GradleException("Amazon build: put AppstoreAuthenticationKey.pem in ${pemFile.parentFile}")
}
val storeSource = if (huawei) "huawei" else if (amazon) "amazon" else "standard"

android {
    namespace = "com.eerie.cryptkeep"
    compileSdk = flutter.compileSdkVersion
    // NDK 28 aligns native libraries to 16 KB memory pages by default, which
    // Google Play now requires. The Flutter default (NDK 27) does not, and Play
    // rejects the release with a 16 KB page size error.
    ndkVersion = "28.2.13676358"

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    kotlinOptions {
        jvmTarget = JavaVersion.VERSION_17.toString()
    }

    defaultConfig {
        applicationId = "com.eerie.cryptkeep"
        // Android 10+. Required by flutter_autofill_service (the autofill
        // service API the app relies on is not available below SDK 29).
        // Fire OS 7 tablets are on Android 9 (src/amazon/AndroidManifest.xml).
        minSdk = if (amazon) 28 else 29
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    sourceSets {
        getByName("main") {
            kotlin.srcDir("src/$storeSource/kotlin")
            if (huawei || amazon) assets.srcDir("src/$storeSource/assets")
        }
        if (huawei || amazon) getByName("release") { manifest.srcFile("src/$storeSource/AndroidManifest.xml") }
    }

    signingConfigs {
        create("release") {
            keyAlias = keystoreProperties["keyAlias"] as String
            keyPassword = keystoreProperties["keyPassword"] as String
            storeFile = keystoreProperties["storeFile"]?.let { file(it) }
            storePassword = keystoreProperties["storePassword"] as String
        }
    }

    buildTypes {
        release {
            signingConfig = signingConfigs.getByName("release")
            proguardFiles(
                getDefaultProguardFile("proguard-android-optimize.txt"),
                "proguard-rules.pro",
            )
            if (huawei) proguardFiles("huawei-rules.pro")
            if (amazon) proguardFiles("amazon-rules.pro")
            ndk {
                debugSymbolLevel = "NONE"
            }
        }
    }

    packaging {
        jniLibs {
            useLegacyPackaging = true
        }
    }
}

dependencies {
    if (huawei) implementation("com.huawei.hms:iap:6.13.0.300")
    if (amazon) implementation("com.amazon.device:amazon-appstore-sdk:3.0.9")

    // Required by flutter_autofill_service: its FlutterAutofillService.onCreate
    // casts the tinylog provider to its own DynamicLevelLoggingProvider, which
    // is registered from this module's resources/META-INF/services.
    implementation("org.tinylog:tinylog-api:2.7.0")
    implementation("org.tinylog:tinylog-impl:2.7.0")
    implementation("org.tinylog:slf4j-tinylog:2.7.0")

    // Passkeys (PasskeyProviderService). Declared directly rather than leaned
    // on via flutter_autofill_service, which happens to pull the same library.
    implementation("androidx.credentials:credentials:1.5.0")
}

flutter {
    source = "../.."
}
