"""Operator card skeletons for the Supervisor (team-card.sh is the entry point).

Verbs: decision, merge-policy, start, finish, due. Read-only. Exit codes: 0 card printed, 1 unreadable
input, 2 usage, 3 no card due. Contract: .agents/reference/roles/supervisor.md -> Decision cards (Merge-policy
card), Batch cards.
"""
import argparse
import json
import os
import re
import subprocess
import sys

FILL = "-- fill from (not part of the card) --"
STAGE_NAMES = {"qa": "QA"}
BATCH_RE = re.compile(
    r"^- (b\d+) · (?:ordered \d\d:\d\d|split from b\d+) · start card (none|\d\d:\d\d)"
    r" · finish card (none|\d\d:\d\d)$")
MEMBER_RE = re.compile(
    r"^  - (\S+(?: \S+)*?) · (\S+) · (pending|started|failed: .+?)"
    r"(?: · effect: (.*?) · check: (.*?))?"
    r"(?: · (merged|closed: .+|waits: .+|split → b\d+))?$")


class Unreadable(Exception):
    pass


class NotDue(Exception):
    pass


def read_text(path):
    try:
        with open(path, encoding="utf-8") as f:
            return f.read()
    except OSError as e:
        raise Unreadable(f"cannot read {path}: {e.strerror}")


def frontmatter(text):
    """The `key: value` lines between the first two `---` lines, and the body after them."""
    lines = text.split("\n")
    if not lines or lines[0].strip() != "---":
        return {}, text
    fm = {}
    for i, line in enumerate(lines[1:], 1):
        if line.strip() == "---":
            return fm, "\n".join(lines[i + 1:])
        k, sep, v = line.partition(":")
        if sep:
            fm[k.strip()] = v.strip()
    return fm, ""


def sections(text):
    """{heading: [lines]} for each `## ` heading; a repeated heading's lines are merged."""
    out, cur = {}, None
    for line in text.split("\n"):
        line = line.rstrip("\r")
        if line.startswith("## "):
            cur = line[3:].strip()
            out.setdefault(cur, [])
        elif cur is not None:
            out[cur].append(line)
    return out


def cell(s):
    return s.replace("|", "\\|")


def one_line(s):
    return " ".join(s.split())


def ticket_title(path):
    try:
        return json.loads(read_text(path)).get("title") or ""
    except (Unreadable, ValueError, AttributeError):
        return ""


# ---- decision card ----------------------------------------------------------------------------

def stage_line(stages, running, frontmatter_stage, mode):
    names = stages.split()
    if mode == "lead" or not names:
        return "**Etap:** ▶ wybór trybu"
    mark = running if running in names else (frontmatter_stage if frontmatter_stage in names else "")
    shown = [f"`▶ {STAGE_NAMES.get(s, s)}`" if s == mark else STAGE_NAMES.get(s, s) for s in names]
    return "**Etap:** " + " → ".join(shown)


def option_rows(options, rec):
    """Table rows for one question's options; returns (rows, recommended index or 0)."""
    pick = 0
    for i, o in enumerate(options, 1):
        if rec and o["label"] in (rec, rec + " (Recommended)"):
            pick = i
            break
    rows = ["| | Opcja | Skutek |", "|---|---|---|"]
    for i, o in enumerate(options, 1):
        if i == pick:
            rows.append(f"| ✅ | **{i}. {cell(o['label'])}** | ‹skutek, gdy wybrane› |")
        else:
            rows.append(f"| | {i}. {cell(o['label'])} | ‹skutek, gdy wybrane› |")
    return rows, pick


def dialog_questions(sec, path):
    """The `## Dialog` questions with their options normalised, or None without a dialog."""
    if not sec.get("Dialog"):
        return None
    first = next((l for l in sec["Dialog"].split("\n") if l.strip()), "")
    try:
        questions = json.loads(first)["questions"]
        for q in questions:
            q["options"] = [{"label": str(o["label"]), "description": str(o.get("description", ""))}
                            for o in q["options"]]
    except (ValueError, KeyError, TypeError) as e:
        raise Unreadable(f"unreadable ## Dialog in {path}: {e}")
    return questions


def verbatim(text):
    """A fenced block that keeps the text's line breaks and spaces — the request is what is decided."""
    fence = "```"
    while fence in text:
        fence += "`"
    return [fence + "text", text.rstrip("\n"), fence]


