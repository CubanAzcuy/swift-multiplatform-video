import SwiftMultiplatformRuntime

/// The player of a web page: a media element behind `WebMediaDriver`, as the players of the other platforms.
public final class WebVideoPlayer: VideoPlayerEngine {
    public let snapshot: MutableState<PlaybackSnapshot> = mutableStateOf(PlaybackSnapshot())
    let driver: any WebMediaDriver
    private let options: PlayerOptions
    private var goesBack: Bool
    private var title = ""
    /// The subtitle files of the source, and the text of those that were fetched.
    private var files: [SubtitleFile] = []
    private var fetched: [Int: [TimedCue]] = [:]
    private var headers: [String: String] = [:]
    private var audio: [WebMediaTrack] = []
    private var inStream: [WebMediaTrack] = []
    private var streamCues: [String] = []
    /// The picked subtitle: a file's track id or the stream's.
    private var subtitle: String?
    private var wantsPlay = false
    /// Counts the sources: what comes back for an earlier one is dropped.
    private var opened = 0
    private var released = false

    public init(driver: any WebMediaDriver, options: PlayerOptions = PlayerOptions()) {
        self.driver = driver
        self.options = options
        goesBack = options.sessionGoesBack
        driver.onEvent = { [weak self] in self?.handle($0) }
        if options.muted { driver.setMuted(true); snapshot.value.isMuted = true }
    }

    public func open(_ source: MediaSource) {
        guard !released else { return }
        opened += 1
        let kept = snapshot.value
        files = source.subtitles
        fetched = [:]
        headers = source.headers
        audio = []
        inStream = []
        streamCues = []
        subtitle = nil
        wantsPlay = true
        title = source.title
        var next = PlaybackSnapshot()
        next.state = .buffering
        next.positionMs = source.startPositionMs
        next.speed = kept.speed
        next.isMuted = kept.isMuted
        next.volume = kept.volume
        next.isFullScreen = kept.isFullScreen
        next.pointer = kept.pointer
        // Still muted for want of a click: the button for the sound stays.
        next.needsTap = kept.needsTap && kept.isMuted
        snapshot.value = next
        driver.open(media(source, startMs: source.startPositionMs))
        // A source with a subtitle file of its own was asked for with it. After `open`, which drops what was being fetched
        // for the source before.
        if !files.isEmpty { select(subtitleId: "sidecar:0") }
        publishTracks()
        if options.mediaSession { driver.setSession(title: title, goesBack: goesBack) }
    }

