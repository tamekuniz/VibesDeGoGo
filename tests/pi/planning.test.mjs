import { test } from 'node:test';
import assert from 'node:assert/strict';
import { mkdtempSync, mkdirSync, writeFileSync, readFileSync, rmSync, symlinkSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join, resolve } from 'node:path';
import { spawnSync } from 'node:child_process';
import { planningStatus, parseTasks, isPlanningTransition, purePlanningTransition, selectedContract } from '../../pi/extensions/planning.mjs';

const strategy = '## Goal\nChange one value.\n## Approach\nSmall verified patches.\n## Dependencies\nNone\n## Open questions\nNone\n';
function task(id = 'T1', depends = 'None') {
  return `## ${id}: change one value\n### Scope\nChange the alpha value.\n### Depends on\n${depends}\n### Location\n\`source.txt\`\n### Excerpt\n\`\`\`text\nalpha = 1\nbeta = 2\n\`\`\`\n### Intent\nChange alpha only.\n### Expected behavior\nAlpha equals two; beta is unchanged.\n### Verification\nCheck the first and second line after implementation.\n### Failure check\nThe assertion must fail for the old alpha value.\n### Stop conditions\nNone\n`;
}
function fixture(t) {
  const root = mkdtempSync(join(tmpdir(), 'vdgg-planning-'));t.after(() => rmSync(root, { recursive: true, force: true }));
  spawnSync('git', ['init', '-q', root]);mkdirSync(join(root, '.codex'));mkdirSync(join(root, 'tasks/vdgg/test-id'), { recursive: true });
  writeFileSync(join(root, '.codex/.vdgg-active'), 'test-id\n');writeFileSync(join(root, '.codex/.vdgg-state-test-id'), 'step=4\nphase=planning\nloop_count=0\nformation=\nvdgg_id=test-id\n');
  writeFileSync(join(root, 'source.txt'), 'alpha = 1\nbeta = 2\n');
  const dir = join(root, 'tasks/vdgg/test-id'), state = { id: 'test-id' };
  const put = (file, content) => writeFileSync(join(dir, file), content);
  const status = () => planningStatus(root, state);
  const ready = (body = task()) => { put('planning.md', strategy);put('todo.md', body);put('progress.md', 'pending\n'); };
  const review = (extra = {}) => {
    const s = status(), ids = parseTasks(readFileSync(join(dir, 'todo.md'), 'utf8')).map(t => t.id);
    const r = { planning_sha256: s.planning_sha256, todo_sha256: s.todo_sha256, reviewer: 'fixture-only reviewer', verdict: 'pass', findings: [], tasks: ids.map(id => ({ id, verdict: 'pass', reason: 'One bounded behavior with a failure check', checks: { one_behavior: true, bounded: true, verifiable: true, no_open_design: true } })), ...extra };
    put('plan-review.md', JSON.stringify(r));return r;
  };
  return { root, dir, state, put, status, ready, review };
}

