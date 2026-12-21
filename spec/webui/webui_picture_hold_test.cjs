const { test } = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const { fixture } = require('./webui_renderer_fixture.cjs');

// The fixture DOM runs in a vm realm, so compare arrays element by element.
const same = (actual, expected) => assert.ok(actual.length === expected.length && expected.every((item, i) => actual[i] === item));
const settle = async () => { for (let i = 0; i < 4; i++) await new Promise(resolve => setImmediate(resolve)); };

function picture(bare = true, layer = { kind: 'image', src: 'body.png', x: 0, y: 0, w: 10, h: 10 }, decode = () => Promise.resolve()) {
  const f = fixture('panel');
  const timers = [];
  f.window.setTimeout = (callback, delay) => { timers.push({ callback, delay }); return timers.length; };
  f.window.clearTimeout = () => {};
  const create = f.document.createElement;
  f.document.createElement = tag => {
    const element = create(tag);
    if (tag === 'img' && decode) element.decode = () => decode(element);
    return element;
  };
  let generation = 0;
  const render = (extra = []) => f.receive({ type: 'render', page: 'panel', generation: ++generation,
    tree: { type: 'page', cid: 'root', props: { title: 'Panel', bare }, children: [
      { type: 'composite', cid: 'art', props: { width: 10, height: 10, layers: [layer], surface_events: true, context_menu: 'm' } }, ...extra ] } });
  f.receive({ type: 'hello', pages: [{ address: 'panel', title: 'Panel' }] });
  return { f, timers, render, pages: f.elements.pages };
}

test('a re-rendered bare picture page keeps the old element on top until images settle and two frames run', async () => {
  const { f, timers, render, pages } = picture();
  render();
  const first = pages.children[0];
  assert.equal(pages.children.length, 1);
  f.frame();
  render();
  assert.equal(pages.children.length, 2);
  const [next, old] = pages.children;
  assert.equal(old, first);
  assert.notEqual(next, first);
  assert.equal(old.style.position, 'fixed');
  assert.equal(old.style.zIndex, '1000');
  assert.equal(old.style.pointerEvents, 'none');
  assert.equal(old.inert, true);
  assert.equal(old.dataset.pageAddress, undefined);
  assert.equal(next.dataset.pageAddress, 'panel');
  assert.equal(pages.style.width, '100%');
  assert.equal(timers.length, 1);
  assert.equal(timers[0].delay, 1000);
  await settle();
  f.frame();
  assert.equal(pages.children.length, 2, 'one frame is not enough');
  f.frame();
  same(pages.children, [next]);
  assert.equal(pages.style.width, '');
});

test('the old picture is removed when the 1000 ms cap fires although decoding never settles', async () => {
  const { f, timers, render, pages } = picture(true, undefined, () => new Promise(() => {}));
  render();
  f.frame();
  render();
  const [next] = pages.children;
  assert.equal(pages.children.length, 2);
  await settle();
  f.frame(); f.frame();
  assert.equal(pages.children.length, 2, 'frames alone do not release while decode is pending');
  assert.equal(timers.length, 1);
  timers[0].callback();
  same(pages.children, [next]);
  assert.equal(pages.style.padding, '');
});

test('a second render during the hold keeps the same old picture and replaces only the page underneath', async () => {
  const { f, timers, render, pages } = picture();
  render();
  const first = pages.children[0];
  f.frame();
  render();
  const second = [...pages.children].find(element => element !== first);
  render();
  const third = [...pages.children].find(element => element !== first);
  assert.equal(pages.children.length, 2);
  // The fixture replaceWith appends instead of keeping position, so check membership, not order.
  assert.ok(pages.children.includes(third) && pages.children.includes(first));
  assert.ok(!pages.children.includes(second));
  assert.equal(first.style.position, 'fixed');
  assert.notEqual(third, second);
  assert.equal(timers.length, 1, 'the cap timer is armed once per hold');
  await settle();
  f.frame(); f.frame();
  same(pages.children, [third]);
});

