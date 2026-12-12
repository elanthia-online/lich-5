#!/usr/bin/env bash
# Execute prepare-stable-release.yaml's "candidate Release Please PR includes
# every releaseable commit" step with inert GitHub API stubs.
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
  workflow = YAML.safe_load(STDIN.read)
  workflow['on'] = workflow.delete(true) if workflow.key?(true)
  puts JSON.generate(workflow)
`;
const source = fs.readFileSync('.github/workflows/prepare-stable-release.yaml', 'utf8');
assert.doesNotMatch(source, /[^\x00-\x7f]/);
const parsed = spawnSync('ruby', ['-e', yamlToJson], { input: source, encoding: 'utf8' });
assert.equal(parsed.status, 0, parsed.stderr || String(parsed.error));
const workflow = JSON.parse(parsed.stdout);
const step = workflow.jobs.stable.steps.find(s =>
  s.name === 'Guard: candidate Release Please PR includes every releaseable commit');
assert.ok(step, 'guard step not found');
assert.match(step.uses, /^actions\/github-script@[0-9a-f]{40}$/);
const script = step.with.script;
assert.doesNotMatch(script, /\$\{\{/);
const guard = new vm.Script(`(async () => { ${script}\n})()`);

const BRANCH = 'release-please--branches--main';
const OLD_SHA = 'a'.repeat(40);
const NEW_SHA = 'b'.repeat(40);
const SHAS = ['1'.repeat(40), '2'.repeat(40), '3'.repeat(40)];
const changelog = shas => Buffer.from(
  `# Changelog\n${shas.map(s => `* fix ([${s.slice(0, 7)}](https://github.com/o/r/commit/${s}))`).join('\n')}\n`
).toString('base64');

let cases = 0;
// reads: what each successive getContent call on the branch returns.
async function run({ shas = SHAS, reads = [SHAS], pulls, fileType = 'file' } = {}) {
  const calls = [];
  const delays = [];
  const result = { failed: null, notice: null };
  let n = 0;
  const pr = { number: 2527, user: { login: 'eo-release-bot[bot]' },
    labels: [{ name: 'autorelease: pending' }],
    // pulls.list still reports the pre-push head, as observed in run 48942508842.
    head: { ref: BRANCH, sha: OLD_SHA } };
  const github = {
    paginate: async (fn, args) => {
      assert.equal(fn, github.rest.pulls.list);
      assert.equal(args.base, 'main');
      return pulls || [pr];
    },
    rest: {
      pulls: { list: () => {} },
      repos: { getContent: async args => {
        calls.push(args.ref);
        if (args.ref === OLD_SHA) return { data: { type: 'file', content: changelog([]) } };
        const body = reads[Math.min(n++, reads.length - 1)];
        return { data: { type: fileType, content: changelog(body) } };
      } }
    }
  };
  cases++;
  await guard.runInNewContext({
    github, Buffer, Promise,
    context: { repo: { owner: 'elanthia-online', repo: 'lich-5' } },
    process: { env: { RELEASEABLE_SHAS: shas.join(','), APP_BOT_LOGIN: 'eo-release-bot[bot]' } },
    setTimeout: (fn, ms) => { delays.push(ms); fn(); },
    core: {
      info: () => {},
      notice: msg => { result.notice = msg; },
      setFailed: msg => { result.failed = msg; }
    }
  });
  return { ...result, calls, delays };
}

(async () => {
  // Stale PR head: the guard reads the branch, never the reported head SHA.
  let r = await run();
  assert.equal(r.failed, null);
  assert.match(r.notice, /#2527 includes all 3 releaseable commit\(s\)/);
  assert.deepEqual(r.calls, [`refs/heads/${BRANCH}`]);
  assert.deepEqual(r.delays, []);

  // Branch read briefly stale: passes once a re-read sees every commit.
  r = await run({ reads: [[], SHAS.slice(0, 2), SHAS] });
  assert.equal(r.failed, null);
  assert.equal(r.calls.length, 3);
  assert.equal(r.delays.length, 2);

  // Genuinely missing commit: fails after the bounded re-reads, naming it.
  r = await run({ reads: [SHAS.slice(0, 2)] });
  assert.equal(r.failed, `Candidate Release Please PR #2527 omits releaseable commit(s): ${SHAS[2]}.`);
  assert.equal(r.notice, null);
  assert.equal(r.calls.length, 5);
  assert.equal(r.delays.length, 4);
  assert.ok(r.delays.every(ms => ms > 0));

  // A head SHA that moved on is never consulted, even when it is current.
  r = await run({ pulls: [{ number: 9, user: { login: 'eo-release-bot[bot]' },
    labels: [{ name: 'autorelease: pending' }], head: { ref: BRANCH, sha: NEW_SHA } }] });
  assert.equal(r.failed, null);
  assert.deepEqual(r.calls, [`refs/heads/${BRANCH}`]);

  // Unchanged failure paths.
  r = await run({ shas: [] });
  assert.equal(r.failed, 'Release Please canary received no releaseable commit SHAs.');
  r = await run({ pulls: [] });
  assert.match(r.failed, /produced no open pending release PR/);
  r = await run({ pulls: [{ number: 3, user: { login: 'someone' },
    labels: [{ name: 'autorelease: pending' }], head: { ref: BRANCH, sha: NEW_SHA } }] });
  assert.match(r.failed, /produced no open pending release PR/);
  r = await run({ fileType: 'dir' });
  assert.equal(r.failed, 'Could not read CHANGELOG.md from candidate Release Please PR #2527.');
  assert.equal(r.calls.length, 1);

  console.log(`PASS: release PR changelog guard; ${cases} inert cases`);
})().catch(error => { console.error(error); process.exitCode = 1; });
JS
