plugins { id("com.android.library") }

// The Kotlin half of SwiftMultiplatformPlayer: Media3's ExoPlayer. Apps without video leave this out and carry no Media3.
android {
    namespace = "dev.swiftmultiplatform.player"
    compileSdk = 37
    defaultConfig { minSdk = 29; consumerProguardFiles("consumer-rules.pro") }
}

dependencies {
    val media3 = "1.11.2"
    implementation("androidx.media3:media3-exoplayer:$media3")
    implementation("androidx.media3:media3-exoplayer-hls:$media3")
    implementation("androidx.media3:media3-exoplayer-dash:$media3")
    implementation("androidx.media3:media3-session:$media3")
}