def full_request(sec, questions, path):
    """`**Wniosek (pełny):**` — every dialog question (else the ## Question) and every batch entry."""
    texts = [q.get("question", "") for q in questions] if questions else [sec.get("Question", "")]
    out = ["**Wniosek (pełny):**", ""]
    for t in texts:
        if t.strip():
            out += verbatim(t) + [""]
    batch = os.path.join(os.path.dirname(path), os.path.basename(path)[:-3] + ".batch.json")
    try:
        entries = json.loads(read_text(batch)).get("entries") or []
    except (Unreadable, ValueError, AttributeError):
        entries = []
    for k, e in enumerate(entries, 1):
        if isinstance(e, dict):
            out += [f"{k}. w `{e.get('cwd', '.')}`:"] + verbatim(str(e.get("command", ""))) + [""]
    return out


def render_decision(fm, sec, a, title):
    status = fm.get("status", "")
    if status != "pending":
        raise NotDue(f"no card: {a.team} {a.id} is {status or 'without a status'}")
    if fm.get("delegate") == "supervisor":
        raise NotDue(f"no card: {a.team} {a.id} is delegated to the Supervisor")
    red = bool(fm.get("gate")) or fm.get("notify") == "abandon_decision" or fm.get("ask_kind") == "text"
    rec = sec.get("Recommendation", "").split("\n")[0].strip()
    questions = dialog_questions(sec, a.file)
    ticket = f"#{a.ticket}" if a.ticket else "#?"
    out = [f"## {'🔴' if red else '🟡'} {a.team} · {ticket} · decyzja {a.id}", "",
           "**Zadanie:** ‹co zadanie dostarcza, jedna prosta linia›", "",
           stage_line(a.stages, a.running, fm.get("stage", ""), a.mode), "",
           "> **Pytanie:** ‹pytanie w jednym-dwóch prostych zdaniach, bez id i nazw plików›", "",
           "**Dlaczego pyta:** ‹co czyni to decyzją Operatora, najwyżej dwa zdania›", ""]
    fill = [FILL, f"question: {one_line(sec.get('Question', ''))}", f"recommendation: {rec}"]
    if questions:
        pick, pick_label = 0, ""
        for qi, q in enumerate(questions):
            if len(questions) > 1:
                out += [f"**{q.get('header') or qi + 1}:**", ""]
            rows, p = option_rows(q["options"], rec if qi == 0 else "")
            out += rows + [""]
            if qi == 0 and p:
                pick, pick_label = p, q["options"][p - 1]["label"]
            for i, o in enumerate(q["options"], 1):
                pre = f"option {i}" if len(questions) == 1 else f"option {qi + 1}.{i}"
                fill.append(f"{pre}: {o['label']} — {o['description']}")
        last = (f"**Wybierz:** {pick}. {pick_label}" if pick
                else "**Wybierz:** ‹n›. ‹etykieta opcji, jak pokazuje ją dialog zespołu›")
    else:
        labels = [l[2:].strip() for l in sec.get("Options", "").split("\n") if l.startswith("- ")]
        opts = [{"label": l} for l in labels] or [{"label": "allow"}, {"label": "deny: ‹co zamiast›"}]
        rows, pick = option_rows(opts, rec)
        out += rows + [""]
        fill += [f"option {i}: {o['label']}" for i, o in enumerate(opts, 1)]
        last = f"**Wpisz:** {a.team} {a.id} ‹odpowiedź dokładnie tak, jak przyjmuje ją okno TeamLeada›"
    # #619: off the dialog route no dialog shows the request, so the visible card carries it whole.
    if a.route == "relay":
        out += full_request(sec, questions, a.file)
        reply = a.reply  # only the reply builder's own blanks turn into ‹…›; a label's <…> stays as typed
        for blank in ("<etykieta>", "<co zamiast>", "<odpowiedź>"):
            reply = reply.replace(blank, "‹" + blank[1:-1] + "›")
        last = ("Okno TeamLeada nie przyjmie tej odpowiedzi — jeśli wisi tam pytanie, zamknij je bez "
                f"odpowiedzi; odpowiedź wpisz tutaj.\n\n**Wpisz:** {reply}")
    elif a.route != "dialog":
        out += full_request(sec, questions, a.file)
        last = f"**Czeka:** {a.reason or 'brak zaufanego kanału'} — odpowiedź wróci, gdy kanał będzie dostępny."
    out += [f"**Polecam {pick or '‹n›'}:** ‹jedna linia dlaczego›", "", last]
    fill += [f"ticket: {title or '?'}", f"source: {fm.get('source', '?')}"]
    return "\n".join(out + [""] + fill)


