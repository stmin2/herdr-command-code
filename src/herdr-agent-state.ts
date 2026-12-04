// Herdr integration for Command Code.
//
// Reports this Command Code session to the Herdr pane it runs in, so Herdr can:
//   - show the agent name and idle / working / blocked state in the sidebar,
//   - notify when a turn finishes or a permission prompt is waiting,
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
const REPORT_TIMEOUT_MS = 500;

type HerdrContext = {bin: string; paneId: string};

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

	// Monotonic sequence source: Herdr ignores a report whose seq is not higher than
	// the last one it accepted, so stale/out-of-order reports can never overwrite
	// newer state. Milliseconds x 1000 leaves room for bursts inside one ms.
	let seq = Date.now() * 1000;
	let lastState: string | undefined;
	let sessionId: string | undefined;

	function nextSeq(): number {
		seq += 1;
		return seq;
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
		if (!sessionId) return [];
		return ['--', 'cmd', '--resume', sessionId];
	}

	function report(state: 'idle' | 'working' | 'blocked' | 'unknown', message?: string): void {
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
		if (sessionId) args.push('--agent-session-id', sessionId);
		args.push(...resumeArgv());
		run(args);
	}

	// Report only on a real state change (blocked -> working -> blocked is meaningful,
	// working -> working is not).
	function setState(state: 'idle' | 'working' | 'blocked' | 'unknown', message?: string): void {
		if (state === lastState && !message) return;
		lastState = state;
		report(state, message);
	}

	cmd.hooks({
		onSessionStart: () => {
			setState('idle');
		},
		onSessionEnd: () => {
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
		// A prompt waiting on the human is "blocked". We report it and return undefined so
		// the human still makes the decision - this mod never answers prompts.
		onPermissionRequest: ({toolName, description}) => {
			setState('blocked', description || toolName);
			return undefined;
		},
	});

	// A run is one user turn: it starts when the model begins working and ends when the
	// turn settles, which is exactly Herdr's working/idle pair.
	cmd.on('run_start', event => {
		if (event.type === 'run_start') {
			sessionId = event.sessionId;
		}
		lastState = undefined; // force a fresh report so the resume argv lands with it
		setState('working');
	});

	cmd.on('tool_running', () => {
		setState('working');
	});

	cmd.on('turn_start', () => {
		setState('working');
	});

	cmd.on('run_end', () => {
		setState('idle');
	});

	cmd.on('run_error', () => {
		setState('idle');
	});

	cmd.on('interrupted', () => {
		setState('idle');
	});
}
