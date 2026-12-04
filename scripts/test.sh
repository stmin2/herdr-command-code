#!/usr/bin/env bash
# Fast offline test suite for the Command Code Mod and Herdr plugin scripts.
# Requires Node 22.6+ (native TypeScript type stripping) and POSIX sh.
set -euo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT

pass() { printf '  ok: %s\n' "$*"; }
fail() { printf 'FAIL: %s\n' "$*" >&2; exit 1; }

# --- 1. Mod unit tests against a fake herdr binary -------------------------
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
HERDR_ENV=1 \
HERDR_BIN_PATH="$FAKE_HERDR" \
HERDR_PANE_ID="w1:p2" \
REPO_DIR="$REPO_DIR" \
node --input-type=module <<'EOF'
import assert from 'node:assert/strict';
import fs from 'node:fs';
import {pathToFileURL} from 'node:url';

const modUrl = pathToFileURL(`${process.env.REPO_DIR}/src/herdr-agent-state.ts`).href;
const {default: initMod} = await import(modUrl);

const logPath = process.env.FAKE_LOG;
fs.writeFileSync(logPath, '');

const stateStore = new Map();
function makeHarness(initial = {}) {
  const hooks = {};
  const listeners = new Map();
  let sessionName = initial.sessionName ?? 'Initial Session';
  let model = initial.model ?? 'claude-sonnet-4';
  let usage = initial.usage ?? {tokens: 1000, contextWindow: 100000, percent: 12.4};

  const api = {
    state: {
      get: (k) => stateStore.get(k),
      set: (k, v) => stateStore.set(k, v),
    },
    getSessionName: () => sessionName,
    getModel: () => model,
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

const wait = () => new Promise((r) => setTimeout(r, 80));

const h1 = makeHarness();
initMod(h1.api);

h1.hooks.onSessionStart({source: 'startup'});
await wait();

h1.emit('run_start', {sessionId: 'sess-123'});
await wait();

// Normal tool (including edit_file) must stay working, not blocked.
h1.emit('tool_running', {toolName: 'edit_file', description: 'Edit app.ts'});
await wait();

// Interactive question tool must transition to blocked, then back to working on completion.
h1.emit('tool_running', {toolName: 'AskUserQuestion', description: 'Pick deployment target'});
await wait();
h1.emit('tool_completed', {toolName: 'AskUserQuestion'});
await wait();

// Permission prompt must transition to blocked and return undefined.
const permDecision = h1.hooks.onPermissionRequest({toolName: 'bash', description: 'Run npm test'});
assert.equal(permDecision, undefined);
await wait();

// Title and mode changes must emit report-metadata.
h1.emit('session_titled', {title: 'Fix auth flow'});
h1.emit('permission_mode_changed', {mode: 'plan'});
h1.setUsage({tokens: 45000, contextWindow: 100000, percent: 45.2});
h1.emit('run_end', {});
await wait();

// Hot reload must NOT call release-agent and must preserve monotonic seq.
h1.hooks.onSessionEnd({reason: 'reload'});
await wait();

const linesBeforeReload = fs.readFileSync(logPath, 'utf8').trim().split('\n');
assert.ok(linesBeforeReload.some((l) => l.includes('report-agent w1:p2') && l.includes('--state idle')));
assert.ok(linesBeforeReload.some((l) => l.includes('report-metadata w1:p2') && l.includes('--display-agent command-code') && l.includes('--title Initial Session')));
assert.ok(linesBeforeReload.some((l) => l.includes('--state working') && l.includes('--agent-session-id sess-123 -- cmd --resume sess-123')));
assert.ok(linesBeforeReload.some((l) => l.includes('--state blocked') && l.includes('--message Pick deployment target')));
assert.ok(linesBeforeReload.some((l) => l.includes('--state blocked') && l.includes('--message Run npm test')));
assert.ok(!linesBeforeReload.some((l) => l.includes('--state blocked') && l.includes('Edit app.ts')), 'edit_file must not false-positive as blocked');
assert.ok(linesBeforeReload.some((l) => l.includes('report-metadata') && l.includes('--title Fix auth flow') && l.includes('--token context=45%') && l.includes('--token mode=plan')));
assert.ok(!linesBeforeReload.some((l) => l.includes('release-agent')), 'reload must not call release-agent');

// Simulate hot reload creating a fresh mod instance backed by the same cmd.state.
const h2 = makeHarness();
initMod(h2.api);
h2.hooks.onSessionStart({source: 'reload'});
h2.hooks.onSessionEnd({reason: 'shutdown'});
await wait();

const allLines = fs.readFileSync(logPath, 'utf8').trim().split('\n');
assert.ok(allLines.some((l) => l.includes('release-agent w1:p2 --source commandcode --agent command-code')), 'shutdown must call release-agent');

// Assert seq values are strictly increasing across reload.
const seqs = allLines.map((l) => {
  const m = l.match(/--seq (\d+)/);
  return m ? Number(m[1]) : null;
}).filter((n) => n !== null);
assert.ok(seqs.length >= 6);
for (let i = 1; i < seqs.length; i += 1) {
  assert.ok(seqs[i] > seqs[i - 1], `seq not monotonic: ${seqs[i - 1]} -> ${seqs[i]}`);
}
EOF
pass "Mod lifecycle, interactive blocked tools, metadata, hot-reload, and monotonic seq"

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
