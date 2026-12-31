const { test, expect } = require('@playwright/test');
const { openRenderer } = require('./webui_engine_fixture.cjs');

// A sweep layer animates by the browser clock through the registered
// --lich-sweep property: it falls every frame with no render, and a redraw of
// the same layer resumes where the clock is instead of restarting the sector.
const render = (generation, start, end) => ({ type: 'render', page: 'gauge', generation,
  tree: { type: 'page', cid: 'root', props: { title: `Render ${generation}` }, children: [
    { type: 'composite', cid: 'ring', props: { width: 40, height: 40, layers: [
      { kind: 'image', src: '/files/ring.png', x: 0, y: 0, w: 40, h: 40, sweep: { start, end } }
    ] } }
  ] } });

/**
 * Samples the sweep value on `count` animation frames, with the time each frame
 * shows. Counted in frames, not milliseconds: a busy CI machine may take seconds
 * to draw the first one.
 */
function sample(page, count) {
  return page.evaluate(frames => new Promise(done => {
    const out = [];
    const step = () => {
      const sweep = document.querySelector('.composite-sweep');
      out.push({ now: performance.timeOrigin + document.timeline.currentTime, value: Number(getComputedStyle(sweep).getPropertyValue('--lich-sweep')) });
      if (out.length < frames) requestAnimationFrame(step); else done(out);
    };
    requestAnimationFrame(step);
  }), count);
}

test('a sweep layer empties by the clock and keeps its place across a redraw', async ({ page }) => {
  const wire = await openRenderer(page);
  wire.receive({ type: 'hello', pages: [{ address: 'gauge' }] });
  await expect.poll(() => wire.sent.some(message => message.type === 'attach' && message.page === 'gauge')).toBe(true);
  const start = await page.evaluate(() => Date.now());
  const span = 20_000;
  const end = start + span;
  wire.receive(render(1, start, end));
  await expect(page.locator('h1')).toHaveText('Render 1');
  const before = await sample(page, 20);
  wire.receive(render(2, start, end));
  await expect(page.locator('h1')).toHaveText('Render 2');
  const after = await sample(page, 20);
  const samples = [...before, ...after];

  const backward = samples.slice(1).filter((entry, index) => entry.value > samples[index].value + 1e-6);
  expect(backward).toEqual([]);
  expect(samples.at(-1).value).toBeLessThan(samples[0].value);
  // The value tracks 1 - elapsed / span, to within 200 ms.
  for (const { now, value } of samples) {
    expect(Math.abs(value - Math.max(0, 1 - (now - start) / span))).toBeLessThan(200 / span);
  }
});