test('A/B/C/R and ready are derived from completed artifacts', t => {
  const f=fixture(t);assert.equal(f.status().stage,'4-A');f.put('planning.md',strategy);assert.equal(f.status().stage,'4-B');
  f.put('todo.md',task().replace('### Failure check\nThe assertion must fail for the old alpha value.\n',''));assert.equal(f.status().stage,'4-C');
  f.ready();assert.equal(f.status().stage,'4-R');f.review();assert.equal(f.status().ready,true);
});
test('one current task, not the entire plan, is returned for C/R', t => {
  const f=fixture(t);f.ready(task()+task('T2','T1').replace('### Verification\nCheck the first and second line after implementation.\n',''));
  const s=f.status();assert.equal(s.task_id,'T2');assert.ok(!s.packet.includes('## T1:'));
  assert.match(selectedContract(f.root,{...f.state,current_task:'T1: fixture'}),/^## T1:/);
});
test('unknown, forward, cyclic and duplicate dependencies/IDs stay at B', t => {
  const f=fixture(t);
  for (const body of [task('T1','T9'),task('T1','T2')+task('T2','T1'),task()+task(),task()+task('T2','T1 T1')]) { f.ready(body);assert.equal(f.status().stage,'4-B'); }
});
test('open design questions stay at A', t => {
  const f=fixture(t);f.ready();f.put('planning.md',strategy.replace('## Open questions\nNone','## Open questions\nChoose the database'));assert.equal(f.status().stage,'4-A');
});
test('oversized task and four-file scope require decomposition', t => {
  const f=fixture(t);f.ready(task()+'\nExtra notes\n'+'x'.repeat(8192));assert.equal(f.status().stage,'4-B');assert.equal(f.status().packet,'');
  f.ready(task()+'\n### Location\n`two.txt`\n### Location\n`three.txt`\n### Location\n`four.txt`\n');assert.equal(f.status().stage,'4-B');
});
test('path escapes, symlink artifacts and alias files are not accepted', t => {
  const f=fixture(t);f.ready(task().replace('`source.txt`','`../source.txt`'));assert.equal(f.status().ready,false);
  f.ready();symlinkSync(join(f.root,'source.txt'),join(f.root,'alias.txt'));f.put('todo.md',task().replace('`source.txt`','`alias.txt`'));assert.equal(f.status().ready,false);
  rmSync(join(f.dir,'planning.md'));symlinkSync(join(f.root,'source.txt'),join(f.dir,'planning.md'));assert.equal(f.status().ready,false);
});
test('core still rejects invented excerpts and implementation code outside Excerpt', t => {
  const f=fixture(t);f.ready(task().replace('alpha = 1','alpha = 99'));assert.equal(f.status().stage,'4-C');
  f.ready(task()+'\n```js\nnewImplementation();\n```\n');assert.equal(f.status().stage,'4-C');
});
test('task-like headings inside fenced excerpts do not create tasks', () => {
  const body=task().replace('alpha = 1','alpha = 1\n## T99: fake\n### Scope');assert.deepEqual(parseTasks(body).map(t=>t.id),['T1']);
});
test('every task needs a non-contradictory review', t => {
  const f=fixture(t);f.ready(task()+task('T2','T1'));const r=f.review();r.tasks.pop();f.put('plan-review.md',JSON.stringify(r));assert.equal(f.status().task_id,'T2');assert.equal(f.status().stage,'4-R');
  r.tasks[0].checks.bounded=false;f.put('plan-review.md',JSON.stringify(r));assert.equal(f.status().ready,false);
});
test('split/clarify redirects to B/C and never authorizes selection', t => {
  const f=fixture(t);f.ready();for(const verdict of ['split','clarify']){const r=f.review();r.verdict=verdict;r.tasks[0].verdict=verdict;f.put('plan-review.md',JSON.stringify(r));assert.equal(f.status().stage,verdict==='split'?'4-B':'4-C');assert.equal(f.status().ready,false);}
});
test('any strategy/todo change invalidates the content-bound review', t => {
  const f=fixture(t);f.ready();f.review();f.put('todo.md',task()+'\n');assert.match(f.status().problems.join(' '),/stale/);
  f.ready();f.review();f.put('planning.md',strategy+'\n');assert.equal(f.status().stage,'4-R');
});
test('malformed, duplicate, unknown and contradictory review data fails closed', t => {
  const f=fixture(t);f.ready();f.put('plan-review.md','not JSON');assert.equal(f.status().ready,false);
  const r=f.review();r.tasks.push(r.tasks[0]);f.put('plan-review.md',JSON.stringify(r));assert.equal(f.status().ready,false);
  const unknown=f.review();unknown.findings=[{task:'T9',action:'split',reason:'unknown'}];f.put('plan-review.md',JSON.stringify(unknown));assert.equal(f.status().ready,false);
});
test('all selection helper spellings are detected and mixed writes are rejected', () => {
  for(const name of ['advance','loop','write'])assert.equal(isPlanningTransition(`vdgg_state_${name} 5 task-selected`),true);
  assert.equal(isPlanningTransition('vdgg_task_begin "T1: change" source.txt'),true);
  const source='source "$VDGG_CODEX_SKILL_DIR/scripts/vdgg-state.sh"\n';
  assert.equal(purePlanningTransition(source+'vdgg_state_advance 5 task-selected'),true);
  assert.equal(purePlanningTransition(source+'vdgg_state_advance 5 task-selected\nvdgg_task_begin "T1: change" source.txt'),true);
  for(const bad of ['python3 mutate.py\nvdgg_state_advance 5 task-selected','echo changed > todo.md\nvdgg_task_begin T1 source.txt','vdgg_state_advance 5 task-selected; rm todo.md','source malicious.sh\nvdgg_task_begin T1 source.txt'])assert.equal(purePlanningTransition(bad),false);
});
test('status CLI reads the real active session without changing state', t => {
  const f=fixture(t);f.ready();const script=resolve('pi/extensions/planning.mjs');const r=spawnSync('node',[script,'status'],{cwd:f.root,encoding:'utf8'});assert.equal(r.status,0,r.stderr);assert.equal(JSON.parse(r.stdout).stage,'4-R');
});


test('strategy/review faults stay at A/R instead of misdirecting decomposition', t => {
  const f=fixture(t);f.ready();f.put('planning.md',strategy+'## Approach\nA contradictory second approach\n');assert.equal(f.status().stage,'4-A');
  f.ready();f.put('planning.md',strategy+'```js\nnewCode();\n```\n');assert.equal(f.status().stage,'4-A');
  f.ready();f.put('planning.md','x'.repeat(32769));assert.equal(f.status().stage,'4-A');
  f.ready();for(const value of ['null','[]','false','123']){f.put('plan-review.md',value);assert.equal(f.status().stage,'4-R');}
  rmSync(join(f.dir,'plan-review.md'));symlinkSync(join(f.root,'source.txt'),join(f.dir,'plan-review.md'));assert.equal(f.status().stage,'4-R');
});
test('new file locations cannot be nested under a regular file', t => {
  const f=fixture(t);f.ready(task().replace('`source.txt`','`source.txt/new.js`').replace('```text\nalpha = 1\nbeta = 2\n```','new'));assert.equal(f.status().stage,'4-B');
});
test('core validates the provided plan, not a different active session', t => {
  const f=fixture(t);f.ready(task().replace('alpha = 1','alpha = 99'));
  const other=join(f.root,'tasks/vdgg/other-id');mkdirSync(other);writeFileSync(join(other,'todo.md'),task());writeFileSync(join(f.root,'.codex/.vdgg-active'),'other-id\n');
  assert.equal(f.status().stage,'4-C');
});
test('selected packet rejects unsafe IDs and parent aliases', t => {
  const f=fixture(t);f.ready();assert.throws(()=>selectedContract(f.root,{id:'../../../outside',current_task:'T1: change'}),/Invalid/);
  const external=mkdtempSync(join(tmpdir(),'vdgg-external-'));t.after(()=>rmSync(external,{recursive:true,force:true}));writeFileSync(join(external,'todo.md'),task());
  symlinkSync(external,join(f.root,'tasks/vdgg/alias-id'));assert.throws(()=>selectedContract(f.root,{id:'alias-id',current_task:'T1: change'}),/symlinks/);
});
test('parent symlink and protected workflow locations are rejected', t => {
  const f=fixture(t);symlinkSync(join(f.root,'.codex'),join(f.root,'alias'));f.ready(task().replace('`source.txt`','`alias/.vdgg-active`'));assert.equal(f.status().stage,'4-B');
  f.ready(task().replace('`source.txt`','`.codex/.vdgg-active`'));assert.equal(f.status().stage,'4-B');
});


test('malformed oversized tasks never leak an oversized packet', t => {
  const f=fixture(t);
  for(const body of [task().replace('### Scope\nChange the alpha value.\n',''),task('T1','T99')]) {
    f.ready(body+'x'.repeat(8192));const status=f.status();assert.equal(status.stage,'4-B');assert.equal(status.packet,'');assert.match(status.problems.join(' '),/8 KiB/);
  }
  f.ready();rmSync(join(f.dir,'planning.md'));symlinkSync(join(f.root,'missing.md'),join(f.dir,'planning.md'));assert.match(f.status().problems.join(' '),/Unsafe/);
});
