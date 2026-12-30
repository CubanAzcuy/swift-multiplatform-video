// The web player in a headless Chrome against a made-up server on this computer: a short clip made by ffmpeg, behind a login.
//
//   SWIFT_MULTIPLATFORM_LOCAL=… deno run -A Tests/Web/run.ts --site FOLDER
//
// FOLDER is the built WebVideoTest (`swift package js`, then `web-page` and `web-video-page`). The driver for Chrome is the web
// UI package's.
const local = Deno.env.get("SWIFT_MULTIPLATFORM_LOCAL");
const at = Deno.args.indexOf("--site");
if (!local || at < 0) {
  console.error("SWIFT_MULTIPLATFORM_LOCAL=… deno run -A Tests/Web/run.ts --site FOLDER");
  Deno.exit(2);
}
const site = await Deno.realPath(Deno.args[at + 1]);
const { Chrome } = await import(`file://${local}/swift-multiplatform-web/BrowserTests/lib/chrome.ts`);
const { serve } = await import(`file://${local}/swift-multiplatform-web/BrowserTests/lib/server.ts`);

const TOKEN = "made-up-token-4711";

// ---- The clip: 24 seconds in 2-second parts.
const clip = await Deno.makeTempDir({ prefix: "smw-clip-" });
const made = await new Deno.Command("ffmpeg", {
  args: ["-v", "error", "-f", "lavfi", "-i", "testsrc=size=160x90:rate=24", "-f", "lavfi", "-i", "sine=frequency=330", "-t", "24",
    "-c:v", "libx264", "-profile:v", "main", "-pix_fmt", "yuv420p", "-g", "48", "-c:a", "aac", "-ac", "2",
    "-hls_time", "2", "-hls_playlist_type", "vod", "-hls_segment_filename", `${clip}/part%d.ts`, `${clip}/media.m3u8`,
    "-t", "4", "-movflags", "+faststart", `${clip}/film.mp4`],
}).output();
if (!made.success) throw new Error(new TextDecoder().decode(made.stderr));
const VTT = "WEBVTT\n\n00:00:00.000 --> 00:00:11.000\nThe first made-up line\n\n00:00:11.000 --> 00:00:23.000\nThe second made-up line\n";

// ---- The stand-ins. `seen` is every request that reached one of them.
type Seen = { server: string; method: string; path: string; search: string; authorization: string };
let seen: Seen[] = [];
/** How the next requests are answered: "" as a good server would. */
let mode = "";

function standIn(server: string, answer: (url: URL, request: Request) => Promise<Response> | Response) {
  return Deno.serve({ hostname: "127.0.0.1", port: 0, onListen: () => {} }, async (request: Request) => {
    const url = new URL(request.url);
    const cors = { "access-control-allow-origin": "*" };
    if (request.method === "OPTIONS") {
      return new Response(null, {
        status: 204,
        headers: { ...cors, "access-control-allow-headers": request.headers.get("access-control-request-headers") ?? "" },
      });
    }
    seen.push({ server, method: request.method, path: url.pathname, search: url.search, authorization: request.headers.get("authorization") ?? "" });
    const response = await answer(url, request);
    for (const [name, value] of Object.entries(cors)) response.headers.set(name, value);
    return response;
  });
}

// Another server: what redirects and foreign lines lead to. It answers anyone.
const other = standIn("other", async (url) => new Response(await Deno.readFile(`${clip}${url.pathname}`)));
const otherAt = `http://127.0.0.1:${other.addr.port}`;

const main = standIn("media", async (url, request) => {
  if (request.headers.get("authorization") !== TOKEN) return new Response("no", { status: 401 });
  const name = url.pathname.slice(1);
  if (mode === "gone" && name.endsWith(".ts")) return new Response("no", { status: 404 });
  if (mode === "redirect" && name === "part1.ts") return new Response(null, { status: 302, headers: { location: `${otherAt}/part1.ts` } });
  if (mode === "redirect-self" && name === "part1.ts") return new Response(null, { status: 302, headers: { location: `${url.origin}/again/part1.ts` } });
  if (name === "master.m3u8") {
    // The token in the address of a line, as a server may write it.
    return new Response(`#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=300000,RESOLUTION=160x90\nmedia.m3u8?ApiKey=${TOKEN}&n=1\n`);
  }
  if (name === "media.m3u8") {
    let text = await Deno.readTextFile(`${clip}/media.m3u8`);
    text = text.replace(/^(part\d+\.ts)$/gm, `$1?api_key=${TOKEN}`);
    // One part on another server.
    if (mode === "foreign") text = text.replace(`part1.ts?api_key=${TOKEN}`, `${otherAt}/part1.ts?api_key=${TOKEN}`);
    return new Response(text);
  }
  if (name === "subtitles.vtt") return new Response(VTT);
  try {
    return new Response(await Deno.readFile(`${clip}/${name}`));
  } catch {
    return new Response("no", { status: 404 });
  }
});
const mediaAt = `http://127.0.0.1:${main.addr.port}`;

