"""Machine-wide pool of local test environments: one slot of a project's fixed pool per check; core.

Usage: python3 -I env_pool.py <verb> --main <dir> --clone <dir> [options]   (run by env-pool.sh)
  reserve [--what <label>] [--holder-pid <pid>] [--caller-ppid <pid>] [--wait <s>] [--no-wait]
          → "reserved slot=<n> url=<url> token=<t> waited=<s>", exit 0
  release <token>        stop the slot's environment and free it (only the current token's slot)
  held <token>           exit 0 iff that token still holds its slot within the time limit
  status [--json]        read-only: "environments: <busy>/<N>", one line per slot, the waiters
  sweep [--all]          take over dead, expired and abandoned slots, one line per slot 1..N (and
                         per leftover record); --all also stops every slot of an idle pool
                         (leftover processes after a crash or the last run)
  expire --slot <n> --token <t>   the slot's watchdog (spawned by reserve; never by hand)
  key <origin>           the pool key of an origin URL
Exit: 0 ok · 1 not held · 2 usage · 3 SKIPPED (stdout "SKIPPED — <reason>") · 4 not reserved (busy,
timeout, holder gone) · 5 failure (start or stop failed; a slot may be blocked) · 6 refused
contract · 130 cancelled. Contract and state: .agents/reference/local-env-pool.md.
Env: ENV_POOL_DIR, ENV_POOL_LOG, ENV_POOL_POLL, ENV_POOL_NOTICE; tests only: ENV_POOL_TEST_PAUSE,
ENV_POOL_TEST_HOLD_SECS.
"""
import argparse
import contextlib
import hashlib
import json
import os
import re
import secrets
import shlex
import signal
import socket
import subprocess
import sys
import time
import urllib.error
import urllib.parse
import urllib.request

HERE = os.path.dirname(os.path.abspath(__file__))
sys.dont_write_bytecode = True  # local import below; python3 -I without -B would leave __pycache__/
sys.path.insert(0, os.path.join(os.path.dirname(HERE), 'lockq'))
from lockq import (  # noqa: E402
    Cancelled, alive, control, hold_while, ignore_signals, live_tickets, pid_exists, proc, read_kv,
    shared, ticket_name, trap_signals, utc_now, write_kv)

HOST = socket.gethostname()
MAX_SLOTS = 9
TRANSIT = ('starting', 'stopping')
# The start gate: no project code runs before its identity is recorded under the lock; a parent
# that dies first closes the pipe, so the child reads EOF and exits without running anything.
GATE = ("import os,sys; b=os.read({fd},1); os.close({fd}); (b == b'1') or sys.exit(99); "
        "os.execv('/bin/sh', ['/bin/sh', '-c', sys.argv[1]])")


class Skip(Exception):
    pass


class Refuse(Exception):
    pass


class Fail(Exception):
    """Not reserved; `rc` is the exit code (5: a start failed)."""
    rc = 5


class HolderGone(Fail):
    """The holder is gone (exit 4, not a failed start)."""
    rc = 4


class Fenced(Exception):
    """The slot changed hands before a command could start."""


class Blocked(Exception):
    """A command group would not drain; the slot is blocked."""


def env_float(name, default):
    try:
        return float(os.environ.get(name) or default)
    except ValueError:
        return default


def pause(phase):
    """Test hook ENV_POOL_TEST_PAUSE=<phase>:<file>: hold here while <file> exists (30 s cap)."""
    ph, _, path = (os.environ.get('ENV_POOL_TEST_PAUSE') or '').partition(':')
    if ph == phase and path and os.path.exists(path):
        hold_while(path)


def sha(text):
    return hashlib.sha256(text.encode()).hexdigest()[:16]


# ---- configuration (always the bound main checkout's) -------------------------------------------
def load_json(path):
    try:
        with open(path, encoding='utf-8') as f:
            return json.load(f)
    except FileNotFoundError:
        return None
    except (OSError, ValueError) as e:
        raise Refuse(f'{path} is not readable JSON ({e})') from e


def dig(d, *keys):
    for k in keys:
        if not isinstance(d, dict):
            return None
        d = d.get(k)
    return d


def pool_slots(main):
    v = dig(load_json(os.path.join(main, '.claude', 'project-profile.json')) or {},
            'workflow', 'env_pool', 'slots')
    if v is None:
        return 1
    if isinstance(v, bool) or not isinstance(v, int) or not 0 <= v <= MAX_SLOTS:
        raise Refuse(f'workflow.env_pool.slots must be an integer 0–{MAX_SLOTS}, not {v!r}')
    return v


def contract(main):
    ep = dig(load_json(os.path.join(main, '.claude', 'qa-env.json')) or {}, 'env_pool')
    return ep if isinstance(ep, dict) else {}


def text(ep, key):
    v = ep.get(key)
    return v if isinstance(v, str) and v.strip() else ''


def number(ep, key, default, lo, hi, strict):
    v = ep.get(key)
    if v is None:
        return default
    if not isinstance(v, bool) and isinstance(v, int) and lo <= v <= hi:
        return v
    if strict:
        raise Refuse(f'{key} must be an integer {lo}–{hi}')
    return default


def ready_path_ok(rp):
    return (isinstance(rp, str) and rp.startswith('/') and not rp.startswith('//') and rp != '/'
            and not any(c in rp for c in '?#') and '..' not in rp
            and not any(c.isspace() or ord(c) < 32 for c in rp))


