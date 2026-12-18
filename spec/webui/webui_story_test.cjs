// Story windows keep one element per page and cid across renders: lines are
// appended by serial, a viewer missing lines asks for history, scrolling back
// splits off the live lines, and link clicks reach the owner.
const { test } = require('node:test');
const assert = require('node:assert/strict');
const { measuredDomFixture } = require('./webui_measured_dom_fixture.cjs');

const LINE_PX = 16;
const VIEW_PX = 160;

// jsdom has no layout: give the story panes a fixed height, a scroll height
// from their line count, and a clamped scrollTop so scrolling can be observed.
function storyFixture(t) {
  const f = measuredDomFixture();
  t.after(() => f.dom.window.close());
  const { HTMLElement } = f.dom.window;
  // The fixture queues frames itself; a cancelled glide finds no animation when its frame runs.
  f.dom.window.cancelAnimationFrame = () => {};
  const pane = element => element.classList.contains('webui-story-main') || element.classList.contains('webui-story-live');
  const tops = new WeakMap();
  const define = (name, get, set) => {
    const original = Object.getOwnPropertyDescriptor(f.dom.window.Element.prototype, name) ||
      Object.getOwnPropertyDescriptor(HTMLElement.prototype, name);
    Object.defineProperty(HTMLElement.prototype, name, {
      configurable: true,
      get() { return pane(this) ? get.call(this) : original.get.call(this); },
      set(value) { if (pane(this) && set) set.call(this, value); else original.set?.call(this, value); }
    });
  };
  define('clientHeight', () => VIEW_PX);
  define('scrollHeight', function () { return Math.max(VIEW_PX, this.querySelectorAll('.webui-story-line').length * LINE_PX); });
  define('scrollTop', function () { return tops.get(this) || 0; }, function (value) {
    tops.set(this, Math.min(Math.max(0, value), Math.max(0, this.scrollHeight - this.clientHeight)));
  });
  HTMLElement.prototype.getClientRects = function () { return this.isConnected ? [{ width: 400, height: VIEW_PX }] : []; };
  f.receive({ type: 'hello', pages: [{ address: 'story' }] });
  let generation = 0;
  f.render = (props, bindings = ['link']) => f.receive({
    type: 'render', page: 'story', generation: ++generation, resume: `resume-${generation}`,
    bindings: { feed: bindings }, submissions: {},
    tree: { type: 'page', cid: 'root', props: { title: 'Story', bare: true }, children: [
      { type: 'story', cid: 'feed', props: { serial: 0, max_lines: 2000, split: true, split_at: 0.6, live_lines: 120, ...props } }
    ] }
  });
  f.story = () => f.dom.window.document.querySelector('.webui-story');
  f.main = () => f.story().querySelector('.webui-story-main');
  f.texts = () => [...f.main().querySelectorAll('.webui-story-line')].map(row => row.textContent);
  f.events = name => f.sent.filter(message => message.type === 'event' && message.event === name);
  f.wheel = deltaY => f.story().dispatchEvent(new f.dom.window.WheelEvent('wheel', { deltaY, bubbles: true, cancelable: true }));
  return f;
}

const lines = (from, count) => Array.from({ length: count }, (_, index) => `line ${from + index}`);
const tick = () => new Promise(resolve => setTimeout(resolve, 5));

test('appends only unseen lines by serial and keeps one story element across renders', t => {
  const f = storyFixture(t);
  f.render({ lines: lines(0, 2), epoch: 'run-1' });
  const root = f.story();
  assert.deepEqual(f.texts(), ['line 0', 'line 1']);
  f.render({ lines: lines(0, 3), epoch: 'run-1' });
  f.render({ lines: lines(2, 2), serial: 2, epoch: 'run-1' });
  assert.equal(f.story(), root, 'the story element is moved into each render, not rebuilt');
  assert.deepEqual(f.texts(), ['line 0', 'line 1', 'line 2', 'line 3']);
  assert.equal(f.element('feed').contains(root), true);
  f.render({ lines: ['fresh'], epoch: 'run-2' });
  assert.deepEqual(f.texts(), ['fresh'], 'a new epoch starts the story again');
});

