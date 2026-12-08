import type { AgentSpawnInput, AgentSpawnResult, Register, TurnStepInput } from 'claude-code'

export type Alias = 'haiku' | 'sonnet' | 'opus'

// Built-ins whose definition resolves to inherit, read from engine 2.1.322; re-verify on an
// engine update — a later pin on one of these would be overridden (ordered rule 5).
export const INHERIT_BUILTINS: readonly string[] = ['general-purpose', 'claude', 'Explore', 'Plan']
export const DEFAULT_TABLE: Readonly<Record<string, Alias>> = { 'general-purpose': 'opus', claude: 'opus', Explore: 'opus' }
const ALIASES: readonly string[] = ['haiku', 'sonnet', 'opus']
const RANK = { haiku: 1, sonnet: 2, opus: 3, fable: 4, mythos: 4 } as const
const FAMILIES = ['mythos', 'fable', 'opus', 'sonnet', 'haiku'] as const

export type Family = keyof typeof RANK
export type Config = { table: Readonly<Record<string, Alias>> } | null
export type Env = {
  subagentModel?: string
  subagentModelForce?: string
  defaultHaiku?: string
  defaultSonnet?: string
  defaultOpus?: string
  defaultFable?: string
  subagentEffort?: string
  effortLevel?: string
  policyOff?: string
}
export type Decision = { model: Alias } | { pass: string }
export type SpawnFacts = Pick<
  AgentSpawnInput,
  'subagentType' | 'provider' | 'model' | 'parentModel' | 'fork' | 'isTeammate' | 'workflow' | 'resume'
>

const isObject = (v: unknown): v is Record<string, unknown> => typeof v === 'object' && v !== null && !Array.isArray(v)
const isFork = (e: SpawnFacts) => e.fork || e.subagentType === 'fork'
function modelLever(env: Env): boolean {
  const subagentModel = (env.subagentModel ?? '').trim().toLowerCase()
  return !['', 'inherit', 'default'].includes(subagentModel) || (env.subagentModelForce ?? '') !== ''
}

/** The `workflow.<key>` block when it is an object with `enabled` exactly true; else `null`. */
function enabledBlock(text: string, key: string): Record<string, unknown> | null {
  let raw: unknown
  try {
    raw = JSON.parse(text)
  } catch {
    return null
  }
  if (!isObject(raw) || !isObject(raw.workflow)) return null
  const block = raw.workflow[key]
  return isObject(block) && block.enabled === true ? block : null
}

/** `null` means off: unreadable JSON, no opt-in, or a table that is not an object. */
export function parseConfig(text: string): Config {
  const block = enabledBlock(text, 'subagent_model')
  if (block === null) return null
  if (!('table' in block)) return { table: DEFAULT_TABLE }
  if (!isObject(block.table)) return null
  const table: Record<string, Alias> = {}
  for (const [type, alias] of Object.entries(block.table)) {
    if (typeof alias === 'string' && ALIASES.includes(alias)) table[type] = alias as Alias
  }
  return { table }
}

export function family(model: string): Family | undefined {
  const m = model.toLowerCase()
  return FAMILIES.find((f) => m.includes(f))
}

export function decide(e: SpawnFacts, config: Config, env: Env): Decision {
  if (config === null) return { pass: 'off' }
  if (modelLever(env)) return { pass: 'env subagent model' }
  if (isFork(e)) return { pass: 'fork' }
  if (e.resume) return { pass: 'resume' }
  if (e.isTeammate) return { pass: 'teammate' }
  if (e.workflow) return { pass: 'workflow' }
  if (e.model !== undefined && e.model !== 'inherit') return { pass: 'named model' }
  if (e.provider.plugin !== 'engine') return { pass: 'not engine' }
  if (!INHERIT_BUILTINS.includes(e.subagentType)) return { pass: 'pinned built-in' }
  const row = config.table[e.subagentType]
  if (row === undefined) return { pass: 'not in table' }
  const redirect = { haiku: env.defaultHaiku, sonnet: env.defaultSonnet, opus: env.defaultOpus }[row]
  if ((redirect ?? '') !== '') return { pass: 'alias redirected' }
  const parent = family(e.parentModel)
  if (parent === undefined) return { pass: 'unknown parent family' }
  if (RANK[row] >= RANK[parent]) return { pass: 'not cheaper' }
  return { model: row }
}

/** The session's start directory is not the repository root; git's top level is, worktrees included. */
export function resolveRoot(start: string, exitCode: number, stdout: string): string {
  const top = stdout.trim()
  return exitCode === 0 && top !== '' ? top : start
}

