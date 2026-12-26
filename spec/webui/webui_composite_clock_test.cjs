// Time-driven composite layers (sweep, countdown, shown_from/shown_until) change
// by the browser clock without a render. The clock and timers here are fakes,
// so every step is deterministic; the real animation runs in the engine spec.
const { test } = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const { JSDOM } = require('jsdom');
const { browserAssets } = require('./webui_assets_fixture.cjs');

const T0 = 1_700_000_000_000;

function fixture(t) {
  const root = path.resolve(__dirname, '../../lib/webui/assets');
  const dom = new JSDOM(fs.readFileSync(path.join(root, 'index.html'), 'utf8'), {
    url: 'http://127.0.0.1/', runScripts: 'outside-only', pretendToBeVisual: true
  });
  t.after(() => dom.window.close());
  const listeners = {};
  dom.window.WebSocket = class { static OPEN = 1; readyState = 1; addEventListener(name, callback) { listeners[name] = callback; } send() {} };
  for (const asset of browserAssets()) dom.window.eval(asset.source);
  // A fake clock: Date.now and window.setTimeout only move when the test advances them.
  // As in a browser, a delay that does not fit 32 bits fires at once.
  let now = T0, ids = 0, armed = 0;
  let pending = [];
  dom.window.Date.now = () => now;
  dom.window.setTimeout = (callback, delay) => {
    // A timer that spins must fail its test, not hang it.
    if ((armed += 1) > 5000) throw new Error('timers are spinning');
    pending.push({ id: ids += 1, at: now + (delay > 2_147_483_647 ? 1 : delay), callback });
    return ids;
  };
  dom.window.clearTimeout = id => { pending = pending.filter(timer => timer.id !== id); };
  const advance = ms => {
    const until = now + ms;
    for (;;) {
      const due = pending.filter(timer => timer.at <= until).sort((a, b) => a.at - b.at)[0];
      if (!due) break;
      pending = pending.filter(timer => timer !== due);
      now = due.at;
      due.callback();
    }
    now = until;
  };
  const page = { controls: new Map(), bindings: {}, submissions: {} };
  const render = layers => {
    const surface = dom.window.LichWebUI.render(page, { type: 'composite', cid: 'clock', props: { width: 32, height: 32, layers } });
    dom.window.document.body.replaceChildren(surface);
    return surface;
  };
  const receive = message => listeners.message({ data: JSON.stringify(message) });
  return { dom, render, advance, receive, pending: () => pending.length, armed: () => armed };
}

test('a countdown label shows whole seconds left, ticking on each second, then its own text', t => {
  const { render, advance } = fixture(t);
  const label = render([{ kind: 'label', x: 0, y: 0, text: 'Ready', countdown: { end: T0 + 3500 } }])
    .querySelector('.composite-label');
  const seen = [label.textContent];
  // Sample just either side of each whole second before the end.
  for (const step of [400, 200, 800, 200, 800, 200, 800, 200]) {
    advance(step);
    seen.push(label.textContent);
  }
  // 3.5 s left rounds up to 4; each digit lasts one second, counted from the end.
  assert.deepEqual(seen, ['4', '4', '3', '3', '2', '2', '1', '1', 'Ready']);
});

test('a compact countdown shows the largest unit, rounded up, and steps down through them', t => {
  const { render, advance } = fixture(t);
  const surface = render([
    { kind: 'label', x: 0, y: 0, text: '', countdown: { end: T0 + 7_200_000 + 1, format: 'compact' } },
    { kind: 'label', x: 0, y: 20, text: '', countdown: { end: T0 + 61_000, format: 'compact' } },
    { kind: 'label', x: 0, y: 40, text: 'done', countdown: { end: T0 + 1_500, format: 'compact' } }
  ]);
  const read = () => [...surface.querySelectorAll('.composite-label')].map(label => label.textContent);
  // 2 h and a millisecond rounds up to 3h; 61 s to 2m; 1.5 s to 2s.
  assert.deepEqual(read(), ['3h', '2m', '2s']);
  // Each wakes just past a whole second.
  advance(1_001);
  assert.deepEqual(read(), ['2h', '1m', '1s']);
  advance(1_000);
  assert.deepEqual(read(), ['2h', '59s', 'done']);
});