test('draws segments, line times and links, and shows the placeholder only while empty', t => {
  const f = storyFixture(t);
  f.render({ lines: [], placeholder: 'Nothing yet' });
  assert.equal(f.story().querySelector('.webui-story-empty').hidden, false);
  f.render({ lines: [{ time: 1765800000, background: { r: 0, g: 0, b: 64, a: 1 }, segments: [
    'You see ', { text: 'an orc', bold: true, color: { r: 255, g: 80, b: 80, a: 1 }, link: { exist: '1234', noun: 'orc' } }, '.'
  ] }], placeholder: 'Nothing yet', timestamps: true });
  const row = f.main().querySelector('.webui-story-line');
  assert.match(row.querySelector('.webui-story-time').textContent, /^\d\d:\d\d:\d\d$/);
  assert.equal(row.querySelector('.webui-story-text').textContent, 'You see an orc.');
  const link = row.querySelector('.webui-story-link');
  assert.equal(link.dataset.exist, '1234');
  assert.equal(link.style.fontWeight, 'bold');
  assert.equal(f.story().classList.contains('webui-story-times'), true);
  assert.equal(f.story().querySelector('.webui-story-empty').hidden, true);
});

test('marks a gap when lines were skipped and nothing can send them', t => {
  const f = storyFixture(t);
  f.render({ lines: lines(0, 2), epoch: 'run-1' });
  f.render({ lines: lines(5, 2), serial: 5, epoch: 'run-1' });
  assert.deepEqual(f.texts(), ['line 0', 'line 1', 'line 5', 'line 6']);
  assert.match(f.main().querySelector('.webui-story-gap').textContent, /3 lines not shown/);
});

test('asks a history handler for missing lines instead of showing a gap', async t => {
  const f = storyFixture(t);
  f.render({ lines: lines(10, 2), serial: 10, floor: 0, epoch: 'run-1' }, ['link', 'history']);
  assert.deepEqual(f.texts(), [], 'the render waits for the older lines');
  await tick();
  assert.deepEqual(f.events('history').map(message => message.payload), [{ from: 0 }]);
  f.render({ lines: lines(10, 3), serial: 10, floor: 0, epoch: 'run-1' }, ['link', 'history']);
  await tick();
  assert.equal(f.events('history').length, 1, 'a request under way is not repeated');
  f.render({ lines: lines(0, 13), serial: 0, floor: 0, epoch: 'run-1' }, ['link', 'history']);
  assert.deepEqual(f.texts(), lines(0, 13));
  assert.equal(f.main().querySelector('.webui-story-gap'), null);
});

test('asks for no more history than it keeps, and takes a partial answer after a gap', async t => {
  const f = storyFixture(t);
  const story = (from, count) => ({ lines: lines(from, count), serial: from, floor: 0, max_lines: 100, epoch: 'run-1' });
  f.render(story(500, 10), ['link', 'history']);
  await tick();
  assert.deepEqual(f.events('history').map(message => message.payload), [{ from: 410 }]);
  // The owner can send only part of it: that is the answer, not a reason to ask again.
  f.render(story(450, 61), ['link', 'history']);
  assert.deepEqual(f.texts(), lines(450, 61));
  assert.match(f.main().querySelector('.webui-story-gap').textContent, /450 lines not shown/);
  f.render(story(505, 10), ['link', 'history']);
  await tick();
  assert.deepEqual(f.texts(), lines(450, 65));
  assert.equal(f.events('history').length, 1);
});

test('shows what it has after a gap when the owner never answers, without another render', async t => {
  const f = storyFixture(t);
  const { setTimeout: wait } = f.dom.window;
  const waits = [];
  f.dom.window.setTimeout = (callback, delay) => { waits.push(delay); return wait.call(f.dom.window, callback, delay > 1000 ? 20 : delay); };
  f.render({ lines: lines(30, 2), serial: 30, floor: 0, epoch: 'run-1' }, ['link', 'history']);
  assert.deepEqual(f.texts(), []);
  await new Promise(resolve => setTimeout(resolve, 60));
  assert.ok(waits.some(delay => delay >= 1000 && delay <= 5000), `waited ${waits}`);
  assert.deepEqual(f.texts(), ['line 30', 'line 31']);
  assert.match(f.main().querySelector('.webui-story-gap').textContent, /30 lines not shown/);
});

// The owner's wait is cut to 20 ms; everything else keeps its own delay.
function shortWait(f) {
  const { setTimeout: wait } = f.dom.window;
  f.dom.window.setTimeout = (callback, delay) => wait.call(f.dom.window, callback, delay > 1000 ? 20 : delay);
  return () => new Promise(resolve => setTimeout(resolve, 60));
}

