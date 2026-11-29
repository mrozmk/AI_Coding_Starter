"""Queue and lock primitives shared by gate_lock.py and env-pool; core.

control(root) — the <root>/control.lock flock with signals masked; shared(root) — its shared
read lock, creating nothing; trap_signals/ignore_signals —
the callers' two signal phases; hold_while — the test-pause hold; proc/pid_exists/alive —
pid liveness by start time; read_kv/write_kv — key=value files; ticket_name/live_tickets —
the FIFO queue of <queue>/<ns>-<pid> ticket files.
"""
import contextlib
import datetime
import fcntl
import os
import signal
import subprocess
import time

SIGNALS = (signal.SIGINT, signal.SIGTERM, signal.SIGHUP)


class Cancelled(Exception):
    pass


class LockError(Exception):
    pass


def on_signal(signum, frame):
    raise Cancelled()


def trap_signals():
    """SIGINT/TERM/HUP raise Cancelled (the waiting phase)."""
    for s in SIGNALS:
        signal.signal(s, on_signal)


def ignore_signals():
    """SIGINT/TERM/HUP ignored (cleanup must run to the end)."""
    for s in SIGNALS:
        signal.signal(s, signal.SIG_IGN)


def hold_while(path, cap=30):
    """Test hook: write <path>.reached (this pid), then hold while <path> exists, at most `cap` s."""
    with open(path + '.reached', 'w', encoding='utf-8') as f:
        f.write(str(os.getpid()))
    deadline = time.monotonic() + cap
    while os.path.exists(path) and time.monotonic() < deadline:
        time.sleep(0.05)


def utc_now():
    return datetime.datetime.now(datetime.timezone.utc).strftime('%Y-%m-%dT%H:%M:%SZ')


@contextlib.contextmanager
def control(root):
    # Signals stay pending until the mutex is released: no half-done reclaim, no flock re-entry.
    old = signal.pthread_sigmask(signal.SIG_BLOCK, SIGNALS)
    fd = None
    try:
        fd = os.open(os.path.join(root, 'control.lock'), os.O_RDWR | os.O_CREAT, 0o644)
        fcntl.flock(fd, fcntl.LOCK_EX)
        yield
    finally:
        if fd is not None:
            os.close(fd)
        signal.pthread_sigmask(signal.SIG_SETMASK, old)


@contextlib.contextmanager
def shared(root):
    """A shared flock on an existing control.lock (the readers of control()); nothing is created."""
    try:
        fd = os.open(os.path.join(root, 'control.lock'), os.O_RDONLY)
    except OSError:
        fd = None
    try:
        if fd is not None:
            fcntl.flock(fd, fcntl.LOCK_SH)
        yield
    finally:
        if fd is not None:
            os.close(fd)


def proc(pid):
    """(lstart, pgid) of a live pid, or None."""
    r = subprocess.run(['ps', '-o', 'pgid=,lstart=', '-p', str(pid)],
                       capture_output=True, text=True, check=False)
    parts = r.stdout.strip().split(None, 1)
    if r.returncode != 0 or len(parts) != 2:
        return None
    return parts[1].strip(), parts[0]


def pid_exists(pid):
    try:
        os.kill(pid, 0)
    except ProcessLookupError:
        return False
    except PermissionError:
        pass
    return True


def alive(pid, lstart):
    p = proc(pid) if pid_exists(pid) else None
    return p is not None and p[0] == lstart


def read_kv(path):
    """key=value file → dict; None when absent; a partial file yields a partial dict."""
    try:
        with open(path, encoding='utf-8', errors='replace') as f:
            lines = f.read().splitlines()
    except FileNotFoundError:
        return None
    except OSError:
        return {}
    return dict(line.split('=', 1) for line in lines if '=' in line)


def write_kv(path, data):
    with open(path, 'w', encoding='utf-8') as f:
        f.writelines(f'{k}={v}\n' for k, v in data.items())


def ticket_name(owner):
    return f'{time.time_ns():020d}-{owner}'


def live_tickets(queue_dir, prune=True):
    """Sorted live ticket names; dead ones are removed only when <prune>."""
    live = []
    try:
        names = sorted(os.listdir(queue_dir))
    except FileNotFoundError:
        return live
    for name in names:
        pid = name.rpartition('-')[2]
        data = read_kv(os.path.join(queue_dir, name)) or {}
        if pid.isdigit() and alive(int(pid), data.get('pid_start')):
            live.append(name)
        elif prune:
            with contextlib.suppress(FileNotFoundError):
                os.remove(os.path.join(queue_dir, name))
    return live