def cmd_decision(a):
    fm, body = frontmatter(read_text(a.file))
    if not fm:
        raise Unreadable(f"no frontmatter in {a.file}")
    sec = {k: "\n".join(v).strip() for k, v in sections(body).items()}
    print(render_decision(fm, sec, a, ticket_title(a.ticket_json)))


# ---- day plan: ## Batches and ## Tickets --------------------------------------------------------

def parse_member(m):
    """A member line's fields, its outcome and end split once into kind and detail.

    `outcome` and `end` stay raw for the fill-from block."""
    state, _, fail = m.group(3).partition(": ")
    end = m.group(6) or ""
    if end.startswith("split → "):
        kind, detail = "split", end[len("split → "):]
    else:
        kind, _, detail = end.partition(": ")
    owner, _, what = detail.partition(" — ") if kind == "waits" else ("", "", "")
    return {"key": m.group(1), "team": m.group(2), "state": state, "fail_reason": fail.strip(),
            "effect": m.group(4), "check": m.group(5), "end_kind": kind or None, "end_detail": detail,
            "waits_owner": owner.strip(), "waits_what": what.strip(),
            "outcome": m.group(3), "end": m.group(6)}


def parse_batches(lines):
    """Batches in order: {id, start, finish, members, error}."""
    batches, cur = [], None
    for line in lines:
        if not line.strip():
            continue
        if line.startswith("- "):
            m = BATCH_RE.match(line)
            if m:
                cur = {"id": m.group(1), "start": m.group(2), "finish": m.group(3), "members": [],
                       "error": None}
            else:
                bid = re.match(r"^- (b\d+)\b", line)
                cur = {"id": bid.group(1) if bid else None, "start": "none", "finish": "none",
                       "members": [], "error": f"unreadable batch line: {line}"}
            batches.append(cur)
            continue
        if cur is None:
            continue
        m = MEMBER_RE.match(line)
        if not m:
            cur["error"] = cur["error"] or f"unreadable member line: {line.strip()}"
            continue
        cur["members"].append(parse_member(m))
    return batches


def merge_marks(lines):
    """{ticket key: [(gate, sha), …]} from the `## Tickets` lines' `merged <gate> <sha>` fields."""
    marks = {}
    for line in lines:
        if not line.startswith("- "):
            continue
        f = [x.strip() for x in line[2:].split(" · ")]
        for x in f[1:]:
            if x.startswith("merged "):
                w = x[7:].split()
                if len(w) == 2:
                    marks.setdefault(f[0], []).append((w[0], w[1]))
    return marks


def ended(m):
    """Merged, closed, failed to start, split off, or waiting on the Operator (supervisor.md →
    Finish card); a member waiting on anyone else keeps the batch open."""
    if m["state"] == "failed" or m["end_kind"] in ("merged", "closed", "split"):
        return True
    return m["end_kind"] == "waits" and m["waits_owner"] == "Operator"


def start_due(b):
    return bool(b["members"]) and b["start"] == "none" and all(m["state"] != "pending" for m in b["members"])


def finish_due(b):
    return bool(b["members"]) and b["finish"] == "none" and all(ended(m) for m in b["members"])


def load_plan(path):
    secs = sections(read_text(path))
    if "Batches" not in secs:
        raise Unreadable(f"no ## Batches in {path}")
    return parse_batches(secs["Batches"]), merge_marks(secs.get("Tickets", [])), secs.get("Pool decisions", [])


def pool_lines(lines, b):
    """The `## Pool decisions` lines whose head (before ` — <why>`) names a member of the batch as
    `#<key>` — a reason that mentions a member does not make another pair's decision this batch's."""
    keys = [m["key"] for m in b["members"] if not m["key"].startswith("(")]
    return [ln[2:].strip() for ln in lines if ln.startswith("- ")
            and any(re.search(rf"#{re.escape(k)}(?![\w-])", ln.split(" — ", 1)[0]) for k in keys)]


def find_batch(batches, bid, path):
    for b in batches:
        if b["id"] == bid:
            if b["error"]:
                raise Unreadable(f"{bid}: {b['error']}")
            if not b["members"]:
                raise Unreadable(f"{bid} has no members")
            return b
    raise Unreadable(f"no batch {bid} in {path}")


