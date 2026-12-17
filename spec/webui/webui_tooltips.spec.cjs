const { test, expect } = require('@playwright/test');
const { openRenderer } = require('./webui_engine_fixture.cjs');

// Every render replaces the page, so a native title tip on a page redrawn a few
// times a second flickers or never shows. The renderer draws its own tip box
// and keeps it while the pointer stays on the same control or region.
const color = { r: 40, g: 40, b: 50, a: 1 };
const tree = generation => ({ type: 'page', cid: 'root', props: { title: 'Tips' }, children: [
  { type: 'stack', cid: 'stack', props: {}, children: [
    { type: 'text', cid: 'count', props: { content: `render ${generation}` } },
    { type: 'composite', cid: 'board', props: { width: 300, height: 60, scale: 1, layers: [
      { kind: 'rectangle', mode: 'fill', x: 0, y: 0, w: 300, h: 60, color },
      { kind: 'region', key: 'a', x1: 0, y1: 0, x2: 100, y2: 60, label: 'Region A tip', activates: true },
      { kind: 'region', key: 'b', x1: 100, y1: 0, x2: 200, y2: 60, label: `Ticking ${Math.floor(generation / 4)}`, activates: true },
      { kind: 'region', key: 'c', x1: 200, y1: 0, x2: 300, y2: 60, label: 'Region C tip' }
    ] } },
    { type: 'button', cid: 'button', props: { label: 'Button', tooltip: 'Button tip' } },
    // Positioned, clipped children are measured into place a frame after the
    // render; until then the pointer is over the bare page.
    { type: 'overlay', cid: 'placed', props: { positioned: true, clip_children: true }, children: [
      { type: 'composite', cid: 'back', placement: { x: 0, y: 0 }, props: { width: 300, height: 50, scale: 1, layers: [
        { kind: 'rectangle', mode: 'fill', x: 0, y: 0, w: 300, h: 50, color }
      ] } },
      { type: 'composite', cid: 'part', placement: { x: 120, y: 5 }, props: { width: 120, height: 40, scale: 1, layers: [
        { kind: 'region', key: 'd', x1: 0, y1: 0, x2: 120, y2: 40, label: 'Placed part tip', activates: true }
      ] } }
    ] }
  ] }
] });

async function openTips(page) {
  await page.setViewportSize({ width: 600, height: 420 });
  const wire = await openRenderer(page);
  wire.receive({ type: 'hello', pages: [{ address: 'tips' }] });
  await expect.poll(() => wire.sent.some(message => message.type === 'attach' && message.page === 'tips')).toBe(true);
  let generation = 1;
  const send = () => wire.receive({ type: 'render', page: 'tips', generation, bindings: {}, tree: tree(generation) });
  send();
  await expect(page.locator('[data-region="d"]')).toBeAttached();
  const ticker = setInterval(() => { generation += 1; send(); }, 150);
  // Measured in one evaluation: a locator's element can be replaced by the
  // next render between resolving it and reading its box.
  const center = selector => page.evaluate(selector => {
    const rect = document.querySelector(selector).getBoundingClientRect();
    return [rect.x + rect.width / 2, rect.y + rect.height / 2];
  }, selector);
  const tip = () => page.evaluate(() => {
    const box = document.querySelector('.webui-tip');
    return box && !box.hidden ? box.textContent : null;
  });
  const rendered = () => page.locator('[data-cid="count"]').textContent();
  // Counts every time the box is hidden, so a tip that blinks off between
  // renders fails even if it is showing again when the test looks.
  const countHides = () => page.evaluate(() => {
    window.tipHides = 0;
    const box = document.querySelector('.webui-tip');
    new MutationObserver(() => { if (box.hidden) window.tipHides += 1; }).observe(box, { attributes: true });
  });
  return { ticker, center, tip, rendered, countHides, hides: () => page.evaluate(() => window.tipHides) };
}

