const { test, expect } = require('@playwright/test');
const { openRenderer } = require('./webui_engine_fixture.cjs');

// A page is rebuilt at every render, open menus included. A long menu that a
// script holds open (open: true) and redraws several times a second used to
// restart at its top and lose the wheel's glide, so the wheel went back and
// forth. Each menu list now keeps its place through redraws.
const entries = (prefix, count) => Array.from({ length: count }, (_, index) => (
  { type: 'button', cid: `${prefix}${index}`, props: { label: `${prefix} ${index}` } }));
const bindings = { menu: ['dismiss'] };
for (const entry of [...entries('entry', 30), ...entries('sub', 40), ...entries('last', 20)]) bindings[entry.cid] = ['activate'];

const render = (generation, open = true) => ({ type: 'render', page: 'menus', generation, bindings,
  tree: { type: 'page', cid: 'root', props: { title: `Render ${generation}` }, children: [
    { type: 'group', cid: 'menu', props: { menu: 'context', key: 'verbs', open, popup_position: [40, 20] }, children: [
      ...entries('entry', 30),
      { type: 'group', cid: 'more', props: { menu: 'submenu', label: 'More entries' }, children: entries('sub', 40) },
      ...entries('last', 20)
    ] }
  ] } });

const MENU = '.webui-context-menu:not([style*="display: none"])';
const SUBMENU = '.submenu-items:not([style*="display: none"])';

/** Opens the page with its menu held open, and redraws it every 100 ms until stopped. */
async function openMenus(page) {
  await page.setViewportSize({ width: 600, height: 300 });
  const wire = await openRenderer(page);
  wire.receive({ type: 'hello', pages: [{ address: 'menus' }] });
  await expect.poll(() => wire.sent.some(message => message.type === 'attach' && message.page === 'menus')).toBe(true);
  let generation = 1;
  wire.receive(render(generation));
  await expect(page.locator(MENU)).toBeVisible();
  const redraw = (open = true) => wire.receive(render(++generation, open));
  const ticker = setInterval(redraw, 100);
  return { ...wire, redraw, stop: () => clearInterval(ticker), renders: () => generation };
}

/** Records a list's scrollTop at every frame, whichever element holds it after each redraw. */
const startSampling = (page, selector) => page.evaluate(selector => {
  window.menuSamples = [];
  const sample = () => {
    if (!window.menuSamples) return;
    const list = document.querySelector(selector);
    if (list) window.menuSamples.push(list.scrollTop);
    requestAnimationFrame(sample);
  };
  requestAnimationFrame(sample);
}, selector);
const stopSampling = page => page.evaluate(() => {
  const samples = window.menuSamples;
  window.menuSamples = null;
  return samples;
});
const scrollTop = (page, selector) => page.locator(selector).evaluate(list => list.scrollTop);

/** Turns the wheel over the centre of a list, one notch every 120 ms. */
async function notches(page, selector, count, deltaY) {
  // Read in one step: a redraw can replace the list between two locator calls.
  const box = await page.evaluate(selector => {
    const { x, y, width, height } = document.querySelector(selector).getBoundingClientRect();
    return { x, y, width, height };
  }, selector);
  await page.mouse.move(box.x + box.width / 2, box.y + Math.min(box.height, 300 - box.y) / 2);
  for (let index = 0; index < count; index += 1) {
    await page.mouse.wheel(0, deltaY);
    await page.waitForTimeout(120);
  }
}

test('a held-open menu glides down through redraws, keeps its place and comes back up', async ({ page }) => {
  const menus = await openMenus(page);
  try {
    const list = page.locator(MENU);
    expect(await list.evaluate(element => element.scrollHeight - element.clientHeight)).toBeGreaterThan(600);
    const before = menus.renders();
    await startSampling(page, MENU);
    await notches(page, MENU, 5, 100);
    await page.waitForTimeout(800);
    const samples = await stopSampling(page);
    expect(menus.renders() - before).toBeGreaterThan(5);

    const end = samples.at(-1);
    expect(end).toBeGreaterThanOrEqual(400);
    // Never pulled back toward the top by a redraw on the way down.
    const backs = samples.slice(1).filter((value, index) => samples[index] - value > 1);
    expect(backs).toEqual([]);

    await page.waitForTimeout(500);
    expect(Math.abs(await scrollTop(page, MENU) - end)).toBeLessThanOrEqual(1);

    await notches(page, MENU, 6, -100);
    await expect.poll(() => scrollTop(page, MENU)).toBeLessThanOrEqual(1);
  } finally {
    menus.stop();
  }
});

test('a submenu list keeps its place through redraws', async ({ page }) => {
  const menus = await openMenus(page);
  try {
    // The menu is rebuilt every 100 ms, so a pointer click waits for a trigger
    // that holds still (WebKit never sees one); click the current trigger.
    await page.evaluate(() => document.querySelector('[data-cid="more"] > .submenu-trigger').click());
    const panel = page.locator(SUBMENU);
    await expect(panel).toBeVisible();
    expect(await panel.evaluate(element => element.scrollHeight - element.clientHeight)).toBeGreaterThan(400);
    await notches(page, SUBMENU, 4, 100);
    await expect.poll(() => scrollTop(page, SUBMENU)).toBeGreaterThanOrEqual(300);
    await page.waitForTimeout(300);
    const held = await scrollTop(page, SUBMENU);
    await page.waitForTimeout(500);
    expect(Math.abs(await scrollTop(page, SUBMENU) - held)).toBeLessThanOrEqual(1);
  } finally {
    menus.stop();
  }
});

test('a menu opened afresh starts at its top', async ({ page }) => {
  const menus = await openMenus(page);
  try {
    await notches(page, MENU, 3, 100);
    await expect.poll(() => scrollTop(page, MENU)).toBeGreaterThanOrEqual(200);
    menus.stop();
    menus.redraw(false);
    await expect(page.locator(MENU)).toHaveCount(0);
    menus.redraw(true);
    await expect(page.locator(MENU)).toBeVisible();
    await page.waitForTimeout(100);
    expect(await scrollTop(page, MENU)).toBe(0);
  } finally {
    menus.stop();
  }
});