def titles(clones):
    out = {}
    for d in clones:
        try:
            tj = json.loads(read_text(os.path.join(d, "team.json")))
        except (Unreadable, ValueError):
            continue
        if isinstance(tj, dict) and tj.get("team") and tj.get("ticket"):
            out[(tj["team"], str(tj["ticket"]))] = ticket_title(os.path.join(d, "ticket.json"))
    return out


# ---- merge policy (#452): the would-ask block of the finish card ----------------------------------

MP_LABELS = {"gate": "bramka scalania", "settings": "ustawienia i uprawnienia", "guards": "hooki i strażnicy",
             "ci": "CI", "removed-gate": "usunięty test lub krok testów", "test-skip": "pominięty test",
             "sensitive-paths": "wrażliwe ścieżki", "size": "rozmiar zmiany", "run-mode": "tryb przebiegu",
             "always-ask": "każde scalenie na Twoje słowo"}
RUN_ID = re.compile(r"[a-z0-9][a-z0-9-]*")


def json_file(path):
    try:
        v = json.loads(read_text(path))
    except (Unreadable, ValueError):
        return None
    return v if isinstance(v, dict) else None


def run_file(path):
    try:
        r = read_text(path).strip()
    except Unreadable:
        return None
    return r if RUN_ID.fullmatch(r) else None


def member_run(clones, team, key):
    """The member's exact run: the clone's current run when its ticket is the member's, else the
    newest archived run of that ticket — by run id (`<team>-<UTC>`), never by archive directory name
    (team-next.sh writes `<ticket>-<UTC>`, team-remode.sh `<ticket>-remode-<UTC>`)."""
    for d in clones:
        tj = json_file(os.path.join(d, "team.json"))
        if not tj or tj.get("team") != team:
            continue
        if str(tj.get("ticket")) == key:
            return run_file(os.path.join(d, "run"))
        runs = []
        try:
            names = os.listdir(os.path.join(d, "archive"))
        except OSError:
            names = []
        for n in names:
            aj = json_file(os.path.join(d, "archive", n, "team.json"))
            r = run_file(os.path.join(d, "archive", n, "run"))
            if aj and str(aj.get("ticket")) == key and r:
                runs.append(r)
        return max(runs) if runs else None
    return None


def merge_policy_record(mpdir, clones, m):
    """→ the record of the member's exact run, or None."""
    if not mpdir:
        return None
    run = member_run(clones, m["team"], m["key"])
    if not run:
        return None
    return json_file(os.path.join(mpdir, f"{m['team']}-{run}.json"))


def would_ask(rec):
    """The observe heading's labels; an enforce stop reaches the Operator as its own card (#453)."""
    rules = []
    if rec and rec.get("mode") == "observe" and rec.get("outcome") == "ask":
        for h in rec.get("hits") or []:
            r = h.get("rule") if isinstance(h, dict) else None
            if isinstance(r, str) and r not in rules:
                rules.append(r)
    return [MP_LABELS.get(r, r) for r in rules]


def same(x, y, keys):
    return all(x.get(k) and x.get(k) == y.get(k) for k in keys)


def gate_state(rec, att, stored):
    """→ (green, the fill line): the newest gate attempt against the record's run, PR and halves
    (#639). Green only when the checks passed for exactly this revision and the result is stored."""
    none, pr = (False, "none"), str(rec.get("pr") or "")
    halves = rec.get("halves") or {}
    project, starter = halves.get("project") or {}, halves.get("starter")
    if not att or not pr or att.get("run") != rec.get("run"):
        return none
    state = att.get("state")
    if state != "yes":
        # A running or refused gate names only what it had read; any of it that differs is another revision.
        known = [(att.get("pr_id"), pr)] + [(att.get(k), project.get(k)) for k in ("source", "target")]
        if state not in ("running", "no") or any(v is not None and str(v) != str(w) for v, w in known):
            return none
        return False, f"{state} — {att.get('reason') or 'the gate has not finished'}"
    if str(att.get("pr_id")) != pr or not same(att, project, ("source", "target", "tree")):
        return none
    half = att.get("starter")
    if half or starter:
        keys = {"worktree": ("source", "target"), "receipt": ("source", "tree")}.get((half or {}).get("from"))
        if not half or not starter or not keys or not same(half, starter, ("from",) + keys):
            return none
        if half.get("moved") is not False:
            return False, "yes — the starter half moved during the gate"
    if not stored or stored.get("run") != rec.get("run") or str(stored.get("pr_id")) != pr:
        return False, "yes — no stored gate result of this run and PR"
    return True, "yes"


