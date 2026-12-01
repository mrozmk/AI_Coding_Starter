"""Which control mechanisms the gates rely on are not in order — per project and machine; core.

Usage: python3 -B checks_verification.py <verb> …   (run by checks-verification.sh)
  state [--all] [--format line|rows|json]   static: never starts an app, never touches the network
  prove runtime-env [--wait <s>]            one proof through an environment pool slot
  fill --set <key>=<value> …                writes only empty env_pool keys of .claude/qa-env.json
  traps [--env local|slot|deployed]         the Verification traps of CLAUDE.md → Validation
Exit: 0 ok (state and traps always) · 1 blocked (prove) · 2 usage · 3 not configured · 4 refused
(team role session, bound to another main, busy). Reference: .agents/reference/checks-verification.md
"""
import argparse
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
sys.dont_write_bytecode = True  # a local import below; no __pycache__/ under .claude/lib
sys.path.insert(0, os.path.join(HERE, 'env-pool'))
import env_pool  # noqa: E402

FILL_KEYS = ('start', 'stop', 'url', 'ready_path', 'proof_path', 'proof_expect', 'contract_files')
TRAP_LIMIT = 10
VIA = 'checks-verification'


def say(msg):
    print(f'checks-verification: {msg}', file=sys.stderr)


def toplevel():
    top = env_pool.git('.', 'rev-parse', '--show-toplevel')
    return os.path.realpath(top) if top else ''


def resolve_main(top):
    """HARNESS_MAIN → the main the pool of this project is bound to → this checkout."""
    env = os.environ.get('HARNESS_MAIN') or ''
    if env and os.path.isdir(env):
        return os.path.realpath(env)
    try:
        with open(os.path.join(env_pool.Pool(top, top).root, 'pool.json'), encoding='utf-8') as f:
            bound = json.load(f).get('main')
        if isinstance(bound, str) and os.path.isdir(bound):
            return os.path.realpath(bound)
    except Exception:  # noqa: BLE001 — no binding yet is the common case
        pass
    return top


def read_json(path):
    """→ (object or None, error text or ''); a missing file is (None, '')."""
    try:
        return env_pool.load_json(path), ''
    except env_pool.Refuse as e:
        return None, str(e)


def validation_body(top):
    try:
        with open(os.path.join(top, 'CLAUDE.md'), encoding='utf-8') as f:
            lines = f.read().splitlines()
    except OSError:
        return []
    out, inside = [], False
    for line in lines:
        if line.startswith('## '):
            if inside:
                break
            inside = line.strip() == '## Validation'
            continue
        if inside:
            out.append(line)
    return out


def read_proof(pool):
    d, _ = read_json(os.path.join(pool.root, env_pool.PROOF))
    return d if isinstance(d, dict) else {}


def newest_entry(proof):
    """The newer of last_ok / last_failed → (kind, entry) or (None, None)."""
    best = (None, None)
    for kind in ('last_ok', 'last_failed'):
        e = proof.get(kind)
        if not isinstance(e, dict):
            continue
        k = (str(e.get('at') or ''), e.get('seq') if isinstance(e.get('seq'), int) else 0)
        if best[0] is None or k > best[0]:
            best = (k, (kind, e))
    return best[1] or (None, None)


class Ctx:
    def __init__(self, top):
        self.top = top
        self.main = resolve_main(top)
        self.validation = validation_body(top)
        self.qa, _ = read_json(os.path.join(top, '.claude', 'qa-env.json'))
        if not isinstance(self.qa, dict):
            self.qa = {}

    def runtime_paragraph(self):
        return any(x.startswith('**Runtime smoke') for x in self.validation)

    def contract_start(self):
        try:
            return env_pool.text(env_pool.contract(self.main), 'start')
        except Exception:  # noqa: BLE001
            return ''


# ---- the registry --------------------------------------------------------------------------------
def runtime_applies(ctx):
    return ctx.runtime_paragraph() or bool(ctx.contract_start())


