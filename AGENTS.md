# AGENTS.md — instructions for an AI coding agent

You are an AI agent asked to integrate **Command Code** (`cmd`) with **Herdr**. This file
is executable instructions: follow them in order and you are done. `README.md` explains the
full architecture for humans; you do not need it to complete the task.

## What "integrated" means here

This repo ships a **hybrid Herdr Plugin + Command Code Mod**:

1. **Herdr Plugin (`herdr-plugin.toml`)** — adds launcher panes (`task`, `resume-last`,
   `resume-named`), `setup` / `uninstall` / `notify` actions, and fallback
   `config/agent-detection/cmd.toml` rules.
2. **In-process TypeScript Mod (`src/herdr-agent-state.ts`)** — reports Command Code's live
   state (`idle` / `working` / `blocked` / `release-agent`), rich UI metadata
   (`display_agent`, `title`, `model`, `context%`, `mode`, compaction/subagent
   `state_labels`), and validated session resume command directly over Herdr's Unix socket
   (`HERDR_SOCKET_PATH`) with automatic `HERDR_BIN_PATH` CLI fallback.

Do not rewrite the code unless verification fails.

## Preconditions (check first, stop if unmet)

```bash
cmd --version      # Command Code CLI, needs 1.90+ for the mod surface
herdr --version    # Herdr, needs 0.9.2+ for resume (0.9.5+ recommended)
```

- No `cmd`: stop and tell the user to install Command Code.
- No `herdr`: stop and tell the user to install Herdr.
- `herdr --version` below `0.9.2`: state reporting works, resume is ignored. Tell the user.

Check for an existing duplicate mod before installing:

```bash
cmd mods list
```

If `herdr-agent-state` is already installed via `cmd mods add -g stmin2/herdr-command-code`,
remove that standalone copy first (`cmd mods remove stmin2/herdr-command-code`) so it does
not collide (`duplicate mod name`) with the plugin's `setup` copy.

## Step 1 — install the Herdr plugin + Mod from GitHub (no clone needed)

```bash
herdr plugin install stmin2/herdr-command-code -y
herdr plugin action invoke commandcode.integration.setup
```

If the user explicitly wants a local checkout instead (e.g. for editing or running the test
suite), clone and link locally:

```bash
git clone https://github.com/stmin2/herdr-command-code.git
cd herdr-command-code
herdr plugin link "$PWD"
herdr plugin action invoke commandcode.integration.setup
```

Confirm both the Herdr plugin and the Command Code Mod are registered:

```bash
herdr plugin list
cmd mods list
```

Expected:
- `herdr plugin list` shows `commandcode.integration (Command Code) enabled`.
- `cmd mods list` shows `herdr-agent-state · user · ~/.commandcode/mods/herdr-agent-state.ts`.

If `herdr-agent-state` is missing or `cmd mods list` prints a load warning, report that
output verbatim and stop.

## Step 2 — confirm in a live Herdr pane

Open a Command Code pane through the plugin (requires a running Herdr server):

```bash
herdr plugin pane open --plugin commandcode.integration --entrypoint task --placement tab --no-focus
```

Note the returned `pane_id` (e.g. `w1:p2`). Wait for Command Code to boot (if this folder
has not been trusted yet, approve the trust prompt with `herdr pane send-keys <pane_id> enter`),
then verify Herdr sees it:

```bash
herdr agent list
```

Success: an entry for `<pane_id>` with `"agent":"command-code"` (or `"cmd"`),
`"agent_status":"idle"`, and `"tokens":{"model":"..."}`.

Optionally close the temporary verification pane once confirmed:

```bash
herdr pane close <pane_id>
```

> Note on automation: for external Mod-backed agents, `herdr agent prompt` may return
> `agent_not_ready`. To submit prompts programmatically, use
> `herdr pane send-text <pane_id> "<text>" && herdr pane send-keys <pane_id> enter`, then
> wait with `herdr agent wait <pane_id>`.

## Step 3 — optional full test suite (when working from a local clone)

If you have a local clone of the repo, run:

```bash
bash scripts/verify.sh
```

Expected:
- `1/3` Offline unit tests (`scripts/test.sh`): Unix socket IPC, CLI fallback, ordered
  coalescing, `sanitizeResumeArgv`, `state_labels`, `reload`/`replaced` vs `shutdown`, and
  plugin shell scripts all pass.
- `2/3` Headless `cmd` run against a fake `herdr` binary emits `report-metadata`,
  `working -> idle`, and `release-agent`.
- `3/3` Live pane check passes (or safely skips if the current pane is owned by another
  active agent such as `agy` or `claude`).

## Troubleshooting

| Symptom | Cause | Fix |
|---|---|---|
| Plugin pane exits immediately (`code: 127`) | `cmd` is installed via `fnm`/`nvm`/`volta` not in Herdr's default `PATH` | Update to latest `main` (`scripts/common.sh` auto-discovers Node version manager paths) |
| `herdr agent list` shows nothing | `cmd` started outside Herdr (`HERDR_ENV` unset) or waiting on folder trust prompt | Launch inside Herdr (`herdr plugin pane open ...`) and approve the trust prompt |
| `duplicate mod name` warning in `cmd mods list` | Installed via both `cmd mods add -g` and plugin `setup` | Remove one copy (`cmd mods remove stmin2/herdr-command-code` or `sh scripts/uninstall.sh`) |
| State stuck on `idle` while working | Outdated copy in `~/.commandcode/mods/herdr-agent-state.ts` | Re-run `herdr plugin action invoke commandcode.integration.setup` and restart `cmd` |
| Resume does nothing after Herdr restart | Herdr older than `0.9.2` | `herdr update` |

## Done criteria

- [ ] `herdr plugin list` shows `commandcode.integration` enabled
- [ ] `cmd mods list` shows `herdr-agent-state` without warnings
- [ ] `herdr agent list` shows the live Command Code pane with `idle`/`working` state and model token

When all three hold, tell the user the integration is installed and ready (launcher panes,
sidebar state + metadata, notifications, and session resume after restart). Do not edit
`~/.commandcode/mods/herdr-agent-state.ts` by hand — re-run the `setup` action instead.
