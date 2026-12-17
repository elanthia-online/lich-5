const { test, expect } = require('@playwright/test');
const { openRenderer } = require('./webui_engine_fixture.cjs');

// A WebUI page is an application: the browser's own context menu (Back,
// Reload, Print) is cancelled, except in text entry fields and over selected
// text. Headless engines draw no native menu, so each check reads whether the
// contextmenu event was cancelled once dispatch finished.
const color = { r: 40, g: 40, b: 50, a: 1 };
const tree = { type: 'page', cid: 'root', props: { title: 'Menus' }, children: [
  { type: 'stack', cid: 'stack', props: {}, children: [
    { type: 'text', cid: 'plain', props: { content: 'Plain words to right-click and to select' } },
    { type: 'text_input', cid: 'field', props: { label: 'Field', value: 'typed text' } },
    { type: 'button', cid: 'press', props: { label: 'A button' } },
    { type: 'markdown', cid: 'docs', props: { content: '[The wiki page](https://example.com/wiki)' } },
    { type: 'group', cid: 'cm', props: { menu: 'context', key: 'cm' }, children: [
      { type: 'button', cid: 'item', props: { label: 'Menu item' } }
    ] },
    { type: 'group', cid: 'owner', props: { context_menu: 'cm', padding: 8 }, children: [
      { type: 'text', cid: 'inside', props: { content: 'Inside a group with its own menu' } }
    ] },
    { type: 'composite', cid: 'board', props: { width: 300, height: 40, scale: 1, layers: [
      { kind: 'rectangle', mode: 'fill', x: 0, y: 0, w: 300, h: 40, color }
    ] } }
  ] }
] };

async function openMenus(page) {
  await page.setViewportSize({ width: 600, height: 400 });
  const wire = await openRenderer(page);
  wire.receive({ type: 'hello', pages: [{ address: 'menus' }] });
  await expect.poll(() => wire.sent.some(message => message.type === 'attach' && message.page === 'menus')).toBe(true);
  wire.receive({ type: 'render', page: 'menus', generation: 1, bindings: {}, tree });
  await expect(page.locator('[data-cid="board"]')).toBeVisible();
  await page.evaluate(() => {
    window.contextMenus = [];
    window.addEventListener('contextmenu', event => {
      setTimeout(() => window.contextMenus.push(event.defaultPrevented), 0);
    }, true);
  });
  const point = selector => page.evaluate(selector => {
    const rect = document.querySelector(selector).getBoundingClientRect();
    return [rect.x + Math.min(20, rect.width / 2), rect.y + rect.height / 2];
  }, selector);
  // True when the browser's menu would open, false when the event was cancelled.
  const browserMenu = async ([x, y]) => {
    await page.evaluate(() => { window.contextMenus = []; });
    await page.mouse.click(x, y, { button: 'right' });
    await expect.poll(() => page.evaluate(() => window.contextMenus.length)).toBe(1);
    const [cancelled] = await page.evaluate(() => window.contextMenus);
    await page.keyboard.press('Escape');
    return !cancelled;
  };
  const selectPlain = () => page.evaluate(() => {
    const range = document.createRange();
    range.selectNodeContents(document.querySelector('[data-cid="plain"]'));
    getSelection().removeAllRanges();
    getSelection().addRange(range);
  });
  return { point, browserMenu, selectPlain };
}

test('plain text, empty space and drawn parts have no browser context menu', async ({ page }) => {
  const { point, browserMenu } = await openMenus(page);
  expect(await browserMenu(await point('[data-cid="plain"]'))).toBe(false);
  expect(await browserMenu([560, 380])).toBe(false);
  expect(await browserMenu(await point('[data-cid="board"]'))).toBe(false);
});

test('a text entry field keeps the browser context menu', async ({ page }) => {
  const { point, browserMenu } = await openMenus(page);
  expect(await browserMenu(await point('[data-cid="field"] input'))).toBe(true);
});

test('selected text keeps the browser context menu, but only over the selection', async ({ page }) => {
  const { point, browserMenu, selectPlain } = await openMenus(page);
  await selectPlain();
  expect(await browserMenu(await point('[data-cid="plain"]'))).toBe(true);
  // A right-click on empty space drops the selection first, so that proves
  // nothing. A button keeps it: the selection is still there, elsewhere.
  await selectPlain();
  expect(await browserMenu(await point('[data-cid="press"]'))).toBe(false);
  expect(await page.evaluate(() => getSelection().toString())).toContain('Plain words');
});

test('a link keeps the browser context menu', async ({ page }) => {
  const { point, browserMenu } = await openMenus(page);
  expect(await browserMenu(await point('[data-cid="docs"] a[href]'))).toBe(true);
});

test("a page-defined context menu still opens on right-click", async ({ page }) => {
  const { point, browserMenu } = await openMenus(page);
  const menu = page.locator('.webui-context-menu');
  await expect(menu).toBeHidden();
  expect(await browserMenu(await point('[data-cid="inside"]'))).toBe(false);
  await page.mouse.click(...await point('[data-cid="inside"]'), { button: 'right' });
  await expect(menu).toBeVisible();
});
