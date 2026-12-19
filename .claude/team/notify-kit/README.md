# notify-kit — the iMessage channel's flush job

The harness's producers notify the Operator about four events (a human decision, an abandon
decision, an unrepaired failure, a release step that waits for the Operator); the opt-in watch below
adds a fifth, `supervisor_waiting`. There is one sender, `.claude/lib/notify.sh`, and two opt-in
channels. This kit is the iMessage channel's one moving part outside the repo: a per-user launchd
job that runs `notify.sh flush` when quiet hours end — or, with the watch on, `notify.sh watch`
every 5 minutes as well.

## How the channel works

- **Off by default.** It is switched on per machine in `~/.agent-comms/notify.json` (mode 0600; you
  write it, the harness never does):

  ```json
  {
    "version": 1,
    "imessage": {
      "enabled": true,
      "recipient": "<your iMessage address>",
      "quiet": { "start": "22:00", "end": "07:00", "tz": "Europe/Warsaw" }
    }
  }
  ```

- **Any backend.** It works for tmux and Herdr sessions alike. macOS only: it needs `osascript` and
  Messages signed in to iMessage.
- **One send per event.** `notify.sh` runs a fixed AppleScript and passes the recipient and the text
  only as arguments, with a 30 s timeout. The outcome is one of:
  - `submitted`;
  - `failed`, when nothing left the machine (no Automation permission, no iMessage account,
    Messages not running). It is retried at the next `notify.sh` call, up to 3 attempts;
  - `outcome_unknown`, for anything else, including the timeout. It is never retried, because a
    retry could send twice.
- **Quiet hours.** An event during quiet hours is held. The first flush after `quiet.end` (the end is
  exclusive) sends every held event as **one** message: `[harness] <n> held overnight`, then one
  line per event, oldest first, cut to at most 1,000 characters. An event resolved before then
  (`notify.sh resolve`: answered elsewhere) leaves the batch, as `skipped resolved`.
- **The message** is `[<project>] <label>: <team> <ticket> <d-n> — <summary> — answer: <hint>`. It
  holds the summary (one line, at most 200 characters) and where to answer, nothing else from the
  run.
- **Egress.** That line leaves the machine through Apple's iMessage. That is the reason it is opt-in.
- **The recipient is never printed.** `notify.sh --check` says `recipient set`.

## Install, update, remove

Run it yourself, from the **main checkout** (not a team clone), after writing the switch file:

```sh
bash .claude/team/notify-kit/install.sh --dry-run   # the plist and the launchctl commands
bash .claude/team/notify-kit/install.sh             # install or update, and load the job
bash .claude/lib/notify.sh --check                  # imessage on … flush job: installed
bash .claude/team/notify-kit/install.sh --rollback  # unload and remove (only the harness's plist)
```

- **What it writes.** `~/Library/LaunchAgents/harness.notify-flush.plist`, with a
  `StartCalendarInterval` at `quiet.end`. The job runs this checkout's `notify.sh flush` and logs to
  `~/.agent-comms/outbox/flush.log`.
- **What it reads.** Only `imessage.quiet.end` and `.tz` from the switch file, never the recipient.
- **What it refuses.** A plist of that name that it did not install is left as it is (exit 3).
- **One job for every project.** The outbox is per user, so one job serves every project on the
  machine. An install from another checkout replaces the path and says which one it replaced.
- **launchd uses the system time zone.** When `quiet.tz` differs from it, the installer and
  `--check` warn, and the job fires at the `quiet.end` clock in system time.
- **Re-run the installer** after you change `quiet.end` or move the checkout. `--check` then says
  `stale time` or `stale path`.
- **Without the job,** held events go out with the next event's call.

## Alerts: which panes ring, and a waiting Supervisor

An optional, per-person `alerts` block in the same switch file. Without it, everything works as
described above.

```json
"alerts": { "ring": ["Supervisor", "Advisor"], "supervisor_wait_min": 60 }
```

- **`ring`** — the role classes whose Herdr panes may ring: `Supervisor`, `Advisor`, `TeamLead`,
  `stage`. `[]` means none rings (every notification stays a silent strip item); no `ring` key means
  ringing as before. `notify.sh` mirrors it into `~/.agent-comms/outbox/herdr/ring.json` for the
  `harness-notify` mod (`.claude/team/herdr-mod/harness-notify/README.md`), which classes a pane by
  its Herdr labels, not its name. Turn Herdr's own alert off (Settings > Alerts), or every pane
  still rings through Herdr itself; `notify.sh --check` warns while it is on.
- **`supervisor_wait_min`** — a whole number of minutes, default 60 when the block exists, `0`
  turns the watch off. Then a Supervisor whose Herdr pane stays `blocked` that long raises one
  `supervisor_waiting` event: `[<prefix>] waiting — Supervisor waits for you for <n> min — answer:
  herdr: <terminal> (lista agentów)`. One per waiting episode; it is resolved (the strip item goes,
  a held message is dropped) when the pane moves on, is replaced or is gone.
- An invalid block (not an object, an unknown class, a minute value that is not a whole number ≥ 0)
  is ignored as a whole, and `notify.sh --check` says why. `notify.sh alerts` prints the effective
  setting.

**The watch** is `notify.sh watch`, run by this kit's job:
- **Herdr only.** It finds Supervisors through `hc` alone — a terminal labelled `kind=role
  address=Supervisor`, whatever its name — and reads nothing from a checkout. A Supervisor in tmux,
  or by `roles.sh here` in a plain terminal, is not watched.
- **An installed copy.** launchd may not read `~/Desktop` (macOS TCC), so with a positive wait the
  installer copies this checkout's `notify.sh` to `~/.agent-comms/bin/notify.sh` (mode 700), points
  the job at that copy's `watch`, adds `StartInterval` 300 beside the `quiet.end` entry and puts the
  directory of `hc` on the job's `PATH` (it warns when no `hc` is found). Re-run the installer
  after updating the checkout: `--check` says `stale copy`, `stale (supervisor wait set; …)` or
  `stale (no hc on the job's PATH)`. `--rollback` removes the copy as well.
- **Only the watch sends it.** A waiting event's iMessage starts in the state `watch`, which no
  flush acts on — older copies of `notify.sh` in other checkouts included. The watch sends it itself
  outside quiet hours, after checking the pane still waits; during quiet hours it stays held and is
  sent (or dropped, when the pane moved on) by the first watch after `quiet.end`.
- **Labels stay.** A terminal adopted by `roles.sh here` keeps its role labels after that CLI
  exits, until the next `here` on it or `hc label <t> kind= address= class=`; an agent you start
  there meanwhile rings and is watched as that role.

## Manual check (the owner, once)

1. Send one real event outside quiet hours. It arrives on the phone.
2. Send one during quiet hours. It is `held` in `notify.sh list`, and it arrives at `quiet.end`
   through the launchd job.