test('keeps the lines of renders held while a history request waits, and shows them when no answer comes', async t => {
  const f = storyFixture(t);
  const timedOut = shortWait(f);
  f.render({ lines: lines(500, 2), serial: 500, floor: 0, epoch: 'run-1' }, ['link', 'history']);
  for (let serial = 502; serial <= 509; serial += 1) {
    f.render({ lines: lines(serial, 1), serial, floor: 0, epoch: 'run-1' }, ['link', 'history']);
  }
  assert.deepEqual(f.texts(), []);
  await timedOut();
  assert.deepEqual(f.texts(), lines(500, 10));
  const gaps = [...f.main().querySelectorAll('.webui-story-gap')];
  assert.deepEqual(gaps.map(gap => gap.textContent.match(/\d+/)[0]), ['500']);
  assert.equal(gaps[0].nextElementSibling.textContent.includes('line 500'), true, 'the gap comes before the kept lines');
  f.render({ lines: lines(510, 1), serial: 510, floor: 0, epoch: 'run-1' }, ['link', 'history']);
  assert.deepEqual(f.texts(), lines(500, 11), 'the story goes on from there');
});

test('held renders that skip serials get a gap of their own, and overlapping ones add each line once', async t => {
  const f = storyFixture(t);
  const timedOut = shortWait(f);
  f.render({ lines: lines(500, 3), serial: 500, floor: 0, epoch: 'run-1' }, ['link', 'history']);
  f.render({ lines: lines(501, 4), serial: 501, floor: 0, epoch: 'run-1' }, ['link', 'history']);
  f.render({ lines: lines(520, 2), serial: 520, floor: 0, epoch: 'run-1' }, ['link', 'history']);
  await timedOut();
  assert.deepEqual(f.texts(), [...lines(500, 5), ...lines(520, 2)]);
  assert.deepEqual([...f.main().querySelectorAll('.webui-story-gap')].map(gap => gap.textContent.match(/\d+/)[0]), ['500', '15']);
});

test('held renders keep no more than max_lines', async t => {
  const f = storyFixture(t);
  const timedOut = shortWait(f);
  // Rows ever drawn: lines kept past max_lines would be drawn and then trimmed.
  const drawn = new Set();
  new f.dom.window.MutationObserver(records => {
    for (const record of records) {
      for (const node of record.addedNodes) {
        if (node.nodeType !== 1 || !f.main().contains(record.target)) continue;
        for (const row of node.matches('.webui-story-line') ? [node] : node.querySelectorAll('.webui-story-line')) drawn.add(row);
      }
    }
  }).observe(f.dom.window.document.body, { childList: true, subtree: true });
  for (let serial = 500; serial < 560; serial += 1) {
    f.render({ lines: lines(serial, 1), serial, floor: 0, max_lines: 20, epoch: 'run-1' }, ['link', 'history']);
  }
  await timedOut();
  assert.deepEqual(f.texts(), lines(540, 20));
  await new Promise(resolve => setTimeout(resolve, 0));
  assert.equal(drawn.size, 20);
});

test('an answer that comes in time is shown whole, with nothing from the held renders twice', async t => {
  const f = storyFixture(t);
  f.render({ lines: lines(500, 2), serial: 500, floor: 0, epoch: 'run-1' }, ['link', 'history']);
  f.render({ lines: lines(502, 3), serial: 502, floor: 0, epoch: 'run-1' }, ['link', 'history']);
  f.render({ lines: lines(0, 505), serial: 0, floor: 0, epoch: 'run-1' }, ['link', 'history']);
  assert.deepEqual(f.texts(), lines(0, 505));
  assert.equal(f.main().querySelector('.webui-story-gap'), null);
});

for (const [max, total] of [[1, 5], [20, 20], [49, 130], [60, 120], [100, 260]]) {
  test(`keeps exactly the newest ${max} of ${total} lines, sent at once or one by one`, t => {
    const f = storyFixture(t);
    f.render({ lines: lines(0, total), max_lines: max, epoch: 'run-1' });
    assert.deepEqual(f.texts(), lines(total - max, max));
    for (let serial = total; serial < total + 55; serial += 1) {
      f.render({ lines: lines(serial, 1), serial, max_lines: max, epoch: 'run-1' });
      assert.deepEqual(f.texts(), lines(serial + 1 - max, max));
    }
  });
}

test('a closed page leaves nothing of its stories behind', async t => {
  const f = storyFixture(t);
  const observers = new Set();
  const { ResizeObserver } = f.dom.window;
  f.dom.window.ResizeObserver = class extends ResizeObserver {
    observe(target) { if (target.closest('.webui-story')) observers.add(this); super.observe(target); }
    disconnect() { observers.delete(this); super.disconnect(); }
  };
  f.render({ lines: lines(30, 2), serial: 30, floor: 0, epoch: 'run-1', forward_typing: true }, ['link', 'history']);
  const root = f.story();
  let walked = 0;
  root.getClientRects = () => { walked += 1; return []; };
  const key = () => f.dom.window.document.body.dispatchEvent(new f.dom.window.KeyboardEvent('keydown', { key: 'PageUp', bubbles: true }));
  f.receive({ type: 'pages', pages: [] });
  await tick();
  assert.equal(root.isConnected, false);
  assert.equal(observers.size, 0);
  assert.equal(f.events('history').length, 0, 'a closed page asks for nothing');
  // Connected again, only a story still on the keys' list would be measured.
  f.dom.window.document.body.append(root);
  key();
  assert.equal(walked, 0);
});

