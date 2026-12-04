// Herdr integration for Command Code.
//
// Reports this Command Code session to the Herdr pane it runs in, so Herdr can:
//   - show the agent name, session title, model/context/mode tokens, custom
//     working labels (compaction / subagents), and live idle / working / blocked
//     state in the sidebar and tab strip,
//   - notify when a turn finishes, a permission prompt opens, or an interactive
//     question / plan-mode prompt is waiting on the human,
//   - let `herdr agent wait` automate against it,
//   - resume the same Command Code session (with model, effort, and permission
//     mode) after a Herdr server restart.
//
// Transport: prefers direct Unix domain socket NDJSON IPC via HERDR_SOCKET_PATH
// (sub-millisecond, zero process spawn) and falls back automatically to
// HERDR_BIN_PATH CLI (for Windows or if the socket is unavailable).
// Outside Herdr (HERDR_ENV unset) every part of this mod is a no-op.
//
// Protocol reference: https://herdr.dev/tui/docs/add-herdr-support/

import {execFile} from 'node:child_process';
import {createConnection} from 'node:net';
import type {ModApi} from '@commandcode/harness';

const SOURCE = 'commandcode';
const AGENT = 'command-code';
const DISPLAY_AGENT = 'command-code';
const REPORT_TIMEOUT_MS = 500;
const MAX_RESUME_ARGS = 64;
const MAX_RESUME_BYTES = 8192;
const FORBIDDEN_RESUME_CHAR = /['\x00-\x1f\x7f]/;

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
type HerdrContext = {bin?: string; socketPath?: string; paneId: string};

interface PersistedModState {
	seq: number;
	lastState?: HerdrState;
	sessionId?: string;
	title?: string;
	lastPolledSessionName?: string;
	model?: string;
	effort?: string;
	contextPct?: number;
	permissionMode?: string;
	workingLabel?: string;
	hadWorkingLabel?: boolean;
	activeSubagents?: number;
	lastMetadataSignature?: string;
	lastResumeSignature?: string;
}

interface PendingDispatch {
	method: 'pane.report_agent' | 'pane.report_agent_session' | 'pane.report_metadata' | 'pane.release_agent';
	build: (seq: number) => DispatchPayload;
}

function resolveHerdr(): HerdrContext | undefined {
	if (process.env.HERDR_ENV !== '1') return undefined;
	const paneId = process.env.HERDR_PANE_ID;
	if (!paneId) return undefined;
	const bin = process.env.HERDR_BIN_PATH || undefined;
	const socketPath = process.platform !== 'win32' ? process.env.HERDR_SOCKET_PATH || undefined : undefined;
	if (!bin && !socketPath) return undefined;
	return {bin, socketPath, paneId};
}

// Validate resume_argv against Herdr's rules so an unexpected value never causes
// Herdr to reject the entire report with `invalid_resume_argv`.
export function sanitizeResumeArgv(argv: readonly string[]): string[] | undefined {
	if (argv.length === 0 || argv.length > MAX_RESUME_ARGS) return undefined;
	const cmd = argv[0];
	if (!cmd || cmd.includes('/') || cmd.includes('\\')) return undefined;
	let totalBytes = 0;
	for (const arg of argv) {
		if (typeof arg !== 'string' || arg.length === 0 || FORBIDDEN_RESUME_CHAR.test(arg)) {
			return undefined;
		}
		totalBytes += Buffer.byteLength(arg, 'utf8');
		if (totalBytes > MAX_RESUME_BYTES) return undefined;
	}
	return [...argv];
}

interface DispatchPayload {
	seq: number;
	method: 'pane.report_agent' | 'pane.report_agent_session' | 'pane.report_metadata' | 'pane.release_agent';
	params: Record<string, unknown>;
	cliArgs: string[];
}

// Single-flight 2-slot coalescer: preserves the latest pending agent update AND
// the latest pending metadata update independently, while dispatching one frame
// at a time in strictly monotonic `seq` order so metadata can never race ahead
// of a state report.
function createOrderedCoalescer(
	nextSeq: () => number,
	dispatch: (payload: DispatchPayload, done: () => void) => void,
) {
	let inFlight = false;
	let pendingAgent: PendingDispatch | undefined;
	let pendingMetadata: PendingDispatch | undefined;

	function flush(): void {
		if (inFlight) return;
		const next = pendingAgent ?? pendingMetadata;
		if (!next) return;
		if (next === pendingAgent) {
			pendingAgent = undefined;
		} else {
			pendingMetadata = undefined;
		}
		inFlight = true;
		dispatch(next.build(nextSeq()), () => {
			inFlight = false;
			flush();
		});
	}

	return {
		enqueueAgent(item: PendingDispatch): void {
			pendingAgent = item;
			flush();
		},
		enqueueMetadata(item: PendingDispatch): void {
			pendingMetadata = item;
			flush();
		},
		clearPending(): void {
			pendingAgent = undefined;
			pendingMetadata = undefined;
		},
	};
}

export default function (cmd: ModApi): void {
	const herdr = resolveHerdr();
	if (!herdr) return;

	// Persist volatile state in `cmd.state` so hot reloads preserve monotonic
	// sequence numbers, sessionId, and metadata without emitting stale updates.
	const stateKey = 'herdr_agent_state';
	const existing = cmd.state?.get<PersistedModState>(stateKey);
	const mem: PersistedModState = existing ?? {
		seq: Date.now() * 1000,
	};

	function saveMem(): void {
		try {
			cmd.state?.set(stateKey, {...mem});
		} catch {
			// Headless / mock hosts without state persistence can ignore this.
		}
	}

	// Strictly monotonic even across restarts and long idle gaps.
	function nextSeq(): number {
		const nowSeq = Date.now() * 1000;
		mem.seq = mem.seq >= nowSeq ? mem.seq + 1 : nowSeq;
		saveMem();
		return mem.seq;
	}

	function sendViaCli(cliArgs: string[], done: () => void): void {
		if (!herdr?.bin) {
			done();
			return;
		}
		try {
			execFile(herdr.bin, cliArgs, {timeout: REPORT_TIMEOUT_MS, windowsHide: true}, () => done());
		} catch {
			done();
		}
	}

	function sendViaSocket(payload: DispatchPayload, onResult: (ok: boolean) => void): void {
		if (!herdr?.socketPath) {
			onResult(false);
			return;
		}
		let settled = false;
		const finish = (ok: boolean) => {
			if (settled) return;
			settled = true;
			try {
				socket.destroy();
			} catch {
				// ignore
			}
			onResult(ok);
		};

		let socket: ReturnType<typeof createConnection>;
		try {
			socket = createConnection(herdr.socketPath);
		} catch {
			onResult(false);
			return;
		}

		socket.setTimeout(REPORT_TIMEOUT_MS, () => finish(false));
		socket.on('error', () => finish(false));
		socket.on('data', () => finish(true));
		socket.on('end', () => finish(true));
		socket.on('connect', () => {
			try {
				const frame = JSON.stringify({
					id: `cmd-${payload.seq}`,
					method: payload.method,
					params: payload.params,
				});
				socket.write(`${frame}\n`);
			} catch {
				finish(false);
			}
		});
	}

	function dispatch(payload: DispatchPayload, done: () => void): void {
		if (herdr?.socketPath) {
			sendViaSocket(payload, ok => {
				if (ok) {
					done();
				} else {
					sendViaCli(payload.cliArgs, done);
				}
			});
			return;
		}
		sendViaCli(payload.cliArgs, done);
	}

	const queue = createOrderedCoalescer(nextSeq, dispatch);

	function buildResumeArgv(): string[] | undefined {
		if (!mem.sessionId) return undefined;
		const raw: string[] = ['cmd', '--resume', mem.sessionId];
		if (mem.model) raw.push('--model', mem.model);
		if (mem.effort) raw.push('--effort', mem.effort);
		if (mem.permissionMode && mem.permissionMode !== 'default') {
			raw.push('--permission-mode', mem.permissionMode);
		}
		return sanitizeResumeArgv(raw);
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
			const effort = cmd.getEffort?.();
			if (effort) mem.effort = effort;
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

	function report(state: HerdrState, message?: string): void {
		readLiveMetadata();
		const resume = buildResumeArgv();
		const sessionId = mem.sessionId;
		if (resume) {
			mem.lastResumeSignature = JSON.stringify(resume);
			saveMem();
		}

		queue.enqueueAgent({
			method: 'pane.report_agent',
			build: seq => {
				const params: Record<string, unknown> = {
					pane_id: herdr.paneId,
					source: SOURCE,
					agent: AGENT,
					state,
					seq,
				};
				const cliArgs = [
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
					String(seq),
				];
				if (message) {
					params.message = message;
					cliArgs.push('--message', message);
				}
				if (sessionId) {
					params.agent_session_id = sessionId;
					cliArgs.push('--agent-session-id', sessionId);
				}
				if (resume) {
					params.resume_argv = resume;
					cliArgs.push('--', ...resume);
				}
				return {seq, method: 'pane.report_agent', params, cliArgs};
			},
		});
	}

	function reportSessionIfChanged(startSource?: string): void {
		if (!mem.sessionId) return;
		readLiveMetadata();
		const resume = buildResumeArgv();
		const sessionId = mem.sessionId;
		const signature = JSON.stringify({id: sessionId, resume: resume ?? []});
		if (!startSource && signature === mem.lastResumeSignature) return;
		mem.lastResumeSignature = signature;
		saveMem();

		queue.enqueueAgent({
			method: 'pane.report_agent_session',
			build: seq => {
				const params: Record<string, unknown> = {
					pane_id: herdr.paneId,
					source: SOURCE,
					agent: AGENT,
					agent_session_id: sessionId,
					seq,
				};
				const cliArgs = [
					'pane',
					'report-agent-session',
					herdr.paneId,
					'--source',
					SOURCE,
					'--agent',
					AGENT,
					'--agent-session-id',
					sessionId,
					'--seq',
					String(seq),
				];
				if (startSource) {
					params.session_start_source = startSource;
					cliArgs.push('--session-start-source', startSource);
				}
				if (resume) {
					params.resume_argv = resume;
					cliArgs.push('--', ...resume);
				}
				return {seq, method: 'pane.report_agent_session', params, cliArgs};
			},
		});
	}

	// Report only on a real state change (blocked -> working -> blocked is
	// meaningful, working -> working is not).
	function setState(state: HerdrState, message?: string): void {
		if (state === mem.lastState && !message) return;
		mem.lastState = state;
		saveMem();
		report(state, message);
	}

	function reportMetadata(force = false): void {
		readLiveMetadata();

		const shouldClearLabels = !mem.workingLabel && Boolean(mem.hadWorkingLabel);
		const signature = JSON.stringify({
			d: DISPLAY_AGENT,
			t: mem.title ?? '',
			m: mem.model ?? '',
			c: mem.contextPct ?? null,
			p: mem.permissionMode ?? '',
			w: mem.workingLabel ?? '',
		});
		if (!force && !shouldClearLabels && signature === mem.lastMetadataSignature) return;
		mem.lastMetadataSignature = signature;
		mem.hadWorkingLabel = Boolean(mem.workingLabel);
		saveMem();

		const snapshot = {
			title: mem.title,
			model: mem.model,
			contextPct: mem.contextPct,
			permissionMode: mem.permissionMode,
			workingLabel: mem.workingLabel,
			shouldClearLabels,
		};

		queue.enqueueMetadata({
			method: 'pane.report_metadata',
			build: seq => {
				const tokens: Record<string, string> = {};
				const cliArgs = [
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
					String(seq),
				];
				const params: Record<string, unknown> = {
					pane_id: herdr.paneId,
					source: SOURCE,
					agent: AGENT,
					display_agent: DISPLAY_AGENT,
					seq,
				};

				if (snapshot.title) {
					params.title = snapshot.title;
					cliArgs.push('--title', snapshot.title);
				}
				if (snapshot.model) {
					tokens.model = snapshot.model;
					cliArgs.push('--token', `model=${snapshot.model}`);
				}
				if (typeof snapshot.contextPct === 'number') {
					tokens.context = `${snapshot.contextPct}%`;
					cliArgs.push('--token', `context=${snapshot.contextPct}%`);
				}
				if (snapshot.permissionMode) {
					tokens.mode = snapshot.permissionMode;
					cliArgs.push('--token', `mode=${snapshot.permissionMode}`);
				}
				if (Object.keys(tokens).length > 0) {
					params.tokens = tokens;
				}
				if (snapshot.workingLabel) {
					params.state_labels = {working: snapshot.workingLabel};
					cliArgs.push('--state-label', `working=${snapshot.workingLabel}`);
				} else if (snapshot.shouldClearLabels) {
					params.clear_state_labels = true;
					cliArgs.push('--clear-state-labels');
				}
				return {seq, method: 'pane.report_metadata', params, cliArgs};
			},
		});
	}

	cmd.hooks({
		onSessionStart: ({source} = {source: 'startup'}) => {
			if (source !== 'reload') {
				mem.workingLabel = undefined;
				mem.activeSubagents = 0;
				setState('idle');
			}
			reportMetadata(true);
		},
		onSessionEnd: ({reason} = {reason: 'shutdown'}) => {
			// Per Herdr docs: only release when the user actually quits.
			// Hot reload (`reload`) and in-process session switch (`replaced`)
			// keep the pane claimed by this agent.
			if (reason !== 'shutdown') return;
			queue.clearPending();
			const seq = nextSeq();
			dispatch(
				{
					seq,
					method: 'pane.release_agent',
					params: {
						pane_id: herdr.paneId,
						source: SOURCE,
						agent: AGENT,
						seq,
					},
					cliArgs: [
						'pane',
						'release-agent',
						herdr.paneId,
						'--source',
						SOURCE,
						'--agent',
						AGENT,
						'--seq',
						String(seq),
					],
				},
				() => {},
			);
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
		if (event.type === 'model_request_start' && event.model && event.model !== mem.model) {
			mem.model = event.model;
			saveMem();
			reportMetadata();
			reportSessionIfChanged();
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

	cmd.on('compaction_start', () => {
		mem.workingLabel = 'Compacting…';
		reportMetadata();
	});

	cmd.on('compaction_done', () => {
		if (mem.workingLabel === 'Compacting…') {
			mem.workingLabel = undefined;
			reportMetadata();
		}
	});

	cmd.on('subagent_start', event => {
		mem.activeSubagents = (mem.activeSubagents ?? 0) + 1;
		const subType = event.type === 'subagent_start' ? event.subagentType : undefined;
		mem.workingLabel = subType ? `Subagent: ${subType}` : 'Running subagent…';
		reportMetadata();
	});

	cmd.on('subagent_stop', () => {
		mem.activeSubagents = Math.max(0, (mem.activeSubagents ?? 1) - 1);
		if (
			mem.activeSubagents === 0 &&
			(mem.workingLabel?.startsWith('Subagent') || mem.workingLabel === 'Running subagent…')
		) {
			mem.workingLabel = undefined;
			reportMetadata();
		}
	});

	cmd.on('turn_end', () => {
		reportMetadata();
	});

	cmd.on('run_end', () => {
		mem.workingLabel = undefined;
		mem.activeSubagents = 0;
		setState('idle');
		reportMetadata();
	});

	cmd.on('run_error', () => {
		mem.workingLabel = undefined;
		mem.activeSubagents = 0;
		setState('idle');
		reportMetadata();
	});

	cmd.on('interrupted', () => {
		mem.workingLabel = undefined;
		mem.activeSubagents = 0;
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
			saveMem();
			reportMetadata();
			reportSessionIfChanged();
		}
	});
}
