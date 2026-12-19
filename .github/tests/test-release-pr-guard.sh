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
const PENDING = [{ name: 'autorelease: pending' }];
const BOT = { login: 'eo-release-bot[bot]' };
// A release PR as the REST API returns it. Its head SHA is the pre-push one,
// as pulls.list reported in run 48942508842.
const releasePr = (over = {}) => ({ number: 2527, state: 'open', user: BOT, labels: PENDING,
  base: { ref: 'main' }, head: { ref: BRANCH, sha: OLD_SHA }, ...over });
// Release Please's `pr` output: its own PullRequest shape, labels as strings.
const rpOutput = number => JSON.stringify({ headBranchName: BRANCH, baseBranchName: 'main', number,
  title: 'chore(main): release 5.99.0', body: '', labels: ['autorelease: pending'], files: [] });

// Each list is what successive calls return; the last entry repeats.
//   reads: CHANGELOG commits per getContent call on the branch
//   lists: open PRs per pulls.list call
//   gets:  PR per pulls.get call
async function run({ shas = SHAS, reads = [SHAS], lists = [[releasePr()]], gets = [releasePr()],
  rpPr = '', fileType = 'file' } = {}) {
  const calls = [];
  const listed = [];
  const fetched = [];
  const delays = [];
  let timerPending = false;
  const assertTimerFired = request => {
    assert.ok(!timerPending, `${request} started while a retry timer was pending`);
  };
  const result = { failed: null, notice: null, warnings: [] };
  const next = (seq, i) => seq[Math.min(i, seq.length - 1)];
  const github = {
    paginate: async (fn, args) => {
      assertTimerFired('paginate');
      assert.equal(fn, github.rest.pulls.list);
      assert.equal(args.base, 'main');
      assert.equal(args.state, 'open');
      listed.push(args);
      return next(lists, listed.length - 1);
    },
    rest: {
      pulls: {
        list: () => {},
        get: async args => {
          assertTimerFired('pulls.get');
          fetched.push(args.pull_number);
          return { data: next(gets, fetched.length - 1) };
        }
      },
      repos: { getContent: async args => {
        assertTimerFired('repos.getContent');
        calls.push(args.ref);
        if (args.ref === OLD_SHA) return { data: { type: 'file', content: changelog([]) } };
        return { data: { type: fileType, content: changelog(next(reads, calls.length - 1)) } };
      } }
    }
  };
  cases++;
  await guard.runInNewContext({
    github, Buffer, Promise,
    context: { repo: { owner: 'elanthia-online', repo: 'lich-5' } },
    process: { env: { RELEASEABLE_SHAS: shas.join(','), APP_BOT_LOGIN: 'eo-release-bot[bot]', RP_PR: rpPr } },
    setTimeout: (fn, ms) => {
      assert.ok(!timerPending, 'scheduled a retry while a retry timer was pending');
      delays.push(ms);
      timerPending = true;
      // Let promise continuations run before firing, so a missing await is visible.
      setImmediate(() => {
        timerPending = false;
        fn();
      });
    },
    core: {
      info: () => {},
      warning: msg => { result.warnings.push(msg); },
      notice: msg => { result.notice = msg; },
      setFailed: msg => { result.failed = msg; }
    }
  });
  assert.ok(!timerPending, 'guard finished while a retry timer was pending');
  return { ...result, calls, listed: listed.length, fetched, delays };
}

