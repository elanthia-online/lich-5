#!/usr/bin/env bash
# Run the stable release PR body formatter as GitHub would: the composite
# action's steps, taken from .github/actions/format-body/action.yaml, invoked
# with the inputs and concurrency groups that format-pr-body-stable.yaml and
# format-pr-body-prerelease.yaml declare, against an inert, stateful mock of
# the GitHub API. Release Please's refresh of the release PR (a push to the
# release branch, then a body edit) is injected before every API call a
# formatter run makes, so every ordering of the two writers is exercised
# (issue #2129).
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/../.."
node <<'JS'
'use strict';
const assert = require('node:assert/strict');
const fs = require('node:fs');
const { spawnSync } = require('node:child_process');
const vm = require('node:vm');

const yamlToJson = `
  require 'yaml'
  require 'json'
  doc = YAML.safe_load(STDIN.read)
  doc['on'] = doc.delete(true) if doc.key?(true)
  puts JSON.generate(doc)
`;
function load(path) {
  const parsed = spawnSync('ruby', ['-e', yamlToJson], { input: fs.readFileSync(path, 'utf8'), encoding: 'utf8' });
  assert.equal(parsed.status, 0, parsed.stderr || String(parsed.error));
  return JSON.parse(parsed.stdout);
}
const stable = load('.github/workflows/format-pr-body-stable.yaml');
const prerelease = load('.github/workflows/format-pr-body-prerelease.yaml');
const action = load('.github/actions/format-body/action.yaml');

// ---- The subset of the Actions expression language these files use --------
const lookup = (ctx, path) => path.split('.').reduce((v, k) => (v == null ? undefined : v[k]), ctx);
function interpolate(text, ctx) {
  return String(text).replace(/\$\{\{\s*(.*?)\s*\}\}/g, (_, expr) => {
    assert.match(expr, /^[A-Za-z_][\w.-]*$/, `unsupported expression: ${expr}`);
    const v = lookup(ctx, expr);
    return v == null ? '' : String(v);
  });
}
function condition(expr, ctx) {
  if (expr == null) return true;
  const bare = String(expr).trim().replace(/^\$\{\{\s*([\s\S]*?)\s*\}\}$/, '$1');
  const m = bare.match(/^([\w.-]+)\s*(==|!=)\s*'([^']*)'$/);
  assert.ok(m, `unsupported step condition: ${expr}`);
  const actual = String(lookup(ctx, m[1]) ?? '');
  return m[2] === '==' ? actual === m[3] : actual !== m[3];
}

// Job-level `if:`: ==, !=, !, &&, ||, parentheses, string literals, context
// paths (with `.*.` filters) and contains/startsWith/join.
function evaluate(expr, ctx) {
  const src = String(expr).trim().replace(/^\$\{\{([\s\S]*)\}\}$/, '$1');
  const tokens = src.match(/'(?:[^']|'')*'|==|!=|&&|\|\||[!(),]|[A-Za-z_][\w-]*(?:\.(?:\*|[A-Za-z_][\w-]*))*|\S/g);
  let i = 0;
  const peek = () => tokens[i];
  const take = t => { assert.equal(tokens[i], t, `expected ${t} in: ${src}`); i++; };
  const truthy = v => !(v === '' || v == null || v === false || v === 0);
  const path = p => p.split('.').reduce((v, k) => {
    if (k === '*') return Array.isArray(v) ? v : [];
    return Array.isArray(v) ? v.map(x => (x == null ? undefined : x[k])) : (v == null ? undefined : v[k]);
  }, ctx);
  const fns = {
    contains: (h, n) => (Array.isArray(h) ? h.some(x => String(x).toLowerCase() === String(n).toLowerCase())
      : String(h ?? '').toLowerCase().includes(String(n).toLowerCase())),
    startsWith: (h, n) => String(h ?? '').toLowerCase().startsWith(String(n).toLowerCase()),
    join: (a, sep = ',') => (Array.isArray(a) ? a.join(sep) : String(a ?? '')),
  };
  function primary() {
    const t = tokens[i++];
    assert.ok(t !== undefined, `unexpected end of: ${src}`);
    if (t === '(') { const v = or(); take(')'); return v; }
    if (t === '!') return !truthy(primary());
    if (t.startsWith("'")) return t.slice(1, -1).replace(/''/g, "'");
    if (peek() === '(') {
      assert.ok(fns[t], `unsupported function ${t}`);
      take('(');
      const args = [];
      while (peek() !== ')') { args.push(or()); if (peek() === ',') take(','); }
      take(')');
      return fns[t](...args);
    }
    assert.match(t, /^[A-Za-z_]/, `unexpected token ${t} in: ${src}`);
    return path(t);
  }
  function eq() {
    const left = primary();
    if (peek() !== '==' && peek() !== '!=') return left;
    const op = tokens[i++];
    const right = primary();
    const same = String(left ?? '').toLowerCase() === String(right ?? '').toLowerCase();
    return op === '==' ? same : !same;
  }
  function and() { let v = eq(); while (peek() === '&&') { i++; const r = eq(); v = truthy(v) && truthy(r); } return v; }
  function or() { let v = and(); while (peek() === '||') { i++; const r = and(); v = truthy(v) || truthy(r); } return v; }
  const v = or();
  assert.equal(i, tokens.length, `trailing tokens in: ${src}`);
  return truthy(v);
}

