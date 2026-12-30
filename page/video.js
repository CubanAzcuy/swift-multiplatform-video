// The browser's side of the web video player: a <video> element, and hls.js for HLS. It is loaded when the first video starts.
//
// The login: `headers` go only to the server the video came from. A request that carries them follows no redirect (the browser
// would take them along), and a token in the query of an address is taken out, so that it is neither sent twice nor shows in the
// browser's console.

import Hls from "./hls.min.js";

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
  return { base: target.href, origin: target.origin, headers: names.map((name, i) => [name, values[i]]) };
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
      });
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

const STAND_AFTER = 4000;

// Notices a video that stands although nothing should stop it: playing, not seeking, on a shown page, data loaded ahead, and
// the position where it was for some seconds. First it asks for a nudge, then gives up.
export class Watch {
  constructor() {
    this.at = null;
    this.since = 0;
    this.nudgedAt = null;
    this.gaveUp = false;
  }

  step(state, now) {
    if (state.paused || state.seeking || state.hidden || state.held || !(state.ahead >= 2)) {
      this.at = null;
      return "none";
    }
    if (this.nudgedAt !== null && state.position - this.nudgedAt > 5) this.nudgedAt = null;
    if (this.at === null || Math.abs(state.position - this.at) > 0.05) {
      this.at = state.position;
      this.since = now;
      return "none";
    }
    if (now - this.since < STAND_AFTER || this.gaveUp) return "none";
    this.since = now;
    if (this.nudgedAt === null) {
      this.nudgedAt = state.position;
      return "nudge";
    }
    this.gaveUp = true;
    return "give up";
  }
}

// After running dry, it goes on only with this many seconds loaded (or the rest of the film), not frame by frame.
export const ENOUGH_AFTER_A_STALL = 6;

export function enoughToGoOn(ahead, position, duration, waited) {
  return ahead >= ENOUGH_AFTER_A_STALL || (duration > 0 && position + ahead >= duration - 0.5) || (waited > 20000 && ahead > 0.5);
}

// How fast the server delivers, as a multiple of playing speed, over the last segments: [seconds of video, ms to get it].
export function speedOf(samples) {
  const length = samples.reduce((sum, s) => sum + s[0], 0), took = samples.reduce((sum, s) => sum + s[1], 0);
  return took > 0 ? (length * 1000) / took : 0;
}