/** The session root's own profile wins (a `.claude/` below the git top level); else git's top level; git missing → the session root. */
export async function findRoot(
  start: string,
  io: { exists(path: string): Promise<boolean>; git(): Promise<{ exitCode: number; stdout: string }> },
): Promise<string> {
  if (await io.exists(`${start}/.claude/project-profile.json`)) return start
  let r: { exitCode: number; stdout: string }
  try {
    r = await io.git()
  } catch {
    return start
  }
  return resolveRoot(start, r.exitCode, r.stdout)
}

// Policy mode: workflow.subagent_policy names one model and effort for every unpinned spawn.

export type Effort = 'low' | 'medium' | 'high' | 'xhigh' | 'max'
export type Policy = { model: string; effort: Effort }
export type PolicyDecision =
  | { pass: string }
  | { override: string }
  | { kept: string; under: string }
  | { model?: string; effort?: Effort }
export type PolicyFacts = SpawnFacts & Pick<AgentSpawnInput, 'description'>

// The type a workflow agent() without an agentType runs; verified in engine 2.1.332; re-verify on
// an engine update. Kept out of INHERIT_BUILTINS, which also drives the legacy table.
export const WORKFLOW_DEFAULT_TYPE = 'workflow-subagent'
export const STEP_WAIT_MS = 2000
const OVERRIDE_MARKER = '[operator-override]'
const POLICY_DEFAULT: Policy = { model: 'opus', effort: 'medium' }
const EFFORTS: readonly string[] = ['low', 'medium', 'high', 'xhigh', 'max']
const MODEL_ID = /^[A-Za-z0-9][A-Za-z0-9._\[\]-]{0,63}$/
const LINE_PREFIX = 'subagent policy (workflow.subagent_policy)'
const BOUND = 200

/** `null` means off; `{ invalid }` names the first Claude field whose value is not allowed. */
export function parsePolicy(text: string): Policy | { invalid: string } | null {
  const block = enabledBlock(text, 'subagent_policy')
  if (block === null) return null
  if (!('claude' in block)) return { ...POLICY_DEFAULT }
  const half = block.claude
  if (!isObject(half)) return { invalid: 'claude' }
  const model = 'model' in half ? half.model : POLICY_DEFAULT.model
  if (typeof model !== 'string' || !MODEL_ID.test(model)) return { invalid: 'model' }
  const effort = 'effort' in half ? half.effort : POLICY_DEFAULT.effort
  if (typeof effort !== 'string' || !EFFORTS.includes(effort)) return { invalid: 'effort' }
  return { model, effort: effort as Effort }
}

const sessionOff = (env: Env) => (env.policyOff ?? '').trim().toLowerCase() === 'off'
const marked = (e: PolicyFacts) => !e.workflow && e.description.startsWith(OVERRIDE_MARKER)
const effortLever = (env: Env) => (env.subagentEffort ?? '').trim() !== '' || (env.effortLevel ?? '').trim() !== ''

/** Not an engine built-in, or a built-in that resolves its own model; a workflow default agent is not pinned. */
export function pinned(e: PolicyFacts): boolean {
  if (e.provider.plugin !== 'engine') return true
  if (e.subagentType === WORKFLOW_DEFAULT_TYPE && e.workflow) return false
  return !INHERIT_BUILTINS.includes(e.subagentType)
}

/** The pass reason a fresh spawn and a resume share ahead of the resume rule; `undefined` when none applies. */
function exempt(e: PolicyFacts, env: Env): string | undefined {
  if (sessionOff(env)) return 'session override'
  if (isFork(e)) return 'fork'
  if (e.isTeammate) return 'teammate'
  return undefined
}

/** Whether a spawn (fresh or resumed) may get a policy effort entry; a kept cheaper pick is ruled out by its caller. */
export function eligible(e: PolicyFacts, env: Env): boolean {
  return exempt(e, env) === undefined && !pinned(e) && !marked(e) && !effortLever(env)
}

/** A bare alias (one `[1m]` allowed) that `ANTHROPIC_DEFAULT_<ALIAS>_MODEL` points elsewhere; a provider id never is. */
function redirected(model: string, env: Env): boolean {
  const alias = model.trim().toLowerCase().replace(/\[1m\]$/, '')
  const targets: Record<string, string | undefined> = {
    haiku: env.defaultHaiku, sonnet: env.defaultSonnet, opus: env.defaultOpus, fable: env.defaultFable,
  }
  return (targets[alias] ?? '') !== ''
}

