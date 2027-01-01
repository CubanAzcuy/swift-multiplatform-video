// What the player decides without a page: deno test Tests/Web/watch.ts
import {
  arrivalOf, blame, bufferSeconds, hasRoom, leadSeconds, loadedAhead, mediaStep, networkStep, playingLevel, repeatedStalls, Resting,
  speedOf, standsAtStart, switchStep, waitedFor,
} from "../../page/video.js";

function equal(got: unknown, expected: unknown, what = "") {
  if (JSON.stringify(got) !== JSON.stringify(expected)) throw new Error(`${what}: ${JSON.stringify(got)} instead of ${JSON.stringify(expected)}`);
}

Deno.test("a start that sits on loaded data is one to nudge", () => {
  const standing = { position: 30, paused: false, seeking: false, hidden: false, ahead: 20 };
  equal(standsAtStart(standing, 30), true);
  equal(standsAtStart(standing, 29), false, "it moved");
  for (const reason of [{ paused: true }, { seeking: true }, { hidden: true }, { ahead: 0.5 }]) {
    equal(standsAtStart({ ...standing, ...reason }, 30), false, JSON.stringify(reason));
  }
});

Deno.test("what is loaded ahead", () => {
  equal(loadedAhead([[0, 4], [30, 48]], 30), 18);
  equal(loadedAhead([[30.3, 48]], 30), 18);
  equal(loadedAhead([[40, 48]], 30), 0);
});

Deno.test("hls.js reads as far ahead as jellyfin-web has it", () => {
  const chrome = "Mozilla/5.0 (Macintosh) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0 Safari/537.36";
  const safari = "Mozilla/5.0 (Macintosh) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15";
  const big = "https://media.example/m.m3u8?VideoBitrate=139616000&AudioBitrate=384000";
  equal(bufferSeconds(big, chrome), 6);
  equal(bufferSeconds(big, safari), 30);
  equal(bufferSeconds("https://media.example/m.m3u8?VideoBitrate=8000000", chrome), 30);
  equal(bufferSeconds("https://media.example/m.m3u8", chrome), 30);
});

Deno.test("less is asked for after three stalls in a minute, at most once a minute", () => {
  equal(repeatedStalls([1000, 2000], 2000, -Infinity), false);
  equal(repeatedStalls([1000, 2000, 3000], 3000, -Infinity), true);
  equal(repeatedStalls([1000, 40000, 70000], 70000, -Infinity), false, "too far apart");
  equal(repeatedStalls([50000, 51000, 52000], 52000, 3000), false, "asked less than a minute ago");
  equal(repeatedStalls([61000, 62000, 63000], 63000, 3000), true);
});

Deno.test("room to ask for more: a minute in, no stall for 90 s, 20 s loaded, and the arrival known", () => {
  equal(hasRoom([], 60000, 0, 20, 5_000_000), true);
  equal(hasRoom([], 59999, 0, 20, 5_000_000), false, "opened less than a minute ago");
  equal(hasRoom([], 60000, 0, 19.9, 5_000_000), false, "not enough loaded");
  equal(hasRoom([], 60000, 0, 20, -1), false, "arrival unknown");
  equal(hasRoom([11000], 100000, 0, 30, 5_000_000), false, "a stall 89 s ago");
  equal(hasRoom([10000], 100000, 0, 30, 5_000_000), true, "a stall 90 s ago");
});

Deno.test("the next stream waits 4 to 8 s ahead, and takes over when the picture gets there", () => {
  equal([leadSeconds(30), leadSeconds(8), leadSeconds(0)], [8, 6, 4]);
  equal(switchStep(10, 18, true), "wait");
  equal(switchStep(17.95, 18, true), "swap");
  equal(switchStep(17.95, 18, false), "wait", "not ready yet");
  equal(switchStep(18.2, 18, true), "swap");
  equal(switchStep(18.3, 18, true), "retarget");
  equal(switchStep(18.3, 18, false), "retarget");
});

Deno.test("a long wait for the first byte is the server, a long download the network", () => {
  equal(blame([[4, 5000, 4500]]), "server");
  equal(blame([[4, 5000, 100]]), "network");
  equal(blame([]), "network");
  equal(speedOf([[4, 2000]]), 2);
});

Deno.test("after a network error loading starts again, unless the server refused or never answered", () => {
  equal(networkStep(undefined, true), "reload", "too slow");
  equal(networkStep(200, true), "reload");
  equal(networkStep(404, true), "fail");
  equal(networkStep(500, true), "fail");
  equal(networkStep(0, true), "fail");
  equal(networkStep(undefined, false), "fail", "no playlist yet");
});

Deno.test("the stats tell of the picture that plays, not of the first in the list", () => {
  const levels = ["converted", "as it is"];
  equal(playingLevel({ levels, currentLevel: 1, loadLevel: 0 }), "as it is");
  equal(playingLevel({ levels, currentLevel: -1, loadLevel: 1 }), "as it is", "nothing plays yet");
  equal(playingLevel({ levels, currentLevel: -1, loadLevel: -1 }), "converted");
  equal(playingLevel(null), undefined, "a file, not a stream");
});

Deno.test("a media error is recovered from twice before it is given up on", () => {
  equal(mediaStep(10000, -Infinity, -Infinity), "recover");
  equal(mediaStep(11000, 10000, -Infinity), "swap");
  equal(mediaStep(12000, 10000, 11000), "fail");
  equal(mediaStep(20000, 10000, 11000), "recover");
});

Deno.test("what a pause waited for, and how fast segments arrive", () => {
  equal(waitedFor(3, []), "decoder");
  equal(waitedFor(0, [[4, 5000, 4500]]), "server");
  equal(waitedFor(0, []), "data");
  equal(arrivalOf([[6, 1100, 100, 10_000_000]]), 80_000_000);
  equal(arrivalOf([]), -1);
});

Deno.test("a moving mouse says so once, and rests after three still seconds", () => {
  const r = new Resting();
  if (r.moved(0, false) !== "moving" || r.moved(100, false) !== null || r.moved(2000, false) !== null) throw new Error("moving, once");
  if (r.step(4900, false) !== null) throw new Error("not yet");
  if (r.step(5000, false) !== "still" || r.step(6000, false) !== null) throw new Error("still, once");
  if (r.moved(7000, false) !== "moving") throw new Error("again");
});

Deno.test("a mouse over a control, or a paused film, is never still; a key lets go", () => {
  const r = new Resting();
  r.moved(0, true);
  if (r.step(60000, false) !== null) throw new Error("over a control");
  r.moved(60000, false);
  if (r.step(90000, true) !== null || r.step(92999, false) !== null) throw new Error("paused, then three seconds more");
  if (r.step(93000, false) !== "still") throw new Error("still");
  r.moved(100000, false);
  if (r.key() !== "none" || r.step(110000, false) !== null) throw new Error("a key");
  if (r.moved(120000, false) !== "moving") throw new Error("shows again after a key");
});
