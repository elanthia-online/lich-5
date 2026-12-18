// Page keymap facility: declared keys reach the page's keymap event and stop
// there; everything else keeps its normal browser and control handling.
const { test } = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const { JSDOM } = require('jsdom');
const { browserAssets } = require('./webui_assets_fixture.cjs');

function fixture(t) {
  const root = path.resolve(__dirname, '../../lib/webui/assets');
  const dom = new JSDOM(fs.readFileSync(path.join(root, 'index.html'), 'utf8'), {
    url: 'http://127.0.0.1/', runScripts: 'outside-only', pretendToBeVisual: true
  });
  t.after(() => dom.window.close());
  const { HTMLElement } = dom.window;
  HTMLElement.prototype.getClientRects = function () { return this.closest('[hidden]') ? [] : [{ width: 80, height: 24 }]; };
  const sent = [];
  const listeners = {};
  dom.window.WebSocket = class {
    static OPEN = 1;
    readyState = 1;
    addEventListener(name, callback) { listeners[name] = callback; }
    send(json) { sent.push(JSON.parse(json)); }
  };
  for (const asset of browserAssets()) dom.window.eval(asset.source);
  // Records what a listener registered after the renderer's own would see.
  const reachedLater = [];
  dom.window.document.addEventListener('keydown', event => reachedLater.push(event.code));
  // Presses a key on target; numLock and init.altGraph simulate the modifier state the browser reports.
  const press = (target, key, code, init = {}, numLock = false) => {
    target.focus();
    const event = new dom.window.KeyboardEvent('keydown', { key, code, bubbles: true, cancelable: true, ...init });
    Object.defineProperty(event, 'getModifierState', {
      value: name => (name === 'NumLock' ? numLock : name === 'AltGraph' ? init.altGraph === true : false)
    });
    target.dispatchEvent(event);
    return event;
  };
  const keymaps = () => sent.filter(message => message.event === 'keymap').map(message => `${message.payload.code}:${message.payload.state}`);
  const submits = () => sent.filter(message => message.event === 'submit').length;
  return { dom, sent, reachedLater, press, keymaps, submits, receive: message => listeners.message({ data: JSON.stringify(message) }) };
}

const commandPage = (address, keymap, extra = {}) => ({
  type: 'render', page: address, generation: 1,
  bindings: { root: ['keymap'], cmd: ['submit'], ...(extra.bindings || {}) },
  facilities: { keymap, ...(extra.facilities || {}) },
  tree: { type: 'page', cid: 'root', props: { title: address }, children: [
    { type: 'text_input', cid: 'cmd', props: { value: '' } },
    { type: 'button', cid: 'go', props: { label: 'Go' } },
    ...(extra.children || [])
  ] }
});

test('only declared keys with the exact modifier state are captured, once per press', t => {
  const { dom, receive, press, keymaps, reachedLater } = fixture(t);
  const { document } = dom.window;
  receive({ type: 'hello', pages: [{ address: 'main' }] });
  receive(commandPage('main', [
    { code: 'F1', state: 0 }, { code: 'F2', state: 1 }, { code: 'KeyR', state: 4 },
    { code: 'Digit1', state: 8 }, { code: 'KeyK', state: 2 }, { code: 'F3', state: 5 }
  ]));
  const go = document.querySelector('button[data-cid="go"]');
  const observed = {
    f1: press(go, 'F1', 'F1').defaultPrevented,
    f1Repeat: press(go, 'F1', 'F1', { repeat: true }).defaultPrevented,
    shiftF2: press(go, 'F2', 'F2', { shiftKey: true }).defaultPrevented,
    ctrlR: press(go, 'r', 'KeyR', { ctrlKey: true }).defaultPrevented,
    alt1: press(go, '1', 'Digit1', { altKey: true }).defaultPrevented,
    metaK: press(go, 'k', 'KeyK', { metaKey: true }).defaultPrevented,
    ctrlShiftF3: press(go, 'F3', 'F3', { ctrlKey: true, shiftKey: true }).defaultPrevented,
    bareF2: press(go, 'F2', 'F2').defaultPrevented,
    ctrlF1: press(go, 'F1', 'F1', { ctrlKey: true }).defaultPrevented,
    f5: press(go, 'F5', 'F5').defaultPrevented
  };
  assert.deepEqual(observed, {
    f1: true, f1Repeat: true, shiftF2: true, ctrlR: true, alt1: true, metaK: true, ctrlShiftF3: true,
    bareF2: false, ctrlF1: false, f5: false
  });
  assert.deepEqual(keymaps(), ['F1:0', 'F2:1', 'KeyR:4', 'Digit1:8', 'KeyK:2', 'F3:5']);
  assert.deepEqual(reachedLater, ['F2', 'F1', 'F5']);
});

