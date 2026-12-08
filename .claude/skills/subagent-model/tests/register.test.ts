import { expect, test } from 'claude-code/testing'
import type { AgentSpawnInput, AgentSpawnResult, TurnStepInput } from 'claude-code'

import {
  DEFAULT_TABLE, type Deps, type Effort, decide, decidePolicy, family, findRoot, onSpawn, parseConfig, parsePolicy,
  renderLine, resolveRoot, resolveStepEffort, stepEffort, stepHook,
} from '../hooks/register'

const FABLE = 'claude-fable-5-2[1m]'
const ON = { table: DEFAULT_TABLE }
const SID = '0a1b2c3d-0000-4000-8000-000000000001'

const spawn = (over: Partial<AgentSpawnInput> = {}): AgentSpawnInput => ({
  tool_use_id: 't1',
  prompt: 'p',
  description: 'd',
  subagentType: 'general-purpose',
  provider: { plugin: 'engine', tier: 'core' },
  parentModel: FABLE,
  background: false,
  fork: false,
  ...over,
} as AgentSpawnInput)

const profile = (block: unknown) => JSON.stringify({ workflow: { subagent_model: block } })
// Lets the fire-and-forget trace chain settle; the engine types carry no timer globals.
const tick = async () => {
  for (let i = 0; i < 10; i++) await Promise.resolve()
}

test('parseConfig: off unless enabled is exactly true; a bad table row is dropped', async () => {
  expect(parseConfig('{not json')).toBe(null)
  expect(parseConfig('{}')).toBe(null)
  expect(parseConfig(JSON.stringify({ workflow: {} }))).toBe(null)
  expect(parseConfig(profile({ enabled: false }))).toBe(null)
  expect(parseConfig(profile({ enabled: 'true' }))).toBe(null)
  expect(parseConfig(profile({ enabled: true, table: 'opus' }))).toBe(null)
  expect(parseConfig(profile({ enabled: true }))).toEqual({ table: DEFAULT_TABLE })
  expect(parseConfig(profile({ enabled: true, table: { Explore: 'sonnet', 'general-purpose': 'claude-opus-4-1', claude: 3 } })))
    .toEqual({ table: { Explore: 'sonnet' } })
})

test('family reads the family from aliases, [1m] and provider ids', async () => {
  expect(family(FABLE)).toBe('fable')
  expect(family('claude-mythos-5-2')).toBe('mythos')
  expect(family('us.anthropic.claude-opus-4-1-v1:0')).toBe('opus')
  expect(family('sonnet')).toBe('sonnet')
  expect(family('gpt-x')).toBe(undefined)
})

test('default table on a Fable parent lowers general-purpose, claude and Explore to opus; Plan passes', async () => {
  for (const subagentType of ['general-purpose', 'claude', 'Explore']) {
    expect(decide(spawn({ subagentType }), ON, {})).toEqual({ model: 'opus' })
  }
  expect(decide(spawn({ subagentType: 'Plan' }), ON, {})).toEqual({ pass: 'not in table' })
})

test('a custom Explore → sonnet row lowers Explore on Opus and on Fable parents', async () => {
  const custom = { table: { Explore: 'sonnet' as const } }
  expect(decide(spawn({ subagentType: 'Explore', parentModel: 'claude-opus-5-5' }), custom, {})).toEqual({ model: 'sonnet' })
  expect(decide(spawn({ subagentType: 'Explore' }), custom, {})).toEqual({ model: 'sonnet' })
})

test('off config passes every spawn', async () => {
  expect(decide(spawn(), null, {})).toEqual({ pass: 'off' })
})

test('env: a subagent model or FORCE passes; inherit/default/empty do not; a redirected alias passes', async () => {
  expect(decide(spawn(), ON, { subagentModel: 'opus' })).toEqual({ pass: 'env subagent model' })
  for (const subagentModel of ['inherit', 'default', '', ' Inherit ']) {
    expect(decide(spawn(), ON, { subagentModel })).toEqual({ model: 'opus' })
  }
  expect(decide(spawn(), ON, { subagentModelForce: '1' })).toEqual({ pass: 'env subagent model' })
  expect(decide(spawn(), ON, { defaultOpus: 'x' })).toEqual({ pass: 'alias redirected' })
  expect(decide(spawn(), ON, { defaultSonnet: 'x' })).toEqual({ model: 'opus' })
})

