// Herdr integration for Command Code.
//
// Reports this Command Code session to the Herdr pane it runs in, so Herdr can:
//   - show the agent name, session title, model/context tokens, and live
//     idle / working / blocked state in the sidebar and tab strip,
//   - notify when a turn finishes, a permission prompt opens, or an interactive
//     question / plan-mode prompt is waiting on the human,
//   - let `herdr agent wait` / `herdr agent prompt` automate against it,
//   - resume the same Command Code session after a Herdr server restart.
//
// Outside Herdr (HERDR_ENV unset) every part of this mod is a no-op.
//
// Protocol reference: https://herdr.dev/ (docs/next/website/src/content/docs/add-herdr-support.mdx)

import {execFile} from 'node:child_process';
import type {ModApi} from '@commandcode/harness';

const SOURCE = 'commandcode';
const AGENT = 'command-code';
const DISPLAY_AGENT = 'command-code';
const REPORT_TIMEOUT_MS = 500;

// Tools that pause inside the TUI waiting for a human answer or mode decision
// without going through `onPermissionRequest`. File-edit/shell tools are
// intentionally excluded because their prompts fire `onPermissionRequest` only
// when the engine actually asks the user (zero false positives in --accept-edits).
const INTERACTIVE_BLOCKING_TOOLS = new Set([
	'AskUserQuestion',
	'ask_user_question',
	'Question',
	'question',
	'EnterPlanMode',
	'enter_plan_mode',
	'ExitPlanMode',
	'exit_plan_mode',
]);

type HerdrState = 'idle' | 'working' | 'blocked' | 'unknown';
type HerdrContext = {bin: string; paneId: string};

interface PersistedModState {
	seq: number;
	lastState?: HerdrState;
	sessionId?: string;
	title?: string;
	lastPolledSessionName?: string;
	model?: string;
	contextPct?: number;
	permissionMode?: string;
	lastMetadataSignature?: string;
}

function resolveHerdr(): HerdrContext | undefined {
	if (process.env.HERDR_ENV !== '1') return undefined;
	const bin = process.env.HERDR_BIN_PATH;
	const paneId = process.env.HERDR_PANE_ID;
	if (!bin || !paneId) return undefined;
	return {bin, paneId};
}