test('a compact countdown crossing an hour goes from 1h to 59m, never 60m', t => {
  const { render, advance } = fixture(t);
  const label = render([{ kind: 'label', x: 0, y: 0, text: '', countdown: { end: T0 + 3_600_500, format: 'compact' } }])
    .querySelector('.composite-label');
  const seen = [label.textContent];
  // Sampled mid-second: 3601 s left, then 3600, 3599, 3541 and 3540.
  for (const step of [1_000, 1_000, 58_000, 1_000]) {
    advance(step);
    seen.push(label.textContent);
  }
  assert.deepEqual(seen, ['2h', '1h', '1h', '1h', '59m']);
});

test('a countdown already past its end shows the text and arms no timer', t => {
  const { render, pending } = fixture(t);
  const label = render([{ kind: 'label', x: 0, y: 0, text: 'Ready', countdown: { end: T0 - 1 } }])
    .querySelector('.composite-label');
  assert.equal(label.textContent, 'Ready');
  assert.equal(pending(), 0);
});

test('shown_from and shown_until hide a layer outside its window and switch on time', t => {
  const { render, advance } = fixture(t);
  const surface = render([
    { kind: 'image', src: '/files/ring.png', x: 0, y: 0, shown_from: T0 + 1000, shown_until: T0 + 2000 },
    { kind: 'label', x: 0, y: 0, text: 'Idle', shown_from: T0 + 2000 },
    { kind: 'bar', x: 0, y: 0, w: 10, h: 2, value: 0.5, shown_until: T0 + 1000 }
  ]);
  const image = surface.querySelector('.composite-image');
  const label = surface.querySelector('.composite-label');
  const bar = surface.querySelector('.composite-bar');
  const visible = () => [image, label, bar].map(element => element.style.visibility !== 'hidden');
  assert.deepEqual(visible(), [false, false, true]);
  advance(999);
  assert.deepEqual(visible(), [false, false, true]);
  advance(2);
  assert.deepEqual(visible(), [true, false, false]);
  advance(1000);
  assert.deepEqual(visible(), [false, true, false]);
});

test('layers without clock fields arm no timer and keep their plain masks', t => {
  const { render, pending } = fixture(t);
  const surface = render([
    { kind: 'image', src: '/files/body.png', mask: '/files/wound.png', x: 0, y: 0 },
    { kind: 'label', x: 0, y: 0, text: 'Plain' },
    { kind: 'bar', x: 0, y: 0, w: 10, h: 2, value: 0.5 }
  ]);
  assert.equal(pending(), 0);
  const image = surface.querySelector('.composite-image');
  assert.equal(image.classList.contains('composite-sweep'), false);
  assert.match(image.style.maskImage, /wound\.png/);
  assert.doesNotMatch(image.style.maskImage, /conic-gradient/);
  assert.equal(surface.querySelector('.composite-label').style.visibility, '');
});

test('timers stop once their element leaves the page', t => {
  const { render, advance, pending } = fixture(t);
  const layers = [
    { kind: 'label', x: 0, y: 0, text: 'Ready', countdown: { end: T0 + 5000 } },
    { kind: 'bar', x: 0, y: 0, w: 10, h: 2, value: 0.5, shown_from: T0 + 3000 }
  ];
  const first = render(layers);
  const oldLabel = first.querySelector('.composite-label');
  const oldBar = first.querySelector('.composite-bar');
  assert.equal(pending(), 2);
  const next = render(layers);
  assert.equal(oldLabel.isConnected, false);
  advance(1500);
  // The replaced countdown woke once, saw it was detached and stopped; the new one
  // ticks on. Both bar windows still wait for T0 + 3000.
  assert.equal(oldLabel.textContent, '5');
  assert.equal(next.querySelector('.composite-label').textContent, '4');
  assert.equal(pending(), 3);
  advance(2000);
  assert.equal(oldBar.style.visibility, 'hidden');
  assert.equal(next.querySelector('.composite-bar').style.visibility, '');
  advance(10_000);
  assert.equal(pending(), 0);
});

