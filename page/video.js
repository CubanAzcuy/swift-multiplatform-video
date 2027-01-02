// The browser's side of the web video player: a <video> element, and hls.js for HLS. It is loaded when the first video starts.
//
// The login: `headers` go only to the server the video came from. A request that carries them follows no redirect (the browser
// would take them along), and a token in the query of an address is taken out, so that it is neither sent twice nor shows in the
// browser's console.

import Hls from "./hls.min.js";
import { drawSet, PgsReader, setAt } from "./pgs.js";

const TOKEN_PARAMETERS = ["api_key", "apikey", "x-plex-token"];
const EVENTS = ["loadstart", "loadedmetadata", "loadeddata", "canplay", "play", "playing", "pause", "waiting", "stalled",
  "seeking", "seeked", "timeupdate", "durationchange", "progress", "ratechange", "volumechange", "resize", "ended"];

// The address as it may be asked for, and what goes with it.
function request(url, source) {
  const target = new URL(url, source.base);
  if (!source.headers.length) return { url: target.href, headers: [], redirect: "follow" };
  for (const name of [...target.searchParams.keys()]) {
    if (TOKEN_PARAMETERS.includes(name.toLowerCase())) target.searchParams.delete(name);
  }
  const own = target.origin === source.origin;
  return { url: target.href, headers: own ? source.headers : [], redirect: own ? "error" : "follow" };
}

function send(url, source, more, signal) {
  const asked = request(url, source);
  return fetch(asked.url, {
    headers: [...asked.headers, ...more],
    redirect: asked.redirect,
    credentials: "omit",
    referrerPolicy: "no-referrer",
    signal,
  });
}

function makeSource(url, names, values) {
  const target = new URL(url, document.baseURI);
  return { base: target.href, origin: target.origin, headers: names.map((name, i) => [name, values[i]]), open: 0 };
}

const stats = () => ({
  aborted: false, loaded: 0, total: 0, retry: 0, chunkCount: 0, bwEstimate: 0,
  loading: { start: 0, first: 0, end: 0 }, parsing: { start: 0, end: 0 }, buffering: { start: 0, first: 0, end: 0 },
});

// hls.js's loader over `fetch` (its own uses XHR, which follows redirects by itself).
function loaderFor(source) {
  return class {
    constructor() {
      this.stats = stats();
      this.context = null;
      this.controller = null;
      this.timer = 0;
      this.response = null;
    }

    destroy() {
      this.abort();
    }

    abort() {
      clearTimeout(this.timer);
      if (this.controller && !this.stats.loading.end) {
        this.stats.aborted = true;
        this.controller.abort();
      }
      this.controller = null;
    }

    load(context, config, callbacks) {
      this.context = context;
      const stats = this.stats;
      const controller = new AbortController();
      this.controller = controller;
      stats.loading.start = performance.now();
      const policy = config.loadPolicy ?? {};
      const late = () => {
        this.abort();
        callbacks.onTimeout(stats, context, null);
      };
      this.wait(late, policy.maxTimeToFirstByteMs || config.timeout || 20000);
      const more = context.rangeEnd ? [["Range", `bytes=${context.rangeStart}-${context.rangeEnd - 1}`]] : [];
      source.open++;
      send(context.url, source, more, controller.signal).then(async (response) => {
        stats.loading.first = performance.now();
        this.response = response;
        clearTimeout(this.timer);
        this.wait(late, policy.maxLoadTimeMs || 120000);
        if (!response.ok) {
          clearTimeout(this.timer);
          stats.loading.end = performance.now();
          callbacks.onError({ code: response.status, text: "the server refused" }, context, null, stats);
          return;
        }
        const data = context.responseType === "arraybuffer" ? await response.arrayBuffer() : await response.text();
        clearTimeout(this.timer);
        if (controller.signal.aborted) return;
        stats.loaded = stats.total = data.byteLength ?? data.length;
        stats.loading.end = Math.max(performance.now(), stats.loading.first);
        callbacks.onProgress?.(stats, context, data, null);
        // `response.url` is where the data came from, which relative addresses in a playlist start at.
        callbacks.onSuccess({ url: response.url, data, code: response.status }, stats, context, null);
      }).catch(() => {
        clearTimeout(this.timer);
        if (controller.signal.aborted) return;
        stats.loading.end = performance.now();
        // The browser's own words can repeat the address.
        callbacks.onError({ code: 0, text: "the request failed" }, context, null, stats);
      }).finally(() => source.open--);
    }

    // hls.js says `Infinity` for no limit, which `setTimeout` takes for "at once".
    wait(late, ms) {
      if (Number.isFinite(ms)) this.timer = setTimeout(late, ms);
    }

    getCacheAge() {
      const age = this.response?.headers.get("age");
      return age ? Number(age) : null;
    }

    getResponseHeader(name) {
      return this.response?.headers.get(name) ?? null;
    }
  };
}

// Seconds loaded from `position` on, without a gap (a small one before it counts as none).
export function loadedAhead(ranges, position) {
  for (const [start, end] of ranges) if (start <= position + 0.5 && end > position) return end - position;
  return 0;
}

// WebKit can sit still at a start with the data loaded (seen with HEVC and H.264 alike, mostly resumed mid-film): a start,
// and only a start, is looked at again and nudged if it has not moved from `at`.
export function standsAtStart(state, at) {
  return !state.paused && !state.seeking && !state.hidden && state.position === at && state.ahead >= 2;
}

// How fast the server delivers, as a multiple of playing speed, over the last segments: [seconds of video, ms to get it].
export function speedOf(samples) {
  const length = samples.reduce((sum, s) => sum + s[0], 0), took = samples.reduce((sum, s) => sum + s[1], 0);
  return took > 0 ? (length * 1000) / took : 0;
}

