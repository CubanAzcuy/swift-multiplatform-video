// The page Tests/Web/run.ts drives: a player, what it says of itself as text, and a button for each thing to ask of it.
// `globalThis.videoTest` says what to play.
#if os(WASI)
import JavaScriptKit
import SwiftMultiplatformRuntime
import SwiftMultiplatformWebBrowser
import SwiftMultiplatformVideoBrowser

private func setting(_ name: String) -> String { JSObject.global.videoTest.object?[name].string ?? "" }

private func source(_ url: String, start: Int64 = 0, subtitle: Bool = false) -> MediaSource {
    let token = setting("token")
    return MediaSource(url, headers: token.isEmpty ? [:] : ["Authorization": token], startPositionMs: start, title: "A made-up film",
                       subtitles: subtitle ? [SubtitleFile(setting("subtitle"), label: "made-up")] : [])
}

private func described(_ snapshot: PlaybackSnapshot) -> String {
    let state: String
    switch snapshot.state {
    case .idle: state = "idle"
    case .buffering: state = "buffering"
    case .playing: state = "playing"
    case .paused: state = "paused"
    case .ended: state = "ended"
    case .failed(let code): state = "failed \(code)"
    }
    let tracks = snapshot.tracks.map { "\($0.id)\($0.isSelected ? "*" : "")" }.joined(separator: ",")
    return "\(state)|\(snapshot.positionMs)|\(snapshot.durationMs)|\(snapshot.needsTap)|\(tracks)|\(snapshot.videoWidth)x\(snapshot.videoHeight)"
}

@Composable
private func Press(_ name: String, _ action: @escaping () -> Void) {
    BasicText(name, modifier: Modifier.testTag(name).clickable { action() }.padding(8))
}

@Composable
private func Player() {
    let player = rememberVideoPlayer(options: PlayerOptions(mediaSession: true))
    let snapshot = player.snapshot.value
    LaunchedEffect(true) { _ in
        if setting("start") == "now" { player.open(source(setting("url"))) }
    }
    VideoSurface(engine: player, modifier: Modifier.size(320, 180))
    SubtitleOverlay(engine: player, modifier: Modifier.testTag("cue"))
    BasicText(described(snapshot), modifier: Modifier.testTag("state"))
    Press("open") { player.open(source(setting("url"))) }
    Press("open-at") { player.open(source(setting("url"), start: 8000)) }
    Press("open-subtitled") { player.open(source(setting("url"), subtitle: true)) }
    Press("open-file") { player.open(source(setting("file"))) }
    Press("play") { player.play() }
    Press("pause") { player.pause() }
    Press("seek") { player.seek(toMs: 12_000) }
    Press("faster") { player.setSpeed(2) }
    Press("mute") { player.setMuted(true) }
    Press("subtitles-off") { player.selectTrack(.subtitle, id: nil) }
    Press("subtitles-on") { player.selectTrack(.subtitle, id: "sidecar:0") }
    Press("full") { player.setFullScreen(true) }
}

@Composable
private func App() {
    let shown = remember { mutableStateOf(true) }
    Column {
        if shown.value { Player() }
        Press("leave") { shown.value = false }
    }
}

runWebApp { App() }
#endif
