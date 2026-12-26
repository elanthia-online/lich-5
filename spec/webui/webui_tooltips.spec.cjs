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
    // Titles stay on the page; only what is under the pointer gives its own up.
    expect(await page.locator('[data-region="c"]').getAttribute('title')).toBe('Region C tip');
    expect(await page.locator('.webui-page [data-tip]').count()).toBe(0);

    await page.mouse.move(...await center('[data-region="a"]'));
    await expect(page.locator('[data-region="a"]')).toHaveAttribute('data-tip', 'Region A tip');
    await expect(page.locator('[data-region="a"]')).not.toHaveAttribute('title');
    expect(await page.locator('[data-region="c"]').getAttribute('title')).toBe('Region C tip');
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
    await expect(page.locator('[data-cid="button"]')).toHaveAttribute('title', 'Button tip');
    expect(await page.locator('.webui-page [data-tip]').count()).toBe(0);
  } finally { clearInterval(ticker); }
});

test('a key dismisses the tip until the pointer leaves and returns', async ({ page }) => {
  const { ticker, center, tip } = await openTips(page);
  try {
    const [x, y] = await center('[data-cid="button"]');
    await page.mouse.move(x, y);
    await expect.poll(tip).toBe('Button tip');
    await page.keyboard.press('Shift');
    expect(await tip()).toBeNull();
    await page.waitForTimeout(1200); // eight redraws under a still pointer
    expect(await tip()).toBeNull();
    await page.mouse.move(x + 1, y);
    await page.waitForTimeout(700);
    expect(await tip()).toBeNull();
    await page.mouse.move(590, 410);
    await page.mouse.move(x, y);
    await expect.poll(tip).toBe('Button tip');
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

/** Opens one page that is drawn once: an image and an icon button named only by their tips. */
async function openStill(page, pagesAfter) {
  await page.setViewportSize({ width: 600, height: 420 });
  const wire = await openRenderer(page);
  wire.receive({ type: 'hello', pages: [{ address: 'tips' }] });
  await expect.poll(() => wire.sent.some(message => message.type === 'attach' && message.page === 'tips')).toBe(true);
  wire.receive({ type: 'render', page: 'tips', generation: 1, bindings: {},
    tree: { type: 'page', cid: 'root', props: { title: 'Tips' }, children: [
      { type: 'stack', cid: 'outer', props: { tooltip: 'Container tip' }, children: [
        { type: 'image', cid: 'picture', props: { tooltip: 'Fixture image', width: 60, height: 60,
          src: 'data:image/gif;base64,R0lGODlhAQABAIAAAP///wAAACwAAAAAAQABAAACAkQBADs=' } },
        { type: 'button', cid: 'icon', props: { label: '', tooltip: 'Icon tip' } },
        { type: 'button', cid: 'go', props: { label: 'Go', tooltip: 'Go tip' } },
        { type: 'text', cid: 'words', props: { content: 'Words with no tip of their own' } }
      ] }
    ] } });
  await expect(page.locator('[data-cid="go"]')).toBeVisible();
  const center = async selector => {
    const box = await page.locator(selector).boundingBox();
    return [box.x + box.width / 2, box.y + box.height / 2];
  };
  const tip = () => page.evaluate(() => {
    const box = document.querySelector('.webui-tip');
    return box && !box.hidden ? box.textContent : null;
  });
  return { wire, center, tip, retire: () => wire.receive({ type: 'pages', pages: pagesAfter || [] }) };
}

test('an element named only by its tip keeps that name, under the pointer and away from it', async ({ page }) => {
  const { center, tip } = await openStill(page);
  const names = async () => {
    const tree = await page.locator('.webui-page').ariaSnapshot();
    return ['img "Fixture image"', 'button "Icon tip"', 'button "Go"'].filter(name => tree.includes(name));
  };
  const all = ['img "Fixture image"', 'button "Icon tip"', 'button "Go"'];
  expect(await names()).toEqual(all);
  for (const cid of ['picture', 'icon', 'go']) {
    await page.mouse.move(...await center(`[data-cid="${cid}"]`));
    await expect(page.locator(`[data-cid="${cid}"]`)).not.toHaveAttribute('title');
    expect(await names(), cid).toEqual(all);
  }
  await expect.poll(tip).toBe('Go tip');
  // A visible label stays the name; the tip describes it.
  await expect(page.locator('[data-cid="go"]')).toHaveAttribute('aria-description', 'Go tip');
  await expect(page.locator('[data-cid="go"]')).not.toHaveAttribute('aria-label');
  await page.mouse.move(590, 410);
  await expect(page.locator('[data-cid="go"]')).toHaveAttribute('title', 'Go tip');
  await expect(page.locator('[data-cid="go"]')).not.toHaveAttribute('aria-description');
  await expect(page.locator('[data-cid="icon"]')).not.toHaveAttribute('aria-label');
  expect(await names()).toEqual(all);
});

test('the browser finds no title to draw around the pointer: an outer title is held too', async ({ page }) => {
  const { center, tip } = await openStill(page);
  await page.mouse.move(...await center('[data-cid="go"]'));
  await expect.poll(tip).toBe('Go tip');
  expect(await page.evaluate(() => document.querySelector('[data-cid="go"]').closest('[title]'))).toBeNull();
  await page.mouse.move(...await center('[data-cid="words"]'));
  await expect.poll(tip).toBe('Container tip');
  await expect(page.locator('[data-cid="go"]')).toHaveAttribute('title', 'Go tip');
  await page.mouse.move(590, 410);
  await expect(page.locator('[data-cid="outer"]')).toHaveAttribute('title', 'Container tip');
});

test('a tip does not outlive its page, shown or still waiting to show', async ({ page }) => {
  const shown = await openStill(page);
  await page.mouse.move(...await shown.center('[data-cid="go"]'));
  await expect.poll(shown.tip).toBe('Go tip');
  shown.retire();
  await expect(page.locator('.webui-page')).toHaveCount(0);
  expect(await shown.tip()).toBeNull();
});

test('a tip waiting to show does not open once its page has gone', async ({ page }) => {
  const { center, tip, retire } = await openStill(page);
  await page.mouse.move(...await center('[data-cid="go"]'));
  await page.waitForTimeout(150);
  expect(await tip()).toBeNull();
  retire();
  await expect(page.locator('.webui-page')).toHaveCount(0);
  await page.waitForTimeout(900);
  expect(await tip()).toBeNull();
});

test('a render that removes the control under the pointer during the delay opens no tip', async ({ page }) => {
  const { wire, center, tip } = await openStill(page);
  // Every text the box shows, so a tip that opens and closes between looks is caught.
  await page.evaluate(() => {
    window.tipTexts = [];
    new MutationObserver(() => {
      const box = document.querySelector('.webui-tip');
      if (box && !box.hidden) window.tipTexts.push(box.textContent);
    }).observe(document.documentElement, { attributes: true, childList: true, subtree: true });
  });
  await page.mouse.move(...await center('[data-cid="go"]'));
  await page.waitForTimeout(400);
  expect(await tip()).toBeNull();
  // The button and its tip are gone, and nothing with a tip is left under the pointer.
  wire.receive({ type: 'render', page: 'tips', generation: 2, bindings: {},
    tree: { type: 'page', cid: 'root', props: { title: 'Tips' }, children: [
      { type: 'stack', cid: 'outer', props: {}, children: [
        { type: 'text', cid: 'words', props: { content: 'Words with no tip of their own' } }
      ] }
    ] } });
  await expect(page.locator('[data-cid="go"]')).toHaveCount(0);
  await page.waitForTimeout(800);
  expect(await page.evaluate(() => window.tipTexts)).toEqual([]);
});

test('a tip whose target loses it hides on a page redrawn faster than the second look', async ({ page }) => {
  const { wire, center, tip } = await openStill(page);
  const still = tooltip => ({ type: 'page', cid: 'root', props: { title: 'Tips' }, children: [
    { type: 'stack', cid: 'outer', props: {}, children: [
      { type: 'button', cid: 'go', props: tooltip ? { label: 'Go', tooltip } : { label: 'Go' } },
      { type: 'text', cid: 'words', props: { content: 'Words with no tip of their own' } }
    ] }
  ] });
  let generation = 2, tooltip = 'Go tip';
  const send = () => wire.receive({ type: 'render', page: 'tips', generation: generation += 1, bindings: {}, tree: still(tooltip) });
  send();
  // Faster than the 120 ms the second look waits.
  const ticker = setInterval(send, 100);
  try {
    await page.mouse.move(...await center('[data-cid="go"]'));
    await expect.poll(tip, { timeout: 3000 }).toBe('Go tip');
    tooltip = null;
    await expect.poll(tip, { timeout: 2500 }).toBeNull();
  } finally {
    clearInterval(ticker);
  }
});

test('a press on one table cell leaves the other cells their tips', async ({ page }) => {
  const { wire, tip } = await openStill(page);
  wire.receive({ type: 'render', page: 'tips', generation: 2, bindings: { notes: ['selection_change'] },
    tree: { type: 'page', cid: 'root', props: { title: 'Tips' }, children: [
      { type: 'table', cid: 'notes', props: { headers: true, selection: 'single',
        columns: [{ key: 'name', label: 'Name', width: 120, resizable: true }, { key: 'note', label: 'Note', width: 160, resizable: true }],
        rows: [{ key: 'a', cells: { name: 'Alpha', note: 'First note' } }, { key: 'b', cells: { name: 'Beta', note: 'Second note' } }] } }
    ] } });
  const cell = text => page.evaluate(text => {
    const rect = [...document.querySelectorAll('td')].find(td => td.textContent === text).getBoundingClientRect();
    return [rect.x + rect.width / 2, rect.y + rect.height / 2];
  }, text);
  await expect(page.locator('td', { hasText: 'Second note' })).toBeVisible();
  await page.mouse.move(...await cell('Alpha'));
  await expect.poll(tip, { timeout: 3000 }).toBe('Alpha');
  await page.mouse.click(...await cell('Alpha'));
  expect(await tip()).toBeNull();
  // The pressed cell stays quiet; another cell is another thing.
  await page.mouse.move(...await cell('Second note'));
  await expect.poll(tip, { timeout: 3000 }).toBe('Second note');
  await page.mouse.move(...await cell('Alpha'));
  await expect.poll(tip, { timeout: 3000 }).toBe('Alpha');
});