/** The call names a model whose family ranks below the policy model's, with no lever or redirect in force. */
export function cheaperPick(e: PolicyFacts, policy: Policy, env: Env): boolean {
  if (e.model === undefined || e.model === 'inherit') return false
  if (modelLever(env) || redirected(e.model, env) || redirected(policy.model, env)) return false
  const named = family(e.model)
  const governing = family(policy.model)
  return named !== undefined && governing !== undefined && RANK[named] < RANK[governing]
}

/** A resume passes here; its effort entry is decided by `eligible` and the kept set in `onSpawn`. */
export function decidePolicy(e: PolicyFacts, policy: Policy, env: Env): PolicyDecision {
  const why = exempt(e, env)
  if (why !== undefined) return { pass: why }
  if (e.resume) return { pass: 'resume' }
  if (pinned(e)) return { pass: 'pinned' }
  if (marked(e)) return { override: e.description.slice(OVERRIDE_MARKER.length).trim() }
  if (cheaperPick(e, policy, env)) return { kept: e.model as string, under: policy.model }
  const applied: { model?: string; effort?: Effort } = {}
  if (!modelLever(env)) applied.model = policy.model
  if (!effortLever(env)) applied.effort = policy.effort
  return applied
}

/** The policy effort for a governed subagent's step; `undefined` leaves the step as it is. */
export function stepEffort(step: TurnStepInput, efforts: ReadonlyMap<string, Effort>): Effort | undefined {
  if (step.agentId === undefined || step.effort === undefined) return undefined
  return efforts.get(step.agentId)
}

export function renderLine(toolUseId: string, lines: ReadonlyMap<string, string>): string | undefined {
  return lines.get(toolUseId)
}

type Pending = { promise: Promise<void> }
const TIMEOUT = Symbol('timeout')

function deferred(): Pending & { resolve(): void } {
  let resolve = () => {}
  const promise = new Promise<void>((r) => {
    resolve = r
  })
  return { promise, resolve }
}

export type StepDeps = {
  efforts: Map<string, Effort>
  pending: Set<Pending>
  seen: Set<string>
  sleep(ms: number): Promise<void>
}

export type Deps = StepDeps & {
  root(): Promise<string>
  read(path: string): Promise<string>
  env(): Promise<Env>
  sessionId(): Promise<string>
  trace(argv: readonly string[], cwd: string): Promise<unknown>
  notice(toolUseId: string, text: string): void
  spawns: Map<string, number>
  kept: Set<string>
}

function bound<K>(c: { size: number; keys(): Iterable<K>; delete(k: K): boolean }): void {
  for (const k of c.keys()) {
    if (c.size <= BOUND) return
    c.delete(k)
  }
}

/**
 * A child's first step can arrive before its spawn's `next` resolves; wait, bounded, until this
 * agent's own entry appears, every pending spawn has settled, or the one deadline passes.
 */
export async function resolveStepEffort(step: TurnStepInput, deps: StepDeps): Promise<Effort | undefined> {
  const id = step.agentId
  if (id === undefined || step.effort === undefined) return undefined
  if (!deps.efforts.has(id) && deps.pending.size > 0 && !deps.seen.has(id)) {
    const deadline = deps.sleep(STEP_WAIT_MS).then(() => TIMEOUT, () => TIMEOUT)
    while (!deps.efforts.has(id) && deps.pending.size > 0) {
      if ((await Promise.race([deadline, ...[...deps.pending].map((p) => p.promise)])) === TIMEOUT) break
    }
    if (!deps.efforts.has(id)) {
      deps.seen.add(id)
      bound(deps.seen)
    }
  }
  return stepEffort(step, deps.efforts)
}

export async function* stepHook<C, R>(
  deps: StepDeps,
  e: TurnStepInput,
  next: (e: TurnStepInput) => AsyncGenerator<C, R>,
): AsyncGenerator<C, R> {
  let effort: Effort | undefined
  try {
    effort = await resolveStepEffort(e, deps)
  } catch {
    effort = undefined
  }
  return yield* next(effort === undefined ? e : { ...e, effort })
}

type Started = Extract<AgentSpawnResult, { model: string }> & { agentId: string }
const applied = (r: AgentSpawnResult): r is Started => r.deny === undefined && r.agentId !== undefined