test('typing in a text field is untouched unless the key is strong or the entry says in_text', t => {
  const { dom, receive, press, keymaps } = fixture(t);
  const { document } = dom.window;
  receive({ type: 'hello', pages: [{ address: 'main' }] });
  receive(commandPage('main', [
    { code: 'KeyQ', state: 0 }, { code: 'KeyW', state: 0, in_text: true }, { code: 'NumpadAdd', state: 0 },
    { code: 'F4', state: 0 }, { code: 'KeyE', state: 4 }, { code: 'ArrowUp', state: 0 }
  ]));
  const cmd = document.querySelector('[data-cid="cmd"] input');
  const go = document.querySelector('button[data-cid="go"]');
  const observed = {
    bareLetter: press(cmd, 'q', 'KeyQ').defaultPrevented,
    inTextLetter: press(cmd, 'w', 'KeyW').defaultPrevented,
    numpadAdd: press(cmd, '+', 'NumpadAdd').defaultPrevented,
    fKey: press(cmd, 'F4', 'F4').defaultPrevented,
    ctrlLetter: press(cmd, 'e', 'KeyE', { ctrlKey: true }).defaultPrevented,
    arrowInText: press(cmd, 'ArrowUp', 'ArrowUp').defaultPrevented,
    bareLetterOutsideText: press(go, 'q', 'KeyQ').defaultPrevented
  };
  assert.deepEqual(observed, {
    bareLetter: false, inTextLetter: true, numpadAdd: true, fKey: true, ctrlLetter: true,
    arrowInText: false, bareLetterOutsideText: true
  });
  assert.deepEqual(keymaps(), ['KeyW:0', 'NumpadAdd:0', 'F4:0', 'KeyE:4', 'KeyQ:0']);
});

test('numpad digits type while NumLock is on unless the entry says numlock', t => {
  const { dom, receive, press, keymaps } = fixture(t);
  const { document } = dom.window;
  receive({ type: 'hello', pages: [{ address: 'main' }] });
  receive(commandPage('main', [
    { code: 'Numpad8', state: 0 }, { code: 'NumpadDecimal', state: 0 }, { code: 'Numpad5', state: 0, numlock: true },
    { code: 'Numpad2', state: 4 }, { code: 'NumpadAdd', state: 0 }
  ]));
  const cmd = document.querySelector('[data-cid="cmd"] input');
  const observed = {
    lockOff8: press(cmd, 'ArrowUp', 'Numpad8', {}, false).defaultPrevented,
    lockOn8: press(cmd, '8', 'Numpad8', {}, true).defaultPrevented,
    lockOnDecimal: press(cmd, '.', 'NumpadDecimal', {}, true).defaultPrevented,
    lockOn5Numlock: press(cmd, '5', 'Numpad5', {}, true).defaultPrevented,
    lockOnCtrl2: press(cmd, '2', 'Numpad2', { ctrlKey: true }, true).defaultPrevented,
    lockOnAdd: press(cmd, '+', 'NumpadAdd', {}, true).defaultPrevented
  };
  assert.deepEqual(observed, {
    lockOff8: true, lockOn8: false, lockOnDecimal: false, lockOn5Numlock: true, lockOnCtrl2: true, lockOnAdd: true
  });
  assert.deepEqual(keymaps(), ['Numpad8:0', 'Numpad5:0', 'Numpad2:4', 'NumpadAdd:0']);
});

