const { test, expect } = require('@playwright/test');
const { selectScenario } = require('./scenarios/index.cjs');

// Ruby owns the service and verifies the resulting script-side state. Each run
// starts with a fresh browser cookie jar and the actual private file bootstrap.
const scenario = process.env.WEBUI_TEST_SCENARIO;
let selected;

// Compact websocket/console record, printed only when the test fails. Traces
// do not capture websocket frames, so without this a lost event (for example a
// Close that never reaches the server) leaves no evidence in CI.
const wire = [];
const interactions = [];
const wireStart = Date.now();
// When the last websocket frame went either way; settle() waits for quiet.
let lastFrameAt = Date.now();
function record(direction, data) {
  if (direction === '->' || direction === '<-') lastFrameAt = Date.now();
  const raw = String(data).slice(0, 200);
  let summary = raw;
  // Only websocket frames are condensed; console text is kept as written.
  if (direction !== 'console') {
    try {
      const message = JSON.parse(data);
      summary = ['type', 'event', 'cid', 'page', 'generation', 'request', 'reason']
        .filter(key => message[key] !== undefined)
        .map(key => `${key}=${typeof message[key] === 'string' ? message[key].slice(0, 40) : message[key]}`)
        .join(' ') || raw;
    } catch (_error) { /* non-JSON frame: keep the truncated text */ }
  }
  const entry = `${String(Date.now() - wireStart).padStart(6)}ms ${direction} ${summary}`;
  wire.push(entry);
  // Render frames can be fragmented; keep only identified interaction traffic.
  if (direction === '->' || direction === 'console' || /^type=(refusal|reply|error)(?: |$)/.test(summary)) {
    interactions.push(entry);
    if (interactions.length > 100) interactions.shift();
  }
  if (wire.length > 200) wire.shift();
}

test.afterEach(async ({ page }, testInfo) => {
  await selected?.afterEach?.({ page, testInfo, interactions });
  if (testInfo.status === testInfo.expectedStatus) return;
  const body = wire.join('\n');
  console.log(`WebUI wire log (${scenario}, last ${wire.length} entries):\n${body}`);
  await testInfo.attach('webui-wire.log', { body, contentType: 'text/plain' });
  await testInfo.attach('webui-interactions.log', { body: interactions.join('\n'), contentType: 'text/plain' });
});

/**
 * Waits until the page has stopped exchanging frames with the server, then for
 * two animation frames, so a scenario acts on the final render of a response
 * rather than on an intermediate one that a trailing render will replace (a
 * replaced row loses a drag; a reverted box fails check()). Scenarios whose
 * server renders periodically never go quiet and keep explicit end markers.
 * @param {import('@playwright/test').Page} page Scenario page.
 * @param {{quietMs?: number, timeoutMs?: number}} options Quiet window and limit.
 * @returns {Promise<void>} Resolves once quiet; rejects past timeoutMs.
 */
async function settle(page, { quietMs = 150, timeoutMs = 5000 } = {}) {
  const deadline = Date.now() + timeoutMs;
  while (Date.now() - lastFrameAt < quietMs) {
    if (Date.now() > deadline) throw new Error(`WebUI renders did not settle within ${timeoutMs}ms`);
    await new Promise(resolve => setTimeout(resolve, 25));
  }
  await page.evaluate(() => new Promise(resolve => requestAnimationFrame(() => requestAnimationFrame(resolve))));
}

test(`WebUI ${scenario || 'missing fixture'}`, async ({ page, context }) => {
  page.on('websocket', socket => {
    socket.on('framesent', frame => record('->', frame.payload));
    socket.on('framereceived', frame => record('<-', frame.payload));
    socket.on('close', () => record('--', 'socket closed'));
  });
  page.on('console', message => record('console', `${message.type()}: ${message.text()}`));
  const target = process.env.WEBUI_TEST_URL;
  expect(target, 'Run through the browser-tagged RSpec fixtures').toMatch(/^file:\/\//);
  selected = selectScenario(scenario);
  const errors = [];
  const documents = [];
  page.on('pageerror', error => errors.push(error.message));
  page.on('response', response => {
    if (response.request().resourceType() === 'document') documents.push(response);
  });
  await selected.prepare?.({ page });
  await page.goto(target);
  await expect(page).toHaveURL(/^http:\/\/127\.0\.0\.1:\d+\/\?page=/);
  await expect(page.locator('.webui-page')).toBeVisible();

  // No fabricated Cookie/Origin/Fetch Metadata headers: Chrome must redeem the
  // bootstrap, commit /auth, and send its Strict cookie on the final document.
  const auth = documents.find(response => new URL(response.url()).pathname === '/auth');
  expect(auth, 'The browser must visit the authentication intermediate document').toBeTruthy();
  expect(auth.status()).toBe(200);
  const final = documents.find(response => response.url() === page.url());
  expect(final, 'The browser must receive the final page document').toBeTruthy();
  expect(final.status()).toBe(200);
  const cookies = await context.cookies(page.url());
  expect(cookies).toEqual(expect.arrayContaining([
    expect.objectContaining({ name: `lich_webui_${new URL(page.url()).port}`, httpOnly: true, sameSite: 'Strict' }),
  ]));
  expect(new URL(page.url()).searchParams.has('token')).toBe(false);

  await selected.run({ page, context, expect, scenario, wire, __dirname, settle: options => settle(page, options) });
  expect(errors).toEqual([]);
});
