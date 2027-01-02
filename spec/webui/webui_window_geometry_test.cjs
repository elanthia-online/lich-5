// Exercise the shipped geometry helper with measured window values. No DOM
// package is required; full layout is checked in the actual browser fixture.
const { test } = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const { fixture: rendererFixture } = require('./webui_renderer_fixture.cjs');

// Slice a private helper out of app.js, failing by marker name when the
// helper layout changes rather than evaluating a wrong or empty slice.
function helperSource(source, start, end) {
  const from = source.indexOf(start);
  assert.notEqual(from, -1, `app.js start marker not found: ${JSON.stringify(start)}`);
  const to = source.indexOf(end);
  assert.notEqual(to, -1, `app.js end marker not found: ${JSON.stringify(end)}`);
  assert.ok(to > from, `app.js end marker ${JSON.stringify(end)} precedes start marker ${JSON.stringify(start)}`);
  return source.slice(from, to);
}

function fixture(content = true) {
  const source = fs.readFileSync(path.join(__dirname, '../../lib/webui/assets/app.js'), 'utf8');
  const handlers = new Map();
  const intervals = new Set();
  const waits = [];
  const sent = [];
  const resized = [];
  const window = { innerWidth: 196, innerHeight: 220, outerWidth: 196, outerHeight: 254,
    screenX: 20, screenY: 30,
    resizeTo: (w, h) => resized.push([w, h]),
    addEventListener: (name, callback) => handlers.set(name, callback),
    removeEventListener: (name, callback) => { if (handlers.get(name) === callback) handlers.delete(name); },
    setInterval: callback => { intervals.add(callback); return callback; },
    clearInterval: callback => intervals.delete(callback),
    setTimeout: callback => waits.push(callback) };
  const context = vm.createContext({ window, nextRequest: 0,
    emit: (page, component, event, payload) => sent.push(JSON.parse(payload.value)) });
  vm.runInContext(helperSource(source, '  function windowGeometry(', '  function node('), context);
  const page = {};
  const component = { props: { value: JSON.stringify({ width: 196, height: 254 }) } };
  const render = () => context.trackWindowGeometry(page, component, content);
  render();
  return { window, page, context, render, handlers, intervals, waits, sent, resized };
}

test('restores content size plus measured decorations only once', () => {
  const f = fixture();
  assert.deepEqual(f.resized, [[196, 288]]);
  f.window.innerWidth = 240;
  f.window.innerHeight = 300;
  f.handlers.get('resize')();
  assert.deepEqual(f.sent.at(-1), { width: 240, height: 300, position: [20, 30] });
  f.render();
  assert.equal(f.resized.length, 1);
  f.handlers.get('resize')();
  assert.equal(f.sent.length, 1, 'render does not reset measurement deduplication');
  assert.equal(f.intervals.size, 1, 'render replaces the old poller');
});

test('records a move between renders and removes observers on page close', () => {
  const f = fixture();
  f.page.reportGeometry();
  f.window.screenX = 100;
  f.render();
  [...f.intervals][0]();
  assert.deepEqual(f.sent.at(-1).position, [100, 30]);
  f.context.stopWindowGeometry(f.page);
  assert.equal(f.intervals.size, 0);
  assert.equal(f.handlers.size, 0);
});

test('launcher geometry retains outer-size semantics without resizing the window', () => {
  const f = fixture(false);
  f.page.reportGeometry();
  assert.deepEqual(f.resized, []);
  assert.deepEqual(f.sent.at(-1), { width: 196, height: 254, position: [20, 30] });
});