def render_merge_policy(rec, a, title):
    """The enforced stop's card (#453, roles/supervisor.md → Merge-policy card): no paths or shas in
    the card body — the fill-from block lists them."""
    if rec.get("decision") not in ("open", "held"):
        raise NotDue(f"no card: {a.team}'s merge policy decision is {rec.get('decision') or 'none'}")
    cards = [c for c in rec.get("cards") or [] if isinstance(c, dict)]
    if not cards:
        raise NotDue(f"no card: {a.team}'s merge policy record has no card")
    c = cards[-1]
    obl = [o for o in c.get("obligations") or [] if isinstance(o, str)]
    rules = []
    for o in obl:
        r = o.rsplit("@", 1)[0]
        if r not in rules:
            rules.append(r)
    always = "always-ask" in rules
    if always and c.get("binding") != rec.get("binding"):
        raise Unreadable(f"the card is for another revision — run team-merge-policy.sh {a.team} again")
    # The repos the approved revision publishes, from the record's halves — not from the rule hits.
    starter = (rec.get("halves") or {}).get("starter")
    if starter and starter.get("from") == "receipt":
        what = "projekt (starter już opublikowany)"
    elif starter:
        what = "projekt i starter"
    else:
        what = "projekt"
    ticket = f"#{a.ticket}" if a.ticket else "#?"
    # The URL counts only for the PR it was looked up for: the record may have changed since.
    url = a.pr_url if a.pr_url_for and a.pr_url_for == str(rec.get("pr") or "") else ""
    labels = ", ".join(MP_LABELS.get(r, r) for r in rules if r != "always-ask")
    question = [f"> **Pytanie:** Ta zmiana trafia w regułę polityki scalania: {labels}. Scalić tę wersję?", ""]
    proof = "‹czego dotyka trafienie, prostymi słowami — np. dwa pliki hooków›"
    reply = f"{a.team} {c.get('id')} approve | close | hold"
    if always:
        green, gate = gate_state(rec, json_file(a.attempt), json_file(a.gate_result))
        n = rec.get("pr") or "?"
        question = [f"> **Pytanie:** PR #{n} gotowy, kontrole zielone — scalić?", ""] if green else [
            f"> **Pytanie:** PR #{n} czeka na Twoją decyzję, kontrole nie są zielone dla tej wersji — scalić?", "",
            "**Kontrole:** ‹co nie przeszło, prostymi słowami›", ""]
        if labels:
            question += [f"**Reguły:** {labels}", ""]
        else:
            proof = "‹co się zmienia, prostymi słowami›"
        reply = f"merge | hold | close — albo: {reply}"
    out = [f"## 🔴 {a.team} · {ticket} · scalanie czeka na Ciebie ({c.get('id')})", "",
           "**Zadanie:** ‹co zadanie dostarcza, jedna prosta linia›", "",
           *question,
           f"**PR:** #{rec.get('pr') or '?'} · {what}" + (f" · {url}" if url else ""), "",
           f"**Dowód:** {proof}", "",
           "| | Opcja | Skutek |", "|---|---|---|",
           "| ‹✅› | **1. zatwierdź tę wersję** | scalenie rusza; zgoda obejmuje tylko te reguły i tylko tę wersję |",
           "| ‹✅› | 2. zamknij bez scalenia | przebieg zamknięty; restart zadania albo zadanie uzupełniające |",
           "| ‹✅› | 3. wstrzymaj | nic się nie scala, dopóki nie odpowiesz inaczej |", "",
           "**Polecam ‹n›:** ‹jedna linia dlaczego›", "",
           f"**Wpisz:** {reply}"]
    fill = [FILL, f"record: {a.record}", f"decision: {rec.get('decision')}", f"pr: {rec.get('pr') or '-'}"]
    if url:
        fill.append(f"pr url: {url}")
    if always:
        fill.append(f"gate: {gate}")
    hits = [h for h in rec.get("hits") or [] if isinstance(h, dict)]
    for o in obl:
        r, _, hv = o.rpartition("@")
        paths = [p for h in hits if h.get("rule") == r and (h.get("half") == hv) for p in h.get("paths") or []]
        detail = "; ".join(h.get("detail") for h in hits if h.get("rule") == r and h.get("half") == hv and h.get("detail"))
        fill.append(f"obligation: {r} @ {hv} — {', '.join(paths) or detail or '-'}")
    b = c.get("binding") or {}
    for hv in ("project", "starter"):
        e = b.get(hv)
        if isinstance(e, dict):
            fill.append(f"binding {hv}: source {e.get('source')} · target {e.get('target')} · tree {e.get('tree')}")
    fill += [f"binding digest: {b.get('digest')}", f"ticket: {title or '?'}"]
    return "\n".join(out + [""] + fill)