test('images without decode are treated as ready', async () => {
  const { f, render, pages } = picture(true, undefined, null);
  render();
  f.frame();
  render();
  assert.equal(pages.children.length, 2);
  await settle();
  f.frame(); f.frame();
  assert.equal(pages.children.length, 1);
});

test('a page that is not bare is swapped immediately with no hold', () => {
  const { f, timers, render, pages } = picture(false);
  render();
  f.frame();
  const first = pages.children[0];
  render();
  assert.equal(pages.children.length, 1);
  assert.notEqual(pages.children[0], first);
  assert.equal(timers.length, 0);
});

test('a bare page without an image layer is swapped immediately with no hold', () => {
  const { f, timers, render, pages } = picture(true, { kind: 'label', x: 0, y: 0, w: 10, h: 10, text: 'HP' });
  render();
  f.frame();
  const first = pages.children[0];
  render();
  assert.equal(pages.children.length, 1);
  assert.notEqual(pages.children[0], first);
  assert.equal(timers.length, 0);
});

test('the held page is marked, and the window theme rules cover the held pair', () => {
  const { f, render, pages } = picture();
  render();
  f.frame();
  render();
  const [next, old] = pages.children;
  assert.ok(old.classList.contains('webui-picture-held'));
  assert.ok(!next.classList.contains('webui-picture-held'));
  const css = fs.readFileSync(path.join(__dirname, '../../lib/webui/assets/app.css'), 'utf8');
  for (const theme of ['light', 'dark']) {
    assert.ok(css.includes(`:root:has(#pages > .webui-page[data-theme="${theme}"]:first-child + .webui-picture-held:last-child)`), theme);
  }
});

for (const tint of [undefined, 'red']) {
  test(`the hold waits for a separate mask file of ${tint ? 'a tinted' : 'an untinted'} layer`, async () => {
    const waiting = [];
    const layer = { kind: 'image', src: 'body.png', mask: 'mask.png', x: 0, y: 0, w: 10, h: 10, ...(tint ? { tint } : {}) };
    const { f, render, pages } = picture(true, layer, image => image.src === 'mask.png'
      ? new Promise(resolve => waiting.push({ image, resolve })) : Promise.resolve());
    render();
    f.frame();
    render();
    assert.equal(waiting.length, 1);
    assert.equal(waiting[0].image.crossOrigin, 'anonymous');
    await settle();
    f.frame(); f.frame();
    assert.equal(pages.children.length, 2, 'held while the mask is pending');
    waiting[0].resolve();
    await settle();
    f.frame(); f.frame();
    assert.equal(pages.children.length, 1);
  });
}

const menu = open => ({ type: 'group', cid: 'menu', props: { menu: true, key: 'm', ...(open ? { open, popup_position: [5, 5] } : {}) },
  children: [{ type: 'button', cid: 'item', props: { label: 'Item' } }] });
const find = (node, matches) => matches(node) ? node : (node.children || []).reduce((found, child) => found || find(child, matches), null);
const shownMenu = pages => find(pages.children[0], node => node.dataset?.cid === 'menu').style.display;

test('a right click that opens a menu ends the hold at once', () => {
  const { f, render, pages } = picture(true, undefined, () => new Promise(() => {}));
  render([menu()]);
  f.frame();
  render([menu()]);
  const [next] = pages.children;
  assert.equal(pages.children.length, 2);
  find(next, node => node.listeners?.contextmenu).listeners.contextmenu({ preventDefault() {}, clientX: 5, clientY: 5, target: next });
  same(pages.children, [next]);
  assert.equal(shownMenu(pages), 'block');
  assert.equal(pages.style.width, '');
});

test('a render that opens a menu ends the hold it starts or joins', () => {
  for (const joins of [false, true]) {
    const { f, render, pages } = picture(true, undefined, () => new Promise(() => {}));
    render([menu()]);
    f.frame();
    if (joins) { render([menu()]); assert.equal(pages.children.length, 2); }
    render([menu(true)]);
    assert.equal(pages.children.length, 1);
    assert.equal(shownMenu(pages), 'block');
  }
});