test('a render takes its timers with it, however far off they were due', t => {
  const { receive, pending } = fixture(t);
  receive({ type: 'hello', pages: [{ address: 'clock' }] });
  const before = pending();
  const tree = layers => ({ type: 'page', cid: 'root', props: {}, children: [
    { type: 'composite', cid: 'clock', props: { width: 32, height: 32, layers } }
  ] });
  const hours = 3 * 3_600_000;
  for (let generation = 1; generation <= 20; generation += 1) {
    receive({ type: 'render', page: 'clock', generation, tree: tree([
      { kind: 'image', src: '/files/ring.png', x: 0, y: 0, shown_until: T0 + hours },
      { kind: 'label', x: 0, y: 0, text: 'Ready', countdown: { end: T0 + hours }, shown_from: T0 - 1000, shown_until: T0 + hours }
    ]) });
    assert.equal(pending() - before, 3, `render ${generation}`);
  }
  receive({ type: 'render', page: 'clock', generation: 21, tree: tree([{ kind: 'label', x: 0, y: 0, text: 'Plain' }]) });
  assert.equal(pending(), before);
});

test('a boundary further off than a browser timer can wait still switches on time, without spinning', t => {
  const { render, advance, armed } = fixture(t);
  const days = 86_400_000;
  const bar = render([{ kind: 'bar', x: 0, y: 0, w: 10, h: 2, value: 0.5, shown_until: T0 + 60 * days }]).querySelector('.composite-bar');
  advance(60 * days - 1);
  assert.equal(bar.style.visibility, '');
  assert.equal(armed(), 3);
  advance(3);
  assert.equal(bar.style.visibility, 'hidden');
});

test('a sweep image animates --lich-sweep from where the clock is now', t => {
  const { render, advance } = fixture(t);
  advance(1500);
  const image = render([{ kind: 'image', src: '/files/ring.png', x: 0, y: 0, sweep: { start: T0, end: T0 + 4000 } }])
    .querySelector('.composite-image');
  assert.equal(image.classList.contains('composite-sweep'), true);
  assert.equal(image.style.animationDuration, '4000ms');
  // A negative delay starts the animation 1.5 s in, so a redraw resumes where it was.
  assert.equal(image.style.animationDelay, '-1500ms');
  assert.match(image.style.maskImage, /^conic-gradient\(#000 calc\(var\(--lich-sweep\) \* 360deg/);
});

test('a counter-clockwise sweep empties from the other side', t => {
  const { render } = fixture(t);
  const image = render([{ kind: 'image', src: '/files/ring.png', x: 0, y: 0, sweep: { start: T0, end: T0 + 2000, clockwise: false } }])
    .querySelector('.composite-image');
  assert.equal(image.style.animationDelay, '0ms');
  assert.match(image.style.maskImage, /conic-gradient\(transparent calc\(\(1 - var\(--lich-sweep\)\) \* 360deg/);
});

test('a tinted sweep keeps its tint mask and intersects the sector with it', t => {
  const { render } = fixture(t);
  const image = render([{ kind: 'image', src: '/files/ring.png', x: 0, y: 0, tint: { tone: 'warning' },
    sweep: { start: T0, end: T0 + 2000 } }]).querySelector('.composite-image');
  assert.match(image.style.backgroundImage, /ring\.png/);
  assert.match(image.style.maskImage, /ring\.png/);
  assert.match(image.style.maskImage, /ring\.png.*conic-gradient/);
  assert.equal(image.style.maskSize, "100% 100%, 100% 100%");
  assert.equal(image.style.maskComposite, "intersect");
});

test('a sweep pins its CSS animation to the moment its delay was measured', async t => {
  const { dom, render } = fixture(t);
  dom.window.performance.now = () => 4321;
  const image = render([{ kind: 'image', src: '/files/ring.png', x: 0, y: 0, sweep: { start: T0, end: T0 + 2000 } }])
    .querySelector('.composite-image');
  const sweep = { animationName: 'lich-sweep', startTime: null };
  const other = { animationName: 'other', startTime: null };
  image.getAnimations = () => [sweep, other];
  await new Promise(resolve => dom.window.requestAnimationFrame(resolve));
  assert.equal(sweep.startTime, 4321);
  assert.equal(other.startTime, null);
});