function writeTrace(deps: Deps, root: string, e: AgentSpawnInput, model: string): void {
  void (async () => {
    const sid = await deps.sessionId()
    await deps.trace(
      [
        'bash', `${root}/.claude/lib/costs/runtime-mark.sh`, 'subagent',
        '--session', sid, '--agent-type', e.subagentType,
        '--parent-model', e.parentModel, '--model', model,
      ],
      root,
    )
  })().catch(() => undefined)
}

function notify(deps: Deps, toolUseId: string, text: () => string): void {
  if (toolUseId === '') return
  try {
    deps.notice(toolUseId, text())
  } catch {
    // The line is display only; it never fails a spawn.
  }
}

function policyLine(deps: Deps, toolUseId: string, body: string): string {
  const n = (deps.spawns.get(toolUseId) ?? 0) + 1
  deps.spawns.set(toolUseId, n)
  bound(deps.spawns)
  return `${LINE_PREFIX}: ${body}${n > 1 ? ` (${n} spawns)` : ''}`
}

async function legacySpawn(
  deps: Deps,
  e: AgentSpawnInput,
  next: (e: AgentSpawnInput) => Promise<AgentSpawnResult>,
  decision: Decision,
  root: string,
): Promise<AgentSpawnResult> {
  if ('pass' in decision) return next(e)
  const result = await next({ ...e, model: decision.model })
  if (applied(result)) writeTrace(deps, root, e, result.model)
  return result
}

/** A resume keeps its model; `effort` is set only when the resumed agent is still governed. */
async function resumeSpawn(
  deps: Deps,
  e: AgentSpawnInput,
  next: (e: AgentSpawnInput) => Promise<AgentSpawnResult>,
  agentId: string,
  effort: Effort | undefined,
): Promise<AgentSpawnResult> {
  if (effort === undefined) return next(e)
  const level: Effort = effort
  deps.efforts.set(agentId, level)
  const result = await next(e)
  if (applied(result)) notify(deps, e.tool_use_id, () => policyLine(deps, e.tool_use_id, `resume/${level}`))
  return result
}

async function policySpawn(
  deps: Deps,
  e: AgentSpawnInput,
  next: (e: AgentSpawnInput) => Promise<AgentSpawnResult>,
  d: PolicyDecision,
  root: string,
): Promise<AgentSpawnResult> {
  if ('pass' in d) return next(e)
  if ('override' in d) {
    const result = await next({ ...e, description: d.override })
    if (applied(result)) notify(deps, e.tool_use_id, () => 'subagent policy: operator override')
    return result
  }
  if ('kept' in d) {
    const result = await next(e)
    if (applied(result)) {
      deps.kept.add(result.agentId)
      bound(deps.kept)
      notify(deps, e.tool_use_id, () => policyLine(deps, e.tool_use_id, `${d.kept} kept (cheaper than ${d.under})`))
    }
    return result
  }
  const wait = d.effort === undefined ? undefined : deferred()
  if (wait !== undefined) deps.pending.add(wait)
  try {
    const result = await next(d.model === undefined ? e : { ...e, model: d.model })
    if (applied(result)) {
      if (d.effort !== undefined) deps.efforts.set(result.agentId, d.effort)
      notify(deps, e.tool_use_id, () => policyLine(deps, e.tool_use_id, `${d.model ?? 'env'}/${d.effort ?? 'env'}`))
      // An inherited call ran on the parent's model: traced only when the dispatched one differs.
      const inherited = e.model === undefined || e.model === 'inherit'
      const changed = inherited ? result.model !== e.parentModel : d.model !== e.model
      if (d.model !== undefined && changed) writeTrace(deps, root, e, result.model)
    }
    return result
  } finally {
    // Removed before it resolves, so a woken waiter never races a settled entry again.
    if (wait !== undefined) {
      deps.pending.delete(wait)
      wait.resolve()
    }
  }
}