// How far ahead hls.js reads, as jellyfin-web sets it (`setSrcWithHlsJs`): 30 seconds, but 6 in Chrome, Edge and Firefox
// when 25 Mbps or more is asked for, which they cannot hold in bigger pieces (hls.js issue 876). What is asked for is read
// from the server's address for the stream.
export function bufferSeconds(url, userAgent) {
  const bits = (name) => Number(new RegExp(`[?&]${name}=(\\d+)`, "i").exec(url)?.[1] ?? 0);
  const small = /(Chrome|Edg|Firefox)\//.test(userAgent) && !/OPR\//.test(userAgent);
  return small && bits("VideoBitrate") + bits("AudioBitrate") >= 25e6 ? 6 : 30;
}

// Stalls enough to ask for less: three within a minute, and no sooner than a minute after the last asking.
export function repeatedStalls(stalls, now, lastAsked) {
  return stalls.filter((at) => now - at < 60000).length >= 3 && now - lastAsked >= 60000;
}

// Who is to blame for segments coming slowly: the server, when most of the time goes by before the first byte; else the network.
// `samples` are `[seconds of video, ms in all, ms waited]`.
export function blame(samples) {
  const took = samples.reduce((sum, s) => sum + s[1], 0), waited = samples.reduce((sum, s) => sum + s[2], 0);
  return waited > took - waited ? "server" : "network";
}

// The picture that plays, of the ones a playlist offers. Not the first: Jellyfin offers an HDR film as it is and converted, and
// hls.js sorts the converted ones to the front. Before one plays, the one being loaded.
export function playingLevel(hls) {
  const levels = hls?.levels ?? [];
  return levels[hls?.currentLevel] ?? levels[hls?.loadLevel] ?? levels[0];
}

// What a fatal network error of hls.js gets, as jellyfin-web has it: loading starts again, unless the server refused (400 or
// more) or there was no answer at all (0: hls.js has given up asking by then). Without a playlist there is nothing to start.
export function networkStep(code, hasPlaylist) {
  return code >= 400 || code === 0 || !hasPlaylist ? "fail" : "reload";
}

// What a media error gets, as jellyfin-web has it (`handleHlsJsMediaError`): a recovery, then one with the other sound codec,
// neither sooner than 3 seconds after the last of its kind.
export function mediaStep(now, recovered, swapped) {
  return now - recovered > 3000 ? "recover" : now - swapped > 3000 ? "swap" : "fail";
}

// What a pause waited for: with data loaded it is the decoder, else whoever the segments came slowly from.
export function waitedFor(ahead, samples) {
  return ahead >= 1 ? "decoder" : samples.length ? blame(samples) : "data";
}

// Bits a second while segments were arriving (the wait for their first byte aside); -1 while unknown.
export function arrivalOf(samples) {
  const bytes = samples.reduce((sum, s) => sum + (s[3] ?? 0), 0), ms = samples.reduce((sum, s) => sum + s[1] - s[2], 0);
  return bytes > 0 && ms > 0 ? Math.round((bytes * 8000) / ms) : -1;
}

// Room to ask for more: a minute into the stream, none of the last 90 s stalled, 20 s loaded ahead, and how fast it arrives
// known. `calmSince` is when the stream was opened.
export function hasRoom(stalls, now, calmSince, ahead, arrival) {
  return now - calmSince >= 60000 && ahead >= 20 && arrival > 0 && stalls.every((at) => now - at >= 90000);
}

// Where the next stream is made ready: this far beyond the picture, so that it is loaded before the picture gets there.
export function leadSeconds(ahead) {
  return Math.max(4, Math.min(8, ahead - 2));
}

// What a switch does now. `at` and `start` are seconds of video: where the picture is, and where the next stream waits.
// "retarget": the picture got past it; "swap": it is there and the next one is ready.
export function switchStep(at, start, ready) {
  if (at > start + 0.25) return "retarget";
  return ready && at >= start - 0.1 ? "swap" : "wait";
}

// A mouse moving over the player: "moving" until it has rested `STILL_AFTER` ms (not over a control, not while paused),
// then "still"; "none" once a key is used, which leaves hiding the controls to the app's own timer.
export const STILL_AFTER = 3000;
export class Resting {
  constructor() {
    this.state = "none";
    this.at = 0;
    this.over = false;
  }

  // Each of these answers the new state, or null when it is the same.
  moved(now, overControl) {
    this.at = now;
    this.over = overControl;
    return this.to("moving");
  }

  key() {
    return this.to("none");
  }

  step(now, paused) {
    if (this.state !== "moving") return null;
    if (paused) this.at = now;
    return this.over || now - this.at < STILL_AFTER ? null : this.to("still");
  }

  to(state) {
    if (state === this.state) return null;
    this.state = state;
    return state;
  }
}

// What a resting pointer must not hide: the player's buttons, sliders and timeline.
const CONTROLS = "button,input,[role=button],[role=slider],[aria-label=Timeline],[data-testid=volume]";

const VIDEO_STYLE = "display:block;width:100%;height:100%;object-fit:contain;pointer-events:none";

// How long the next stream may take to be ready, and how long a ready one waits for a paused picture.
const SWITCH_LIMIT = 30000;

function makeVideo() {
  const video = document.createElement("video");
  video.playsInline = true;
  video.preload = "auto";
  video.style.cssText = VIDEO_STYLE;
  return video;
}

function rangesOf(video) {
  const ranges = [];
  for (let i = 0; i < video.buffered.length; i++) ranges.push([video.buffered.start(i), video.buffered.end(i)]);
  return ranges;
}

// What the server says it does with the picture, from its own address for the stream.
function howOf(url, isHls) {
  const reasons = /[?&]transcodereasons=([^&]*)/i.exec(url)?.[1] ?? "";
  return !isHls ? "direct" : /allowvideostreamcopy=false/i.test(url) || /video|bitrate/i.test(reasons) ? "converted" : "copied";
}