def admission(main):
    """The admission contract, validated completely → cfg; Skip (exit 3) or Refuse (exit 6)."""
    ep = contract(main)
    if not text(ep, 'start'):
        raise Skip('no environment contract in qa-env.json')
    if ep.get('needs_secret') is True:
        raise Skip('the environment needs a secret (not in v1)')
    if not text(ep, 'stop') or not text(ep, 'url'):
        raise Refuse('the contract needs start, stop and url')
    if not ready_path_ok(ep.get('ready_path')):
        raise Refuse('ready_path must be a route the check needs, not /')
    cfg = {'start': ep['start'], 'stop': ep['stop'], 'url': ep['url'], 'ready_path': ep['ready_path'],
           'ready_timeout': number(ep, 'ready_timeout_s', 120, 1, 3600, True),
           'stop_timeout': number(ep, 'stop_timeout_s', 60, 1, 3600, True),
           'hold': number(ep, 'max_hold_min', 30, 1, 1440, True) * 60}
    test_hold = os.environ.get('ENV_POOL_TEST_HOLD_SECS')
    if test_hold and test_hold.isdigit():
        cfg['hold'] = int(test_hold)
    n = pool_slots(main)
    if n == 0:
        raise Skip('environment pool is off (workflow.env_pool.slots = 0)')
    cfg['slots'] = n
    return cfg


DIGEST_KEYS = ('start', 'stop', 'url', 'ready_path', 'proof_path', 'proof_expect', 'contract_files',
               'ready_timeout_s', 'needs_secret')


def contract_digest(main):
    """sha256 of the contract fields plus every file they name inside main (a change → `stale`)."""
    ep = contract(main)
    canon = json.dumps({k: ep.get(k) for k in DIGEST_KEYS}, sort_keys=True, separators=(',', ':'))
    root = os.path.realpath(main)
    names = set(x for x in (ep.get('contract_files') or []) if isinstance(x, str)) \
        if isinstance(ep.get('contract_files'), list) else set()
    for key in ('start', 'stop', 'url'):
        try:
            toks = shlex.split(text(ep, key))
        except ValueError:
            toks = []
        for tok in toks:
            p = os.path.realpath(os.path.join(root, tok))
            if p.startswith(root + os.sep) and os.path.isfile(p):
                names.add(tok)
    parts = [canon]
    for rel in sorted(names):
        try:
            with open(os.path.join(root, rel), 'rb') as f:
                h = hashlib.sha256(f.read()).hexdigest()
        except OSError:
            h = 'missing'
        parts.append(f'{rel}\0{h}')
    return hashlib.sha256('\n'.join(parts).encode()).hexdigest()


def runtime(main):
    """What cleanup needs from the current contract: stop and its timeout (defaults when invalid)."""
    try:
        ep = contract(main)
    except Refuse:
        ep = {}
    try:
        n = pool_slots(main)
    except Refuse:
        n = 0
    return {'stop': text(ep, 'stop'), 'stop_timeout': number(ep, 'stop_timeout_s', 60, 1, 3600, False),
            'slots': n}


def check_url(out):
    lines = [x for x in out.strip().splitlines() if x.strip()]
    url = lines[0].strip() if len(lines) == 1 else ''
    try:
        p = urllib.parse.urlsplit(url)
        port = p.port
    except ValueError:  # a malformed authority ("http://[::1:80") is refused, never a traceback
        p, port = urllib.parse.urlsplit(''), None
    if p.scheme not in ('http', 'https') or p.hostname not in ('localhost', '127.0.0.1', '::1') \
            or port is None or p.username or p.query or p.fragment:
        raise Refuse(f'the url command must print one loopback URL with a port, not {out.strip()[:120]!r}')
    return url


def ready_target(url, rp):
    p = urllib.parse.urlsplit(url)
    t = urllib.parse.urlunsplit((p.scheme, p.netloc, p.path.rstrip('/') + rp, '', ''))
    q = urllib.parse.urlsplit(t)
    if (q.scheme, q.netloc) != (p.scheme, p.netloc):
        raise Refuse('ready_path must stay on the slot URL')
    return t


class NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, *args, **kwargs):
        return None


OPENER = urllib.request.build_opener(urllib.request.ProxyHandler({}), NoRedirect)


def ready(target):
    """2xx on the exact URL; a redirect is not ready."""
    try:
        with OPENER.open(target, timeout=2) as r:
            return 200 <= r.status < 300
    except Cancelled:  # a trapped signal (an Exception) is the caller's cancel, not "not ready"
        raise
    except Exception:  # noqa: BLE001 — any failure is "not ready yet"
        return False


def answers(url):
    """Still up after stop: any HTTP answer, or a port that still accepts a connection."""
    try:
        with OPENER.open(url, timeout=2):
            return True
    except urllib.error.HTTPError:
        return True
    except Cancelled:
        raise
    except Exception:  # noqa: BLE001 — no HTTP answer; a wedged listener still accepts
        pass
    try:
        p = urllib.parse.urlsplit(url)
        port = p.port or (443 if p.scheme == 'https' else 80)
        with socket.create_connection((p.hostname, port), timeout=1):
            return True
    # loopback: no listener refuses at once; a full accept queue times out (Linux) or resets (macOS)
    except (socket.timeout, ConnectionResetError):
        return True
    except (OSError, ValueError):
        return False


# ---- pool identity -------------------------------------------------------------------------------
def origin_id(origin):
    u = origin.strip()
    u = re.sub(r'^([a-z][a-z0-9+.-]*://)[^/@]*@', r'\1', u, flags=re.I)
    if '://' not in u:
        u = re.sub(r'^[^/@:]+@', '', u)
    u = u.rstrip('/')
    if u.lower().endswith('.git'):
        u = u[:-4]
    u = u.lower()
    for pat in (r'^https?://dev\.azure\.com/([^/]+)/([^/]+)/_git/([^/]+)$',
                r'^(?:ssh://)?ssh\.dev\.azure\.com(?::\d+)?[:/]v3/([^/]+)/([^/]+)/([^/]+)$',
                r'^https?://([^./]+)\.visualstudio\.com/(?:defaultcollection/)?([^/]+)/_git/([^/]+)$'):
        m = re.match(pat, u)
        if m:
            return 'azure/' + '/'.join(m.groups())
    m = re.match(r'^[a-z][a-z0-9+.-]*://([^/:]+)(?::\d+)?/(.+)$', u)
    if m:
        return f'{m[1]}/{m[2]}'
    m = re.match(r'^([^/:]+):(.+)$', u)
    if m:
        return f'{m[1]}/{m[2].lstrip("/")}'
    return u


