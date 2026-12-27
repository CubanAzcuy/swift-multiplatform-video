plugins { id("com.android.application") }

android {
    namespace = "dev.swiftmultiplatform.tvplayer"
    compileSdk = 37
    sourceSets { getByName("main") { assets.srcDir("../../../assets") } }        // shared with the other platforms
    defaultConfig {
        applicationId = "dev.swiftmultiplatform.tvplayer"
        minSdk = 28
        targetSdk = 36
        versionCode = 1
        versionName = "1.0"
    }
    buildTypes {
        getByName("release") {
            isMinifyEnabled = true
            proguardFiles(getDefaultProguardFile("proguard-android-optimize.txt"))
            signingConfig = signingConfigs.getByName("debug")       // use your own key to publish
        }
    }
}
dependencies { rootProject.childProjects.values.filter { it.name != "app" }.forEach { implementation(project(it.path)) } }       // see settings.gradle.kts
