/*
 * Copyright 2026 The Android Open Source Project
 *
 * Licensed under the Apache License, Version 2.0 (the "License");
 * you may not use this file except in compliance with the License.
 * You may obtain a copy of the License at
 *
 *      http://www.apache.org/licenses/LICENSE-2.0
 *
 * Unless required by applicable law or agreed to in writing, software
 * distributed under the License is distributed on an "AS IS" BASIS,
 * WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
 * See the License for the specific language governing permissions and
 * limitations under the License.
 */
// Modified for SwiftMultiplatform: a list of videos, and the one that was picked with the controls for a remote.
import SwiftMultiplatformTvMaterial
import SwiftMultiplatformRuntime
import SwiftMultiplatformVideo
import SwiftMultiplatformVideoTv

struct Film { let title: String, detail: String, source: MediaSource }

let films = [
    Film(title: "Test card", detail: "16 seconds, two sound tracks, subtitles", source: MediaSource("asset:clip.mp4", subtitles: [SubtitleFile("asset:clip_es.vtt", language: "es", label: "Spanish")])),
    Film(title: "Nothing here", detail: "What a missing video looks like", source: MediaSource("asset:missing.mp4")),
]

@Composable
func TvPlayerApp() {
    let picked = remember { mutableStateOf(Int?.none) }
    MaterialTheme(colorScheme: darkColorScheme()) {
        Surface(Modifier.empty.fillMaxSize(), shape: .rectangle) {
            if let i = picked.value { PlayerScreen(films[i]) { picked.value = nil } } else { FilmList { picked.value = $0 } }
        }
    }
}

@Composable
private func FilmList(onPick: @escaping (Int) -> Void) {
    let first = remember { FocusRequester() }
    Column(Modifier.empty.padding(horizontal: 48, vertical: 32), spacing: 12) {
        Text("Videos", modifier: Modifier.empty.padding(horizontal: 16), style: MaterialThemeValues.typography.headlineLarge)
        for (i, film) in films.enumerated() {
            key(i) {
                ListItem(selected: false, onClick: { onPick(i) }, headlineContent: { Text(film.title) }, modifier: i == 0 ? Modifier.empty.width(480).focusRequester(first) : .empty.width(480),
                         supportingContent: { Text(film.detail) })
            }
        }
    }
    LaunchedEffect(0) { _ in _ = first.requestFocus() }
}

@Composable
private func PlayerScreen(_ film: Film, onBack: @escaping () -> Void) {
    let player = rememberVideoPlayer(options: PlayerOptions(mediaSession: true))
    LaunchedEffect(film.title) { _ in player.open(film.source); player.play() }
    // The controls' own Back comes first: it closes a list, then hides them.
    BackHandler { onBack() }
    TvVideoPlayer(engine: player, title: film.title, subtitle: film.detail, modifier: Modifier.empty.fillMaxSize())
}
