import { readFileSync } from 'node:fs';
import { execFileSync } from 'node:child_process';
import assert from 'node:assert/strict';
import { loadBoard } from './web/board.mjs';

class BoardImageData {
  /** @param {Uint8ClampedArray} data */
  constructor(data) {
    /** @type {Uint8ClampedArray} */
    this.data = data;
  }
}
Object.defineProperty(globalThis, 'ImageData', { value: BoardImageData, configurable: true });
const bytes = readFileSync(new URL('./web/epsilon_board.wasm', import.meta.url));
const { render, hit } = await loadBoard('data:application/wasm;base64,' + bytes.toString('base64'));
assert.throws(() => render({ fen: '8/8/8/8/8/8/8/7', size: 256 }));
for (const size of [128, 257, 512, 1024]) {
  for (const flipped of [false, true]) {
    for (const x of [-1, 0, size - 1, size])
      for (const y of [-1, 0, size - 1, size]) {
        const expected =
          x < 0 || y < 0 || x >= size || y >= size
            ? -1
            : ((y ? 56 : 0) + (x ? 7 : 0)) ^ (flipped ? 7 : 56);
        assert.equal(hit(x, y, size, flipped), expected);
      }
    for (let x = 0; x < size; x++)
      assert.equal(hit(x, 0, size, flipped), Math.floor((x * 8) / size) ^ (flipped ? 7 : 56));
    for (const fen of [
      'rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq - 0 1',
      '4k3/8/8/8/8/8/4R3/r3K3 b - - 0 1',
    ]) {
      const coordinates = size !== 128;
      const frame = render({
        size,
        fen,
        flipped,
        coordinates,
        legal: [0, 20],
        last: [52, 36],
        selected: 4,
        check: 60,
      });
      const native = execFileSync(
        process.argv[2],
        [fen, String(size), String(+flipped + 2 * coordinates)],
        { maxBuffer: 5e6 },
      );
      assert.equal(native.length, size * size * 4);
      assert.equal(native.compare(Buffer.from(frame.data)), 0);
      assert.ok(new Set(native).size > 50);
    }
  }
}
console.log('16 native/WASM frames matched');
const blank = { fen: '8/8/8/8/8/8/8/8', size: 256, coordinates: false };
const base = render(blank).data;
assert.deepEqual([...base.slice(0, 4)], [237, 230, 209, 255]);
assert.deepEqual([...base.slice(128, 132)], [118, 150, 86, 255]);
for (const overlay of [
  { selected: 56 },
  { check: 56 },
  { last: [56] },
  { legal: [56] },
  { fen: 'K7/8/8/8/8/8/8/8' },
]) {
  const marked = render({ ...blank, ...overlay }).data;
  const rotated = render({ ...blank, ...overlay, flipped: true }).data;
  const center = (16 * 256 + 16) * 4;
  assert.notEqual(marked[center], base[center]);
  assert.equal(marked[center], rotated[(240 * 256 + 240) * 4]);
}

// Includes fractional backing scale and non-divisible layout dimensions.
for (const [size, classicScale] of [
  [128, 0.5],
  [257, 1.25],
  [644, 1],
  [1288, 2],
  [1025, 3],
  [512, 4],
]) {
  for (const darkMode of [false, true]) {
    const fen = '4k3/8/8/8/8/8/4R3/r3K3 b - - 0 1';
    const flags = 2 | (+darkMode << 2) | (Math.round(classicScale * 256) << 8);
    const frame = render({
      size,
      fen,
      classicScale,
      darkMode,
      legal: [0, 20],
      last: [52, 36],
      selected: 4,
      check: 60,
    });
    const native = execFileSync(process.argv[2], [fen, String(size), String(flags)], {
      maxBuffer: 8e6,
    });
    assert.equal(native.compare(Buffer.from(frame.data)), 0);
    const solid = render({
      ...blank,
      size,
      classicScale,
      darkMode,
      light: 0xffffff,
      dark: 0xffffff,
    }).data;
    const at = (x, y) => solid[(y * size + x) * 4];
    assert.equal(at(0, 0), at(size - 1, size - 1));
    assert.equal(at(0, 0), at(size - 1, 0));
    assert.ok(at(0, 0) < at(Math.floor(size / 2), 0));
    assert.equal(at(24, 24), 255);
    if (!darkMode && classicScale >= 1) assert.equal(at(24, 0), 220);
    if (classicScale === 2) {
      assert.equal(at(0, 0), darkMode ? 8 : 23);
      assert.ok(at(2, 0) > at(0, 0) && at(2, 0) < at(24, 0));
    }
  }
}
assert.throws(() => render({ ...blank, classicScale: 5 }), RangeError);
console.log('12 classic native/WASM frames matched');