test('forks, resumes, teammates and workflow agents pass', async () => {
  expect(decide(spawn({ fork: true }), ON, {})).toEqual({ pass: 'fork' })
  expect(decide(spawn({ subagentType: 'fork' }), ON, {})).toEqual({ pass: 'fork' })
  expect(decide(spawn({ resume: { agentId: 'a' } }), ON, {})).toEqual({ pass: 'resume' })
  expect(decide(spawn({ isTeammate: true }), ON, {})).toEqual({ pass: 'teammate' })
  expect(decide(spawn({ workflow: { runId: 'wf_1', agentIndex: 1 } }), ON, {})).toEqual({ pass: 'workflow' })
})

test('a named model passes; inherit is lowered', async () => {
  expect(decide(spawn({ model: 'haiku' }), ON, {})).toEqual({ pass: 'named model' })
  expect(decide(spawn({ model: 'inherit' }), ON, {})).toEqual({ model: 'opus' })
})

test('a non-engine agent under a built-in name and a pinned built-in pass', async () => {
  expect(decide(spawn({ subagentType: 'Explore', provider: { plugin: 'some-plugin', tier: 'user' } }), ON, {}))
    .toEqual({ pass: 'not engine' })
  const table = { table: { 'statusline-setup': 'haiku' as const } }
  expect(decide(spawn({ subagentType: 'statusline-setup' }), table, {})).toEqual({ pass: 'pinned built-in' })
})

test('only lowers: equal or cheaper parent and an unknown family pass', async () => {
  expect(decide(spawn({ parentModel: 'claude-opus-5-5' }), ON, {})).toEqual({ pass: 'not cheaper' })
  expect(decide(spawn({ parentModel: 'sonnet' }), ON, {})).toEqual({ pass: 'not cheaper' })
  expect(decide(spawn({ parentModel: 'my-custom-model' }), ON, {})).toEqual({ pass: 'unknown parent family' })
})

test('resolveRoot takes the git top level, else the start directory', async () => {
  expect(resolveRoot('/repo/src', 0, '/repo\n')).toBe('/repo')
  expect(resolveRoot('/wt/sub', 0, '/wt\n')).toBe('/wt')
  expect(resolveRoot('/x', 128, '')).toBe('/x')
  expect(resolveRoot('/x', 0, '  ')).toBe('/x')
})

test('findRoot: the start profile wins, else the git top level, else the start directory', async () => {
  const probed: string[] = []
  let gitCalls = 0
  const io = (hasProfile: boolean, git: () => Promise<{ exitCode: number; stdout: string }>) => ({
    exists: async (p: string) => { probed.push(p); return hasProfile },
    git: () => { gitCalls++; return git() },
  })
  expect(await findRoot('/mono/app', io(true, async () => ({ exitCode: 0, stdout: '/mono\n' })))).toBe('/mono/app')
  expect(gitCalls).toBe(0)
  expect(probed).toEqual(['/mono/app/.claude/project-profile.json'])
  expect(await findRoot('/repo/src', io(false, async () => ({ exitCode: 0, stdout: '/repo\n' })))).toBe('/repo')
  expect(await findRoot('/x', io(false, async () => ({ exitCode: 128, stdout: '' })))).toBe('/x')
  expect(await findRoot('/x', io(false, async () => { throw new Error('git: not found') }))).toBe('/x')
  expect(gitCalls).toBe(3)
})

type Call = { e: AgentSpawnInput }
function harness(over: Partial<Deps> = {}, result: AgentSpawnResult | Error = { model: 'claude-opus-5-5', agentId: 'a1' }) {
  const reads: string[] = []
  const traces: { argv: readonly string[]; cwd: string }[] = []
  const calls: Call[] = []
  const notices: { id: string; text: string }[] = []
  const deps: Deps = {
    root: async () => '/proj',
    read: async (p) => {
      reads.push(p)
      return profile({ enabled: true })
    },
    env: async () => ({}),
    sessionId: async () => SID,
    trace: async (argv, cwd) => {
      traces.push({ argv, cwd })
    },
    efforts: new Map(),
    notice: (id, text) => {
      notices.push({ id, text })
    },
    pending: new Set(),
    seen: new Set(),
    spawns: new Map(),
    kept: new Set(),
    sleep: async () => undefined,
    ...over,
  }
  const next = async (e: AgentSpawnInput): Promise<AgentSpawnResult> => {
    calls.push({ e })
    if (result instanceof Error) throw result
    return result
  }
  return { deps, next, reads, traces, calls, notices }
}

