# Swift Multiplatform Video

Plays video in [Swift Multiplatform](https://github.com/CubanAzcuy/swift-multiplatform) apps. One interface, with a player for each platform behind it.

```swift
import MetalCompose
import MetalComposeRuntime
import MultiplatformVideo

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

- **Android:** the app also adds the Gradle library in `android/`, which brings Media3.
- **Linux:** `apt install libmpv-dev`. This is for development only: its license doesn't fit an app you ship. `Tools/build-libmpv-linux.sh` is meant to
  build an LGPL version for that, but hasn't been run yet.

## Build and test

The package looks for the core library in `../MetalCompose/MetalCompose`, or where `METALCOMPOSE_PATH` says.

```
METALCOMPOSE_PATH=/path/to/MetalCompose swift test
```

## Licenses

AetherEngine is LGPL-3.0 and used unmodified. libmpv and FFmpeg have their own licenses, which depend on how they were built.
