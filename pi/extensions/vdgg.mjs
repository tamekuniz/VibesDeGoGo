import { createHash } from 'node:crypto';
import { spawnSync } from 'node:child_process';
import { existsSync, readFileSync, realpathSync, writeFileSync, unlinkSync, lstatSync } from 'node:fs';
import { dirname, join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import { planningStatus, isPlanningTransition, purePlanningTransition, selectedContract, parseTasks } from './planning.mjs';

const edition = resolve(dirname(fileURLToPath(import.meta.url)), '../../.agents/skills/vibesdegogo');
const plannerFile = resolve(dirname(fileURLToPath(import.meta.url)), 'planning.mjs');
const planningInstructions = {
  '4-A': '方針をplanning.mdへ。## Goal / ## Approach / ## Dependencies / ## Open questionsを非空本文で記す。未決事項は解決してからNoneまたはなしにする。実装コードは書かない。',
  '4-B': 'todo.mdを小タスクへ分解。## T<n>:、### Scope（1行1振る舞い）、### Depends on（先行task IDsまたはNone）、### Location（repo相対path）を記す。最大3ファイル、task契約8KiB以内。隠れ依存と独立変更を分け、不可分なら確認待ちにする。',
  '4-C': '現在taskだけの契約を完成。Location/Excerpt/Intentを保持し、Expected behavior / Verification / Failure check / Stop conditionsを追加。Excerptは現在コードのverbatim2行以上または新規。新コードを書かない。Core checkに通るまで修正する。',
  '4-R': 'planning.mdと現在task/依存taskのScopeを読んで粒度レビュー。独立した変更/異種リスクを混ぜていないか、1検証cycleで完結するか、隠れ依存/未決設計がないかを判断。Formation STEP_4R_AIを解決し外部なら実際に委任、inlineならprimaryの自己レビューと明記。plan-review.mdへstrict JSON: reviewer, planning_sha256, todo_sha256, verdict(pass|split|clarify), tasks[{id,verdict,reason,checks:{one_behavior,bounded,verifiable,no_open_design}}], findings[{task,action(split|clarify),reason}]。checksはboolean。部分レビューは同じhashの既存tasksを保持して追記。全task pass＋findingsなしだけStep5へ。',
  ready: '4-A/B/C/R完了。planning/todoを変更したら再レビュー。次callはtrusted sourceとliteral Step5遷移またはtask_beginのみ。成果物作成/変更と遷移は同じBashに混ぜない。',
};
const stepsFile = resolve(dirname(fileURLToPath(import.meta.url)), '../skills/vibesdegogo-pi/references/steps.json');
const quote = value => "'" + value.replaceAll("'", "'\\''") + "'";
const contract = 'VDGG for pi: use one tool per response. State and hook evidence decide progress. '
  + 'Source "$VDGG_CODEX_SKILL_DIR/scripts/vdgg-state.sh" in bash. '
  + 'Agree Goal/Constraints/Acceptance before vdgg_state_init. '
  + 'Implementation changes only via vdgg_patch_apply; never forge sidecars or test/review evidence. '
  + 'Council is qwenmagi. External failures never silently fall back to primary. '
  + 'Separate verified facts from assumptions. [Intentional Stop] needs a concrete reason.';

function rootFor(cwd) {
  const result = spawnSync('git', ['-C', cwd, 'rev-parse', '--show-toplevel'], { encoding: 'utf8' });
  return realpathSync(result.status === 0 ? result.stdout.trim() : cwd);
}

function stateFor(root) {
  const active = join(root, '.codex/.vdgg-active');
  if (!existsSync(active)) return null;
  const id = readFileSync(active, 'utf8').trim();
  if (!/^[a-zA-Z0-9-]+$/.test(id)) throw new Error('Invalid VDGG active id');
  const raw = readFileSync(join(root, `.codex/.vdgg-state-${id}`), 'utf8');
  const fields = Object.fromEntries(raw.trim().split('\n').map(line => {
    const i = line.indexOf('=');
    return [line.slice(0, i), line.slice(i + 1)];
  }));
  return { ...fields, raw, id, readLog: join(root, `.codex/.vdgg-read-${id}`) };
}

// Match pi's actual target, including symlinked parents and new files.
function canonicalPath(path, cwd) {
  const absolute = resolve(cwd, path);
  let existing;
  try { existing = lstatSync(absolute); } catch (error) { if (error.code !== 'ENOENT') throw error; }
  if (existing) return realpathSync(absolute);
  const parent = dirname(absolute);
  return parent === absolute ? absolute : join(canonicalPath(parent, cwd), absolute.slice(parent.length + 1));
}

export default function vdgg(pi) {
  const skill = process.env.VDGG_CODEX_SKILL_DIR || edition;
  const pending = new Map();
  const planningSessions = new Set();
  let stopState = '', continuations = 0, successfulTools = 0, fault = '';
  const env = { ...process.env, VDGG_CODEX_SKILL_DIR: skill };
  // Do not inherit another host's root/state overrides into this checkout.
  for (const key of ['VDGG_CWD', 'VDGG_STATE_DIR', 'VDGG_TASKS_DIR']) {
    delete env[key];
    delete process.env[key];
  }
  process.env.VDGG_CODEX_SKILL_DIR = skill;
  process.env.VDGG_PI_PLANNER = plannerFile;


  function workflowDir(root, state) {
    const dir = join(root, 'tasks/vdgg', state.id);
    if (realpathSync(dir) !== dir) throw new Error('Planning directory must be canonical, without aliases');
    return dir;
  }
  function approvalFile(root, state) {
    return join(root, '.codex', '.vdgg-planning-approved-' + state.id);
  }
  function artifact(path, limit = 262144) {
    const info = lstatSync(path);
    if (!info.isFile() || info.isSymbolicLink() || info.size > limit) throw new Error('Unsafe/oversized planning artifact');
    return readFileSync(path);
  }
  function snapshot(root, state) {
    const dir = workflowDir(root, state), hash = bytes => createHash('sha256').update(bytes).digest('hex');
    return { version: 1, root, id: state.id,
      planning_sha256: hash(artifact(join(dir, 'planning.md'), 32768)),
      todo_sha256: hash(artifact(join(dir, 'todo.md'))),
      review_sha256: hash(artifact(join(dir, 'plan-review.md'))) };
  }
  function planningEnabled(root, state) {
    const key = root + ':' + state.id;
    if (state.phase === 'planning') { planningSessions.add(key); return true; }
    if (planningSessions.has(key)) return true;
    const dir = workflowDir(root, state);
    for (const name of [join(dir, 'planning.md'), approvalFile(root, state)]) {
      try { lstatSync(name); return true; } catch (error) { if (error.code !== 'ENOENT') throw error; }
    }
    const todo = join(dir, 'todo.md');
    return existsSync(todo) && parseTasks(artifact(todo).toString('utf8')).some(t => t.sections.some(s => s.name === 'Scope'));
  }
  function approvedSnapshot(root, state) {
    const dir = workflowDir(root, state);
    const approved = JSON.parse(artifact(approvalFile(root, state), 4096).toString('utf8'));
    const current = snapshot(root, state);
    if (!approved || Object.keys(current).some(k => approved[k] !== current[k])) throw new Error('Approved planning snapshot changed; preserve state and re-plan instead of selecting an unreviewed task');
  }
  function shortDiagnostic(value, limit = 2048) {
    const suffix = '\n[diagnostic truncated; inspect artifacts/status]';
    if (Buffer.byteLength(value) <= limit) return value;
    let head = Buffer.from(value).subarray(0, limit - Buffer.byteLength(suffix)).toString('utf8');
    while (Buffer.byteLength(head + suffix) > limit) head = head.slice(0, -1);
    return head + suffix;
  }
  function currentDiagnostics(plan) {
    const lines = plan.problems.join('\n').split('\n');
    const kept = lines.filter(l => !/^T[1-9][0-9]*:/.test(l) || l.startsWith(plan.task_id + ':'));
    return shortDiagnostic(kept.join('\n') + (kept.length < lines.length ? `\n[${lines.length-kept.length} other-task diagnostics omitted]` : ''));
  }

  function hook(name, input, root) {
    const result = spawnSync('bash', [join(skill, 'scripts', `vdgg-hook-${name}.sh`)], {
      cwd: root, env, input: JSON.stringify(input), encoding: 'utf8', timeout: 10000, maxBuffer: 1024 * 1024,
    });
    if (result.error || result.status !== 0) throw new Error(result.stderr?.trim() || `VDGG ${name} hook failed; no gate was passed`);
    return result.stdout;
  }

  function eventFor(event, cwd) {
    const names = { bash: 'Bash', read: 'Read', edit: 'Edit', write: 'Write' };
    if (!names[event.toolName]) throw new Error(`VDGG does not guard tool ${event.toolName}; use read/bash/edit/write`);
    const tool_input = { ...event.input };
    if (event.toolName !== 'bash') {
      if (typeof tool_input.path !== 'string') throw new Error('VDGG requires a tool path');
      tool_input.file_path = canonicalPath(tool_input.path, cwd);
      event.input.path = tool_input.file_path;
    }
    return { cwd, tool_name: names[event.toolName], tool_input };
  }

  pi.on('session_start', () => { pending.clear(); planningSessions.clear(); stopState = ''; continuations = 0; successfulTools = 0; fault = ''; });
  pi.on('before_agent_start', event => ({ systemPrompt: event.systemPrompt + '\n\n' + contract }));
  pi.on('context', (event, ctx) => {
    const root = rootFor(ctx.cwd), state = stateFor(root);
    const steps = existsSync(stepsFile) ? JSON.parse(readFileSync(stepsFile, 'utf8')) : {};
    let text = `${contract}\nRoot: ${root}\n${state?.raw || 'Step 0: no active state.'}\n`
      + (steps[state?.phase || 'none'] || 'Read the pi skill for the current phase.');
    try {
    if (state?.phase === 'planning') {
      planningSessions.add(root + ':' + state.id);
      const plan = planningStatus(root, state, skill);
      text += `\nPlanning artifacts: ${join(root, 'tasks/vdgg', state.id)}\nPlanning stage: ${plan.stage}\n${planningInstructions[plan.stage]}\nTask: ${plan.task_id || 'none'}\n${currentDiagnostics(plan)}\n`;
      text += `Hashes: planning_sha256=${plan.planning_sha256 || 'pending'}, todo_sha256=${plan.todo_sha256 || 'pending'}\n`;
      text += 'Run node "$VDGG_PI_PLANNER" status for the current packet/hashes.\n' + plan.packet;
    } else if (state && ['task-selected', 'implementing', 'testing', 'reflection'].includes(state.phase)) {
      text += '\nSelected task contract:\n' + selectedContract(root, state);
    }
    } catch (error) {
      text += '\n[Intentional Stop] Planning artifact cannot be read safely; inspect/repair it without forging approval.\n' + shortDiagnostic(error.message);
    }
    return { messages: [...event.messages.filter(m => m.customType !== 'vdgg-state'), {
      role: 'custom', customType: 'vdgg-state', content: text, display: false, timestamp: Date.now(),
    }] };
  });

  pi.on('tool_call', (event, ctx) => {
    try {
      if (fault) throw new Error(fault + '; repair the hook and reload pi');
      const root = rootFor(ctx.cwd);
      if (realpathSync(ctx.cwd) !== root) throw new Error(`Start VDGG pi from repository root: ${root}`);
      if (pending.size) throw new Error('VDGG runs one tool at a time; wait for the previous result');
      if (event.toolName !== 'bash' && existsSync(join(root, '.codex/.vdgg-error-pending'))) {
        throw new Error('Acknowledge the failed Bash command with [Error Acknowledged] in bash before using another tool');
      }
      const input = eventFor(event, root), state = stateFor(root);
      let seal;
      if (state && ['planning', 'task-selected', 'progress', 'followup'].includes(state.phase) && event.toolName === 'bash' && isPlanningTransition(input.tool_input.command) && planningEnabled(root, state)) {
        if (!purePlanningTransition(input.tool_input.command, skill)) throw new Error('Step4: keep artifact writes/status commands separate from trusted source and selection helpers');
        if (state.phase === 'planning') {
          const plan = planningStatus(root, state, skill);
          if (!plan.ready) throw new Error(`Step4 ${plan.stage} blocks selection: ${currentDiagnostics(plan)}`);
          seal = snapshot(root, state);
        } else approvedSnapshot(root, state);
      }
      const readLog = state?.phase === 'investigating' ? state.readLog : null;
      const before = readLog && existsSync(readLog) ? readFileSync(readLog) : null;
      hook('pretool', input, root);
      if (seal) writeFileSync(approvalFile(root, state), JSON.stringify(seal));
      pending.set(event.toolCallId, { input, root, readLog, before });
    } catch (error) { return { block: true, reason: error.message }; }
  });

  pi.on('tool_result', (event, ctx) => {
    const call = pending.get(event.toolCallId);
    if (!call) return; // Blocked siblings must not release another call.
    pending.delete(event.toolCallId);
    try {
      // Shared Bash hooks log before execution; failed calls prove no read.
      if (event.isError && call.readLog) {
        if (call.before === null) { if (existsSync(call.readLog)) unlinkSync(call.readLog); }
        else writeFileSync(call.readLog, call.before);
      }
      if (event.toolName === 'read' && !event.isError) hook('pretool', {
        cwd: call.root, tool_name: 'Bash', tool_input: { command: 'cat -- ' + quote(call.input.tool_input.file_path) },
      }, call.root);
      const output = event.content.filter(c => c.type === 'text').map(c => c.text).join('\n');
      // pi's Bash tool appends its real exit status to errors; unknown failures
      // must not masquerade as grep/rg's normal no-match status (1).
      const status = event.details?.exitCode ?? output.match(/(?:^|\n)Command exited with code ([0-9]+)\s*$/)?.[1];
      const exitCode = event.isError ? (Number(status) > 0 ? Number(status) : 2) : 0;
      hook('posttool', { ...call.input, tool_response: {
        exit_code: exitCode,
        output,
      } }, call.root);
      if (!event.isError) successfulTools++;
    } catch (error) {
      fault = error.message;
      ctx.ui.notify(error.message, 'error');
      return { isError: true, content: [...event.content, { type: 'text', text: error.message }] };
    }
  });

  pi.on('agent_end', (event, ctx) => {
    if (ctx.signal?.aborted) return;
    try {
      const root = rootFor(ctx.cwd), state = stateFor(root);
      if (!state) return;
      const last = [...event.messages].reverse().find(m => m.role === 'assistant');
      if (last?.stopReason === 'aborted') return;
      const text = last?.content?.filter(c => c.type === 'text').map(c => c.text).join('\n') || '';
      const verdict = JSON.parse(hook('stop', { cwd: root, last_assistant_message: text }, root) || '{}');
      if (verdict.decision !== 'block') return;
      const progress = state.raw + successfulTools;
      if (progress !== stopState) { stopState = progress; continuations = 0; }
      if (++continuations > 3) {
        pi.sendMessage({ customType: 'vdgg-stop', display: true,
          content: '[Intentional Stop] VDGG state and successful tools did not advance after 3 continuations. State is preserved; inspect the blocked gate before resuming.' }, { deliverAs: 'nextTurn' });
        ctx.ui.notify('[Intentional Stop] VDGG made no progress after 3 continuations; state is preserved.', 'warning');
        return;
      }
      pi.sendMessage({ customType: 'vdgg-continue', display: true,
        content: verdict.reason + '\nContinue the current Step. Resolve failed gates; do not claim completion or repeat failed commands without [Error Acknowledged].',
      }, { triggerTurn: true, deliverAs: 'followUp' });
    } catch (error) { ctx.ui.notify('[Intentional Stop] ' + error.message + '; state is preserved.', 'error'); }
  });
}
