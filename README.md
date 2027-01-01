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
    LaunchedEffect(url) { _ in
        player.open(MediaSource(url))
    }
    VideoPlayer(
        engine: player,
        modifier: Modifier.empty
            .fillMaxWidth()
            .aspectRatio(16 / 9)
    )
}
```

| Platform | Player | State |
|---|---|---|
| iPhone, iPad, Apple TV | [AetherEngine](https://github.com/superuser404notfound/AetherEngine) | Plays in a sample app on the iPhone, iPad and Apple TV simulators. Not yet tried on a device |
| Mac (Catalyst) | [AetherEngine](https://github.com/superuser404notfound/AetherEngine) | Its tests pass (MKV, AV1, subtitles, seeking); not yet tried in an app |
| Android, Android TV | Media3's ExoPlayer | Plays in sample apps on phones and on a SHIELD TV |
| Linux | libmpv (`SwiftMultiplatformVideoMpv`) | Plays in a sample app in a window. Sound not checked |
| Windows | libmpv | Not started |

Needs iOS 17.4, tvOS 17.4 or macOS 14.4 and later.

## What is in it

- `VideoSurface`: the picture alone. `VideoPlayer`: with subtitles and controls, in Apple's look on iPhone, iPad and Mac and in Material on Android and Linux.
  Its full-screen button sets `snapshot.value.isFullScreen` (and turns an Android phone); the app then gives the player the whole page. On Apple TV lay your own controls over a `VideoSurface`.
- `SubtitleOverlay` and `SubtitlePictures`: the subtitles, as text and as pictures (from discs), to lay over a `VideoSurface` with controls of your own.
- `TvVideoPlayer`, in `SwiftMultiplatformVideoTv`: the same for Android TV, with controls for a remote.
- `VideoPlayerEngine`: play, pause, seek, speed, sound, tracks. Its `snapshot` is state that a composable can read.
- `switchTo`: the same video from another address, where it is now. A web page loads it out of sight and takes it over without a pause; elsewhere it is
  opened there. A web page says in `snapshot.roomBps` when the network has room for a bigger stream.
- `PooledVideo` and `VideoPlayerPool`: a few players shared by a long list of videos.
- `PlayerOptions`: media session, playing in the background, picture in picture, repeating, sound off. On Android also how much of a video is held in memory
  (`bufferBytes`) and how much of the played part is kept (`backBufferMs`): a TV box may give an app less memory than the player takes.
  `sessionGoesBack: false` keeps media keys and the like from going back in the video, for an app that sells or limits time;
  `setSessionGoesBack` changes it while a video plays.
- `MediaSource.headers`: for the video's own server. On Android a login in them doesn't go to another server that a redirect or a playlist names, whatever
  its header is called; AetherEngine (iPhone, iPad, Apple TV) holds back the usual ones (`Authorization`, `Cookie`, and those of Plex, Jellyfin and Emby).
  AVPlayer on the Mac and libmpv send them on.
- `seek(toMs:exact:)`: exactly, or to a place nearby that shows sooner, for winding. `setVolume`: the player's own volume, 0 to 1.
- `MediaTrack`: a sound or subtitle track, with its codec, channels, default and forced marks and its number in the file, to find the same track
  on a media server.
- `DeviceMedia(context:)`, Android only: the formats the device decodes and whether in hardware, the sound it passes on over HDMI, the HDR
  kinds the screen shows and the app's memory. For apps that ask a server for the right form of a video.

## Android TV

```swift
import SwiftMultiplatformTvMaterial
import SwiftMultiplatformVideo
import SwiftMultiplatformVideoTv

TvVideoPlayer(engine: player, title: "Big Buck Bunny", subtitle: "2008")
```

Left and right move through the video, faster the longer they are held. The controls hide after five seconds; any arrow brings them back. Back closes an
open list, then hides the controls, and then goes to your own `BackHandler`. [Examples/TvPlayer](Examples/TvPlayer) is a small app with it.

## Set up

```swift
.package(url: "https://github.com/CubanAzcuy/swift-multiplatform-video.git", branch: "main")
```

- **Android:** nothing more in an app made with `swift-multiplatform new`: `swift-multiplatform android build` adds the Kotlin half with Media3.
- **Linux:** add the product `SwiftMultiplatformVideoMpv` and import it where you make a player; `rememberVideoPlayer` and
  `rememberVideoPlayerPool` come from it:

  ```swift
  .product(name: "SwiftMultiplatformVideoMpv", package: "swift-multiplatform-video", condition: .when(platforms: [.linux]))
  ```

  ```swift
  import SwiftMultiplatformVideo
  #if os(Linux)
  import SwiftMultiplatformVideoMpv
  #endif
  ```

  The player needs libmpv 2 (`libmpv.so.2`) when it runs, not when you build: `apt install libmpv2` or your distribution's name for it.
  Without it a player's state is `failed` and `MpvPlayerEngine.isAvailable` is false.

### libmpv and the LGPL

This package contains no code of libmpv's or FFmpeg's and links neither. It loads `libmpv.so.2` while the app runs, so the user or the app
supplies it and can replace it. What that library may be used for depends on how it was built: distributions build it with GPL parts. An app
that isn't under the GPL and ships libmpv needs an LGPL build (mpv's `-Dgpl=false`, FFmpeg without `--enable-gpl`), with the licence texts and
sources that the LGPL asks for. `Tools/build-libmpv-linux.sh` is meant to make such a build, but hasn't been run yet. Loading at run time does
not by itself settle your obligations: ask someone who knows licences before you ship.

The headers in `Sources/CMpv/include/mpv` are mpv's client and render APIs, unchanged, under the ISC licence written in each.

## Build and test

To work on several of these repos at once, put them side by side under their own names and set `SWIFT_MULTIPLATFORM_LOCAL` to that folder. Without it the
neighbours come from GitHub.

```
swift test
```

## Licenses

[Apache License 2.0](LICENSE).

In a web page: [hls.js](https://github.com/video-dev/hls.js) 1.7.5 (Apache 2.0, [its licence](page/LICENSE-hls.js.txt)), unmodified, from the
npm registry (`hls.js-1.7.5.tgz`, sha512 `QeE7+eC4fQ5LoeUbfg86tf6M5Nr9LMPMtRCRN42SsKM7AAKGjNULFFlWfKlNZDtBbFBmwQ8VM/pKIcx7TvNE5g==`).
The files in `page/`, by SHA-256:

```
64d469ad9bb075166d42348a6b71e41239835bbb0c30af7e47ec492203adb849  hls.min.js    (the release's hls.min.mjs, renamed: not every server knows .mjs)
189e7975252973e1c1ca9f108b33575a0b490227119b136e06e4a2af4a86876c  hls.worker.js
```

AetherEngine is LGPL-3.0 and used unmodified. libmpv and FFmpeg have their own licenses, which depend on how they were built.

Want to help? See [Contributing](CONTRIBUTING.md).
