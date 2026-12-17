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
const bareUnderPointer = (page, root = 'root') => page.evaluate(cid => {
  document.querySelector(`[data-cid="${cid}"]`).style.pointerEvents = 'none';
}, root);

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

// Unkeyed parts take positional IDs, so a line added above two scrolling parts
// hands the first part's old ID to the second. The passed-on notch must follow
// the part the user wheeled over, not the ID.
const P = 'page:board';
const timers = cid => ({ type: 'group', cid, props: { label: 'Timers' }, children: [
  { type: 'text', cid: `${cid}/text:0`, props: { content: 'Spell 1 (5:00)' } }] });
const players = (cid, label = 'Players') => ({ type: 'group', cid, props: { label }, children: [
  { type: 'text', cid: `${cid}/text:0`, props: { content: 'Arlen' } }] });
const positional = (generation, children) => ({ type: 'render', page: 'board', generation,
  bindings: Object.fromEntries(children.filter(child => child.type === 'group').map(child => [child.cid, ['scroll']])),
  tree: { type: 'page', cid: P, props: { title: `Render ${generation}` }, children } });

/** Opens a board with Timers and Players and wheels once over Players. */
async function wheelOverPlayers(page) {
  const wire = await openRenderer(page);
  wire.receive({ type: 'hello', pages: [{ address: 'board' }] });
  await expect.poll(() => wire.sent.some(message => message.type === 'attach' && message.page === 'board')).toBe(true);
  wire.receive(positional(1, [timers(`${P}/group:0`), players(`${P}/group:1`)]));
  const part = page.locator(`[data-cid="${P}/group:1"]`);
  await expect(part).toBeVisible();
  const box = await part.boundingBox();
  await page.mouse.move(box.x + box.width / 2, box.y + box.height / 2);
  await page.mouse.wheel(0, 100);
  await expect.poll(() => scrolls(wire.sent).length).toBe(1);
  expect(scrolls(wire.sent)[0].cid).toBe(`${P}/group:1`);
  return wire;
}

test('the passed-on notch follows the part, not an ID another part took', async ({ page }) => {
  const { sent, receive } = await wheelOverPlayers(page);
  receive(positional(2, [{ type: 'text', cid: `${P}/text:0`, props: { content: 'Stunned' } },
    timers(`${P}/group:1`), players(`${P}/group:2`)]));
  await expect(page.locator('h1')).toHaveText('Render 2');
  await bareUnderPointer(page, P);
  await page.mouse.wheel(0, 100);

  await expect.poll(() => scrolls(sent).length).toBe(2);
  expect(scrolls(sent)[1]).toMatchObject({ cid: `${P}/group:2`, generation: 2 });
});

test('the passed-on notch is dropped when the part cannot be told apart in the newer render', async ({ page }) => {
  const { sent, receive } = await wheelOverPlayers(page);
  // Players relabelled in place: same position, not the part the user wheeled over.
  receive(positional(2, [timers(`${P}/group:0`), players(`${P}/group:1`, 'Group')]));
  await expect(page.locator('h1')).toHaveText('Render 2');
  await bareUnderPointer(page, P);
  await page.mouse.wheel(0, 100);
  await frames(page);
  await frames(page);
  expect(scrolls(sent)).toHaveLength(1);
});

test('a wheel over a part that does not take the scroll event arms nothing', async ({ page }) => {
  const wire = await openRenderer(page);
  wire.receive({ type: 'hello', pages: [{ address: 'board' }] });
  await expect.poll(() => wire.sent.some(message => message.type === 'attach' && message.page === 'board')).toBe(true);
  const plain = render(1);
  plain.bindings = {};
  wire.receive(plain);
  const part = page.locator('[data-cid="timers"]');
  await expect(part).toBeVisible();
  const box = await part.boundingBox();
  await page.mouse.move(box.x + box.width / 2, box.y + box.height / 2);
  await page.mouse.wheel(0, 100);
  await bareUnderPointer(page);
  await page.evaluate(() => {
    // The notch as the browser sent it, read once every listener has run.
    window.bareWheels = [];
    window.addEventListener('wheel', event => { if (event.isTrusted) window.bareWheels.push(event); }, { capture: true });
  });
  await page.mouse.wheel(0, 100);
  await expect.poll(() => page.evaluate(() => window.bareWheels.length)).toBe(1);
  await frames(page);
  expect(await page.evaluate(() => window.bareWheels.map(event => event.defaultPrevented))).toEqual([false]);
  await frames(page);
  expect(scrolls(wire.sent)).toHaveLength(0);
});

// A list inside the part scrolls by itself and keeps the notch from it, as the
// gliding lists do: the part took nothing, so nothing is passed on to it.
test('a notch an inner list took does not arm the part around it', async ({ page }) => {
  const { sent } = await openBoard(page);
  await page.evaluate(() => {
    document.querySelector('[data-cid="line"]').addEventListener('wheel', event => { event.preventDefault(); event.stopPropagation(); }, { passive: false });
  });
  const line = await page.locator('[data-cid="line"]').boundingBox();
  await page.mouse.move(line.x + 5, line.y + line.height / 2);
  await page.mouse.wheel(0, 100);
  await bareUnderPointer(page);
  await page.mouse.wheel(0, 100);
  await frames(page);
  await frames(page);
  expect(scrolls(sent)).toHaveLength(0);
});

// Where the page fills its window the pointer is never off it: the notch finds
// the page element itself, with no part under it.
test('the page element with no part under the pointer counts as bare page', async ({ page }) => {
  const { sent, at } = await openBoard(page);
  await page.mouse.wheel(0, 100);
  await page.evaluate(() => { document.querySelector('[data-cid="timers"]').style.pointerEvents = 'none'; });
  expect(await page.evaluate(({ x, y }) => document.elementFromPoint(x, y)?.closest('[data-cid]')?.dataset.cid, at)).toBe('root');
  await page.mouse.wheel(0, 100);
  await expect.poll(() => scrolls(sent).length).toBe(2);
  expect(scrolls(sent)[1].cid).toBe('timers');
});