// The whole renderer with a launcher-shaped page: one hidden geometry field
// bound to change, and the configure binding every page root is rendered with.
// Timers are captured so a test decides when they fire.
function launcher(...controls) {
  const f = rendererFixture(null);
  const polls = [];
  const timers = [];
  f.window.setTimeout = callback => { timers.push(callback); return timers.length; };
  f.window.setInterval = callback => { polls.push(callback); return polls.length; };
  f.receive({ type: 'hello', pages: [{ address: 'launcher' }] });
  const cid = 'root/text_input:window-geometry';
  const frame = generation => f.receive({ type: 'render', page: 'launcher', generation,
    bindings: { root: ['configure'], [cid]: ['change'] }, submissions: {},
    tree: { type: 'page', cid: 'root', props: { title: 'Launcher' }, children: [
      { type: 'text_input', cid, props: { value: '{}', hidden: true } }, ...controls] } });
  const reports = () => f.sent.filter(message => message.cid === cid && message.event === 'change');
  const refuse = (report, generation, reason = 'stale_generation') => f.receive({ type: 'refusal', reason, generation,
    page: 'launcher', cid, event: 'change', request: report.request });
  return { f, frame, reports, refuse, poll: () => polls.at(-1)(), move: x => { f.window.screenX = x; },
    wait: () => timers.splice(0).forEach(callback => callback()),
    root: () => f.elements.pages.children[0],
    // A pointer press holds the next render; a window blur plus timers ends it.
    hold: () => f.elements.pages.children[0].listeners.pointerdown({}),
    release: () => { f.windowEvents.blur({ type: 'blur' }); timers.splice(0).forEach(callback => callback()); } };
}

test('a geometry report refused as stale is sent again against the shown tree', () => {
  const l = launcher();
  l.frame(1);
  l.move(300);
  l.poll();
  assert.equal(l.reports().length, 1);
  assert.equal(l.reports()[0].generation, 1);
  // The server replaced the tree while the report was in flight: the new
  // tree arrives first, then the refusal naming it.
  l.frame(2);
  l.refuse(l.reports()[0], 2);
  assert.equal(l.reports().length, 2, 'the refused position is reported again at once');
  assert.equal(l.reports()[1].generation, 2);
  assert.deepEqual(JSON.parse(l.reports()[1].payload.value).position, [300, 0]);
  l.poll();
  assert.equal(l.reports().length, 2, 'an accepted report is not repeated');
  assert.equal(l.f.elements.notifications.children.length, 0);
});

test('a stale geometry refusal that precedes its tree is reported again by the next poll', () => {
  const l = launcher();
  l.frame(1);
  l.move(300);
  l.poll();
  l.refuse(l.reports()[0], 2);
  assert.equal(l.reports().length, 1, 'nothing is sent against the tree already replaced');
  l.frame(2);
  l.poll();
  assert.equal(l.reports().length, 2);
  assert.equal(l.reports()[1].generation, 2);
  assert.deepEqual(JSON.parse(l.reports()[1].payload.value).position, [300, 0]);
});

test('only a stale refusal of the latest geometry report sends it again', () => {
  const l = launcher();
  l.frame(1);
  l.move(300);
  l.poll();
  l.frame(2);
  l.move(400);
  l.poll();
  assert.equal(l.reports().length, 2);
  // The first report was superseded by one the server took.
  l.refuse(l.reports()[0], 2);
  l.poll();
  assert.equal(l.reports().length, 2, 'a superseded report is not revived');
  // A refusal the server did evaluate is final: no report loop.
  l.move(500);
  l.poll();
  l.refuse(l.reports()[2], 2, 'payload');
  l.poll();
  assert.equal(l.reports().length, 3, 'an evaluated refusal is not retried');
});

test('no geometry report is sent against a tree while a newer render is held', () => {
  const l = launcher();
  l.frame(1);
  l.move(300);
  l.poll();
  assert.equal(l.reports().length, 1);
  assert.equal(l.reports()[0].generation, 1);
  const shown = l.root();
  l.hold();
  l.frame(2);
  assert.equal(l.root(), shown, 'the newer render is held, so generation 1 is still shown');
  l.refuse(l.reports()[0], 2);
  for (let i = 0; i < 4; i += 1) l.poll();
  assert.equal(l.reports().length, 1, 'polls during the hold send nothing');
  l.release();
  assert.notEqual(l.root(), shown, 'the held render is installed when the hold ends');
  l.poll();
  assert.equal(l.reports().length, 2, 'one report once the held tree is shown');
  assert.equal(l.reports()[1].generation, 2);
  assert.deepEqual(JSON.parse(l.reports()[1].payload.value).position, [300, 0]);
  l.poll();
  assert.equal(l.reports().length, 2);
});

