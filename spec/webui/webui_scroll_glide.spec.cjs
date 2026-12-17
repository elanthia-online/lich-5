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