// ---- Fixtures -------------------------------------------------------------
const OWNER = 'elanthia-online';
const REPO = 'lich-5';
const PR = 2749;
const BRANCH = 'release-please--branches--main';
const APP = 'eo-release-bot[bot]';
const issueLink = n => `[#${n}](https://github.com/${OWNER}/${REPO}/issues/${n})`;
const TITLES = { 101: 'fix(all): uniquely 101', 202: 'fix(all): uniquely 202', 2700: 'fix(dr): older 2700' };
const entry = (version, date, nums) => [
  `## [${version}](https://github.com/${OWNER}/${REPO}/compare/v5.23.0...v${version}) (${date})`,
  '', '', '### Bug Fixes', '',
  ...nums.map(n => `* **all:** uniquely ${n} (${issueLink(n)}) ([abc${n}](https://github.com/${OWNER}/${REPO}/commit/abc${n}))`),
].join('\n');
const changelog = top => `# Changelog\n\n${top}\n\n${entry('5.23.0', '2026-10-01', [2700])}\n`;
const rawBody = top => `:robot: I have created a release *beep* *boop*\n---\n\n\n${top}\n\n---\n` +
  'This PR was generated with [Release Please](https://github.com/googleapis/release-please). ' +
  'See [documentation](https://github.com/googleapis/release-please#release-please).';
const NOTES_A = entry('5.23.1', '2026-10-28', [101]);
const NOTES_B = entry('5.23.1', '2026-10-29', [101, 202]);
const SHA_A = 'a'.repeat(40);
const SHA_B = 'b'.repeat(40);