test('a captured Enter does not also submit the focused text_input; plain Enter still submits once', t => {
  const { dom, receive, press, keymaps, submits, reachedLater } = fixture(t);
  const { document } = dom.window;
  receive({ type: 'hello', pages: [{ address: 'main' }] });
  receive(commandPage('main', [{ code: 'NumpadEnter', state: 0 }, { code: 'Enter', state: 4 }]));
  const cmd = document.querySelector('[data-cid="cmd"] input');
  press(cmd, 'Enter', 'NumpadEnter');
  press(cmd, 'Enter', 'Enter', { ctrlKey: true });
  assert.equal(submits(), 0);
  assert.deepEqual(reachedLater, []);
  press(cmd, 'Enter', 'Enter');
  assert.equal(submits(), 1);
  assert.deepEqual(keymaps(), ['NumpadEnter:0', 'Enter:4']);
});

test('a pass entry is reported and keeps the key\'s own handling', t => {
  const { dom, receive, press, keymaps, reachedLater } = fixture(t);
  const { document } = dom.window;
  receive({ type: 'hello', pages: [{ address: 'main' }] });
  receive(commandPage('main', [{ code: 'Escape', state: 0, in_text: true, pass: true }]));
  const cmd = document.querySelector('[data-cid="cmd"] input');
  assert.equal(press(cmd, 'Escape', 'Escape').defaultPrevented, false);
  assert.deepEqual(keymaps(), ['Escape:0']);
  assert.deepEqual(reachedLater, ['Escape']);
});

test('keys go only to the focused page, never without a keymap binding, and never under an open dialog', async t => {
  const { dom, receive, press, keymaps } = fixture(t);
  const { document } = dom.window;
  const { HTMLDialogElement } = dom.window;
  HTMLDialogElement.prototype.showModal = function () { this.setAttribute('open', ''); };
  receive({ type: 'hello', pages: [{ address: 'one' }] });
  receive(commandPage('one', [{ code: 'F1', state: 0 }, { code: 'F6', state: 0 }]));
  receive({ type: 'pages', pages: [{ address: 'one' }, { address: 'two' }, { address: 'three' }] });
  receive(commandPage('two', [{ code: 'F7', state: 0 }]));
  receive({ ...commandPage('three', [{ code: 'F8', state: 0 }]), bindings: { cmd: ['submit'] } });
  const [first, second, third] = [...document.querySelectorAll('[data-cid="go"]')];
  const observed = {
    firstF1: press(first, 'F1', 'F1').defaultPrevented,
    otherPageF7: press(first, 'F7', 'F7').defaultPrevented,
    secondF7: press(second, 'F7', 'F7').defaultPrevented,
    otherPageF1: press(second, 'F1', 'F1').defaultPrevented,
    unboundF8: press(third, 'F8', 'F8').defaultPrevented
  };
  receive({ type: 'pages', pages: [{ address: 'one' }, { address: 'two' }, { address: 'three' }, { address: 'modal' }] });
  receive({ type: 'render', page: 'modal', generation: 1, bindings: { root: ['keymap'] },
    facilities: { keymap: [{ code: 'F6', state: 0 }] },
    tree: { type: 'page', cid: 'root', props: { title: 'Modal' }, children: [
      { type: 'dialog', cid: 'notice', props: { title: 'Notice', buttons: [{ id: 'close', label: 'Close' }] }, children: [] }
    ] } });
  await new Promise(resolve => setImmediate(resolve));
  assert.ok(document.querySelector('dialog[open]'));
  observed.underDialog = press(first, 'F6', 'F6').defaultPrevented;
  assert.deepEqual(observed, {
    firstF1: true, otherPageF7: false, secondF7: true, otherPageF1: false, unboundF8: false, underDialog: false
  });
  assert.deepEqual(keymaps(), ['F1:0', 'F7:0']);
});

test('focus_caret places the caret when the focus facility moves into a text field', t => {
  const { dom, receive } = fixture(t);
  const { document } = dom.window;
  receive({ type: 'hello', pages: [{ address: 'main' }] });
  const render = (generation, value, revision, caret) => receive({
    type: 'render', page: 'main', generation, bindings: {},
    facilities: { focus: 'cmd', focus_revision: revision, focus_caret: caret },
    tree: { type: 'page', cid: 'root', props: { title: 'Main' }, children: [
      { type: 'text_input', cid: 'cmd', props: { value } }
    ] }
  });
  render(1, 'look at  closely', 1, 8);
  const cmd = document.querySelector('[data-cid="cmd"] input');
  assert.equal(document.activeElement, cmd);
  assert.deepEqual([cmd.selectionStart, cmd.selectionEnd], [8, 8]);
  render(2, 'go', 2, 500);
  const next = document.querySelector('[data-cid="cmd"] input');
  assert.deepEqual([next.selectionStart, next.selectionEnd], [2, 2]);
});

