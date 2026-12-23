allprojects {
    repositories {
        google()
        mavenCentral()
        // Only for the AppGallery build (app/build.gradle.kts).
        if (System.getenv("CRYPTKEEP_STORE") == "huawei") {
            maven { url = uri("https://developer.huawei.com/repo/") }
        }
    }
}

val newBuildDir: Directory =
    rootProject.layout.buildDirectory
        .dir("../../build")
        .get()
rootProject.layout.buildDirectory.value(newBuildDir)

subprojects {
    val newSubprojectBuildDir: Directory = newBuildDir.dir(project.name)
    project.layout.buildDirectory.value(newSubprojectBuildDir)
}
// mobile_scanner counts on Android Gradle 9's own Kotlin, which this project has
// switched off (gradle.properties) because other plugins cannot use it yet. It
// gets the Kotlin plugin from here instead.
subprojects {
    if (name == "mobile_scanner") {
        plugins.withId("com.android.library") {
            apply(plugin = "org.jetbrains.kotlin.android")
        }
    }
}
// file_picker still asks for Android 34 while the plugins it uses need 36.
subprojects {
    plugins.withId("com.android.library") {
        extensions.configure<com.android.build.api.variant.LibraryAndroidComponentsExtension>("androidComponents") {
            finalizeDsl { if ((it.compileSdk ?: 0) < 36) it.compileSdk = 36 }
        }
    }
}
subprojects {
    project.evaluationDependsOn(":app")
}

tasks.register<Delete>("clean") {
    delete(rootProject.layout.buildDirectory)
}
