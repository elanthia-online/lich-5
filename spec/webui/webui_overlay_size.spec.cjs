const { test, expect } = require('@playwright/test');
const { openRenderer } = require('./webui_engine_fixture.cjs');

// Every render replaces the page, and a positioned overlay gets its size from a
// measure on a later frame. A clipping overlay that started each render at
// 0 x 0 hid its children for a frame; a browser hit-testing the resting pointer
// then took the hover off the button under it, so the button blinked.
const tree = generation => ({ type: 'page', cid: 'root', props: { title: `Render ${generation}` }, children: [
  { type: 'overlay', cid: 'placed', props: { positioned: true, clip_children: true }, children: [
    { type: 'button', cid: 'up', placement: { x: 20, y: 10 }, props: { label: 'Up' } }
  ] }
] });

test('a clipping positioned overlay keeps its children hit-testable in the first frame of every render', async ({ page }) => {
  const wire = await openRenderer(page);
  wire.receive({ type: 'hello', pages: [{ address: 'board' }] });
  await expect.poll(() => wire.sent.some(message => message.type === 'attach' && message.page === 'board')).toBe(true);
  wire.receive({ type: 'render', page: 'board', generation: 1, tree: tree(1) });
  // A size is remembered once measured; until then there is nothing to seed.
  await expect.poll(() => page.locator('[data-cid="placed"]').evaluate(overlay => overlay.style.minHeight)).not.toBe('');

  // Samples once per animation frame, before the measure the render queued, at
  // the centre the button had once measured. Records whether the overlay is new
  // since the last frame, so the first frame of each render is known.
  await page.evaluate(() => {
    const rect = document.querySelector('[data-cid="up"]').getBoundingClientRect();
    const x = rect.left + rect.width / 2, y = rect.top + rect.height / 2;
    const samples = window.overlaySamples = [];
    let previous = document.querySelector('[data-cid="placed"]');
    window.overlaySampling = true;
    const sample = () => {
      const overlay = document.querySelector('[data-cid="placed"]');
      const hit = document.elementFromPoint(x, y)?.closest('[data-cid="up"]');
      samples.push({ fresh: overlay !== previous, hit: Boolean(hit) });
      previous = overlay;
      if (window.overlaySampling) window.requestAnimationFrame(sample);
    };
    window.requestAnimationFrame(sample);
  });

  const renders = 12;
  for (let generation = 2; generation < renders + 2; generation += 1) {
    wire.receive({ type: 'render', page: 'board', generation, tree: tree(generation) });
    await expect(page.locator('h1')).toHaveText(`Render ${generation}`);
    // Let a few frames pass so each render gets its own first frame.
    await page.evaluate(() => new Promise(resolve => setTimeout(resolve, 60)));
  }
  const samples = await page.evaluate(() => { window.overlaySampling = false; return window.overlaySamples; });

  const fresh = samples.filter(sample => sample.fresh);
  expect(fresh.length).toBe(renders);
  expect(fresh.filter(sample => !sample.hit)).toEqual([]);
  expect(samples.filter(sample => !sample.hit)).toEqual([]);
});

// The remembered size only bridges the first frame. A child sized against the
// overlay (the stock log has min-height: 100%) must not read the remembered
// size back as its own, or the overlay could never shrink again.
test('a positioned overlay still shrinks when a child is sized as a percentage of it', async ({ page }) => {
  const layers = withButton => ({ type: 'page', cid: 'root', props: { title: withButton ? 'Tall' : 'Short' }, children: [
    { type: 'overlay', cid: 'placed', props: { positioned: true }, children: [
      { type: 'log', cid: 'feed', placement: { x: 0, y: 0 }, props: { lines: ['one line'], max_lines: 50 } },
      ...(withButton ? [{ type: 'button', cid: 'low', placement: { x: 0, y: 200 }, props: { label: 'Low' } }] : [])
    ] }
  ] });
  const wire = await openRenderer(page);
  wire.receive({ type: 'hello', pages: [{ address: 'board' }] });
  await expect.poll(() => wire.sent.some(message => message.type === 'attach' && message.page === 'board')).toBe(true);
  const height = () => page.locator('[data-cid="placed"]').evaluate(overlay => parseFloat(overlay.style.minHeight) || 0);

  wire.receive({ type: 'render', page: 'board', generation: 1, tree: layers(true) });
  await expect.poll(height).toBeGreaterThan(200);
  for (let generation = 2; generation < 5; generation += 1) {
    wire.receive({ type: 'render', page: 'board', generation, tree: layers(false) });
    await expect(page.locator('h1')).toHaveText('Short');
    await page.evaluate(() => new Promise(resolve => setTimeout(resolve, 60)));
  }
  await expect.poll(height).toBeLessThan(100);
});

// Dropping the remembered size for the measure shrinks whatever scrolls around
// the overlay, and the browser then moves it to its top. Both the user's place in
// a scroll box and the window's own must survive the measure.
test('what scrolls around a clipping positioned overlay keeps its place through renders', async ({ page }) => {
  const layers = generation => ({ type: 'page', cid: 'root', props: { title: `Render ${generation}` }, children: [
    { type: 'scroll', cid: 'box', props: { height: 100, width: 100 }, children: [
      { type: 'overlay', cid: 'placed', props: { positioned: true, clip_children: true }, children: [
        { type: 'button', cid: 'far', placement: { x: 400, y: 600 }, props: { label: 'Far' } }
      ] }
    ] },
    { type: 'overlay', cid: 'tall', props: { positioned: true, clip_children: true }, children: [
      { type: 'button', cid: 'deep', placement: { x: 0, y: 3000 }, props: { label: 'Deep' } }
    ] }
  ] });
  const wire = await openRenderer(page);
  wire.receive({ type: 'hello', pages: [{ address: 'board' }] });
  await expect.poll(() => wire.sent.some(message => message.type === 'attach' && message.page === 'board')).toBe(true);
  const place = () => page.locator('.webui-scroll').evaluate(box => [box.scrollTop, box.scrollLeft, window.scrollY]);
  const frames = () => page.evaluate(() => new Promise(resolve => setTimeout(resolve, 60)));

  wire.receive({ type: 'render', page: 'board', generation: 1, tree: layers(1) });
  await expect.poll(() => page.locator('[data-cid="placed"]').evaluate(overlay => parseFloat(overlay.style.minHeight) || 0)).toBeGreaterThan(600);
  await page.locator('.webui-scroll').evaluate(box => { box.scrollTop = 200; box.scrollLeft = 150; window.scrollTo(0, 900); });
  // The page learns the box's place from its scroll event, a frame later.
  await frames();
  expect(await place()).toEqual([200, 150, 900]);
  for (let generation = 2; generation < 5; generation += 1) {
    wire.receive({ type: 'render', page: 'board', generation, tree: layers(generation) });
    await expect(page.locator('h1')).toHaveText(`Render ${generation}`);
    await frames();
    expect(await place()).toEqual([200, 150, 900]);
  }
});
