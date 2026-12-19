#!/usr/bin/env bash
# Execute the actual workflow condition and script with inert GitHub API stubs.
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
  # Psych can interpret YAML's unquoted on key as true.
  workflow['on'] = workflow.delete(true) if workflow.key?(true)
  puts JSON.generate(workflow)
`;
function parseWorkflow(source) {
  const result = spawnSync('ruby', ['-e', yamlToJson], { input: source, encoding: 'utf8' });
  assert.equal(result.status, 0, result.stderr || String(result.error));
  return JSON.parse(result.stdout);
}

function guardFrom(workflow) {
  assert.deepEqual(Object.keys(workflow.on), ['pull_request_target']);
  assert.deepEqual(workflow.on.pull_request_target.types,
    ['opened', 'reopened', 'synchronize', 'ready_for_review', 'edited']);
  assert.deepEqual(workflow.permissions, { 'pull-requests': 'write' });
  assert.equal(workflow.concurrency.group, 'guard-prepr-${{ github.event.pull_request.number }}');
  assert.equal(workflow.concurrency['cancel-in-progress'], true);
  assert.deepEqual(Object.keys(workflow.jobs), ['block']);
  const job = workflow.jobs.block;
  assert.equal(job.steps.length, 1);
  const step = job.steps[0];
  assert.match(step.uses, /^actions\/github-script@[0-9a-f]{40}$/);
  assert.equal(step.if, undefined);
  assert.equal(step.env, undefined);
  assert.equal(job.permissions, undefined);
  const condition = job.if.trim().replace(/^\$\{\{\s*/, '').replace(/\s*\}\}$/, '');
  const script = step.with.script;
  assert.doesNotMatch(script, /\$\{\{/);
  return {
    allowed: pr => vm.runInNewContext(condition, {
      // GitHub string equality ignores case; normalize the compared fields.
      github: { event: { pull_request: { ...pr,
        state: pr.state.toLowerCase(),
        base: { ...pr.base, ref: pr.base.ref.toLowerCase() }
      } } },
      startsWith: (value, prefix) => value.toLowerCase().startsWith(prefix.toLowerCase())
    }),
    execute: new vm.Script(`(async () => { ${script}\n})()`)
  };
}

const source = fs.readFileSync('.github/workflows/guard-pre-branch-pr.yaml', 'utf8');
assert.doesNotMatch(source, /[^\x00-\x7f]/);
const workflow = parseWorkflow(source);
const guard = guardFrom(workflow);

// Equivalent YAML with different layout must extract the same executable data.
// JSON is a YAML subset and removes every indentation/string-split assumption.
assert.deepEqual(parseWorkflow(JSON.stringify(workflow)), workflow);
guardFrom(parseWorkflow(JSON.stringify(workflow)));
for (const mutate of [
  w => { w.on = { workflow_dispatch: {} }; },
  w => { w.permissions.actions = 'write'; },
  w => { w.concurrency['cancel-in-progress'] = false; }
]) {
  const changed = structuredClone(workflow);
  mutate(changed);
  assert.throws(() => guardFrom(changed));
}

let cases = 0;
async function run(overrides = {}) {
  const writes = [];
  const repository = { id: 123, full_name: 'elanthia-online/lich-5' };
  const pr = { number: 6, state: 'open',
    base: { ref: 'main', repo: { ...repository } },
    head: { ref: 'pre/beta', repo: { ...repository } } };
  if (overrides.pr) overrides.pr(pr);
  const context = { eventName: 'pull_request_target', actor: 'contributor',
    repo: { owner: 'elanthia-online', repo: 'lich-5' },
    payload: { action: overrides.action || 'opened', pull_request: pr } };
  // No permission lookup, workflow cancellation, checkout or network client exists.
  const github = { rest: {
    pulls: { update: async args => {
      if (overrides.closeError) throw new Error('Close failed');
      writes.push(['close', args]);
    } },
    issues: { createComment: async args => {
      if (overrides.commentError) throw new Error('Comment failed');
      writes.push(['comment', args]);
    } }
  } };
  cases++;
  const triggered = workflow.on.pull_request_target.types.includes(context.payload.action);
  if (triggered && guard.allowed(pr)) {
    try {
      await guard.execute.runInNewContext({ github, context });
    } catch (error) {
      return { writes, error: error.message };
    }
  }
  return { writes, error: null };
}

function expectClosed(result, number = 6) {
  assert.equal(result.error, null);
  assert.deepEqual(result.writes.map(([kind]) => kind), ['comment', 'close']);
  for (const [, args] of result.writes) {
    assert.equal(args.owner, 'elanthia-online');
    assert.equal(args.repo, 'lich-5');
    assert.equal(args.issue_number || args.pull_number, number);
  }
  assert.match(result.writes[0][1].body, /originating open PRs/);
  assert.equal(result.writes[1][1].state, 'closed');
}

(async () => {
  for (const action of workflow.on.pull_request_target.types) {
    expectClosed(await run({ action }));
  }
  for (const head of ['pre/beta/train', 'pre/beta-next', 'PRE/BETA', 'Pre/Beta-x',
    'pre/beta"); throw new Error("injected")']) {
    expectClosed(await run({ pr: p => { p.head.ref = head; } }));
  }
  expectClosed(await run({ pr: p => { p.number = 42; } }), 42);
  expectClosed(await run({ pr: p => { p.base.ref = 'MAIN'; } }));
  // The existing guard also closes a qualifying fork's own PR, never its runs.
  expectClosed(await run({ pr: p => { p.head.repo = { id: 999, full_name: 'outsider/lich-5' }; } }));
  expectClosed(await run({ pr: p => { p.head.repo = null; } }));
  for (const pr of [
    p => { p.state = 'closed'; },
    p => { p.head.ref = 'feature'; },
    p => { p.head.ref = 'main'; },
    p => { p.base.ref = 'staging'; },
    p => { p.base.ref = 'pre/beta'; },
    p => { p.base.ref = 'pre/beta/train'; },
    p => { p.head.ref = 'release-please--branches--pre/beta'; p.base.ref = 'pre/beta'; }
  ]) {
    assert.deepEqual(await run({ pr }), { writes: [], error: null });
  }
  assert.deepEqual(await run({ action: 'closed' }), { writes: [], error: null });
  const commentFailure = await run({ commentError: true });
  assert.equal(commentFailure.error, 'Comment failed');
  assert.equal(commentFailure.writes.length, 0);
  const closeFailure = await run({ closeError: true });
  assert.equal(closeFailure.error, 'Close failed');
  assert.deepEqual(closeFailure.writes.map(([kind]) => kind), ['comment']);
  console.log(`PASS: automatic PR guard; ${cases} inert cases, YAML formatting and invalid-policy checks`);

  // Exercise the actual CI preflight for both supported event types.
  const ci = parseWorkflow(fs.readFileSync('.github/workflows/ci.yml', 'utf8'));
  const preflight = ci.jobs.test.steps.find(step => step.id === 'preflight').with.script;
  const classify = new vm.Script(`(async () => { ${preflight}\n})()`);

  // Run the real preflight on one change; returns should_test.
  async function shouldTest(eventName, paths) {
    const files = paths.map(filename => ({ filename, status: 'modified' }));
    const outputs = {};
    await classify.runInNewContext({
      context: { repo: { owner: 'fixture', repo: 'fixture' }, eventName,
        payload: { pull_request: { number: 6 }, before: 'before' }, sha: 'after' },
      github: { paginate: async () => files, rest: {
        pulls: { listFiles: () => {} },
        repos: { compareCommits: async () => ({ data: { files } }) }
      } },
      core: { notice: () => {}, setOutput: (key, value) => { outputs[key] = value; } }
    });
    return outputs.should_test;
  }

  // The workflow tests that workflow_guard runs, the ones IGNORES skips and the
  // ones the header documents must be the same set, so a new workflow test
  // cannot silently trigger (or silently skip) the RSpec matrix.
  // Every active line of the job's run blocks must be a plain
  // `bash .github/tests/<path>.sh`, so a commented-out or reworded command is
  // never counted as a running test; a new command form needs this parser updated.
  const guardTests = [...new Set(ci.jobs.workflow_guard.steps
    .flatMap(step => (step.run || '').split('\n'))
    .map(line => line.trim())
    .filter(line => line && !line.startsWith('#'))
    .map(line => {
      const match = line.match(/^bash (\.github\/tests\/[\w./-]+\.sh)$/);
      assert.ok(match, `Unexpected workflow_guard command: ${line}`);
      return match[1];
    }))].sort();
  assert.ok(guardTests.length >= 5, `workflow_guard runs ${guardTests.length} test(s)`);
  for (const test of guardTests) assert.ok(fs.existsSync(test), `${test} is missing`);
  // Evaluate the IGNORES literal itself, so quoting and comments read the way
  // the preflight reads them.
  const ignoresSource = preflight.match(/const IGNORES = \[([\s\S]*?)\];/);
  assert.ok(ignoresSource, 'IGNORES array not found');
  const ignores = Array.from(vm.runInNewContext(`[${ignoresSource[1]}]`, {}, { timeout: 1000 }));
  assert.ok(ignores.length > 0 && ignores.every(p => typeof p === 'string'), 'IGNORES must be a list of strings');
  assert.deepEqual(ignores.filter(p => p.startsWith('.github/tests/')).sort(), guardTests,
    'IGNORES must list exactly the tests workflow_guard runs');
  const ciSource = fs.readFileSync('.github/workflows/ci.yml', 'utf8').replace(/\r\n/g, '\n');
  const header = ciSource.match(/small ignore set:\n([\s\S]*?)\n# - If ANY/);
  assert.ok(header, 'ignore-set header not found');
  const documented = [...header[1].matchAll(/^# {5}(\S+)/gm)].map(m => m[1]);
  assert.deepEqual([...documented].sort(), [...ignores].sort(),
    'the ci.yml header must document exactly the IGNORES entries');

  // Behaviour, independent of how IGNORES is written: of every file under
  // .github/tests, the preflight skips RSpec for exactly the ones workflow_guard
  // runs. Markdown is the exception: the repo-wide '**/*.md' rule skips it, so it
  // is checked against that rule instead. The synthetic README keeps that
  // exception tested while no Markdown file is tracked here.
  const walk = dir => fs.readdirSync(dir, { withFileTypes: true }).flatMap(entry =>
    entry.isDirectory() ? walk(`${dir}/${entry.name}`) : [`${dir}/${entry.name}`]);
  const testTree = [...new Set([...walk('.github/tests'), '.github/tests/README.md'])].sort();
  for (const test of guardTests) assert.ok(testTree.includes(test), `${test} is outside .github/tests`);
  const markdownIgnored = ignores.includes('**/*.md');
  const skipped = [];
  for (const file of testTree) {
    const verdicts = [await shouldTest('pull_request', [file]), await shouldTest('push', [file])];
    assert.equal(verdicts[0], verdicts[1], `${file}: pull_request and push disagree`);
    if (markdownIgnored && file.endsWith('.md')) {
      assert.equal(verdicts[0], 'false', `${file}: the '**/*.md' rule must skip RSpec`);
      continue;
    }
    if (verdicts[0] === 'false') skipped.push(file);
  }
  assert.deepEqual(skipped, guardTests, 'the preflight must skip RSpec for exactly the workflow_guard tests');

  const guardFiles = ['.github/workflows/guard-pre-branch-pr.yaml', '.github/workflows/ci.yml', ...guardTests];
  let preflightCases = 0;
  for (const eventName of ['pull_request', 'push']) {
    for (const [paths, expected] of [
      [guardFiles, 'false'],
      ...guardTests.map(test => [[test], 'false']),
      [[...guardFiles, 'lib/lich.rb'], 'true'],
      [['spec/example_spec.rb'], 'true'],
      [['Gemfile'], 'true'],
      [['.ruby-version'], 'true'],
      [['.github/tests/test-other.sh'], 'true'],
      [[], 'true']
    ]) {
      const files = paths.map(filename => ({ filename, status: 'modified' }));
      const outputs = {};
      await classify.runInNewContext({
        context: { repo: { owner: 'fixture', repo: 'fixture' }, eventName,
          payload: { pull_request: { number: 6 }, before: 'before' }, sha: 'after' },
        github: { paginate: async () => files, rest: {
          pulls: { listFiles: () => {} },
          repos: { compareCommits: async () => ({ data: { files } }) }
        } },
        core: { notice: () => {}, setOutput: (key, value) => { outputs[key] = value; } }
      });
      assert.equal(outputs.should_test, expected, `${eventName}: ${paths.join(', ')}`);
      preflightCases++;
    }
    // The cases the ci.yml header spells out: an ignored workflow test alone
    // skips RSpec, the same test beside an RSpec example runs it, and a
    // dependency lock file alone runs it.
    for (const [paths, expected] of [
      [['.github/tests/test-guard-pre-branch-pr.sh'], 'false'],
      [['.github/tests/test-guard-pre-branch-pr.sh', 'spec/lib/windows_runtime_observer_spec.rb'], 'true'],
      [['Gemfile.lock'], 'true']
    ]) {
      assert.equal(await shouldTest(eventName, paths), expected, `${eventName}: ${paths.join(', ')}`);
      preflightCases++;
    }
  }

  // A lookup that fails is not a lookup that found nothing. When the API call
  // rejects, the preflight rejects too and sets no output: the step fails,
  // and neither RSpec nor the "skipped" step runs (see the checks below).
  let lookupFailures = 0;
  for (const eventName of ['pull_request', 'push']) {
    const outputs = {};
    const unavailable = async () => { throw new Error('API unavailable'); };
    await assert.rejects(classify.runInNewContext({
      context: { repo: { owner: 'fixture', repo: 'fixture' }, eventName,
        payload: { pull_request: { number: 6 }, before: 'before' }, sha: 'after' },
      github: { paginate: unavailable, rest: {
        pulls: { listFiles: () => {} },
        repos: { compareCommits: unavailable }
      } },
      core: { notice: () => {}, setOutput: (key, value) => { outputs[key] = value; } }
    }), /API unavailable/, `${eventName}: a rejected lookup must reject the preflight`);
    assert.ok(!('should_test' in outputs), `${eventName}: a rejected lookup must not set should_test`);
    lookupFailures++;
  }
  // That failure stays a failure only while no later step opts in to running
  // after one: the preflight must not continue on error, and every other
  // step of the job must be gated on should_test without a status function,
  // so GitHub's implicit success() skips them all.
  const testSteps = ci.jobs.test.steps;
  const preflightStep = testSteps.find(step => step.id === 'preflight');
  assert.ok(!('continue-on-error' in preflightStep), 'the preflight step must not continue on error');
  assert.ok(!('continue-on-error' in ci.jobs.test), 'the test job must not continue on error');
  for (const step of testSteps.filter(step => step !== preflightStep)) {
    const label = step.name || step.uses;
    const gate = String(step.if || '');
    assert.match(gate, /^steps\.preflight\.outputs\.should_test [!=]= 'true'$/, `${label}: gate on should_test`);
    assert.doesNotMatch(gate, /always\(\)|failure\(\)|cancelled\(\)/, `${label}: must not run after a failed preflight`);
  }
  const skipSteps = testSteps.filter(step => String(step.if || '').includes("!= 'true'"));
  assert.equal(skipSteps.length, 1, 'exactly one step reports the skip');
  console.log(`PASS: RSpec preflight; ${preflightCases} inert cases, ${lookupFailures} rejected lookups, failure stays red`);
})().catch(error => { console.error(error); process.exitCode = 1; });
JS