def key_of(ident):
    slug = '-'.join(re.findall(r'[a-z0-9]+', ident.lower()))[:40].strip('-') or 'pool'
    return f'{slug}-{hashlib.sha256(ident.encode()).hexdigest()[:12]}'


def git(main, *args):
    r = subprocess.run(['git', '-C', main, *args], capture_output=True, text=True, check=False)
    return r.stdout.strip() if r.returncode == 0 else ''


def pool_ident(main):
    origin = git(main, 'remote', 'get-url', 'origin')
    if origin:
        return origin_id(origin)
    common = git(main, 'rev-parse', '--path-format=absolute', '--git-common-dir')
    return os.path.realpath(common or main)


def write_json(path, obj, mode=0o666):
    """Atomic write: a per-pid temp file, then one rename. `mode` goes through the umask, as open()'s."""
    tmp = f'{path}.tmp.{os.getpid()}'
    fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, mode)
    with os.fdopen(fd, 'w', encoding='utf-8') as f:
        json.dump(obj, f)
    os.replace(tmp, path)


class Pool:
    def __init__(self, main, clone):
        self.main = os.path.realpath(main)
        self.clone = os.path.realpath(clone or main)
        self.key = key_of(pool_ident(self.main))
        base = os.path.expanduser(os.environ.get('ENV_POOL_DIR') or '~/.agent-ops/env-pool')
        self.root = os.path.join(base, self.key)
        self.queue = os.path.join(self.root, 'queue')
        self.logfile = os.path.expanduser(os.environ.get('ENV_POOL_LOG') or '~/.agent-ops/env-pool.log')

    def exists(self):
        return os.path.isdir(self.root)

    def ensure(self):
        os.makedirs(self.queue, mode=0o700, exist_ok=True)
        os.makedirs(os.path.join(self.root, 'slots'), mode=0o700, exist_ok=True)

    def path(self, n):
        return os.path.join(self.root, 'slots', str(n), 'state.json')

    def read(self, n):
        try:
            with open(self.path(n), encoding='utf-8') as f:
                rec = json.load(f)
        except FileNotFoundError:
            return None
        except (OSError, ValueError):
            rec = None
        if not isinstance(rec, dict):
            return {'state': 'blocked', 'token': '', 'host': HOST, 'reason': 'record unreadable',
                    'since': utc_now()}
        return rec

    def own(self, n, token):
        """The token fence: slot n's record while it still carries <token>, else None."""
        rec = self.read(n)
        return rec if rec is not None and rec.get('token') == token else None

    def write(self, n, rec):
        os.makedirs(os.path.dirname(self.path(n)), mode=0o700, exist_ok=True)
        write_json(self.path(n), rec, 0o600)

    def free(self, n):
        with contextlib.suppress(FileNotFoundError):
            os.remove(self.path(n))

    def numbers(self):
        try:
            names = os.listdir(os.path.join(self.root, 'slots'))
        except FileNotFoundError:
            return []
        return sorted(int(d) for d in names if d.isdigit() and os.path.exists(self.path(int(d))))

    def records(self):
        out = {}
        for n in self.numbers():
            rec = self.read(n)
            if rec is not None:
                out[n] = rec
        return out

    def log(self, event, n, text_):
        with contextlib.suppress(OSError):
            os.makedirs(os.path.dirname(self.logfile) or '.', exist_ok=True)
            with open(self.logfile, 'a', encoding='utf-8') as f:
                f.write(f'{utc_now()} {event} slot={n} key={self.key} {text_}\n')

    def alert(self, event, n, text_):
        """Log line plus an `environment` message to the Supervisor's inbox (best effort)."""
        self.log(event, n, text_)
        inbox = os.path.join(self.main, '.claude', 'lib', 'team-inbox.sh')
        if not (os.path.isfile(inbox) and os.path.isdir(os.path.join(self.main, '.agents', 'team'))):
            return
        with contextlib.suppress(Exception):
            subprocess.run(['bash', inbox, '--main', self.main, 'write', 'Supervisor', 'environment',
                            '--from', 'env-pool', '--message', f'slot {n}: {text_}'],
                           stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
                           stderr=subprocess.DEVNULL, timeout=20, check=False)

    def bind(self):
        """Under the lock: the pool answers to one main checkout per origin."""
        pj = os.path.join(self.root, 'pool.json')
        try:
            b = load_json(pj) or {}
        except Refuse:
            b = {}
        bound = b.get('main') if isinstance(b, dict) else None
        if bound == self.main:
            return
        if bound:
            if os.path.isdir(os.path.join(bound, '.agents')):
                raise Skip(f'the pool of this project is bound to {bound} — run from there or set HARNESS_MAIN')
            out = self.numbers()
            if out or live_tickets(self.queue, prune=False):
                slots = ' '.join(map(str, out)) or '-'
                self.alert('bound-main-gone', slots, f'the bound main {bound} is gone with slots {slots} outstanding')
                raise Skip(f'the bound main {bound} is gone with slots {slots} outstanding — restore it, then sweep')
            self.log('rebind', '-', f'from {bound} to {self.main}')
        write_json(pj, {'main': self.main, 'bound_at': utc_now()})


# ---- proof record (read by checks-verification.sh state) -----------------------------------------
PROOF = 'proof.json'


def proof_entry(pool, start, path, via, **extra):
    e = {'at': utc_now(), 'sha': git(pool.clone, 'rev-parse', 'HEAD'), 'contract': contract_digest(pool.main),
         'path': path, 'mode': 'pool slot — start: ' + start, 'via': via, 'host': HOST}
    e.update(extra)
    return e