test('onSpawn reads the profile under root, dispatches once lowered, and traces core\'s model', async () => {
  const h = harness()
  const res = await onSpawn(h.deps, spawn(), h.next)
  await tick()
  expect(res).toEqual({ model: 'claude-opus-5-5', agentId: 'a1' })
  expect(h.reads).toEqual(['/proj/.claude/project-profile.json'])
  expect(h.calls).toHaveLength(1)
  expect(h.calls[0]?.e.model).toBe('opus')
  expect(h.traces).toEqual([{
    argv: ['bash', '/proj/.claude/lib/costs/runtime-mark.sh', 'subagent', '--session', SID,
      '--agent-type', 'general-purpose', '--parent-model', FABLE, '--model', 'claude-opus-5-5'],
    cwd: '/proj',
  }])
})

test('onSpawn: a throwing root() or a missing profile dispatches the original event once, no trace', async () => {
  for (const over of [
    { root: async () => { throw new Error('no root') } },
    { read: async () => { throw new Error('ENOENT') } },
  ] as Partial<Deps>[]) {
    const h = harness(over)
    const e = spawn()
    await onSpawn(h.deps, e, h.next)
    await tick()
    expect(h.calls).toHaveLength(1)
    expect(h.calls[0]?.e).toBe(e)
    expect(h.calls[0]?.e.model).toBe(undefined)
    expect(h.traces).toHaveLength(0)
  }
})

test('onSpawn: a trace that throws synchronously or rejects never touches the result', async () => {
  for (const trace of [
    (() => { throw new Error('sync') }) as Deps['trace'],
    (async () => { throw new Error('async') }) as Deps['trace'],
  ]) {
    const h = harness({ trace })
    const res = await onSpawn(h.deps, spawn(), h.next)
    await tick()
    expect(res).toEqual({ model: 'claude-opus-5-5', agentId: 'a1' })
    expect(h.calls).toHaveLength(1)
  }
  const h = harness({ sessionId: (() => { throw new Error('sync sid') }) as Deps['sessionId'] })
  expect(await onSpawn(h.deps, spawn(), h.next)).toEqual({ model: 'claude-opus-5-5', agentId: 'a1' })
})

test('onSpawn: a rejecting next propagates and is not called again', async () => {
  const boom = new Error('boom')
  const h = harness({}, boom)
  let caught: unknown
  try {
    await onSpawn(h.deps, spawn(), h.next)
  } catch (err) {
    caught = err
  }
  expect(caught).toBe(boom)
  expect(h.calls).toHaveLength(1)
})

test('onSpawn: a deny or a result without agentId writes no trace', async () => {
  for (const result of [{ deny: 'x' }, { model: 'claude-opus-5-5' }] as AgentSpawnResult[]) {
    const h = harness({}, result)
    expect(await onSpawn(h.deps, spawn(), h.next)).toEqual(result)
    await tick()
    expect(h.traces).toHaveLength(0)
  }
})

test('onSpawn: a pass returns whatever next gave, never a deny of its own', async () => {
  const h = harness({ read: async () => profile({ enabled: false }) }, { model: 'm', agentId: 'a2' })
  const e = spawn()
  expect(await onSpawn(h.deps, e, h.next)).toEqual({ model: 'm', agentId: 'a2' })
  expect(h.calls[0]?.e).toBe(e)
  await tick()
  expect(h.traces).toHaveLength(0)
})

// Policy mode (workflow.subagent_policy).

const policyProfile = (block: unknown) => JSON.stringify({ workflow: { subagent_policy: block } })
const POLICY = { model: 'opus', effort: 'medium' } as const
const LINE = 'subagent policy (workflow.subagent_policy): opus/medium'
const policyOn = async () => policyProfile({ enabled: true })
const WORKFLOW = { subagentType: 'workflow-subagent', workflow: { runId: 'wf_1', agentIndex: 1 } }
const never = <T>() => new Promise<T>(() => undefined)

const step = (over: Partial<TurnStepInput> = {}): TurnStepInput => ({
  turnId: 'turn1',
  index: 0,
  model: 'claude-opus-5-5',
  effort: 'high',
  messageCount: 1,
  agentId: 'a1',
  ...over,
})

