#!/usr/bin/env bash
# Fast offline test suite for the Command Code Mod and Herdr plugin scripts.
# Requires Node 22.6+ (native TypeScript type stripping) and POSIX sh.
set -euo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT

pass() { printf '  ok: %s\n' "$*"; }
fail() { printf 'FAIL: %s\n' "$*" >&2; exit 1; }

# --- 1. Mod unit tests (CLI fallback + direct Unix socket IPC) -------------
printf '1/2 testing src/herdr-agent-state.ts...\n'

FAKE_HERDR="$TMP_DIR/fake-herdr"
FAKE_LOG="$TMP_DIR/herdr.log"
cat >"$FAKE_HERDR" <<'EOF'
#!/bin/sh
printf '%s\n' "$*" >> "$FAKE_LOG"
exit 0
EOF
chmod +x "$FAKE_HERDR"

FAKE_LOG="$FAKE_LOG" \
TMP_DIR="$TMP_DIR" \
HERDR_ENV=1 \
HERDR_BIN_PATH="$FAKE_HERDR" \
HERDR_PANE_ID="w1:p2" \
REPO_DIR="$REPO_DIR" \
node --input-type=module <<'EOF'
import assert from 'node:assert/strict';
import fs from 'node:fs';
import net from 'node:net';
import {pathToFileURL} from 'node:url';

const modUrl = pathToFileURL(`${process.env.REPO_DIR}/src/herdr-agent-state.ts`).href;
const {default: initMod, sanitizeResumeArgv} = await import(modUrl);

// --- A. sanitizeResumeArgv unit checks ---
assert.deepEqual(
  sanitizeResumeArgv(['cmd', '--resume', 'sess-1', '--model', 'deepseek/deepseek-v4.1-flash']),
  ['cmd', '--resume', 'sess-1', '--model', 'deepseek/deepseek-v4.1-flash'],
);
assert.equal(sanitizeResumeArgv(['/usr/bin/cmd', '--resume', 's1']), undefined, 'path in argv[0] must be rejected');
assert.equal(sanitizeResumeArgv(['cmd', '--resume', "bad'quote"]), undefined, 'apostrophe must be rejected');
assert.equal(sanitizeResumeArgv(['cmd', '--resume', 'bad\nctrl']), undefined, 'control char must be rejected');
assert.equal(sanitizeResumeArgv(Array.from({length: 65}, (_, i) => `a${i}`)), undefined, '>64 args must be rejected');
assert.equal(sanitizeResumeArgv(['cmd', 'x'.repeat(8193)]), undefined, '>8KiB must be rejected');

const wait = (ms = 80) => new Promise((r) => setTimeout(r, ms));

function makeHarness(stateStore, initial = {}) {
  const hooks = {};
  const listeners = new Map();
  let sessionName = initial.sessionName ?? 'Initial Session';
  let model = initial.model ?? 'deepseek/deepseek-v4.1-flash';
  let effort = initial.effort ?? 'medium';
  let usage = initial.usage ?? {tokens: 1000, contextWindow: 100000, percent: 12.4};

  const api = {
    state: {
      get: (k) => stateStore.get(k),
      set: (k, v) => stateStore.set(k, v),
    },
    getSessionName: () => sessionName,
    getModel: () => model,
    getEffort: () => effort,
    getContextUsage: () => usage,
    hooks: (h) => Object.assign(hooks, h),
    on: (ev, fn) => {
      const list = listeners.get(ev) ?? [];
      list.push(fn);
      listeners.set(ev, list);
    },
  };
  const emit = (ev, payload = {}) => {
    for (const fn of listeners.get(ev) ?? []) fn({type: ev, ...payload});
  };
  return {
    api,
    hooks,
    emit,
    setModel: (m) => { model = m; },
    setUsage: (u) => { usage = u; },
  };
}

// --- B. Direct Unix socket IPC test ---
const sockPath = `${process.env.TMP_DIR}/herdr.sock`;
const receivedFrames = [];
const server = net.createServer((conn) => {
  let buf = '';
  conn.on('data', (chunk) => {
    buf += chunk.toString('utf8');
    let idx;
    while ((idx = buf.indexOf('\n')) !== -1) {
      const line = buf.slice(0, idx).trim();
      buf = buf.slice(idx + 1);
      if (line) {
        const parsed = JSON.parse(line);
        receivedFrames.push(parsed);
        conn.write(JSON.stringify({id: parsed.id, result: {type: 'ok'}}) + '\n');
      }
    }
  });
});
await new Promise((resolve) => server.listen(sockPath, resolve));

const logPath = process.env.FAKE_LOG;
fs.writeFileSync(logPath, '');
process.env.HERDR_SOCKET_PATH = sockPath;

const stateStore = new Map();
const h1 = makeHarness(stateStore);
initMod(h1.api);

h1.hooks.onSessionStart({source: 'startup'});
await wait();

h1.emit('run_start', {sessionId: 'sess-123'});
await wait();