class Player {
  constructor(emit) {
    this.emit = emit;
    this.hls = null;
    this.source = null;
    this.start = 0;
    this.started = false;
    this.wanted = false;
    this.failed = false;
    this.recovered = this.swapped = -Infinity;
    this.unstuck = false;
    // When less was last asked for: it lasts beyond the stream it was asked about.
    this.askedForLess = -Infinity;
    // The pauses for want of data, of every stream of this player, and the last few readings of what was loaded ahead.
    this.pauses = [];
    this.aheads = [];
    this.aheadAt = -Infinity;
    this.speed = 1;
    // Stats are measured only while someone reads them.
    this.watched = false;
    this.watching = 0;
    this.host = null;
    this.observer = null;
    this.texts = new AbortController();
    this.pictures = null;
    this.session = false;
    this.enteredFullScreen = false;
    // The stream being made ready to take over, and the picked subtitle of the stream's own.
    this.next = null;
    this.textIndex = -1;
    // The tracks to pick again on a stream opened in place of a switch.
    this.restore = null;
    this.toldRoomAt = -Infinity;
    this.fit = "contain";
    const video = this.video = makeVideo();
    // The waiting ring: turned by the compositor, so it goes on turning however busy the page's thread is.
    const ring = this.ring = document.createElement("div");
    ring.setAttribute("role", "progressbar");
    ring.setAttribute("aria-label", "Loading");
    ring.style.cssText = "position:absolute;left:0;top:0;right:0;bottom:0;margin:auto;width:48px;height:48px;box-sizing:border-box;"
      + "border-radius:50%;border:4px solid rgba(255,255,255,0.25);border-top-color:#fff;pointer-events:none;display:none";
    this.wire(video);
    this.onFullScreen = () => {
      const on = !!(document.fullscreenElement ?? document.webkitFullscreenElement);
      if (!on) this.enteredFullScreen = false;
      this.emit("fullScreen", on);
    };
    document.addEventListener("fullscreenchange", this.onFullScreen);
    document.addEventListener("webkitfullscreenchange", this.onFullScreen);
    this.resting = new Resting();
    this.restingTimer = setInterval(() => this.pointer(this.resting.step(performance.now(), this.video.paused)), 250);
    this.onPointer = (event) => {
      if (event.pointerType !== "mouse") return;
      const under = document.elementFromPoint?.(event.clientX, event.clientY);
      this.pointer(this.resting.moved(performance.now(), !!under?.closest(CONTROLS)));
    };
    this.onKey = () => this.pointer(this.resting.key());
    window.addEventListener("pointermove", this.onPointer, true);
    window.addEventListener("keydown", this.onKey, true);
  }

  // What the player listens to on the element that shows the picture; the one before it is let go of.
  wire(video) {
    this.wired?.abort();
    const { signal } = this.wired = new AbortController();
    const on = (type, listener) => video.addEventListener(type, listener, { signal });
    for (const type of EVENTS) on(type, () => this.report());
    // Asked again when it is ready: a `play()` from before the source was there can have been dropped.
    on("canplay", () => {
      if (this.wanted && !this.ran && video.paused && !this.failed && this.source) this.play();
    });
    on("playing", () => {
      this.ran = true;
      this.endPause();
    });
    for (const type of ["pause", "seeking"]) on(type, () => this.endPause());
    on("loadedmetadata", () => (this.loadingMs ??= Math.round(performance.now() - this.openedAt)));
    on("waiting", () => this.ranDry());
    on("error", () => {
      const code = video.error?.code;
      // A picture the element gives up on while hls.js feeds it is recovered as hls.js's own media errors are.
      if (this.hls) return code === 3 ? this.recoverMedia() : undefined;
      if (!video.getAttribute("src")) return;
      this.fail(code === 2 ? "ERROR_CODE_IO_NETWORK_CONNECTION_FAILED" : code === 3 ? "ERROR_CODE_DECODING_FAILED"
        : "ERROR_CODE_PARSING_CONTAINER_UNSUPPORTED");
    });
  }

  // A resting pointer is not shown over the picture either.
  pointer(state) {
    if (!state) return;
    this.hidePointer(state === "still");
    this.emit("pointer", state);
  }

  // By a sheet made in script: the page's policy allows no style written into it.
  hidePointer(hidden) {
    if (!this.noPointer && hidden) {
      this.noPointer = new CSSStyleSheet();
      this.noPointer.replaceSync("*, *::before, *::after { cursor: none !important }");
    }
    if (!this.noPointer) return;
    const others = document.adoptedStyleSheets.filter((sheet) => sheet !== this.noPointer);
    document.adoptedStyleSheets = hidden ? [...others, this.noPointer] : others;
  }

  // Shown a moment after the waiting starts, gone as soon as the picture moves.
  spin(wanted) {
    const ring = this.ring;
    if (wanted === (ring.style.display !== "none")) return;
    ring.style.display = wanted ? "block" : "none";
    if (!wanted) return ring.getAnimations?.().forEach((animation) => animation.cancel());
    ring.animate?.([{ transform: "rotate(0deg)" }, { transform: "rotate(360deg)" }], { duration: 900, iterations: Infinity });
    ring.animate?.([{ opacity: 0 }, { opacity: 1 }], { delay: 300, duration: 1, fill: "backwards" });
  }

