const { test, expect } = require('@playwright/test');
const { openRenderer } = require('./webui_engine_fixture.cjs');

// A page with a command line named as focus_home, story text, a button, a
// second text box, a listbox, a popover menu and a context menu with a submenu. home: false leaves the facility out.
async function openHome(page, { home = true } = {}) {
  const { sent, receive } = await openRenderer(page);
  receive({ type: 'hello', pages: [{ address: 'main' }] });
  await expect.poll(() => sent.some(message => message.type === 'attach' && message.page === 'main')).toBe(true);
  const render = generation => receive({ type: 'render', page: 'main', generation,
    bindings: { cmd: ['submit'], go: ['activate'], tap: ['pointer_press'], tools: ['pointer_press'] },
    facilities: home ? { focus_home: 'cmd' } : {},
    tree: { type: 'page', cid: 'root', props: { title: 'Main' }, children: [
      { type: 'text', cid: 'story', props: { content: 'You see a long road stretching off to the north.' } },
      { type: 'button', cid: 'go', props: { label: 'Go' } },
      { type: 'text_input', cid: 'note', props: { value: '' } },
      { type: 'button', cid: 'tap', props: { label: 'Tap', pointer_events: true } },
      { type: 'group', cid: 'toolbox', props: {}, children: [
        { type: 'group', cid: 'tools', props: { menu: 'submenu', label: 'Tools', pointer_events: true }, children: [
          { type: 'label', cid: 'tools-title', props: { text: 'Tools' } },
          { type: 'button', cid: 'tool', props: { label: 'Tool' } }
        ] }
      ] },
      { type: 'group', cid: 'choices', props: { a11y_role: 'listbox' }, children: [
        { type: 'label', cid: 'choices-title', props: { text: 'Choices' } },
        { type: 'button', cid: 'choice', props: { label: 'Choice', a11y_role: 'option' } }
      ] },
      { type: 'group', cid: 'surface', props: { context_menu: 'menu' }, children: [
        { type: 'label', cid: 'hint', props: { text: 'Right-click here' } }
      ] },
      { type: 'group', cid: 'menu', props: { menu: 'context', key: 'menu' }, children: [
        { type: 'label', cid: 'heading', props: { text: 'Actions' } },
        { type: 'button', cid: 'first', props: { label: 'First' } },
        { type: 'text_input', cid: 'find', props: { value: '' } },
        { type: 'group', cid: 'more', props: { menu: 'submenu', label: 'More' }, children: [
          { type: 'button', cid: 'deep', props: { label: 'Deep' } }
        ] }
      ] },
      { type: 'group', cid: 'options', props: { menu: 'popover', label: 'Options' }, children: [
        { type: 'label', cid: 'about', props: { text: 'Pick one' } },
        { type: 'button', cid: 'pick', props: { label: 'Pick' } },
        { type: 'text_input', cid: 'filter', props: { value: '' } }
      ] },
      { type: 'text_input', cid: 'cmd', props: { value: '' } }
    ] } });
  render(1);
  const cmd = page.locator('[data-cid="cmd"] input');
  await expect(cmd).toBeVisible();
  return { sent, cmd, render };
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

test('another text box and selected text keep the focus', async ({ page }) => {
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
});

test('a left click on text or a submenu in an open context menu leaves the focus there', async ({ page }) => {
  const { cmd } = await openHome(page);
  // Nothing is focused when the menu opens, so the menu has no box to hand
  // the focus back to when it closes.
  await blur(page);
  await page.locator('[data-cid="surface"]').click({ button: 'right' });
  await expect(page.locator('button[data-cid="first"]')).toBeFocused();
  // Text in the menu takes no focus itself, and the menu stays open.
  await page.locator('[data-cid="heading"]').click();
  await page.waitForTimeout(50);
  await expect(page.locator('button[data-cid="first"]')).toBeVisible();
  await expect(cmd).not.toBeFocused();
  await page.locator('[data-cid="more"] > .submenu-trigger').click();
  await expect(page.locator('button[data-cid="deep"]')).toBeVisible();
  await page.waitForTimeout(50);
  await expect(cmd).not.toBeFocused();
  // Choosing an entry closes the menu, so the focus goes home.
  await page.locator('button[data-cid="deep"]').click();
  await expect(page.locator('button[data-cid="deep"]')).not.toBeVisible();
  await expect(cmd).toBeFocused();

  // A click on a text box in the menu closes the menu too. The hidden box
  // still has the focus then, and does not keep it.
  await blur(page);
  await page.locator('[data-cid="surface"]').click({ button: 'right' });
  const find = page.locator('[data-cid="find"] input');
  await find.click();
  await expect(find).not.toBeVisible();
  await expect(cmd).toBeFocused();
});

test('an open popover keeps the focus from its trigger and its panel until it closes', async ({ page }) => {
  const { cmd } = await openHome(page);
  await cmd.focus();
  const trigger = page.locator('[data-cid="options"] > .submenu-trigger');
  const panel = page.locator('[data-cid="options"] > .submenu-items');
  await trigger.click();
  await expect(panel).toBeVisible();
  await page.waitForTimeout(50);
  await expect(cmd).not.toBeFocused();

  // Text in the panel takes no focus itself; a button in it does.
  await page.locator('[data-cid="about"]').click();
  await page.waitForTimeout(50);
  await expect(panel).toBeVisible();
  await expect(cmd).not.toBeFocused();
  await page.locator('button[data-cid="pick"]').click();
  await page.waitForTimeout(50);
  await expect(panel).toBeVisible();
  await expect(cmd).not.toBeFocused();

  await trigger.click();
  await expect(panel).not.toBeVisible();
  await expect(cmd).toBeFocused();

  // A press the page never sees (a control that takes its own presses)
  // leaves the popover open. The click was not in it, so the focus goes home.
  await trigger.click();
  await page.locator('button[data-cid="tap"]').click();
  await expect(panel).toBeVisible();
  await expect(cmd).toBeFocused();
  await trigger.click();
  await expect(panel).not.toBeVisible();

  // A text box in the panel keeps the focus only while the panel is open.
  await trigger.click();
  const filter = page.locator('[data-cid="filter"] input');
  await filter.click();
  await page.waitForTimeout(50);
  await expect(filter).toBeFocused();
  await page.locator('[data-cid="story"]').click({ position: { x: 2, y: 2 } });
  await expect(panel).not.toBeVisible();
  await expect(cmd).toBeFocused();
});

test('a submenu outside a context menu keeps the focus while it is open', async ({ page }) => {
  const { cmd } = await openHome(page);
  const trigger = page.locator('[data-cid="tools"] > .submenu-trigger');
  const tool = page.locator('button[data-cid="tool"]');
  await blur(page);
  await trigger.click();
  await expect(tool).toBeVisible();
  await page.waitForTimeout(50);
  await expect(cmd).not.toBeFocused();
  await blur(page);
  await page.locator('[data-cid="tools-title"]').click();
  await page.waitForTimeout(50);
  await expect(tool).toBeVisible();
  await expect(cmd).not.toBeFocused();
  await trigger.click();
  await expect(tool).not.toBeVisible();
  await expect(cmd).toBeFocused();

  // Another menu left open does not hold the focus for this one. (This
  // submenu takes its own presses, so they do not close the popover.)
  const options = page.locator('[data-cid="options"] > .submenu-items');
  await page.locator('[data-cid="options"] > .submenu-trigger').click();
  await trigger.click();
  await expect(tool).toBeVisible();
  await trigger.click();
  await expect(tool).not.toBeVisible();
  await expect(options).toBeVisible();
  await expect(cmd).toBeFocused();
});

/** Holds the focus_home check of each click back, so a redraw can land before it. */
const holdChecks = page => page.evaluate(() => {
  const timeout = window.setTimeout;
  window.heldChecks = [];
  window.setTimeout = (callback, delay, ...rest) => String(callback).includes('focusHome(page)')
    ? window.heldChecks.push(callback) : timeout(callback, delay, ...rest);
});

/** Redraws the page after the click that was just made, then runs its held check. */
async function redrawThenCheck(page, render, generation) {
  await expect.poll(() => page.evaluate(() => window.heldChecks.length)).toBe(1);
  await page.evaluate(() => { document.querySelector('[data-cid="story"]').dataset.replaced = 'no'; });
  render(generation);
  await expect(page.locator('[data-replaced]')).toHaveCount(0);
  await page.evaluate(() => window.heldChecks.splice(0).forEach(check => check()));
}

test('a redraw between the click and the check does not take the focus from an open popover', async ({ page }) => {
  const { cmd, render } = await openHome(page);
  const trigger = page.locator('[data-cid="options"] > .submenu-trigger');
  const panel = page.locator('[data-cid="options"] > .submenu-items');
  const pick = page.locator('button[data-cid="pick"]');
  await holdChecks(page);
  // The click that opens the popover.
  await blur(page);
  await trigger.click();
  await redrawThenCheck(page, render, 2);
  await expect(panel).toBeVisible();
  await expect(cmd).not.toBeFocused();

  // A focused button: the redraw carries the focus over to its replacement,
  // and the popover it is in is still open.
  await pick.click();
  await pick.focus(); // WebKit does not focus a button on a click.
  await redrawThenCheck(page, render, 3);
  await expect(pick).toBeFocused();

  // Text, which takes no focus: the open popover itself keeps it.
  await blur(page);
  await page.locator('[data-cid="about"]').click();
  await redrawThenCheck(page, render, 4);
  await expect(panel).toBeVisible();
  await expect(cmd).not.toBeFocused();

  // A click outside that leaves the popover open (see the test above) was
  // not in it, so the focus goes home.
  await page.locator('button[data-cid="tap"]').click();
  await redrawThenCheck(page, render, 5);
  await expect(panel).toBeVisible();
  await expect(cmd).toBeFocused();

  // A click outside closes the popover, so the focus goes home as usual.
  await page.locator('[data-cid="story"]').click({ position: { x: 2, y: 2 } });
  await redrawThenCheck(page, render, 6);
  await expect(panel).not.toBeVisible();
  await expect(cmd).toBeFocused();

  // Text in an open context menu: the menu comes back open after the redraw.
  await blur(page);
  await page.locator('[data-cid="surface"]').click({ button: 'right' });
  await page.locator('[data-cid="heading"]').click();
  await redrawThenCheck(page, render, 7);
  await expect(page.locator('button[data-cid="first"]')).toBeVisible();
  await expect(cmd).not.toBeFocused();
});

test('a listbox option reached by keyboard keeps the focus when it is activated', async ({ page }) => {
  await openHome(page);
  const choice = page.locator('button[data-cid="choice"]');
  await choice.focus();
  for (const key of ['Space', 'Enter']) {
    await page.keyboard.press(key);
    await page.waitForTimeout(50);
    await expect(choice).toBeFocused();
  }
});

test('a clicked listbox option keeps the focus only where the click focuses it', async ({ page }) => {
  const { cmd } = await openHome(page);
  const choice = page.locator('button[data-cid="choice"]');
  // Chromium focuses a button on a click and the option keeps it. WebKit on
  // Windows and macOS leaves the focus on <body>, and the caret goes home.
  await page.evaluate(() => window.addEventListener('pointerup', () => {
    window.clickFocusedOption = document.activeElement?.dataset.cid === 'choice';
  }, { capture: true, once: true }));
  await blur(page);
  await choice.click();
  await page.waitForTimeout(50);
  const focused = await page.evaluate(() => window.clickFocusedOption);
  expect(typeof focused).toBe('boolean');
  await expect(focused ? choice : cmd).toBeFocused();
  // The rest of the listbox takes no focus, so the caret goes home everywhere.
  await blur(page);
  await page.locator('[data-cid="choices-title"]').click();
  await expect(cmd).toBeFocused();
});

test('a click on a listbox option that leaves the focus on the page goes home', async ({ page }) => {
  const { cmd } = await openHome(page);
  const choice = page.locator('button[data-cid="choice"]');
  // What WebKit on Windows and macOS does with a clicked button, in any engine:
  // the mousedown takes the focus off the focused option and gives it to nothing.
  await choice.evaluate(button => button.addEventListener('mousedown', event => {
    event.preventDefault();
    document.activeElement?.blur();
  }));
  await choice.focus();
  await choice.click();
  await expect(cmd).toBeFocused();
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