def record_proof(pool, kind, entry):
    """Replace one entry (last_ok | last_failed) of proof.json under the lock → the entry written, or
    None; never raises. `entry` is a zero-argument builder called here, inside the guard: it reads
    the contract, which may be unreadable by now, and a record failure never changes a reserve outcome."""
    try:
        e = entry()
        os.makedirs(pool.root, mode=0o700, exist_ok=True)
        with control(pool.root):
            path = os.path.join(pool.root, PROOF)
            try:
                d = load_json(path)
            except Refuse:
                d = None
            d = d if isinstance(d, dict) else {}
            seq = (d.get('seq') if isinstance(d.get('seq'), int) else 0) + 1
            d.update({'schema': 1, 'seq': seq, kind: dict(e, seq=seq)})
            write_json(path, d, 0o600)
            return d[kind]
    except Exception as ex:  # noqa: BLE001
        pool.log('proof-unwritten', 0, str(ex))
        return None


def record_stop_failure(pool, what, reason):
    """A stop that left the slot blocked → last_failed step stop (never raises)."""
    def build():
        ep = contract(pool.main)
        return proof_entry(pool, text(ep, 'start'), text(ep, 'ready_path'), what or '-', step='stop',
                           reason=reason)
    record_proof(pool, 'last_failed', build)


# ---- processes -----------------------------------------------------------------------------------
def me():
    p = proc(os.getpid())
    return {'pid': os.getpid(), 'start': p[0] if p else ''}


def rec_alive(d):
    try:
        return alive(int(d.get('pid')), d.get('start'))
    except (TypeError, ValueError, AttributeError):
        return False


def group_members(pgid):
    r = subprocess.run(['ps', '-axo', 'pid=,pgid=,stat='], capture_output=True, text=True, check=False)
    out = []
    for line in r.stdout.splitlines():
        parts = line.split()
        if len(parts) >= 3 and parts[1] == str(pgid) and not parts[2].startswith('Z'):
            out.append(int(parts[0]))
    return out


def end_group(pgid, term_wait=5, drain=15):
    """TERM, then KILL, process group <pgid>; True once no member is left."""
    if pgid <= 1 or not group_members(pgid):
        return True
    with contextlib.suppress(ProcessLookupError, PermissionError):
        os.killpg(pgid, signal.SIGTERM)
    t0 = time.monotonic()
    while time.monotonic() - t0 < term_wait:
        if not group_members(pgid):
            return True
        time.sleep(0.1)
    with contextlib.suppress(ProcessLookupError, PermissionError):
        os.killpg(pgid, signal.SIGKILL)
    while time.monotonic() - t0 < term_wait + drain:
        if not group_members(pgid):
            return True
        time.sleep(0.1)
    return False


def end_orphan_cmd(cmd):
    """The takeover rule for a recorded command in flight → True when its group is gone."""
    if not cmd:
        return True
    try:
        pid, pgid = int(cmd.get('pid') or 0), int(cmd.get('pgid') or 0)
    except (TypeError, ValueError):
        return False
    if pgid <= 1:
        return True
    if pid_exists(pid) and not alive(pid, cmd.get('start')):
        return not group_members(pgid)  # pid reused: a group we cannot tie to the record is never killed
    return end_group(pgid)


def cmd_env(pool, n, slots, clone, what):
    env = {k: os.environ[k] for k in ('PATH', 'HOME', 'LANG', 'TMPDIR') if k in os.environ}
    env.update(ENV_POOL_SLOT=str(n), ENV_POOL_SLOTS=str(slots), ENV_POOL_CLONE=clone or pool.main,
               ENV_POOL_WHAT=what or '')
    return env


def last_line(pool, n):
    with contextlib.suppress(OSError):
        with open(os.path.join(pool.root, 'slots', str(n), 'cmd.log'), 'rb') as f:
            f.seek(0, os.SEEK_END)
            f.seek(max(0, f.tell() - 400))
            lines = [x for x in f.read().decode(errors='replace').splitlines() if x.strip()]
            return lines[-1].strip()[:160] if lines else ''
    return ''


def run_cmd(pool, n, token, kind, cmd, timeout, env, capture=False):
    """One project command for slot n, cwd = the bound main → (rc, stdout); rc None = timed out."""
    os.makedirs(os.path.join(pool.root, 'slots', str(n)), mode=0o700, exist_ok=True)
    r, w = os.pipe()
    try:
        with open(os.path.join(pool.root, 'slots', str(n), 'cmd.log'), 'ab') as logf:
            logf.write(f'--- {utc_now()} {kind}\n'.encode())
            logf.flush()
            p = subprocess.Popen([sys.executable, '-I', '-c', GATE.format(fd=r), cmd], pass_fds=(r,),
                                 cwd=pool.main, env=env, start_new_session=True,
                                 stdin=subprocess.DEVNULL,
                                 stdout=subprocess.PIPE if capture else logf, stderr=logf)
    except BaseException:
        os.close(r)
        os.close(w)
        raise
    os.close(r)
    cancelled, rc, out = None, None, b''
    try:
        pause('spawned')
        ident = proc(p.pid)
        with control(pool.root):
            rec = pool.own(n, token)
            ours = rec is not None
            if ours:
                rec['cmd'] = {'pid': p.pid, 'start': ident[0] if ident else '', 'pgid': p.pid,
                              'kind': kind, 'deadline': time.time() + timeout}
                pool.write(n, rec)
        if not ours:
            os.close(w)
            w = None
            p.wait()
            raise Fenced()
        os.write(w, b'1')
        os.close(w)
        w = None
        try:
            if capture:
                out, _ = p.communicate(timeout=timeout)
            else:
                p.wait(timeout=timeout)
            rc = p.returncode
        except subprocess.TimeoutExpired:
            rc = None
    except Cancelled as e:
        cancelled = e
        ignore_signals()
    finally:
        if w is not None:
            os.close(w)
    # The leader may exit while ordinary children linger in its group: end and drain them all.
    drained = end_group(p.pid)
    with contextlib.suppress(Exception):
        if p.poll() is None:
            p.kill()
        p.wait(timeout=5)
    with control(pool.root):
        rec = pool.own(n, token)
        if rec is not None:
            rec['cmd'] = None
            if not drained:
                rec.update(state='blocked', reason=f'command group {p.pid} did not exit', since=utc_now())
            pool.write(n, rec)
    if not drained:
        pool.alert('blocked', n, f'the {kind} command group {p.pid} did not exit — slot blocked')
        raise Blocked()
    if cancelled:
        raise cancelled
    return rc, (out or b'').decode(errors='replace')