  report() {
    const v = this.video;
    if (!this.source || this.failed) return;
    if (v.readyState >= 2 && !this.started) {
      this.started = true;
      this.firstPictureMs = Math.round(performance.now() - this.openedAt - (this.loadingMs ?? 0));
      // Sound without the picture the film has: this browser couldn't decode it after all.
      if (!v.videoWidth && (!this.hls || playingLevel(this.hls)?.videoCodec)) return this.fail("ERROR_CODE_DECODING_FAILED");
    }
    if (this.started && !this.unstuck) {
      this.unstuck = true;
      this.unstick();
    }
    // A reading a second of what is loaded ahead, from the element's own events: a pause says what there was before it.
    const now = performance.now();
    if (now - this.aheadAt >= 1000) {
      this.aheadAt = now;
      this.aheads.push(this.ahead());
      if (this.aheads.length > 6) this.aheads.shift();
      this.lookForRoom(now);
    }
    // Waiting: not begun, seeking or run dry. Not while a click is wanted.
    this.spin(this.wanted && !v.ended && (!this.started || v.seeking || (v.readyState < 3 && !v.paused)));
    const position = !this.started && v.currentTime === 0 ? this.start : v.currentTime;
    const length = Number.isFinite(v.duration) ? v.duration : 0;
    let buffered = 0;
    for (let i = 0; i < v.buffered.length; i++) {
      if (v.buffered.start(i) <= v.currentTime + 0.5) buffered = Math.max(buffered, v.buffered.end(i));
    }
    this.emit("state", Math.round(position * 1000), Math.round(length * 1000), Math.round(buffered * 1000), v.paused,
      this.started, v.readyState < 3, v.ended, v.videoWidth, v.videoHeight);
  }

  lookForRoom(now) {
    const v = this.video;
    if (!this.ran || this.next || v.paused || v.seeking || v.ended || document.hidden || now - this.toldRoomAt < 60000) return;
    const arrival = arrivalOf(this.samples);
    if (!hasRoom(this.stalls, now, this.openedAt, this.ahead(), arrival)) return;
    this.toldRoomAt = now;
    this.emit("room", arrival);
  }

  unstick() {
    if (!/Apple/.test(navigator.vendor)) return;
    const source = this.source, video = this.video;
    const look = (after, then) => {
      const at = video.currentTime;
      setTimeout(() => {
        if (this.source !== source || this.failed) return;
        const state = { position: video.currentTime, paused: video.paused, seeking: video.seeking, hidden: document.hidden,
          ahead: this.ahead() };
        if (standsAtStart(state, at)) {
          this.say("stood at the start, nudged");
          video.currentTime = at + 0.1;
        }
        then?.();
      }, after);
    };
    look(400, () => look(4000));
  }

  ahead() {
    return loadedAhead(rangesOf(this.video), this.video.currentTime);
  }

  // Run dry while playing. Three times a minute is what asks for less: of the network, or of the server when it is the one that
  // is late (a server converting the picture slower than it plays keeps up with a smaller picture).
  ranDry() {
    const v = this.video, now = performance.now();
    // The moment after a seek is no sign of anything.
    if (!this.ran || v.seeking || v.paused || v.ended || document.hidden || now - this.soughtAt <= 3000) return;
    const ahead = this.ahead();
    this.endPause();
    this.pauses.push({ at: v.currentTime, began: now, ms: -1, before: this.aheads[0] ?? ahead, for: waitedFor(ahead, this.samples) });
    if (this.pauses.length > 50) this.pauses.shift();
    if (ahead >= 1) return;
    this.stalls.push(now);
    this.say("stalled");
    if (repeatedStalls(this.stalls, now, this.askedForLess)) {
      this.askedForLess = now;
      this.emit("trouble", blame(this.samples));
    }
    this.report();
  }

  endPause() {
    const last = this.pauses.at(-1);
    if (last && last.ms < 0) last.ms = Math.round(performance.now() - last.began);
  }

  // What the stream does, for the player's menu and its stats. -1 and "" are what isn't known.
  measure() {
    if (!this.source || this.failed) return;
    const v = this.video, quality = v.getVideoPlaybackQuality?.(), level = playingLevel(this.hls), last = this.samples.at(-1);
    this.emit("stats", v.videoWidth, v.videoHeight, level?.bitrate ?? 0, speedOf(this.samples),
      quality?.totalVideoFrames ?? -1, quality?.droppedVideoFrames ?? -1, this.ahead(),
      level?.videoCodec ?? "", level?.audioCodec ?? "", last ? Math.round(last[2]) : -1, last ? Math.round(last[1] - last[2]) : -1,
      arrivalOf(this.samples), this.hls ? this.source.open : -1, this.loadingMs ?? -1, this.firstPictureMs ?? -1,
      globalThis.devicePixelRatio ?? 1, this.pauses.flatMap((p) => [p.at, p.ms, p.before, p.for]));
  }

  setStats(on) {
    this.watched = on;
    this.watch();
    if (on) this.measure();
  }

  watch() {
    clearInterval(this.watching);
    this.watching = this.watched && this.source ? setInterval(() => this.measure(), 1000) : 0;
  }

  // One line for whoever looks into a stutter: no address, no token.
  say(what = "") {
    if (!this.source) return;
    const level = playingLevel(this.hls), v = this.video;
    console.info(`smw-video: ${this.how}, ${[level?.videoCodec, level?.audioCodec].filter(Boolean).join("+") || "codecs unknown"}, `
      + `${v.videoWidth}x${v.videoHeight}, ${this.samples.length ? speedOf(this.samples).toFixed(1) + "x real time" : "speed unknown"}, `
      + `${this.stalls.length} stalls${what ? ", " + what : ""}`);
  }

  fail(code) {
    if (this.failed) return;
    this.failed = true;
    this.stop();
    this.emit("failed", code);
  }

  stop() {
    this.dropNext();
    clearInterval(this.watching);
    this.spin(false);
    this.hls?.destroy();
    this.hls = null;
    this.video.pause();
    if (this.video.getAttribute("src")) {
      this.video.removeAttribute("src");
      this.video.load();
    }
  }

