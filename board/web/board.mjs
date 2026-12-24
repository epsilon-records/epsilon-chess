export async function loadBoard(url = new URL('epsilon_board.wasm', import.meta.url)) {
  const response = await fetch(url);
  if (!response.ok) throw new Error(`Board HTTP ${response.status}`);
  const { instance } = await WebAssembly.instantiate(await response.arrayBuffer());
  const api = instance.exports;
  const ptr = api.eb_buffer_v1();
  const valid = (n) => Number.isInteger(n) && n >= 128 && n <= 2048;

  function hit(x, y, size, flipped = false) {
    if (
      !valid(size) ||
      !Number.isFinite(x) ||
      !Number.isFinite(y) ||
      x < 0 ||
      y < 0 ||
      x >= size ||
      y >= size
    )
      return -1;
    return api.eb_hit_v1(Math.floor(x), Math.floor(y), size, +flipped);
  }

  function render({
    fen,
    size,
    flipped = false,
    coordinates = true,
    selected = -1,
    classicScale = 0,
    darkMode = false,
    legal = [],
    last = [],
    check = -1,
    light = 0xede6d1,
    dark = 0x769656,
  }) {
    if (!valid(size)) throw new RangeError('Invalid board size');
    if (
      classicScale !== 0 &&
      !(Number.isFinite(classicScale) && classicScale >= 0.5 && classicScale <= 4)
    )
      throw new RangeError('Invalid classic scale');
    const flags =
      +flipped | (+coordinates << 1) | (+darkMode << 2) | (Math.round(classicScale * 256) << 8);
    const placement = fen.split(' ')[0];
    if (!/^[pnbrqkPNBRQK1-8/]{15,71}$/.test(placement)) throw new Error('Invalid placement');
    const data = new Uint8Array(api.memory.buffer, ptr, 144);
    data.fill(0);
    data.set(new TextEncoder().encode(placement));
    function mark(s, bit) {
      if (!Number.isInteger(s) || s < 0 || s >= 64) throw new RangeError('Invalid square');
      data[80 + s] |= bit;
    }
    for (const s of legal) mark(s, 1);
    for (const s of last) mark(s, 2);
    if (selected !== -1) mark(selected, 4);
    if (check !== -1) mark(check, 8);
    if (!api.eb_render_v1(ptr, ptr + 144, size, flags, light, dark))
      throw new Error('Invalid placement');
    const pixels = new Uint8ClampedArray(api.memory.buffer, ptr + 144, size * size * 4);
    return new ImageData(pixels.slice(), size, size);
  }
  return { hit, render };
}