test('page titles become drawn tips that survive redraws and follow the page', async ({ page }) => {
  const { ticker, center, tip, rendered, countHides, hides } = await openTips(page);
  try {
    const held = await page.locator('[data-region="a"]').elementHandle();
    await expect.poll(() => held.evaluate(element => element.isConnected)).toBe(false);
    expect(await page.locator('.webui-page [title]').count()).toBe(0);
    expect(await page.locator('[data-region="c"]').getAttribute('data-tip')).toBe('Region C tip');
    expect(await page.locator('[data-region="c"]').getAttribute('aria-description')).toBe('Region C tip');

    await page.mouse.move(...await center('[data-region="a"]'));
    await page.waitForTimeout(200);
    expect(await tip()).toBeNull();
    await expect.poll(tip).toBe('Region A tip');
    await countHides();
    const before = await rendered();
    await page.waitForTimeout(1500);
    expect(await rendered()).not.toBe(before);
    expect(await tip()).toBe('Region A tip');
    expect(await hides()).toBe(0);

    // Moving straight on to the next region shows its tip at once.
    await page.mouse.move(...await center('[data-region="b"]'));
    await expect.poll(tip, { timeout: 300 }).toMatch(/^Ticking /);
    const first = await tip();
    await expect.poll(tip, { timeout: 2000 }).not.toBe(first);
    expect(await tip()).toMatch(/^Ticking /);

    await page.mouse.move(...await center('[data-cid="button"]'));
    await expect.poll(tip).toBe('Button tip');
    await page.mouse.move(590, 410);
    await expect.poll(tip).toBeNull();
  } finally { clearInterval(ticker); }
});

test('a press dismisses the tip until the pointer leaves and returns', async ({ page }) => {
  const { ticker, center, tip } = await openTips(page);
  try {
    const b = await center('[data-region="b"]');
    await page.mouse.move(...b);
    await expect.poll(tip).toMatch(/^Ticking /);
    await page.mouse.down();
    await page.mouse.up();
    expect(await tip()).toBeNull();
    await page.waitForTimeout(900);
    expect(await tip()).toBeNull();
    await page.mouse.move(...await center('[data-region="c"]'));
    await expect.poll(tip).toBe('Region C tip');
    await page.mouse.move(...b);
    await expect.poll(tip).toMatch(/^Ticking /);
  } finally { clearInterval(ticker); }
});

test('a positioned overlay child keeps its tip through redraws', async ({ page }) => {
  const { ticker, center, tip, rendered, countHides, hides } = await openTips(page);
  try {
    await page.mouse.move(...await center('[data-region="d"]'));
    await expect.poll(tip).toBe('Placed part tip');
    await countHides();
    const before = await rendered();
    await page.waitForTimeout(1500);
    expect(await rendered()).not.toBe(before);
    expect(await tip()).toBe('Placed part tip');
    expect(await hides()).toBe(0);
  } finally { clearInterval(ticker); }
});

test('a tip inside a modal dialog is drawn above it and stays through redraws', async ({ page }) => {
  await page.setViewportSize({ width: 600, height: 420 });
  const wire = await openRenderer(page);
  wire.receive({ type: 'hello', pages: [{ address: 'tips' }] });
  await expect.poll(() => wire.sent.some(message => message.type === 'attach' && message.page === 'tips')).toBe(true);
  let generation = 1;
  const send = () => wire.receive({ type: 'render', page: 'tips', generation, bindings: {},
    tree: { type: 'page', cid: 'root', props: { title: 'Tips' }, children: [
      { type: 'dialog', cid: 'dialog', props: { title: `Dialog ${generation}`, buttons: [] }, children: [
        { type: 'button', cid: 'inside', props: { label: 'Inside', tooltip: 'Dialog button tip' } }
      ] }
    ] } });
  send();
  await expect(page.locator('dialog[open] [data-cid="inside"]')).toBeVisible();
  const ticker = setInterval(() => { generation += 1; send(); }, 150);
  try {
    const [x, y] = await page.evaluate(() => {
      const rect = document.querySelector('[data-cid="inside"]').getBoundingClientRect();
      return [rect.x + rect.width / 2, rect.y + rect.height / 2];
    });
    await page.mouse.move(x, y);
    await expect.poll(() => page.evaluate(() => document.querySelector('.webui-tip:not([hidden])')?.textContent ?? null))
      .toBe('Dialog button tip');
    // Sample every frame for 1.5 s: the box must stay attached, shown and on top.
    const covered = await page.evaluate(() => new Promise(resolve => {
      let misses = 0, frames = 0;
      const until = performance.now() + 1500;
      const sample = () => {
        const box = document.querySelector('.webui-tip');
        let visible = false;
        if (box && box.isConnected && !box.hidden) {
          const rect = box.getBoundingClientRect();
          box.style.pointerEvents = 'auto';
          visible = document.elementFromPoint(rect.x + rect.width / 2, rect.y + rect.height / 2) === box;
          box.style.pointerEvents = '';
        }
        frames += 1;
        if (!visible) misses += 1;
        if (performance.now() < until) requestAnimationFrame(sample); else resolve({ misses, frames });
      };
      requestAnimationFrame(sample);
    }));
    expect(covered.frames).toBeGreaterThan(10);
    expect(covered.misses).toBe(0);
    expect(await page.locator('h2').textContent()).not.toBe('Dialog 1');
  } finally { clearInterval(ticker); }
});