    private func media(_ source: MediaSource, startMs: Int64) -> WebMedia {
        let path = source.url.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false).first.map { String($0) } ?? ""
        let isHls = source.mimeType.lowercased().hasSuffix("mpegurl") || path.lowercased().hasSuffix(".m3u8")
        return WebMedia(url: source.url, headers: source.headers, isHls: isHls, startMs: startMs, title: source.title)
    }

    public func switchTo(_ source: MediaSource) {
        guard !released else { return }
        // Nothing plays to go over from.
        switch snapshot.value.state {
        case .idle, .ended, .failed:
            var next = source
            next.startPositionMs = snapshot.value.positionMs
            open(next)
            return
        case .buffering, .playing, .paused: break
        }
        // A picked subtitle file stays picked, by its address or else by what it is called.
        let picked = subtitle.flatMap { index($0, "sidecar:") }.flatMap { files.indices.contains($0) ? files[$0] : nil }
        let kept = picked.flatMap { old in
            source.subtitles.firstIndex { $0.url == old.url } ?? source.subtitles.firstIndex { $0.language == old.language && $0.label == old.label }
        }
        let had = Dictionary(uniqueKeysWithValues: fetched.compactMap { i, cues in
            files.indices.contains(i) && !cues.isEmpty ? (i, (files[i].url, cues)) : nil
        })
        files = source.subtitles
        fetched = [:]
        for (_, old) in had {
            if let i = files.firstIndex(where: { $0.url == old.0 }) { fetched[i] = old.1 }
        }
        // What is still being fetched was asked for the source before.
        opened += 1
        headers = source.headers
        title = source.title
        // What was said of the stream before is not said of this one.
        snapshot.value.trouble = nil
        snapshot.value.roomBps = nil
        driver.switchTo(media(source, startMs: snapshot.value.positionMs))
        if picked != nil { select(subtitleId: kept.map { "sidecar:\($0)" }) }
        publishTracks()
        if options.mediaSession { driver.setSession(title: title, goesBack: goesBack) }
    }

    public func play() {
        guard !released else { return }
        wantsPlay = true
        // Muted for want of a click, it still wants one for the sound.
        if !snapshot.value.isMuted { snapshot.value.needsTap = false }
        driver.play()
    }

    public func pause() {
        guard !released else { return }
        wantsPlay = false
        driver.pause()
    }

    public func seek(toMs: Int64) {
        guard !released else { return }
        let target = PlaybackTime.clamped(toMs, snapshot.value.durationMs)
        snapshot.value.positionMs = target
        showCues()
        driver.seek(toMs: target)
    }

    public func setSpeed(_ speed: Float) {
        guard !released else { return }
        snapshot.value.speed = speed
        driver.setSpeed(speed)
    }

    public func setMuted(_ muted: Bool) {
        guard !released else { return }
        snapshot.value.isMuted = muted
        if !muted { snapshot.value.needsTap = false }
        driver.setMuted(muted)
    }

    public func setVolume(_ volume: Float) {
        guard !released else { return }
        snapshot.value.volume = min(max(volume, 0), 1)
        driver.setVolume(snapshot.value.volume)
    }

    public func setStatsWatched(_ on: Bool) {
        guard !released else { return }
        driver.setStatsWatched(on)
        if !on { snapshot.value.stats = nil }
    }

    public func setSessionGoesBack(_ on: Bool) {
        goesBack = on
        if options.mediaSession && !released { driver.setSession(title: title, goesBack: on) }
    }

    public func selectTrack(_ kind: TrackKind, id: String?) {
        guard !released else { return }
        switch kind {
        case .audio:
            if let id, let index = index(id, "audio:"), audio.indices.contains(index) { driver.selectAudio(index) }
        case .subtitle:
            select(subtitleId: id)
            publishTracks()
        case .video: break
        }
    }

    public func setFullScreen(_ on: Bool) {
        guard !released else { return }
        driver.setFullScreen(on)
    }

    public func release() {
        guard !released else { return }
        released = true
        opened += 1
        driver.onEvent = nil
        driver.release()
        snapshot.value = PlaybackSnapshot()
    }

    private func index(_ id: String, _ prefix: String) -> Int? {
        id.hasPrefix(prefix) ? Int(id.dropFirst(prefix.count)) : nil
    }

    private func select(subtitleId id: String?) {
        subtitle = id
        let stream = id.flatMap { index($0, "text:") }
        driver.selectSubtitle(stream)
        streamCues = []
        let picked = id.flatMap { index($0, "sidecar:") }.flatMap { files.indices.contains($0) ? $0 : nil }
        // A file of pictures is the page's to draw; its lines stay empty.
        let pictures = picked.map { files[$0] }.flatMap { isPictures($0) ? $0 : nil }
        driver.showPictures(pictures?.url, headers: pictures == nil ? [:] : headers)
        if let file = picked, pictures == nil, fetched[file] == nil {
            let asked = opened
            fetched[file] = []
            driver.fetchText(files[file].url, headers: headers) { [weak self] text in
                guard let self, asked == opened else { return }
                // One that couldn't be had is asked for again when it is picked again.
                fetched[file] = text.map(subtitleCues)
                showCues()
            }
        }
        showCues()
    }

    private func isPictures(_ file: SubtitleFile) -> Bool { file.mimeType.lowercased() == "application/pgs" }

    private func showCues() {
        let cues: [SubtitleCue]
        if let subtitle, let file = index(subtitle, "sidecar:") {
            let now = snapshot.value.positionMs
            cues = (fetched[file] ?? []).filter { $0.startMs <= now && now < $0.endMs }.map { SubtitleCue($0.text) }
        } else {
            cues = subtitle == nil ? [] : streamCues.map { SubtitleCue($0) }
        }
        if snapshot.value.cues != cues { snapshot.value.cues = cues }
    }

    private func publishTracks() {
        var tracks: [MediaTrack] = audio.enumerated().map { i, track in
            MediaTrack(id: "audio:\(i)", kind: .audio, label: track.label, language: track.language, isSelected: track.isSelected)
        }
        tracks += inStream.enumerated().map { i, track in
            MediaTrack(id: "text:\(i)", kind: .subtitle, label: track.label, language: track.language, isSelected: subtitle == "text:\(i)")
        }
        tracks += files.enumerated().map { i, file in
            var track = MediaTrack(id: "sidecar:\(i)", kind: .subtitle, label: file.label, language: file.language, isSelected: subtitle == "sidecar:\(i)")
            track.isExternal = true
            return track
        }
        if snapshot.value.tracks != tracks { snapshot.value.tracks = tracks }
    }

    private func handle(_ event: WebMediaEvent) {
        guard !released else { return }
        if case .failed = snapshot.value.state, case .state = event { return }
        var next = snapshot.value
        switch event {
        case .state(let now):
            guard opened > 0 else { return }
            next.positionMs = now.positionMs
            next.durationMs = now.durationMs
            next.bufferedMs = now.bufferedMs
            next.videoWidth = now.width
            next.videoHeight = now.height
            // The element's own play or pause (the system, a media key) counts as asked.
            if now.ready && !now.ended { wantsPlay = !now.paused }
            if now.ended { next.state = .ended }
            // Refused by the browser: it waits for a tap, loaded or not.
            else if next.needsTap && now.paused { next.state = .paused }
            else if !now.ready || (now.waiting && !now.paused) { next.state = .buffering }
            else if now.paused { next.state = .paused }
            else { next.state = .playing; if !next.isMuted { next.needsTap = false } }
        case .blocked:
            wantsPlay = false
            next.needsTap = true
            next.state = .paused
        case .soundRefused:
            next.isMuted = true
            next.needsTap = true
        case .trouble(let trouble):
            next.trouble = trouble
        case .room(let bitsPerSecond):
            next.roomBps = bitsPerSecond
        case .stats(let stats):
            next.stats = stats
        case .failed(let code):
            next.state = .failed(code)
        case .audioTracks(let tracks):
            audio = tracks
            publishTracks()
            return
        case .subtitleTracks(let tracks):
            inStream = tracks
            publishTracks()
            return
        case .cues(let lines):
            streamCues = lines
            showCues()
            return
        case .fullScreen(let on):
            next.isFullScreen = on
        case .pointer(let use):
            next.pointer = use
        case .command(let command):
            switch command {
            case .play: play()
            case .pause: pause()
            case .seekBy(let ms): if ms > 0 || goesBack { seek(toMs: snapshot.value.positionMs + ms) }
            case .seekTo(let ms): if goesBack || ms > snapshot.value.positionMs { seek(toMs: ms) }
            }
            return
        }
        if next != snapshot.value { snapshot.value = next }
        showCues()
    }
}