def stop_slot(pool, n, token, why):
    """Run the bound main's current stop for slot n (marked `stopping` with <token>) → (ok, reason)."""
    pause('stopping')
    rec = pool.own(n, token)
    if rec is None:
        return True, ''
    rt = runtime(pool.main)
    reason = ''
    if not end_orphan_cmd(rec.get('cmd')):
        reason = f"command group {(rec.get('cmd') or {}).get('pgid')} cannot be tied to the slot"
    elif not rt['stop']:
        reason = 'no stop in the contract'
    else:
        if rec.get('stop_sha') and rec['stop_sha'] != sha(rt['stop']):
            pool.log('note', n, 'stop recipe changed since reserve')
        env = cmd_env(pool, n, max(rt['slots'], n), rec.get('clone'), rec.get('what'))
        try:
            rc, _ = run_cmd(pool, n, token, 'stop', rt['stop'], rt['stop_timeout'], env)
        except Fenced:
            return True, ''
        except Blocked:
            return False, 'the stop command group did not exit'
        if rc is None:
            reason = f"stop timed out after {rt['stop_timeout']}s"
        elif rc != 0:
            reason = f'stop exited {rc}' + (f': {last_line(pool, n)}' if last_line(pool, n) else '')
        elif rec.get('ready_ok') and rec.get('url'):
            t0 = time.monotonic()
            while answers(rec['url']) and time.monotonic() - t0 < 10:
                time.sleep(0.25)
            if answers(rec['url']):
                reason = f"{rec['url']} still answers after stop"
    with control(pool.root):
        cur = pool.own(n, token)
        if cur is None:
            return True, ''
        if not reason:
            pool.free(n)
            pool.log('freed', n, why)
        else:
            cur.update(state='blocked', reason=reason, since=utc_now(), cmd=None)
            pool.write(n, cur)
            pool.log('blocked', n, f'{why}: {reason}')
    return not reason, reason


def past_deadline(rec, now, unreadable=False):
    """True once `now` reached the record's deadline; an unreadable deadline → `unreadable`."""
    try:
        return now >= float(rec.get('deadline') or 0)
    except (TypeError, ValueError):
        return unreadable


def takeover_reason(rec, timer_only=False):
    """Why a slot of this host may be taken over, or None. `timer_only` (the watchdog): no
    dead-holder test, and an unreadable deadline is not a time limit."""
    if rec.get('host') != HOST:
        return None
    s = rec.get('state')
    if s == 'held':
        if not timer_only and not rec_alive(rec.get('holder') or {}):
            return 'dead holder'
        if past_deadline(rec, time.time(), unreadable=not timer_only):
            return 'time limit'
    elif s in TRANSIT and not rec_alive(rec.get('helper') or {}):
        return f'abandoned {s}'
    return None


def mark_stopping(pool, n, rec, helper, why):
    """Under the lock: whoever writes `stopping` first owns the stop."""
    token = secrets.token_hex(8)
    rec.update(state='stopping', token=token, helper=helper, reason=why)
    pool.write(n, rec)
    return token


def who(rec):
    return f"{os.path.basename(rec.get('clone') or '?')} {rec.get('what') or ''}".strip()


def take_over(pool, n, token, why, rec):
    ok, reason = stop_slot(pool, n, token, why)
    pool.alert(why.replace(' ', '-'), n, f'{why} ({who(rec)}) — '
               + ('stopped and freed' if ok else f'stop failed: {reason} — slot blocked'))
    if not ok:
        record_stop_failure(pool, rec.get('what'), reason)
    return ok


# ---- verbs ---------------------------------------------------------------------------------------
def holder_identity(args):
    pid = args.holder_pid
    if not pid:
        p = os.getppid()
        for _ in range(30):
            if p <= 1:
                break
            r = subprocess.run(['ps', '-o', 'comm=', '-p', str(p)], capture_output=True, text=True, check=False)
            if os.path.basename(r.stdout.strip()).startswith('claude'):
                pid = p
                break
            r = subprocess.run(['ps', '-o', 'ppid=', '-p', str(p)], capture_output=True, text=True, check=False)
            if not r.stdout.strip().isdigit():
                break
            p = int(r.stdout.strip())
    pid = pid or args.caller_ppid or os.getppid()
    p = proc(pid)
    if p is None:
        return None
    return {'pid': pid, 'start': p[0], 'pgid': p[1]}


def slot_line(n, rec, now):
    if rec is None:
        return f'slot {n}: free'
    far = '' if rec.get('host') == HOST else f" on {rec.get('host')}"
    s = rec.get('state')
    if s == 'held':
        late = ' past limit — awaiting sweep' if past_deadline(rec, now) else ''
        return (f"slot {n}: held by {who(rec)} since {rec.get('since')} "
                f"(pid {(rec.get('holder') or {}).get('pid')}){far}{late}")
    if s in TRANSIT:
        return f"slot {n}: {s} (helper pid {(rec.get('helper') or {}).get('pid')}){far}"
    return f"slot {n}: blocked — stop failed {rec.get('since')}: {rec.get('reason')}{far}"


def snapshot(pool):
    """(N, records, waiters) read-only: no lock file, no pruning, no expiry."""
    try:
        n = pool_slots(pool.main)
    except Refuse:
        n = 0
    recs, waiters = {}, []
    if pool.exists():
        with shared(pool.root):
            recs = pool.records()
            for t in live_tickets(pool.queue, prune=False):
                waiters.append(read_kv(os.path.join(pool.queue, t)) or {})
    return max([n] + list(recs)), recs, waiters


