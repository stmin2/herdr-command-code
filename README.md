# herdr-command-code

First-class **Herdr** integration for **Command Code** (`cmd`), combining:

- **In-process TypeScript Mod** (`src/herdr-agent-state.ts`) — direct Unix domain socket NDJSON IPC via `HERDR_SOCKET_PATH` (sub-millisecond, zero process spawn) with automatic `HERDR_BIN_PATH` CLI fallback, single-flight ordered coalescing, exact lifecycle transitions (`idle` / `working` / `blocked` / `release-agent`), full UI metadata (`--display-agent`, `--title`, `--token model/context/mode`, custom `state_labels` for compaction & subagents), hot-reload & session-switch safety, and validated session restore (`cmd --resume <id> --model ... --effort ... --permission-mode ...`).
- **Herdr Plugin packaging** (`herdr-plugin.toml`) — native launcher panes (`task`, `resume-last`, `resume-named`), keybindings, one-command `setup` / `uninstall`, `notify` toast action, and fallback `agent-detection/cmd.toml` rules.

There is no fork of Command Code and no patch to Herdr.

## Requirements

- Command Code `1.90+` (verified on `1.94.0`)
- Herdr `0.9.2+` (`0.9.5+` recommended)

## Install

### Option A: Herdr Plugin + Mod (Recommended)

Gives you both the in-process Mod and Herdr launcher panes / actions / fallback detection rules:

```bash
# Install directly from GitHub (no clone needed)
herdr plugin install stmin2/herdr-command-code -y
herdr plugin action invoke commandcode.integration.setup
```

For local development from a clone:

```bash
herdr plugin link /path/to/herdr-command-code
herdr plugin action invoke commandcode.integration.setup
```

The `setup` action copies `src/herdr-agent-state.ts` into `~/.commandcode/mods/` and seeds `config/agent-detection/cmd.toml` into Herdr's plugin config directory.

### Option B: Standalone Mod only

If you only want status/metadata reporting without Herdr plugin panes:

```bash
cmd mods add -g stmin2/herdr-command-code
```

or from a local clone:

```bash
bash scripts/install.sh
```

> Use **either** the Herdr plugin `setup` / `scripts/install.sh` **or** `cmd mods add -g`, not both — installing two copies triggers a `duplicate mod name` collision.

## Plugin Panes & Keybindings

Open Command Code panes directly from Herdr:

```bash
herdr plugin pane open --plugin commandcode.integration --entrypoint task
herdr plugin pane open --plugin commandcode.integration --entrypoint resume-last
herdr plugin pane open --plugin commandcode.integration --entrypoint resume-named
```

Send a Herdr toast notification:

```bash
herdr plugin action invoke commandcode.integration.notify "Build done" "workspace"
```

Example keybinding in `~/.config/herdr/config.toml`:

```toml
[[keys.command]]
key = "prefix+c"
type = "plugin_pane"
command = "commandcode.integration.task"
description = "Command Code: new task"
```

## How It Works & What the Mod Reports

- **Direct Socket IPC + CLI fallback**: When `HERDR_SOCKET_PATH` is set (Linux/macOS), the Mod sends NDJSON JSON-RPC frames (`pane.report_agent`, `pane.report_agent_session`, `pane.report_metadata`, `pane.release_agent`) directly to Herdr's socket with a 500 ms timeout and falls back to `HERDR_BIN_PATH` CLI automatically on error or Windows.
- **Ordered Coalescing**: A single-flight 2-slot coalescer preserves the latest pending agent update and metadata update independently while assigning strictly monotonic `--seq` (`Math.max(prev + 1, Date.now() * 1000)`) at dispatch time so metadata never races ahead of state reports.
- **Validated Session Restore**: Builds `resume_argv` with `--resume <id>` plus `--model`, `--effort`, and `--permission-mode` (when non-default), validated against Herdr's `invalid_resume_argv` rules before sending.