  // `kept`: the tracks of a stream this one takes the place of; its subtitle file stays too.
  open(url, names, values, isHls, startMs, kept = null) {
    const speed = this.speed;
    this.source = null;
    this.stop();
    if (!kept) {
      this.texts.abort();
      this.texts = new AbortController();
      this.dropPictures();
    }
    this.restore = kept && { ...kept };
    this.source = makeSource(url, names, values);
    this.start = startMs / 1000;
    this.started = false;
    this.unstuck = false;
    this.failed = false;
    this.recovered = this.swapped = -Infinity;
    this.wanted = true;
    this.ran = false;
    this.stalls = [];
    this.samples = [];
    this.soughtAt = 0;
    this.textIndex = kept?.text ?? -1;
    this.openedAt = performance.now();
    this.loadingMs = this.firstPictureMs = undefined;
    this.aheads = [];
    this.endPause();
    this.aheadAt = -Infinity;
    this.watch();
    this.how = howOf(url, isHls);
    const video = this.video;
    if (isHls && Hls.isSupported()) {
      this.hls = this.makeHls(this.source.base, this.source, this.start);
      this.samples = this.hls.samples;
      this.saidStart = false;
      this.hls.attachMedia(video);
      this.hls.loadSource(this.source.base);
    } else if (!isHls || !this.source.headers.length) {
      // The file as it is, the browser asking by itself for the parts it wants: it sends no headers, which is enough for a
      // server that gives a file without a login (Jellyfin does). One that doesn't refuses, and the app moves on.
      video.src = request(this.source.base, this.source).url;
      if (this.start > 0) video.currentTime = this.start;
    } else {
      this.fail("ERROR_CODE_DECODER_UNSUPPORTED");
      return;
    }
    video.defaultPlaybackRate = speed;
    video.playbackRate = speed;
    this.play();
    this.report();
  }

  // An hls.js for `source`. It speaks for the player only while it is `this.hls`; until then, for the switch.
  makeHls(url, source, start) {
    const hls = new Hls({
      loader: loaderFor(source),
      startPosition: start > 0 ? start : -1,
      enableWorker: true,
      // A file of the app's own: the page's policy lets no worker be made of text.
      workerPath: new URL("./hls.worker.js", import.meta.url).href,
      // The rest as jellyfin-web has it.
      manifestLoadingTimeOut: 20000,
      maxBufferLength: bufferSeconds(url, navigator.userAgent),
      maxMaxBufferLength: bufferSeconds(url, navigator.userAgent),
      videoPreference: { preferHDR: true },
    });
    // The last segments, as `speedOf` takes them.
    hls.samples = [];
    hls.on(Hls.Events.FRAG_BUFFERED, (_, data) => {
      if (data.frag.type !== "main" || !Number.isFinite(data.frag.sn)) return;
      const loading = data.stats.loading;
      hls.samples.push([data.frag.duration, loading.end - loading.start, loading.first - loading.start, data.stats.total]);
      if (hls.samples.length > 4) hls.samples.shift();
      if (this.hls === hls && hls.samples.length === 4 && !this.saidStart) {
        this.saidStart = true;
        this.say();
      }
    });
    hls.subtitleDisplay = false;
    hls.on(Hls.Events.ERROR, (_, data) => {
      if (!data.fatal) return;
      if (this.next?.hls === hls) return this.giveUp();
      if (this.hls !== hls) return;
      if (data.type === Hls.ErrorTypes.MEDIA_ERROR) {
        this.recoverMedia();
      } else if (data.type !== Hls.ErrorTypes.NETWORK_ERROR) {
        this.fail("ERROR_CODE_PARSING_MANIFEST_MALFORMED");
      } else if (networkStep(data.response?.code, hls.levels?.length > 0) === "reload") {
        this.say("loading again after a network error");
        hls.startLoad();
      } else {
        this.fail(data.response?.code >= 400 ? "ERROR_CODE_IO_BAD_HTTP_STATUS" : "ERROR_CODE_IO_NETWORK_CONNECTION_FAILED");
      }
    });
    const tell = (publish) => () => {
      if (this.hls === hls) publish(hls);
    };
    hls.on(Hls.Events.AUDIO_TRACKS_UPDATED, () => {
      if (this.next?.hls === hls) this.keepAudio(hls);
    });
    hls.on(Hls.Events.AUDIO_TRACKS_UPDATED, tell((h) => this.tellAudio(h)));
    hls.on(Hls.Events.AUDIO_TRACK_SWITCHED, tell((h) => this.tellAudio(h)));
    hls.on(Hls.Events.SUBTITLE_TRACKS_UPDATED, tell((h) => this.tellText(h)));
    hls.on(Hls.Events.AUDIO_TRACKS_UPDATED, tell((h) => {
      const index = this.restore?.audio ?? -1;
      if (index < 0) return;
      this.restore.audio = -1;
      if (index < h.audioTracks.length && index !== h.audioTrack) h.audioTrack = index;
    }));
    hls.on(Hls.Events.SUBTITLE_TRACKS_UPDATED, tell(() => {
      const index = this.restore?.text ?? -1;
      if (index < 0) return;
      this.emit("cues", []);
      this.selectSubtitle(index);
    }));
    return hls;
  }

  tellTracks(kind, list, selected) {
    this.emit(kind, list.map((t) => t.name ?? ""), list.map((t) => t.lang ?? ""), selected);
  }

  tellAudio(hls) {
    this.tellTracks("audioTracks", hls.audioTracks, hls.audioTrack);
  }

  tellText(hls) {
    this.tellTracks("subtitleTracks", hls.subtitleTracks, -1);
  }

  // The sound track that plays, on the one to come: chosen before it loads, so that it does not have to load again.
  keepAudio(hls) {
    const index = this.hls?.audioTrack ?? -1;
    if (index >= 0 && index < hls.audioTracks.length && index !== hls.audioTrack) hls.audioTrack = index;
  }