test('a hidden page neither takes nor swallows a key that a visible page binds', t => {
  const { dom, receive, press, sent } = fixture(t);
  const { document } = dom.window;
  receive({ type: 'hello', pages: [{ address: 'hidden' }] });
  receive({ type: 'pages', pages: [{ address: 'hidden' }, { address: 'shown' }] });
  const hidden = commandPage('hidden', [{ code: 'F1', state: 0 }]);
  hidden.tree.props.presentation = { hidden: true };
  receive(hidden);
  receive(commandPage('shown', [{ code: 'F1', state: 0 }]));
  assert.equal(document.querySelectorAll('.webui-page[hidden]').length, 1);
  document.activeElement?.blur?.();
  assert.equal(press(document.body, 'F1', 'F1').defaultPrevented, true);
  assert.deepEqual(sent.filter(message => message.event === 'keymap').map(message => message.page), ['shown']);
});

test('an open context menu keeps its own keys, arrows included; the command line still gets them after', t => {
  const { dom, receive, press, keymaps } = fixture(t);
  const { document, MouseEvent } = dom.window;
  receive({ type: 'hello', pages: [{ address: 'main' }] });
  receive(commandPage('main', [{ code: 'ArrowDown', state: 0, in_text: true }, { code: 'F1', state: 0 }], {
    children: [
      { type: 'group', cid: 'surface', props: { context_menu: 'menu' } },
      { type: 'group', cid: 'menu', props: { menu: 'context', key: 'menu' }, children: [
        { type: 'button', cid: 'first', props: { label: 'First' } },
        { type: 'button', cid: 'second', props: { label: 'Second' } }
      ] }
    ]
  }));
  document.querySelector('[data-cid="surface"]').dispatchEvent(new MouseEvent('contextmenu', { bubbles: true, clientX: 10, clientY: 10 }));
  const first = document.querySelector('button[data-cid="first"]');
  const second = document.querySelector('button[data-cid="second"]');
  first.focus();
  assert.equal(document.activeElement, first);
  const down = new dom.window.KeyboardEvent('keydown', { key: 'ArrowDown', code: 'ArrowDown', bubbles: true, cancelable: true });
  first.dispatchEvent(down);
  assert.equal(document.activeElement, second, 'ArrowDown moves through the menu');
  press(second, 'F1', 'F1');
  assert.deepEqual(keymaps(), []);
  press(document.querySelector('[data-cid="cmd"] input'), 'ArrowDown', 'ArrowDown');
  assert.deepEqual(keymaps(), ['ArrowDown:0']);
});

test('a character typed with AltGr in a text field types; Ctrl+Alt and AltGr non-characters still reach the page', t => {
  const { dom, receive, press, keymaps } = fixture(t);
  const { document } = dom.window;
  receive({ type: 'hello', pages: [{ address: 'main' }] });
  receive(commandPage('main', [{ code: 'KeyQ', state: 12 }, { code: 'F2', state: 12 }]));
  const cmd = document.querySelector('[data-cid="cmd"] input');
  const go = document.querySelector('button[data-cid="go"]');
  const altGr = { ctrlKey: true, altKey: true, altGraph: true };
  const observed = {
    altGrAt: press(cmd, '@', 'KeyQ', altGr).defaultPrevented,
    altGrF2: press(cmd, 'F2', 'F2', altGr).defaultPrevented,
    ctrlAltQ: press(cmd, 'q', 'KeyQ', { ctrlKey: true, altKey: true }).defaultPrevented,
    altGrOutsideText: press(go, '@', 'KeyQ', altGr).defaultPrevented
  };
  assert.deepEqual(observed, { altGrAt: false, altGrF2: true, ctrlAltQ: true, altGrOutsideText: true });
  assert.deepEqual(keymaps(), ['F2:12', 'KeyQ:12', 'KeyQ:12']);
});