// Normal tool (including edit_file) must stay working, not blocked.
h1.emit('tool_running', {toolName: 'edit_file', description: 'Edit app.ts'});
await wait();

// Interactive question tool must transition to blocked, then back to working.
h1.emit('tool_running', {toolName: 'AskUserQuestion', description: 'Pick deployment target'});
await wait();
h1.emit('tool_completed', {toolName: 'AskUserQuestion'});
await wait();

// Compaction & subagent custom working labels.
h1.emit('compaction_start', {});
await wait();
h1.emit('compaction_done', {});
await wait();
h1.emit('subagent_start', {subagentType: 'research'});
await wait();
h1.emit('subagent_stop', {});
await wait();

// Permission prompt must transition to blocked and return undefined.
const permDecision = h1.hooks.onPermissionRequest({toolName: 'bash', description: 'Run npm test'});
assert.equal(permDecision, undefined);
await wait();

// Title and permission mode changes must update metadata + resume_argv session.
h1.emit('session_titled', {title: 'Fix auth flow'});
h1.emit('permission_mode_changed', {mode: 'plan'});
await wait();
h1.setUsage({tokens: 45000, contextWindow: 100000, percent: 45.2});
h1.emit('run_end', {});
await wait();

// Neither hot reload nor in-process session replacement may call release_agent.
h1.hooks.onSessionEnd({reason: 'reload'});
h1.hooks.onSessionEnd({reason: 'replaced'});
await wait();

assert.equal(fs.readFileSync(logPath, 'utf8').trim(), '', 'socket IPC should avoid spawning CLI');
assert.ok(receivedFrames.some((f) => f.method === 'pane.report_agent' && f.params.state === 'idle'));
assert.ok(
  receivedFrames.some(
    (f) =>
      f.method === 'pane.report_agent' &&
      f.params.state === 'working' &&
      Array.isArray(f.params.resume_argv) &&
      f.params.resume_argv.includes('--resume') &&
      f.params.resume_argv.includes('sess-123') &&
      f.params.resume_argv.includes('--model') &&
      f.params.resume_argv.includes('--effort'),
  ),
  'resume_argv must include session id, model, and effort',
);
assert.ok(
  receivedFrames.some(
    (f) => f.method === 'pane.report_agent' && f.params.state === 'blocked' && f.params.message === 'Pick deployment target',
  ),
);
assert.ok(
  receivedFrames.some(
    (f) => f.method === 'pane.report_agent' && f.params.state === 'blocked' && f.params.message === 'Run npm test',
  ),
);
assert.ok(
  !receivedFrames.some((f) => f.method === 'pane.report_agent' && f.params.state === 'blocked' && f.params.message === 'Edit app.ts'),
  'edit_file must not false-positive as blocked',
);
assert.ok(
  receivedFrames.some((f) => f.method === 'pane.report_metadata' && f.params.state_labels?.working === 'Compacting…'),
  'compaction_start must report working state_label',
);
assert.ok(
  receivedFrames.some((f) => f.method === 'pane.report_metadata' && f.params.state_labels?.working === 'Subagent: research'),
  'subagent_start must report working state_label',
);
assert.ok(
  receivedFrames.some((f) => f.method === 'pane.report_metadata' && f.params.clear_state_labels === true),
  'clearing working label must emit clear_state_labels',
);
assert.ok(
  receivedFrames.some(
    (f) =>
      f.method === 'pane.report_agent_session' &&
      Array.isArray(f.params.resume_argv) &&
      f.params.resume_argv.includes('--permission-mode') &&
      f.params.resume_argv.includes('plan'),
  ),
  'permission_mode_changed must refresh resume_argv via report_agent_session',
);
assert.ok(
  receivedFrames.some(
    (f) =>
      f.method === 'pane.report_metadata' &&
      f.params.title === 'Fix auth flow' &&
      f.params.tokens?.context === '45%' &&
      f.params.tokens?.mode === 'plan',
  ),
);
assert.ok(!receivedFrames.some((f) => f.method === 'pane.release_agent'), 'reload/replaced must not release');

// Simulate hot reload + actual shutdown -> must release and keep seq strictly increasing.
const h2 = makeHarness(stateStore);
initMod(h2.api);
h2.hooks.onSessionStart({source: 'reload'});
h2.hooks.onSessionEnd({reason: 'shutdown'});
await wait();

assert.ok(receivedFrames.some((f) => f.method === 'pane.release_agent'), 'shutdown must call pane.release_agent');
const seqs = receivedFrames.map((f) => f.params.seq).filter((n) => typeof n === 'number');
assert.ok(seqs.length >= 8);
for (let i = 1; i < seqs.length; i += 1) {
  assert.ok(seqs[i] > seqs[i - 1], `seq not monotonic: ${seqs[i - 1]} -> ${seqs[i]}`);
}

await new Promise((resolve) => server.close(resolve));