def status_lines(pool):
    n, recs, waiters = snapshot(pool)
    now = time.time()
    lines = [f'environments: {len(recs)}/{n}']
    lines += [slot_line(i, recs.get(i), now) for i in range(1, n + 1)]
    lines += [f"waiting: {os.path.basename(w.get('clone') or '?')} {w.get('what') or '-'} since {w.get('since')}"
              for w in waiters]
    return lines, n, recs, waiters


def status(pool, args):
    try:
        admission(pool.main)
        skip = None
    except Skip as e:
        skip = str(e)
    except Refuse:
        skip = None
    lines, n, recs, waiters = status_lines(pool)
    if skip and not recs and not waiters:
        print(f'SKIPPED — {skip}')
        return 3
    if args.json:
        print(json.dumps({'key': pool.key, 'slots': n, 'busy': len(recs),
                          'records': {str(k): {x: v.get(x) for x in ('state', 'clone', 'what', 'since', 'deadline',
                                                                     'url', 'host', 'reason')}
                                      for k, v in recs.items()},
                          'waiting': waiters}))
    else:
        print('\n'.join(lines))
    return 0


def held(pool, args):
    if not pool.exists():
        return 1
    with shared(pool.root):
        recs = pool.records()
    now = time.time()
    for rec in recs.values():
        if rec.get('token') == args.rest[0] and rec.get('state') == 'held' \
                and not past_deadline(rec, now, unreadable=True):
            return 0
    return 1


def release(pool, args):
    token = args.rest[0]
    found = None
    if pool.exists():
        with control(pool.root):
            pool.bind()
            for n, rec in pool.records().items():
                if rec.get('token') == token and rec.get('state') == 'held':
                    rec.update(state='stopping', helper=me(), reason='released')
                    pool.write(n, rec)
                    found = (n, rec)
                    break
    if not found:
        print('env-pool: not the holder — nothing released')
        return 0
    ignore_signals()
    n, rec = found
    ok, reason = stop_slot(pool, n, token, f'released by {who(rec)}')
    if ok:
        print(f'released slot={n}')
        return 0
    pool.alert('blocked', n, f'release ({who(rec)}) — stop failed: {reason} — slot blocked')
    record_stop_failure(pool, rec.get('what'), reason)
    print(f'env-pool: slot {n} blocked — stop failed: {reason}', file=sys.stderr)
    return 5


def spawn_watchdog(pool, n, token):
    env = dict(os.environ)
    env.pop('ENV_POOL_TEST_PAUSE', None)
    os.makedirs(os.path.dirname(pool.logfile) or '.', exist_ok=True)
    with open(pool.logfile, 'ab') as logf:
        return subprocess.Popen([sys.executable, '-I', os.path.abspath(__file__), 'expire', '--main', pool.main,
                                 '--clone', pool.clone, '--slot', str(n), '--token', token],
                                start_new_session=True, stdin=subprocess.DEVNULL,
                                stdout=subprocess.DEVNULL, stderr=logf, env=env)


def wait_ack(pool, n, token, secs):
    t0 = time.monotonic()
    while time.monotonic() - t0 < secs:
        rec = pool.read(n) or {}
        if rec.get('token') != token:
            return False
        if rec.get('watchdog'):
            return True
        time.sleep(0.05)
    return False


def new_record(pool, state, token, **fields):
    """A slot record with every key present; `fields` set the ones that differ."""
    rec = {'state': state, 'token': token, 'holder': None, 'host': HOST, 'clone': pool.clone,
           'what': '', 'since': utc_now(), 'deadline': None, 'url': '', 'ready_ok': 0, 'helper': None,
           'cmd': None, 'stop_sha': '', 'main': pool.main, 'reason': '', 'watchdog': None}
    rec.update(fields)
    return rec


def drop_ticket(pool, st):
    """Under the lock: remove the caller's queue ticket, once."""
    if st['ticket']:
        with contextlib.suppress(FileNotFoundError):
            os.remove(os.path.join(pool.queue, st['ticket']))
        st['ticket'] = None


def step(pool, st, holder, helper):
    """One locked decision → ('claimed', n, token, cfg) | ('takeover', n, token, why, rec) |
    ('wait', busy, N, pos). HolderGone, Fail, Skip and Refuse propagate: reserve()'s finally drops
    the ticket, main() prints exit 4, 5, 3 or 6."""
    if not alive(holder['pid'], holder['start']):
        raise HolderGone(f"holder gone (pid {holder['pid']}) — nothing started")
    cfg = admission(pool.main)
    tickets = live_tickets(pool.queue)
    if st['ticket'] not in tickets:
        raise Fail(f"own queue ticket {st['ticket']} vanished")
    n_slots = cfg['slots']
    recs = {i: pool.read(i) for i in range(1, n_slots + 1)}
    busy = sum(1 for r in recs.values() if r is not None)
    pos = tickets.index(st['ticket'])
    if pos > 0:
        return 'wait', busy, n_slots, pos + 1
    for i, rec in recs.items():
        why = rec and takeover_reason(rec)
        if why:
            return 'takeover', i, mark_stopping(pool, i, rec, helper, why), why, rec
    for i, rec in recs.items():
        if rec is None:
            token = secrets.token_hex(8)
            pool.write(i, new_record(pool, 'starting', token, holder=holder, clone=pool.clone,
                                     what=st['what'], helper=helper, stop_sha=sha(cfg['stop'])))
            drop_ticket(pool, st)
            return 'claimed', i, token, cfg
    return 'wait', busy, n_slots, 1


def own_stopping(pool, n, token):
    with control(pool.root):
        rec = pool.own(n, token)
        if rec is None or rec.get('state') == 'blocked':
            return False
        rec.update(state='stopping', helper=me())
        pool.write(n, rec)
        return True


