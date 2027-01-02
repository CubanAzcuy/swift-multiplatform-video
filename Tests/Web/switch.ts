// The web player going from one stream to another in Apple's web engine, against stand-in streams made by ffmpeg.
//
//   deno run -A Tests/Web/switch.ts
//
// macOS only. No site is built: the page loads page/video.js as it is.
const root = new URL("../../", import.meta.url).pathname;
const clips = await Deno.makeTempDir({ prefix: "smw-switch-" });

// Three forms of one two-minute film, told apart by their width.
async function ffmpeg(size: string, to: string[]) {
  const made = await new Deno.Command("ffmpeg", {
    args: ["-v", "error", "-f", "lavfi", "-i", `testsrc=size=${size}:rate=24`, "-f", "lavfi", "-i", "sine=frequency=330", "-t", "120",
      "-c:v", "libx264", "-profile:v", "main", "-pix_fmt", "yuv420p", "-g", "48", "-c:a", "aac", "-ac", "2", ...to],
  }).output();
  if (!made.success) throw new Error(new TextDecoder().decode(made.stderr));
}
for (const [name, size] of [["a", "160x90"], ["b", "320x180"]]) {
  await Deno.mkdir(`${clips}/${name}`);
  await ffmpeg(size, ["-hls_time", "2", "-hls_playlist_type", "vod", "-hls_segment_filename", `${clips}/${name}/part%d.ts`,
    `${clips}/${name}/master.m3u8`]);
}
await ffmpeg("480x270", ["-movflags", "+faststart", `${clips}/film.mp4`]);

const types: Record<string, string> = {
  html: "text/html", js: "text/javascript", m3u8: "application/vnd.apple.mpegurl", ts: "video/mp2t", mp4: "video/mp4",
};
const pages: Record<string, string> = {
  "/": "Tests/Web/switch.html", "/switch_page.js": "Tests/Web/switch_page.js",
  "/video.js": "page/video.js", "/pgs.js": "page/pgs.js", "/hls.min.js": "page/hls.min.js", "/hls.worker.js": "page/hls.worker.js",
};

// "/once" is "/b" that refuses the first ask.
let refused = false;

const server = Deno.serve({ hostname: "127.0.0.1", port: 0, onListen: () => {} }, async (request) => {
  let path = new URL(request.url).pathname;
  if (path.startsWith("/once/")) {
    if (!refused) {
      refused = true;
      return new Response("no", { status: 404 });
    }
    path = path.replace("/once/", "/b/");
  }
  let bytes: Uint8Array<ArrayBuffer>;
  try {
    bytes = await Deno.readFile(pages[path] ? `${root}${pages[path]}` : `${clips}${path}`);
  } catch {
    return new Response("no", { status: 404 });
  }
  const headers: Record<string, string> = {
    "content-type": types[(pages[path] ?? path).split(".").pop()!] ?? "application/octet-stream",
    "accept-ranges": "bytes",
  };
  // Safari plays a file only from a server that gives parts of it.
  const range = /^bytes=(\d+)-(\d*)$/.exec(request.headers.get("range") ?? "");
  if (!range) return new Response(bytes, { headers });
  const from = Number(range[1]), to = range[2] ? Math.min(Number(range[2]), bytes.length - 1) : bytes.length - 1;
  headers["content-range"] = `bytes ${from}-${to}/${bytes.length}`;
  return new Response(bytes.slice(from, to + 1), { status: 206, headers });
});

// Compiled, not run as a script: a script cannot link AppKit and WebKit.
const runner = `${clips}/webkit`;
const built = await new Deno.Command("swiftc", { args: [`${root}Tests/Web/webkit.swift`, "-o", runner], stderr: "inherit" }).output();
if (!built.success) Deno.exit(1);
const run = await new Deno.Command(runner, {
  args: [`http://127.0.0.1:${server.addr.port}/`, "240"],
  stdout: "inherit",
  stderr: "inherit",
}).spawn().status;
await server.shutdown();
await Deno.remove(clips, { recursive: true });
Deno.exit(run.code);
