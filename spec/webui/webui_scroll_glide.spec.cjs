const { test, expect } = require('@playwright/test');
const { openRenderer } = require('./webui_engine_fixture.cjs');

// A page is rebuilt at every render. A scroll box or a scrollable table was a
// new element each time: it showed its top until its place was put back a
// frame later, and the browser's smooth scroll, running on the replaced
// element, stopped, so the wheel jumped back and forth on a page that redraws
// several times a second. Every scrolling list now keeps its place and glides
// under the wheel through redraws, as menus and the story do.
const columns = [{ key: 'name', label: 'Ability' }, { key: 'ranks', label: 'Ranks' }];
const rows = Array.from({ length: 40 }, (_, index) => ({ key: `r${index}`, cells: { name: `Ability ${index}`, ranks: `${index % 5}/5` } }));
const table = (cid, props) => ({ type: 'table', cid, props: { headers: true, selection: 'single', columns, rows, ...props } });
const bindings = { box_table: ['selection_change'], own_table: ['selection_change'] };

const render = generation => ({ type: 'render', page: 'lists', generation, bindings,
  tree: { type: 'page', cid: 'root', props: { title: `Render ${generation}` }, children: [
    { type: 'columns', cid: 'cols', props: { count: 2, weights: [1, 1] }, children: [
      { type: 'scroll', cid: 'box', props: { slot: '0', max_height: 240 }, children: [table('box_table', { scrollable: false })] },
      { ...table('own_table', { slot: '1', height: 240 }) }
    ] }
  ] } });

const BOX = '[data-cid="box"]';
const OWN = '[data-cid="own_table"]';

/** Opens the page and redraws it every 100 ms until stopped. */
async function openLists(page) {
  await page.setViewportSize({ width: 800, height: 400 });
  const wire = await openRenderer(page);
  wire.receive({ type: 'hello', pages: [{ address: 'lists' }] });
  await expect.poll(() => wire.sent.some(message => message.type === 'attach' && message.page === 'lists')).toBe(true);
  let generation = 1;
  wire.receive(render(generation));
  await expect(page.locator(BOX)).toBeVisible();
  const ticker = setInterval(() => wire.receive(render(++generation)), 100);
  return { ...wire, stop: () => clearInterval(ticker), renders: () => generation };
}

// Found and read in one step: a redraw can replace the element between two calls.
const scrollTop = (page, selector) => page.evaluate(selector => document.querySelector(selector).scrollTop, selector);
const scrollRange = (page, selector) => page.evaluate(selector => {
  const list = document.querySelector(selector);
  return list.scrollHeight - list.clientHeight;
}, selector);
// A wheel notch glides three lines of the list's text, as the story's does.
const notch = (page, selector) => page.evaluate(selector => {
  const style = window.getComputedStyle(document.querySelector(selector));
  const line = parseFloat(style.lineHeight);
  return 3 * (Number.isFinite(line) && line > 0 ? line : parseFloat(style.fontSize) * 1.35);
}, selector);

/** Records a list's scrollTop at every frame, whichever element holds it after each redraw. */
const startSampling = (page, selector) => page.evaluate(selector => {
  window.listSamples = [];
  const sample = () => {
    if (!window.listSamples) return;
    const list = document.querySelector(selector);
    if (list) window.listSamples.push(list.scrollTop);
    requestAnimationFrame(sample);
  };
  requestAnimationFrame(sample);
}, selector);
const stopSampling = page => page.evaluate(() => {
  const samples = window.listSamples;
  window.listSamples = null;
  return samples;
});

/** Turns the wheel over the centre of a list. */
async function notches(page, selector, count, deltaY, gap) {
  const box = await page.evaluate(selector => {
    const { x, y, width, height } = document.querySelector(selector).getBoundingClientRect();
    return { x: x + width / 2, y: y + Math.min(height, 400 - y) / 2 };
  }, selector);
  await page.mouse.move(box.x, box.y);
  for (let index = 0; index < count; index += 1) {
    await page.mouse.wheel(0, deltaY);
    await page.waitForTimeout(gap);
  }
}

const backsteps = samples => samples.slice(1).filter((value, index) => samples[index] - value > 1);

