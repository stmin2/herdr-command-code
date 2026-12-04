# AGENTS.md — instructions for an AI coding agent

You are an AI agent asked to integrate **Command Code** with **Herdr**. This file is
executable instructions: follow them in order and you are done. `README.md` explains the
design for humans; you do not need it to complete the task.

## What "integrated" means here

Herdr is a terminal workspace manager for AI coding agents. It only knows an agent is
present if that agent *reports itself* to the Herdr pane it runs in. Command Code has no
native Herdr support, but it exposes a **mod** (a loadable TypeScript extension) with
lifecycle hooks. The integration is one mod file that reports Command Code's state and
resume command to Herdr.

The mod is already written: `src/herdr-agent-state.ts`. Your job is to install it,
verify it, and confirm it in a live pane. Do not rewrite it unless verification fails.

## Preconditions (check first, stop if unmet)

```bash
cmd --version      # Command Code CLI, needs 1.90+ for the mod surface
herdr --version    # Herdr, needs 0.9.5+ working; 0.9.2+ for resume
```

- No `cmd`: stop and tell the user to install Command Code.
- No `herdr`: stop and tell the user to install Herdr.
- `herdr --version` below `0.9.2`: state reporting still works, resume is ignored. Tell the user.

Clone the repo first:

```bash
git clone https://github.com/stmin2/herdr-command-code.git
cd herdr-command-code
```

## Step 1 — install the mod (one command)

```bash
bash scripts/install.sh
```

This copies `src/herdr-agent-state.ts` to `~/.commandcode/mods/` (user scope, so it loads
in every project) and prints `cmd mods list`. Success looks like:

```
installed /home/<you>/.commandcode/mods/herdr-agent-state.ts
...
Mods (1)
  herdr-agent-state · user · ~/.commandcode/mods/herdr-agent-state.ts
```

If `herdr-agent-state` is missing from `cmd mods list`, the load failed and `cmd mods list`
prints why. Report that warning verbatim; do not continue.

Equivalent one-liner if the user prefers the package installer (no clone needed):

```bash
cmd mods add -g stmin2/herdr-command-code
```

`-g` is required so the source is recorded at user scope; without a project root, `cmd mods
add` refuses to record a project-scoped package. Use **either** the install script **or**
`cmd mods add`, not both — two installed copies of the same mod collide
(`duplicate mod name`) and only one loads.

## Step 2 — verify without touching a live pane

```bash
bash scripts/verify.sh
```

Expected:

```
1/2 loading the mod headlessly (fake herdr)...
  ok: reported working -> idle and released on exit
2/2 checking a live Herdr pane...
  ok: Herdr sees agent "command-code" in pane w1:p1
All checks passed.
```

Check 1 runs Command Code headlessly against a fake `herdr` binary, so it proves the mod
loads and emits `working -> idle -> release` without disturbing any real session. Check 2
is skipped unless you are already inside a Herdr pane. If check 1 fails, stop and show the
output — the mod did not load or did not report.

## Step 3 — confirm in a real Herdr pane

The mod is inert outside Herdr (`HERDR_ENV` unset), so it only acts in a pane. If you are
**not** already running inside Herdr:

```bash
herdr                 # launch or attach
```

Then, inside a Herdr pane, start a Command Code session and send one short prompt so a turn
runs:

```bash
cmd
```

In a **second** pane or terminal (still inside Herdr), confirm Herdr sees it:

```bash
herdr agent list
```

Success: one entry with `"agent":"command-code"` and `"agent_status":"idle"` (or `"working"`
while a turn is in flight). While a permission prompt is open that entry reads
`"agent_status":"blocked"`.

That is the integration complete: the Command Code pane now shows its name and live state
in the Herdr sidebar, fires finish/needs-attention notifications, and is targetable by
`herdr agent wait` / `herdr agent prompt`. After a Herdr server restart the pane resumes
with `cmd --resume <session-id>`.

## What the mod reports (so you can debug it)

| Moment | Herdr state | Why |
|---|---|---|
| session starts | `idle` | ready for input |
| a turn begins (`run_start`) | `working` | model is running |
| a permission prompt opens | `blocked` | waiting on the human; the mod never answers it |
| a turn ends (`run_end`) | `idle` | ready again |
| session ends | `release-agent` | pane cleared immediately |

It also sends `-- cmd --resume <session-id>`, so Herdr can restore the exact session after
a restart. All reports are fire-and-forget with a 500 ms timeout: a slow or missing Herdr
never blocks or slows Command Code.

## Troubleshooting

| Symptom | Cause | Fix |
|---|---|---|
| `herdr agent list` shows nothing | `cmd` was started outside a Herdr pane | start `cmd` **inside** a Herdr pane (`HERDR_ENV=1` must be set there) |
| Mod absent from `cmd mods list` | wrong path, or missing default export | reinstall with `bash scripts/install.sh`; check `cmd mods list` for the load warning |
| State stuck on `idle` while working | an older mod copy is loaded | remove duplicates, restart `cmd` |
| Resume does nothing after restart | Herdr older than 0.9.2 | `herdr update` |
| Everything looks fine but no notifications | Herdr UI settings | this is a Herdr setting, not the mod |

Debug a live session with Command Code's own log:

```bash
cmd --debug            # in one terminal
tail -f ~/.commandcode/logs/command.log   # in another
```

## Done criteria

- [ ] `cmd mods list` shows `herdr-agent-state`
- [ ] `bash scripts/verify.sh` prints `All checks passed.`
- [ ] `herdr agent list` shows an entry with `"agent":"command-code"`

When all three hold, tell the user the integration is installed and where they will see it
(sidebar state, notifications, resume after restart). Do not edit files under
`~/.commandcode/mods/` by hand — reinstall from the repo instead.
