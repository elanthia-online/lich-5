const { test, expect } = require('@playwright/test');
const { openRenderer } = require('./webui_engine_fixture.cjs');

// Real key events: a keymap key in the command line reaches the page once and
// neither submits the line nor runs the browser default; typing is untouched.
test('keymap keys in a text_input are taken once without submitting it or reloading the page', async ({ page }) => {
  const { sent, receive } = await openRenderer(page);
  receive({ type: 'hello', pages: [{ address: 'main' }] });
  await expect.poll(() => sent.some(message => message.type === 'attach' && message.page === 'main')).toBe(true);
  receive({ type: 'render', page: 'main', generation: 1,
    bindings: { root: ['keymap'], cmd: ['submit'] },
    facilities: { focus: 'cmd', keymap: [
      { code: 'NumpadEnter', state: 0 }, { code: 'Enter', state: 4 }, { code: 'F5', state: 0 }, { code: 'KeyQ', state: 0 }
    ] },
    tree: { type: 'page', cid: 'root', props: { title: 'Main' }, children: [
      { type: 'text_input', cid: 'cmd', props: { value: '' } }
    ] } });
  const input = page.locator('[data-cid="cmd"] input');
  await expect(input).toBeFocused();
  await page.evaluate(() => { window.keymapProbe = 'still here'; });

  await page.keyboard.press('NumpadEnter');
  await page.keyboard.press('Control+Enter');
  await page.keyboard.press('F5');
  await page.keyboard.type('q');
  await page.keyboard.down('NumpadEnter');
  await page.keyboard.down('NumpadEnter');
  await page.keyboard.up('NumpadEnter');
  await page.keyboard.press('Enter');

  const keymaps = () => sent.filter(message => message.event === 'keymap').map(message => message.payload);
  await expect.poll(() => sent.filter(message => message.event === 'submit').length).toBe(1);
  expect(keymaps()).toEqual([
    { code: 'NumpadEnter', state: 0 }, { code: 'Enter', state: 4 }, { code: 'F5', state: 0 }, { code: 'NumpadEnter', state: 0 }
  ]);
  await expect(input).toHaveValue('q');
  expect(await page.evaluate(() => window.keymapProbe)).toBe('still here');
});