test('a scroll box glides down through redraws, keeps its place and comes back up', async ({ page }) => {
  const lists = await openLists(page);
  try {
    expect(await scrollRange(page, BOX)).toBeGreaterThan(600);
    const step = await notch(page, BOX);
    const before = lists.renders();
    await startSampling(page, BOX);
    await notches(page, BOX, 5, 100, 120);
    await page.waitForTimeout(800);
    const samples = await stopSampling(page);
    expect(lists.renders() - before).toBeGreaterThan(5);
    const end = samples.at(-1);
    expect(end).toBeGreaterThanOrEqual(5 * step - 2);
    // Never pulled back by a redraw, and glided: no frame covers a whole notch.
    expect(backsteps(samples)).toEqual([]);
    expect(Math.max(...samples.slice(1).map((value, index) => value - samples[index]))).toBeLessThan(step);

    await page.waitForTimeout(500);
    expect(Math.abs(await scrollTop(page, BOX) - end)).toBeLessThanOrEqual(1);
    await notches(page, BOX, 7, -100, 120);
    await expect.poll(() => scrollTop(page, BOX)).toBeLessThanOrEqual(1);
  } finally {
    lists.stop();
  }
});

test('a fast wheel in a scroll box never jumps back through redraws', async ({ page }) => {
  const lists = await openLists(page);
  try {
    const step = await notch(page, BOX);
    await startSampling(page, BOX);
    await notches(page, BOX, 8, 100, 20);
    await page.waitForTimeout(800);
    const samples = await stopSampling(page);
    expect(backsteps(samples)).toEqual([]);
    expect(samples.at(-1)).toBeGreaterThanOrEqual(Math.min(8 * step, await scrollRange(page, BOX)) - 2);
  } finally {
    lists.stop();
  }
});

test('a wheel that slows below a notch keeps gliding instead of jumping', async ({ page }) => {
  const lists = await openLists(page);
  try {
    // A fling or an accelerated wheel crosses from notch-sized steps to small
    // pixel steps within one gesture. A small step used to set the goal at
    // once, skipping the rest of the glide in a single frame.
    const box = await page.evaluate(selector => {
      const { x, y, width, height } = document.querySelector(selector).getBoundingClientRect();
      return { x: x + width / 2, y: y + Math.min(height, 400 - y) / 2 };
    }, BOX);
    await page.mouse.move(box.x, box.y);
    const step = await notch(page, BOX);
    await startSampling(page, BOX);
    for (const deltaY of [120, 120, 120, 90, 60, 30]) {
      await page.mouse.wheel(0, deltaY);
      await page.waitForTimeout(16);
    }
    await page.waitForTimeout(800);
    const samples = await stopSampling(page);
    const end = samples.at(-1);
    expect(end).toBeGreaterThanOrEqual((120 * 3 + 90 + 60) / 100 * step + 30 - 2);
    expect(backsteps(samples)).toEqual([]);
    // A glide covers a share of what is left each frame (about a third at
    // 60 Hz); the jump covered all of it at once.
    const shares = samples.slice(1).flatMap((value, index) => {
      const moved = value - samples[index];
      return moved > 10 ? [moved / (end - samples[index])] : [];
    });
    expect(Math.max(...shares)).toBeLessThan(0.8);
  } finally {
    lists.stop();
  }
});

test('a table that scrolls itself keeps its place through redraws', async ({ page }) => {
  const lists = await openLists(page);
  try {
    expect(await scrollRange(page, OWN)).toBeGreaterThan(300);
    const step = await notch(page, OWN);
    await notches(page, OWN, 3, 100, 120);
    await expect.poll(() => scrollTop(page, OWN)).toBeGreaterThanOrEqual(3 * step - 2);
    await page.waitForTimeout(300);
    const held = await scrollTop(page, OWN);
    await page.waitForTimeout(500);
    expect(Math.abs(await scrollTop(page, OWN) - held)).toBeLessThanOrEqual(1);
  } finally {
    lists.stop();
  }
});

test('a focused row restored after a redraw does not pull its list back', async ({ page }) => {
  const lists = await openLists(page);
  try {
    // Focus the first row the way a click does, then wheel away from it.
    await page.evaluate(() => document.querySelector('[data-cid="box_table"] tr[data-row-key="r0"]').focus());
    const step = await notch(page, BOX);
    await notches(page, BOX, 5, 100, 120);
    await page.waitForTimeout(700);
    expect(await page.evaluate(() => document.activeElement?.dataset?.rowKey)).toBe('r0');
    expect(await scrollTop(page, BOX)).toBeGreaterThanOrEqual(5 * step - 2);
  } finally {
    lists.stop();
  }
});