test('a taken key sends no key_release; a pass key, a key not bound and a later plain press still do', t => {
  const { dom, receive, sent } = fixture(t);
  const { document, KeyboardEvent } = dom.window;
  receive({ type: 'hello', pages: [{ address: 'main' }] });
  receive(commandPage('main', [{ code: 'KeyR', state: 4 }, { code: 'KeyP', state: 0, pass: true }], {
    bindings: { root: ['keymap', 'key_press', 'key_release'] }
  }));
  const go = document.querySelector('button[data-cid="go"]');
  const fire = (type, key, code, init = {}) => go.dispatchEvent(new KeyboardEvent(type, { key, code, bubbles: true, cancelable: true, ...init }));
  const events = () => sent.filter(message => message.type === 'event').splice(0).map(message => message.event);
  const during = action => { const before = events().length; action(); return events().slice(before); };
  let reached = 0;
  document.addEventListener('keyup', () => { reached += 1; });

  assert.deepEqual(during(() => {
    fire('keydown', 'r', 'KeyR', { ctrlKey: true });
    fire('keydown', 'r', 'KeyR', { ctrlKey: true, repeat: true });
    fire('keyup', 'r', 'KeyR');
  }), ['keymap']);
  assert.equal(reached, 1, 'other listeners still see the release');
  assert.deepEqual(during(() => { fire('keydown', 'r', 'KeyR'); fire('keyup', 'r', 'KeyR'); }), ['key_press', 'key_release']);
  assert.deepEqual(during(() => { fire('keydown', 'p', 'KeyP'); fire('keyup', 'p', 'KeyP'); }), ['keymap', 'key_press', 'key_release']);
  // The modifier is let go first: the repeats are plain presses, so the release follows them.
  assert.deepEqual(during(() => {
    fire('keydown', 'r', 'KeyR', { ctrlKey: true });
    fire('keydown', 'r', 'KeyR', { repeat: true });
    fire('keydown', 'r', 'KeyR', { repeat: true });
    fire('keyup', 'r', 'KeyR');
  }), ['keymap', 'key_press', 'key_press', 'key_release']);
  // The modifier comes down late: the page saw the press, so it gets the release.
  assert.deepEqual(during(() => {
    fire('keydown', 'r', 'KeyR');
    fire('keydown', 'r', 'KeyR', { ctrlKey: true, repeat: true });
    fire('keyup', 'r', 'KeyR');
  }), ['key_press', 'key_release']);
  // The modifier goes up and comes back down within one hold.
  assert.deepEqual(during(() => {
    fire('keydown', 'r', 'KeyR', { ctrlKey: true });
    fire('keydown', 'r', 'KeyR', { repeat: true });
    fire('keydown', 'r', 'KeyR', { ctrlKey: true, repeat: true });
    fire('keyup', 'r', 'KeyR');
  }), ['keymap', 'key_press', 'key_release']);
  // Every hold of one to five keydowns, each with or without the modifier:
  // the page gets key_release exactly when it got a key_press.
  for (let length = 1; length <= 5; length += 1) {
    for (let mask = 0; mask < 2 ** length; mask += 1) {
      const held = Array.from({ length }, (_unused, index) => Boolean(mask & (1 << index)));
      const seen = during(() => {
        held.forEach((ctrlKey, index) => fire('keydown', 'r', 'KeyR', { ctrlKey, repeat: index > 0 }));
        fire('keyup', 'r', 'KeyR');
      });
      assert.equal(seen.includes('key_release'), seen.includes('key_press'), `hold ${held.map(ctrl => (ctrl ? 'C' : '-')).join('')}: ${seen}`);
      assert.equal(seen.filter(name => name === 'key_release').length <= 1, true);
    }
  }
  // The release went to another window: the next press starts clean.
  assert.deepEqual(during(() => {
    fire('keydown', 'r', 'KeyR', { ctrlKey: true });
    fire('keydown', 'r', 'KeyR');
    fire('keyup', 'r', 'KeyR');
  }), ['keymap', 'key_press', 'key_release']);
});
