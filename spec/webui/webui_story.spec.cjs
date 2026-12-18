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

test('find brings a match in a middle chunk into view, not a row at the same place in the first chunk', async ({ page }) => {
  await openStory(page, { lines: lines(0, 200) });
  await page.locator('.webui-story-main').click();
  await page.keyboard.press('Control+f');
  const find = page.locator('.webui-story-find input');
  await expect(find).toBeFocused();
  // Line 120 sits in the third chunk of fifty lines.
  await find.fill('story line 120');
  const inView = text => page.evaluate(text => {
    const main = document.querySelector('.webui-story-main');
    const row = [...main.querySelectorAll('.webui-story-line')].find(line => line.textContent === text);
    const pane = main.getBoundingClientRect(), box = row.getBoundingClientRect();
    return box.top >= pane.top - 1 && box.bottom <= pane.bottom + 1;
  }, text);
  await expect.poll(() => inView('story line 120')).toBe(true);
  // It stays there once the glide and the chunks above have settled.
  await page.waitForTimeout(600);
  expect(await inView('story line 120')).toBe(true);
  // Enter steps to the older match and Shift+Enter back to the newer one. "line 12"
  // is in line 12 (first chunk) and in lines 120 to 129 (third chunk), newest first.
  const count = page.locator('.webui-story-find-count');
  await find.fill('line 12');
  await expect(count).toHaveText('11/11');
  await expect.poll(() => inView('story line 129')).toBe(true);
  for (let step = 0; step < 9; step += 1) await find.press('Enter');
  await expect(count).toHaveText('2/11');
  await expect.poll(() => inView('story line 120')).toBe(true);
  // The next step crosses from the third chunk to the first.
  await find.press('Enter');
  await expect(count).toHaveText('1/11');
  await expect.poll(() => inView('story line 12')).toBe(true);
  await page.waitForTimeout(600);
  expect(await inView('story line 12')).toBe(true);
  await find.press('Shift+Enter');
  await expect(count).toHaveText('2/11');
  await expect.poll(() => inView('story line 120')).toBe(true);
  await page.waitForTimeout(600);
  expect(await inView('story line 120')).toBe(true);
});

const typingPage = (generation, extra) => ({ type: 'render', page: 'story', generation,
  bindings: { cmd: ['change'], tick: ['change'] }, facilities: { focus: 'cmd', focus_revision: 1 },
  tree: { type: 'page', cid: 'root', props: { title: `Render ${generation}` }, children: [
    { type: 'story', cid: 'feed', props: { width: 480, height: 160, serial: 0, epoch: 'run-1', lines: lines(0, 30), forward_typing: true } },
    { type: 'checkbox', cid: 'tick', props: { label: 'A checkbox', checked: false } },
    { type: 'expander', cid: 'more', props: { label: 'More', expanded: false }, children: [
      { type: 'text', cid: 'inside', props: { content: 'Inside the expander' } }
    ] },
    { type: 'text_input', cid: 'cmd', props: { label: 'Command', value: '' } },
    ...(extra || [])
  ] } });

async function openTyping(page, extra) {
  const wire = await openRenderer(page);
  wire.receive({ type: 'hello', pages: [{ address: 'story' }] });
  await expect.poll(() => wire.sent.some(message => message.type === 'attach' && message.page === 'story')).toBe(true);
  wire.receive(typingPage(1, extra));
  await expect(page.locator('.webui-story-main .webui-story-line').last()).toHaveText('story line 29');
  return wire;
}

test('with forward_typing, Space still toggles a focused checkbox and expander, and a letter goes to the command line', async ({ page }) => {
  await openTyping(page);
  const tick = page.locator('[data-cid="tick"] input[type="checkbox"]');
  await tick.focus();
  await page.keyboard.press('Space');
  await expect(tick).toBeChecked();
  await expect(tick).toBeFocused();
  const summary = page.locator('[data-cid="more"] summary');
  await summary.focus();
  await page.keyboard.press('Space');
  await expect(page.locator('[data-cid="more"] details, details[data-cid="more"]')).toHaveAttribute('open', '');
  await expect(summary).toBeFocused();
  // A letter typed on the checkbox still goes to the command line.
  await tick.focus();
  await page.keyboard.press('x');
  const cmd = page.locator('[data-cid="cmd"] input, input[data-cid="cmd"]');
  await expect(cmd).toBeFocused();
  await expect(cmd).toHaveValue('x');
});

test('Ctrl+F behind an open dialog is left to the browser, and opens no find bar', async ({ page }) => {
  await openTyping(page, [
    { type: 'dialog', cid: 'ask', props: { title: 'Asking', buttons: [] }, children: [
      { type: 'text', cid: 'question', props: { content: 'A question' } }
    ] }
  ]);
  await expect(page.locator('dialog[open]')).toBeVisible();
  await page.evaluate(() => {
    window.findKeys = [];
    window.addEventListener('keydown', event => {
      if (event.key.toLowerCase() === 'f') setTimeout(() => window.findKeys.push(event.defaultPrevented), 0);
    }, true);
  });
  await page.keyboard.press('Control+f');
  await expect.poll(() => page.evaluate(() => window.findKeys)).toEqual([false]);
  await expect(page.locator('.webui-story-find')).toBeHidden();
});