def runtime_eval(ctx):
    if not os.path.isfile(os.path.join(ctx.main, '.claude', 'qa-env.json')):
        return False, 'not configured'
    try:
        ep = env_pool.contract(ctx.main)
    except env_pool.Refuse:
        return False, 'not configured — qa-env.json unreadable'
    try:
        env_pool.admission(ctx.main)
    except env_pool.Skip as e:
        return False, 'not configured' if not env_pool.text(ep, 'start') else f'not configured — {e}'
    except env_pool.Refuse as e:
        return False, f'not configured — {e}'
    kind, e = newest_entry(read_proof(env_pool.Pool(ctx.main, ctx.top)))
    if kind is None:
        return False, 'configured, unproven'
    if e.get('contract') != env_pool.contract_digest(ctx.main):
        return False, 'stale'
    stamp = f"{str(e.get('at') or '')[:10]} @{str(e.get('sha') or '')[:7]}"
    if kind == 'last_failed':
        return False, f"blocked: {e.get('step') or 'start'} {stamp}"
    return True, f'proven {stamp}'


PLACEHOLDER = re.compile(r'(?<!\$)\{[A-Za-z][^{}]*\}')  # not a shell ${VAR}


def validation_eval(ctx):
    block, inside = [], False
    for line in ctx.validation:
        if line.lstrip().startswith('```'):
            if inside:
                break
            inside = True
            continue
        if inside:
            block.append(line)
    if not inside:
        return False, 'not configured — no command block in CLAUDE.md → Validation'
    if not any(x.strip() for x in block):
        return False, 'not configured — the Validation command block is empty'
    if any(PLACEHOLDER.search(x) for x in block):
        return False, 'not configured — the Validation command block is the template placeholder'
    return True, 'in order'


def cross_model_eval(ctx):
    if not shutil.which('codex'):
        return False, 'not configured — codex not on PATH'
    path = os.path.join(ctx.top, '.claude', 'codex-profile')
    try:
        with open(path, encoding='utf-8') as f:
            lines = f.read().splitlines()
    except OSError:
        return False, 'not configured — .claude/codex-profile missing'
    want = next((x for x in lines if x.strip() and not x.startswith('#')), '')
    if not want:
        return True, 'in order'
    if not os.path.isdir(os.path.expanduser(want)):
        return False, f'not configured — declared Codex profile {want} does not exist'
    return True, 'in order'


def playwright_ok(top):
    real_top = os.path.realpath(top)
    for p in ('playwright', '@playwright/test'):
        d = os.path.join(top, 'node_modules', p)
        m, _ = read_json(os.path.join(d, 'package.json'))
        if not isinstance(m, dict) or m.get('name') != p:
            continue
        if not os.path.realpath(d).startswith(real_top + os.sep):
            continue
        nums = [int(x) if x.isdigit() else 0 for x in str(m.get('version') or '').split('.')[:2]] + [0, 0]
        if nums[0] > 1 or (nums[0] == 1 and nums[1] >= 49):
            return True
    return False


def browser_mcp(ctx):
    name = ctx.qa.get('mcp_config_file') or '.mcp.json'
    pat = ctx.qa.get('browser_mcp_process_pattern') or '@playwright/mcp'
    try:
        with open(os.path.join(ctx.top, name), encoding='utf-8') as f:
            return pat in f.read(), name
    except (OSError, TypeError):
        return False, name


def design_configured(ctx):
    ready = os.path.join(ctx.top, '.agents', 'specs', 'design', 'Ready')
    try:
        if any(os.path.isfile(os.path.join(ready, x)) for x in os.listdir(ready)):
            return True
    except OSError:
        pass
    m, _ = read_json(os.path.join(ctx.top, '.mcp.json'))
    servers = m.get('mcpServers') if isinstance(m, dict) else None
    return isinstance(servers, dict) and any('figma' in str(k).lower() for k in servers)


def browser_applies(ctx):
    design = design_configured(ctx)
    app_verifier = os.path.isfile(os.path.join(ctx.top, '.claude', 'agents', 'qa-runtime-app.md'))
    if app_verifier and not design:
        return False
    return runtime_applies(ctx) or design


def browser_eval(ctx):
    driver = ctx.qa.get('browser_driver') or 'script'
    mcp, name = browser_mcp(ctx)
    if driver in ('mcp', 'subagent'):
        return (True, 'in order') if mcp else (False, f'not configured — no browser MCP declared in {name}')
    if playwright_ok(ctx.top) or mcp:
        return True, 'in order'
    return False, f'not configured — Playwright ≥ 1.49 does not resolve from the project and no browser MCP is declared in {name}'