| Command Code Event / Hook | Herdr RPC / CLI | Notes |
|---|---|---|
| `onSessionStart` | `pane.report_agent` (`idle`) + `pane.report_metadata` | Skips `idle` reset on hot `reload` |
| `run_start` | `pane.report_agent` (`working`) + `pane.report_metadata` | Attaches `agent_session_id` + validated `resume_argv` |
| `turn_start`, `tool_running` (normal) | `pane.report_agent` (`working`) | `edit_file`/`write_file` do not false-positive in `--accept-edits` |
| `onPermissionRequest` | `pane.report_agent` (`blocked`, `message`) | Reports only when a human decision is actually requested |
| `tool_running` (interactive tools) | `pane.report_agent` (`blocked`, `message`) | `AskUserQuestion`, `EnterPlanMode`, `ExitPlanMode` |
| `tool_completed` / `tool_errored` | `pane.report_agent` (`working`) | Clears `blocked` after interactive tool answers |
| `compaction_start` / `compaction_done` | `pane.report_metadata` (`state_labels` / `clear_state_labels`) | Shows `Compacting…` while compacting |
| `subagent_start` / `subagent_stop` | `pane.report_metadata` (`state_labels` / `clear_state_labels`) | Shows `Subagent: <type>` while nested subagents run |
| `session_titled`, `model_request_start/end`, `turn_end`, `permission_mode_changed` | `pane.report_metadata` + `pane.report_agent_session` | Syncs `display_agent`, `title`, `tokens` (`model`, `context`, `mode`) and refreshes `resume_argv` |
| `run_end`, `run_error`, `interrupted` | `pane.report_agent` (`idle`) + `pane.report_metadata` | Turn settled |
| `onSessionEnd` | `pane.release_agent` | Called **only** on `reason === 'shutdown'` (`reload` and `replaced` keep pane claimed) |

All state is stored in `cmd.state` so monotonic `seq` counters and `sessionId` survive Mod hot reloads. Outside Herdr (`HERDR_ENV` unset), the Mod is a complete no-op.

## Automation Tip

External Mod-backed agents support `herdr agent list`, `herdr agent wait`, and `herdr pane get`. To submit prompts programmatically from another pane/agent, use `herdr pane send-text <pane> "<prompt>" && herdr pane send-keys <pane> enter` followed by `herdr agent wait <pane>`.

## Verify

```bash
# Fast offline unit + Unix socket IPC + plugin script tests
bash scripts/test.sh

# Full verification (offline tests + real headless `cmd` run + live pane check)
bash scripts/verify.sh
```

## Uninstall

```bash
# If installed via Herdr plugin (GitHub or local link)
herdr plugin action invoke commandcode.integration.uninstall
herdr plugin uninstall commandcode.integration   # or `herdr plugin unlink commandcode.integration`

# Or standalone
sh scripts/uninstall.sh
```

## Layout

```text
herdr-plugin.toml               Herdr plugin manifest (panes + actions)
src/herdr-agent-state.ts        In-process Command Code Mod (Socket IPC + CLI fallback)
config/agent-detection/cmd.toml Fallback Herdr agent-detection rules
scripts/common.sh               Shared POSIX helpers (PATH discovery, mod copy, detection seed)
scripts/launch.sh               Plugin pane entrypoint (task / resume-last / resume-named)
scripts/setup.sh                Plugin setup action
scripts/notify.sh               Plugin notify action
scripts/install.sh              Standalone Mod installer
scripts/uninstall.sh            Uninstaller (Mod + detection rules)
scripts/test.sh                 Fast offline unit, Unix socket IPC & plugin script tests
scripts/verify.sh               End-to-end verification (includes headless `cmd`)
AGENTS.md                       Step-by-step executable instructions for an AI agent
```

## For AI agents

`AGENTS.md` is written to be read and executed directly by a coding agent handed only this repository's URL: preconditions, one-command GitHub plugin + Mod install, verification, live-pane check, and done criteria.

## License

MIT