const descendants = node => [node, ...(node.children || []).flatMap(descendants)];
const closingHolds = {
  'a select hold': {
    control: { type: 'select', cid: 'choice', props: { value: 'last', options: [
      { value: 'first', label: 'First' }, { value: 'last', label: 'Last' }] } },
    start: l => {
      const select = descendants(l.root()).find(node => node.tagName === 'select');
      select.closest = selector => (selector === 'select' ? select : null);
      l.f.documentEvents.pointerdown({ button: 0, target: select });
    }
  },
  'a column drag': {
    control: { type: 'table', cid: 'grid', props: { selection: 'single', selected: [],
      columns: [{ key: 'name', label: 'Name', resizable: true }], rows: [{ key: 'a', cells: { name: 'A' } }] } },
    start: l => descendants(l.root()).find(node => node.className === 'webui-column-resize')
      .listeners.pointerdown({ button: 0, clientX: 10, pointerId: 1, preventDefault() {}, stopPropagation() {} })
  }
};

for (const [name, { control, start }] of Object.entries(closingHolds)) {
  test(`page hide during ${name} reports the last position against the held tree`, () => {
    const l = launcher(control);
    l.frame(1);
    l.poll();
    const shown = l.root();
    start(l);
    l.frame(2);
    assert.equal(l.root(), shown, 'the newer render is held');
    l.move(300);
    l.poll();
    assert.equal(l.reports().length, 1, 'the move is not reported during the hold');
    l.f.windowEvents.pagehide({ type: 'pagehide' });
    assert.notEqual(l.root(), shown, 'page hide installs the held tree');
    assert.equal(l.reports().length, 2);
    assert.equal(l.reports()[1].generation, 2);
    assert.deepEqual(JSON.parse(l.reports()[1].payload.value).position, [300, 0]);
  });
}

// A window whose moves the test decides to honour or drop, on one display.
function placed(position, { size = [840, 680], screen = {}, content = false, ignored = 0, native } = {}) {
  const f = fixture(content);
  f.context.stopWindowGeometry(f.page);
  delete f.page.titleChecked;
  f.waits.length = 0;
  const moves = [];
  Object.assign(f.window, { lichNativeWindow: native, screenX: position[0], screenY: position[1], outerWidth: size[0], outerHeight: size[1],
    screen: { availLeft: 0, availTop: 0, availWidth: 1920, availHeight: 1040, ...screen },
    moveTo: (x, y) => { moves.push([x, y]); if (moves.length > ignored) Object.assign(f.window, { screenX: x, screenY: y }); } });
  f.render();
  return { f, moves, poll: () => [...f.intervals][0](), wait: () => f.waits.splice(0).forEach(callback => callback()) };
}

test('a launcher whose title bar no display shows is moved back onto one', () => {
  for (const [position, expected] of [
    [[5000, 4000], [1080, 360]], [[-3000, 200], [0, 200]], [[200, -600], [200, 0]],
    [[1890, 100], [1080, 100]], [[100, -40], [100, 0]], [[100, 1030], [100, 360]],
  ]) {
    const p = placed(position);
    assert.deepEqual(p.moves, [expected], `from ${position}`);
    p.wait();
    p.wait();
    p.poll();
    assert.equal(p.moves.length, 1, 'one move is enough');
    assert.deepEqual(p.f.sent.at(-1).position, expected, 'the corrected position is the one saved');
  }
});

test('a launcher with a reachable title bar keeps its saved position', () => {
  const options = [[[200, 150]], [[-8, -8]], [[1400, 900]], [[-700, 100]],
    [[-1500, 200], { screen: { availLeft: -1920 } }], [[200, -900], { screen: { availTop: -1080 } }]];
  for (const [position, settings] of options) {
    const p = placed(position, settings);
    p.wait();
    assert.deepEqual(p.moves, [], `at ${position}`);
  }
});

test('a window larger than the display keeps its title bar on it', () => {
  assert.deepEqual(placed([5000, 4000], { size: [3000, 2000] }).moves, [[0, 0]]);
});