export async function onSpawn(
  deps: Deps,
  e: AgentSpawnInput,
  next: (e: AgentSpawnInput) => Promise<AgentSpawnResult>,
): Promise<AgentSpawnResult> {
  // A resume's entry is decided afresh, so a stale one never survives a changed profile.
  if (e.resume) deps.efforts.delete(e.resume.agentId)
  // Any error before the dispatch passes the spawn untouched: exactly one `next`.
  let root = ''
  let legacy: Decision = { pass: 'error' }
  let invalid: string | undefined
  let plan: { resume: string; effort: Effort | undefined } | { decision: PolicyDecision } | undefined
  try {
    root = await deps.root()
    const text = await deps.read(`${root}/.claude/project-profile.json`)
    const env = await deps.env()
    const parsed = parsePolicy(text)
    if (parsed === null || 'invalid' in parsed) {
      invalid = parsed === null ? undefined : parsed.invalid
      legacy = decide(e, parseConfig(text), env)
    } else if (e.resume) {
      plan = { resume: e.resume.agentId, effort: eligible(e, env) && !deps.kept.has(e.resume.agentId) ? parsed.effort : undefined }
    } else {
      plan = { decision: decidePolicy(e, parsed, env) }
    }
  } catch {
    legacy = { pass: 'error' }
  }
  if (plan !== undefined) {
    return 'resume' in plan
      ? resumeSpawn(deps, e, next, plan.resume, plan.effort)
      : policySpawn(deps, e, next, plan.decision, root)
  }
  const result = await legacySpawn(deps, e, next, legacy, root)
  if (invalid !== undefined) notify(deps, e.tool_use_id, () => `subagent policy: invalid ${invalid} — off`)
  return result
}

const EFFORTS_BY_AGENT = new Map<string, Effort>()
const PENDING = new Set<Pending>()
const SEEN_UNGOVERNED = new Set<string>()
const KEPT = new Set<string>()
const SPAWNS = new Map<string, number>()
const LINES = new Map<string, string>()

export const register: Register = (on) => {
  on('agent.spawn', ($, e, next) =>
    onSpawn(
      {
        root: async () => {
          const start = await $.session.root()
          return findRoot(start, {
            exists: (p) => $.fs.exists(p),
            git: () => $.process.run(['git', 'rev-parse', '--show-toplevel'], { cwd: start }),
          })
        },
        read: (p) => $.fs.read(p),
        env: async () => {
          const [
            subagentModel, subagentModelForce, defaultHaiku, defaultSonnet, defaultOpus, defaultFable,
            subagentEffort, effortLevel, policyOff,
          ] = await Promise.all([
            $.env.get('CLAUDE_CODE_SUBAGENT_MODEL'),
            $.env.get('CLAUDE_CODE_SUBAGENT_MODEL_FORCE'),
            $.env.get('ANTHROPIC_DEFAULT_HAIKU_MODEL'),
            $.env.get('ANTHROPIC_DEFAULT_SONNET_MODEL'),
            $.env.get('ANTHROPIC_DEFAULT_OPUS_MODEL'),
            $.env.get('ANTHROPIC_DEFAULT_FABLE_MODEL'),
            $.env.get('CLAUDE_CODE_SUBAGENT_EFFORT'),
            $.env.get('CLAUDE_CODE_EFFORT_LEVEL'),
            $.env.get('SUBAGENT_POLICY'),
          ])
          return {
            subagentModel, subagentModelForce, defaultHaiku, defaultSonnet, defaultOpus, defaultFable,
            subagentEffort, effortLevel, policyOff,
          }
        },
        sessionId: () => $.session.id(),
        trace: (argv, cwd) => $.process.run(argv, { cwd }),
        efforts: EFFORTS_BY_AGENT,
        // $.ui.notice shows only under an open permission dialog; the line is drawn under the row.
        notice: (toolUseId, text) => {
          LINES.set(toolUseId, text)
          bound(LINES)
          $.ui.invalidate('ui.render')
        },
        pending: PENDING,
        seen: SEEN_UNGOVERNED,
        spawns: SPAWNS,
        kept: KEPT,
        sleep: (ms) => $.clock.sleep(ms),
      },
      e,
      next,
    ),
  )
    // Replay-safe: after a dispatch `next(e)` returns that result; before it, it runs once.
    .catch((_$, e, next) => next(e))

  // The engine accepts only a literal async generator here, not a function returning one.
  on('turn.step', async function* ($, e, next) {
    const deps = { efforts: EFFORTS_BY_AGENT, pending: PENDING, seen: SEEN_UNGOVERNED, sleep: (ms: number) => $.clock.sleep(ms) }
    return yield* stepHook(deps, e, next)
  })
    // On a streaming event the catch handler is a generator too: exactly one delegation.
    .catch(async function* (_$, e, next) {
      return yield* next(e)
    })

  on('ui.render', { component: 'ToolUse' }, async (_$, e, next) => {
    const row = await next(e)
    const line = renderLine(e.requestId, LINES)
    if (line === undefined) return row
    return { type: 'Box', props: { flexDirection: 'column' }, children: [row, { type: 'Text', children: [line] }] }
  })
    .catch((_$, e, next) => next(e))
}
