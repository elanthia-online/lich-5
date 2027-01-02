// A positioned overlay's size comes from a measure on a later frame, and every
// render replaces the page. The new overlay must start at the size it measured
// last time, or a clipping overlay hides its children for a frame.
const { test } = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const { JSDOM } = require('jsdom');
const { browserAssets } = require('./webui_assets_fixture.cjs');

function fixture() {
  const root = path.resolve(__dirname, '../../lib/webui/assets');
  const dom = new JSDOM(fs.readFileSync(path.join(root, 'index.html'), 'utf8'), {
    url: 'http://127.0.0.1/', runScripts: 'outside-only', pretendToBeVisual: true
  });
  const listeners = {};
  const frames = [];
  dom.window.requestAnimationFrame = callback => frames.push(callback);
  dom.window.WebSocket = class {
    static OPEN = 1;
    readyState = 1;
    addEventListener(name, callback) { listeners[name] = callback; }
    send() {}
  };
  for (const asset of browserAssets()) dom.window.eval(asset.source);
  return { dom, frame: () => frames.splice(0).forEach(callback => callback()),
    receive: message => listeners.message({ data: JSON.stringify(message) }) };
}

const overlay = (cid, x = 10, label = 'Up') => ({ type: 'overlay', cid, props: { positioned: true, clip_children: true }, children: [
  { type: 'button', cid: `${cid}-button`, placement: { x, y: 5 }, props: { label } }
] });

function open() {
  const { dom, frame, receive } = fixture();
  receive({ type: 'hello', pages: [{ address: 'board' }] });
  let generation = 0;
  const render = (...children) => {
    generation += 1;
    receive({ type: 'render', page: 'board', generation, tree: { type: 'page', cid: 'root', props: {}, children } });
  };
  const find = cid => dom.window.document.querySelector(`[data-cid="${cid}"]`);
  // jsdom has no layout; give the placed button the box a browser would.
  const measure = (...cids) => {
    for (const cid of cids) Object.defineProperties(find(`${cid}-button`), { offsetWidth: { value: 80 }, offsetHeight: { value: 30 } });
    frame();
  };
  const size = cid => [find(cid).style.minWidth, find(cid).style.minHeight];
  return { dom, frame, render, find, measure, size };
}

test('a re-rendered positioned overlay starts at its measured size before any frame runs', t => {
  const { dom, render, find, measure, size } = open(); t.after(() => dom.window.close());
  render(overlay('placed'));
  assert.deepEqual(size('placed'), ['', '']);
  measure('placed');
  assert.deepEqual(size('placed'), ['90px', '35px']);
  const first = find('placed');
  render(overlay('placed'));
  assert.notEqual(find('placed'), first);
  assert.equal(first.isConnected, false);
  assert.deepEqual(size('placed'), ['90px', '35px']);
});

test('the measure still corrects a seeded size', t => {
  const { dom, render, measure, size } = open(); t.after(() => dom.window.close());
  render(overlay('placed'));
  measure('placed');
  render(overlay('placed', 40));
  assert.deepEqual(size('placed'), ['90px', '35px']);
  measure('placed');
  assert.deepEqual(size('placed'), ['120px', '35px']);
  render(overlay('placed', 40));
  assert.deepEqual(size('placed'), ['120px', '35px']);
});

test('an overlay with another component ID starts unseeded', t => {
  const { dom, render, measure, size } = open(); t.after(() => dom.window.close());
  render(overlay('placed'));
  measure('placed');
  render(overlay('placed'), overlay('other', 10, 'Down'));
  assert.deepEqual(size('placed'), ['90px', '35px']);
  assert.deepEqual(size('other'), ['', '']);
});

// Sizes follow a part the way its scroll place does: two parts alike in every
// way cannot be told from one, so neither is given the other's size.
test('look-alike overlays that cannot be told apart start unseeded', t => {
  const { dom, render, measure, size } = open(); t.after(() => dom.window.close());
  render(overlay('placed'));
  measure('placed');
  render(overlay('placed'), overlay('other'));
  assert.deepEqual([size('placed'), size('other')], [['', ''], ['', '']]);
});

test('remembered sizes are cleared once more than 256 are held', t => {
  const { dom } = fixture(); t.after(() => dom.window.close());
  const page = { controls: new Map(), bindings: {}, submissions: {}, overlaySizes: new Map() };
  for (let index = 0; index <= 256; index += 1) page.overlaySizes.set(`old-${index}`, ['10px', '10px']);
  page.overlaySizes.set('placed', ['90px', '35px']);
  const element = dom.window.LichWebUI.render(page, overlay('placed'));
  assert.equal(page.overlaySizes.size, 0);
  assert.equal(element.style.minWidth, '');
  page.overlaySizes.set('placed', ['90px', '35px']);
  assert.equal(dom.window.LichWebUI.render(page, overlay('placed')).style.minWidth, '90px');
});

// Unkeyed parts take positional IDs, so a line added above an overlay moves it
// to the next ID. Its size goes with it, and a part that is gone leaves none.
test('a remembered size follows its overlay to a shifted ID and is dropped with it', t => {
  const { dom, render, measure, size } = open(); t.after(() => dom.window.close());
  const line = { type: 'text', cid: 'root/text:0', props: { content: 'Stunned' } };
  render(overlay('root/overlay:0'), overlay('root/overlay:1', 40, 'Down'));
  measure('root/overlay:0', 'root/overlay:1');
  assert.deepEqual([size('root/overlay:0'), size('root/overlay:1')], [['90px', '35px'], ['120px', '35px']]);

  render(line, overlay('root/overlay:1'), overlay('root/overlay:2', 40, 'Down'));
  assert.deepEqual([size('root/overlay:1'), size('root/overlay:2')], [['90px', '35px'], ['120px', '35px']]);

  render(line);
  render(overlay('root/overlay:0'));
  assert.deepEqual(size('root/overlay:0'), ['', '']);
});
