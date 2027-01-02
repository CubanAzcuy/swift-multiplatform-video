// What Tests/Web/switch.ts checks, in the page: the web player goes from one stand-in stream to another, and the picture
// never waits.
import "./video.js";

const sleep = (ms) => new Promise((resolve) => setTimeout(resolve, ms));
const host = document.querySelector("[data-testid=host]");
const videos = () => [...host.querySelectorAll("video")];
const shown = () => videos().filter((v) => v.style.visibility !== "hidden").at(-1);

let waits = 0, last = null, said = [];
const failures = [], messages = [];
const info = console.info;
console.info = (...words) => {
  messages.push(words.join(" "));
  info(...words);
};
const check = (ok, what) => ok || failures.push(what);

// `waiting` of the element that shows; the one being made ready may wait as it likes.
document.addEventListener("waiting", (event) => {
  if (event.target === shown()) waits++;
}, true);

const player = globalThis.smwVideo.create((...event) => {
  if (event[0] === "state") last = { position: event[1] / 1000, waiting: event[6], width: event[8] };
  said.push(event[0]);
});
player.attach("host");

async function until(what, ok, ms = 30000) {
  const end = performance.now() + ms;
  while (!ok()) {
    if (performance.now() > end) throw new Error(`timed out waiting for ${what}: ${JSON.stringify(last)}, ${videos().length} videos`);
    await sleep(20);
  }
}

// Runs `act`, then watches the picture until `done`: how long it stood still at most, and how far it went back at most.
async function watch(what, act, done) {
  waits = 0;
  let at = shown().currentTime, moved = performance.now(), still = 0, back = 0, most = 0;
  await act();
  const limit = performance.now() + 60000;
  let ended = 0;
  while (!ended || performance.now() - ended < 1500) {
    const now = performance.now(), time = shown().currentTime;
    if (time !== at) {
      back = Math.max(back, at - time);
      at = time;
      moved = now;
    }
    still = Math.max(still, now - moved);
    most = Math.max(most, videos().length);
    if (!ended && done()) ended = now;
    if (!ended && now > limit) break;
    await sleep(20);
  }
  console.info(`${what}: stood ${Math.round(still)} ms at most, went back ${back.toFixed(2)} s at most, ${waits} waits`);
  check(ended, `${what}: it did not happen`);
  check(waits === 0, `${what}: the picture waited ${waits} times`);
  check(still < 400, `${what}: the picture stood ${Math.round(still)} ms`);
  check(back < 0.3, `${what}: the picture went back ${back.toFixed(2)} s`);
  return most;
}

const switched = (width) => () => videos().length === 1 && shown().videoWidth === width && !shown().paused;

async function run() {
  player.open("/a/master.m3u8", [], [], true, 0);
  await until("the first stream", () => last?.position > 3 && !last.waiting);

  const first = shown();
  const most = await watch("HLS to HLS", () => player.switchTo("/b/master.m3u8", [], [], true), switched(320));
  check(most === 2, "the next stream was made ready beside the one that played");
  check(!first.isConnected && first.paused && !first.getAttribute("src"), "the old element is emptied and gone");
  check(shown().style.visibility === "" && shown().style.position === "", "the new element stands where the old one did");
  check(!shown().muted, "the sound is as it was");

  await watch("HLS to a file", () => player.switchTo("/film.mp4", [], [], false), switched(480));

  // The first ask for this one is refused: the switch is given up, and it is opened in the plain way where the picture was.
  const before = shown().currentTime;
  player.switchTo("/once/master.m3u8", [], [], true);
  await until("the plain open after a switch given up", switched(320));
  await until("it to play on", () => shown().currentTime > before + 1);
  check(messages.some((line) => line.includes("switch given up, opening")), "giving up is said");
  check(shown().currentTime < before + 15, `it opened where the picture was, not at ${shown().currentTime} after ${before}`);

  await watch("settings", async () => {
    player.setSpeed(1.5);
    player.setVolume(0.5);
    player.switchTo("/b/master.m3u8", [], [], true);
  }, switched(320));
  check(shown().playbackRate === 1.5 && shown().volume === 0.5, `speed and volume go along: ${shown().playbackRate}, ${shown().volume}`);
  player.setSpeed(1);

  // A seek while the next one loads: it is made ready from the new place. The seek itself may wait, so nothing is watched.
  player.switchTo("/a/master.m3u8", [], [], true);
  await sleep(300);
  player.seek(70000);
  await until("the switch after a seek", switched(160));
  check(shown().currentTime > 70, `after a seek it is at ${shown().currentTime}`);

  // Asked while paused, it waits for playing.
  player.pause();
  player.switchTo("/b/master.m3u8", [], [], true);
  await sleep(2000);
  check(shown().videoWidth === 160 && shown().paused, "a paused picture is left as it is");
  player.play();
  await until("the switch after a pause", switched(320));

  // One that is not there at all fails as any open does: what plays is never other than what was asked for.
  player.switchTo("/gone/master.m3u8", [], [], true);
  await until("the failure", () => said.includes("failed"));

  player.release();
  await sleep(500);
  check(videos().length === 0, `release leaves ${videos().length} videos`);
}

run().catch((error) => failures.push(error.message)).then(() => {
  globalThis.result = failures.length ? `FAILED: ${failures.join("; ")}` : "ok: switched without a wait";
});