// --- C. Broken socket must automatically fall back to HERDR_BIN_PATH CLI ---
process.env.HERDR_SOCKET_PATH = `${process.env.TMP_DIR}/does-not-exist.sock`;
const h3 = makeHarness(new Map());
initMod(h3.api);
h3.hooks.onSessionStart({source: 'startup'});
await wait(150);
const cliLines = fs.readFileSync(logPath, 'utf8').trim().split('\n').filter(Boolean);
assert.ok(
  cliLines.some((l) => l.includes('report-agent w1:p2') && l.includes('--state idle')),
  'broken socket must fall back to CLI',
);
EOF
pass "Socket IPC, CLI fallback, coalescing, sanitizeResumeArgv, state_labels, reload/replaced, and monotonic seq"

# --- 2. Plugin shell scripts tests -----------------------------------------
printf '2/2 testing Herdr plugin scripts...\n'

FAKE_BIN="$TMP_DIR/bin"
mkdir -p "$FAKE_BIN"
CMD_LOG="$TMP_DIR/cmd.log"
cat >"$FAKE_BIN/cmd" <<'EOF'
#!/bin/sh
printf '%s\n' "$*" >> "$CMD_LOG"
exit 0
EOF
chmod +x "$FAKE_BIN/cmd"

TEST_MODS_DIR="$TMP_DIR/mods"
TEST_CFG_DIR="$TMP_DIR/plugin-cfg"

PATH="$FAKE_BIN:$PATH" \
HERDR_ENV=1 \
HERDR_BIN_PATH="$FAKE_HERDR" \
HERDR_PANE_ID="w1:p2" \
HERDR_PLUGIN_ROOT="$REPO_DIR" \
HERDR_PLUGIN_CONFIG_DIR="$TEST_CFG_DIR" \
COMMANDCODE_MODS_DIR="$TEST_MODS_DIR" \
sh "$REPO_DIR/scripts/setup.sh" >/dev/null

[ -f "$TEST_MODS_DIR/herdr-agent-state.ts" ] || fail "setup.sh did not copy mod"
[ -f "$TEST_CFG_DIR/agent-detection/cmd.toml" ] || fail "setup.sh did not seed cmd.toml"
pass "setup.sh installs mod and seeds agent-detection/cmd.toml"

: >"$CMD_LOG"
PATH="$FAKE_BIN:$PATH" CMD_LOG="$CMD_LOG" \
HERDR_ENV=1 HERDR_PLUGIN_ROOT="$REPO_DIR" HERDR_PLUGIN_CONFIG_DIR="$TEST_CFG_DIR" COMMANDCODE_MODS_DIR="$TEST_MODS_DIR" \
sh "$REPO_DIR/scripts/launch.sh" task

PATH="$FAKE_BIN:$PATH" CMD_LOG="$CMD_LOG" \
HERDR_ENV=1 HERDR_PLUGIN_ROOT="$REPO_DIR" HERDR_PLUGIN_CONFIG_DIR="$TEST_CFG_DIR" COMMANDCODE_MODS_DIR="$TEST_MODS_DIR" \
sh "$REPO_DIR/scripts/launch.sh" resume-last

PATH="$FAKE_BIN:$PATH" CMD_LOG="$CMD_LOG" \
HERDR_ENV=1 HERDR_PLUGIN_ROOT="$REPO_DIR" HERDR_PLUGIN_CONFIG_DIR="$TEST_CFG_DIR" COMMANDCODE_MODS_DIR="$TEST_MODS_DIR" \
HERDR_PLUGIN_CONTEXT_JSON='{"session_name":"my-session"}' \
sh "$REPO_DIR/scripts/launch.sh" resume-named

grep -q '^-c$' "$CMD_LOG" || fail "launch.sh resume-last did not pass -c"
grep -q '^--resume my-session$' "$CMD_LOG" || fail "launch.sh resume-named did not pass --resume my-session"
pass "launch.sh task, resume-last, and resume-named"

: >"$FAKE_LOG"
FAKE_LOG="$FAKE_LOG" HERDR_ENV=1 HERDR_BIN_PATH="$FAKE_HERDR" HERDR_PLUGIN_ROOT="$REPO_DIR" \
sh "$REPO_DIR/scripts/notify.sh" "Build done" "hyrox" "done"
grep -q 'notification show Build done --body hyrox --sound done' "$FAKE_LOG" || fail "notify.sh did not invoke herdr notification show"
pass "notify.sh sends Herdr notification"

HERDR_ENV=0 HERDR_PLUGIN_CONFIG_DIR="$TEST_CFG_DIR" COMMANDCODE_MODS_DIR="$TEST_MODS_DIR" \
sh "$REPO_DIR/scripts/uninstall.sh" >/dev/null
[ ! -f "$TEST_MODS_DIR/herdr-agent-state.ts" ] || fail "uninstall.sh did not remove mod"
[ ! -f "$TEST_CFG_DIR/agent-detection/cmd.toml" ] || fail "uninstall.sh did not remove cmd.toml"
pass "uninstall.sh cleans up mod and agent-detection/cmd.toml"

printf '\nAll offline tests passed.\n'