def start_slot(pool, n, token, cfg, holder, what, t0):
    """Start, url, readiness, then `held` → exit code; any failure stops the slot first."""
    phase = 'start'
    try:
        wd = spawn_watchdog(pool, n, token)
        if not wait_ack(pool, n, token, 5):
            with control(pool.root):
                if pool.own(n, token) is not None:
                    pool.free(n)
            with contextlib.suppress(Exception):
                wd.kill()
            print('env-pool: the slot watchdog did not start — slot freed', file=sys.stderr)
            return 5
        pause('starting')
        pool.log('starting', n, f'{os.path.basename(pool.clone)} {what}')
        env = cmd_env(pool, n, cfg['slots'], pool.clone, what)
        t_start = time.monotonic()
        rc, _ = run_cmd(pool, n, token, 'start', cfg['start'], cfg['ready_timeout'], env)
        if rc != 0:
            why = f"start timed out after {cfg['ready_timeout']}s" if rc is None else f'start exited {rc}'
            line = last_line(pool, n)
            raise Fail(why + (f': {line}' if line else ''))
        phase = 'url'
        rc, out = run_cmd(pool, n, token, 'url', cfg['url'], 30, env, capture=True)
        if rc != 0:
            raise Fail('the url command failed' if rc is None else f'the url command exited {rc}')
        url = check_url(out)
        target = ready_target(url, cfg['ready_path'])
        with control(pool.root):
            cur = pool.own(n, token)
            if cur is None:
                raise Fenced()
            cur['url'] = url
            pool.write(n, cur)
        phase = 'ready'
        while not ready(target):
            if time.monotonic() - t_start >= cfg['ready_timeout']:
                raise Fail(f"{target} not ready (2xx) within {cfg['ready_timeout']}s")
            time.sleep(0.25)
        with control(pool.root):
            cur = pool.own(n, token)
            if cur is None:
                raise Fenced()
            holder_ok = alive(holder['pid'], holder['start'])
            if holder_ok:
                cur.update(state='held', ready_ok=1, deadline=time.time() + cfg['hold'], helper=None)
                pool.write(n, cur)
        if not holder_ok:
            raise HolderGone(f"holder gone (pid {holder['pid']}) — environment stopped")
        pool.log('reserved', n, f'{os.path.basename(pool.clone)} {what} url={url}')
        record_proof(pool, 'last_ok', lambda: proof_entry(pool, cfg['start'], cfg['ready_path'], what))
        print(f'reserved slot={n} url={url} token={token} waited={int(time.monotonic() - t0)}', flush=True)
        return 0
    except Fenced:
        print(f'env-pool: slot {n} changed hands while starting', file=sys.stderr)
        return 5
    except Blocked:
        print(f'env-pool: slot {n} blocked — a command group did not exit', file=sys.stderr)
        return 5
    except (Fail, Refuse, Cancelled, OSError) as e:
        ignore_signals()
        rc = 130 if isinstance(e, Cancelled) else 6 if isinstance(e, Refuse) else \
            e.rc if isinstance(e, Fail) else 5
        failed = isinstance(e, Refuse) or (isinstance(e, Fail) and not isinstance(e, HolderGone))
        if failed:
            record_proof(pool, 'last_failed', lambda: proof_entry(pool, cfg['start'], cfg['ready_path'], what,
                                                                  step=phase, reason=str(e)))
        if own_stopping(pool, n, token):
            ok, reason = stop_slot(pool, n, token, 'start failed' if rc != 130 else 'cancelled')
            if not ok:
                pool.alert('blocked', n, f'start failed ({os.path.basename(pool.clone)} {what}) — '
                           f'stop failed: {reason} — slot blocked')
                record_stop_failure(pool, what, reason)
        if not isinstance(e, Cancelled):
            print(f'env-pool: environment did not start: {e}' if rc == 5 else f'env-pool: {e}', file=sys.stderr)
        return rc


def reserve(pool, args):
    cfg = admission(pool.main)
    holder = holder_identity(args)
    if holder is None:
        raise HolderGone('holder gone — nothing started')
    helper = me()
    what = re.sub(r'\s+', '-', args.what or '').strip('-')[:60] or '-'
    pool.ensure()
    trap_signals()
    st = {'ticket': None, 'what': what}
    res = None
    t0 = time.monotonic()
    poll = env_float('ENV_POOL_POLL', 1.0)
    notice = env_float('ENV_POOL_NOTICE', 60)
    last = None
    try:
        with control(pool.root):
            pool.bind()
            st['ticket'] = ticket_name(os.getpid())
            write_kv(os.path.join(pool.queue, st['ticket']),
                     {'pid_start': helper['start'], 'clone': pool.clone, 'what': what, 'since': utc_now()})
        pause('queued')
        while True:
            with control(pool.root):
                res = step(pool, st, holder, helper)
                if res[0] != 'wait':
                    pause('locked')
            # `res` stays set while the locked step's action is unfinished: Cancelled completes it.
            if res[0] == 'claimed':
                act, res = res, None  # start_slot handles its own cancellation
                return start_slot(pool, act[1], act[2], act[3], holder, what, t0)
            if res[0] == 'takeover':
                take_over(pool, res[1], res[2], res[3], res[4])
                res = None
                continue
            _, busy, n_slots, pos = res
            waited = time.monotonic() - t0
            if args.no_wait or waited >= args.wait:
                with control(pool.root):
                    drop_ticket(pool, st)
                if args.no_wait:
                    print(f'busy — {busy}/{n_slots} environments busy')
                    print('\n'.join(status_lines(pool)[0]))
                else:
                    print(f'env-pool: no environment free within {int(waited)}s — nothing started', file=sys.stderr)
                return 4
            if last is None or time.monotonic() - last >= notice:
                last = time.monotonic()
                print(f'env-pool: waiting — {busy}/{n_slots} busy, queue position {pos}', file=sys.stderr, flush=True)
            time.sleep(poll)
    except Cancelled:
        ignore_signals()
        # A signal held back by control() is raised as the lock is released, after the locked step
        # acted, or arrives while a takeover stops the slot: give back a claim no watchdog guards
        # yet, and finish a takeover still marked `stopping` under our token.
        if res and res[0] == 'claimed':
            with control(pool.root):
                if pool.own(res[1], res[2]) is not None:
                    pool.free(res[1])
        elif res and res[0] == 'takeover':
            with control(pool.root):
                rec = pool.own(res[1], res[2])
            if rec is not None and rec.get('state') == 'stopping':
                take_over(pool, res[1], res[2], res[3], res[4])
        return 130
    finally:
        if st['ticket']:
            ignore_signals()
            with control(pool.root):
                drop_ticket(pool, st)