test('scrolling back splits off the live lines, counts newer ones, and returns to live', t => {
  const f = storyFixture(t);
  f.render({ lines: lines(0, 40), epoch: 'run-1', live_lines: 5 });
  const story = f.story();
  const seam = story.querySelector('.webui-story-seam'), live = story.querySelector('.webui-story-live');
  const jump = story.querySelector('.webui-story-jump');
  assert.equal(f.main().scrollTop, 40 * LINE_PX - VIEW_PX, 'follows the newest line');
  assert.equal(live.hidden, true);
  f.wheel(-100);
  assert.equal(live.hidden, false, 'scrolling up opens the split');
  assert.equal(seam.hidden, false);
  assert.equal(jump.hidden, false);
  assert.equal(live.querySelectorAll('.webui-story-line').length, 5);
  f.frame();
  assert.ok(f.main().scrollTop < 40 * LINE_PX - VIEW_PX, 'the upper pane moved up');
  f.render({ lines: lines(40, 3), serial: 40, epoch: 'run-1', live_lines: 5 });
  assert.equal(f.story(), story);
  assert.equal(jump.dataset.count, '3');
  assert.equal(live.hidden, false, 'the split survives the render');
  assert.equal(live.querySelector('.webui-story-line:last-child').textContent, 'line 42');
  jump.click();
  assert.equal(live.hidden, true);
  assert.equal(jump.hidden, true);
  assert.equal(f.main().scrollTop, 43 * LINE_PX - VIEW_PX);
});

test('Escape returns to live and split: false scrolls back without a split', t => {
  const f = storyFixture(t);
  f.render({ lines: lines(0, 40), epoch: 'run-1', split: false });
  const live = f.story().querySelector('.webui-story-live');
  f.wheel(-100);
  assert.equal(live.hidden, true);
  assert.equal(f.story().querySelector('.webui-story-jump').hidden, false);
  f.dom.window.document.body.dispatchEvent(new f.dom.window.KeyboardEvent('keydown', { key: 'Escape', bubbles: true, cancelable: true }));
  assert.equal(f.story().querySelector('.webui-story-jump').hidden, true);
});

test('link clicks reach the owner with the link target and button, only when bound', t => {
  const f = storyFixture(t);
  const line = { segments: ['Exits: ', { text: 'north', link: { command: 'go north' } }, ' and ',
    { text: 'an orc', link: { exist: '1234', noun: 'orc' } }] };
  f.render({ lines: [line], epoch: 'run-1' });
  const [exit, orc] = f.main().querySelectorAll('.webui-story-link');
  exit.dispatchEvent(new f.dom.window.MouseEvent('click', { bubbles: true, cancelable: true, ctrlKey: true }));
  orc.dispatchEvent(new f.dom.window.MouseEvent('contextmenu', { bubbles: true, cancelable: true }));
  const payloads = f.events('link').map(message => message.payload);
  assert.deepEqual(payloads.map(({ button, text, command, exist, noun, state }) => ({ button, text, command, exist, noun, state })), [
    { button: 'primary', text: 'north', command: 'go north', exist: undefined, noun: undefined, state: 4 },
    { button: 'secondary', text: 'an orc', command: undefined, exist: '1234', noun: 'orc', state: 0 }
  ]);
  f.render({ lines: [line], epoch: 'run-1' }, []);
  const plain = f.main().querySelector('.webui-story-link');
  plain.dispatchEvent(new f.dom.window.MouseEvent('click', { bubbles: true, cancelable: true }));
  assert.equal(f.events('link').length, 2, 'an unbound link sends nothing');
});

test('a story the next render leaves out is forgotten', t => {
  const f = storyFixture(t);
  f.render({ lines: lines(0, 3), epoch: 'run-1' });
  f.receive({ type: 'render', page: 'story', generation: 99, resume: 'resume-99', bindings: {}, submissions: {},
    tree: { type: 'page', cid: 'root', props: { title: 'Story', bare: true }, children: [] } });
  assert.equal(f.story(), null);
  f.receive({ type: 'render', page: 'story', generation: 100, resume: 'resume-100', bindings: {}, submissions: {},
    tree: { type: 'page', cid: 'root', props: { title: 'Story', bare: true }, children: [
      { type: 'story', cid: 'feed', props: { serial: 0, lines: ['again'], epoch: 'run-1' } }
    ] } });
  assert.deepEqual(f.texts(), ['again']);
});
