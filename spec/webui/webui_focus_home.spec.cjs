const { test, expect } = require('@playwright/test');
const { openRenderer } = require('./webui_engine_fixture.cjs');

// A page with a command line named as focus_home, story text, a button, a
// second text box and a context menu. home: false leaves the facility out.
async function openHome(page, { home = true } = {}) {
  const { sent, receive } = await openRenderer(page);
  receive({ type: 'hello', pages: [{ address: 'main' }] });
  await expect.poll(() => sent.some(message => message.type === 'attach' && message.page === 'main')).toBe(true);
  receive({ type: 'render', page: 'main', generation: 1,
    bindings: { cmd: ['submit'], go: ['activate'] },
    facilities: home ? { focus_home: 'cmd' } : {},
    tree: { type: 'page', cid: 'root', props: { title: 'Main' }, children: [
      { type: 'text', cid: 'story', props: { content: 'You see a long road stretching off to the north.' } },
      { type: 'button', cid: 'go', props: { label: 'Go' } },
      { type: 'text_input', cid: 'note', props: { value: '' } },
      { type: 'group', cid: 'surface', props: { context_menu: 'menu' }, children: [
        { type: 'label', cid: 'hint', props: { text: 'Right-click here' } }
      ] },
      { type: 'group', cid: 'menu', props: { menu: 'context', key: 'menu' }, children: [
        { type: 'button', cid: 'first', props: { label: 'First' } }
      ] },
      { type: 'text_input', cid: 'cmd', props: { value: '' } }
    ] } });
  const cmd = page.locator('[data-cid="cmd"] input');
  await expect(cmd).toBeVisible();
  return { sent, cmd };
}

const blur = page => page.evaluate(() => document.activeElement?.blur());

test('a click on story text or a plain button returns the focus to the focus_home box', async ({ page }) => {
  const { sent, cmd } = await openHome(page);
  await blur(page);
  await page.locator('[data-cid="story"]').click();
  await expect(cmd).toBeFocused();

  await blur(page);
  await page.locator('button[data-cid="go"]').click();
  await expect(cmd).toBeFocused();
  // The button still did its own work first.
  await expect.poll(() => sent.filter(message => message.event === 'activate').length).toBe(1);
  await page.keyboard.type('look');
  await expect(cmd).toHaveValue('look');
});

test('another text box, selected text and an open menu keep the focus', async ({ page }) => {
  const { cmd } = await openHome(page);
  const note = page.locator('[data-cid="note"] input');
  await note.click();
  await page.waitForTimeout(50);
  await expect(note).toBeFocused();

  await blur(page);
  const story = page.locator('[data-cid="story"]');
  const box = await story.boundingBox();
  await page.mouse.move(box.x + 2, box.y + box.height / 2);
  await page.mouse.down();
  await page.mouse.move(box.x + box.width - 2, box.y + box.height / 2, { steps: 5 });
  await page.mouse.up();
  await page.waitForTimeout(50);
  expect(await page.evaluate(() => String(window.getSelection()).length)).toBeGreaterThan(0);
  await expect(cmd).not.toBeFocused();

  await page.evaluate(() => window.getSelection().removeAllRanges());
  await page.locator('[data-cid="surface"]').click({ button: 'right' });
  await expect(page.locator('button[data-cid="first"]')).toBeFocused();
  await page.waitForTimeout(50);
  await expect(page.locator('button[data-cid="first"]')).toBeFocused();
});

test('coming back to the window with nothing focused returns to the box', async ({ page }) => {
  const { cmd } = await openHome(page);
  await blur(page);
  await page.evaluate(() => window.dispatchEvent(new FocusEvent('focus')));
  await expect(cmd).toBeFocused();
});

test('a page without focus_home keeps the old behaviour', async ({ page }) => {
  const { cmd } = await openHome(page, { home: false });
  await blur(page);
  await page.locator('[data-cid="story"]').click();
  await page.evaluate(() => window.dispatchEvent(new FocusEvent('focus')));
  await page.waitForTimeout(50);
  await expect(cmd).not.toBeFocused();
});
