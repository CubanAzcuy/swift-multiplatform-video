// The PGS reader, on a tiny file made here.
//
//   deno test Tests/Web/pgs_test.ts
import { decodeRle, drawSet, PgsReader, pixelsOf, rgbaOf, setAt } from "../../page/pgs.js";

function equal(got: unknown, wanted: unknown, what = "") {
  const a = JSON.stringify(got), b = JSON.stringify(wanted);
  if (a !== b) throw new Error(`${what}: ${a} is not ${b}`);
}

const two = (n: number) => [n >> 8, n & 255];
const segment = (ms: number, type: number, body: number[]) => {
  const time = ms * 90;
  return [0x50, 0x47, ...two(time >>> 16), ...two(time & 65535), 0, 0, 0, 0, type, ...two(body.length), ...body];
};
const composition = (ms: number, state: number, places: number[][]) =>
  segment(ms, 0x16, [...two(1920), ...two(1080), 0x10, 0, 0, state, 0, 0, places.length, ...places.flat()]);
const place = (object: number, x: number, y: number) => [...two(object), 0, 0, ...two(x), ...two(y)];
// White, and a red half seen through.
const palette = segment(0, 0x14, [0, 0, 1, 235, 128, 128, 255, 2, 63, 240, 102, 128]);
// 4 × 2: "1 1 2 2" and "nothing nothing 1 1".
const rle = [1, 1, 0, 0x82, 2, 0, 0, 0, 2, 0, 0x82, 1, 0, 0];
const object = (flags: number, body: number[]) => segment(0, 0x15, [...two(0), 0, flags, ...body]);
const whole = [0, 0, rle.length + 4, ...two(4), ...two(2), ...rle];
const end = (ms: number) => segment(ms, 0x80, []);
const file = new Uint8Array([
  ...composition(1000, 0x80, [place(0, 100, 900)]), ...palette, ...object(0xc0, whole), ...end(1000),
  ...composition(2500, 0, []), ...end(2500),
]);

Deno.test("the sets and their times, from pieces of any size", () => {
  for (const size of [1, 7, 13, file.length]) {
    const reader = new PgsReader();
    for (let at = 0; at < file.length; at += size) reader.push(file.slice(at, at + size));
    equal(reader.sets.map((s) => [s.time, s.width, s.height, s.items.length]), [[1000, 1920, 1080, 1], [2500, 1920, 1080, 0]], `${size}`);
    equal([0, 1000, 2499, 2500, 9000].map((ms) => setAt(reader.sets, ms)), [-1, 0, 0, 1, 1], "the set shown");
    equal([reader.sets[0].items[0].x, reader.sets[0].items[0].y], [100, 900], "the place");
  }
});

Deno.test("an object in two segments, and one used again by a later set", () => {
  const reader = new PgsReader();
  reader.push(new Uint8Array([
    ...composition(0, 0x80, [place(0, 1, 2)]), ...palette, ...object(0x80, whole.slice(0, 12)), ...object(0x40, whole.slice(12)), ...end(0),
    ...composition(500, 0, [place(0, 5, 6)]), ...end(500),
    ...composition(900, 0x80, [place(0, 5, 6)]), ...end(900),
  ]));
  equal(reader.sets.map((s) => s.items.length), [1, 1, 0], "an epoch forgets what was before");
  const shown = reader.sets[1];
  equal([...pixelsOf(shown.items[0].object, rgbaOf(shown.colors!, 1080))].filter((_, i) => i % 4 === 3), [255, 255, 128, 128, 0, 0, 255, 255], "alpha");
});

Deno.test("run lengths, long and short", () => {
  equal([...decodeRle(new Uint8Array(rle), 4, 2)], [1, 1, 2, 2, 0, 0, 1, 1]);
  const long = decodeRle(new Uint8Array([0, 0xc1, 0x2c, 7, 0, 0x41, 0x2c, 3, 0, 0]), 601, 1);
  equal([long[0], long[299], long[300], long[599], long[600]], [7, 7, 0, 0, 3], "runs over 63");
});

Deno.test("colours from Y, Cr, Cb", () => {
  const rgba = rgbaOf(new Uint8Array([235, 128, 128, 255, 16, 128, 128, 255, 63, 240, 102, 128]), 1080);
  equal([...rgba.slice(0, 8)], [255, 255, 255, 255, 0, 0, 0, 255], "white and black");
  if (!(rgba[8] > 250 && rgba[9] < 6 && rgba[10] < 6 && rgba[11] === 128)) throw new Error(`red: ${rgba.slice(8, 12)}`);
});

Deno.test("bytes that are no PGS file give nothing", () => {
  const reader = new PgsReader();
  reader.push(new TextEncoder().encode("<html>not found</html>"));
  reader.push(file);
  equal(reader.sets.length, 0);
});

Deno.test("drawing puts each object at its place, and clears", () => {
  const done: string[] = [];
  globalThis.ImageData = class {
    constructor(public data: Uint8ClampedArray, public width: number, public height: number) {}
  } as unknown as typeof ImageData;
  const canvas = {
    width: 0,
    height: 0,
    getContext: () => ({
      clearRect: () => done.push("clear"),
      putImageData: (image: ImageData, ...at: number[]) => done.push(`put ${image.width}x${image.height} ${at}`),
    }),
  };
  const reader = new PgsReader();
  reader.push(file);
  drawSet(canvas, reader.sets[0]);
  drawSet(canvas, reader.sets[1]);
  drawSet(canvas, null);
  equal([canvas.width, canvas.height, done], [1920, 1080, ["clear", "put 4x2 100,900", "clear", "clear"]]);
});