def regression_eval(ctx):
    ok = os.path.isfile(os.path.join(ctx.top, '.claude', 'regression.json'))
    return ok, 'configured' if ok else 'not configured'


def design_eval(ctx):
    ok = design_configured(ctx)
    return ok, 'configured' if ok else 'not configured'


def always(_ctx):
    return True


REGISTRY = [
    {'id': 'runtime-env', 'label': 'runtime environment', 'kind': 'live',
     'applies': runtime_applies, 'evaluate': runtime_eval},
    {'id': 'validation-gates', 'label': 'validation gates', 'kind': 'static',
     'applies': always, 'evaluate': validation_eval},
    {'id': 'cross-model', 'label': 'cross-model reviewer', 'kind': 'present',
     'applies': always, 'evaluate': cross_model_eval},
    {'id': 'browser-driver', 'label': 'browser driver', 'kind': 'present',
     'applies': browser_applies, 'evaluate': browser_eval},
    {'id': 'regression', 'label': 'regression setup', 'kind': 'static, info',
     'applies': always, 'evaluate': regression_eval},
    {'id': 'design-reference', 'label': 'design reference', 'kind': 'static, info',
     'applies': always, 'evaluate': design_eval},
]


def evaluate_all(ctx):
    out = []
    for c in REGISTRY:
        try:
            applies = bool(c['applies'](ctx))
            in_order, st = c['evaluate'](ctx) if applies else (True, 'not applicable')
        except Exception as e:  # noqa: BLE001 — one broken check never hides the others
            applies, in_order, st = True, False, f'unknown — {type(e).__name__}'
        out.append({'id': c['id'], 'label': c['label'], 'kind': c['kind'], 'applies': applies,
                    'in_order': in_order, 'state': st})
    return out


def cmd_state(args):
    top = toplevel()
    if not top:
        return 0
    checks = evaluate_all(Ctx(top))
    if args.format == 'json':
        print(json.dumps({'schema': 1, 'checks': checks}))
        return 0
    shown = checks if args.all else [c for c in checks
                                       if c['applies'] and not c['in_order'] and 'info' not in c['kind']]
    for c in shown:
        if args.format == 'rows':
            print(f"CHECKS_STATE\t{c['id']}\t{c['label']}\t{c['state']}")
        else:
            print(f"{c['label']}: {c['state']}")
    return 0


# ---- prove / fill: main checkout only ------------------------------------------------------------
def refusal(top):
    if os.path.exists(os.path.join(top, '.agents', 'team', 'session.json')):
        return 'refused in a team role session — run it from the main checkout'
    main = resolve_main(top)
    if main != top:
        return f'refused — the environment pool of this project is bound to {main}; run it from there'
    return ''


def pool_cmd(top, *verb):
    """The pool of `top` — prove runs only in the main checkout the pool is bound to (refusal)."""
    r = subprocess.run(['bash', os.path.join(top, '.claude', 'lib', 'env-pool', 'env-pool.sh'), *verb],
                       cwd=top, env=dict(os.environ, HARNESS_MAIN=top), stdin=subprocess.DEVNULL,
                       capture_output=True, text=True, check=False)
    return r.returncode, r.stdout, r.stderr


def last_line(text):
    lines = [x.strip() for x in text.splitlines() if x.strip()]
    return lines[-1] if lines else ''


def check_route(url, path, expect):
    """→ '' when <url><path> answers 2xx without a redirect (and holds <expect>), else the reason."""
    try:
        target = env_pool.ready_target(url, path)
        with env_pool.OPENER.open(target, timeout=10) as r:
            if not 200 <= r.status < 300:
                return f'{target} answered {r.status}'
            if expect and expect not in r.read().decode(errors='replace'):
                return f'{target} does not contain the expected text'
            return ''
    except Exception as e:  # noqa: BLE001 — a redirect, a refusal, a timeout: no proof
        return f'{path} did not answer 2xx: {e}'