test('a dropped move is tried again a bounded number of times', () => {
  const late = placed([5000, 4000], { ignored: 1 });
  late.wait();
  late.wait();
  assert.equal(late.moves.length, 2);
  assert.equal(late.f.window.screenX, 1080);
  const never = placed([5000, 4000], { ignored: 99 });
  for (let i = 0; i < 20; i += 1) never.wait();
  assert.equal(never.moves.length, 6, 'the first render and five checks');
});

test('a launcher the user moves away after opening is left alone', () => {
  const p = placed([200, 150]);
  p.wait();
  p.f.window.screenX = 5000;
  p.wait();
  p.f.render();
  p.wait();
  assert.deepEqual(p.moves, []);
});

test('a script window is never moved by the launcher check', () => {
  const p = placed([5000, 4000], { content: true });
  p.wait();
  assert.deepEqual(p.moves, []);
});

// Lich's macOS window measures positions from the primary display; WebKit
// measures availTop from the top of the display the window is on.
test('a launcher in the native macOS window is never moved by the page', () => {
  for (const [position, screen] of [
    [[300, 1150], { availTop: 30, availHeight: 1050 }], [[100, -900], { availTop: 30, availHeight: 1050 }],
    [[2000, -300], { availLeft: 1512, availTop: 30, availWidth: 2560, availHeight: 1410 }],
  ]) {
    const p = placed(position, { screen, native: { monitors: [] } });
    p.wait();
    p.poll();
    assert.deepEqual(p.moves, [], `at ${position}`);
    assert.deepEqual(p.f.sent.at(-1).position, position, 'the restored position is the one saved');
  }
});

const DISPLAY = { availLeft: 0, availTop: 0, availWidth: 1920, availHeight: 1040, width: 1920, height: 1080 };

// The whole renderer with a script-shaped page on one display. Timers are captured
// by delay so a test decides when they fire. The first `ignored` moves are dropped,
// as a window that is still opening can do.
function scriptWindow({ launch = [300, 200], position = launch, screen = {}, ignored = 0, native } = {}) {
  const f = rendererFixture(null), moves = [], waits = [];
  let poll;
  Object.assign(f.window, { lichNativeWindow: native, screen: { ...DISPLAY, ...screen },
    moveTo: (x, y) => { moves.push([x, y]); if (moves.length > ignored) Object.assign(f.window, { screenX: x, screenY: y }); },
    setInterval: callback => { poll = callback; return 1; },
    setTimeout: (callback, delay) => { if (delay === 500) waits.push(callback); return 1; } });
  const at = (x, y) => Object.assign(f.window, { screenX: x, screenY: y });
  at(...launch);
  f.receive({ type: 'hello', pages: [{ address: 'map' }] });
  const render = generation => {
    f.receive({ type: 'render', page: 'map', generation, bindings: { root: ['configure'] }, submissions: {},
      tree: { type: 'page', cid: 'root', props: { title: 'Map', ...(position ? { position } : {}) }, children: [] } });
    f.frame();
  };
  render(1);
  return { f, at, moves, render, poll: () => poll(), wait: () => waits.splice(0).forEach(callback => callback()),
    waiting: () => waits.length, saved: () => f.sent.filter(message => message.event === 'configure').at(-1)?.payload.position };
}

// Where Windows parks a minimized window, at 100% and at 125% scaling.
for (const parked of [-32000, -25600]) {
  // The move can be seen before the page is told it is hidden.
  for (const hidden of [true, false]) {
    test(`a script window minimized to ${parked} keeps its last position (page hidden: ${hidden})`, () => {
      const w = scriptWindow();
      w.poll();
      w.at(640, 360);
      w.poll();
      w.at(parked, parked);
      w.f.document.hidden = hidden;
      w.poll();
      w.f.windowEvents.resize({ type: 'resize' });
      w.render(2);
      w.f.windowEvents.pagehide({ type: 'pagehide' });
      assert.deepEqual(w.saved(), [640, 360]);
      w.at(700, 400);
      w.poll();
      assert.deepEqual(w.saved(), [700, 400], 'reports resume when the window is restored');
    });
  }

  test(`the launcher minimized to ${parked} keeps its last position`, () => {
    const l = launcher();
    l.f.window.screen = { ...DISPLAY };
    l.frame(1);
    l.move(300);
    l.poll();
    Object.assign(l.f.window, { screenX: parked, screenY: parked });
    l.poll();
    l.f.windowEvents.pagehide({ type: 'pagehide' });
    assert.deepEqual(JSON.parse(l.reports().at(-1).payload.value).position, [300, 0]);
  });
}