def sweep(pool, args):
    if not pool.exists():
        try:
            admission(pool.main)
            print('environments: nothing to sweep')
        except (Skip, Refuse):
            print('environments: no contract — nothing to sweep')
        return 0
    try:
        with control(pool.root):
            pool.bind()
    except Skip as e:
        print(f'SKIPPED — {e}')
        return 0
    helper = me()
    blocked = False
    try:
        n_slots = admission(pool.main)['slots']
    except (Skip, Refuse):
        n_slots = 0  # no contract: only the records left behind
    for n in sorted(set(range(1, n_slots + 1)) | set(pool.numbers())):
        with control(pool.root):
            rec = pool.read(n)
            act = None
            if rec is None:
                line = 'free'
            elif rec.get('host') != HOST:
                line = 'foreign host — left alone'
            else:
                why = takeover_reason(rec) or ('blocked — retry stop' if rec.get('state') == 'blocked' else None)
                if why:
                    act = (mark_stopping(pool, n, rec, helper, why), why, dict(rec))
                    line = ''
                else:
                    line = 'kept'
        if act:
            ok = take_over(pool, n, act[0], act[1], act[2])
            blocked |= not ok
            line = 'freed' if ok else 'blocked'
        print(f'slot {n}: {line}')
    if args.all:
        blocked |= not sweep_all(pool, helper)
    return 5 if blocked else 0


def sweep_all(pool, helper):
    try:
        n_slots = admission(pool.main)['slots']
    except (Skip, Refuse):
        return True
    rt = runtime(pool.main)
    t0 = time.monotonic()
    poll = env_float('ENV_POOL_POLL', 1.0)
    while time.monotonic() - t0 < rt['stop_timeout'] + 15:
        busy = [r for r in pool.records().values()
                if r.get('host') == HOST and r.get('state') in TRANSIT and rec_alive(r.get('helper') or {})]
        if not busy:
            break
        time.sleep(poll)
    token = secrets.token_hex(8)
    with control(pool.root):
        idle = not pool.records() and not live_tickets(pool.queue)
        if idle:
            for n in range(1, n_slots + 1):
                pool.write(n, new_record(pool, 'stopping', token, clone=pool.main, what='sweep-all',
                                         helper=helper, reason='sweep --all'))
    if not idle:
        print('sweep --all: skipped — pool not idle')
        return True
    pause('stop-all')
    ok_all = True
    for n in range(1, n_slots + 1):
        ok, reason = stop_slot(pool, n, token, 'sweep --all')
        if not ok:
            ok_all = False
            pool.alert('blocked', n, f'sweep --all — stop failed: {reason} — slot blocked')
            record_stop_failure(pool, 'sweep-all', reason)
        print(f'slot {n}: {"free" if ok else "blocked"}')
    return ok_all


def expire(pool, args):
    """The watchdog of one claim: the time limit and an abandoned claim, with no further command."""
    n, token = args.slot, args.token
    with control(pool.root):
        rec = pool.own(n, token)
        if rec is None:
            return 0
        rec['watchdog'] = me()
        pool.write(n, rec)
    poll = env_float('ENV_POOL_POLL', 5.0)
    while True:
        time.sleep(poll)
        with control(pool.root):
            rec = pool.own(n, token)
            if rec is None or rec.get('state') == 'blocked':
                return 0  # a blocked slot has no deadline; the next sweep retries its stop
            why = takeover_reason(rec, timer_only=True)
            if why:
                snap = dict(rec)
                new = mark_stopping(pool, n, rec, me(), why)
        if why:
            take_over(pool, n, new, why, snap)
            return 0


def main(argv):
    ap = argparse.ArgumentParser(prog='env_pool.py', add_help=False)
    ap.add_argument('verb', choices=('reserve', 'release', 'held', 'status', 'sweep', 'expire', 'key'))
    ap.add_argument('rest', nargs='*')
    ap.add_argument('--main')
    ap.add_argument('--clone')
    ap.add_argument('--caller-ppid', type=int, default=0)
    ap.add_argument('--holder-pid', type=int, default=0)
    ap.add_argument('--what', default='')
    ap.add_argument('--wait', type=float, default=1800)
    ap.add_argument('--no-wait', action='store_true')
    ap.add_argument('--json', action='store_true')
    ap.add_argument('--all', action='store_true')
    ap.add_argument('--slot', type=int, default=0)
    ap.add_argument('--token', default='')
    try:
        args = ap.parse_intermixed_args(argv)
    except SystemExit:
        print(__doc__, file=sys.stderr)
        return 2
    if args.verb == 'key':
        if len(args.rest) != 1:
            return 2
        print(key_of(origin_id(args.rest[0])))
        return 0
    if args.verb in ('release', 'held') and len(args.rest) != 1:
        print(__doc__, file=sys.stderr)
        return 2
    if not args.main or not os.path.isdir(args.main):
        print('env-pool: --main <main checkout> is required', file=sys.stderr)
        return 2
    try:
        pool = Pool(args.main, args.clone)
        return {'reserve': reserve, 'release': release, 'held': held, 'status': status, 'sweep': sweep,
                'expire': expire}[args.verb](pool, args)
    except Skip as e:
        print(f'SKIPPED — {e}')
        return 3
    except Refuse as e:
        print(f'env-pool: {e}', file=sys.stderr)
        return 6
    except Fail as e:
        print(f'env-pool: {e}', file=sys.stderr)
        return e.rc
    except Cancelled:
        return 130
    except OSError as e:
        print(f'env-pool: {e}', file=sys.stderr)
        return 5


if __name__ == '__main__':
    sys.exit(main(sys.argv[1:]))
