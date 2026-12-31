const { test } = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const { measuredDomFixture } = require('./webui_measured_dom_fixture.cjs');

test('only the focused control is above a held picture, until the hold ends', t => {
  const f = measuredDomFixture();
  t.after(() => f.dom.window.close());
  const { document } = f.dom.window;
  let end;
  f.dom.window.setTimeout = (callback, delay) => { if (delay === 1000) end = callback; return 1; };
  f.dom.window.clearTimeout = () => {};
  const style = document.createElement('style');
  style.textContent = fs.readFileSync(path.join(__dirname, '../../lib/webui/assets/app.css'), 'utf8');
  document.head.append(style);
  const live = selector => document.querySelector(`.webui-page:not(.webui-picture-held) ${selector}`);
  const raised = selector => f.dom.window.getComputedStyle(live(selector)).zIndex === '1001';
  let generation = 0;
  const render = () => f.receive({ type: 'render', page: 'p', generation: ++generation, bindings: {},
    tree: { type: 'page', cid: 'root', props: { title: 'P', bare: true }, children: [
      { type: 'composite', cid: 'art', props: { width: 10, height: 10, layers: [{ kind: 'image', src: 'body.png', x: 0, y: 0, w: 10, h: 10 }] } },
      { type: 'text_input', cid: 'command', props: { label: 'Command', value: '' } },
      { type: 'button', cid: 'go', props: { label: 'Go' } }] } });
  f.receive({ type: 'hello', pages: [{ address: 'p' }] });
  render();
  live('input').focus();
  assert.equal(raised('input'), false, 'no hold, nothing raised');
  render();
  assert.ok(document.querySelector('.webui-picture-held'));
  assert.equal(document.activeElement, live('input'), 'the focus is on the new page');
  assert.equal(raised('input'), true);
  assert.equal(raised('button'), false);
  live('button').focus();
  assert.equal(raised('button'), true, 'the raise follows the focus');
  assert.equal(raised('input'), false);
  live('.webui-composite').tabIndex = 0;
  live('.webui-composite').focus();
  assert.equal(raised('.webui-composite'), false, 'a picture still loading is not raised');
  live('button').focus();
  end();
  assert.equal(document.querySelector('.webui-picture-held'), null);
  assert.equal(raised('button'), false);
});