const web = serve({ app: site });
const address = `${web.url}app/index.html`;

// ---- The checks.
const chrome = await Chrome.launch();
// A run that hangs still takes its Chrome with it: an alarm from outside would leave it behind.
setTimeout(async () => {
  console.log("  FAILED: the run took too long");
  await chrome.close();
  Deno.exit(1);
}, 90_000 + 20_000 * 11);
let failures = 0, checks = 0;
function check(ok: unknown, what: string) {
  checks++;
  if (!ok) {
    failures++;
    console.log(`  FAILED: ${what}`);
  }
}
const sleep = (ms: number) => new Promise((r) => setTimeout(r, ms));

// deno-lint-ignore no-explicit-any
type Page = any;
const state = async (page: Page) => {
  const [name, position, duration, needsTap, tracks, size] = String(await page.eval(`document.querySelector('[data-testid=state]')?.textContent ?? ""`)).split("|");
  return { name, position: Number(position), duration: Number(duration), needsTap: needsTap === "true", tracks, size };
};
async function until(page: Page, what: string, ok: (s: Awaited<ReturnType<typeof state>>) => boolean, ms = 20000) {
  const end = Date.now() + ms;
  let last = await state(page);
  while (!ok(last)) {
    if (Date.now() > end) throw new Error(`timed out waiting for ${what}; last: ${JSON.stringify(last)}`);
    await sleep(50);
    last = await state(page);
  }
  return last;
}
const press = (page: Page, name: string) => page.click(`[data-testid="${name}"]`);
const cue = (page: Page) => page.eval(`document.querySelector('[data-testid=cue]')?.textContent ?? ""`) as Promise<string>;

async function scenario(name: string, run: (page: Page) => Promise<void>, settings: Record<string, string> = {}, how = "") {
  if (Deno.args.includes("--only") && !name.includes(Deno.args[Deno.args.indexOf("--only") + 1])) return;
  console.log(name);
  seen = [];
  mode = how;
  const page = await chrome.page();
  const all = { token: TOKEN, url: `${mediaAt}/master.m3u8`, subtitle: `${mediaAt}/subtitles.vtt`, file: `${mediaAt}/film.mp4`, start: "", ...settings };
  await page.beforeLoad(`globalThis.videoTest = ${JSON.stringify(all)};
    globalThis.violations = [];
    addEventListener("securitypolicyviolation", (e) => violations.push(e.violatedDirective + " " + e.blockedURI));`);
  try {
    await page.goto(address);
    await page.waitFor(`document.querySelector('[data-testid=state]')`);
    await run(page);
    check((await page.eval("violations.length")) === 0, `${name}: the page's policy refused ${await page.eval("violations.join()")}`);
    check(!seen.some((s) => (s.path + s.search).includes(TOKEN)), `${name}: the login was in an address: ${JSON.stringify(seen.filter((s) => s.search.includes(TOKEN)))}`);
    check(!seen.some((s) => s.server === "other" && s.authorization), `${name}: another server got the login`);
    const said = [...page.errors, ...page.warnings, ...page.log].filter((line) => line.includes(TOKEN));
    check(said.length === 0, `${name}: the console repeats the login: ${said[0]}`);
  } catch (error) {
    check(false, `${name}: ${error instanceof Error ? error.message : error}\n  console: ${[...page.errors, ...page.warnings].slice(0, 5).join("\n  ")}`);
  }
  await page.send("Page.close").catch(() => {});
}

const parts = () => seen.filter((s) => s.server === "media" && s.method === "GET" && s.path.endsWith(".ts"));

await scenario("plays, pauses, seeks, mutes; the login is on every request", async (page) => {
  check(!seen.length, "nothing is asked for before a video starts");
  check(await page.eval("!globalThis.smwVideo"), "the player's scripts are not loaded before a video starts");
  await press(page, "open");
  const playing = await until(page, "playing", (s) => s.name === "playing" && s.position > 300);
  check(playing.duration > 23000 && playing.duration < 25000, `the length is ${playing.duration}`);
  check(playing.size === "160x90", `the picture is ${playing.size}`);
  check(await page.eval("document.querySelector('[data-testid^=smw-video-] video') !== null"), "the video is in its surface");
  await press(page, "pause");
  const paused = await until(page, "paused", (s) => s.name === "paused");
  await sleep(400);
  check((await state(page)).position === paused.position, "a paused video stands");
  await press(page, "seek");
  await until(page, "the seek", (s) => s.position >= 12000 && s.position < 13000);
  await press(page, "play");
  await until(page, "playing on", (s) => s.name === "playing" && s.position > 12500);
  await press(page, "faster");
  await press(page, "mute");
  await sleep(200);
  check(await page.eval("document.querySelector('video').playbackRate === 2 && document.querySelector('video').muted"), "speed and sound");
  check(parts().length > 0 && seen.every((s) => s.authorization === TOKEN), `a request without the login: ${JSON.stringify(seen.filter((s) => s.authorization !== TOKEN))}`);
  check(seen.some((s) => s.search === "?n=1"), "the rest of a line's query is kept");
  check((await page.eval("navigator.mediaSession.metadata?.title")) === "A made-up film", "the system knows what plays");
});