test('a box that scrolls both ways keeps its place on both axes through redraws', async ({ page }) => {
  // A map in a scroll box, panned by dragging: the glide put the vertical place
  // back before the frame that restores the box, and the scroll event that
  // fired was recorded and reported with the fresh box at 0 across, so every
  // redraw sent the box back to its left edge.
  await page.setViewportSize({ width: 800, height: 400 });
  const wire = await openRenderer(page);
  wire.receive({ type: 'hello', pages: [{ address: 'map' }] });
  await expect.poll(() => wire.sent.some(message => message.type === 'attach' && message.page === 'map')).toBe(true);
  const map = generation => ({ type: 'render', page: 'map', generation, bindings: { map_box: ['scrolled'] },
    tree: { type: 'page', cid: 'root', props: { title: `Map ${generation}` }, children: [
      { type: 'scroll', cid: 'map_box', props: { width: 300, height: 240 }, children: [
        { type: 'composite', cid: 'map_canvas', props: { width: 1200, height: 1200, scale: 1, layers: [] } }
      ] }
    ] } });
  let generation = 1;
  wire.receive(map(generation));
  const BOX_MAP = '[data-cid="map_box"]';
  await expect(page.locator(BOX_MAP)).toBeVisible();
  const ticker = setInterval(() => wire.receive(map(++generation)), 100);
  try {
    // Panned, as a drag on the map does.
    await page.evaluate(selector => { const box = document.querySelector(selector); box.scrollLeft = 300; box.scrollTop = 200; }, BOX_MAP);
    await page.waitForTimeout(150);
    const sentBefore = wire.sent.length;
    const rendersBefore = generation;
    await page.waitForTimeout(800);
    expect(generation - rendersBefore).toBeGreaterThan(5);
    const place = await page.evaluate(selector => { const box = document.querySelector(selector); return [box.scrollLeft, box.scrollTop]; }, BOX_MAP);
    expect(place).toEqual([300, 200]);
    // And the script was never told the box went back to the left edge.
    const reported = wire.sent.slice(sentBefore).filter(message => message.type === 'event' && message.event === 'scrolled');
    expect(reported.filter(message => message.payload?.position_x !== 300)).toEqual([]);
  } finally {
    clearInterval(ticker);
  }
});

test('a move whose scroll event has not come yet survives a redraw', async ({ page }) => {
  // Home in a menu, a focused entry or the scroll bar moves a list at once, and
  // the browser reports it a frame later. A render in between used to put the
  // list back where it was before the move.
  await page.setViewportSize({ width: 800, height: 400 });
  // The page's own message listener, to deliver a render in the same task as the move.
  await page.addInitScript(() => {
    const add = EventTarget.prototype.addEventListener;
    EventTarget.prototype.addEventListener = function (type, listener, options) {
      if (type === 'message' && this !== window) window.testReceive = message => listener({ data: JSON.stringify(message) });
      return add.call(this, type, listener, options);
    };
  });
  const wire = await openRenderer(page);
  wire.receive({ type: 'hello', pages: [{ address: 'lists' }] });
  await expect.poll(() => wire.sent.some(message => message.type === 'attach' && message.page === 'lists')).toBe(true);
  const board = generation => ({ type: 'render', page: 'lists', generation,
    tree: { type: 'page', cid: 'root', props: { title: `Render ${generation}` }, children: [
      { type: 'scroll', cid: 'box', props: { width: 300, height: 240 }, children: [
        { type: 'composite', cid: 'map', props: { width: 1200, height: 1200, scale: 1, layers: [] } }
      ] }
    ] } });
  wire.receive(board(1));
  await expect(page.locator(BOX)).toBeVisible();
  const place = () => page.evaluate(selector => { const box = document.querySelector(selector); return [box.scrollTop, box.scrollLeft]; }, BOX);
  let generation = 1;
  for (const [top, left] of [[300, 200], [0, 0], [150, 40]]) {
    await page.evaluate(([selector, at, message]) => {
      const box = document.querySelector(selector);
      [box.scrollTop, box.scrollLeft] = at;
      window.testReceive(message);
    }, [BOX, [top, left], board(++generation)]);
    await expect(page.locator('h1')).toHaveText(`Render ${generation}`);
    await page.waitForTimeout(80);
    expect(await place()).toEqual([top, left]);
  }
});