  // A switch that can't be made ready is opened in the plain way, at the place the picture is: a short wait, but what plays
  // is then what was asked for.
  openInstead(wanted) {
    this.say("switch given up, opening");
    const v = this.video, playing = this.wanted;
    // At its end there is nothing left to open.
    if (v.ended) return;
    const kept = { audio: this.hls?.audioTrack ?? -1, text: this.textIndex };
    this.open(wanted.url, wanted.names, wanted.values, wanted.isHls, Math.round(v.currentTime * 1000), kept);
    if (!playing) this.pause();
  }

  // Goes over to another stream of the same film without a pause: it is loaded out of sight, beyond where the picture is,
  // and takes over when the picture gets there. Where nothing shows yet it is simply opened there.
  switchTo(url, names, values, isHls) {
    this.dropNext();
    const v = this.video;
    if (!this.source || this.failed || !this.started || v.ended) {
      const wanted = this.wanted || !this.source;
      this.open(url, names, values, isHls, Math.round((this.started ? v.currentTime : this.start) * 1000));
      if (!wanted) this.pause();
      return;
    }
    this.prepare({ url, names, values, isHls });
  }

  prepare(wanted) {
    const source = makeSource(wanted.url, wanted.names, wanted.values);
    const hlsWanted = wanted.isHls && Hls.isSupported();
    if (!hlsWanted && wanted.isHls && source.headers.length) return this.openInstead(wanted);
    const old = this.video, video = makeVideo();
    video.muted = true;
    // Under the one that shows, out of sight.
    video.style.cssText = `${VIDEO_STYLE};position:absolute;left:0;top:0;visibility:hidden;object-fit:${this.fit}`;
    const listening = new AbortController();
    const next = this.next = {
      wanted, source, video, hls: null, listening, start: old.currentTime + leadSeconds(this.ahead()),
      began: performance.now(), readyAt: 0, pausedSince: 0, playing: false, timer: 0,
    };
    old.parentNode?.insertBefore(video, old);
    const on = (type, listener) => video.addEventListener(type, listener, { signal: listening.signal });
    on("loadedmetadata", () => (next.loadingMs ??= Math.round(performance.now() - next.began)));
    on("error", () => this.next === next && this.giveUp());
    if (hlsWanted) {
      const hls = next.hls = this.makeHls(source.base, source, next.start);
      hls.attachMedia(video);
      hls.loadSource(source.base);
    } else {
      video.src = request(source.base, source).url;
      video.currentTime = next.start;
    }
    next.timer = setInterval(() => this.step(next), 20);
  }

  // Loaded enough from its start, or to the end of the film.
  nextIsReady(next) {
    const v = next.video;
    if (v.readyState < 3 || v.seeking || Math.abs(v.currentTime - next.start) > 0.5) return false;
    const left = Number.isFinite(v.duration) ? v.duration - next.start - 0.5 : Infinity;
    return loadedAhead(rangesOf(v), next.start) >= Math.min(6, left);
  }

  step(next) {
    if (this.next !== next) return;
    if (next.playing) return next.moving ? this.catchUp(next) : undefined;
    const old = this.video, v = next.video, now = performance.now();
    if (old.ended || (Number.isFinite(old.duration) && next.start > old.duration - 1)) return this.giveUp();
    const ready = this.nextIsReady(next);
    if (ready) next.readyAt ||= now;
    else if (now - next.began > SWITCH_LIMIT) return this.giveUp();
    next.pausedSince = old.paused ? next.pausedSince || now : 0;
    if (next.readyAt && next.pausedSince && now - next.pausedSince > SWITCH_LIMIT) return this.giveUp();
    const step = switchStep(old.currentTime, next.start, ready);
    if (step === "retarget" && v.readyState >= 1) {
      next.start = old.currentTime + leadSeconds(this.ahead());
      v.currentTime = next.start;
    } else if (step === "swap" && !old.paused && !old.seeking) {
      this.startNext(next);
    } else if (v.readyState >= 1 && !v.seeking && Math.abs(v.currentTime - next.start) > 0.5) {
      // hls.js puts the element at its start once it has data; a file's may not have taken.
      v.currentTime = next.start;
    }
  }

  // Muted, both play for the moment it takes the new one to move and to catch up; only then is it shown.
  startNext(next) {
    next.playing = true;
    const v = next.video;
    v.defaultPlaybackRate = this.speed;
    v.playbackRate = this.speed;
    next.late = setTimeout(() => this.next === next && this.giveUp(), 3000);
    v.addEventListener("playing", () => (next.moving = true), { once: true, signal: next.listening.signal });
    v.play()?.catch(() => this.next === next && this.giveUp());
  }

  // Starting took a moment in which the picture went on: out of sight, the new one makes that up at twice the speed, so that
  // nothing is seen twice.
  catchUp(next) {
    const old = this.video, v = next.video;
    // Paused or moved in the meantime: it waits again.
    if (old.paused || old.seeking || !this.wanted) {
      clearTimeout(next.late);
      v.pause();
      next.playing = next.moving = false;
      return;
    }
    if (v.currentTime <= next.start + 0.02) return;
    const behind = old.currentTime - v.currentTime > 0.05;
    const rate = behind ? this.speed * 2 : this.speed;
    if (v.playbackRate !== rate) v.playbackRate = rate;
    if (!behind) this.swap(next);
  }

