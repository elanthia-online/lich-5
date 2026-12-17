const { test, expect } = require('@playwright/test');
const { openRenderer } = require('./webui_engine_fixture.cjs');

test.skip(({ browserName }) => browserName !== 'chromium', 'only Chromium windows on Windows lose their title bar');

// Links and images are drag sources by default. In a window moved from the
// page, such a drag would end the move after one step.
for (const kind of ['link', 'image']) {
  test(`dragging from a plain ${kind} moves a borderless window instead of dragging the ${kind}`, async ({ page }) => {
    const { sent, receive } = await openRenderer(page);
    await page.goto('http://127.0.0.1:4173/?page=main');
    await page.evaluate(() => {
      window.dragged = [];
      window.moves = 0;
      window.moveTo = () => { window.moves += 1; };
      for (const type of ['dragstart', 'pointercancel']) document.addEventListener(type, () => window.dragged.push(type), true);
    });
    // The reloaded page opens its own socket; greet until that one answers.
    sent.length = 0;
    await expect.poll(() => {
      receive({ type: 'hello', pages: [{ address: 'main' }] });
      return sent.some(message => message.type === 'attach' && message.page === 'main');
    }).toBe(true);
    receive({ type: 'render', page: 'main', generation: 1, window_presentation: { borderless: true },
      facilities: { presentation: { borderless: true } },
      tree: { type: 'page', cid: 'root', props: { title: 'Main' }, children: [
        kind === 'link' ? { type: 'markdown', cid: 'part', props: { content: '[The wiki page](https://example.com/wiki)' } } :
          { type: 'image', cid: 'part', props: { src: 'data:image/gif;base64,R0lGODlhAQABAIAAAP///wAAACwAAAAAAQABAAACAkQBADs=', width: 60, height: 60 } }
      ] } });
    const source = page.locator(kind === 'link' ? 'a[href="https://example.com/wiki"]' : 'img.webui-image');
    await expect(source).toBeVisible();
    const box = await source.boundingBox();
    await page.mouse.move(box.x + 10, box.y + box.height / 2);
    await page.mouse.down();
    for (let step = 1; step <= 6; step += 1) await page.mouse.move(box.x + 10 + step * 10, box.y + box.height / 2);
    await page.mouse.up();
    expect(await page.evaluate(() => window.dragged)).toEqual([]);
    expect(await page.evaluate(() => window.moves)).toBeGreaterThanOrEqual(6);
  });
}