const NO_PR = /^Release Please produced no open pending release PR for the detected releaseable commits \(/;

(async () => {
  // The guard step is wired to Release Please's output.
  assert.equal(step.env.RP_PR, '${{ steps.rp.outputs.pr }}');
  assert.ok(workflow.jobs.stable.steps.some(s => s.id === 'rp' && /release-please-action/.test(s.uses)));

  // Stale PR head: the guard reads the branch, never the reported head SHA.
  let r = await run();
  assert.equal(r.failed, null);
  assert.match(r.notice, /#2527 includes all 3 releaseable commit\(s\)/);
  assert.deepEqual(r.calls, [`refs/heads/${BRANCH}`]);
  assert.deepEqual(r.delays, []);
  assert.equal(r.listed, 1);
  assert.deepEqual(r.fetched, []);

  // Branch read briefly stale: passes once a re-read sees every commit.
  r = await run({ reads: [[], SHAS.slice(0, 2), SHAS] });
  assert.equal(r.failed, null);
  assert.equal(r.calls.length, 3);
  assert.deepEqual(r.delays, [5000, 5000], 'expected two retry waits of 5000 ms');

  // Genuinely missing commit: fails after the bounded re-reads, naming it.
  r = await run({ reads: [SHAS.slice(0, 2)] });
  assert.equal(r.failed, `Candidate Release Please PR #2527 omits releaseable commit(s): ${SHAS[2]}.`);
  assert.equal(r.notice, null);
  assert.equal(r.calls.length, 5);
  assert.deepEqual(r.delays, [5000, 5000, 5000, 5000]);

  // A head SHA that moved on is never consulted, even when it is current.
  r = await run({ lists: [[releasePr({ number: 9, head: { ref: BRANCH, sha: NEW_SHA } })]] });
  assert.equal(r.failed, null);
  assert.deepEqual(r.calls, [`refs/heads/${BRANCH}`]);
  assert.deepEqual(r.delays, []);

  // Release Please just created the PR: the list does not show it yet, but
  // the output names it, so the guard confirms it by number and never lists.
  r = await run({ rpPr: rpOutput(2527), lists: [[]] });
  assert.equal(r.failed, null);
  assert.match(r.notice, /#2527 includes all 3/);
  assert.deepEqual(r.fetched, [2527]);
  assert.equal(r.listed, 0);
  assert.deepEqual(r.delays, []);

  // The output names the PR before its label lands: re-checked until it does.
  r = await run({ rpPr: rpOutput(2527), gets: [releasePr({ labels: [] }), releasePr({ labels: [] }), releasePr()] });
  assert.equal(r.failed, null);
  assert.deepEqual(r.fetched, [2527, 2527, 2527]);
  assert.equal(r.calls.length, 1);
  assert.deepEqual(r.delays, [5000, 5000]);

  // The PR the output names never qualifies: fails after the bounded
  // re-checks, saying why, without reading the CHANGELOG.
  for (const [over, why] of [
    [{ labels: [] }, 'no autorelease: pending label'],
    [{ state: 'closed' }, 'state closed'],
    [{ base: { ref: 'beta' } }, 'base beta'],
    [{ user: { login: 'someone' } }, 'author someone'],
  ]) {
    r = await run({ rpPr: rpOutput(2527), gets: [releasePr(over)] });
    assert.equal(r.failed, `Release Please produced no open pending release PR for the detected releaseable commits (Release Please PR #2527: ${why}).`);
    assert.equal(r.fetched.length, 5);
    assert.deepEqual(r.delays, [5000, 5000, 5000, 5000]);
    assert.deepEqual(r.calls, []);
    assert.equal(r.listed, 0);
  }

  // "No code changes" placeholder (number 0), a missing or non-numeric
  // number, and unreadable JSON all fall back to the list.
  for (const rpPr of [rpOutput(0), JSON.stringify({ headBranchName: BRANCH }), rpOutput('abc'), 'null', '{oops']) {
    r = await run({ rpPr });
    assert.equal(r.failed, null, rpPr);
    assert.deepEqual(r.fetched, [], rpPr);
    assert.equal(r.listed, 1, rpPr);
    assert.equal(r.warnings.length, rpPr === '{oops' ? 1 : 0, rpPr);
    assert.deepEqual(r.delays, [], rpPr);
  }

  // No output and a list that is stale at first: re-listed until the PR, and
  // then its label, appear.
  r = await run({ lists: [[], [releasePr({ labels: [] })], [releasePr()]] });
  assert.equal(r.failed, null);
  assert.equal(r.listed, 3);
  assert.deepEqual(r.delays, [5000, 5000]);
  assert.equal(r.calls.length, 1);

  // The PR found on one attempt and its CHANGELOG catching up on the next.
  r = await run({ lists: [[], [releasePr()]], reads: [[], SHAS] });
  assert.equal(r.failed, null);
  assert.equal(r.listed, 3);
  assert.equal(r.calls.length, 2);
  assert.deepEqual(r.delays, [5000, 5000]);

  // Unchanged failure paths, now after the bounded re-checks.
  r = await run({ shas: [] });
  assert.equal(r.failed, 'Release Please canary received no releaseable commit SHAs.');
  assert.equal(r.listed, 0);
  assert.deepEqual(r.delays, []);
  r = await run({ lists: [[]] });
  assert.equal(r.failed, 'Release Please produced no open pending release PR for the detected releaseable commits (none in the open PR list).');
  assert.equal(r.listed, 5);
  assert.deepEqual(r.delays, [5000, 5000, 5000, 5000]);
  r = await run({ lists: [[releasePr({ number: 3, user: { login: 'someone' } })]] });
  assert.match(r.failed, NO_PR);
  assert.deepEqual(r.delays, [5000, 5000, 5000, 5000]);
  r = await run({ lists: [[releasePr({ labels: [{ name: 'autorelease: tagged' }] })]] });
  assert.match(r.failed, NO_PR);
  assert.deepEqual(r.delays, [5000, 5000, 5000, 5000]);
  r = await run({ fileType: 'dir' });
  assert.equal(r.failed, 'Could not read CHANGELOG.md from candidate Release Please PR #2527.');
  assert.equal(r.calls.length, 1);
  assert.deepEqual(r.delays, []);
  r = await run({ rpPr: rpOutput(2527), fileType: 'dir' });
  assert.equal(r.failed, 'Could not read CHANGELOG.md from candidate Release Please PR #2527.');
  assert.deepEqual(r.delays, []);

  console.log(`PASS: release PR changelog guard; ${cases} inert cases`);
})().catch(error => { console.error(error); process.exitCode = 1; });
JS