/** A table wider and taller than its box, on a page that does not redraw. */
async function openWide(page, extra = []) {
  await page.setViewportSize({ width: 600, height: 400 });
  const wire = await openRenderer(page);
  wire.receive({ type: 'hello', pages: [{ address: 'wide' }] });
  await expect.poll(() => wire.sent.some(message => message.type === 'attach' && message.page === 'wide')).toBe(true);
  const many = Array.from({ length: 14 }, (_, index) => ({ key: `c${index}`, label: `Column number ${index}` }));
  wire.receive({ type: 'render', page: 'wide', generation: 1, tree: { type: 'page', cid: 'root', props: { title: 'Wide' }, children: [
    { type: 'table', cid: 'own_table', props: { headers: true, height: 240, columns: many, rows: rows.map(row => ({
      key: row.key, cells: Object.fromEntries(many.map(column => [column.key, `${column.key} of ${row.key}`])) })) } },
    ...extra
  ] } });
  await expect(page.locator(OWN)).toBeVisible();
  const box = await page.locator(OWN).boundingBox();
  await page.mouse.move(box.x + box.width / 2, box.y + box.height / 2);
  return wire;
}

test('a diagonal swipe scrolls sideways as well as down', async ({ page }) => {
  await openWide(page);
  for (let index = 0; index < 10; index += 1) await page.mouse.wheel(30, 2);
  await page.waitForTimeout(200);
  const place = () => page.evaluate(selector => { const list = document.querySelector(selector); return [list.scrollLeft, list.scrollTop]; }, OWN);
  expect(await place()).toEqual([300, 20]);
  for (let index = 0; index < 4; index += 1) await page.mouse.wheel(-30, 2);
  await page.waitForTimeout(200);
  expect(await place()).toEqual([180, 28]);
});

test('a larger pixel step never moves a list less than a smaller one', async ({ page }) => {
  await openWide(page);
  const moved = [];
  for (const deltaY of [10, 40, 49, 50, 60, 84, 100, 150]) {
    await page.evaluate(selector => { document.querySelector(selector).scrollTop = 0; }, OWN);
    await page.waitForTimeout(60);
    await page.mouse.wheel(0, deltaY);
    await page.waitForTimeout(500);
    moved.push(Math.round(await scrollTop(page, OWN)));
  }
  expect(moved).toEqual([...moved].sort((a, b) => a - b));
  expect(moved.slice(0, 3)).toEqual([10, 40, 49]);
  expect(Math.abs(moved[6] - await notch(page, OWN))).toBeLessThanOrEqual(1);
});

test('the wheel over a focused number box is left to the browser, and scrolls its list once the box is not focused', async ({ page, browserName }) => {
  // As on main: the glide leaves that event alone. Chromium steps a focused
  // number box on the wheel and the list stays put. WebKit does not step it
  // and scrolls the list itself.
  const steps = browserName !== 'webkit';
  await page.setViewportSize({ width: 600, height: 400 });
  const wire = await openRenderer(page);
  wire.receive({ type: 'hello', pages: [{ address: 'numbers' }] });
  await expect.poll(() => wire.sent.some(message => message.type === 'attach' && message.page === 'numbers')).toBe(true);
  wire.receive({ type: 'render', page: 'numbers', generation: 1, bindings: { amount: ['change'] },
    tree: { type: 'page', cid: 'root', props: { title: 'Numbers' }, children: [
      { type: 'scroll', cid: 'box', props: { height: 200 }, children: [
        { type: 'number_input', cid: 'amount', props: { label: 'Amount', value: 5, min: 0, max: 50, step: 1 } },
        table('box_table', { scrollable: false })
      ] }
    ] } });
  const amount = page.locator('input[type="number"]');
  const at = await amount.boundingBox();
  await amount.focus();
  await page.mouse.move(at.x + 10, at.y + at.height / 2);
  await page.mouse.wheel(0, 100);
  const changes = () => wire.sent.filter(message => message.type === 'event' && message.cid === 'amount' && message.event === 'change');
  if (steps) {
    await expect.poll(() => amount.inputValue()).toBe('4');
    await expect.poll(() => changes().length).toBe(1);
    await page.waitForTimeout(400);
    expect(await scrollTop(page, BOX)).toBe(0);
  } else {
    await expect.poll(() => scrollTop(page, BOX)).toBeGreaterThan(20);
    await page.waitForTimeout(400);
    expect(await amount.inputValue()).toBe('5');
    expect(changes().length).toBe(0);
  }
  const value = await amount.inputValue();
  const sent = changes().length;
  const before = await scrollTop(page, BOX);

  // Not focused, the same notch is the list's in every engine.
  await amount.evaluate(input => input.blur());
  await page.mouse.wheel(0, 100);
  await expect.poll(() => scrollTop(page, BOX)).toBeGreaterThan(before + 20);
  expect(await amount.inputValue()).toBe(value);
  expect(changes().length).toBe(sent);
});