def stop_failure(top, slot, url, rrc, rerr):
    """'' when the release stopped the slot for good, else why not."""
    if rrc != 0:
        return last_line(rerr) or f'release exited {rrc}'
    _, sout, _ = pool_cmd(top, 'status', '--json')
    try:
        rec = (json.loads(sout).get('records') or {}).get(slot)
    except ValueError:
        rec = None
    if isinstance(rec, dict) and rec.get('what') == VIA:
        return f"slot {slot} is still {rec.get('state')}"
    if env_pool.answers(url):
        return f'{url} still answers'
    return ''


def cmd_prove(args):
    top = toplevel()
    if not top:
        say('not a git work tree')
        return 2
    why = refusal(top)
    if why:
        say(why)
        return 4
    try:
        cfg = env_pool.admission(top)
    except (env_pool.Skip, env_pool.Refuse) as e:
        print(f'not configured — {e}')
        return 3
    ep = env_pool.contract(top)
    pool = env_pool.Pool(top, top)
    t0 = env_pool.utc_now()
    rc, out, err = pool_cmd(top, 'reserve', '--wait', str(args.wait), '--what', VIA,
                            '--holder-pid', str(os.getpid()))
    if rc == 3:
        print(f'not configured — {last_line(out).replace("SKIPPED — ", "")}')
        return 3
    if rc == 4:
        print(f'busy — no slot free within {args.wait}s, retry later')
        return 4
    if rc != 0:
        e = read_proof(pool).get('last_failed')
        if not (isinstance(e, dict) and str(e.get('at') or '') >= t0):
            reason = last_line(err) or f'reserve exited {rc}'
            e = env_pool.record_proof(pool, 'last_failed', lambda: env_pool.proof_entry(
                pool, cfg['start'], cfg['ready_path'], VIA, step='start', reason=reason)) \
                or {'step': 'start', 'reason': reason}
        print(f"blocked: {e.get('step')} — {e.get('reason')}")
        return 1
    m = re.search(r'slot=(\d+) url=(\S+) token=(\S+)', out)
    if not m:
        say(f'unexpected reserve output: {last_line(out)}')
        return 1
    slot, url, token = m.groups()
    proof_path = env_pool.text(ep, 'proof_path')
    path = proof_path or cfg['ready_path']
    expect = ep.get('proof_expect') if isinstance(ep.get('proof_expect'), str) else ''
    reason = ''
    try:
        reason = check_route(url, path, expect)
        if not reason and pool_cmd(top, 'held', token)[0] != 0:
            reason = 'the slot was not held through the check'
    finally:
        rrc, _, rerr = pool_cmd(top, 'release', token)
    step = 'check' if reason else ''
    if not step:
        reason = stop_failure(top, slot, url, rrc, rerr)
        step = 'stop' if reason else ''
    if step:
        env_pool.record_proof(pool, 'last_failed', lambda: env_pool.proof_entry(
            pool, cfg['start'], path, VIA, step=step, reason=reason))
        print(f'blocked: {step} — {reason}')
        return 1
    e = env_pool.record_proof(pool, 'last_ok', lambda: env_pool.proof_entry(pool, cfg['start'], path, VIA))
    if e is None:
        say('the proof passed but proof.json could not be written — see the pool log')
        return 1
    note = '' if proof_path else ' — no proof_path: the readiness route was the proof'
    print(f"proven {e['at'][:10]} @{e['sha'][:7]} — {path} ({e['mode']}){note}")
    return 0


def empty(v):
    return v is None or v == '' or v == []


