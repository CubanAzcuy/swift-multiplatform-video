import SwiftMultiplatformRuntime
import SwiftMultiplatformWeb

/// One cue of a subtitle file.
struct TimedCue: Equatable {
    var startMs: Int64
    var endMs: Int64
    var text: String
}

/// WebVTT and SubRip, which differ only in small things: cues are blocks with a `-->` line, the text below it. Styling tags are
/// taken out; what isn't a cue (headers, notes, styles) is passed over.
func subtitleCues(_ file: String) -> [TimedCue] {
    var cues: [TimedCue] = []
    var current: TimedCue?
    var lines: [String] = []
    func finish() {
        if var cue = current, !lines.isEmpty {
            cue.text = lines.joined(separator: "\n")
            cues.append(cue)
        }
        current = nil
        lines = []
    }
    // Split by scalar: "\r\n" is one character.
    for part in file.unicodeScalars.split(separator: "\n", omittingEmptySubsequences: false) {
        var scalars = part
        while scalars.last == "\r" { scalars.removeLast() }
        let line = String(scalars)
        if line.allSatisfy(\.isWhitespace) {
            finish()
        } else if current == nil {
            let parts = line.split(separator: " ", omittingEmptySubsequences: true)
            if let arrow = parts.firstIndex(of: "-->"), arrow > 0, arrow + 1 < parts.count,
               let start = cueTime(parts[arrow - 1]), let end = cueTime(parts[arrow + 1]) {
                current = TimedCue(startMs: start, endMs: end, text: "")
            }
        } else {
            let text = plainCueText(line)
            if !text.isEmpty { lines.append(text) }
        }
    }
    finish()
    return cues.sorted { $0.startMs < $1.startMs }
}

/// "01:02:03.400", "02:03.400" or "01:02:03,400".
private func cueTime(_ text: Substring) -> Int64? {
    let parts = text.split(separator: ":", omittingEmptySubsequences: false)
    guard parts.count == 2 || parts.count == 3, let last = parts.last else { return nil }
    let seconds = last.split(whereSeparator: { $0 == "." || $0 == "," })
    guard seconds.count == 2, let whole = Int64(seconds[0]), let millis = Int64(seconds[1]) else { return nil }
    var total: Int64 = 0
    for part in parts.dropLast() {
        guard let number = Int64(part) else { return nil }
        total = total * 60 + number
    }
    return (total * 60 + whole) * 1000 + millis
}

/// Without `<i>`-like tags and `{\an8}`-like ones, with the few entities WebVTT has.
private func plainCueText(_ line: String) -> String {
    var out = ""
    var closing: Character?
    for character in line {
        if let end = closing {
            if character == end { closing = nil }
        } else if character == "<" {
            closing = ">"
        } else if character == "{" {
            closing = "}"
        } else {
            out.append(character)
        }
    }
    for (entity, character) in [("&lt;", "<"), ("&gt;", ">"), ("&nbsp;", " "), ("&lrm;", ""), ("&rlm;", ""), ("&amp;", "&")] {
        var from = out.startIndex
        var replaced = ""
        var i = out.startIndex
        while i < out.endIndex {
            if out[i...].hasPrefix(entity) {
                replaced += out[from ..< i] + character
                i = out.index(i, offsetBy: entity.count)
                from = i
            } else {
                i = out.index(after: i)
            }
        }
        out = replaced + out[from...]
    }
    return out
}

/// The subtitles that are text. Place it at the bottom of the video.
public func SubtitleOverlay(engine: any VideoPlayerEngine, modifier: Modifier = .empty, file: StaticString = #fileID, line: UInt = #line, column: UInt = #column) {
    let text = engine.snapshot.value.cues.map(\.text).filter { !$0.isEmpty }.joined(separator: "\n")
    guard !text.isEmpty else { return }
    Text(text, modifier: modifier.background(Color(0xB0000000), shape: RoundedCornerShape(4)).padding(horizontal: 8, vertical: 2),
         color: .white, fontSize: 16.sp, textAlign: .center, file: file, line: line, column: column)
}

/// Picture subtitles: nothing here. The page draws a PGS file's own (`WebMediaDriver.showPictures`), inside the video's surface.
public func SubtitlePictures(engine: any VideoPlayerEngine, modifier: Modifier = .empty, contentMode: VideoContentMode = .fit) {}
