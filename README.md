# herdr-command-code

Herdr integration for **Command Code**. It makes a Command Code session a first-class
citizen inside a [Herdr](https://herdr.dev) pane: the sidebar shows the agent name and
live `idle` / `working` / `blocked` state, Herdr notifies you when a turn finishes or a
permission prompt is waiting, `herdr agent wait` / `herdr agent prompt` can automate
against it, and the exact session is resumed after a Herdr server restart.

It is one TypeScript **mod** (`src/herdr-agent-state.ts`) that reports to Herdr through
its public socket API. There is no fork of Command Code and no patch to Herdr.

## Why a mod

Herdr detects agents it has built-in integrations for. Command Code is not one of them, so
Herdr has no way to know a Command Code process is in a pane — unless the process reports
itself. Herdr documents exactly that for third-party agents
([Add Herdr support to your agent](https://github.com/herdrdev/herdr/blob/main/docs/next/website/src/content/docs/add-herdr-support.mdx)),
and Command Code exposes the lifecycle hooks needed to do it through a
[mod](https://commandcode.ai/docs/mods). This repo connects the two.

## Install

Requires Command Code (1.90+) and Herdr (0.9.2+; 0.9.5+ recommended). Verified on
Command Code `1.94.0` and Herdr `0.9.5`.

```bash
git clone https://github.com/stmin2/herdr-command-code.git
cd herdr-command-code
bash scripts/install.sh
```

The script copies the mod to `~/.commandcode/mods/` (user scope, loads in every project)
and prints `cmd mods list`. Alternatively, install straight from the repo without cloning:

```bash
cmd mods add -g stmin2/herdr-command-code
```

`-g` installs at user scope so it loads in every project; without it, `cmd` requires a
project root to record the source. Use **either** the script **or** `cmd mods add`, not
both — two copies of the same mod collide (`duplicate mod name`) and only one loads.

Then start `cmd` **inside a Herdr pane** and, from another pane, confirm it:

```bash
herdr agent list        # expect "agent":"command-code"
```

## What it reports

| Moment | Herdr state | Notes |
|---|---|---|
| session starts | `idle` | ready for input |
| a turn begins | `working` | model is running |
| a permission prompt opens | `blocked` | the mod reports it but never answers it — you decide |
| a turn ends | `idle` | ready again |
| session ends | `release-agent` | clears the pane immediately |

Alongside state it sends `cmd --resume <session-id>`, so Herdr restores the same session
after a server restart. Every report is fire-and-forget with a 500 ms timeout, is skipped
when the state did not change, and does nothing at all outside Herdr (`HERDR_ENV` unset).

## How it works

Herdr injects `HERDR_ENV=1`, `HERDR_BIN_PATH`, and `HERDR_PANE_ID` into every process it
starts. The mod reads those and, on each state change, runs:

```bash
herdr pane report-agent "$HERDR_PANE_ID" \
  --source commandcode --agent command-code \
  --state working --seq <monotonic> \
  --agent-session-id <id> -- cmd --resume <id>
```

`--seq` increases on every report so Herdr can drop stale or out-of-order updates. On exit
the mod calls `herdr pane release-agent` to clear the pane right away instead of waiting for
Herdr's idle-shell fallback.

Command Code hooks map onto Herdr states like this:

| Command Code (mod) | Herdr |
|---|---|
| `onSessionStart` | `idle` |
| `run_start`, `turn_start`, `tool_running` | `working` |
| `onPermissionRequest` | `blocked` |
| `run_end`, `run_error`, `interrupted` | `idle` |
| `onSessionEnd` | `release-agent` |

## Verify

```bash
bash scripts/verify.sh
```

This loads the mod headlessly against a fake `herdr` binary and asserts it emits
`working -> idle -> release` without touching a live pane, then (only when run inside
Herdr) reports a real state and checks that Herdr lists `command-code`.

## Uninstall

```bash
bash scripts/uninstall.sh
```

or `cmd mods remove stmin2/herdr-command-code` if you installed through `cmd mods add`.

## Layout

```
src/herdr-agent-state.ts   the mod
scripts/install.sh         copy the mod into ~/.commandcode/mods
scripts/uninstall.sh       remove it
scripts/verify.sh          end-to-end self-check
AGENTS.md                  step-by-step instructions for an AI agent
```

## For AI agents

`AGENTS.md` is written to be read and executed by a coding agent that is handed only this
repository's URL: preconditions, install, verification, a live-pane check, and done
criteria.

## License

MIT
