// PGS, the picture subtitles of Blu-ray (a `.sup` file): read as it arrives, and drawn on a canvas over the video.
//
// The file is a row of segments, each "PG", the time to show it (90 kHz), the time to decode it, a type and a length. A display
// set is a composition (what to put where), palettes and objects (run-length pictures) and an end. A set may use palettes and
// objects of earlier ones, back to the last that starts an epoch.

const PALETTE = 0x14, OBJECT = 0x15, COMPOSITION = 0x16, END = 0x80;
const EPOCH_START = 0x80, CROPPED = 0x40;

const two = (b, i) => (b[i] << 8) | b[i + 1];

/** Takes the file's bytes in any pieces, and keeps in `sets` what is shown from which moment on. */
export class PgsReader {
  constructor() {
    this.sets = [];
    this.left = new Uint8Array(0);
    this.palettes = new Map();
    this.objects = new Map();
    this.next = null;
    this.bad = false;
  }

  push(bytes) {
    if (this.bad) return;
    let data = bytes;
    if (this.left.length) {
      data = new Uint8Array(this.left.length + bytes.length);
      data.set(this.left);
      data.set(bytes, this.left.length);
    }
    let at = 0;
    while (at + 13 <= data.length) {
      // Not a PGS file, or one that is cut wrong: nothing after this can be trusted.
      if (data[at] !== 0x50 || data[at + 1] !== 0x47) return void (this.bad = true);
      const length = two(data, at + 11);
      if (at + 13 + length > data.length) break;
      const time = (two(data, at + 2) * 65536 + two(data, at + 4)) / 90;
      this.segment(data[at + 10], time, data.subarray(at + 13, at + 13 + length));
      at += 13 + length;
    }
    this.left = data.slice(at);
  }

  segment(type, time, body) {
    if (type === COMPOSITION && body.length >= 11) {
      if (body[7] & EPOCH_START) {
        this.palettes.clear();
        this.objects.clear();
      }
      const next = { time, width: two(body, 0), height: two(body, 2), palette: body[9], places: [] };
      let at = 11;
      for (let i = 0; i < body[10] && at + 8 <= body.length; i++) {
        const place = { object: two(body, at), x: two(body, at + 4), y: two(body, at + 6), crop: null };
        const cropped = body[at + 3] & CROPPED;
        at += 8;
        if (cropped && at + 8 <= body.length) {
          place.crop = { x: two(body, at), y: two(body, at + 2), width: two(body, at + 4), height: two(body, at + 6) };
          at += 8;
        }
        next.places.push(place);
      }
      this.next = next;
    } else if (type === PALETTE && body.length >= 2) {
      // A new table each time: the sets before keep the one they had.
      const colors = new Uint8Array(this.palettes.get(body[0]) ?? 1024);
      for (let at = 2; at + 5 <= body.length; at += 5) colors.set(body.subarray(at + 1, at + 5), body[at] * 4);
      this.palettes.set(body[0], colors);
    } else if (type === OBJECT && body.length >= 4) {
      const id = two(body, 0);
      if (body[3] & 0x80) {
        if (body.length < 11) return;
        this.objects.set(id, { width: two(body, 7), height: two(body, 9), parts: [body.slice(11)] });
      } else {
        this.objects.get(id)?.parts.push(body.slice(4));
      }
    } else if (type === END && this.next) {
      const { time: from, width, height, palette, places } = this.next;
      const colors = this.palettes.get(palette);
      const items = !colors ? [] : places.flatMap((place) => {
        const object = this.objects.get(place.object);
        return object ? [{ object, x: place.x, y: place.y, crop: place.crop }] : [];
      });
      this.sets.push({ time: from, width, height, colors, items });
      this.next = null;
    }
  }
}

/** Where in `sets` the one shown at `ms` is; -1 before the first. */
export function setAt(sets, ms) {
  let low = 0, high = sets.length;
  while (low < high) {
    const middle = (low + high) >> 1;
    if (sets[middle].time <= ms) low = middle + 1;
    else high = middle;
  }
  return low - 1;
}

/** The colour numbers of an object, row after row, from its run lengths. */
export function decodeRle(data, width, height) {
  const out = new Uint8Array(width * height);
  let x = 0, y = 0, at = 0;
  while (at < data.length && y < height) {
    let color = data[at++], run = 1;
    if (color === 0) {
      const flags = data[at++];
      if (!flags) {
        x = 0;
        y++;
        continue;
      }
      run = flags & 0x3f;
      if (flags & 0x40) run = (run << 8) | data[at++];
      color = flags & 0x80 ? data[at++] : 0;
    }
    const end = Math.min(x + run, width);
    if (color && end > x) out.fill(color, y * width + x, y * width + end);
    x += run;
  }
  return out;
}

/** The colour table as RGBA, from Y, Cr, Cb and alpha: BT.709 for HD, BT.601 below it. */
export function rgbaOf(colors, height) {
  const [red, greenBlue, greenRed, blue] = height > 576 ? [1.793, 0.213, 0.533, 2.112] : [1.596, 0.392, 0.813, 2.017];
  const out = new Uint8ClampedArray(1024);
  for (let i = 0; i < 1024; i += 4) {
    const y = 1.164 * (colors[i] - 16), cr = colors[i + 1] - 128, cb = colors[i + 2] - 128;
    out[i] = y + red * cr;
    out[i + 1] = y - greenBlue * cb - greenRed * cr;
    out[i + 2] = y + blue * cb;
    out[i + 3] = colors[i + 3];
  }
  return out;
}

/** The pixels of one object under one colour table. */
export function pixelsOf(object, rgba) {
  const length = object.parts.reduce((sum, part) => sum + part.length, 0);
  let data = object.parts[0];
  if (object.parts.length > 1) {
    data = new Uint8Array(length);
    let at = 0;
    for (const part of object.parts) {
      data.set(part, at);
      at += part.length;
    }
  }
  const numbers = decodeRle(data, object.width, object.height);
  const pixels = new Uint8ClampedArray(numbers.length * 4);
  const from = new Uint32Array(rgba.buffer), to = new Uint32Array(pixels.buffer);
  for (let i = 0; i < numbers.length; i++) to[i] = from[numbers[i]];
  return pixels;
}

/** Draws one display set on `canvas`, which takes the set's own size (the picture the subtitles were made for). */
export function drawSet(canvas, set) {
  const context = canvas.getContext("2d");
  if (set && (canvas.width !== set.width || canvas.height !== set.height)) {
    canvas.width = set.width;
    canvas.height = set.height;
  }
  context.clearRect(0, 0, canvas.width, canvas.height);
  if (!set?.items.length) return;
  const rgba = rgbaOf(set.colors, set.height);
  for (const { object, x, y, crop } of set.items) {
    if (!object.width || !object.height) continue;
    const image = new ImageData(pixelsOf(object, rgba), object.width, object.height);
    // Cropped: only that part of the picture, its corner put at the place named.
    if (crop) context.putImageData(image, x - crop.x, y - crop.y, crop.x, crop.y, crop.width, crop.height);
    else context.putImageData(image, x, y);
  }
}