export default function (cmd: ModApi): void {
	const herdr = resolveHerdr();
	if (!herdr) return;

	// Persist volatile state in `cmd.state` so hot reloads preserve monotonic
	// sequence numbers, sessionId, and metadata without emitting stale updates.
	const stateKey = 'herdr_agent_state';
	const existing = cmd.state?.get<PersistedModState>(stateKey);
	const mem: PersistedModState = existing ?? {
		// Milliseconds x 1000 leaves room for bursts inside one ms.
		seq: Date.now() * 1000,
	};

	function saveMem(): void {
		try {
			cmd.state?.set(stateKey, {...mem});
		} catch {
			// Headless / mock hosts without state persistence can ignore this.
		}
	}

	function nextSeq(): number {
		mem.seq += 1;
		saveMem();
		return mem.seq;
	}

	// Fire-and-forget: never let a Herdr round trip slow the agent down.
	function run(args: string[]): void {
		try {
			execFile(herdr.bin, args, {timeout: REPORT_TIMEOUT_MS, windowsHide: true}, () => {});
		} catch {
			// Herdr being unavailable must never break a Command Code session.
		}
	}

	function resumeArgv(): string[] {
		if (!mem.sessionId) return [];
		return ['--', 'cmd', '--resume', mem.sessionId];
	}

	function report(state: HerdrState, message?: string): void {
		const args = [
			'pane',
			'report-agent',
			herdr.paneId,
			'--source',
			SOURCE,
			'--agent',
			AGENT,
			'--state',
			state,
			'--seq',
			String(nextSeq()),
		];
		if (message) args.push('--message', message);
		if (mem.sessionId) args.push('--agent-session-id', mem.sessionId);
		args.push(...resumeArgv());
		run(args);
	}

	// Report only on a real state change (blocked -> working -> blocked is
	// meaningful, working -> working is not).
	function setState(state: HerdrState, message?: string): void {
		if (state === mem.lastState && !message) return;
		mem.lastState = state;
		saveMem();
		report(state, message);
	}

	function readLiveMetadata(): void {
		try {
			const name = cmd.getSessionName?.();
			if (name && name !== mem.lastPolledSessionName) {
				mem.lastPolledSessionName = name;
				mem.title = name;
			}
		} catch {
			// ignore pre-bind errors
		}
		try {
			const model = cmd.getModel?.();
			if (model) mem.model = model;
		} catch {
			// ignore pre-bind errors
		}
		try {
			const usage = cmd.getContextUsage?.();
			if (usage && typeof usage.percent === 'number' && Number.isFinite(usage.percent)) {
				mem.contextPct = Math.round(usage.percent);
			}
		} catch {
			// ignore pre-bind errors
		}
	}

	function reportMetadata(force = false): void {
		readLiveMetadata();

		const signature = JSON.stringify({
			d: DISPLAY_AGENT,
			t: mem.title ?? '',
			m: mem.model ?? '',
			c: mem.contextPct ?? null,
			p: mem.permissionMode ?? '',
		});
		if (!force && signature === mem.lastMetadataSignature) return;
		mem.lastMetadataSignature = signature;
		saveMem();

		const args = [
			'pane',
			'report-metadata',
			herdr.paneId,
			'--source',
			SOURCE,
			'--agent',
			AGENT,
			'--display-agent',
			DISPLAY_AGENT,
			'--seq',
			String(nextSeq()),
		];
		if (mem.title) args.push('--title', mem.title);
		if (mem.model) args.push('--token', `model=${mem.model}`);
		if (typeof mem.contextPct === 'number') args.push('--token', `context=${mem.contextPct}%`);
		if (mem.permissionMode) args.push('--token', `mode=${mem.permissionMode}`);
		run(args);
	}

	cmd.hooks({
		onSessionStart: ({source} = {source: 'startup'}) => {
			if (source !== 'reload') {
				setState('idle');
			}
			reportMetadata(true);
		},
		onSessionEnd: ({reason} = {reason: 'shutdown'}) => {
			// Hot reload replaces the mod inside the same live session; do not
			// release the pane agent when only the mod is reloading.
			if (reason === 'reload') return;
			run([
				'pane',
				'release-agent',
				herdr.paneId,
				'--source',
				SOURCE,
				'--agent',
				AGENT,
				'--seq',
				String(nextSeq()),
			]);
		},
		// A prompt waiting on the human is "blocked". We report it and return
		// undefined so the human still makes the decision - this mod never
		// answers prompts.
		onPermissionRequest: ({toolName, description}) => {
			setState('blocked', description || toolName);
			return undefined;
		},
	});

	// A run is one user turn: it starts when the model begins working and ends
	// when the turn settles, which is exactly Herdr's working/idle pair.
	cmd.on('run_start', event => {
		if (event.type === 'run_start' && event.sessionId) {
			mem.sessionId = event.sessionId;
		}
		mem.lastState = undefined; // force a fresh report so the resume argv lands with it
		saveMem();
		setState('working');
		reportMetadata();
	});

	cmd.on('turn_start', () => {
		setState('working');
	});

	cmd.on('model_request_start', event => {
		if (event.type === 'model_request_start' && event.model) {
			mem.model = event.model;
			reportMetadata();
		}
	});

	cmd.on('model_request_end', () => {
		reportMetadata();
	});

	cmd.on('tool_running', event => {
		if (event.type === 'tool_running' && INTERACTIVE_BLOCKING_TOOLS.has(event.toolName)) {
			setState('blocked', event.description || event.toolName);
			return;
		}
		setState('working');
	});

	cmd.on('tool_completed', () => {
		if (mem.lastState === 'blocked') {
			setState('working');
		}
	});

	cmd.on('tool_errored', () => {
		if (mem.lastState === 'blocked') {
			setState('working');
		}
	});

	cmd.on('turn_end', () => {
		reportMetadata();
	});

	cmd.on('run_end', () => {
		setState('idle');
		reportMetadata();
	});

	cmd.on('run_error', () => {
		setState('idle');
		reportMetadata();
	});

	cmd.on('interrupted', () => {
		setState('idle');
		reportMetadata();
	});

	cmd.on('session_titled', event => {
		if (event.type === 'session_titled' && event.title) {
			mem.title = event.title;
			reportMetadata();
		}
	});

	cmd.on('permission_mode_changed', event => {
		if (event.type === 'permission_mode_changed' && event.mode) {
			mem.permissionMode = event.mode;
			reportMetadata();
		}
	});
}