test('parsePolicy: on only with enabled true; defaults fill missing fields; an invalid field turns the Claude half off', async () => {
  expect(parsePolicy(policyProfile({ enabled: true }))).toEqual(POLICY)
  expect(parsePolicy(policyProfile({ enabled: true, claude: { model: 'fable' } }))).toEqual({ model: 'fable', effort: 'medium' })
  expect(parsePolicy(policyProfile({ enabled: true, claude: { model: 'claude-opus-5-5[1m]', effort: 'high' } })))
    .toEqual({ model: 'claude-opus-5-5[1m]', effort: 'high' })
  expect(parsePolicy(policyProfile({ enabled: true, claude: { effort: 'ultra' } }))).toEqual({ invalid: 'effort' })
  expect(parsePolicy(policyProfile({ enabled: true, claude: { model: 'x;rm' } }))).toEqual({ invalid: 'model' })
  expect(parsePolicy(policyProfile({ enabled: true, claude: { model: 3 } }))).toEqual({ invalid: 'model' })
  expect(parsePolicy(policyProfile({ enabled: true, claude: 'opus' }))).toEqual({ invalid: 'claude' })
  expect(parsePolicy(policyProfile({ enabled: false }))).toBe(null)
  expect(parsePolicy(policyProfile({ enabled: 'true' }))).toBe(null)
  expect(parsePolicy(JSON.stringify({ workflow: {} }))).toBe(null)
  expect(parsePolicy('{not json')).toBe(null)
})

test('policy: default — an unpinned built-in or workflow agent runs on the policy model, its steps on the policy effort', async () => {
  for (const subagentType of ['general-purpose', 'claude', 'Explore', 'Plan']) {
    expect(decidePolicy(spawn({ subagentType }), POLICY, {})).toEqual({ model: 'opus', effort: 'medium' })
  }
  expect(decidePolicy(spawn(WORKFLOW), POLICY, {})).toEqual({ model: 'opus', effort: 'medium' })
  const h = harness({ read: policyOn })
  const res = await onSpawn(h.deps, spawn(), h.next)
  expect(res).toEqual({ model: 'claude-opus-5-5', agentId: 'a1' })
  expect(h.calls).toHaveLength(1)
  expect(h.calls[0]?.e.model).toBe('opus')
  expect(h.deps.efforts.get('a1')).toBe('medium')
  expect(stepEffort(step({ agentId: 'a1', effort: 'high' }), h.deps.efforts)).toBe('medium')
  const w = harness({ read: policyOn })
  await onSpawn(w.deps, spawn(WORKFLOW), w.next)
  expect(w.calls[0]?.e.model).toBe('opus')
  expect(w.deps.efforts.get('a1')).toBe('medium')
})

test('policy: pinned agent — project, plugin and pinned built-in agents, forks and teammates pass untouched', async () => {
  for (const e of [
    spawn({ subagentType: 'qa-contract', provider: { plugin: 'project', tier: 'user' } }),
    spawn({ subagentType: 'overlap-reader', provider: { plugin: 'project', tier: 'user' } }),
    spawn({ subagentType: 'Explore', provider: { plugin: 'some-plugin', tier: 'user' } }),
    spawn({ subagentType: 'web-fetch' }),
    spawn({ subagentType: 'claude-code-guide' }),
    spawn({ subagentType: 'workflow-subagent' }),
    spawn({ fork: true }),
    spawn({ isTeammate: true }),
  ]) {
    expect('pass' in decidePolicy(e, POLICY, {})).toBe(true)
    const h = harness({ read: policyOn })
    await onSpawn(h.deps, e, h.next)
    expect(h.calls).toHaveLength(1)
    expect(h.calls[0]?.e).toBe(e)
    expect(h.deps.efforts.size).toBe(0)
    expect(h.notices).toHaveLength(0)
  }
})

test('policy: mismatch — a named model and a step effort that differ are corrected', async () => {
  const h = harness({ read: policyOn })
  await onSpawn(h.deps, spawn({ model: 'fable' }), h.next)
  expect(h.calls).toHaveLength(1)
  expect(h.calls[0]?.e.model).toBe('opus')
  expect(stepEffort(step({ agentId: 'a1', effort: 'xhigh' }), h.deps.efforts)).toBe('medium')
  expect(stepEffort(step({ agentId: 'a1', effort: undefined }), h.deps.efforts)).toBe(undefined)
  expect(stepEffort(step({ agentId: 'zz', effort: 'high' }), h.deps.efforts)).toBe(undefined)
})

