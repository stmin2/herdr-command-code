# herdr-command-code

First-class **Herdr** integration for **Command Code** (`cmd`), combining:

- **In-process TypeScript Mod** (`src/herdr-agent-state.ts`) — zero polling, zero shell-hook spawn overhead, exact lifecycle transitions (`idle` / `working` / `blocked` / `release-agent`), full UI metadata (`--display-agent`, `--title`, `--token model=...`, `--token context=...%`, `--token mode=...`), hot-reload safety, and exact session restore (`cmd --resume <session-id>`).
- **Herdr Plugin packaging** (`herdr-plugin.toml`) — native launcher panes (`task`, `resume-last`, `resume-named`), keybindings, one-command `setup` / `uninstall`, `notify` toast action, and fallback `agent-detection/cmd.toml` rules.

There is no fork of Command Code and no patch to Herdr.

## Requirements

- Command Code `1.90+` (verified on `1.94.0`)
- Herdr `0.9.2+` (`0.9.5+` recommended)

## Install

### Option A: Herdr Plugin + Mod (Recommended)

Gives you both the in-process Mod and Herdr launcher panes / actions / fallback detection rules:

```bash
# From a local clone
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

## What the Mod Reports

| Command Code Event / Hook | Herdr Call | Notes |
|---|---|---|
| `onSessionStart` | `report-agent idle` + `report-metadata` | Skips `idle` reset on hot `reload` |
| `run_start` | `report-agent working` + `report-metadata` | Attaches `--agent-session-id <id> -- cmd --resume <id>` |
| `turn_start`, `tool_running` (normal) | `report-agent working` | `edit_file`/`write_file` do not false-positive in `--accept-edits` |
| `onPermissionRequest` | `report-agent blocked --message ...` | Reports only when a human decision is actually requested |
| `tool_running` (interactive tools) | `report-agent blocked --message ...` | `AskUserQuestion`, `EnterPlanMode`, `ExitPlanMode` |
| `tool_completed` / `tool_errored` | `report-agent working` | Clears `blocked` after interactive tool answers |
| `session_titled`, `model_request_start/end`, `turn_end`, `permission_mode_changed` | `report-metadata` | Syncs `--display-agent`, `--title`, `--token model/context/mode` |
| `run_end`, `run_error`, `interrupted` | `report-agent idle` + `report-metadata` | Turn settled |
| `onSessionEnd` | `release-agent` | Skipped when `reason === 'reload'` |

All state is stored in `cmd.state` so monotonic `--seq` counters and `sessionId` survive Mod hot reloads. Outside Herdr (`HERDR_ENV` unset), the Mod is a complete no-op.

## Verify

```bash
# Fast offline unit + plugin script tests
bash scripts/test.sh

# Full verification (offline tests + real headless `cmd` run + live pane check)
bash scripts/verify.sh
```

## Uninstall

```bash
# If installed via Herdr plugin
herdr plugin action invoke commandcode.integration.uninstall
herdr plugin unlink commandcode.integration

# Or standalone
sh scripts/uninstall.sh
```

## Layout

```text
herdr-plugin.toml               Herdr plugin manifest (panes + actions)
src/herdr-agent-state.ts        In-process Command Code Mod
config/agent-detection/cmd.toml Fallback Herdr agent-detection rules
scripts/common.sh               Shared POSIX helpers (mod copy + detection seed)
scripts/launch.sh               Plugin pane entrypoint (task / resume-last / resume-named)
scripts/setup.sh                Plugin setup action
scripts/notify.sh               Plugin notify action
scripts/install.sh              Standalone Mod installer
scripts/uninstall.sh            Uninstaller (Mod + detection rules)
scripts/test.sh                 Fast offline unit & plugin script tests
scripts/verify.sh               End-to-end verification (includes headless `cmd`)
```

## License

MIT