def cmd_fill(args):
    top = toplevel()
    if not top:
        say('not a git work tree')
        return 2
    pairs = []
    for s in args.set or []:
        k, sep, v = s.partition('=')
        if not sep or k not in FILL_KEYS:
            say(f'--set takes <key>=<value> with a key from {", ".join(FILL_KEYS)}, not {s!r}')
            return 2
        if k == 'contract_files':
            try:
                v = json.loads(v)
            except ValueError:
                v = None
            if not (isinstance(v, list) and all(isinstance(x, str) for x in v)):
                say('contract_files must be a JSON array of strings')
                return 2
        if k in ('ready_path', 'proof_path') and not env_pool.ready_path_ok(v):
            say(f'{k} must be a route the check needs, not {v!r}')
            return 2
        pairs.append((k, v))
    if not pairs:
        say('nothing to fill — pass --set <key>=<value>')
        return 2
    why = refusal(top)
    if why:
        say(why)
        return 4
    path = os.path.join(top, '.claude', 'qa-env.json')
    obj, err = read_json(path)
    if err or (obj is not None and not isinstance(obj, dict)):
        say('.claude/qa-env.json is not one JSON object — nothing written')
        return 2
    obj = {} if obj is None else obj
    ep = obj.setdefault('env_pool', {})
    if not isinstance(ep, dict):
        say('env_pool in .claude/qa-env.json is not an object — nothing written')
        return 2
    changed = []
    for k, v in pairs:
        if empty(ep.get(k)):
            ep[k] = v
            changed.append(k)
        else:
            print(f'kept {k} (already set)')
    if not changed:
        return 0
    os.makedirs(os.path.dirname(path), exist_ok=True)
    fd, tmp = tempfile.mkstemp(dir=os.path.dirname(path), prefix='.qa-env.')
    with os.fdopen(fd, 'w', encoding='utf-8') as f:
        f.write(json.dumps(obj, indent=2, ensure_ascii=False) + '\n')
    os.chmod(tmp, 0o644)
    os.replace(tmp, path)
    for k in changed:
        print(f'set {k}')
    return 0


# ---- traps ---------------------------------------------------------------------------------------
SKIP_ON = re.compile(r'\s*\(skip on `([^`]+)`\)\s*$')


def serve_command(ctx, env):
    if env == 'local':
        v = ctx.qa.get('local_serve_command')
        return v if isinstance(v, str) else ''
    if env == 'slot':
        return ctx.contract_start()
    return ''


def cmd_traps(args):
    top = toplevel()
    if not top:
        return 0
    ctx = Ctx(top)
    bullets, found = [], False
    for line in ctx.validation:
        if not found:
            found = line.startswith('**Verification traps')
            continue
        if not line.startswith('- '):
            break
        if not re.search(r'\{.*\}', line):
            bullets.append(line[2:].strip())
    serve = serve_command(ctx, args.env)
    for n, b in enumerate(bullets[:TRAP_LIMIT], 1):
        trap, sep, todo = b.partition(' — ')
        if not sep:
            print(f'trap {n}: MALFORMED — no " — "')
            continue
        word = ''
        m = SKIP_ON.search(todo)
        if m:
            word, todo = m.group(1), todo[:m.start()].rstrip()
        print(f'trap: {trap} — {todo}')
        if word and serve and re.search(r'(?<![A-Za-z0-9_-])' + re.escape(word) + r'(?![A-Za-z0-9_-])', serve):
            print(f'SKIPPED — trap: {trap} — {todo}')
    if len(bullets) > TRAP_LIMIT:
        print(f'traps: {len(bullets) - TRAP_LIMIT} more ignored (limit {TRAP_LIMIT})')
    return 0


def main(argv):
    ap = argparse.ArgumentParser(prog='checks-verification.sh')
    sub = ap.add_subparsers(dest='verb')
    s = sub.add_parser('state')
    s.add_argument('--all', action='store_true')
    s.add_argument('--format', choices=('line', 'rows', 'json'), default='line')
    p = sub.add_parser('prove')
    p.add_argument('check', choices=('runtime-env',))
    p.add_argument('--wait', type=int, default=600)
    f = sub.add_parser('fill')
    f.add_argument('--set', action='append')
    t = sub.add_parser('traps')
    t.add_argument('--env', choices=('local', 'slot', 'deployed'), default='local')
    quiet = bool(argv) and argv[0] in ('state', 'traps')
    try:
        args = ap.parse_args(argv)
    except SystemExit:
        return 0 if quiet else 2
    if not args.verb:
        ap.print_usage(sys.stderr)
        return 2
    if args.verb in ('state', 'traps'):
        try:
            return {'state': cmd_state, 'traps': cmd_traps}[args.verb](args)
        except Exception:  # noqa: BLE001 — the static verbs exit 0 always
            return 0
    return {'prove': cmd_prove, 'fill': cmd_fill}[args.verb](args)


if __name__ == '__main__':
    sys.exit(main(sys.argv[1:]))