test('policy: override — SUBAGENT_POLICY=off, the [operator-override] marker and the env levers leave the call as named', async () => {
  for (const policyOff of ['off', ' OFF ']) {
    expect(decidePolicy(spawn(), POLICY, { policyOff })).toEqual({ pass: 'session override' })
    const h = harness({ read: policyOn, env: async () => ({ policyOff }) })
    const e = spawn({ model: 'fable' })
    await onSpawn(h.deps, e, h.next)
    expect(h.calls[0]?.e).toBe(e)
    expect(h.deps.efforts.size).toBe(0)
  }
  const m = harness({ read: policyOn })
  await onSpawn(m.deps, spawn({ description: '[operator-override] scan', model: 'fable' }), m.next)
  expect(m.calls).toHaveLength(1)
  expect(m.calls[0]?.e.description).toBe('scan')
  expect(m.calls[0]?.e.model).toBe('fable')
  expect(m.deps.efforts.size).toBe(0)
  expect(m.notices).toEqual([{ id: 't1', text: 'subagent policy: operator override' }])
  for (const env of [{ subagentModel: 'sonnet' }, { subagentModelForce: '1' }]) {
    const h = harness({ read: policyOn, env: async () => env })
    await onSpawn(h.deps, spawn(), h.next)
    expect(h.calls[0]?.e.model).toBe(undefined)
    expect(h.deps.efforts.get('a1')).toBe('medium')
  }
  for (const env of [{ subagentEffort: 'high' }, { effortLevel: 'low' }]) {
    const h = harness({ read: policyOn, env: async () => env })
    await onSpawn(h.deps, spawn(), h.next)
    expect(h.calls[0]?.e.model).toBe('opus')
    expect(h.deps.efforts.size).toBe(0)
  }
})

test('policy: resume re-decides its effort entry from the current policy', async () => {
  const resumed = (over: Partial<AgentSpawnInput> = {}) => spawn({ resume: { agentId: 'x' }, ...over })
  expect(decidePolicy(resumed(), POLICY, {})).toEqual({ pass: 'resume' })
  expect(decidePolicy(resumed({ subagentType: 'web-fetch' }), POLICY, {})).toEqual({ pass: 'resume' })
  expect(decidePolicy(resumed({ isTeammate: true }), POLICY, {})).toEqual({ pass: 'teammate' })
  expect(decidePolicy(resumed(), POLICY, { policyOff: 'off' })).toEqual({ pass: 'session override' })
  const on = harness({ read: policyOn })
  on.deps.efforts.set('x', 'high')
  const e = resumed()
  await onSpawn(on.deps, e, on.next)
  expect(on.deps.efforts.get('x')).toBe('medium')
  expect(on.calls).toHaveLength(1)
  expect(on.calls[0]?.e).toBe(e)
  for (const over of [
    { read: async () => policyProfile({ enabled: false }) },
    { read: async () => JSON.stringify({ workflow: {} }) },
    { read: async () => { throw new Error('ENOENT') } },
    { read: async () => policyProfile({ enabled: true, claude: { effort: 'ultra' } }) },
    { read: policyOn, env: async () => ({ policyOff: 'off' }) },
  ] as Partial<Deps>[]) {
    const h = harness(over)
    h.deps.efforts.set('x', 'high')
    const r = resumed()
    await onSpawn(h.deps, r, h.next)
    expect(h.deps.efforts.has('x')).toBe(false)
    expect(h.calls).toHaveLength(1)
    expect(h.calls[0]?.e).toBe(r)
  }
  for (const over of [{ description: '[operator-override] go on' }, { isTeammate: true }] as Partial<AgentSpawnInput>[]) {
    const h = harness({ read: policyOn })
    h.deps.efforts.set('x', 'high')
    await onSpawn(h.deps, resumed(over), h.next)
    expect(h.deps.efforts.has('x')).toBe(false)
  }
})

test('policy: a step that arrives before the spawn resolves waits for it; a spawn that never resolves times out without hanging', async () => {
  let release!: () => void
  const gate = new Promise<void>((r) => { release = r })
  const h = harness({ read: policyOn, sleep: () => never<void>() })
  const spawning = onSpawn(h.deps, spawn(), async (e) => {
    h.calls.push({ e })
    await gate
    return { model: 'claude-opus-5-5', agentId: 'a1' }
  })
  await tick()
  expect(h.deps.pending.size).toBe(1)
  const stepping = resolveStepEffort(step({ agentId: 'a1', effort: 'high' }), h.deps)
  await tick()
  release()
  await spawning
  expect(await stepping).toBe('medium')
  expect(h.deps.pending.size).toBe(0)

  const stuck = harness({ read: policyOn })
  void onSpawn(stuck.deps, spawn(), () => never<AgentSpawnResult>())
  await tick()
  expect(stuck.deps.pending.size).toBe(1)
  expect(await resolveStepEffort(step({ agentId: 'a9', effort: 'high' }), stuck.deps)).toBe(undefined)
  expect(stuck.deps.seen.has('a9')).toBe(true)

  const main = harness({ read: policyOn, sleep: () => never<void>() })
  void onSpawn(main.deps, spawn(), () => never<AgentSpawnResult>())
  await tick()
  expect(await resolveStepEffort(step({ agentId: undefined, effort: 'high' }), main.deps)).toBe(undefined)

  let releaseA!: () => void
  const gateA = new Promise<void>((r) => { releaseA = r })
  const two = harness({ read: policyOn, sleep: () => never<void>() })
  const spawnA = onSpawn(two.deps, spawn({ tool_use_id: 'tA' }), async () => {
    await gateA
    return { model: 'claude-opus-5-5', agentId: 'A' }
  })
  void onSpawn(two.deps, spawn({ tool_use_id: 'tB' }), () => never<AgentSpawnResult>())
  await tick()
  expect(two.deps.pending.size).toBe(2)
  const stepA = resolveStepEffort(step({ agentId: 'A', effort: 'high' }), two.deps)
  releaseA()
  await spawnA
  expect(await stepA).toBe('medium')
  expect(two.deps.pending.size).toBe(1)
})

