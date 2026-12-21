const { test, expect } = require('@playwright/test');
const { openRenderer } = require('./webui_engine_fixture.cjs');

// A WebUI page is an application: the browser's own context menu (Back,
// Reload, Print) is cancelled, except in fields that take typed text, on
// links and over selected text. Headless engines draw no native menu, so each check reads whether the
// contextmenu event was cancelled once dispatch finished.
const color = { r: 40, g: 40, b: 50, a: 1 };
const tree = { type: 'page', cid: 'root', props: { title: 'Menus' }, children: [
  { type: 'stack', cid: 'stack', props: {}, children: [
    { type: 'text', cid: 'plain', props: { content: 'Plain words to right-click and to select' } },
    { type: 'text_input', cid: 'field', props: { label: 'Field', value: 'typed text' } },
    { type: 'button', cid: 'press', props: { label: 'A button' } },
    { type: 'checkbox', cid: 'tick', props: { label: 'A checkbox', checked: false } },
    { type: 'select', cid: 'pick', props: { label: 'A chooser', options: [{ value: 'a', label: 'First' }, { value: 'b', label: 'Second' }], value: 'a' } },
    { type: 'slider', cid: 'slide', props: { label: 'A slider', value: 5, min: 0, max: 10, step: 1 } },
    { type: 'number_input', cid: 'amount', props: { label: 'Amount', value: 5, min: 0, max: 50, step: 1 } },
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
  await page.setViewportSize({ width: 600, height: 800 });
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
  expect(await browserMenu([560, 780])).toBe(false);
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
  // Empty space is an ancestor of the selected text, not the selection: the
  // browser drops the selection on that press, and its page menu would open.
  await selectPlain();
  expect(await browserMenu([560, 780])).toBe(false);
  // A button leaves the selection where it is, elsewhere.
  await selectPlain();
  expect(await browserMenu(await point('[data-cid="press"]'))).toBe(false);
  expect(await page.evaluate(() => getSelection().toString())).toContain('Plain words');
});

test('a number box keeps the browser context menu; a checkbox, a chooser and a slider do not', async ({ page }) => {
  const { point, browserMenu } = await openMenus(page);
  expect(await browserMenu(await point('[data-cid="amount"] input'))).toBe(true);
  expect(await browserMenu(await point('input[type="checkbox"]'))).toBe(false);
  expect(await browserMenu(await point('[data-cid="pick"] select, [data-cid="pick"] button'))).toBe(false);
  expect(await browserMenu(await point('input[type="range"]'))).toBe(false);
});

test('a right-click that selects the word under it, as macOS does, still has no browser menu', async ({ page }) => {
  const { point, browserMenu, selectPlain } = await openMenus(page);
  // macOS selects the word under a secondary click before contextmenu fires.
  // Stand in for it: select the pressed element's text once the press has
  // been seen, unless the press landed on text that was already selected.
  await page.evaluate(() => {
    window.addEventListener('mousedown', event => {
      if (event.button !== 2) return;
      const selection = getSelection();
      if (!selection.isCollapsed && selection.containsNode(event.target, true)) return;
      const range = document.createRange();
      range.selectNodeContents(event.target);
      selection.removeAllRanges();
      selection.addRange(range);
    });
  });
  expect(await browserMenu(await point('[data-cid="plain"]'))).toBe(false);
  expect(await page.evaluate(() => getSelection().toString())).toContain('Plain words');
  await page.evaluate(() => getSelection().removeAllRanges());
  expect(await browserMenu(await point('[data-cid="press"]'))).toBe(false);
  // Text selected before the press still keeps its menu.
  await selectPlain();
  expect(await browserMenu(await point('[data-cid="plain"]'))).toBe(true);
});

test('a menu opened from the keyboard over selected text keeps the browser menu, whatever the last press was', async ({ page }) => {
  const { point, selectPlain } = await openMenus(page);
  // A right press on the text that never became a menu, then the keyboard.
  const [x, y] = await point('[data-cid="plain"]');
  await page.evaluate(([x, y]) => {
    document.elementFromPoint(x, y).dispatchEvent(new MouseEvent('mousedown', { button: 2, bubbles: true, clientX: x, clientY: y }));
  }, [x, y]);
  await selectPlain();
  await page.keyboard.press('Shift');
  const kept = await page.evaluate(() => {
    const event = new MouseEvent('contextmenu', { bubbles: true, cancelable: true });
    document.querySelector('[data-cid="plain"]').dispatchEvent(event);
    return !event.defaultPrevented;
  });
  expect(kept).toBe(true);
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