def cmd_merge_policy(a):
    rec = json_file(a.record)
    if rec is None:
        raise Unreadable(f"no readable merge policy record at {a.record}")
    print(render_merge_policy(rec, a, ticket_title(a.ticket_json)))


def polityka_scalania(members, mpdir, clones):
    """The would-ask lines of the finish card and their fill-from lines, from each member's record."""
    asks, fill = [], []
    for m in members:
        if m["state"] == "failed":
            continue
        rec = merge_policy_record(mpdir, clones, m)
        labels = would_ask(rec)
        if labels:
            asks.append(f"- #{m['key']} · zapytałaby o: {', '.join(labels)}")
        if rec and rec.get("outcome") in ("blocked", "error"):
            fill.append(f"merge-policy: {m['team']} {rec.get('run')} {rec.get('outcome')} — {rec.get('reason') or '-'}")
    return asks, fill


def label(m, tmap):
    if m["key"].startswith("(") and m["key"].endswith(")"):
        return cell(f"{m['team']} · {m['key'][1:-1]}")
    t = tmap.get((m["team"], m["key"])) or "‹krótki tytuł›"
    return cell(f"{m['team']} · #{m['key']} {t}")


def member_fill(m, tmap):
    s = f"{m['key']}: {m['team']} · {m['outcome']}"
    if m["effect"] is not None:
        s += f" · effect: {m['effect']} · check: {m['check']}"
    if m["end"]:
        s += f" · {m['end']}"
    t = tmap.get((m["team"], m["key"]))
    return s + (f" · title: {t}" if t else "")


def render_start(b, a, tmap):
    pending = [m["key"] for m in b["members"] if m["state"] == "pending"]
    if pending:
        raise NotDue(f"start card not due: pending {' '.join(pending)}")
    started = sum(1 for m in b["members"] if m["state"] == "started")
    out = [f"## ▶️ Start · {started}/{len(b['members'])} · {a.now}", "",
           "| Zespół · zadanie | Co się zmieni | Jak sprawdzisz sam (plan) |", "|---|---|---|"]
    for m in b["members"]:
        if m["state"] == "failed":
            out.append(f"| {label(m, tmap)} | nie wystartowało — {cell(m['fail_reason'])} | — |")
        else:
            eff = cell(m["effect"]) if m["effect"] else "‹jeden obserwowalny efekt›"
            chk = cell(m["check"]) if m["check"] else "‹działanie → oczekiwany wynik›"
            out.append(f"| {label(m, tmap)} | {eff} | {chk} |")
    out += ["", "**Możliwe kolizje:** ‹wspólna reguła lub obszar i numery zadań — przypuszczenie z treści"
            " zadań | na tym etapie żadnej nie widać›", "", "**Od Ciebie teraz:** ‹nic | ta jedna rzecz›",
            "", FILL]
    if b["start"] != "none":
        out.append(f"note: already sent at {b['start']}")
    out += [member_fill(m, tmap) for m in b["members"]]
    return "\n".join(out)


def owner_word(o):
    return "Ciebie" if o == "Operator" else o


def split_owner(batches, m):
    """Who the split-off copy of member m waits on, from its new batch; `‹kto›` when unrecorded."""
    for o in batches:
        if o["id"] == m["end_detail"]:
            for c in o["members"]:
                if c["key"] == m["key"] and c["end_kind"] == "waits":
                    return owner_word(c["waits_owner"])
    return "‹kto›"