test('policy: the registered turn.step hook is a generator that delegates once and passes chunks and the result through', async () => {
  const deps = { efforts: new Map<string, Effort>([['a1', 'medium']]), pending: new Set<{ promise: Promise<void> }>(), seen: new Set<string>(), sleep: async () => undefined }
  const sent: unknown[] = []
  async function* fakeNext(e: TurnStepInput): AsyncGenerator<string, string> {
    sent.push(e.effort)
    yield 'c1'
    yield 'c2'
    return 'R'
  }
  const gen = stepHook(deps, step({ agentId: 'a1', effort: 'high' }), fakeNext)
  const chunks: string[] = []
  let r = await gen.next()
  while (!r.done) {
    chunks.push(r.value)
    r = await gen.next()
  }
  expect(chunks).toEqual(['c1', 'c2'])
  expect(r.value).toBe('R')
  expect(sent).toEqual(['medium'])
  const h = harness({ read: policyOn, env: async () => ({ policyOff: undefined, subagentEffort: undefined, effortLevel: undefined }) })
  await onSpawn(h.deps, spawn(), h.next)
  expect(h.calls[0]?.e.model).toBe('opus')
  expect(h.deps.efforts.get('a1')).toBe('medium')
})

test('policy: notice names the policy once per applied spawn; an empty tool_use_id gets none and the spawn is unaffected', async () => {
  const same = harness({ read: policyOn })
  await onSpawn(same.deps, spawn({ model: 'opus' }), same.next)
  expect(same.notices).toEqual([{ id: 't1', text: LINE }])
  const wf = harness({ read: policyOn })
  await onSpawn(wf.deps, spawn({ ...WORKFLOW, tool_use_id: 'wf' }), wf.next)
  await onSpawn(wf.deps, spawn({ ...WORKFLOW, tool_use_id: 'wf' }), wf.next)
  expect(wf.notices.map((n) => n.text)).toEqual([LINE, `${LINE} (2 spawns)`])
  const lines = new Map([['wf', `${LINE} (2 spawns)`]])
  expect(renderLine('wf', lines)).toBe(`${LINE} (2 spawns)`)
  expect(renderLine('t9', lines)).toBe(undefined)
  const empty = harness({ read: policyOn })
  expect(await onSpawn(empty.deps, spawn({ tool_use_id: '' }), empty.next)).toEqual({ model: 'claude-opus-5-5', agentId: 'a1' })
  expect(empty.notices).toHaveLength(0)
  expect(empty.deps.efforts.get('a1')).toBe('medium')
  const boom = harness({ read: policyOn, notice: () => { throw new Error('ui') } })
  expect(await onSpawn(boom.deps, spawn(), boom.next)).toEqual({ model: 'claude-opus-5-5', agentId: 'a1' })
  expect(boom.calls).toHaveLength(1)
  const res = harness({ read: policyOn })
  await onSpawn(res.deps, spawn({ resume: { agentId: 'x' } }), res.next)
  expect(res.notices).toEqual([{ id: 't1', text: 'subagent policy (workflow.subagent_policy): resume/medium' }])
})

