// What the player decides without a page: deno test Tests/Web/watch.ts
import { arrivalOf, blame, bufferSeconds, loadedAhead, mediaStep, networkStep, repeatedStalls, speedOf, standsAtStart, waitedFor } from "../../page/video.js";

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

Deno.test("a media error is recovered from twice before it is given up on", () => {
  equal(mediaStep(10000, -Infinity, -Infinity), "recover");
  equal(mediaStep(11000, 10000, -Infinity), "swap");
  equal(mediaStep(12000, 10000, 11000), "fail");
  equal(mediaStep(20000, 10000, 11000), "recover");
});

Deno.test("what a pause waited for, and how fast segments arrive", () => {
  equal(waitedFor(3, []), "decoder");
  equal(waitedFor(0, [[4, 5000, 4500]]), "server");
  equal(waitedFor(0, []), "network");
  equal(arrivalOf([[6, 1100, 100, 10_000_000]]), 80_000_000);
  equal(arrivalOf([]), -1);
});