await scenario("starts where it is asked to, and ends", async (page) => {
  await press(page, "open-at");
  await until(page, "playing", (s) => s.name === "playing" && s.position > 8200);
  check(!parts().some((s) => s.path === "/part0.ts"), "what lies before is not fetched");
  await press(page, "faster");
  await press(page, "seek");
  await until(page, "the end", (s) => s.name === "ended", 30000);
});

await scenario("a subtitle file, fetched with the login, turned off and on", async (page) => {
  await press(page, "open-subtitled");
  await until(page, "playing", (s) => s.name === "playing" && s.position > 200);
  await page.waitFor(`document.querySelector('[data-testid=cue]')?.textContent === "The first made-up line"`);
  check((await state(page)).tracks === "sidecar:0*", "the file is a track, and picked");
  await press(page, "seek");
  await page.waitFor(`document.querySelector('[data-testid=cue]')?.textContent === "The second made-up line"`);
  await press(page, "subtitles-off");
  await until(page, "off", (s) => s.tracks === "sidecar:0");
  check((await cue(page)) === "", "no line once off");
  await press(page, "subtitles-on");
  await page.waitFor(`document.querySelector('[data-testid=cue]')?.textContent === "The second made-up line"`);
  check(seen.filter((s) => s.path === "/subtitles.vtt").every((s) => s.authorization === TOKEN), "the login with the file");
  check(seen.filter((s) => s.path === "/subtitles.vtt").length === 1, "the file is fetched once");
});

await scenario("a part on another server gets no login", async (page) => {
  await press(page, "open");
  await until(page, "past the part", (s) => s.name === "playing" && s.position > 4500);
  const there = seen.filter((s) => s.server === "other");
  check(there.length > 0, "the other server was asked");
  check(there.every((s) => !s.authorization && !s.search.includes(TOKEN)), `it got ${JSON.stringify(there)}`);
}, {}, "foreign");

await scenario("a redirect to another host is refused and shown", async (page) => {
  await press(page, "open");
  await until(page, "the error", (s) => s.name.startsWith("failed"), 60000);
  check((await state(page)).name === "failed ERROR_CODE_IO_NETWORK_CONNECTION_FAILED", (await state(page)).name);
  check(!seen.some((s) => s.server === "other"), "the redirect was not followed");
}, {}, "redirect");

await scenario("nor is one on the same host", async (page) => {
  await press(page, "open");
  await until(page, "the error", (s) => s.name.startsWith("failed"), 60000);
  check(!seen.some((s) => s.path.startsWith("/again/")), "the redirect was not followed");
}, {}, "redirect-self");

await scenario("a part the server does not have is an error", async (page) => {
  await press(page, "open");
  await until(page, "the error", (s) => s.name === "failed ERROR_CODE_IO_BAD_HTTP_STATUS", 60000);
}, {}, "gone");

await scenario("a wrong login is an error", async (page) => {
  await press(page, "open");
  await until(page, "the error", (s) => s.name === "failed ERROR_CODE_IO_BAD_HTTP_STATUS", 60000);
}, { token: "made-up-wrong" });

await scenario("a file behind a login is refused, not asked for", async (page) => {
  await press(page, "open-file");
  await until(page, "the error", (s) => s.name === "failed ERROR_CODE_DECODER_UNSUPPORTED");
  check(!seen.some((s) => s.path === "/film.mp4"), "a video element cannot send the login");
});

await scenario("a browser that will not start by itself is a state", async (page) => {
  const refused = await until(page, "the refusal", (s) => s.needsTap);
  check(refused.name === "paused", `it says ${refused.name}`);
  await press(page, "play");
  await until(page, "playing", (s) => s.name === "playing" && !s.needsTap && s.position > 200);
}, { start: "now" });

await scenario("leaving the screen lets go of everything", async (page) => {
  await page.eval(`(() => {
    const make = document.createElement.bind(document);
    document.createElement = (tag, ...rest) => { const made = make(tag, ...rest); if (tag === "video") (globalThis.videos ??= []).push(made); return made; };
  })()`);
  await press(page, "open-subtitled");
  await until(page, "playing", (s) => s.name === "playing" && s.position > 200);
  await press(page, "leave");
  await page.waitFor(`!document.querySelector('[data-testid=state]')`);
  await sleep(500);
  check(await page.eval("videos.length === 1 && !videos[0].isConnected && videos[0].paused && !videos[0].getAttribute('src') && videos[0].readyState === 0"), "the video is stopped and emptied");
  check((await page.eval("navigator.mediaSession.metadata")) === null, "the system is told it is over");
  const before = seen.length;
  await sleep(2000);
  check(seen.length === before, "nothing more is asked for");
});

await chrome.close();
await Promise.all([main.shutdown(), other.shutdown(), web.close()]);
await Deno.remove(clip, { recursive: true });
console.log(`${checks - failures}/${checks} checks passed`);
Deno.exit(failures ? 1 : 0);