// ---- A stateful GitHub API -------------------------------------------------
// Each formatter run gets its own client so injected writes can be placed
// before any one of that run's API calls.
function makeServer({ body, refSha, commits, titles = TITLES, prState = 'open' }) {
  // lookupErrors: { <PR number>: <HTTP status> } makes that bullet's lookup
  // fail as it would once github-script's own retries are spent.
  const s = { body, refSha, prHeadSha: refSha, commits: { ...commits }, titles, prState, writes: 0, lookupErrors: {} };
  s.client = (hook = async () => {}) => {
    let calls = 0;
    const tick = async name => { await hook(calls++, name); };
    const notFound = () => Object.assign(new Error('Not Found'), { status: 404 });
    const github = {
      rest: {
        pulls: {
          get: async ({ pull_number }) => {
            await tick('pulls.get');
            if (Number(pull_number) === PR) {
              return { data: { number: PR, state: s.prState, body: s.body, title: 'chore(main): release 5.23.1',
                user: { login: APP }, labels: [{ name: 'autorelease: pending' }], base: { ref: 'main' },
                head: { ref: BRANCH, sha: s.prHeadSha } } };
            }
            const status = s.lookupErrors[pull_number];
            if (status) throw Object.assign(new Error(`HTTP ${status}`), { status });
            if (!s.titles[pull_number]) throw notFound();
            return { data: { number: Number(pull_number), title: s.titles[pull_number] } };
          },
          update: async ({ pull_number, body }) => {
            await tick('pulls.update');
            assert.equal(Number(pull_number), PR);
            s.body = body;
            s.writes++;
            return { data: {} };
          },
          list: async () => { await tick('pulls.list'); return { data: [] }; },
        },
        git: {
          getRef: async ({ ref }) => {
            await tick('git.getRef');
            if (ref !== `heads/${BRANCH}`) throw notFound();
            return { data: { ref: `refs/${ref}`, object: { sha: s.refSha, type: 'commit' } } };
          },
        },
        repos: {
          getContent: async ({ path, ref, mediaType }) => {
            await tick('repos.getContent');
            const sha = ref === BRANCH || ref === `refs/heads/${BRANCH}` ? s.refSha : ref;
            if (path !== 'CHANGELOG.md' || !(sha in s.commits)) throw notFound();
            if (mediaType && mediaType.format === 'raw') return { data: s.commits[sha] };
            return { data: { type: 'file', encoding: 'base64', content: Buffer.from(s.commits[sha]).toString('base64') } };
          },
        },
      },
      paginate: async (fn, params) => (await fn(params)).data,
    };
    return { github, calls: () => calls };
  };
  // Release Please refreshing the PR with the App token: it pushes the branch,
  // then edits the title and body. Each write emits a pull_request event.
  // pulls.get keeps reporting the old head.sha throughout (it lags ~20 s).
  s.rpPush = (sha, notes) => { s.commits[sha] = changelog(notes); s.refSha = sha; return 'synchronize'; };
  s.rpEdit = notes => { s.body = rawBody(notes); return 'edited'; };
  return s;
}

// ---- Executing the composite action ----------------------------------------
class Exit extends Error {}
async function runScript(script, { github, env, context }) {
  const outputs = {};
  let failed = null;
  const core = {
    setOutput: (k, v) => { outputs[k] = String(v); },
    setFailed: m => { failed = String(m); },
    notice() {}, info() {}, warning() {}, debug() {}, error() {},
  };
  const proc = { env: { ...env }, exit: () => { throw new Exit(); } };
  try {
    await vm.runInNewContext(`(async () => { ${script}\n})()`,
      { github, context, core, process: proc, Buffer, console: { log() {}, error() {} } });
  } catch (e) {
    if (!(e instanceof Exit)) failed = failed || `threw: ${e.message}`;
  }
  return { outputs, failed };
}

