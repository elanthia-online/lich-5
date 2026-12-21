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

// An open context menu owns its keys: arrows move through it even when the
// page binds bare arrows (command recall), and nothing is sent as keymap.
test('arrow keys navigate an open context menu instead of firing bound keymap entries', async ({ page }) => {
  const { sent, receive } = await openRenderer(page);
  receive({ type: 'hello', pages: [{ address: 'main' }] });
  await expect.poll(() => sent.some(message => message.type === 'attach' && message.page === 'main')).toBe(true);
  receive({ type: 'render', page: 'main', generation: 1,
    bindings: { root: ['keymap'], cmd: ['submit'] },
    facilities: { focus: 'cmd', keymap: [
      { code: 'ArrowDown', state: 0, in_text: true }, { code: 'ArrowUp', state: 0, in_text: true }
    ] },
    tree: { type: 'page', cid: 'root', props: { title: 'Main' }, children: [
      { type: 'text_input', cid: 'cmd', props: { value: '' } },
      { type: 'group', cid: 'surface', props: { context_menu: 'menu' }, children: [
        { type: 'label', cid: 'hint', props: { text: 'Right-click here' } }
      ] },
      { type: 'group', cid: 'menu', props: { menu: 'context', key: 'menu' }, children: [
        { type: 'button', cid: 'first', props: { label: 'First' } },
        { type: 'button', cid: 'second', props: { label: 'Second' } },
        { type: 'button', cid: 'third', props: { label: 'Third' } }
      ] }
    ] } });
  await page.locator('[data-cid="surface"]').click({ button: 'right' });
  await expect(page.locator('button[data-cid="first"]')).toBeFocused();
  await page.keyboard.press('ArrowDown');
  await expect(page.locator('button[data-cid="second"]')).toBeFocused();
  await page.keyboard.press('ArrowDown');
  await expect(page.locator('button[data-cid="third"]')).toBeFocused();
  await page.keyboard.press('ArrowUp');
  await expect(page.locator('button[data-cid="second"]')).toBeFocused();
  const keymaps = () => sent.filter(message => message.event === 'keymap').map(message => message.payload);
  expect(keymaps()).toEqual([]);

  await page.keyboard.press('Escape');
  await page.locator('[data-cid="cmd"] input').focus();
  await page.keyboard.press('ArrowUp');
  await expect.poll(keymaps).toEqual([{ code: 'ArrowUp', state: 0 }]);
});

// An open popover owns Escape wherever the focus is: on its trigger (Chrome
// focuses a clicked button) or still in the command line (WebKit does not).
for (const focus of ['the trigger', 'the command line']) {
  test(`Escape closes an open popover with the focus on ${focus}, then reaches the keymap again`, async ({ page }) => {
    const { sent, receive } = await openRenderer(page);
    receive({ type: 'hello', pages: [{ address: 'main' }] });
    await expect.poll(() => sent.some(message => message.type === 'attach' && message.page === 'main')).toBe(true);
    receive({ type: 'render', page: 'main', generation: 1,
      bindings: { root: ['keymap'], cmd: ['submit'] },
      facilities: { keymap: [{ code: 'Escape', state: 0, in_text: true }, { code: 'F1', state: 0 }] },
      tree: { type: 'page', cid: 'root', props: { title: 'Main' }, children: [
        { type: 'text_input', cid: 'cmd', props: { value: '' } },
        { type: 'group', cid: 'more', props: { menu: 'popover', label: 'More' }, children: [
          { type: 'button', cid: 'inside', props: { label: 'Inside' } }
        ] }
      ] } });
    const trigger = page.locator('[data-cid="more"] > .submenu-trigger');
    const input = page.locator('[data-cid="cmd"] input');
    const keymaps = () => sent.filter(message => message.event === 'keymap').map(message => message.payload.code);
    await trigger.click();
    await expect(page.locator('[data-cid="inside"]')).toBeVisible();
    await (focus === 'the trigger' ? trigger : input).focus();
    await page.keyboard.press('Escape');
    await expect(trigger).toHaveAttribute('aria-expanded', 'false');
    await expect(page.locator('[data-cid="inside"]')).toBeHidden();
    expect(keymaps()).toEqual([]);
    await input.focus();
    await page.keyboard.press('Escape');
    await expect.poll(keymaps).toEqual(['Escape']);
  });
}

// The trigger of an open popover keeps its own keys, not only Escape: a bare
// key the keymap names still moves into the panel or closes it from there.
test('the trigger of an open popover keeps ArrowRight and Enter from the keymap', async ({ page }) => {
  const { sent, receive } = await openRenderer(page);
  receive({ type: 'hello', pages: [{ address: 'main' }] });
  await expect.poll(() => sent.some(message => message.type === 'attach' && message.page === 'main')).toBe(true);
  receive({ type: 'render', page: 'main', generation: 1,
    bindings: { root: ['keymap'] },
    facilities: { keymap: [{ code: 'ArrowRight', state: 0 }, { code: 'Enter', state: 0 }] },
    tree: { type: 'page', cid: 'root', props: { title: 'Main' }, children: [
      { type: 'group', cid: 'more', props: { menu: 'popover', label: 'More' }, children: [
        { type: 'button', cid: 'inside', props: { label: 'Inside' } }
      ] }
    ] } });
  const trigger = page.locator('[data-cid="more"] > .submenu-trigger');
  const inside = page.locator('button[data-cid="inside"]');
  const keymaps = () => sent.filter(message => message.event === 'keymap').map(message => message.payload.code);
  await trigger.click();
  await expect(inside).toBeVisible();

  await trigger.focus();
  await page.keyboard.press('ArrowRight');
  await expect(inside).toBeFocused();
  // In the panel the key is the panel's too.
  await page.keyboard.press('ArrowRight');
  await expect(inside).toBeFocused();
  await trigger.focus();
  await page.keyboard.press('Enter');
  await expect(trigger).toHaveAttribute('aria-expanded', 'false');
  await expect(inside).toBeHidden();
  expect(keymaps()).toEqual([]);

  // On the closed trigger the same key is the keymap's.
  await expect(trigger).toBeFocused();
  await page.keyboard.press('ArrowRight');
  await expect.poll(keymaps).toEqual(['ArrowRight']);
});
