const { test, expect } = require('@playwright/test');
const { openRenderer } = require('./webui_engine_fixture.cjs');

// A number field exposes no selection range, so a redraw used to drop a whole
// selection: typing then appended to the old value ("0.3" + "0.7" -> "0.307").
const render = generation => ({ type: 'render', page: 'form', generation,
  bindings: { wait: ['change'] },
  tree: { type: 'page', cid: 'root', props: { title: `Render ${generation}` }, children: [
    { type: 'number_input', cid: 'wait', props: { label: 'Wait', value: 0.3, min: 0, max: 10, step: 0.1 } }
  ] } });

async function openNumber(page) {
  const wire = await openRenderer(page);
  wire.receive({ type: 'hello', pages: [{ address: 'form' }] });
  await expect.poll(() => wire.sent.some(message => message.type === 'attach' && message.page === 'form')).toBe(true);
  wire.receive(render(1));
  const field = page.locator('[data-cid="wait"] input');
  await expect(field).toHaveValue('0.3');
  await field.focus();
  return { ...wire, field };
}

async function redraw(page, wire, generation) {
  const before = await page.locator('[data-cid="wait"] input').elementHandle();
  wire.receive(render(generation));
  await expect(page.locator('h1')).toHaveText(`Render ${generation}`);
  // The control really was replaced, so only the restore can keep the selection.
  expect(await before.evaluate(element => element.isConnected)).toBe(false);
}

const selectors = {
  'select()': field => field.evaluate(element => element.select()),
  'select-all key': async (field, page) => page.keyboard.press(process.platform === 'darwin' ? 'Meta+A' : 'Control+A')
};

for (const [how, selectAll] of Object.entries(selectors)) {
  test(`a whole selection made with ${how} survives a redraw, so typing replaces the value`, async ({ page }) => {
    const { field, ...wire } = await openNumber(page);
    await selectAll(field, page);
    await redraw(page, wire, 2);
    await page.keyboard.type('0.7');
    await expect(page.locator('[data-cid="wait"] input')).toHaveValue('0.7');
  });
}

test('a caret without a selection stays a caret through a redraw', async ({ page }) => {
  const { field, ...wire } = await openNumber(page);
  await field.press('End');
  await redraw(page, wire, 2);
  await page.keyboard.type('5');
  await expect(page.locator('[data-cid="wait"] input')).not.toHaveValue('5');
});

test('typing after a select-all clears the record, so a later redraw keeps the caret', async ({ page }) => {
  const { field, ...wire } = await openNumber(page);
  await field.evaluate(element => element.select());
  await page.keyboard.type('1');
  // select() fires its select event later, as a task; on a fast runner it can
  // land after the typing. It must not bring the whole selection back.
  await field.evaluate(element => element.dispatchEvent(new Event('select')));
  await redraw(page, wire, 2);
  await page.keyboard.type('2');
  await expect(page.locator('[data-cid="wait"] input')).not.toHaveValue('2');
});