async function runComposite(inputs, github, context) {
  const values = {};
  for (const [k, spec] of Object.entries(action.inputs)) values[k] = spec.default ?? '';
  Object.assign(values, inputs);
  const steps = {};
  for (const step of action.runs.steps) {
    const ctx = { inputs: values, steps };
    if (!condition(step.if, ctx)) continue;
    const env = {};
    for (const [k, v] of Object.entries(step.env || {})) env[k] = interpolate(v, ctx);
    if (step.run) {
      const res = spawnSync('bash', ['-c', interpolate(step.run, ctx)], { encoding: 'utf8', env: { ...process.env, ...env } });
      if (res.status !== 0) return { failed: `${step.name}: ${res.stdout}${res.stderr}` };
      continue;
    }
    assert.match(step.uses, /^actions\/github-script@[0-9a-f]{40}$/, `unexpected step ${step.name}`);
    assert.doesNotMatch(step.with.script, /\$\{\{/, `${step.name}: expression inside script`);
    const res = await runScript(step.with.script, { github, env, context });
    if (step.id) steps[step.id] = { outputs: res.outputs };
    if (res.failed) return { failed: `${step.name}: ${res.failed}` };
  }
  return { failed: null };
}

// ---- Runs, as the two formatter workflows create them -----------------------
function payloadFor(event, { number = PR, login = APP, base = 'main', labels = ['autorelease: pending'] } = {}) {
  if (event === 'workflow_run') return { workflow_run: { name: 'Prepare Stable Release', conclusion: 'success' } };
  return { action: event, number, pull_request: { number, user: { login }, base: { ref: base },
    labels: labels.map(name => ({ name })) } };
}
const eventName = event => (event === 'workflow_run' ? 'workflow_run' : 'pull_request');
const githubCtx = (workflow, event, pr) =>
  ({ github: { workflow: workflow.name, event_name: eventName(event), event: payloadFor(event, pr) } });
function groupOf(workflow, event, pr) {
  return interpolate(workflow.concurrency.group, githubCtx(workflow, event, pr));
}
// Whether a workflow's format job runs for an event on a PR.
const jobRuns = (workflow, event, pr) =>
  Object.values(workflow.jobs).some(j => evaluate(j.if ?? 'true', githubCtx(workflow, event, pr)));
function stableRunFor(event) {
  const name = eventName(event);
  if (!stable.on[name]) return null;
  const job = Object.values(stable.jobs).find(j => String(j.if || '').includes(`github.event_name == '${name}'`));
  assert.ok(job, `no stable formatter job for ${name}`);
  const step = job.steps.find(st => st.uses === './.github/actions/format-body');
  assert.ok(step, `no format-body step for ${name}`);
  const inputs = {};
  for (const [k, v] of Object.entries(step.with || {})) inputs[k] = interpolate(v, { steps: { find: { outputs: { number: String(PR) } } } });
  const payload = payloadFor(event);
  const context = { eventName: name, payload, repo: { owner: OWNER, repo: REPO },
    issue: { owner: OWNER, repo: REPO, number: name === 'pull_request' ? PR : undefined } };
  return { label: `stable/${event}`, group: groupOf(stable, event), inputs, context };
}
// The prerelease workflow starts a run for every pull_request event; on the
// stable release PR its job is skipped, but the run still joins its group.
const prereleaseRunFor = event => (eventName(event) === 'pull_request'
  ? { label: `prerelease/${event}`, group: groupOf(prerelease, event), noop: true } : null);
assert.equal(jobRuns(prerelease, 'edited'), false, 'the prerelease formatter job must skip the stable release PR');

// Runs one event creates, in creation order. `prereleaseFirst` picks which of
// the two workflows' runs GitHub creates first for a pull_request event.
function runsFor(event, prereleaseFirst) {
  const pair = [stableRunFor(event), prereleaseRunFor(event)];
  if (prereleaseFirst) pair.reverse();
  return pair.filter(Boolean);
}

// Concurrency, cancel-in-progress for both workflows: of the runs created in
// one group, the newest survives (an older pending or in-progress run is
// cancelled; worst case, before it writes). A group that differs from the
// active run's proceeds at once (worst case: it finishes before the active run
// resumes); the active run's own group waits until the active run finishes.
function survivors(runs) {
  const last = new Map();
  for (const r of runs) last.set(r.group, r);
  return runs.filter(r => last.get(r.group) === r);
}

// ---- Scenario driver ---------------------------------------------------------
async function execute(server, run, hook) {
  if (run.noop) return { failed: null };
  const { github } = server.client(hook);
  const res = await runComposite(run.inputs, github, run.context);
  return res;
}

// One formatter run X is formatting notes A when Release Please refreshes the
// PR to notes B: the push lands before X's API call `kPush`, the edit before
// call `kEdit`. Then three later events (a maintainer relabelling) arrive.
async function scenario({ kPush, kEdit, prereleaseFirst, firstEvent }) {
  const server = makeServer({ body: rawBody(NOTES_A), refSha: SHA_A, commits: { [SHA_A]: changelog(NOTES_A) } });
  const failures = [];
  const x = stableRunFor(firstEvent);
  const queued = [];
  const deliver = async events => {
    const created = survivors(events.flatMap(e => runsFor(e, prereleaseFirst)));
    for (const r of created) {
      if (r.group === x.group) { queued.push(r); continue; }
      const res = await execute(server, r);
      if (res.failed) failures.push(`${r.label}: ${res.failed}`);
    }
  };
  const prepareDone = stable.on.workflow_run ? ['workflow_run'] : [];
  let pushed = false;
  let edited = false;
  const refresh = (pushNow, editNow) => {
    const events = [];
    if (pushNow && !pushed) { pushed = true; events.push(server.rpPush(SHA_B, NOTES_B)); }
    if (editNow && !edited) { edited = true; events.push(server.rpEdit(NOTES_B), ...prepareDone); }
    return events;
  };
  const hook = async k => {
    const events = refresh(k === kPush, k === kEdit);
    if (events.length) await deliver(events);
  };
  const res = await execute(server, x, hook);
  if (res.failed) failures.push(`${x.label}: ${res.failed}`);
  // Injection points past X's last call: Release Please refreshes after X.
  const tail = refresh(true, true);
  if (tail.length) await deliver(tail);
  for (const r of survivors(queued)) {
    const out = await execute(server, r);
    if (out.failed) failures.push(`${r.label}: ${out.failed}`);
  }
  for (let i = 0; i < 3; i++) {
    for (const r of survivors(runsFor('labeled', prereleaseFirst))) {
      const out = await execute(server, r);
      if (out.failed) failures.push(`${r.label}: ${out.failed}`);
    }
  }
  return { body: server.body, failures };
}

// How many API calls an undisturbed run of X makes.
async function callCount(firstEvent) {
  const server = makeServer({ body: rawBody(NOTES_A), refSha: SHA_A, commits: { [SHA_A]: changelog(NOTES_A) } });
  const client = server.client();
  const res = await runComposite(stableRunFor(firstEvent).inputs, client.github, stableRunFor(firstEvent).context);
  assert.equal(res.failed, null, `undisturbed run failed: ${res.failed}`);
  return client.calls();
}

const formatted = body => /<!-- FORMATTER:v1 [^>]*mode=stable[^>]*-->\s*$/.test(body);

(async () => {
  let checks = 0;
  let failed = 0;
  const check = (ok, name, detail = '') => {
    checks++;
    if (ok) return;
    failed++;
    console.log(`FAIL: ${name}${detail ? `\n      ${detail}` : ''}`);
  };

  // 1. Static: every way the stable formatter is triggered for the release PR
  //    joins one concurrency group, and that group is not the prerelease
  //    formatter's (whose skipped runs would otherwise cancel stable runs).
  const triggers = ['opened', 'workflow_run'].filter(e => stable.on[eventName(e)]);
  const groups = [...new Set(triggers.map(e => groupOf(stable, e)))];
  check(groups.length === 1, 'all stable formatter triggers share one concurrency group', `groups: ${JSON.stringify(groups)}`);
  check(groupOf(stable, 'edited') !== groupOf(prerelease, 'edited'),
    'stable and prerelease formatters use different concurrency groups for the same PR',
    `both: ${groupOf(stable, 'edited')}`);
  // Another PR's runs (the job skipped) must not share the release PR's group.
  check(groupOf(stable, 'edited') !== groupOf(stable, 'edited', { number: PR + 1, login: 'someone' }),
    'the stable concurrency group is per PR', `both: ${groupOf(stable, 'edited')}`);
  // Release Please's App-token writes arrive as these events.
  const types = (stable.on.pull_request && stable.on.pull_request.types) || [];
  const missingTypes = ['opened', 'reopened', 'labeled', 'synchronize', 'edited'].filter(t => !types.includes(t));
  check(missingTypes.length === 0, 'the stable formatter runs on every event a release PR update emits',
    `missing: ${missingTypes.join(', ')}`);
  // The job gate, evaluated: release PRs by the App or the legacy bots run;
  // other PRs, unlabelled ones and other bases do not.
  for (const [pr, expected, label] of [
    [{}, true, 'App-authored release PR'],
    [{ login: 'github-actions[bot]' }, true, 'legacy github-actions[bot] release PR'],
    [{ login: 'release-please[bot]' }, true, 'legacy release-please[bot] release PR'],
    [{ login: 'MahtraDR' }, false, 'PR by a person'],
    [{ labels: ['autorelease: tagged'] }, false, 'PR without autorelease: pending'],
    [{ base: 'pre/beta' }, false, 'PR against pre/beta'],
  ]) {
    check(jobRuns(stable, 'edited', pr) === expected, `stable job ${expected ? 'runs' : 'skips'} for ${label}`);
  }

  // 2. Every ordering of one formatter run against a Release Please refresh.
  const firstEvent = stable.on.workflow_run ? 'workflow_run' : 'edited';
  const n = await callCount(firstEvent);
  const lost = [];
  let orderings = 0;
  for (const prereleaseFirst of [false, true]) {
    for (let kPush = 0; kPush <= n; kPush++) {
      for (let kEdit = kPush; kEdit <= n; kEdit++) {
        orderings++;
        const r = await scenario({ kPush, kEdit, prereleaseFirst, firstEvent });
        const ok = formatted(r.body) && r.body.includes(`/${REPO}/pull/202)`) && r.failures.length === 0;
        if (!ok) lost.push({ kPush, kEdit, prereleaseFirst, failures: r.failures,
          has202: r.body.includes('/pull/202)'), formatted: formatted(r.body) });
      }
    }
  }
  check(lost.length === 0, `final body holds the newest notes, formatted, for all ${orderings} orderings of X (${firstEvent}, ${n} API calls) and a refresh`,
    lost.slice(0, 4).map(l => JSON.stringify(l)).join('\n      ') + (lost.length > 4 ? `\n      ... ${lost.length} orderings lose` : ''));

  // The exact interleaving from #2129: X reads notes A, the refresh lands, a
  // run for the refresh formats B, then X writes. (On a branch where X and
  // the refresh's run share a group, the second run waits for X instead.)
  {
    const r = await scenario({ kPush: 1, kEdit: 1, prereleaseFirst: true, firstEvent });
    check(r.body.includes('/pull/202)') && formatted(r.body), '#2129 ordering: newest entry survives X\'s late write and 3 later runs',
      `final body:\n${r.body}`);
  }

  // 3. A stale formatted body heals on the next run instead of being skipped.
  for (const [label, sentinel] of [
    ['a sentinel without the source commit (formatter before this fix)', `<!-- FORMATTER:v1 sha=${action.runs.steps.find(s => s.id === 'compose').env.CONTRACT_SHA} mode=stable -->`],
    ['a sentinel naming an older release branch commit', null],
  ]) {
    // Formatted A, from a run while the branch was at A.
    const server = makeServer({ body: rawBody(NOTES_A), refSha: SHA_A,
      commits: { [SHA_A]: changelog(NOTES_A), [SHA_B]: changelog(NOTES_B) } });
    await execute(server, stableRunFor('edited'));
    assert.ok(server.body.includes('/pull/101)') && !server.body.includes('/pull/202)'));
    if (sentinel) server.body = server.body.replace(/<!-- FORMATTER:v1[^>]*-->/, sentinel);
    // The branch moves to B, and nothing rewrites the body (the lost edit).
    server.refSha = SHA_B; server.prHeadSha = SHA_B;
    const writes = server.writes;
    const res = await execute(server, stableRunFor('labeled'));
    check(!res.failed && server.body.includes('/pull/202)') && server.writes === writes + 1,
      `stale formatted body with ${label} is reformatted from the branch`, res.failed || server.body);
  }

  // 3b. The branch moves between compose and the re-read, with the body still
  //     unchanged (Release Please has pushed but not yet edited): that attempt
  //     must not PATCH; the next one composes from the new head.
  {
    const server = makeServer({ body: rawBody(NOTES_A), refSha: SHA_A, commits: { [SHA_A]: changelog(NOTES_A) } });
    let getRefs = 0;
    const client = server.client;
    server.client = () => client(async (k, name) => {
      if (name === 'git.getRef' && ++getRefs === 2) server.rpPush(SHA_B, NOTES_B);
    });
    const res = await execute(server, stableRunFor('edited'));
    check(!res.failed && getRefs >= 2 && server.writes === 1 && server.body.includes('/pull/202)'),
      'a head move between compose and re-read discards that attempt and writes once, from the new head',
      res.failed || `writes ${server.writes}, getRef calls ${getRefs}\n${server.body}`);
  }

  // 4. An up-to-date formatted body is left alone (no write).
  {
    const server = makeServer({ body: rawBody(NOTES_B), refSha: SHA_B, commits: { [SHA_B]: changelog(NOTES_B) } });
    await execute(server, stableRunFor('edited'));
    assert.equal(server.writes, 1);
    const writes = server.writes;
    const before = server.body;
    for (let i = 0; i < 3; i++) await execute(server, stableRunFor('labeled'));
    check(server.writes === writes && server.body === before, 'a current formatted body is not rewritten');
  }

  // 5. Output parity with the formatter it replaces, on the real 5.27.1
  //    release PR (#2749): Release Please's raw body, the release branch's
  //    CHANGELOG.md at its head, and the body the formatter wrote from the raw
  //    body on 2026-12-29 (sentinel excluded).
  {
    const real = realFixture();
    const server = makeServer({ body: real.rawBody, refSha: SHA_A, commits: { [SHA_A]: real.changelog }, titles: real.titles });
    const res = await execute(server, stableRunFor('edited'));
    const text = server.body.replace(/<!-- FORMATTER:v1[^>]*-->$/, '');
    check(!res.failed && text === real.formatted && formatted(server.body), 'real 5.27.1 release PR formats exactly as before',
      res.failed || `got:\n${server.body}`);
  }

  // 6. A merged or closed PR is never rewritten.
  {
    const server = makeServer({ body: rawBody(NOTES_B), refSha: SHA_B, commits: { [SHA_B]: changelog(NOTES_B) }, prState: 'closed' });
    const res = await execute(server, stableRunFor('edited'));
    check(!res.failed && server.writes === 0, 'a closed release PR is not rewritten', res.failed || '');
  }

  // 7. No CHANGELOG entry on the release branch: fail loudly, write nothing.
  {
    const server = makeServer({ body: rawBody(NOTES_B), refSha: SHA_B, commits: { [SHA_B]: '# Changelog\n' } });
    const res = await execute(server, stableRunFor('edited'));
    check(Boolean(res.failed) && server.writes === 0, 'a release branch without a CHANGELOG entry fails without writing', res.failed || server.body);
  }

  // 8. The prerelease formatter (body source, unchanged contract) still formats
  //    from the PR body and recomposes when the body changes before its
  //    final re-read.
  {
    const betaRun = { label: 'prerelease', noop: false, inputs: { mode: 'beta' },
      context: { eventName: 'pull_request', payload: payloadFor('edited'), repo: { owner: OWNER, repo: REPO },
        issue: { owner: OWNER, repo: REPO, number: PR } } };
    const sentinel = `<!-- FORMATTER:v1 sha=${action.runs.steps.find(s => s.id === 'compose').env.CONTRACT_SHA} mode=beta -->`;
    const server = makeServer({ body: rawBody(NOTES_A), refSha: SHA_A, commits: {} });
    const res = await execute(server, betaRun);
    check(!res.failed && server.body.endsWith(sentinel) && server.body.includes('/pull/101)'),
      'beta mode formats from the PR body with its existing sentinel', res.failed || server.body);
    const probe = makeServer({ body: rawBody(NOTES_A), refSha: SHA_A, commits: {} });
    const client = probe.client();
    await runComposite(betaRun.inputs, client.github, betaRun.context);
    const betaCalls = client.calls();
    // Injection points before the re-read (the last pulls.get before the write).
    const recomposed = [];
    for (let k = 0; k < betaCalls - 1; k++) {
      const srv = makeServer({ body: rawBody(NOTES_A), refSha: SHA_A, commits: {} });
      const r = await execute(srv, betaRun, async i => { if (i === k) srv.rpEdit(NOTES_B); });
      if (r.failed || !srv.body.includes('/pull/202)')) recomposed.push(k);
    }
    check(recomposed.length === 0, `beta mode recomposes when the body changes before its final re-read (${betaCalls - 1} points)`,
      `lost at call(s) ${recomposed.join(', ')}`);
  }

  // 9. A bullet's PR lookup that fails with anything but 404 (a 403 rate
  //    limit is never retried; a 429 or 5xx can outlast the retries) fails the
  //    run without writing, so the sentinel never marks a body missing a note
  //    as current. The next healthy run writes the full notes. A 404 (a
  //    "#NNN" naming an issue) still skips only that bullet.
  for (const status of [403, 429, 500]) {
    const server = makeServer({ body: rawBody(NOTES_B), refSha: SHA_B, commits: { [SHA_B]: changelog(NOTES_B) } });
    server.lookupErrors[202] = status;
    const res = await execute(server, stableRunFor('edited'));
    check(Boolean(res.failed) && server.writes === 0,
      `a ${status} on one bullet's PR lookup fails the run without writing`, res.failed || server.body);
    server.lookupErrors = {};
    const rerun = await execute(server, stableRunFor('labeled'));
    check(!rerun.failed && server.writes === 1 && server.body.includes('/pull/101)') && server.body.includes('/pull/202)'),
      `after a ${status} lookup failure, the next run writes both bullets`, rerun.failed || server.body);
  }
  {
    const notes = entry('5.23.1', '2026-10-29', [101, 202, 303]);
    const server = makeServer({ body: rawBody(notes), refSha: SHA_B, commits: { [SHA_B]: changelog(notes) } });
    const res = await execute(server, stableRunFor('edited'));
    check(!res.failed && server.writes === 1 && server.body.includes('/pull/202)') && !server.body.includes('303'),
      'a 404 on one bullet\'s PR lookup skips only that bullet', res.failed || server.body);
  }

  console.log(`${checks - failed}/${checks} checks passed`);
  if (failed) process.exit(1);
  console.log('PASS: stable release PR body formatter (single writer, branch-sourced notes)');
})().catch(e => { console.error(e); process.exit(1); });

function realFixture() {
  const lines = [
    ['all', 'drop detachable-client connections that open with an HTTP request line', 2750, '5cf5b97'],
    ['all', 'ignore Gemfile plugins in gem check', 2761, '2a79552'],
    ['all', 'rebuild settings-backed UserDefs memos when the YAML changes', 2763, 'c17a7c3'],
    ['all', 'verify the EAccess certificate against a built-in copy', 2751, 'ff3b75a'],
    ['dr', 'a bare TIE no longer reads a late WEAR "You attach" reply as tied', 2759, '635df6b'],
    ['dr', 'check_consumables counts a consumable that reached the hand before the belt untie retry got "Untie what?"', 2748, '9efc99b'],
    ['dr', 'DRCC.check_consumables unties a consumable the crafting belt lists instead of buying another', 2746, 'cc63af6'],
    ['dr', 'DRCC.find_recipe2 stops after the read when the chapter lists no such recipe', 2753, 'd69a9e7'],
    ['dr', 'gem pouch fill ties after "too valuable to leave untied"', 2752, '240fd8d'],
    ['dr', 'wear_item? counts a success reply only once the item is worn', 2760, '1fe3872'],
    ['gs', 'handle ooze engulfment in Spell.cast', 2757, 'f5ce12c'],
  ];
  const top = [
    `## [5.27.1](https://github.com/${OWNER}/${REPO}/compare/v5.27.0...v5.27.1) (2026-12-29)`, '', '', '### Bug Fixes', '',
    ...lines.map(([scope, text, n, sha]) =>
      `* **${scope}:** ${text} (${issueLink(n)}) ([${sha}](https://github.com/${OWNER}/${REPO}/commit/${sha}0000000000000000000000000000000000))`),
  ].join('\n');
  const titles = Object.fromEntries(lines.map(([scope, text, n]) => [n, `fix(${scope}): ${text}`]));
  const link = n => `[#${n}](https://github.com/${OWNER}/${REPO}/pull/${n})`;
  const bullets = scope => lines.filter(l => l[0] === scope).sort((a, b) => a[2] - b[2]).map(([, text, n]) => `* ${text} (${link(n)})`);
  const formattedBody = [
    'Lich v5.27.1 (2026-12-29)', '',
    '### Bug Fixes (general)', '', ...bullets('all'), '',
    '### Bug Fixes (dr)', '', ...bullets('dr'), '',
    '### Bug Fixes (gs)', '', ...bullets('gs'), '',
    '---',
    'This PR was generated with [Release Please](https://github.com/googleapis/release-please#release-please). See [documentation](https://github.com/googleapis/release-please#release-please).',
    '', '',
  ].join('\n');
  return {
    rawBody: rawBody(top),
    changelog: `# Changelog\n\n${top}\n\n## [5.27.0](https://github.com/${OWNER}/${REPO}/compare/v5.26.0...v5.27.0) (2026-12-24)\n\n\n### Bug Fixes\n\n* **dr:** older ([#2700](https://github.com/${OWNER}/${REPO}/issues/2700))\n`,
    titles: { ...titles, 2700: 'fix(dr): older' },
    formatted: formattedBody,
  };
}
JS