  swap(next) {
    const old = this.video, oldHls = this.hls, video = next.video;
    const audio = oldHls?.audioTrack ?? -1;
    video.volume = old.volume;
    video.muted = old.muted;
    // A browser that lets a video start only muted stops it when the sound is turned on: the old one then stays.
    if (video.paused) return this.giveUp();
    this.next = null;
    clearInterval(next.timer);
    clearTimeout(next.late);
    next.listening.abort();
    this.unwatchCues();
    this.endPause();
    this.wire(video);
    old.muted = true;
    // The old one stays on top until the new picture has been drawn: no black in between.
    video.style.cssText = `${VIDEO_STYLE};position:absolute;left:0;top:0;object-fit:${this.fit}`;
    old.style.position = "relative";
    for (const element of [old, this.pictures?.canvas, this.ring]) if (element) element.style.zIndex = "1";
    this.video = video;
    this.hls = next.hls;
    this.source = next.source;
    this.samples = next.hls?.samples ?? [];
    this.saidStart = false;
    this.how = howOf(next.wanted.url, next.wanted.isHls);
    this.stalls = [];
    this.aheads = [];
    this.aheadAt = -Infinity;
    this.soughtAt = 0;
    this.recovered = this.swapped = -Infinity;
    this.unstuck = true;
    this.ran = true;
    this.openedAt = performance.now();
    this.loadingMs = next.loadingMs;
    this.firstPictureMs = undefined;
    this.watch();
    if (this.hls) {
      if (audio >= 0 && audio < this.hls.audioTracks.length && audio !== this.hls.audioTrack) this.hls.audioTrack = audio;
      this.tellAudio(this.hls);
      this.tellText(this.hls);
    }
    if (this.textIndex >= 0) {
      this.emit("cues", []);
      this.selectSubtitle(this.textIndex);
    } else if (this.hls) {
      this.hls.subtitleTrack = -1;
    }
    let done = false;
    const drop = () => {
      if (done) return;
      done = true;
      oldHls?.destroy();
      old.pause();
      old.removeAttribute("src");
      old.load();
      old.remove();
      if (this.video !== video) return;
      video.style.cssText = `${VIDEO_STYLE};object-fit:${this.fit}`;
      for (const element of [this.pictures?.canvas, this.ring]) if (element) element.style.zIndex = "";
    };
    if (video.requestVideoFrameCallback) video.requestVideoFrameCallback(drop);
    else requestAnimationFrame(() => requestAnimationFrame(drop));
    // A hidden page draws no frames.
    setTimeout(drop, 300);
    this.say("switched");
    this.report();
  }

  dropNext() {
    const next = this.next;
    if (!next) return;
    this.next = null;
    clearInterval(next.timer);
    clearTimeout(next.late);
    next.listening.abort();
    next.hls?.destroy();
    next.video.pause();
    next.video.removeAttribute("src");
    next.video.load();
    next.video.remove();
  }

  giveUp() {
    const wanted = this.next?.wanted;
    if (!wanted) return;
    this.dropNext();
    this.openInstead(wanted);
  }

  recoverMedia() {
    const now = performance.now(), step = mediaStep(now, this.recovered, this.swapped);
    if (step === "fail") return this.fail("ERROR_CODE_DECODING_FAILED");
    if (step === "swap") {
      this.swapped = now;
      this.hls.swapAudioCodec();
    } else {
      this.recovered = now;
    }
    this.say("recovering from a media error");
    this.hls.recoverMediaError();
  }

  play() {
    this.wanted = true;
    if (this.failed) return;
    this.video.play()?.catch((error) => {
      // Only a refusal to start by itself: anything else comes as an event of its own.
      if (error?.name !== "NotAllowedError" || !this.wanted) return;
      // With sound it wants a click first; without, it may start, and the app shows a button for the sound.
      if (!this.video.muted) {
        this.video.muted = true;
        this.emit("soundRefused");
        this.play();
      } else {
        this.wanted = false;
        this.spin(false);
        this.emit("blocked");
      }
    });
  }

  pause() {
    this.wanted = false;
    this.video.pause();
  }

  seek(ms) {
    // Already on its way there (a skip is asked for again when the key is let go): asking again would start over.
    if (this.failed || (this.video.seeking && Math.abs(this.video.currentTime - ms / 1000) < 0.001)) return;
    this.soughtAt = performance.now();
    if (!this.started) this.start = ms / 1000;
    this.video.currentTime = ms / 1000;
    this.prepareAgain();
  }

  // What was being made ready is for the wrong place or the wrong sound: begun again from where the picture is now.
  prepareAgain() {
    const wanted = this.next?.wanted;
    if (!wanted) return;
    this.dropNext();
    this.prepare(wanted);
  }

  setSpeed(speed) {
    this.speed = speed;
    this.video.defaultPlaybackRate = speed;
    this.video.playbackRate = speed;
  }

  setMuted(muted) {
    this.video.muted = muted;
  }

  setVolume(volume) {
    this.video.volume = volume;
  }

  selectAudio(index) {
    if (!this.hls) return;
    if (this.restore) this.restore.audio = -1;
    this.hls.audioTrack = index;
    this.prepareAgain();
  }

  selectSubtitle(index) {
    const hls = this.hls;
    this.unwatchCues();
    this.textIndex = index;
    if (this.restore) this.restore.text = -1;
    if (!hls) return;
    hls.subtitleTrack = index;
    if (index < 0) return;
    const wanted = hls.subtitleTracks[index];
    const watch = () => {
      const track = [...this.video.textTracks].find((t) => t.label === (wanted?.name ?? "") && t.mode !== "disabled");
      if (!track) return;
      this.video.textTracks.removeEventListener("change", watch);
      track.mode = "hidden";
      this.cueTrack = track;
      track.oncuechange = () => this.emit("cues", [...(track.activeCues ?? [])].map((cue) => cue.text));
    };
    this.cueWatch = watch;
    this.video.textTracks.addEventListener("change", watch);
    watch();
  }

  unwatchCues() {
    if (this.cueWatch) this.video.textTracks.removeEventListener("change", this.cueWatch);
    if (this.cueTrack) this.cueTrack.oncuechange = null;
    this.cueWatch = this.cueTrack = null;
  }