export function tooSlow(samples, stalls, ahead) {
  return samples.length >= 3 && speedOf(samples) < 0.97 && stalls > 0 && ahead < 10;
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

class Player {
  constructor(emit) {
    this.emit = emit;
    this.hls = null;
    this.source = null;
    this.start = 0;
    this.started = false;
    this.wanted = false;
    this.failed = false;
    this.recovered = false;
    this.timer = 0;
    this.deadline = 0;
    this.unstuck = false;
    this.speed = 1;
    this.watching = 0;
    this.host = null;
    this.observer = null;
    this.texts = new AbortController();
    this.session = false;
    this.enteredFullScreen = false;
    const video = this.video = document.createElement("video");
    video.playsInline = true;
    video.preload = "auto";
    video.style.cssText = "display:block;width:100%;height:100%;object-fit:contain;pointer-events:none";
    this.onVideo = () => this.report();
    for (const type of EVENTS) video.addEventListener(type, this.onVideo);
    // Asked again when it is ready: a `play()` from before the source was there can have been dropped.
    video.addEventListener("canplay", () => {
      if (this.wanted && !this.ran && video.paused && !this.failed && this.source) this.play();
    });
    video.addEventListener("playing", () => (this.ran = true));
    video.addEventListener("waiting", () => this.ranDry());
    this.onError = () => {
      if (this.hls || !video.getAttribute("src")) return;
      const code = video.error?.code;
      this.fail(code === 2 ? "ERROR_CODE_IO_NETWORK_CONNECTION_FAILED" : code === 3 ? "ERROR_CODE_DECODING_FAILED"
        : "ERROR_CODE_PARSING_CONTAINER_UNSUPPORTED");
    };
    video.addEventListener("error", this.onError);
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

  report() {
    const v = this.video;
    if (!this.source || this.failed) return;
    if (v.readyState >= 2 && !this.started) {
      this.started = true;
      clearTimeout(this.deadline);
      // Sound without the picture the stream has: this browser couldn't decode it after all.
      if (!v.videoWidth && this.hls?.levels?.[0]?.videoCodec) return this.fail("ERROR_CODE_DECODING_FAILED");
    }
    if (this.started && !this.unstuck) {
      this.unstuck = true;
      this.unstick(v.currentTime);
    }
    const position = !this.started && v.currentTime === 0 ? this.start : v.currentTime;
    const length = Number.isFinite(v.duration) ? v.duration : 0;
    let buffered = 0;
    for (let i = 0; i < v.buffered.length; i++) {
      if (v.buffered.start(i) <= v.currentTime + 0.5) buffered = Math.max(buffered, v.buffered.end(i));
    }
    this.emit("state", Math.round(position * 1000), Math.round(length * 1000), Math.round(buffered * 1000), v.paused,
      this.started, v.readyState < 3 || this.held > 0, v.ended, v.videoWidth, v.videoHeight);
    // Subtitles change between `timeupdate`s, which come four times a second.
    const running = !v.paused && !v.ended;
    if (running && !this.timer) this.timer = setInterval(this.onVideo, 100);
    if (!running && this.timer) {
      clearInterval(this.timer);
      this.timer = 0;
    }
  }

  // A resume can land on the very first instant that is loaded, where some browsers sit until hls.js notices seconds later.
  unstick(at) {
    const v = this.video, source = this.source;
    if (!(at > 0)) return;
    setTimeout(() => {
      if (this.source === source && !this.failed && !v.paused && !v.seeking && v.currentTime === at) v.currentTime = at + 0.1;
    }, 400);
  }

  ahead() {
    const v = this.video, ranges = [];
    for (let i = 0; i < v.buffered.length; i++) ranges.push([v.buffered.start(i), v.buffered.end(i)]);
    return loadedAhead(ranges, v.currentTime);
  }

  // Run dry while playing: held still until enough is loaded (`tick` lets it go).
  ranDry() {
    const v = this.video;
    if (!this.ran || this.held || v.seeking || v.paused || v.ended || !this.hls || this.ahead() >= 1) return;
    this.stalls++;
    this.held = performance.now();
    v.playbackRate = 0;
    this.say();
    this.report();
  }

  letGo() {
    if (!this.held) return;
    this.held = 0;
    this.video.playbackRate = this.speed;
    this.report();
  }

  tick() {
    const v = this.video, now = performance.now();
    if (!this.source || this.failed) return;
    const ahead = this.ahead();
    if (this.held) {
      if (enoughToGoOn(ahead, v.currentTime, v.duration, now - this.held)) this.letGo();
      else this.report();
    }
    const stand = this.watch.step({ position: v.currentTime, paused: v.paused, seeking: v.seeking, hidden: document.hidden,
      held: this.held > 0, ahead }, now);
    if (stand === "nudge") {
      this.say("stood, nudged");
      v.currentTime += 0.1;
    } else if (stand === "give up") {
      this.say("stood again, giving up");
      this.fail("ERROR_CODE_DECODING_FAILED");
    }
    if (!this.saidSlow && tooSlow(this.samples, this.stalls, ahead)) {
      this.saidSlow = true;
      this.say("too slow");
      this.emit("slow");
    }
  }

  // One line for whoever looks into a stutter: no address, no token.
  say(what = "") {
    if (!this.source) return;
    const level = this.hls?.levels?.[0], v = this.video;
    console.info(`smw-video: ${this.how}, ${[level?.videoCodec, level?.audioCodec].filter(Boolean).join("+") || "codecs unknown"}, `
      + `${v.videoWidth}x${v.videoHeight}, ${this.samples.length ? speedOf(this.samples).toFixed(1) + "x real time" : "speed unknown"}, `
      + `${this.stalls} stalls${what ? ", " + what : ""}`);
  }

  fail(code) {
    if (this.failed) return;
    this.failed = true;
    clearInterval(this.timer);
    this.timer = 0;
    this.stop();
    this.emit("failed", code);
  }

  stop() {
    clearTimeout(this.deadline);
    clearInterval(this.watching);
    this.held = 0;
    this.hls?.destroy();
    this.hls = null;
    this.video.pause();
    if (this.video.getAttribute("src")) {
      this.video.removeAttribute("src");
      this.video.load();
    }
  }

  open(url, names, values, isHls, startMs) {
    const speed = this.speed;
    this.source = null;
    this.stop();
    this.texts.abort();
    this.texts = new AbortController();
    this.source = makeSource(url, names, values);
    this.start = startMs / 1000;
    this.started = false;
    this.unstuck = false;
    // No picture at all after this long: the server or the browser can't do it this way.
    this.deadline = setTimeout(() => this.started || this.fail("ERROR_CODE_TIMEOUT"), 60000);
    this.failed = false;
    this.recovered = false;
    this.wanted = true;
    this.ran = false;
    this.stalls = 0;
    this.samples = [];
    this.saidSlow = false;
    this.watch = new Watch();
    this.resting = new Resting();
    this.hidePointer(false);
    this.watching = setInterval(() => this.tick(), 500);
    // What the server says it does with the picture, from its own address for the stream.
    const reasons = /[?&]transcodereasons=([^&]*)/i.exec(url)?.[1] ?? "";
    this.how = /allowvideostreamcopy=false/i.test(url) || /video|bitrate/i.test(reasons) ? "converted" : "copied";
    const video = this.video;
    if (isHls && Hls.isSupported()) {
      this.openHls(this.source.base);
    } else if (!this.source.headers.length) {
      // A media element asks by itself, and sends no headers: only for what needs none.
      video.src = this.source.base;
      if (this.start > 0) video.currentTime = this.start;
    } else {
      this.fail("ERROR_CODE_DECODER_UNSUPPORTED");
      return;
    }
    video.defaultPlaybackRate = speed;
    video.playbackRate = speed;
    this.play();
  }

  openHls(url) {
    const hls = this.hls = new Hls({
      loader: loaderFor(this.source),
      startPosition: this.start > 0 ? this.start : -1,
      enableWorker: true,
      // A file of the app's own: the page's policy lets no worker be made of text.
      workerPath: new URL("./hls.worker.js", import.meta.url).href,
      // Up to three minutes ahead, or 120 MB if that is less, but half a minute at least; Chrome holds about 150 MB of video.
      // When the browser says it is full, hls.js drops what was played and then asks for less.
      maxBufferLength: 30,
      maxMaxBufferLength: 180,
      maxBufferSize: 120 * 1000 * 1000,
      backBufferLength: 20,
    });
    hls.on(Hls.Events.FRAG_BUFFERED, (_, data) => {
      if (this.hls !== hls || data.frag.type !== "main" || !Number.isFinite(data.frag.sn)) return;
      this.samples.push([data.frag.duration, data.stats.loading.end - data.stats.loading.start]);
      if (this.samples.length > 4) this.samples.shift();
      if (this.samples.length === 4 && !this.saidStart) {
        this.saidStart = true;
        this.say();
      }
    });
    this.saidStart = false;
    hls.subtitleDisplay = false;
    hls.on(Hls.Events.ERROR, (_, data) => {
      if (!data.fatal || this.hls !== hls) return;
      if (data.type === Hls.ErrorTypes.MEDIA_ERROR && !this.recovered) {
        this.recovered = true;
        hls.recoverMediaError();
      } else if (data.type === Hls.ErrorTypes.NETWORK_ERROR) {
        this.fail(data.response?.code >= 400 ? "ERROR_CODE_IO_BAD_HTTP_STATUS" : "ERROR_CODE_IO_NETWORK_CONNECTION_FAILED");
      } else {
        this.fail(data.type === Hls.ErrorTypes.MEDIA_ERROR ? "ERROR_CODE_DECODING_FAILED" : "ERROR_CODE_PARSING_MANIFEST_MALFORMED");
      }
    });
    const tracks = (kind, list, selected) => this.emit(kind, list.map((t) => t.name ?? ""), list.map((t) => t.lang ?? ""), selected);
    const audio = () => tracks("audioTracks", hls.audioTracks, hls.audioTrack);
    const text = () => tracks("subtitleTracks", hls.subtitleTracks, -1);
    hls.on(Hls.Events.AUDIO_TRACKS_UPDATED, audio);
    hls.on(Hls.Events.AUDIO_TRACK_SWITCHED, audio);
    hls.on(Hls.Events.SUBTITLE_TRACKS_UPDATED, text);
    hls.attachMedia(this.video);
    hls.loadSource(url);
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
        this.emit("blocked");
      }
    });
  }

  pause() {
    this.wanted = false;
    this.letGo();
    this.video.pause();
  }

  seek(ms) {
    if (this.failed) return;
    this.letGo();
    if (!this.started) this.start = ms / 1000;
    this.video.currentTime = ms / 1000;
  }

  setSpeed(speed) {
    this.speed = speed;
    this.video.defaultPlaybackRate = speed;
    if (!this.held) this.video.playbackRate = speed;
  }

  setMuted(muted) {
    this.video.muted = muted;
  }

  setVolume(volume) {
    this.video.volume = volume;
  }

  selectAudio(index) {
    if (this.hls) this.hls.audioTrack = index;
  }

  selectSubtitle(index) {
    const hls = this.hls;
    this.unwatchCues();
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
    this.video.style.objectFit = mode;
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
      element.appendChild(this.video);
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
  }

  release() {
    this.setSession(null, false);
    this.setFullScreen(false);
    this.source = null;
    this.emit = () => {};
    this.unwatchCues();
    clearInterval(this.timer);
    this.timer = 0;
    this.texts.abort();
    this.stop();
    clearInterval(this.restingTimer);
    this.hidePointer(false);
    window.removeEventListener("pointermove", this.onPointer, true);
    window.removeEventListener("keydown", this.onKey, true);
    this.observer?.disconnect();
    for (const type of EVENTS) this.video.removeEventListener(type, this.onVideo);
    this.video.removeEventListener("error", this.onError);
    document.removeEventListener("fullscreenchange", this.onFullScreen);
    document.removeEventListener("webkitfullscreenchange", this.onFullScreen);
    this.video.remove();
  }
}

globalThis.smwVideo = { create: (emit) => new Player(emit) };
