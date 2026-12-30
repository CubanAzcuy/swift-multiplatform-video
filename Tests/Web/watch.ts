// What the player decides without a page: deno test Tests/Web/watch.ts
import { enoughToGoOn, loadedAhead, blame, bufferFor, contentType, droppedShare, speedOf, troubleOf, Watch } from "../../page/video.js";

function equal(got: unknown, expected: unknown, what = "") {
  if (JSON.stringify(got) !== JSON.stringify(expected)) throw new Error(`${what}: ${JSON.stringify(got)} instead of ${JSON.stringify(expected)}`);
}

const standing = { position: 30, paused: false, seeking: false, hidden: false, held: false, ahead: 20 };
/** What it says at each second, standing as `state` says. */
const over = (watch: Watch, state: Partial<typeof standing>, from: number, seconds: number) =>
  Array.from({ length: seconds }, (_, i) => watch.step({ ...standing, ...state }, (from + i) * 1000)).filter((said) => said !== "none");

Deno.test("a stand is nudged once, then given up, once", () => {
  const watch = new Watch();
  equal(over(watch, {}, 0, 4), [], "before its time");
  equal(over(watch, {}, 4, 1), ["nudge"]);
  equal(over(watch, { position: 30.1 }, 5, 4), [], "the nudge moved it");
  equal(over(watch, { position: 30.1 }, 9, 2), ["give up"]);
  equal(over(watch, { position: 30.1 }, 11, 30), [], "once");
});

Deno.test("standing with a reason is no stand", () => {
  for (const reason of [{ paused: true }, { seeking: true }, { hidden: true }, { held: true }, { ahead: 0.5 }]) {
    equal(over(new Watch(), reason, 0, 20), [], JSON.stringify(reason));
  }
  const watch = new Watch();
  over(watch, {}, 0, 3);
  over(watch, { hidden: true }, 3, 10);
  equal(over(watch, {}, 13, 4), [], "the time hidden doesn't count");
});

Deno.test("a video that runs is left alone, and a stand long after a nudge is nudged again", () => {
  const watch = new Watch();
  for (let t = 0; t < 30; t++) equal(watch.step({ ...standing, position: t }, t * 1000), "none");
  equal(over(watch, { position: 40 }, 30, 5), ["nudge"]);
  for (let t = 0; t < 10; t++) watch.step({ ...standing, position: 41 + t }, (36 + t) * 1000);
  equal(over(watch, { position: 60 }, 50, 5), ["nudge"]);
});

Deno.test("after running dry it waits for enough", () => {
  equal(enoughToGoOn(2, 10, 100, 1000), false);
  equal(enoughToGoOn(6, 10, 100, 1000), true);
  equal(enoughToGoOn(2, 98, 100, 1000), true, "the rest of the film");
  equal(enoughToGoOn(2, 10, 100, 25000), true, "waited long");
  equal(loadedAhead([[0, 4], [30, 48]], 30), 18);
  equal(loadedAhead([[30.3, 48]], 30), 18);
  equal(loadedAhead([[40, 48]], 30), 0);
});


Deno.test("a big film is held in seconds that fit, a small one for minutes", () => {
  const big = bufferFor(70e6), small = bufferFor(8e6);
  if (big.maxBufferLength !== 10 || big.maxMaxBufferLength !== 10 || big.backBufferLength !== 2) throw new Error(JSON.stringify(big));
  if ((big.maxMaxBufferLength + big.backBufferLength) * 70e6 / 8 > 150e6) throw new Error("over the browser's room");
  if (small.maxMaxBufferLength !== 90 || small.maxBufferLength !== 30 || small.backBufferLength !== 20) throw new Error(JSON.stringify(small));
  if (bufferFor(0).maxMaxBufferLength !== 60) throw new Error("unknown");
});

Deno.test("frames dropped are counted over five seconds", () => {
  const seen: number[][] = [];
  for (let t = 0; t <= 4000; t += 500) if (droppedShare(seen, t, t / 33, t / 330) !== 0) throw new Error("too early");
  if (Math.abs(droppedShare(seen, 5000, 5000 / 33, 5000 / 330) - 0.1) > 0.001) throw new Error("a tenth");
  for (let t = 5500; t <= 11000; t += 500) droppedShare(seen, t, t / 33, 5000 / 330);
  if (droppedShare(seen, 11500, 11500 / 33, 5000 / 330) !== 0) throw new Error("old drops are forgotten");
});

Deno.test("trouble is a stall, dropped frames, or a buffer running down", () => {
  const fine = { stalls: 0, dropped: 0, ahead: 8, before: 9, target: 60, speed: 2, playedFor: 9000, left: 1000 };
  if (troubleOf(fine) !== null) throw new Error("fast enough");
  if (troubleOf({ ...fine, stalls: 1 }) !== "stall") throw new Error("stall");
  if (troubleOf({ ...fine, dropped: 0.06 }) !== "frames") throw new Error("frames");
  if (troubleOf({ ...fine, speed: 1.1 }) !== "draining") throw new Error("draining");
  if (troubleOf({ ...fine, speed: 1.1, before: 7 }) !== null) throw new Error("filling");
  if (troubleOf({ ...fine, speed: 1.1, playedFor: 1000 }) !== null) throw new Error("just begun");
  if (troubleOf({ ...fine, speed: 1.1, left: 8 }) !== null) throw new Error("the end");
  if (troubleOf({ ...fine, speed: 1.1, target: 10 }) !== null) throw new Error("a big film holds little");
});

Deno.test("a long wait for the first byte is the server, a long download the network", () => {
  if (blame([[4, 5000, 4500]]) !== "server" || blame([[4, 5000, 100]]) !== "network" || blame([]) !== "network") throw new Error("blame");
  if (contentType("hevc", true) !== 'video/mp4; codecs="hvc1.2.4.L153.B0"' || contentType("mpeg2video", false) !== null) throw new Error("type");
});
