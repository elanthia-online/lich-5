const { test, expect } = require('@playwright/test');
const { openRenderer } = require('./webui_engine_fixture.cjs');

// Just after a render, placed parts are laid out a frame late, so a wheel
// notch in that frame can land on bare page (no component under the pointer).
// Such a notch, at the previous notch's place within 300 ms, goes to the part
// that took that notch. Bare page is simulated here by letting the pointer
// fall through the page while the part stays where it was.
const render = generation => ({ type: 'render', page: 'board', generation,
  bindings: { timers: ['scroll'] },
  tree: { type: 'page', cid: 'root', props: { title: `Render ${generation}` }, children: [
    { type: 'group', cid: 'timers', props: { label: 'Timers' }, children: [
      { type: 'text', cid: 'line', props: { content: 'Spell 1 (5:00)' } }
    ] }
  ] } });

/** Opens the board and puts the pointer over its scrolling part. */
async function openBoard(page) {
  const wire = await openRenderer(page);
  wire.receive({ type: 'hello', pages: [{ address: 'board' }] });
  await expect.poll(() => wire.sent.some(message => message.type === 'attach' && message.page === 'board')).toBe(true);
  wire.receive(render(1));
  const part = page.locator('[data-cid="timers"]');
  await expect(part).toBeVisible();
  const box = await part.boundingBox();
  const at = { x: box.x + box.width / 2, y: box.y + box.height / 2 };
  await page.mouse.move(at.x, at.y);
  return { ...wire, at };
}

const scrolls = sent => sent.filter(message => message.type === 'event' && message.event === 'scroll');

/** The page stops taking the pointer, as in the frame before its parts are laid out. */
const bareUnderPointer = page => page.evaluate(() => {
  document.querySelector('[data-cid="root"]').style.pointerEvents = 'none';
});

/** Lets two frames pass so any passed-on notch and its wheel batch are sent. */
const frames = page => page.evaluate(() => new Promise(resolve => requestAnimationFrame(() => requestAnimationFrame(resolve))));

test('a notch that lands on bare page right after another goes to the part that took it', async ({ page }) => {
  const { sent, at } = await openBoard(page);
  await page.mouse.wheel(0, 100);
  await bareUnderPointer(page);
  expect(await page.evaluate(({ x, y }) => document.elementFromPoint(x, y)?.closest('[data-cid]') ?? null, at)).toBeNull();
  await page.mouse.wheel(0, 100);

  await expect.poll(() => scrolls(sent).length).toBe(2);
  const [first, second] = scrolls(sent);
  expect(second.cid).toBe('timers');
  expect(second.payload.delta_y).toBe(first.payload.delta_y);
  expect(first.payload.delta_y).toBeGreaterThan(0);
});

test('the passed-on notch finds the part in the newer render that replaced it', async ({ page }) => {
  const { sent, receive } = await openBoard(page);
  await page.mouse.wheel(0, 100);
  const before = await page.locator('[data-cid="timers"]').elementHandle();
  receive(render(2));
  await expect(page.locator('h1')).toHaveText('Render 2');
  expect(await before.evaluate(element => element.isConnected)).toBe(false);
  await bareUnderPointer(page);
  await page.mouse.wheel(0, 100);

  await expect.poll(() => scrolls(sent).length).toBe(2);
  expect(scrolls(sent)[1]).toMatchObject({ cid: 'timers', generation: 2 });
});

test('a wheel on bare page is left alone when the pointer has moved', async ({ page }) => {
  const { sent, at } = await openBoard(page);
  await page.mouse.wheel(0, 100);
  await bareUnderPointer(page);
  await page.mouse.move(at.x + 20, at.y);
  await page.mouse.wheel(0, 100);
  await frames(page);
  await expect.poll(() => scrolls(sent).length).toBe(1);
  await frames(page);
  expect(scrolls(sent)).toHaveLength(1);
});

test('a wheel on bare page is left alone once the previous notch is more than 300 ms old', async ({ page }) => {
  const { sent } = await openBoard(page);
  await page.mouse.wheel(0, 100);
  await bareUnderPointer(page);
  await expect.poll(() => scrolls(sent).length).toBe(1);
  await page.waitForTimeout(400);
  await page.mouse.wheel(0, 100);
  await frames(page);
  await frames(page);
  expect(scrolls(sent)).toHaveLength(1);
});
