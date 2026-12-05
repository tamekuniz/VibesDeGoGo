import { createHash } from 'node:crypto';
import { readFileSync, existsSync, lstatSync, realpathSync } from 'node:fs';
import { resolve, join, dirname, relative, isAbsolute } from 'node:path';
import { fileURLToPath } from 'node:url';
import { spawnSync } from 'node:child_process';

const core = resolve(dirname(fileURLToPath(import.meta.url)), '../../.agents/skills/vibesdegogo');
const sha = text => createHash('sha256').update(text).digest('hex');
const none = text => /^(none|なし)$/i.test(text.trim());
const text = value => typeof value === 'string' && value.trim().length > 0;
const checks = ['one_behavior', 'bounded', 'verifiable', 'no_open_design'];
export const MAX_CONTRACT_BYTES = 8192;

function taskDirectory(root, id) {
  if (!/^[A-Za-z0-9-]+$/.test(id)) throw new Error('Invalid VDGG id');
  let dir = realpathSync(root);
  for (const part of ['tasks', 'vdgg', id]) {
    dir = join(dir, part);
    try {
      const info = lstatSync(dir);
      if (info.isSymbolicLink() || !info.isDirectory()) throw new Error('Task directory must stay inside the repository without symlinks');
    } catch (error) { if (error.code !== 'ENOENT') throw error; }
  }
  return dir;
}

function readArtifact(path, limit = 262144) {
  let info;
  try { info = lstatSync(path); } catch (error) { if (error.code === 'ENOENT') return ''; throw error; }
  if (!info.isFile() || info.isSymbolicLink() || info.size > limit) throw new Error(`Unsafe or oversized artifact: ${path}`);
  return readFileSync(path, 'utf8');
}