def gate_text(g, keys, marks, repos, unmarked):
    name = g.get("gate", "?")
    mk = [sha for k in keys for (gate, sha) in marks.get(k, []) if gate == name]
    if not mk and not unmarked:
        return "nic z tych zmian tu nie trafiło"
    st = g.get("state")
    fixed = {"due": "należą się — ‹kiedy je uruchomisz›", "held": "wstrzymane przez Ciebie od ‹data›",
             "running": "w toku", "red": "czerwone — ‹co padło, prosto›"}
    if st in fixed:
        return fixed[st]
    # A merged member without a mark (a carried batch) may have landed here: neither `nic` nor `przeszły`.
    if unmarked:
        return "nie wiadomo — nie zapisano, dokąd trafiło " + ", ".join(f"#{k}" for k in unmarked)
    if st == "ok":
        repo, base = repos.get(name), g.get("baseline")
        if not repo or not os.path.isdir(repo):
            return f"nie wiadomo — brak repozytorium {name}"
        if base and all(subprocess.run(["git", "-C", repo, "merge-base", "--is-ancestor", s, base],
                                       stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL).returncode == 0
                        for s in mk):
            return "przeszły po tych zmianach"
        return "pełny test jeszcze niewymagany — nie objął jeszcze tych zmian"
    # `unknown` carries no reason and `behind` only its own name: the why is in the gate's `line`
    # (the fill-from block), and a card holds no paths, so it is the Supervisor's cell.
    why = [r for r in g.get("reasons") or [] if r != st]
    return "nie wiadomo — " + ("; ".join(why) or "‹dlaczego, prosto›")


def testy_calosci(text, keys, marks, repos, unmarked):
    """The "Testy całości" cell and its fill-from lines, from `batch-gate.sh due --format json`."""
    try:
        data = json.loads(text) if text else None
    except ValueError:
        data = None
    if not isinstance(data, dict):
        return "ten projekt nie ma testu całości", []
    if data.get("invalid"):
        return "nie wiadomo — zła konfiguracja testu całości", [f"gate config invalid: {data['invalid']}"]
    gates = data.get("gates") or []
    if not gates:
        return "ten projekt nie ma testu całości", []
    parts = [f"{g.get('gate', '?')}: {gate_text(g, keys, marks, repos, unmarked)}" for g in gates]
    fill = [f"gate {g.get('gate')}: state {g.get('state')} · baseline {g.get('baseline')} · "
            f"reasons {'; '.join(g.get('reasons') or []) or '-'} · line {g.get('line') or '-'}" for g in gates]
    if unmarked:
        fill.append("no merge mark: " + " ".join(unmarked))
    return " · ".join(parts), fill


def render_finish(b, a, tmap, batches, marks, pool):
    open_ = [m["key"] for m in b["members"] if not ended(m)]
    if open_:
        raise NotDue(f"finish card not due: not ended {' '.join(open_)}")
    merged = [m["key"] for m in b["members"] if m["end_kind"] == "merged"]
    unmarked = [k for k in merged if not marks.get(k)]
    out = [f"## 🏁 Wynik · {len(merged)}/{len(b['members'])} · {a.now}", "",
           "| Zespół · zadanie | Wynik i różnica wobec startu | Jak sprawdzisz teraz |", "|---|---|---|"]
    for m in b["members"]:
        kind, last = m["end_kind"], "—"
        if m["state"] == "failed":
            res = f"nie wystartowało — {m['fail_reason']}"
        elif kind == "merged":
            res, last = "scalone · ‹rzeczywisty efekt; różnica wobec startu›", "‹działanie → wynik›"
        elif kind == "closed":
            res = f"zamknięte bez scalenia — {m['end_detail']}"
        elif kind == "waits":
            res = f"czeka na {owner_word(m['waits_owner'])} — {m['waits_what'] or '‹co, jedna linia›'}"
        else:
            res = f"czeka na {split_owner(batches, m)} — wydzielone, dalej osobno"
        out.append(f"| {label(m, tmap)} | {cell(res)} | {last} |")
    testy, gfill = testy_calosci(a.gates_json, merged, marks, dict(r.split("=", 1) for r in a.gate_repo),
                                 unmarked)
    decisions = pool_lines(pool, b)
    razem = ("**Razem:** ‹brak wspólnych miejsc | wspólne: ‹obszar› — przeczytane razem, zgodne |"
             " znalezione: ‹jedna linia› — poprawia ‹zespół› | nierozstrzygnięte — ‹dlaczego› |"
             " nie sprawdzono — ‹powód››")
    if decisions:
        razem += ("; ‹jedna klauzula na każdą linię pool: kolejność zmieniona: ‹#a przed #b› — ‹dlaczego› |"
                  " odroczone: ‹#a› → popraw w ‹#b››")
    out += ["", razem, "", f"**Testy całości:** {testy}", ""]
    asks, mfill = polityka_scalania(b["members"], a.merge_policy, a.clone)
    if asks:
        out += ["**Polityka scalania (obserwacja):**"] + asks + [""]
    out += ["**Od Ciebie:** ‹nic | jedna linia na sprawę; wybór przychodzi osobną kartą decyzji›", "", FILL]
    if b["finish"] != "none":
        out.append(f"note: already sent at {b['finish']}")
    out += [member_fill(m, tmap) for m in b["members"]] + gfill + mfill + [f"pool: {p}" for p in decisions]
    return "\n".join(out)