  fetchText(url, names, values, done) {
    // The video's server, not the file's own, is who the login is for.
    const source = this.source ?? makeSource(url, names, values);
    send(url, { ...source, headers: names.map((name, i) => [name, values[i]]) }, [], this.texts.signal)
      .then((response) => (response.ok ? response.text() : null))
      .then(done, () => done(null));
  }

  // The picture subtitles of a PGS file, over the video; a null `url` takes them away. The file is read as it arrives (the
  // server may take long to cut it out of the film), and shown as far as it has come.
  showPictures(url, names, values) {
    if (url === (this.pictures?.url ?? null)) return;
    this.dropPictures();
    if (url === null) return;
    const canvas = document.createElement("canvas");
    canvas.setAttribute("data-testid", "smw-video-pictures");
    canvas.style.cssText = "position:absolute;left:0;top:0;width:100%;height:100%;pointer-events:none";
    canvas.style.objectFit = this.video.style.objectFit || "contain";
    canvas.width = canvas.height = 0;
    const pictures = this.pictures = { url, canvas, reader: new PgsReader(), shown: null, stop: new AbortController(), frame: 0 };
    this.video.parentNode?.insertBefore(canvas, this.ring);
    const draw = () => {
      const sets = pictures.reader.sets;
      const set = sets[setAt(sets, this.video.currentTime * 1000)] ?? null;
      if (set !== pictures.shown) drawSet(canvas, pictures.shown = set);
      pictures.frame = requestAnimationFrame(draw);
    };
    draw();
    const source = this.source ?? makeSource(url, names, values);
    const read = async () => {
      const response = await send(url, { ...source, headers: names.map((name, i) => [name, values[i]]) }, [], pictures.stop.signal);
      if (!response.ok) throw new Error("refused");
      const reader = response.body.getReader();
      for (let part = await reader.read(); !part.done; part = await reader.read()) pictures.reader.push(part.value);
      console.info(`smw-video: picture subtitles read, ${pictures.reader.sets.length} changes`);
    };
    read().catch(() => {
      if (this.pictures !== pictures) return;
      console.info("smw-video: picture subtitles could not be had");
      // Picked again, it is asked for again.
      pictures.url = "";
    });
  }

  dropPictures() {
    const pictures = this.pictures;
    if (!pictures) return;
    this.pictures = null;
    pictures.stop.abort();
    cancelAnimationFrame(pictures.frame);
    pictures.canvas.remove();
  }

  setSession(title, goesBack) {
    const session = navigator.mediaSession;
    if (!session) return;
    this.session = title !== null;
    session.metadata = title === null ? null : new MediaMetadata({ title });
    const set = (action, handler) => {
      try {
        session.setActionHandler(action, title === null ? null : handler);
      } catch {
        // An action this browser doesn't have.
      }
    };
    set("play", () => this.emit("command", "play", 0));
    set("pause", () => this.emit("command", "pause", 0));
    set("seekbackward", goesBack ? (e) => this.emit("command", "seekBy", -(e.seekOffset || 10) * 1000) : null);
    set("seekforward", (e) => this.emit("command", "seekBy", (e.seekOffset || 10) * 1000));
    set("seekto", (e) => this.emit("command", "seekTo", Math.round(e.seekTime * 1000)));
  }

  setContentMode(mode) {
    this.fit = mode;
    this.video.style.objectFit = mode;
    if (this.next) this.next.video.style.objectFit = mode;
    if (this.pictures) this.pictures.canvas.style.objectFit = mode;
  }

  // Of the whole page, so that the app's controls stay over the picture.
  setFullScreen(on) {
    const root = document.documentElement;
    if (on) {
      const enter = root.requestFullscreen ?? root.webkitRequestFullscreen;
      if (!enter || document.fullscreenElement) return;
      this.enteredFullScreen = true;
      // Refused without a recent click or key press: the app stays as it is.
      Promise.resolve(enter.call(root)).catch(() => (this.enteredFullScreen = false));
    } else if (this.enteredFullScreen) {
      this.enteredFullScreen = false;
      const exit = document.exitFullscreen ?? document.webkitExitFullscreen;
      Promise.resolve(exit?.call(document)).catch(() => {});
    }
  }

  attach(host) {
    this.host = host;
    const find = () => document.querySelector(`[data-testid="${host}"]`);
    const put = () => {
      const element = find();
      if (!element) return false;
      this.observer?.disconnect();
      this.observer = null;
      const playing = !this.video.paused;
      if (this.next) element.appendChild(this.next.video);
      element.appendChild(this.video);
      if (this.pictures) element.appendChild(this.pictures.canvas);
      element.appendChild(this.ring);
      // Moving an element stops it.
      if (playing) this.play();
      return true;
    };
    this.observer?.disconnect();
    if (!put()) {
      this.observer = new MutationObserver(put);
      this.observer.observe(document.body, { childList: true, subtree: true });
    }
  }

  detach(host) {
    if (this.host !== host) return;
    this.host = null;
    this.observer?.disconnect();
    this.observer = null;
    this.video.remove();
    this.next?.video.remove();
    this.pictures?.canvas.remove();
    this.ring.remove();
  }

  release() {
    this.setSession(null, false);
    this.setFullScreen(false);
    this.source = null;
    this.emit = () => {};
    this.unwatchCues();
    this.texts.abort();
    this.dropPictures();
    this.stop();
    clearInterval(this.restingTimer);
    this.hidePointer(false);
    window.removeEventListener("pointermove", this.onPointer, true);
    window.removeEventListener("keydown", this.onKey, true);
    this.observer?.disconnect();
    this.wired.abort();
    document.removeEventListener("fullscreenchange", this.onFullScreen);
    document.removeEventListener("webkitfullscreenchange", this.onFullScreen);
    this.video.remove();
    this.ring.remove();
  }
}

globalThis.smwVideo = {
  create: (emit) => new Player(emit),
};
