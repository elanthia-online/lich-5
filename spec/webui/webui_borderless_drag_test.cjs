const { test } = require('node:test');
const assert = require('node:assert/strict');
const { fixture } = require('./webui_renderer_fixture.cjs');

/**
 * Renders one page whose presentation asks for borderless, with the window
 * move/size calls the drag uses recorded.
 * @param {Object} options Host support and page request for the render.
 * @returns {Object} Fixture plus recorded moves, swallowed-click handlers and pointer helpers.
 */
function borderlessPage({ hostSupport = { borderless: true }, borderless = true, native = false } = {}) {
  const f = fixture('main');
  const moves = [], swallows = [];
  f.document.documentElement = { style: {}, setPointerCapture() {}, releasePointerCapture() {} };
  f.window.getSelection = () => ({ removeAllRanges() {} });
  f.window.moveTo = (x, y) => moves.push([x, y]);
  if (native) f.window.lichNativeWindow = { present() {} };
  const addListener = f.document.addEventListener;
  f.document.addEventListener = (name, callback, options) => {
    if (name === 'click') swallows.push(callback);
    else addListener(name, callback, options);
  };
  f.document.removeEventListener = () => {};
  f.receive({ type: 'hello', pages: [{ address: 'main', title: 'Main' }] });
  f.receive({ type: 'render', page: 'main', generation: 1, window_presentation: hostSupport,
    tree: { type: 'page', cid: 'page', props: { title: 'Main' }, children: [] },
    facilities: { presentation: { borderless } } });
  const target = (match = null) => ({ closest: selector => (match && selector.includes(match) ? {} : null) });
  const pointer = (type, x, y, extra = {}) => f.documentEvents[type]?.({ type, button: 0, isPrimary: true, pointerId: 1,
    screenX: x, screenY: y, target: target(), preventDefault() {}, ...extra });
  return { f, moves, swallows, pointer, target };
}

test('a press that moves drags a borderless browser window and drops the click it would have made', () => {
  const { f, moves, swallows, pointer } = borderlessPage();
  assert.equal(f.document.getElementById('pages').children[0].dataset.borderlessBrowser, 'true');
  pointer('pointerdown', 100, 100);
  pointer('pointermove', 102, 101); // inside the slop: still a click
  assert.deepEqual(moves, []);
  pointer('pointermove', 130, 110);
  assert.deepEqual(moves, [[30, 10]]);
  f.window.outerWidth = 820; // Chrome grew the window while moving it
  pointer('pointerup', 140, 120);
  assert.deepEqual(moves, [[30, 10], [40, 20]]);
  assert.deepEqual(f.resized.at(-1), [800, 630]);
  assert.equal(swallows.length, 1);
  const click = { stopped: false, prevented: false,
    stopPropagation() { this.stopped = true; }, preventDefault() { this.prevented = true; } };
  swallows[0](click);
  assert.equal(click.stopped && click.prevented, true);
  assert.equal(f.document.documentElement.style.userSelect, '');
});

test('a press that does not move stays an ordinary click', () => {
  const { moves, swallows, pointer } = borderlessPage();
  pointer('pointerdown', 100, 100);
  pointer('pointermove', 101, 102);
  pointer('pointerup', 101, 102);
  assert.deepEqual(moves, []);
  assert.deepEqual(swallows, []);
});

test('text fields, menus and other buttons keep their own presses', () => {
  for (const match of ['input', '.webui-context-menu']) {
    const { moves, pointer, target } = borderlessPage();
    pointer('pointerdown', 100, 100, { target: target(match) });
    pointer('pointermove', 150, 150);
    assert.deepEqual(moves, [], match);
  }
  const { moves, pointer } = borderlessPage();
  pointer('pointerdown', 100, 100, { button: 2 });
  pointer('pointermove', 150, 150);
  assert.deepEqual(moves, []);
});

test('parts that drag something themselves keep the press', () => {
  // A split handle or drag-to-scroll surface captures the pointer when pressed.
  const captured = { closest: () => null, hasPointerCapture: id => id === 1 };
  const first = borderlessPage();
  first.pointer('pointerdown', 100, 100, { target: captured });
  first.pointer('pointermove', 150, 150, { target: captured });
  first.pointer('pointermove', 160, 160, { target: captured });
  first.pointer('pointerup', 160, 160, { target: captured });
  assert.deepEqual(first.moves, []);
  assert.deepEqual(first.swallows, []);
  // An HTML drag source (a draggable table row).
  const second = borderlessPage();
  second.pointer('pointerdown', 100, 100, { target: second.target('[draggable=true]') });
  second.pointer('pointermove', 150, 150);
  assert.deepEqual(second.moves, []);
});

test('a pointer event surface keeps the gesture even when it does not capture the pointer', () => {
  const { moves, swallows, pointer, target } = borderlessPage();
  const surface = target('[data-pointer-surface]');
  pointer('pointerdown', 100, 100, { target: surface });
  pointer('pointermove', 150, 150, { target: surface });
  pointer('pointerup', 150, 150, { target: surface });
  assert.deepEqual(moves, []);
  assert.deepEqual(swallows, []);
});

test('the page drags only when the browser host removed the title bar itself', () => {
  for (const options of [{ hostSupport: {} }, { borderless: false }, { native: true }]) {
    const { f, moves, pointer } = borderlessPage(options);
    assert.equal(f.document.getElementById('pages').children[0].dataset.borderlessBrowser, 'false');
    pointer('pointerdown', 100, 100);
    pointer('pointermove', 150, 150);
    pointer('pointerup', 150, 150);
    assert.deepEqual(moves, [], JSON.stringify(options));
  }
});

test('the page selector window is never dragged by a borderless page it shows', () => {
  const f = fixture(null);
  const moves = [];
  f.document.documentElement = { style: {}, setPointerCapture() {}, releasePointerCapture() {} };
  f.window.getSelection = () => ({ removeAllRanges() {} });
  f.window.moveTo = (x, y) => moves.push([x, y]);
  f.receive({ type: 'hello', pages: [{ address: 'hud', title: 'HUD' }, { address: 'other', title: 'Other' }] });
  const drag = () => {
    for (const [type, at] of [['pointerdown', 100], ['pointermove', 150], ['pointerup', 150]]) {
      f.documentEvents[type]?.({ type, button: 0, isPrimary: true, pointerId: 1, screenX: at, screenY: at,
        target: { closest: () => null }, preventDefault() {} });
    }
  };
  for (const [address, support] of [['hud', { borderless: true }], ['other', {}], ['hud', { borderless: true }]]) {
    f.receive({ type: 'render', page: address, generation: moves.generation = (moves.generation || 0) + 1, window_presentation: support,
      tree: { type: 'page', cid: 'page', props: { title: address }, children: [] },
      facilities: { presentation: { borderless: address === 'hud' } } });
    drag();
  }
  assert.equal(moves.length, 0);
});