test('policy: an invalid Claude half falls back to the legacy decision', async () => {
  const text = JSON.stringify({ workflow: { subagent_policy: { enabled: true, claude: { effort: 'ultra' } }, subagent_model: { enabled: true } } })
  const h = harness({ read: async () => text })
  await onSpawn(h.deps, spawn(), h.next)
  await tick()
  expect(h.calls).toHaveLength(1)
  expect(h.calls[0]?.e.model).toBe('opus')
  expect(h.traces).toHaveLength(1)
  expect(h.deps.efforts.size).toBe(0)
  expect(h.notices).toEqual([{ id: 't1', text: 'subagent policy: invalid effort — off' }])
  const opus = harness({ read: async () => text })
  const e = spawn({ parentModel: 'claude-opus-5-5' })
  await onSpawn(opus.deps, e, opus.next)
  expect(opus.calls[0]?.e).toBe(e)
})

test('policy: the trace is written only when the model changed; a denied override draws no notice', async () => {
  const lowered = harness({ read: policyOn })
  await onSpawn(lowered.deps, spawn(), lowered.next)
  await tick()
  expect(lowered.traces).toHaveLength(1)
  const named = harness({ read: policyOn })
  await onSpawn(named.deps, spawn({ model: 'fable', parentModel: 'claude-opus-5-5' }), named.next)
  await tick()
  expect(named.traces).toHaveLength(1)
  for (const e of [spawn({ parentModel: 'claude-opus-5-5' }), spawn({ model: 'inherit', parentModel: 'claude-opus-5-5' }), spawn({ model: 'opus' })]) {
    const same = harness({ read: policyOn })
    await onSpawn(same.deps, e, same.next)
    await tick()
    expect(same.traces).toHaveLength(0)
  }
  const denied = harness({ read: policyOn }, { deny: 'no' })
  await onSpawn(denied.deps, spawn({ description: '[operator-override] scan' }), denied.next)
  expect(denied.calls).toHaveLength(1)
  expect(denied.notices).toHaveLength(0)
})

const KEPT = 'subagent policy (workflow.subagent_policy): sonnet kept (cheaper than opus)'

