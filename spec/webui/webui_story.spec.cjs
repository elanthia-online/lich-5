const { test, expect } = require('@playwright/test');
const { openRenderer } = require('./webui_engine_fixture.cjs');

// Story windows in a real engine: layout, scrolling and selection survive the
// page replacement every render makes, which jsdom cannot show.
const lines = (from, count) => Array.from({ length: count }, (_, index) => `story line ${from + index}`);
const render = (generation, props) => ({ type: 'render', page: 'story', generation,
  bindings: { feed: ['link'] },
  tree: { type: 'page', cid: 'root', props: { title: `Render ${generation}` }, children: [
    { type: 'story', cid: 'feed', props: { width: 480, height: 240, serial: 0, epoch: 'run-1', max_lines: 2000,
      split: true, split_at: 0.6, live_lines: 120, font_size: 14, ...props } }
  ] } });

async function openStory(page, props) {
  const wire = await openRenderer(page);
  wire.receive({ type: 'hello', pages: [{ address: 'story' }] });
  await expect.poll(() => wire.sent.some(message => message.type === 'attach' && message.page === 'story')).toBe(true);
  wire.receive(render(1, props));
  const last = props.lines.at(-1);
  const text = typeof last === 'string' ? last : last.segments.map(segment => segment.text ?? segment).join('');
  await expect(page.locator('.webui-story-main .webui-story-line').last()).toHaveText(text);
  return wire;
}

async function redraw(page, wire, generation, props) {
  wire.receive(render(generation, props));
  await expect(page.locator('h1')).toHaveText(`Render ${generation}`);
}

const metrics = page => page.locator('.webui-story-main').evaluate(main => ({
  top: main.scrollTop, max: main.scrollHeight - main.clientHeight,
  live: !main.parentElement.querySelector('.webui-story-live').hidden,
  count: main.parentElement.querySelector('.webui-story-jump').dataset.count || ''
}));

test('a story follows the newest line, splits when scrolled back and keeps its place through renders', async ({ page }) => {
  const wire = await openStory(page, { lines: lines(0, 200) });
  const start = await metrics(page);
  expect(start.max).toBeGreaterThan(0);
  expect(start.max - start.top).toBeLessThanOrEqual(4);
  const root = await page.locator('.webui-story').elementHandle();

  await page.locator('.webui-story-main').hover();
  for (let notch = 0; notch < 5; notch += 1) await page.mouse.wheel(0, -100);
  await expect.poll(async () => (await metrics(page)).live).toBe(true);
  await page.waitForTimeout(400); // the glide settles
  const back = await metrics(page);
  expect(back.top).toBeLessThan(back.max - 100);

  await redraw(page, wire, 2, { lines: lines(200, 5), serial: 200 });
  expect(await root.evaluate(element => element.isConnected)).toBe(true);
  const after = await metrics(page);
  expect(Math.abs(after.top - back.top)).toBeLessThanOrEqual(1);
  expect(after.live).toBe(true);
  expect(after.count).toBe('5');
  await expect(page.locator('.webui-story-live .webui-story-line').last()).toHaveText('story line 204');

  await page.locator('.webui-story-jump').click();
  await expect.poll(async () => (await metrics(page)).live).toBe(false);
  const live = await metrics(page);
  expect(live.max - live.top).toBeLessThanOrEqual(4);
});

test('a selection in the story survives a render', async ({ page }) => {
  const wire = await openStory(page, { lines: lines(0, 5) });
  await page.locator('.webui-story-text').nth(2).evaluate(text => {
    const range = document.createRange();
    range.selectNodeContents(text);
    getSelection().removeAllRanges();
    getSelection().addRange(range);
  });
  await redraw(page, wire, 2, { lines: lines(5, 1), serial: 5 });
  expect(await page.evaluate(() => String(getSelection()))).toBe('story line 2');
});

test('a link click reaches the owner and sends nothing else', async ({ page }) => {
  const wire = await openStory(page, { lines: [{ segments: ['Obvious exits: ', { text: 'north', link: { command: 'go north' } }] }] });
  await page.locator('.webui-story-main .webui-story-link').click();
  await expect.poll(() => wire.sent.filter(message => message.type === 'event').map(message => [message.event, message.payload.command]))
    .toEqual([['link', 'go north']]);
});

test('a scrolled-back view stays on its lines while the oldest are trimmed one by one', async ({ page }) => {
  const props = (from, count) => ({ lines: lines(from, count), serial: from, max_lines: 180 });
  const wire = await openStory(page, props(0, 180));
  await page.locator('.webui-story-main').hover();
  for (let index = 0; index < 8; index += 1) await page.mouse.wheel(0, -100);
  await page.waitForTimeout(500);
  const topLine = () => page.locator('.webui-story-main').evaluate(main => {
    const top = main.getBoundingClientRect().top;
    const row = [...main.querySelectorAll('.webui-story-line')].find(line => line.getBoundingClientRect().bottom > top + 1);
    return [row.textContent, Math.round(row.getBoundingClientRect().top - top)];
  });
  const [text, offset] = await topLine();
  for (let index = 0; index < 60; index += 1) await redraw(page, wire, index + 2, props(180 + index, 1));
  const [after, moved] = await topLine();
  expect(after).toBe(text);
  expect(Math.abs(moved - offset)).toBeLessThanOrEqual(2);
  expect(await page.locator('.webui-story-main .webui-story-line').count()).toBe(180);
});
