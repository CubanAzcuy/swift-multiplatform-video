# Swift Multiplatform Video

[![License: Apache 2.0](https://img.shields.io/badge/license-Apache_2.0-blue)](LICENSE)
![State: experimental](https://img.shields.io/badge/state-experimental-orange)

Plays video in [Swift Multiplatform](https://github.com/CubanAzcuy/swift-multiplatform) apps. One interface, with a player for each platform behind it.

> [!WARNING]
> **Vibe coded and highly experimental.** Almost all of this code was written by AI, directed by one person. It is not ready for real products:
> expect bugs, missing parts and changes that break your code without notice.

```swift
import SwiftMultiplatform
import SwiftMultiplatformRuntime
import SwiftMultiplatformVideo

@Composable
func Trailer(url: String) {
    let player = rememberVideoPlayer()
    LaunchedEffect(url) { _ in player.open(MediaSource(url)) }
    VideoPlayer(engine: player, modifier: Modifier.empty.fillMaxWidth().aspectRatio(16 / 9))
}
```

| Platform | Player | State |
|---|---|---|
| iPhone, iPad, Apple TV | [AetherEngine](https://github.com/superuser404notfound/AetherEngine) | Written, not yet tried in an app |
| Mac (Catalyst) | AVPlayer | Written, not yet tried in an app |
| Android | Media3's ExoPlayer | Written, not yet tried in an app |
| Linux | libmpv | Plays in tests. Not yet tried in a window or with sound |
| Windows | libmpv | Not started |

Needs iOS 17.4, tvOS 17.4 or macOS 14.4 and later.

## What is in it

- `VideoPlayer`: the picture with controls and subtitles. `VideoSurface` is the picture alone.
- `VideoPlayerEngine`: play, pause, seek, speed, sound, tracks. Its `snapshot` is state that a composable can read.
- `PooledVideo` and `VideoPlayerPool`: a few players shared by a long list of videos.
- `PlayerOptions`: media session, playing in the background, picture in picture, repeating, sound off.

## Set up

```swift
.package(url: "https://github.com/CubanAzcuy/swift-multiplatform-video.git", branch: "main")
```

- **Android:** the app also adds the Gradle library in `android/`, which brings Media3.
- **Linux:** `apt install libmpv-dev`. This is for development only: its license doesn't fit an app you ship. `Tools/build-libmpv-linux.sh` is meant to
  build an LGPL version for that, but hasn't been run yet.

## Build and test

To work on several of these repos at once, put them side by side under their own names and set `SWIFT_MULTIPLATFORM_LOCAL` to that folder. Without it the
neighbours come from GitHub.

```
swift test
```

## Licenses

[Apache License 2.0](LICENSE).

AetherEngine is LGPL-3.0 and used unmodified. libmpv and FFmpeg have their own licenses, which depend on how they were built.

Want to help? See [Contributing](CONTRIBUTING.md).