test('policy: cheaper pick — a named model of a cheaper family passes as called; same, dearer, unreadable, redirected or forced take the policy', async () => {
  const applied = { model: 'opus', effort: 'medium' }
  expect(decidePolicy(spawn({ model: 'sonnet' }), POLICY, {})).toEqual({ kept: 'sonnet', under: 'opus' })
  expect(decidePolicy(spawn({ model: 'haiku' }), POLICY, {})).toEqual({ kept: 'haiku', under: 'opus' })
  expect(decidePolicy(spawn({ model: 'claude-sonnet-5-5[1m]' }), POLICY, {})).toEqual({ kept: 'claude-sonnet-5-5[1m]', under: 'opus' })
  expect(decidePolicy(spawn({ ...WORKFLOW, model: 'haiku' }), POLICY, {})).toEqual({ kept: 'haiku', under: 'opus' })
  for (const model of ['opus', 'claude-opus-5-5', 'fable', 'custom-model-x', 'inherit']) {
    expect(decidePolicy(spawn({ model }), POLICY, {})).toEqual(applied)
  }
  expect(decidePolicy(spawn({ model: 'sonnet' }), { model: 'custom-x', effort: 'medium' }, {})).toEqual({ model: 'custom-x', effort: 'medium' })
  expect(decidePolicy(spawn({ model: 'haiku' }), { model: 'haiku', effort: 'medium' }, {})).toEqual({ model: 'haiku', effort: 'medium' })

  expect(decidePolicy(spawn({ model: 'sonnet' }), POLICY, { defaultSonnet: 'claude-fable-5-2' })).toEqual(applied)
  expect(decidePolicy(spawn({ model: 'sonnet' }), POLICY, { defaultOpus: 'claude-fable-5-2' })).toEqual(applied)
  expect(decidePolicy(spawn({ model: 'claude-sonnet-5-5' }), POLICY, { defaultSonnet: 'x' })).toEqual({ kept: 'claude-sonnet-5-5', under: 'opus' })
  expect(decidePolicy(spawn({ model: 'sonnet' }), POLICY, { subagentModelForce: '1' })).toEqual({ effort: 'medium' })
  expect(decidePolicy(spawn({ model: 'sonnet' }), POLICY, { subagentModel: 'fable' })).toEqual({ effort: 'medium' })
  expect(decidePolicy(spawn({ model: 'sonnet[1m]' }), POLICY, { defaultSonnet: 'x' })).toEqual(applied)
  expect(decidePolicy(spawn({ model: 'sonnet' }), { model: 'opus[1m]', effort: 'medium' }, { defaultOpus: 'claude-haiku-5-5' }))
    .toEqual({ model: 'opus[1m]', effort: 'medium' })
  expect(decidePolicy(spawn({ model: 'sonnet' }), { model: 'fable', effort: 'medium' }, { defaultFable: 'x' }))
    .toEqual({ model: 'fable', effort: 'medium' })
  expect(decidePolicy(spawn({ model: 'sonnet' }), { model: 'opus[1m]', effort: 'medium' }, {})).toEqual({ kept: 'sonnet', under: 'opus[1m]' })
  expect(decidePolicy(spawn({ model: 'haiku' }), { model: 'sonnet', effort: 'medium' }, {})).toEqual({ kept: 'haiku', under: 'sonnet' })
  expect(decidePolicy(spawn({ model: 'sonnet' }), { model: 'sonnet', effort: 'medium' }, {})).toEqual({ model: 'sonnet', effort: 'medium' })

  const precedence: [AgentSpawnInput, Record<string, string>][] = [
    [spawn({ model: 'sonnet', subagentType: 'tracker-extractor' }), {}],
    [spawn({ model: 'sonnet', fork: true }), {}],
    [spawn({ model: 'sonnet', isTeammate: true }), {}],
    [spawn({ model: 'sonnet' }), { policyOff: 'off' }],
  ]
  for (const [e, env] of precedence) {
    expect('pass' in decidePolicy(e, POLICY, env)).toBe(true)
    const h = harness({ read: policyOn, env: async () => env })
    await onSpawn(h.deps, e, h.next)
    expect(h.calls[0]?.e).toBe(e)
    expect(h.deps.kept.size).toBe(0)
  }
  const marked = spawn({ model: 'sonnet', description: '[operator-override] scan' })
  expect(decidePolicy(marked, POLICY, {})).toEqual({ override: 'scan' })
  const m = harness({ read: policyOn })
  await onSpawn(m.deps, marked, m.next)
  expect(m.calls[0]?.e.description).toBe('scan')
  expect(m.deps.kept.size).toBe(0)

  const h = harness({ read: policyOn }, { model: 'claude-sonnet-5-5', agentId: 'a1' })
  const e = spawn({ model: 'sonnet' })
  await onSpawn(h.deps, e, h.next)
  expect(h.calls).toHaveLength(1)
  expect(h.calls[0]?.e).toBe(e)
  expect(h.deps.efforts.size).toBe(0)
  expect(h.deps.kept.has('a1')).toBe(true)
  expect(h.notices).toEqual([{ id: 't1', text: KEPT }])
  expect(stepEffort(step({ agentId: 'a1', effort: 'high' }), h.deps.efforts)).toBe(undefined)
  await tick()
  expect(h.traces).toHaveLength(0)

  const wf = harness({ read: policyOn })
  await onSpawn(wf.deps, spawn({ ...WORKFLOW, tool_use_id: 'wf', model: 'sonnet' }), wf.next)
  await onSpawn(wf.deps, spawn({ ...WORKFLOW, tool_use_id: 'wf' }), wf.next)
  expect(wf.notices.map((n) => n.text)).toEqual([KEPT, `${LINE} (2 spawns)`])

  const empty = harness({ read: policyOn })
  expect(await onSpawn(empty.deps, spawn({ model: 'sonnet', tool_use_id: '' }), empty.next)).toEqual({ model: 'claude-opus-5-5', agentId: 'a1' })
  expect(empty.notices).toHaveLength(0)
  expect(empty.deps.kept.has('a1')).toBe(true)

  const denied = harness({ read: policyOn }, { deny: 'no' })
  await onSpawn(denied.deps, spawn({ model: 'sonnet' }), denied.next)
  expect(denied.calls).toHaveLength(1)
  expect(denied.deps.kept.size).toBe(0)
  expect(denied.notices).toHaveLength(0)
})

test('policy: resume of a kept agent — keeps its effort while its id is retained; an evicted id falls back to the policy effort', async () => {
  const h = harness({ read: policyOn })
  for (let i = 0; i <= 200; i++) {
    await onSpawn(h.deps, spawn({ model: 'sonnet' }), async () => ({ model: 'claude-sonnet-5-5', agentId: `k${i}` }))
  }
  expect(h.deps.kept.size).toBe(200)
  expect(h.deps.kept.has('k0')).toBe(false)
  expect(h.deps.kept.has('k200')).toBe(true)
  await onSpawn(h.deps, spawn({ resume: { agentId: 'k1' } }), h.next)
  expect(h.deps.efforts.has('k1')).toBe(false)
  await onSpawn(h.deps, spawn({ resume: { agentId: 'k0' } }), h.next)
  expect(h.deps.efforts.get('k0')).toBe('medium')
})