// Rendered as the launcher is in production, where trackPageGeometry replaces the
// launcher's own geometry poll in the same render.
for (const [name, first, ignored] of [
  ['whose first move is dropped', [5000, 4000], 1],
  ['that is placed only after its first render', [300, 200], 0]
]) {
  test(`a launcher ${name} is brought back`, () => {
    const l = launcher(), moves = [];
    const at = (x, y) => Object.assign(l.f.window, { screenX: x, screenY: y });
    l.f.window.screen = { ...DISPLAY };
    l.f.window.moveTo = (x, y) => { moves.push([x, y]); if (moves.length > ignored) at(x, y); };
    at(...first);
    l.frame(1);
    at(5000, 4000);
    l.frame(2);
    l.poll();
    l.wait();
    assert.deepEqual([l.f.window.screenX, l.f.window.screenY], [1120, 410]);
    l.wait(); // The next check finds the title bar and ends the retries.
    const made = moves.length;
    at(5000, 4000);
    l.wait();
    l.frame(3);
    l.wait();
    assert.equal(moves.length, made, 'a launcher moved after opening is left alone');
  });
}

test('a window that is covered, partly off, over a taskbar or on another display is still reported', () => {
  for (const [name, position, screen] of [
    ['partly off the left', [-790, 200]], ['partly off the bottom', [300, 1030]], ['over a bottom taskbar', [300, 1045]],
    ['over a left taskbar', [-760, 200], { availLeft: 60, availWidth: 1860, availHeight: 1080 }],
    ['on a left-hand display', [-1500, 200], { availLeft: -1920 }], ['on a display above', [200, -900], { availTop: -1080 }]
  ]) {
    const w = scriptWindow({ screen });
    w.f.document.hidden = true; // Browsers hide a page that another window covers.
    w.at(...position);
    w.poll();
    assert.deepEqual(w.saved(), position, name);
  }
});

test('a script window opened where no display shows it is brought back', () => {
  for (const [launch, expected] of [[[-32000, -32000], [0, 0]], [[2500, 300], [1120, 300]], [[200, -700], [200, 0]]]) {
    // The render moves it to its position again; that move is dropped or changes nothing.
    const w = scriptWindow({ launch, ignored: 1 });
    w.poll();
    assert.equal(w.saved(), undefined, 'the unreachable position is not reported');
    for (let generation = 2; generation < 6; generation += 1) w.render(generation);
    assert.equal(w.waiting(), 1, 'renders neither restart nor repeat the check');
    w.wait();
    assert.deepEqual(w.moves, [launch, expected]);
    w.poll();
    assert.deepEqual(w.saved(), expected, 'the corrected position is the one saved');
    w.wait();
    w.at(5000, 4000);
    w.wait();
    assert.equal(w.moves.length, 2, 'a window moved after opening is left alone');
  }
});

test('a script window is moved a bounded number of times', () => {
  const w = scriptWindow({ launch: [5000, 4000], ignored: 99 });
  for (let i = 0; i < 20; i += 1) w.wait();
  assert.equal(w.moves.length, 6, 'the first render and five checks');
});

test('a script window is not checked without a position, or when its title bar can be reached', () => {
  const reachable = scriptWindow({ launch: [-700, 100] });
  reachable.wait();
  assert.deepEqual(reachable.moves, [[-700, 100]], 'only the move the script asked for');
  assert.equal(reachable.waiting(), 0);
  assert.equal(scriptWindow({ position: null }).waiting(), 0);
});

test('a script window in the native macOS window is neither checked nor silenced', () => {
  const w = scriptWindow({ launch: [2000, -1300], screen: { availLeft: 1512, availTop: 30, availHeight: 1050 },
    native: { monitors: [], present() {} } });
  assert.equal(w.waiting(), 0);
  w.poll();
  assert.deepEqual(w.saved(), [2000, -1300]);
});
