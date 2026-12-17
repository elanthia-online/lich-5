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
  assert.equal(f.events('history').length, 1, 'an unanswered request is not repeated within a second');
  f.render({ lines: lines(0, 13), serial: 0, floor: 0, epoch: 'run-1' }, ['link', 'history']);
  assert.deepEqual(f.texts(), lines(0, 13));
  assert.equal(f.main().querySelector('.webui-story-gap'), null);
});

test('keeps at most max_lines, dropping whole chunks from the oldest', t => {
  const f = storyFixture(t);
  f.render({ lines: lines(0, 120), max_lines: 60, epoch: 'run-1' });
  const texts = f.texts();
  assert.ok(texts.length <= 60 && texts.length > 0, `kept ${texts.length}`);
  assert.equal(texts.at(-1), 'line 119');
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