def cmd_batch(a):
    batches, marks, pool = load_plan(a.plan)
    b = find_batch(batches, a.batch, a.plan)
    tmap = titles(a.clone)
    print(render_start(b, a, tmap) if a.verb == "start" else render_finish(b, a, tmap, batches, marks, pool))


# ---- due --------------------------------------------------------------------------------------

def due(a):
    lines = []
    try:
        names = sorted(n for n in os.listdir(a.inbox) if n.endswith(".md"))
    except OSError:
        names = []
    seen = set()  # #619: a decision re-notified (a degraded variant) is still one card
    for n in names:
        try:
            fm, _ = frontmatter(read_text(os.path.join(a.inbox, n)))
        except Unreadable:
            continue
        if fm.get("event") != "decision":
            continue
        sender, ref = fm.get("from", "?"), os.path.basename(fm.get("ref", ""))
        if re.fullmatch(r"d-\d+\.md", ref) and re.fullmatch(r"[a-z0-9-]+", sender):
            d = ref[:-3]
            if (sender, d) in seen:
                continue
            seen.add((sender, d))
            lines.append(f"card due: decision {sender} {d} — bash .claude/lib/team-card.sh decision {sender} {d}")
        else:
            lines.append(f"card due: decision {sender} — {n} (no decision id)")
    try:
        batches, _, _ = load_plan(a.plan)
    except Unreadable:
        batches = []
    for b in batches:
        if b["error"] or not b["id"]:
            continue
        if start_due(b):
            lines.append(f"card due: start {b['id']} — bash .claude/lib/team-card.sh start {b['id']}")
        if finish_due(b):
            lines.append(f"card due: finish {b['id']} — bash .claude/lib/team-card.sh finish {b['id']}")
    if lines:
        print("\n".join(lines))


def main():
    p = argparse.ArgumentParser(prog="team_card.py")
    sub = p.add_subparsers(dest="verb", required=True)
    d = sub.add_parser("decision")
    for k in ("file", "team", "id", "ticket", "ticket-json", "mode", "stages", "running", "reason", "reply"):
        d.add_argument(f"--{k}", required=k in ("file", "team", "id"), default="")
    d.add_argument("--route", choices=("dialog", "relay", "pending"), default="dialog")
    for v in ("start", "finish"):
        s = sub.add_parser(v)
        s.add_argument("--plan", required=True)
        s.add_argument("--batch", required=True)
        s.add_argument("--now", required=True)
        s.add_argument("--clone", action="append", default=[])
        s.add_argument("--gates-json", default="")
        s.add_argument("--gate-repo", action="append", default=[])
        s.add_argument("--merge-policy", default="")
    u = sub.add_parser("due")
    u.add_argument("--inbox", required=True)
    u.add_argument("--plan", required=True)
    mp = sub.add_parser("merge-policy")
    for k in ("record", "team", "ticket", "ticket-json", "pr-url", "pr-url-for", "attempt", "gate-result"):
        mp.add_argument(f"--{k}", required=k in ("record", "team"), default="")
    a = p.parse_args()
    try:
        if a.verb == "decision":
            cmd_decision(a)
        elif a.verb == "merge-policy":
            cmd_merge_policy(a)
        elif a.verb == "due":
            due(a)
        else:
            cmd_batch(a)
    except Unreadable as e:
        print(f"error: {e}", file=sys.stderr)
        return 1
    except NotDue as e:
        print(str(e), file=sys.stderr)
        return 3
    return 0


if __name__ == "__main__":
    sys.exit(main())
