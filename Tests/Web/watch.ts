// What the player decides without a page: deno test Tests/Web/watch.ts
import { enoughToGoOn, loadedAhead, speedOf, Resting, tooSlow, Watch } from "../../page/video.js";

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

Deno.test("too slow is below real time, with stalls and little loaded", () => {
  const half: [number, number][] = [[4, 8000], [4, 8000], [4, 8000]];
  equal(speedOf(half), 0.5);
  equal(tooSlow(half, 1, 2), true);
  equal(tooSlow(half, 0, 2), false, "it never had to stop");
  equal(tooSlow(half, 1, 60), false, "enough is loaded");
  equal(tooSlow(half.slice(1), 1, 2), false, "too few to tell");
  equal(tooSlow([[4, 2000], [4, 2000], [4, 2000]], 3, 2), false);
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