// Ignore headings inside excerpts; retain the unmodified task text for hashes/context.
export function parseTasks(markdown) {
  const tasks = [];
  let current, section, fence;
  for (const line of markdown.split('\n')) {
    const marker = line.trimStart().match(/^(`{3,}|~{3,})/);
    if (!fence) {
      const heading = line.match(/^## (T[1-9][0-9]*):[ \t]+(.+)/);
      if (heading) { current = { id: heading[1], title: heading[2], sections: [], lines: [] }; tasks.push(current); section = null; }
      else if (/^## /.test(line)) { current = null; section = null; }
      const field = current && line.match(/^### (.+?)\s*$/);
      if (field) { section = { name: field[1], lines: [] }; current.sections.push(section); }
      else if (section) section.lines.push(line);
    } else if (section) section.lines.push(line);
    if (current) current.lines.push(line);
    if (marker) {
      if (!fence) fence = marker[1];
      else if (marker[1][0] === fence[0] && marker[1].length >= fence.length) fence = null;
    }
  }
  return tasks.map(t => ({ ...t, block: t.lines.join('\n').trim() }));
}

function field(task, name) {
  const found = task.sections.filter(s => s.name === name);
  return found.length === 1 ? found[0].lines.join('\n').trim() : '';
}

function location(root, body) {
  const value = (body.match(/`([^`]+)`/)?.[1] || body.trim().split(/\s+/)[0] || '').replace(/:[0-9]+(?:-[0-9]+)?$/, '');
  if (!value || isAbsolute(value) || value.split(/[\\/]/).includes('..') || value.includes('\0') || value.includes('\n')) throw new Error('Location must be a repository-relative file');
  const path = resolve(root, value);
  let prefix = root;
  for (const part of relative(root, path).split('/')) {
    prefix = join(prefix, part);
    try { if (lstatSync(prefix).isSymbolicLink()) throw new Error('Location uses a symlink'); }
    catch (error) { if (error.code !== 'ENOENT') throw error; }
  }
  const relPath = relative(root, path).toLowerCase();
  if (/^(?:\.git(?:\/|$)|\.vdgg-target$|\.(?:codex|claude)\/\.vdgg-|tasks\/vdgg(?:\/|$))/.test(relPath)) throw new Error('Location targets protected workflow files');
  let ancestor = path;
  while (!existsSync(ancestor) && dirname(ancestor) !== ancestor) ancestor = dirname(ancestor);
  if (!existsSync(path) && !lstatSync(ancestor).isDirectory()) throw new Error('New Location must have a directory ancestor');
  if (existsSync(path) && !lstatSync(path).isFile()) throw new Error('Location must be a file');
  const resolved = realpathSync(ancestor);
  const rel = relative(root, resolved);
  if (isAbsolute(rel) || rel === '..' || rel.startsWith('../') || lstatSync(ancestor).isSymbolicLink()) throw new Error('Location escapes the repository or uses a symlink');
  return existsSync(path) ? realpathSync(path) : path;
}

export function planningStatus(root, state, skillDir = core) {
  root = realpathSync(root);
  const dir = taskDirectory(root, state.id);
  let errorStage = '4-A';
  const result = (stage, problems = [], task, extra = {}) => ({ stage, ready: false, problems, task_id: task?.id, packet: task && Buffer.byteLength(task.block) <= MAX_CONTRACT_BYTES ? task.block : '', ...extra });
  try {
    const strategy = readArtifact(join(dir, 'planning.md'), 32768);
    const headings = ['Goal', 'Approach', 'Dependencies', 'Open questions'];
    const matches = [...strategy.matchAll(/^## (.+)\n([\s\S]*?)(?=^## |$(?![\s\S]))/gm)];
    if (headings.some(name => matches.filter(m => m[1].trim() === name).length !== 1) || /^\s*(?:```|~~~)/m.test(strategy)) return result('4-A', ['Use each strategy heading exactly once and plain prose, not implementation code']);
    const sections = Object.fromEntries(matches.map(m => [m[1].trim(), m[2].trim()]));
    const missing = ['Goal', 'Approach', 'Dependencies', 'Open questions'].filter(name => !text(sections[name]));
    if (missing.length || !none(sections['Open questions'] || '')) return result('4-A', [missing.length ? 'planning.md needs: ' + missing.join(', ') : 'Resolve Open questions before planning tasks']);
    errorStage = '4-B';
    const todo = readArtifact(join(dir, 'todo.md'));
    const hashes = { planning_sha256: sha(strategy), todo_sha256: sha(todo) };
    const tasks = parseTasks(todo), ids = tasks.map(t => t.id);
    const stage = (name, problems, task, extra = {}) => result(name, problems, task, { ...hashes, ...extra });
    if (!tasks.length || new Set(ids).size !== ids.length) return stage('4-B', ['todo.md needs unique ## T<n>: task headings']);
    for (const task of tasks) {
      if (Buffer.byteLength(task.block) > MAX_CONTRACT_BYTES) return stage('4-B', ['Task contract exceeds 8 KiB; reduce excerpts or split the task'], { ...task, block: '' });
      const scope = field(task, 'Scope'), depends = field(task, 'Depends on');
      if (!scope || scope.includes('\n') || none(scope) || !depends) return stage('4-B', ['Scope must declare one behavior on one line; Depends on must list earlier task IDs or None'], task);
      const deps = none(depends) ? [] : depends.split(/[,\s]+/);
      if (new Set(deps).size !== deps.length || deps.some(id => !ids.includes(id) || ids.indexOf(id) >= ids.indexOf(task.id))) return stage('4-B', ['Dependencies must be unique earlier tasks; reorder tasks or resolve the cycle/reference'], task);
      const locations = task.sections.filter(s => s.name === 'Location').map(s => location(root, s.lines.join('\n')));
      if (!locations.length || new Set(locations).size > 3) return stage('4-B', ['Use 1–3 distinct files per task; split the behavior without breaking a verification cycle'], task);
      task.dependencies = deps;
    }
    errorStage = '4-C';
    for (const task of tasks) {
      const required = ['Intent', 'Expected behavior', 'Verification', 'Failure check', 'Stop conditions'];
      const absent = required.filter(name => !field(task, name) || (name !== 'Stop conditions' && none(field(task, name))));
      if (!task.sections.some(s => s.name === 'Excerpt') || absent.length) return stage('4-C', ['Complete Location/Excerpt/Intent and: ' + absent.join(', ')], task);
    }
    // Reuse the common excerpt/prose checker; no new implementation code in plans.
    const checked = spawnSync('bash', ['-c', 'source "$1"; _vdgg_ev_check_plan "$2" "$3"', 'vdgg-planning', join(skillDir, 'scripts/vdgg-state.sh'), join(dir, 'todo.md'), root], {
      cwd: root, env: { ...process.env, VDGG_CWD: root, VDGG_STATE_DIR: join(root, '.codex'), VDGG_TASKS_DIR: join(root, 'tasks/vdgg') }, encoding: 'utf8', timeout: 10000, maxBuffer: 1048576,
    });
    if (checked.error || checked.status !== 0) {
      const message = (checked.stdout + checked.stderr).trim() || 'Common plan checker failed';
      return stage('4-C', [message], tasks.find(t => message.startsWith(t.id + ':')) || tasks[0]);
    }
    errorStage = '4-R';
    const rawReview = readArtifact(join(dir, 'plan-review.md'));
    if (!rawReview) return stage('4-R', ['Review task granularity; save strict JSON to plan-review.md'], tasks[0]);
    let review;
    try { review = JSON.parse(rawReview); } catch { return stage('4-R', ['plan-review.md must be strict JSON'], tasks[0]); }
    if (!review || typeof review !== 'object' || Array.isArray(review)) return stage('4-R', ['Review must be a JSON object'], tasks[0]);
    if (review.planning_sha256 !== hashes.planning_sha256 || review.todo_sha256 !== hashes.todo_sha256) return stage('4-R', ['Review is stale: re-review the current content hashes'], tasks[0]);
    if (!text(review.reviewer) || !['pass', 'split', 'clarify'].includes(review.verdict) || !Array.isArray(review.tasks) || !Array.isArray(review.findings)) return stage('4-R', ['Review needs reviewer, verdict, tasks and findings'], tasks[0]);
    const reviewed = new Map();
    for (const entry of review.tasks) {
      if (!entry || !ids.includes(entry.id) || reviewed.has(entry.id) || !text(entry.reason) || !['pass', 'split', 'clarify'].includes(entry.verdict) || checks.some(key => typeof entry.checks?.[key] !== 'boolean')) return stage('4-R', ['Invalid or duplicate per-task review; provide four boolean checks and a reason'], tasks[0]);
      if (entry.verdict === 'pass' && checks.some(key => !entry.checks[key])) return stage('4-R', ['Pass verdict contradicts failed task checks'], tasks.find(t => t.id === entry.id));
      reviewed.set(entry.id, entry);
    }
    if (review.findings.some(f => !f || !ids.includes(f.task) || !['split', 'clarify'].includes(f.action) || !text(f.reason))) return stage('4-R', ['Findings need a known task, split/clarify action and reason'], tasks[0]);
    const split = review.tasks.find(e => e.verdict === 'split') || review.findings.find(f => f.action === 'split');
    const clarify = review.tasks.find(e => e.verdict === 'clarify') || review.findings.find(f => f.action === 'clarify');
    const verdict = split ? 'split' : clarify ? 'clarify' : 'pass';
    if (review.verdict !== verdict) return stage('4-R', ['Overall verdict contradicts task verdicts/findings'], tasks[0]);
    if (split || clarify) {
      const finding = split || clarify;
      return stage(split ? '4-B' : '4-C', [finding.reason], tasks.find(t => t.id === (finding.id || finding.task)));
    }
    const pending = tasks.find(t => !reviewed.has(t.id));
    if (pending) return stage('4-R', ['Review this task and append its result; retain earlier results for the same hashes'], pending);
    return stage('ready', [], undefined, { ready: true });
  } catch (error) { return result(errorStage, [error.message]); }
}

export function isPlanningTransition(command) {
  return /vdgg_state_(advance|loop|write)\s+5\s+task-selected\b|\bvdgg_task_begin\b/.test(command.replace(/["']/g, ''));
}

// Check an approved snapshot immediately before selection, not before a script
// that may rewrite it. Keep artifact writes and transitions in separate calls.
export function purePlanningTransition(command, skillDir = core) {
  const helper = resolve(skillDir, 'scripts/vdgg-state.sh');
  const sources = [helper, `"${helper}"`, `'${helper}'`, '"$VDGG_CODEX_SKILL_DIR/scripts/vdgg-state.sh"'];
  const lines = command.split('\n').map(l => l.trim()).filter(l => l && !l.startsWith('#'));
  return lines.length > 0 && lines.every(line => {
    if (sources.some(s => line === 'source ' + s || line === '. ' + s)) return true;
    if (/[$`;&|<>\\]/.test(line)) return false;
    const plain = line.replace(/["']/g, '');
    return /^vdgg_state_(advance|loop|write)\s+5\s+task-selected(?:\s|$)/.test(plain) || /^vdgg_task_begin(?:\s|$)/.test(plain);
  });
}

export function selectedContract(root, state) {
  const id = state.current_task?.match(/^(T[1-9][0-9]*):/)?.[1];
  if (!id) return '';
  const path = join(taskDirectory(root, state.id), 'todo.md');
  const task = parseTasks(readArtifact(path)).find(t => t.id === id);
  return task && field(task, 'Scope') && Buffer.byteLength(task.block) <= MAX_CONTRACT_BYTES ? task.block : '';
}

if (process.argv[1] && resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  try {
    if (process.argv.length !== 3 || process.argv[2] !== 'status') throw new Error('Usage: node planning.mjs status');
    const found = spawnSync('git', ['rev-parse', '--show-toplevel'], { encoding: 'utf8' });
    const root = found.status === 0 ? found.stdout.trim() : process.cwd();
    const id = readFileSync(join(root, '.codex/.vdgg-active'), 'utf8').trim();
    console.log(JSON.stringify(planningStatus(root, { id }, process.env.VDGG_CODEX_SKILL_DIR || core), null, 2));
  } catch (error) { console.error(error.message); process.exitCode = 1; }
}
