# Session host — the driver contract

`.claude/lib/session-host.sh` (CLI) and `.claude/lib/session-host-lib.sh` (sourced form) are the one
seam between the team layer and a terminal multiplexer. Every start, liveness probe, screen read,
key, typed text, doorbell, stop and attach hint goes through them. `/roles` (`roles.sh`) and the
team runner are their main callers. `session-host-layout.sh` places running terminals in the
Herdr window.

Verified on `hc 0.1.20` and `herdr-app 0.1.15`; Herdr for Windows: core 0.1.22 under WSL2
(2026-11-23). Herdr rewrites its docs with every update; re-read
`hc --skill` and `herdr-app commands` before you change the Herdr backend.

This reference supersedes the launch parts of [supervisor-sessions.md](supervisor-sessions.md) (`up`,
`here`); the rest of that file still describes live code. The doorbell (§12) is the only delivery
path into a session; the socket it writes to is described in [Socket wire format](#socket-wire-format).

## 1. Purpose

- **One seam.** Callers hold addresses; session names, backends and handles exist only inside the
  driver. A direct `tmux` call anywhere else in `.claude/lib` or `.claude/hooks` fails part host
  (35). The two permanent exceptions are the prompt-time hooks `session-registry.sh` and
  `inbox-count.sh`: a hook must not pay for sourcing the driver, so each reads its own terminal's
  handle through `$TMUX`'s socket.
- **Two backends**, tmux and Herdr (herdr-core through `hc`), plus `none`: a plain terminal taken by
  `roles.sh here`. That terminal has a registry record, but no screen the driver can read or type
  into.
- **The Operator decides.** The driver reports dialogs and never answers them (§11). It never
  forces a send, never stops or restarts herdr-core, and never keeps a lost program alive as a
  shell.

## 2. Addresses and names

| Address | Kind | Session name |
|---|---|---|
| `<Role>` (leading capital: `Supervisor`, `Fable`, `Astra`, any `teams.sessions` key) | role | `<prefix>-<role lowercase>` |
| `<team>-<role>` (`alfa-coder`, `alfa-lead`) | team | `<prefix>-<team>-<role>` |
| `helper:<name>` | helper | `<prefix>-<name>` (a name already starting `<prefix>-` is taken as is) |
| `adhoc-<handle>` | adhoc | none: registry only, never started or rung |

- **Prefix** (`sh_prefix`):
  - `teams.session_prefix` when it is set; it must match `^[a-z0-9][a-z0-9_-]{0,11}$` or the
    driver refuses it;
  - else `teams.channel.tmux_prefix`;
  - else the repo directory's slug.

  A derived prefix is lowercased and cut to 12 characters, with one warning per process. Two
  checkouts on one machine therefore never share a name. A name that collides with another
  checkout's live session is refused with "set a different teams.session_prefix".
- **Names** are `[a-z0-9_-]`, at most 32 characters.
- **Resolving a live session:** `sh_target` uses its record's `name`, else the prefixed name. The
  one-release fallback to a name from before session prefixes is gone, so a session started under an
  old name is not reached: stop it by its tmux name.
- **Herdr labels** on every terminal the driver starts: `harness=<prefix>`, `kind=<kind>`,
  `address=<address>`, plus `team=<team>` for a team address. `hc run --name <name>` names the
  terminal. After start, a Herdr session is addressed by its record's `handle` (`t7`): names are
  unique only among live terminals. These four are the driver's own: `start --label` may add others,
  never one of them. `roles.sh` adds `class=Advisor` to a role that follows the Advisor contract
  (at `up`, `resume` and `here`), and `here` gives its terminal the base labels through `label`; the
  `harness-notify` mod rings by these labels (#638).
- **Pane title (Herdr):** Herdr's pane header shows the terminal title the program set. A shell
  launch line first sets that title to the address (OSC 2). Claude Code replaces it at once with its
  own title `Claude Code` (checked live, 2026-11-15), so the header shows the role's address only
  while a startup dialog is open or after the program exits, never while Claude runs. Codex was not
  checked. To tell roles apart, use the tab and the slot (§13) or `hc ls` (the terminal name).

## 3. Backend selection

| Setting | Effect on a fresh start |
|---|---|
| `teams.session_host: "tmux"` | tmux; rc 6 "no session host: install tmux or Herdr" without it |
| `teams.session_host: "herdr"` | Herdr; rc 6 "herdr core not answering" when `hc server status` does not answer within 3 s |
| `teams.session_host: "auto"` (default) | Herdr when its core answers `hc server status` within 3 s, else tmux; rc 6 "no session host: install tmux or Herdr" with neither. The switch `SH_AUTO_HERDR` in `session-host-lib.sh` is `1` (owner, 2026-11-21; §14); `0` would make `auto` tmux only |
| `TEAM_SESSION_HOST=auto\|herdr\|tmux` | overrides the profile key for this process |

- **Each session keeps the backend recorded at its start** for its whole life. A verb on an address
  with no record uses tmux: a session from before the driver. A fresh start after the previous
  instance is gone uses the configured backend, not the old record's.
- **A machine without tmux** (a Herdr-only setup): the tmux liveness probe answers "gone" (rc 3),
  so a session that has no record yet starts on the configured backend instead of failing its
  probe. Under `auto`, sessions started while Herdr answered stay there; one started after its
  core stopped answering goes to tmux.
- `bash .claude/lib/session-host.sh --check-host` prints the backend a fresh start would use, or the
  reason it cannot start (rc 6).
- **Fixture rule:** under `TEAM_SMOKE=1` only binaries inside `TEAM_SMOKE_BIN_DIR` run (`tmux`, `hc`,
  `herdr-app`; `TMUX_BIN`, `HC_BIN` and `HERDR_APP_BIN` name them). A test never reaches the
  machine's real server. Under `TEAM_SMOKE=1` the `auto` probe runs only with
  `TEAM_SMOKE_AUTO_HERDR=1` (part host sets it), so a fixture with an `hc` stub stays on tmux.

**Herdr for Windows driven from WSL** (the repo in WSL, only `hc.exe` / `herdr-app.exe` installed;
smoke part `host-wsl`, case H19):

- **Discovery:** `sh_hc_wsl` holds when `WSL_DISTRO_NAME` is set and the resolved CLI is `*.exe`.
  `hc.exe` is taken only when no Linux `hc` is on PATH; the app follows the core's family (`hc.exe`
  → `herdr-app.exe`, a Linux `hc` → `herdr-app`); `HC_BIN` / `HERDR_APP_BIN` win. Under `auto` only role sessions go there — team and helper sessions stay
  on tmux until team runs are verified on it; an explicit `herdr` takes every kind.
- **Launch:** the core starts Windows programs, so the line runs as
  `wsl.exe -d <distro> -u <user> --cd <cwd> -e /bin/bash -lc 'exec "$@"' harness-wsl <line>` — a
  login shell, because `wsl.exe -e` skips the profile and `~/.local/bin` would be off PATH — and
  carries the env word `HC_WSL_TERMINAL=<terminal name>`. A tmux session started from such a
  terminal resets it (`-e HC_WSL_TERMINAL=`), so no pane claude can pose as the terminal's program.
- **Liveness:** the core sees only `wsl.exe` in the foreground. Alive = a process of the program,
  of this user, inside WSL whose environment holds that marker: `0` found · `3` the scan completed
  without one · `1` it could not complete (no terminal name, `pgrep` failed, a live candidate's
  environ unreadable) — only `3` lets a start kill, replace or restart. `sh_pane_pid` answers no pid
  (the core's pid is a Windows pid). Attach hints print `hc.exe attach …`.
- **Placement:** the app keeps a WSL space folder as its UNC path; the space is matched and created
  by `wslpath -w <main>`.

## 4. Verbs

`bash .claude/lib/session-host.sh <verb> <address> [options]`. Common options:
- `--main <dir>`: the main checkout; else `HARNESS_MAIN`, else the parent of `HARNESS_REGISTRY`,
  else the git toplevel, which is refused inside a team clone;
- `--team-dir <dir>`: for a team address without a record;
- `--lock-held <owner>`: see §6;
- `--owner <text>`: the owner text written into the lock;
- `--if-state <a|b|…>` (`type`, `stop`): act only when the driver's own final state read, under the
  target lock, is one of the listed states; otherwise nothing is typed or killed (exit `4`), and a
  conditional stop never kills past another holder's lock. The runner's stage health uses it.

Exit codes: `0` ok · `2` usage · `3` gone · `4` state not as required (`--if-state`) · `6` no host
· `9` blocked · `10` skipped (lock held, input not safe) · `1` other.

| Verb | Contract | tmux | Herdr |
|---|---|---|---|
| `start --kind role\|team\|helper --cwd <dir> --cli claude\|codex\|script [--env K=V]… [--claude-home auto] [--program <exe>] [--session-id <id>] [--wait-ready] [--no-probe] [--label <k=v>]… -- <argv…>` | Start the address if it is not running; write the registry record; print the name. `1` when it is already running (with its hint) or the name belongs to another checkout. `--label`: an extra Herdr label (`2` for a malformed pair or one of `harness`, `kind`, `address`, `team`); tmux and `none` ignore it | `new-session -d -s <name> -c <cwd>` with `-e` words. The caller's `CLAUDECODE*` and messaging variables are dropped. `CLAUDE_CONFIG_DIR` is unset unless `--claude-home auto` passes one | `hc run --bg --no-parent --json --name <name> --cwd <cwd>` with the labels. Every variable is a word for `/usr/bin/env`, because an hc terminal gets the login session's environment, not the caller's. The record keeps `handle` and `created_ms` |
| `alive` | `0` alive · `3` gone · `1` the probe failed. With a recorded `program`, alive also means that program runs in the foreground: a role's `; read` shell left after an exit is gone; a session it cannot classify is `1`, never gone | `has-session`; then in any pane of the session (`list-panes -s`) the program is `pane_current_command` or runs in that `pane_pid`'s process group (Linux names a pane after its group leader, the `bash -c '…; read'` wrapper); unclassifiable → `1`; a `roles.sh here` record: the recorded pid + start time | `hc get`: state `live`, and the program is `foreground.argv[0]`/`.name` or in the foreground process group; under Herdr for Windows, a WSL process of the program with the terminal's marker |
| `status` | One JSON line `{state, kind, msg, source}`. `state`: `starting · idle · working · done · blocked · error · unknown · gone` | Claude: the hook's state file (§8). A permission prompt's `msg` is `<tool>: <detail>` from the transcript's open tool call. Codex and script: `unknown` while alive | The program's own status (`status.state/kind/msg`), Codex included; `null` → `starting`. The screen is never read for this |
| `read [--lines N \| --history N]` | The last non-empty lines, or screen plus scrollback | `capture-pane` | `hc read`. While working, blocked or in error, `--history` returns the screen only; hc's note line after it (`[hc] only its screen: …`) is dropped |
| `keys [--target <pane>] <key…>` | Keys from a fixed list (`enter esc up down tab ctrl-c ctrl-e ctrl-u` and tmux's own names); anything else is refused, never typed. Under the target lock | `send-keys` | `hc keys` |
| `type [--target <pane\|handle>] <text> [--enter]` | Literal text. Under the target lock | `send-keys -l`, then Enter when asked | `hc send`: pasted and submitted in one step (prints `typed+submitted`). Refused with `9` on an open prompt, and for an agent with no status yet (a startup dialog may be open) |
| `send <one line> [--reg <file>]` | The doorbell (§12). `0` delivered · `3` gone · `9` blocked or starting · `10` skipped. Refused for `adhoc-*` (`3`) and script sessions (`2`) | Socket, else typed on an idle empty input | Socket, else `hc send` under the target lock, never forced |
| `kill [--graceful <secs>]` | `0` ended (or never ran) · `1` still alive. Graceful: `/exit` only on an idle input and under the target lock, then a kill | `send-keys /exit Enter`, then `kill-session` | `/exit` through `hc send` with `HC_TERMINAL_ID` unset, only on an `idle` or `done` status; then always `hc kill` and `hc rm` |
| `hint` | One line for a person: how to look at the session | `tmux attach -t <name>`, prefixed `TMUX_TMPDIR=<dir>` when the hinting process has one | `hc attach <handle> · herdr: <name> (in the agent list once placed)`; a replaced terminal: "nothing to attach" |
| `label <k=v>…` | Set labels of the recorded terminal; `k=` removes one. `2` for a malformed pair · `3` replaced (never labelled) · `1` the call failed | Nothing, `0` (also `none` and no record) | One `hc label <handle> <k=v…>` after the identity guard |

- **Backend `none`** (a plain terminal from `roles.sh here`):
  - `read`, `keys` and `type` refuse with `1` ("no screen to read or type into");
  - `send` works through the socket only, else it skips and logs;
  - `kill` sends SIGTERM to the recorded CLI;
  - `hint` reads "a plain terminal (tty …)".
- A Herdr record whose terminal was replaced under the same handle (another `created_ms`) reads as
  gone. Nothing acts on the new terminal.

## 5. Lib-only helpers

Sourced callers use these; they are not CLI verbs.

| Helper | Use |
|---|---|
| `sh_gen <name>` · `sh_gen_addr <main> <address>` | The session's generation: `<pane_id>@<session_created>` (tmux) or `<handle>@<created_ms>` (Herdr). A replaced session is a new value |
| `sh_read_target <target> [--history N] [--escapes] [--squeeze]` | A capture by a resolved tmux target (a pane id such as `%1`), `--escapes` keeping the colours |
| `sh_pane_pid <main> <address>` | The foreground pane's pid (Herdr: the terminal's root program), for the TeamLead ownership probe |
| `sh_inbox_session <main> <inbox address>` | The session an inbox write rings: a role → itself; a team → `<team>-lead` |
| `sh_alive_addr`, `sh_read_addr` | `alive` / `read` with the record's backend, for the `team-lib.sh` wrappers |
| `--host tmux` on `start` | Pins tmux (no shipped caller) |
| `sh_label_ok <k=v> [start]` | The label-pair check of `label` and `start --label` |

## 6. Locks

- **One target lock per address**, taken by `keys`, `type`, `send`'s typed fallback and a graceful
  `kill`:
  - team address: the team's send lock (`team_send_lock <team dir> <role>`);
  - role or helper: `<registry>/<address>.lock`, the same `mkdir` primitive.
- **Never reclaimed automatically:** two contenders could both end up inside. The holder is named
  instead: "skipped — target lock held by <owner>", exit `10`.
- **`--lock-held <owner>`:** the caller already holds the lock for a multi-step transaction (for
  example the runner answering a prompt). The verb checks that the holder file names exactly that
  owner and does not take the lock again. If someone else holds it, the verb skips with `10`.
- **Wait:** `TEAM_SEND_LOCK_WAIT` (30 s).
- **Log:** a stop while the lock is held kills the session without `/exit`, logs
  `stop-during-send`, and warns.
- **Per-target log:** `send-<role>.log` in the team dir, or `send-<address>.log` in the registry.
- **Other locks:** `roles.sh` holds `registry/roles.lock` while it starts roles, and placement holds
  `registry/layout.lock` while it looks up or creates the space and tabs.

## 7. "Blocked" per backend

| | tmux | Herdr |
|---|---|---|
| Source | Claude's hooks: `permission_prompt`, `elicitation_dialog` and `agent_needs_input` → `blocked` with kind `permission`, `question` or `input` | The program's status `blocked` (OSC 7501), Claude and Codex alike |
| Prompt detail | The transcript's open tool call (`team_prompt.py pending-tool`), never the screen | `status.msg` |
| `send` on blocked | No doorbell, `9`, logged `doorbell-blocked`. The message stays in the inbox and the prompt hook shows it | The same |
| `type` on blocked | Typed only on a recognised idle empty input; an open prompt is never typed into | Refused with `9`: `hc send` would answer the prompt |
| Startup dialogs | Read from the screen (§11) | No status while a dialog is open: `type` and `send` refuse with `9` ("starting"); the screen tells which dialog |

## 8. The status state file (tmux)

- **Written by `team-status.sh`** (hooks Notification, UserPromptSubmit, PostToolUse, Stop and
  SessionEnd) for a session the driver started (`HARNESS_ADDRESS` in its launch environment):
  `<registry>/state/<address>.json` `{state, kind, at, session_id, transcript_path}`, tmp + mv.
- **States:** `working` (prompt, tool), `done` (Stop), `idle` (`idle_prompt`), `blocked` (with its
  kind). SessionEnd removes the file.
- **Stale writes are dropped:** a write from a session id other than the record's `session_id` is a
  leftover of a replaced session.
- **Under Herdr nothing is written:** the program reports its own status there.
- **No `error` on tmux:** the hook never reports an API error, so the `error` state is Herdr's own.
  On tmux, stage auto-resume after an API error is not available, nor are the runner's escalation
  and health decisions ([team-lead.md §6](team-lead.md#6-answering-through-the-ask-channel), Stage
  health); the stall wake still works there, observe only.

## 9. Environment

| Variable | Set by | Meaning |
|---|---|---|
| `HARNESS_ADDRESS`, `HARNESS_MAIN`, `HARNESS_REGISTRY`, `HARNESS_BACKEND` | `start`, in the launch environment | The hooks find the session's record and state file through them |
| `CLAUDE_CONFIG_DIR` | `start --claude-home auto` (`team_claude_home`) | Never inherited: unset when none is passed, because a tmux server may carry another project's value |
| `TEAM_SESSION_HOST` | the caller | Overrides `teams.session_host` |
| `TMUX_TMPDIR` | the project (`env` in `.claude/settings.local.json`) | A per-project tmux server. The `hint` names it, so a plain Terminal reaches that server |
| `HC_TERMINAL_ID` | Herdr, in every hc terminal | An `hc send` from inside an hc terminal arrives wrapped as `<hc from=…>`, so a slash command reads as text. The driver sends `/exit` with it unset (`sh_hc_bare`). A person or script typing a slash command into another Herdr terminal from inside one must unset it too, or use `session-host.sh type` |
| `TEAM_HOST_READY_SECS` (20) | the caller | How long `--wait-ready` looks for a first sign of life |
| `TEAM_ROLES_TRUST_SECS` (8) | the caller | How long `/roles` looks for a startup dialog |

## 10. Registry record and hooks

- **One file per address:** `<main>/.agents/team/registry/<address>.json`, 0600 in a 0700 directory,
  tmp + mv.
- **Fields written by `start`:**
  - `address`, `kind`, `backend`, `handle`, `name`, `cwd`, `cli`, `started_at`;
  - when given: `program`, `session_id`, `team_dir`, `created_ms` (Herdr).
- **Fields written by others:**
  - `roles.sh stop` adds `stopped_at`;
  - `roles.sh here` writes the terminal's own handle, or for a plain terminal `pid`, `pid_start` and
    `tty`.
- **`session-registry.sh`** (SessionStart; also SessionEnd):
  - a driver-started session: its record gets the live `session_id` (`/clear` and resume issue a
    new one) and `last_seen`. With Claude's messaging socket in the environment it also writes
    `<address>.reg.json` (socket, token, pid, session_id, the doorbell's registration) and names
    it in the record's `reg`;
  - the Supervisor window in the main checkout: `Supervisor.hooks.jsonl` beside the records, 0600,
    append only — the launch snapshot a relayed reply needs (#633; [team-lead.md](team-lead.md) §7,
    "The Supervisor window's snapshot"). `roles.sh resume` appends its unfinished line before the
    launch and refuses the resume when it cannot;
  - a TeamLead in its clone: the identity guard, `teamlead.json`, the `<team>-lead` record, and
    `<team>-lead.reg.json` in the main registry;
  - a role session (`TEAM_SESSION_ROLE`): the contract line on every source, so the role is back in
    context after `/clear` and compaction;
  - any other Claude session in the main checkout, inside tmux or Herdr: an ad-hoc record
    `adhoc-<handle>` (handle, name, tab, cwd, session_id, claude pid). SessionEnd adds `ended_at`
    and `end_reason`. Records not seen for 14 days whose terminal is gone are pruned. A plain
    terminal gets no record.
- **`inbox-count.sh`** (UserPromptSubmit): one line `inbox: N waiting — …` when the session's inbox
  holds messages, and `last_seen` at most once a minute.
- **`team-status.sh`:** §8.

## 11. Startup prompts

| Screen | Recognised by | What happens |
|---|---|---|
| Claude's folder trust dialog | "Do you trust the files in this folder?" or "Yes, I trust this folder" | **Reported, never answered.** `--wait-ready` warns `waiting at the folder trust dialog — accept it once in <hint>`; `/roles` prints `started (needs trust — pick Yes; Enter alone exits)`. Under Herdr the dialog's first option is `No, exit`, so Enter alone ends the role: pick `Yes, I trust this folder` explicitly. Under tmux the dialog's default has not been checked; the same line is printed there |
| Codex trust prompt | "trust" and "folder" on one line, or "Trust and continue" | As Claude's trust dialog |
| Claude's MCP servers dialog | "new MCP servers found in this project" | **Reported, never answered.** `--wait-ready` warns `waiting at the MCP servers dialog — answer it in <hint>`; `/roles` prints `started (startup dialog open)`. Under Herdr `type` and `send` refuse with `9` while it is open |
| Codex update prompt | "Update available", or "Update now" with "Skip" | The only dialog that gets a key: `esc` once (non-destructive, skips the update) |
| Herdr: no status and no recognised screen | after `TEAM_ROLES_TRUST_SECS` | `/roles` prints `started (no status yet)`; no dialog is claimed |

The trust dialog is the Operator's decision and is never auto-accepted, whatever the folder.

**The team runner** (`team-run-dialog.sh`) watches its TeamLead and stage sessions the same way at
every poll, only while a session reports no status yet:

- one `warn: <address>: waiting at the folder trust dialog — pick 'Yes, I trust this folder' (Enter
  alone exits) in <hint>` line (Herdr: the hint also names the team's tab);
- `team-run.sh <team> status` shows `<backend>: <address> waiting at …` and `teamlead: waiting at …`
  in place of `alive`;
- one `human_decision` event through `notify.sh` (decision `dialog-[r<n>-]<role>-<attempt>` or
  `dialog-lead-<launch>`): accepting the dialog is a step only the Operator can take. It is resolved
  (`notify.sh resolve`) once the dialog is gone, and the runner prints `startup dialog gone: <address>`;
- a stage's own dialog pauses its execution-time limit, and no attempt is spent (the session is alive).

## 12. The doorbell

`send <address> <one line>` rings a session that a message waits in its inbox. The message itself is
the inbox file; the line only wakes the session.

1. **Blocked → no ring.** A session in `blocked` gets no doorbell (`9`, logged `doorbell-blocked`).
   The prompt hook shows the inbox count when the person answers.
2. **The messaging socket.** The session's registration (`reg` in its record, else
   `<address>.reg.json`) is passed to `team-watch-send.py`. The wire format is an auth line, then
   one user line; there is no ack. The socket must be a socket file of mode 0600 owned by this uid.
   That mode is the only trust boundary, so a wider one is refused, never used. This path is safe
   against a person's draft and against dialogs. The doorbell returns success right after the
   socket write: nothing acknowledges a pickup. A failed send falls through to step 3.
   Details: [Socket wire format](#socket-wire-format).
3. **The typed fallback, no registration:**
   - **tmux:** the line is typed only on a recognised idle, empty input, under the target lock.
     Otherwise skip (`10`).
   - **Herdr:** `hc send` under the target lock, never forced. A terminal with no status yet is not
     rung (a startup dialog may be open; `9`). Herdr cannot see a person's unfinished draft:
     `hc send` waits for it and then submits it merged with the line. The owner accepted this
     (2026-11-15). The first such send per session logs `doorbell-draft-unsafe <address>`.
   - **Plain terminal:** skip and log.
4. Every skip logs `doorbell-skipped <utc> <why> — <line>` in the per-target log (§6). The per-run
   TeamLead's own doorbell (`team_session_doorbell`) follows the same three steps and log line.
5. **Evidence windows are marked.** A line `send` or `type` delivers to the Supervisor or a
   `<team>-lead` session — by canonical address, explicit registration or final target — that is
   not a machine line (`team-evidence.sh`) gets the prefix `[peer] `, so it never counts as the
   Operator's typed words (team-lead.md §7, "Limit of the human binding"). A bare slash command
   (`/clear`, no arguments) stays unmarked, so it still runs as a command.

## 13. `/roles`, restore, and what is not restored

- **`bash .claude/lib/roles.sh [up [<Role>]] | status | stop [<Role>|all] | here <Role> | resume
  <Role> | runs [--json] | place <address>`.** Roles are `teams.sessions` in
  `.claude/project-profile.json`. Exit codes: `0` · `1` a role failed or another `/roles` runs · `2`
  usage · `6` no session host.
- **`up`** (idempotent, one role at a time) does three things:
  - starts every standing, enabled role that is not running (a Claude role as
    `claude --name … --session-id <new> … -- <bootstrap line>; read`);
  - lists the interrupted team runs (`/start-team <team>` resumes one, and resuming is optional);
  - prints a resume line for each gone ad-hoc conversation
    (`<tab or tmux name> — cd <cwd> && claude --resume <session_id>`).
- **`resume <Role>`** starts a gone Claude role on its previous conversation (`--resume <id>`), with
  no bootstrap line; when `inbox/<Role>/new` holds messages it rings the role once
  (`inbox: N waiting — reconcile …`) and prints `inbox N rung`, `inbox N waiting — ring <rc>`, or
  `ring deferred (still starting)` under Herdr. The ring never changes the exit code. A
  Codex role restores fresh only; to continue its last conversation, run `codex resume --last` by
  hand in the main checkout.
- **`place <address>`** (Herdr) puts a running terminal into its tab:
  - a role into its `place.tab` (`Supervisor` for the shipped roles: the `main` slot left, `side` roles
    stacked right);
  - a team session into **its team's own tab**, named after the team (`<team>-<role>` → tab
    `<team>`), by label adoption. The runner places the TeamLead at launch, so it is the tab's
    first, left pane, and each stage it launches as a new column on the right; a stage's pane
    closes when its program exits. A missing tab is made by the space label and renamed, under the
    layout lock, so two teams placed in the same second get one tab each and a team never gets two.
    After a herdr-core restart the relaunched sessions are adopted into the team's tab when the
    window still has it, else into a new one. A team whose name equals a roles tab (`lead`, or any
    `place.tab`, case-insensitive) is refused by `team-new.sh`, `/start-team` and the runner, and
    never placed.

  Placement never ends a terminal, never moves the focus from a runner, and never creates a space
  from a runner. A failure warns and prints the hint. Under tmux it only prints the hint.
- **Not restored:**
  - the conversation context of a role by default (`roles.sh resume <Role>` on request);
  - Codex conversations;
  - open dialogs and half-delivered answers (the runner and the TeamLead re-derive them from the
    records);
  - tmux scrollback;
  - sessions of other checkouts;
  - Herdr placement of ad-hoc tabs, and the ad-hoc conversations themselves (resume lines only).

## 14. Assumptions pending the owner

The spec's open questions have since been answered by the owner (2026-11-15). The behaviour above
follows those answers:

| Question | Decision |
|---|---|
| Doorbell under Herdr without a socket | A person's window is rung through `hc send` even when a draft may merge; logged once per session (§12) |
| Folder trust dialog | Never auto-accepted (§11) |
| "Other" answers into an open prompt under Herdr | `deny` plus a message to the stage (§7) |
| Ad-hoc sessions after a crash | Resume lines only, nothing reopened (§13) |
| What a team's tab shows | One tab per team, named after it: its TeamLead left, the stage working now right; a team named like a roles tab (`lead`) is refused (owner, 2026-11-15; §13) |

Switched by the owner on 2026-11-21:

- **`auto` → Herdr:** `SH_AUTO_HERDR` is `1`: `auto` picks Herdr when its core answers and falls
  back to tmux. The live re-check of the graceful kill (L1) had passed on 2026-11-15
  (`kill --graceful 20` on an idle role returned in 2 s).

Closed by the live check of 2026-11-15:

- **Pane title:** Claude Code replaces the OSC 2 title with its own `Claude Code` at once; the
  address shows only at a startup dialog or after the exit (§2). The OSC 2 line stays: it is
  harmless.

## Socket wire format

The transport behind the doorbell's step 2 (§12), written by `team-watch-send.py`
(`python3 -I .claude/lib/team-watch-send.py <registration.json>`, the message text on stdin).

- The socket is `/tmp/cc-socks/<claude pid>.sock`, mode **0600**, owned by the user;
  `CLAUDE_CODE_MESSAGING_SOCKET` / `_TOKEN` are in the session's tool environment (read with
  `env | grep '^CLAUDE_CODE_MESSAGING_'`; BSD `printenv` takes one name). The registry record's
  registration file carries both (`session-registry.sh` writes it).
- Two lines, each JSON + `\n`: `{"type":"auth","token":"<t>"}` then
  `{"type":"user","message":{"role":"user","content":"<text>"}}`, then the write side is shut down.
  No session id field is ever sent: the receiver drops a message whose session id does not match.
- **No ack exists.** Exit 0 of the sender means written, not read. The doorbell returns success right
  after that write; a failed write (exit 1 on a socket error or the `TEAM_WATCH_SEND_SECS` deadline,
  default 5 s) falls through to the typed fallback (§12 step 3).
- **The 0600 file mode is the only boundary.** The sender checks the socket before every send and
  refuses (exit 3, stderr `socket <path> refused mode <mode> — want mode 0600 owned by uid <uid>`)
  anything that is not a socket file of mode 0600 owned by the current uid; no byte is sent.
  Delivered text stays untrusted data: the receiving CLI frames it as a peer message.
- `--check <socket path>` sends nothing: it prints exactly one of `ok 0600` · `missing` ·
  `refused mode <4-digit mode>` · `refused owner <uid>` · `refused not-a-socket` (exit 0 ok,
  1 missing, 3 refused), the same predicate the send applies.

**Verification record (history).** Verified on **Claude Code 2.1.318 (2026-11-05)**, macOS, on a
private tmux server with a fixture `claude --model haiku` in a scratch repo, never a live session:
right token → rc 0, shown as a user turn framed `Another Claude session sent a message: …`; a wrong
32-char token, the token `x` and no auth line at all were all **delivered**; after `/clear` a
SessionStart hook sees both variables, with the values unchanged. So on 2.1.318 the messaging token
is not enforced: any same-uid process can inject. Socket push, the pid-from-basename lookup and the
hook environment are **verified on 2.1.318 / macOS**; token rejection is **not verified / not
enforced**; the `--permission-mode bypassPermissions` behaviour (`crossSessionInbound`) is **not
verified**; any other CLI version is **to verify** — ring a role session with `session-host.sh send`
and check that the line arrives (`supervisor-sessions.sh preflight` prints the version row).
