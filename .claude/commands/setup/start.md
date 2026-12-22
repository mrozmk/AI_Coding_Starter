---
description: Guided bootstrap — interview, configure day-one files, prune unused command groups, print the next commands
argument-hint: "[--rerun]"
allowed-tools: Bash(bash .claude/lib/backlog-source.sh:*), Bash(bash .claude/lib/pr-delivery.sh:*), Bash(python3 -I .claude/lib/git_origin.py:*), Bash(node .claude/lib/arch-environments.mjs:*), Bash(node .claude/lib/tracker-history.mjs record:*), Bash(node .claude/lib/tracker-history.mjs threshold:*), Bash(node .claude/lib/jira-search-read.mjs:*)
---

# Setup: Start — the front door of a fresh clone

## Input: $ARGUMENTS

Run once from the repo root right after cloning the starter (greenfield) or after copying `.claude/`, `.agents/`, `CLAUDE.md`, `.env.example`, `.mcp.json` into an existing repo (brownfield). `/prime` is **not** required — this command runs before any project context exists. Pass `--rerun` (or just run it again) to review and change answers; see *Re-run* below.

Three phases, each idempotent: **A — Interview** (writes `.claude/project-profile.json`) → **B — Configure** (day-one files + command pruning) → **C — Route** (prints the next commands; runs nothing).

## Guardrails (absolute — no yield)

- **Never create, edit, read, or even test for `.env`** — no existence check, no `cat`, nothing. `.env` is `deny` (`CLAUDE.md → Security`), and the SessionStart preflight `check-project-deps.sh` already reports its state. This command edits the committed **`.env.example`** contract only and prints the one human command.
- **Never touch `~/.claude/`** (user scope). Same-name shadowing is reported as a warning, never fixed.
- **Never delete without the per-group `AskUserQuestion` confirmation** in Phase B step 7, and never delete a group whose reference inventory has an unclassifiable hit.
- **Never auto-run the routed commands** — Phase C prints a list.
- **`custom` workflow is not offered.** A user whose answer fits none of the three presets is told to run `/setup:create-CLAUDE_MD` for its custom flow after this command.
- Re-enabling a pruned group is refused (see *Re-run*).

Every detection probe below follows the Probe Convention (`.agents/memory/index.md`): rooted at an always-present directory or guarded with `|| echo`, so it exits `0` when nothing matches.

---

## Phase A — Interview

### A.1 Detect defaults (never ask what the repo already says)

Run these probes and keep the results for the screens:

```bash
python3 -I .claude/lib/git_origin.py parse --origin || echo "(no remote or not a git address)"   # host, port, path, transport, kind and the redacted display — never the raw URL
git symbolic-ref refs/remotes/origin/HEAD 2>/dev/null || echo "(no origin HEAD)"
git branch --list 2>/dev/null || echo "(no branches)"
rg --files 2>/dev/null | wc -l          # rg skips .claude/ and .agents/ (hidden) — counts only project files
find . -maxdepth 1 -name '.mcp.json' -exec jq -r '.mcpServers | keys[]' {} \; 2>/dev/null || echo "(no .mcp.json or jq)"
command -v codex >/dev/null 2>&1 && echo "codex: installed (informational only)" || echo "codex: not on this machine (informational only)"
find "$HOME/.claude/commands" -maxdepth 2 -name '*.md' 2>/dev/null | sed "s|$HOME/.claude/commands/||" || true
find . -maxdepth 2 -name 'project-profile.json' -path './.claude/*' 2>/dev/null || true
```

Derived facts:

- **`git_host`** from the parse's `kind`: a public host → `github` / `bitbucket` / `gitlab` (github.com, bitbucket.org, gitlab.com); Azure DevOps → offered on Q2 as Azure DevOps (`git_host: azure-devops`, no `git_web`); any other host → asked on Q2 (never guessed from the host name); no remote → `none`. Show the origin only as the parse's `display` (user info removed).
- **`mode`**: project file count (`rg --files | wc -l`, harness dirs excluded by `rg`'s hidden-dir rule) ≥ 50 → `brownfield`, else `greenfield` — the same threshold `/setup:map-codebase` uses (`map-codebase.md:19`). Shown for confirmation in Q1, never silently applied.
- **Workflow hint**: `develop` present → suggest (c); `origin/HEAD` = `main`/`master` with no `develop` → suggest (b) when a remote exists, (a) when it does not.
- **User-scope shadowing**: every file under `~/.claude/commands/` whose relative path matches a file under `.claude/commands/` (e.g. `pr-create.md`, `start-task.md`) **overrides the repo version** for this machine. Print one warning line per match: `⚠️ ~/.claude/commands/<path> shadows the repo command — the repo version will not run on this machine until you remove or rename the user-scope file.` Warn only.
- **Existing profile** → jump to *Re-run* before any screen.

### A.2 Screens

Ask with `AskUserQuestion`, one call per screen, the detected value pre-selected and marked **(Recommended)**. The copy below is the **approved wording** — ship it verbatim. Screen 0 is bilingual; every later screen renders in the language chosen on Screen 0 (English column is a 1:1 translation). `app_surface` is **not asked on a first run** — an existing value (from `/architect`) is kept, else `unknown`; `--rerun` asks while it is still `unknown` (*Re-run*).

Shaping rule: 3 screens, ≤4 questions each — yields only when a detected value is wrong and the user asks to change it (then re-ask that one question, nothing else). Screen 2's Q8, Q9 and — for brownfield with Jira in use — Q11 share its one unconditional follow-up call, with the GitLab-only Q10 at most four questions (the main call already holds four questions, the tool's maximum). Q12 and Q13 (the solo PR keys) are their own follow-up call after Screen 1, asked only as the resolver's `setup` op says.

**Screen 0 — Język / Language**

0. **W jakim języku mam z Tobą rozmawiać? / Which language should I talk to you in?**
   Polski · English
   *Dotyczy tylko rozmowy ze mną. Kod, commity i komentarze zawsze po angielsku. / Only our conversation. Code, commits and comments stay in English.* → `language` (`pl` | `en`)

**Screen 1 — Gdzie jest projekt / Where the project lives**

1. **Czy to nowy projekt, czy istniejący kod?** / **Is this a new project or existing code?**
   *Wykryłem: <nowy (N plików, brak kodu aplikacji) | istniejący (N plików)>.* / *Detected: …*
   Nowy — zaczynamy od pustego repo · Istniejący — jest już kod, który ktoś napisał / New — we start from an empty repo · Existing — there is code someone already wrote
   *Od tego zależy, czy najpierw piszemy opis produktu (PRD), czy najpierw czytam Twój kod.* / *This decides whether we write the product description (PRD) first, or I read your code first.* → `mode`
2. **Gdzie jest hostowane repozytorium?** / **Where is the repository hosted?**
   *Wykryłem z `origin`: <host>.* / *Detected from `origin`: …*
   GitHub · Bitbucket · GitLab · Jeszcze nigdzie / Nowhere yet
   *Potrzebne do: linków do Pull Requestów i narzędzia do czytania komentarzy z review. "Jeszcze nigdzie" niczego nie psuje — wrócisz tu po `git remote add`.* / *Needed for: Pull Request links and the review-comment tool. "Nowhere yet" breaks nothing — come back after `git remote add`.* → `git_host`

   **Azure DevOps origin** (the parse's `kind` is `azure-devops`): the options become
   Azure DevOps (Recommended) · GitHub · Bitbucket · GitLab
   — no *Nowhere yet* (an origin exists); *Azure DevOps* → `azure-devops` (no `git_web`, no web-address follow-up).

   **Unknown host** (the parse's `kind` is null — not github.com, bitbucket.org, gitlab.com or Azure DevOps): the options become
   GitLab (self-hosted) · Bitbucket Data Center · Inna platforma (np. GitHub Enterprise) / Another platform (e.g. GitHub Enterprise) · Jeszcze nigdzie / Nowhere yet
   — *GitLab (self-hosted)* is marked (Recommended) only when the host name contains `gitlab`; nothing is preselected otherwise. *Another platform* carries the description *Linki do PR otworzysz ręcznie; /pr-comments dla GitHub Enterprise potrzebuje GITHUB_API_URL.* / */pr-comments then needs GITHUB_API_URL for GitHub Enterprise; PR links are opened by hand.* → `gitlab` | `bitbucket-dc` | `other` | `none`

   **Web-address follow-up** (its own `AskUserQuestion` call after Screen 1 — Screen 1 already holds four questions): for a GitLab or Bitbucket Data Center kind the web address is asked unless the origin is HTTPS without an explicit port — so it is asked for an SSH/scp, `http://` or `git://` origin and for any explicit port; for a port-less HTTPS origin it is derived (`https://<host>`) without a question.
   **Pod jakim adresem otwierasz <host> w przeglądarce?** / **At what address do you open <host> in the browser?**
   `https://<host>` (plus the origin's explicit HTTPS port, when it carries one) (Recommended) · free text
   *Wpisz sam adres: schemat, host i port. Bez ścieżki i bez loginu.* / *Type the address only: scheme, host and port. No path, no login.* — the answer is normalised to scheme + host + port; a path, a query or user info is refused and the question asked again; `http` is accepted with the note *PR comments will not send a token over http.* → `git_web`
3. **Jak kod trafia do głównej gałęzi?** / **How does code reach the main branch?**
   *Wykryłem: <branches>.* / *Detected: …*
   (a) Pushuję prosto na `main` — pracuję sam lub w małym zespole / I push straight to `main` — solo or a small team
   (b) Przez Pull Request, który ktoś zatwierdza / Through a Pull Request someone approves
   (c) Mamy `develop` + gałęzie release (GitFlow) / We have `develop` + release branches (GitFlow)
   *Od tego zależy, z której gałęzi zaczynam nową pracę i dokąd ją kieruję. Przykład: przy (b) każde zadanie dostaje gałąź `feat/nazwa` i PR do `main`.* / *This decides which branch new work starts from and where it goes. Example: with (b) every task gets a `feat/name` branch and a PR to `main`.* → `workflow` (a = `trunk` + `pr_required=false`, b = `feature-branch`, c = `gitflow`)

   **PR follow-up (Q12, Q13)** — its own `AskUserQuestion` call after Screen 1 and the web-address follow-up, before Screen 2. Whether it is asked, and what a recorded value does, comes from the resolver, never from prose: run `bash .claude/lib/pr-delivery.sh setup --pr-required <Q3: a → false, b/c → true> --pr-commands <the derived commands.pr> --provider <effective>`. The effective provider is the one the PR commands use: `teams.pr_provider` when the profile keeps a `teams` block (its `none` → `none`, the PR layer off); else the Q2 answer (`github` · `azure-devops` · `gitlab` · `bitbucket` · `bitbucket-dc` · `other`). "Nowhere yet" is not the PR layer off: a Q2 answer `none` falls back to the origin's kind from `python3 -I .claude/lib/git_origin.py parse --origin` (its `kind`; null, or no origin (exit 3) → `none`) — the `/pr-merge` `## Provider` rule. `applies=no` → no question; Screen 3 shows "not asked — <reason>". `applies=yes` → ask each key the op prints as `ask`; a `keep <bool>` key is shown, not asked (with no `ask` key there is no call). Setup never reads or copies `.claude/pr.local.json`.
12. **Kto otwiera PR w pracy solo?** / **Who opens a solo PR?**
   Agent, po podglądzie i Create · Deweloper (link i tekst) / Agent, after the preview and Create · Developer (link and text)
   *Agent otwiera PR Twoim loginem CLI po podglądzie i Create — albo, z Q14, po samym podglądzie. Każdy deweloper może to zmienić u siebie w `.claude/pr.local.json`.* / *The agent opens it with your CLI login after the preview and Create — or, with Q14, after the preview alone. Any developer can change this on their clone in `.claude/pr.local.json`.* → `workflow.pr_open` (`false` | `true`); *Agent* is (Recommended) unless a recorded value.
13. **Kto scala gotowy PR w pracy solo?** / **Who merges a ready solo PR?**
   Agent, po utworzeniu i wymaganych checkach · Deweloper (`/pr-merge` na żądanie) / Agent, after creation and the required checks · Developer (`/pr-merge` on request)
   *Agent: po odpowiedzi „Create and merge after checks” (albo, z Q14, po utworzeniu bez pytania) sesja uruchamia `/pr-merge`, który czeka na wymagane checki i nigdy ich nie omija; host wymagający zatwierdzenia przez kogoś innego zatrzyma go tam. Zespoły AI ignorują obie odpowiedzi.* / *Agent: after the answer "Create and merge after checks" (or, with Q14, after the unasked create) the session runs `/pr-merge`, which waits for the required checks and never bypasses them; a host that requires someone else's approval stops it there. AI teams ignore both answers.* → `workflow.solo_merge` (`false` | `true`); *Agent* is (Recommended) unless a recorded value.

   **Q14 follow-up** — after Q12 and Q13, its own `AskUserQuestion` call: run `bash .claude/lib/pr-delivery.sh setup --pr-required <as above> --pr-commands <as above> --provider <as above> --pr-open <Q12 outcome> --solo-merge <Q13 outcome>` (outcome = the answer, or the `keep` value the first call printed). It prints `pr_open_unasked=`: `ask` → Q14; `keep <bool>` → shown, not asked; `drop` or `pending` → no question.
14. **Czy agent ma otwierać PR bez pytania Create?** / **Should the agent open solo PRs without the Create question?**
   Nie — pokaż szkic i zapytaj (Recommended) · Tak — pokaż szkic i otwórz od razu / No — show the draft and ask · Yes — show the draft and open at once
   *Publikacja od razu powiadamia recenzentów. Przy scalaniu przez agenta sesja od razu uruchamia `/pr-merge`, który idzie ścieżką hosta — czeka na wymagane checki i zatwierdzenia albo się na nich zatrzymuje, nigdy ich nie omija; Azure DevOps bez samozatwierdzania zatrzyma się na trwającej polityce. Deweloper może to wyłączyć u siebie w `.claude/pr.local.json`, nigdy włączyć. Liczy się dopiero, gdy profil z tą wartością jest scalony na Trunku — PR, który ją dodaje, nadal pyta. Nie zmienia żadnego pytania o uprawnienia.* / *Publication notifies reviewers at once. With the agent merging, the session invokes `/pr-merge` at once, which follows its host's flow — it waits for or stops on required checks and approvals and never bypasses them; Azure DevOps without self-approval stops on a running policy. A developer may switch it off in `.claude/pr.local.json`, never on. It counts once the profile carrying it is merged on the Trunk — the PR that adds it still asks; it changes no permission prompt.* → `workflow.pr_open_unasked` (`false` | `true`); *No* is (Recommended) unless a recorded value.

**Screen 2 — Narzędzia zespołu / Team tools**

4. **Gdzie śledzicie zadania?** / **Where do you track tasks?**
   Jira · GitHub issues · Brak zewnętrznego trackera / Jira · GitHub issues · No external tracker
   *Jira: będziesz potrzebować adresu Jira (np. `https://firma.atlassian.net`), maila logowania i tokenu API (podam link). GitHub issues: zadania to issues repozytorium, opcjonalnie z tablicą GitHub Project; potrzebny jest zalogowany `gh`. Brak zewnętrznego trackera: zadania nie żyją w żadnym zewnętrznym narzędziu; kto prowadzi plan, pytam osobno (Q9). Poza Jira komendy Jira usuwam.* / *Jira: you will need the Jira URL (e.g. `https://acme.atlassian.net`), your login email and an API token (I will give the link). GitHub issues: tasks are the repo's issues, optionally on a GitHub Project board; needs a logged-in `gh`. No external tracker: tasks live in no external tool; who owns the plan is asked separately (Q9). Unless you pick Jira, the Jira commands are removed.* → `tracker` (`jira` | `github` | `none`)
   **GitHub only — follow-ups, in this order:**
   - **Repo:** `owner/repo`, default = `origin` when it is a github.com remote → `github.repo`.
   - **Project:** "Czy issues są na tablicy GitHub Project? / Are the issues on a GitHub Project board?" — the owner and number (from the board URL `…/users|orgs/<owner>/projects/<n>`), or **Bez Projectu / No Project**, which is a valid answer: the status moves are then skipped, never an error. With a Project, read `project_id` via `gh project view <n> --owner <o> --format json --jq .id` and the Status field via `gh project field-list <n> --owner <o> --format json`; show its options and let the user pick the one for `started` and the one for `delivered` → `github.project_owner`, `.project_number`, `.project_id`, `.status_field_id`, `.status_options.started|delivered`. A `gh` call that fails → say which, and offer **No Project** or a stop; never write half a Project.
   **QA pool (Jira or GitHub, skippable):** "Który status oznacza 'czeka na QA'? / Which status means 'waiting for QA'?" — GitHub with a Project: the Status options (`gh project field-list <n> --owner <owner> --format json`); Jira or no Project: free text; **Pomiń / Skip** = asked on the first `/qa-verify` pool run → `qa.pool_status`. *Ustaw go tylko, gdy ktoś czyta tę kolejkę po merge'u (osoba QA albo Supervisor w punkcie wsadowym). Bez niego nic nie jest oznaczane do kolejki; z nim czy bez niego otwarte punkty weryfikacji rozstrzyga TeamLead przebiegu (praca zespołowa) albo autor sesji (solo), a do Ciebie trafia tylko to, czego nie rozstrzygną. Pomiń przy ponownym uruchomieniu zachowuje istniejącą wartość.* / *Set it only when someone reads that queue after the merge (a QA person, or the Supervisor at a batch point). Without it nothing is marked for a queue; with or without it the open verification items are decided by the run's TeamLead (team runs) or by the session's author (solo), and only what they cannot settle reaches you. Skip on a rerun keeps an existing value.*
   **Jira started status (Jira only, skippable):** "Który status Jira oznacza 'w toku'? / Which Jira status means 'started'?" — free text; **Pomiń / Skip** = asked on the first `/start-team` / `/start-task` (the start's claim transitions a won ticket to it) → `jira.started_status`.
5. **Czy dokumentację piszecie w Confluence?** / **Do you write docs in Confluence?**
   Tak · Nie / Yes · No
   *Ten sam token co do Jira. Jeśli nie: usuwam komendę `/confluence`.* / *Same token as Jira. If no: the `/confluence` command is removed.* → `confluence`
6. **Czy zespół używa Codex do drugiej opinii?** / **Does the team use Codex for a second opinion?**
   *Na tym komputerze: <zainstalowany | brak> — tylko informacja.* / *On this machine: <installed | absent> — informational only.*
   Tak · Nie / Yes · No
   *Codex to drugie AI, które sprawdza plany i kod. Pytam o zespół, bo ta odpowiedź trafia do wspólnego pliku. Jeśli nie: usuwam `/codex-review`, reszta pomija Codex sama.* / *Codex is a second AI that checks plans and code. I ask about the team because this answer goes into a shared file. If no: `/codex-review` is removed; everything else skips Codex on its own.* → `codex`, `commands.codex`
7. **Czy Supervisor ma sam mergować zaakceptowane PR-y zespołów AI?** / **Should the Supervisor merge accepted AI-team PRs on its own?**
   Automatycznie (Recommended) · Potwierdzam każdy merge · Automatycznie, z polityką merge'a / Automatically (Recommended) · I confirm each merge · Automatically, with a merge policy
   *Dotyczy tylko równoległych zespołów AI (`/setup:teams`). Potwierdzam: kroki `team-merge-check.sh`, `team-integrate.sh`, `team-integrate-lock.sh` i `team-starter-land.sh` czekają na Twoje kliknięcie (reguły `ask`). Automatycznie: te cztery reguły znikają z `.claude/settings.json` — także dla ról w klonach zespołów. Merge w Azure DevOps (`/pr-merge`) i decyzja Supervisora o auto-merge ich nie czytają. Z polityką: jak Automatycznie, a do tego polityka merge'a `teams.policy.merge` w trybie `observe` z domyślnymi regułami — przed każdym merge'em Supervisor zapisuje, które reguły by go zatrzymały; nic jeszcze nie blokuje. Tryb zmienisz przez `/setup:teams --rerun`.* / *Only for the parallel AI teams (`/setup:teams`). I confirm: the `team-merge-check.sh`, `team-integrate.sh`, `team-integrate-lock.sh` and `team-starter-land.sh` steps wait for your click (`ask` rules). Automatically: those four rules are removed from `.claude/settings.json` — for the roles in the team clones too. The Azure DevOps merge (`/pr-merge`) and the Supervisor's auto-merge decision do not read them. With a merge policy: as Automatically, plus the merge policy `teams.policy.merge` in `observe` with the default rules — before each merge the Supervisor records which rules would have stopped it; nothing blocks yet. Change the mode with `/setup:teams --rerun`.* → `workflow.team_merge` (`confirm` | `auto` | `policy`)

   **Asked as one call after Q4–Q7 (Q8, Q9, for a GitLab platform Q10, and for brownfield with Jira in use Q11):**
8. **Czy przypominać, kiedy trzeba uruchomić komendy porządkowe?** / **Remind you when upkeep commands are due?**
   Tak, domyślne progi (Recommended) · Nie / Yes, default thresholds (Recommended) · No
   *`/prime` i `/tasks-status` pokażą linię, gdy `/maintain:refresh-brief`, `/maintain:cleanup-workflow` albo `/architecture-review` jest do zrobienia — liczone z historii git, nic nie uruchamia się samo. Progi zmienisz w `.claude/project-profile.json` → `upkeep`.* / *`/prime` and `/tasks-status` show a line when `/maintain:refresh-brief`, `/maintain:cleanup-workflow` or `/architecture-review` is due — counted from git history, nothing runs by itself. Change the thresholds in `.claude/project-profile.json` → `upkeep`.* → `upkeep`
9. **Kto prowadzi plan pracy?** / **Who owns the work plan?**
   Tracker · Lokalny backlog · Brak planu / Tracker · The local backlog · No plan
   *Tracker: zadania i ich kolejność żyją w Jira albo GitHub issues; nie buduję lokalnego backlogu. Lokalny backlog: plan prowadzimy w `.agents/backlog.md`, budowanym z PRD; tracker co najwyżej go odzwierciedla (`/jira sync`, `/github-sync`). Brak planu: zadania przychodzą ad hoc, bez backlogu. Odpowiedź zapisuję w profilu projektu.* / *Tracker: the tasks and their order live in Jira or GitHub issues; I build no local backlog. The local backlog: the plan lives in `.agents/backlog.md`, built from the PRD; the tracker at most mirrors it (`/jira sync`, `/github-sync`). No plan: tasks arrive ad hoc, with no backlog. I record the answer in the project profile.* → `workflow.backlog_source` (`tracker` | `local` | `none`)
   Before asking, run `bash .claude/lib/backlog-source.sh recommend --mode <Q1 answer> --tracker <the effective tracker after this run: the Q4 answer, or teams.tracker when the profile keeps a teams block>`. Mark its `recommended` **(Recommended)**; leave out *Tracker* when `options` lacks it; when `evidence` is not `none`, print its text under the question. The answer is always explicit — nothing is written from the recommendation alone.
10. **GitLab only** — asked in the same call when the platform is GitLab (Q2 *GitLab* or *GitLab (self-hosted)*) and the profile has no `teams.gitlab` (that block wins whole, so a top-level answer would be ignored):
   **Jak zespoły AI mergują w GitLabie?** / **How do the AI teams merge on GitLab?**
   Push (Recommended) · Fast-forward na hoście / Host fast-forward
   *Push: Integrator wypycha przetestowany merge commit. Wymaga: konto robocze może pushować na chronioną gałąź docelową. Fast-forward na hoście: GitLab przesuwa gałąź docelową na przypiętą głowę źródła; reguły MR (pipeline, zatwierdzenia) obowiązują. Wymaga: metoda merge projektu Fast-forward merge.* / *Push: The integrator pushes the tested merge commit. Needs: the working account may push to the protected target branch. Host fast-forward: GitLab fast-forwards the target to the pinned source head; the MR rules (pipeline, approvals) apply. Needs: the project's merge method is Fast-forward merge.* → `gitlab.merge_mode` (`push` | `host-ff`)
11. **Brownfield with Jira in use only** — asked in the same call:
   **Które projekty Jira trzymają historię klienta?** / **Which Jira projects hold the client's history?**
   <recorded scope | jira.project> (Recommended) · Nie wiem jeszcze — pomiń liczenie / Not known yet — skip the count
   *Policzę każdy projekt we wszystkich statusach i typach; od 500 zgłoszeń indeks historii jest wymagany. Nic tu nie importuję. Inne klucze wpisz w Inne, po przecinku.* / *I count each project in every status and type; from 500 issues the history index is required. Nothing is imported here. Type other keys through Other, comma-separated.* → the scope of step 10 (keys checked against `^[A-Z][A-Z0-9_]*$`, the `JIRA_PROJECT_KEY_SOURCE` export of `.claude/lib/backlog-check.mjs`; an invalid key is asked again)
   The Recommended option is the record's `scope.jira_projects` (`.agents/tracker-history.json`) when present, else `jira.project` from the profile, else only the skip option and Other.

**Screen 3 — Podsumowanie / Summary** — after A.3 derivation, before Phase B. One table: **co utworzę / will create** · **co usunę / will remove** (files per disabled group) · **co musisz zrobić ręcznie / manual steps** (`cp .env.example .env`, keys to fill, restart; the LSP activation gate from step 6b, when a manifest is present; the step 9 restart and commit + push for the team clones, when it changes the settings; the `teams` compatibility notes from A.3, when any). One row **Merge policy mode**: the mode in the prepared `candidate.json` (A.3) — `observe` · `enforce` · `off` · `absent`, or `pending — /setup:teams writes observe when it installs the team layer` (Q7 `policy` without a `teams` block; with no profile yet the row comes from the Q7 answer: that `pending` line for `policy`, `absent` otherwise). Whenever the profile has a `teams` object or Q7 is `policy`, add the manual step "switch the mode with `/setup:teams --rerun` → *Merge policy mode* (`enforce` stops a merge on a rule hit until the Operator answers its `merge-<n>` card); commit and push the profile — the evaluator reads it from `origin/<trunk>`". One row **Solo PR path**: the path the written `workflow.pr_open` / `workflow.solo_merge` give — `prepare` (both off) · `open` (opening on) · `open-merge` (both on) · `merge-deferred` (merge on, opening off) — or `not asked — <reason>` from the `setup` op, with `, no question` appended when the derived `workflow.pr_open_unasked` is `true`; the project values, never a developer's `.claude/pr.local.json`. **Recompute:** a Q2, Q3, `teams`, Q12 or Q13 change on Screen 3 re-runs the first `setup` op call before the next prepare and asks a newly `ask` key (the Q4 → Q9 precedent); `applies=no` there is final for all three keys (Q12, Q13 and Q14 `drop`, and the interview's Q14 answer or kept value is discarded) and the second call is not run; the second call (`--pr-open`/`--solo-merge`) runs only with two resolved booleans. The profile is not written before **Approve and run**, so the second call keeps printing `keep <b>` for a recorded value — the interview's own state decides instead: a second call that prints `drop` discards any Q14 answer and any kept Q14 value of this interview (nothing is derived); when a later change makes the second call print `keep <b>` or `ask` again after such a discard, Q14 is **asked** (the recorded value shown as the current answer), never silently kept. One row **Plan owner**: the `workflow.backlog_source` value to be written. When the profile exists and that value differs from the current one (`bash .claude/lib/backlog-source.sh show` → `backlog_source`: a recorded value, `unset`, or an invalid one), run `bash .claude/lib/backlog-source.sh effect --to <value>` and show its lines in the row (mapped Epics and Tasks, open team runs), followed by "nothing is imported, written to the tracker or deleted". Approve and run is the only gate. After every Q4 change on Screen 3, run recommend again with the new effective tracker: a Q9 answer that is no longer in `options` (e.g. `tracker` after Q4 became `none` without a kept `teams.tracker`) is asked again before the candidate is prepared. One row **Team merge mode** for a GitLab platform: the effective value — `teams.gitlab.merge_mode` when that block exists (then add the manual step "change the team merge mode with `/setup:teams --rerun`"), else the Q10 answer; when `teams.pr_provider` is `gitlab`, the profile has no `teams.gitlab` and the platform is no longer GitLab, the top-level `gitlab` block is kept and the manual step is "change `teams.pr_provider` with `/setup:teams`". A Q2 change re-asks the web-address follow-up and, for a GitLab platform without `teams.gitlab`, Q10 before the next prepare (the Q4 → Q9 precedent). A Q1 or Q4 change on Screen 3 recomputes brownfield with Jira in use (A.3): it now holds and Q11 has no answer → Q11 is asked before the next prepare; it no longer holds → the Q11 answer is dropped and step 10 reports skipped. Options: **Zatwierdź i wykonaj / Approve and run** · **Zmień coś / Change something** (→ re-ask the named question only). No new facts are collected here.

### A.3 Derive the profile

Expand the answers into `.claude/project-profile.json` (schema and field docs: `.claude/project-profile.json.example`).

- `workflow.*` from the preset via the table in `.claude/commands/setup/create-CLAUDE_MD.md → Identify Git Workflow` (the six-field expansion; reference it, do not copy it).
- **`branch_pattern` from the interview**: `tracker=jira` → `<type>/<KEY>-<slug>`, `tracker=github` → `<type>/<n>-<slug>` (the issue number, the shape team branches use), `none` → `<type>/<slug>`. Never use the file-presence predicate in `create-CLAUDE_MD` — the Jira skill exists in every fresh clone, pruning comes later.
- **Direct-push override** (`pr_required=false`): after expansion set `pr_dest` = `commit on <trunk> or short-lived branches merged locally — no PR`, `protected` = `[]`, `merge` = `ff`. The `### Branch model` block gets the same values, so no consumer ever sees a PR destination the user did not choose.
- `github` (only for `tracker=github`): the Q4 follow-ups — `repo`, plus the six Project fields or none of them (No Project). It is the one github block of the profile: the team layer reads it too when `teams.github` is absent.
- `qa.pool_status` = the Q4 QA-pool answer; skipped → not written (an existing value is kept by the merge rule).
- `jira.started_status` = the Q4 answer; skipped → not written (an existing value is kept by the merge rule). It is merged into the `jira` object after the merge below (`.jira = ((.jira // {}) + {started_status: $s})`), so `estimates` and `commit_drafts` stay; for an existing profile that merge happens inside the profile-write block below (`JIRA_STARTED`), so the preview already holds it.
- `app_surface` = **the answer given in this rerun** to the app-surface question (*Re-run*) when one was given, else the profile's existing value when present (`/architect` writes it from the published stack), else `unknown` (keeps all QA tooling; `/setup:create-CLAUDE_MD` detects it from the stack later). So the merge below never overwrites `/architect`'s value, and an `unknown → web` answer is written and read by step 5 in the same run.
- `commands`: `pr` = `git_host != none || <user keeps PR tooling>` (with `git_host=none` recommend **keep**), `jira` = **Jira in use** (below), `confluence`, `codex` = the Screen 2 answer, `qa_runtime_ui` = `true` when `app_surface` is `unknown` or `web`, else `false`, `herdr` = the profile's existing `commands.herdr` when the key is present, else `true` (no question: `/maintain:sync-herdr-kit` is a no-op without a Herdr app home, and a plain derived `true` would overwrite a project's `false` through the merge below).
- **Jira in use** = `tracker == jira`, or the profile keeps a `teams` block with `teams.tracker == jira`. `commands.jira`, the step 1 Jira block and the step 2 `atlassian` removal key on it — never on the Q4 answer alone — so a kept `teams.tracker=jira` keeps the Jira tooling until the two tracker answers agree.
- `git_host` + `git_web` are one result, derived together from Q2 and its web-address follow-up: `git_web` = `{"scheme", "host", "port"}` for `github` / `bitbucket` / `gitlab` / `bitbucket-dc` (a public host → `https`, that host, `null`; a port-less HTTPS origin → derived from it; otherwise the follow-up answer), never for `other` or `none` (and not for Azure DevOps). The profile-write block removes a recorded `git_web` the derived keys lack, so a change to `none` or `other` drops it and a new host replaces it.
- `gitlab` is derived with `git_host` and `git_web` as one result, for a GitLab platform only: `{"web": <the derived git_web>, "project": <python3 -I .claude/lib/git_origin.py resolve → path>, "merge_mode": <the Q10 answer>}` — no `merge_mode` key when Q10 was not asked (the profile has `teams.gitlab`). The profile-write block keeps a recorded `project_id` while `web` and `project` are unchanged and a recorded `merge_mode` the derivation omits; it removes the top-level `gitlab` when the derived keys lack it, unless a kept team still reads it (`teams.pr_provider: gitlab` without `teams.gitlab`).
- A kept Platform answer copies the recorded git_host and git_web into the derived keys (on a rerun), so the removal rule never drops an address the user kept — except the legacy case in *Re-run*.
- `workflow.team_merge` = the Q7 answer (`confirm` | `auto` | `policy`).
- `workflow.pr_open` = the Q12 answer, or the `keep` value the `setup` op printed; `workflow.solo_merge` = the Q13 answer, or its `keep` value; `workflow.pr_open_unasked` = the Q14 answer, or its `keep` value — its `drop` or `pending` derives nothing, unconditionally. `drop` (the questions do not apply: direct push, pruned PR commands, the PR layer off or an unsupported host) → neither is derived, so the owned-key rule below removes a recorded value and a later return to PRs asks again. Setup never reads or copies `.claude/pr.local.json`; Screen 3 shows the project values.
- `workflow.backlog_source` = the Q9 answer, in both entry paths (the fresh-write block and the profile-write block). A legacy profile whose user picks **Leave unset (legacy)** → not derived, so not written. Its only writer is this command; `/setup:teams` never writes it.
- `upkeep` = the Q8 answer: **Yes** + an existing `upkeep` object → that object, unchanged; **Yes** + absent or `false` → `{"cleanup_workflow": {"commits": 200, "min_days": 14}, "architecture_review": {"feat_commits": 40, "min_days": 14, "repo": ""}, "refresh_brief": true}`; **No** → `false`. It goes through the merge below like any derived top-level key.

Show the full profile and the `commands.*` manifest on Screen 3. Write the file only after **Approve and run**. No profile yet → write `schema` plus the derived keys with the fresh-write block below (`D=<derived keys JSON file> bash <the block saved to a temp file in .claude/>`, after **Approve and run**). An existing profile → merge with `jq` (the profile-write block below — temp files in `.claude/`, then one move over the profile): each derived top-level key replaces its value, `commands` and `workflow` are merged key by key, every key A.3 does not derive is kept (`teams` from `/setup:teams`, `ba`, `status_report`, `jira`, `commands.ba`, `workflow.tracker_comments` and the other opt-ins the example documents), and A.3 never deletes a key it does not own. The `workflow` keys A.3 owns — `preset pr_required trunk integration branch_types branch_pattern pr_dest protected merge team_merge backlog_source pr_open solo_merge pr_open_unasked` — are dropped first when the new derivation omits them, so a Q3 change from (a) leaves no stale `pr_required: false` / `merge: ff` behind. `gitlab` is replaced as one result except a recorded `project_id` (kept while `web` and `project` are unchanged, compared through the one normalisation `gl_web_norm` of `.claude/lib/team-profile.sh`) and a recorded `merge_mode` the derivation omits; removed when the derived keys lack it, unless a kept team still reads it. With the derived keys in `$d` and that list in `$own`, the merge program is the one in the block below. Why: a fresh write drops the `teams` block, and step 9 then skips a changed Q7.

```bash
# setup-start:profile-fresh
# D=<derived JSON file> → creates .claude/project-profile.json = {"schema": 1} + the derived keys; never replaces an existing profile.
set -u
P=.claude/project-profile.json
[ ! -e "$P" ] || { echo "a profile exists — use the profile-write block" >&2; exit 2; }
T="$(mktemp .claude/.profile-fresh.XXXXXX)" || exit 1
jq -n --argjson d "$(cat "$D")" '{schema: 1} + $d' > "$T" || { rm -f "$T"; exit 1; }
if ln "$T" "$P" 2>/dev/null; then rm -f "$T"; else rm -f "$T"; echo "a profile appeared meanwhile — nothing written; use the profile-write block" >&2; exit 2; fi
```

For an existing profile only (no profile yet → the fresh-write block above): save the block to a temp file in `.claude/` and run it from the repo root, with the derived keys written to a JSON file: `STEP=prepare D=<derived keys JSON file> OWN='<the owned list as a JSON array>' JIRA_STARTED=<the Q4 Jira answer, empty when skipped> bash <that file>` before Screen 3 — it prints a private dir; render Screen 3 from its `candidate.json` (the profile is untouched) — then `STEP=commit DIR=<that dir> bash <that file>` after **Approve and run**. On **Change something** remove the dir and prepare again after the changed answer.

```bash
# setup-start:profile-write
# STEP=prepare D=<derived JSON file> OWN=<owned workflow keys, JSON array> [JIRA_STARTED=<status>]
#   → prints the dir holding candidate.json (and source.json, the profile it was built from).
# STEP=commit DIR=<that dir> → moves the candidate over the profile unless the profile changed since.
set -u
P=.claude/project-profile.json
T=.claude/commands/setup/teams.md
case "${STEP:-}" in
prepare)
  W="$(mktemp -d .claude/.profile-write.XXXXXX)" || exit 1
  fail() { rm -rf "$W"; exit "${1:-1}"; }
  # Core (every project has it): TEAM_GL_WEB_NORM, the one GitLab address normalisation.
  source .claude/lib/team-profile.sh || fail
  cp "$P" "$W/source.json" || fail
  prev="$(jq -r '.workflow.team_merge // ""' "$W/source.json")" || fail
  jq --argjson d "$(cat "$D")" --argjson own "$OWN" "$TEAM_GL_WEB_NORM"' . as $p | $p + ($d | del(.workflow, .commands)) | .commands = (($p.commands // {}) + $d.commands) | .workflow = ((($p.workflow // {}) | with_entries(select(.key as $k | $own | index($k) | not))) + $d.workflow) | if ($d | has("git_web")) then . else del(.git_web) end | if ($d | has("gitlab")) then .gitlab = ((if ($p.gitlab | type) == "object" then $p.gitlab else {} end) as $o | (if (($o.web | gl_web_norm) == ($d.gitlab.web | gl_web_norm) and $o.project == $d.gitlab.project and ($o | has("project_id"))) then {project_id: $o.project_id} else {} end) + (if ($d.gitlab | has("merge_mode")) or ($o | has("merge_mode") | not) then {} else {merge_mode: $o.merge_mode} end) + $d.gitlab) elif (($p.teams.pr_provider // "") == "gitlab" and (($p.teams.gitlab | type) != "object")) then . else del(.gitlab) end' "$W/source.json" > "$W/merged.json" || fail
  # A kept teams.gitlab and a changed git_web of a GitLab platform would be two addresses.
  if ! jq -e "$TEAM_GL_WEB_NORM"' (.teams.gitlab | type) != "object" or (.git_web | type) != "object" or .git_host != "gitlab" or ((.git_web | gl_web_norm) == (.teams.gitlab.web | gl_web_norm))' "$W/merged.json" > /dev/null; then
    u='"\(.scheme)://\(.host)\(if .port == null then "" else ":\(.port)" end)"'
    echo "git_web $(jq -r ".git_web | $u" "$W/merged.json") differs from teams.gitlab.web $(jq -r ".teams.gitlab.web | $u" "$W/merged.json") — change both together: /setup:teams --rerun for the team block" >&2
    fail 3
  fi
  if [ -n "${JIRA_STARTED:-}" ]; then
    jq --arg s "$JIRA_STARTED" '.jira = ((.jira // {}) + {started_status: $s})' "$W/merged.json" > "$W/jira.json" \
      && mv "$W/jira.json" "$W/merged.json" || fail
  fi
  if jq -e '(.teams | type) == "object"' "$W/merged.json" > /dev/null; then
    if [ -f "$T" ] && grep -qxF '# setup-teams:merge-policy' "$T"; then
      awk '$0 == "# setup-teams:merge-policy" { f = 1 } f && $0 == "```" { exit } f { print }' "$T" > "$W/policy.jq" \
        && jq --arg prev "$prev" --arg mode "" -f "$W/policy.jq" "$W/merged.json" > "$W/candidate.json" || fail
    else
      q7="$(jq -r '.workflow.team_merge // "confirm"' "$W/merged.json")" || fail
      if [ "$q7" = policy ] || { [ "$prev" = policy ] && { [ "$q7" = confirm ] || [ "$q7" = auto ]; } \
        && jq -e '(.teams.policy.merge | type) == "object" and .teams.policy.merge.mode != "off"' "$W/merged.json" > /dev/null 2>&1; }; then
        echo "the merge policy needs the program of /setup:teams — sync the team layer (/setup:teams <starter-root>) first; nothing written" >&2
        fail 3
      fi
      cp "$W/merged.json" "$W/candidate.json" || fail
    fi
  else
    cp "$W/merged.json" "$W/candidate.json" || fail
  fi
  jq -e 'type == "object"' "$W/candidate.json" > /dev/null || fail
  rm -f "$W/merged.json" "$W/policy.jq"
  echo "$W"
  ;;
commit)
  W="${DIR:-}"
  case "$W" in .claude/.profile-write.*) ;; *) echo "DIR must be the dir STEP=prepare printed" >&2; exit 2 ;; esac
  [ -f "$W/candidate.json" ] && [ -f "$W/source.json" ] || { echo "no prepared candidate in $W" >&2; exit 2; }
  if ! cmp -s "$P" "$W/source.json"; then
    echo "the profile changed since the preview — nothing written; prepare again" >&2
    rm -rf "$W"; exit 4
  fi
  mv "$W/candidate.json" "$P" || { rm -rf "$W"; exit 1; }
  rm -rf "$W"
  ;;
*) echo "STEP must be prepare or commit" >&2; exit 2 ;;
esac
```

**Merge policy in the same write.** `/setup:teams` owns `teams.policy.merge`; this block is the handoff: it runs that command's program (`# setup-teams:merge-policy`) when the profile has a `teams` object, so the Q7 answer and its policy result land in one move and a stop before Phase B leaves no half-done change. Without a `teams` object the policy stays pending for `/setup:teams`, which writes `observe` from the saved answer when it installs the team layer. Choosing `policy` starts in `observe`; a kept `policy` answer keeps a mode set with `/setup:teams --rerun`; leaving `policy` for `confirm` or `auto` sets an existing policy's mode to `off`. Exit 3 → show the message, ask Q7 again (or stop) — or, for the `git_web … differs from teams.gitlab.web …` message, ask Q2's web address again (or stop); exit 4 → the profile changed since the preview, prepare again. Nothing was written in either case.

With a kept `teams` block (no new question):

- Q4 tracker ≠ `teams.tracker` → the top-level `tracker` is written as answered, but the effective tracker stays `teams.tracker` (`team-tracker.sh` and `/start-task` read it while a `teams` block exists). Screen 3 lists "change `teams.tracker` with `/setup:teams`" under manual steps; the Report repeats it under human TODOs. Until they agree, Phase B follows **Jira in use**: it neither comments out the `JIRA_*` block, removes `atlassian` nor offers the jira prune while either answer is `jira`.
- `tracker=github` + No Project while `teams.tracker=github` and the profile has no `teams.github` → the top-level `github` block keeps its six Project fields (the team layer reads that block and requires them — `.claude/commands/setup/teams.md`); Screen 3 says so. Otherwise No Project writes the block without them.
- The profile has `teams.gitlab` → Q10 is not asked (that block wins whole); the derived top-level `gitlab` keeps its recorded `merge_mode`, if any, unchanged; Screen 3 shows the effective mode from `teams.gitlab` and lists "change the team merge mode with `/setup:teams --rerun`" under manual steps; the Report repeats it under human TODOs. A `git_web` that would differ from `teams.gitlab.web` is refused at prepare (exit 3).
- `teams.pr_provider` is `gitlab`, the profile has no `teams.gitlab` and the platform answer is no longer GitLab → the top-level `gitlab` block is kept (it is the team's only block); Screen 3 lists "change `teams.pr_provider` with `/setup:teams`" under manual steps; the Report repeats it. Only without such a dependent team is the block removed.
- `teams.pr_provider` is `gitlab`, the profile has no `teams.gitlab` and the derived GitLab `web` or `project` differs from the recorded one → the recorded `project_id` is dropped and team runs refuse until it is read again; Screen 3 lists "read the project id again with `/setup:teams --rerun`" under manual steps; the Report repeats it.

---

## Phase B — Configure

Eleven ordered steps (0–10). Each reports one line `created | kept | skipped(<why>)`. Never rewrite a whole file — replace only the named block or entry.

**0. Fork commit.** Gives the first `/maintain:sync-from-starter` a 3-way base. `last_sync_commit` in `.claude/.starter-sync.json` already set → `kept`. Otherwise run `bash .claude/lib/starter-fork-commit.sh "$(jq -r .starter_repo .claude/.starter-sync.json)"` (needs the network; it reads committed history only, so earlier writes in this command do not affect it). It prints `<hash> <date> <method>` → set exactly `last_sync_commit` = the hash and `last_sync_date` = the date with `jq` (write to a temp file, then move it over), report `created (<method>)`. Exit 1 → write nothing, report `skipped(<its reason> — the first sync infers the base again, else runs 2-way)`. A brownfield copy has no exact evidence and is skipped by design — never type a commit in by hand. No `jq` → `skipped(jq not on PATH)`.

**1. `.env.example` contract.** Toggle blocks by commenting/uncommenting whole lines (keep the explanatory comments):
- Jira block (`JIRA_URL`, `JIRA_USERNAME`, `JIRA_API_TOKEN`) active **iff** Jira is in use (A.3).
- Confluence block (`CONFLUENCE_*`) active **iff** `confluence=true`.
- PR blocks: with `commands.pr` and `git_host` `github`, `bitbucket` or `gitlab` activate **exactly one** — `GITHUB_TOKEN` | `BITBUCKET_EMAIL`+`BITBUCKET_TOKEN` | `GITLAB_TOKEN` — and leave the other two commented. With `git_host` `azure-devops` leave all three commented and report `PR access through az login — no token in .env`. With `git_host` `bitbucket-dc` or `other` leave all three commented and report `PR comments not supported for <kind> — no token activated`. With `commands.pr && git_host=none` leave all three commented and report `PR credentials deferred — rerun /setup:start after git remote add origin`. With `!commands.pr` all three commented.
- Then print, verbatim, the human step (Claude must not run it):
  ```
  ! cp .env.example .env && chmod 600 .env
  ```
  followed by the list of active keys to fill and `restart Claude Code — MCP servers read .env at startup`. If the user already has `.env`, say: "restart Claude Code — the SessionStart preflight reports any missing keys" (this command never looks).
- Four states to verify by reading the result: Jira only · Confluence only · neither · both.

**2. `.mcp.json`.** Requires `jq`; absent → `skipped(jq not on PATH — edit .mcp.json by hand: …)` with the exact servers to remove. Remove `atlassian` when Jira is not in use (A.3) and `!confluence`. Remove `playwright` only when the effective `app_surface` (A.3) ∈ {`none`,`mobile`,`desktop`,`tui`} — with `unknown` or `web` it stays. Never add servers; never touch `context7`.

**3. `CLAUDE.md` blocks.** Edit in place, only inside these blocks:
- `### Branch model`: fill the six labelled fields (`**Preset:**`, `**Trunk:**`, `**Integration:**`, `**Branch names:**`, `**Base → PR dest:**`, `**Protected:**`) from the profile; emit `**Merge:**` only for the direct-push override (`ff`) — otherwise omit the line, as the template says. `**Maintenance:**` / `**Retired:**` are never written from the profile: delete the template's placeholder lines, and keep a populated block's existing lines untouched (they are not drift). `**Protected push:** pr-only` is written only when filling the block from the placeholder with `pr_required=true` and a non-empty `protected`; otherwise delete the line. A populated block keeps its `**Protected push:**` line as it is, or its absence (an opt-out), and is never drift.
- Language Rules: find the row whose first cell is `Claude ↔ developer communication` and replace its **whole second cell** with `**Polish** — always (set at bootstrap by \`/setup:start\`)` or the English equivalent. Match the row by its first cell — the seed has a literal `**Polish**`, the template has `{communication-language}`; both must work.
- Brownfield with an existing populated `CLAUDE.md` → same block-only rule; if a block is already populated and differs from the profile, STOP and ask which is right (drift), then write both.

**4. `user-profile.md`.** `[ -f .agents/memory/user-profile.md ] || cp .agents/memory/user-profile.md.example .agents/memory/user-profile.md` → `created | kept`. It is gitignored, per developer.

**5. `qa-env.json`.** By the effective `app_surface` (A.3): `web` and `.claude/qa-env.json` → run `node .claude/lib/arch-environments.mjs fill-qa-env` (the one writer of this step: it fills only an empty `base_url` / `deployed_branch` from the published `docs/architecture.md` test target, keeps a set value, never writes a production address) and report its lines. `base_url: ask — <reason>` (no published test target) → ask once for the deployed base URL (`http(s)://` with a host, no credentials — no `user:pass@` —, no whitespace, no trailing slash: the rule of `isBaseUrl` in `.claude/lib/regression/config.mjs`, because the file is committed and the regression environments reject anything else; Skip allowed) and write it with `node .claude/lib/arch-environments.mjs fill-qa-env --base-url <answer>` — exit 3 `refused` (off that shape, a local host or a production address) → the answer is not written and not echoed: ask once more, then `skipped(base_url invalid — set it by hand)`; `base_url: skipped(no test environment — …)` → report it, no question; `base_url: kept` → `kept`; another known value → `skipped(app_surface <value> — no browser QA)`; `unknown` → `skipped(app_surface unknown — /prime-qa will ask)`.

**6. Toolchain block in `.claude/hooks/check-project-deps.sh`.** Detect a manifest at the root: `package.json` → `node` (+ `[ -d node_modules ]`), `pyproject.toml`/`requirements.txt` → `python3` (+ `uv` if `uv.lock`), `composer.json` → `php`, `go.mod` → `go`, `Cargo.toml` → `cargo`, `pubspec.yaml` → `flutter`. Insert one `command -v X >/dev/null 2>&1 || add "X not on PATH — Validation gates will fail."` line per detected tool **between** the `# --- toolchain ---` marker and the `# --- .env ----` marker, below the existing example comments. No manifest (greenfield) → `skipped(no manifest yet — rerun /setup:start --rerun after the scaffold; listed in Phase C)`. Validate with `bash -n`.

**6b. LSP declaration — same manifest, second table.** Claude Code's built-in `LSP` tool (`goToDefinition`, `findReferences`, `incomingCalls`, `hover`, …) works only when a language-server plugin is loaded, and the plugin does not ship the server binary. This sub-step **declares** the plugin in the repo and **watches** the binary; it downloads nothing (this command installs no packages — see *Suggestions* below). Map the detected manifest:

  | Manifest | Plugin (`claude-plugins-official`) | Binary the preflight watches | Human install |
  |---|---|---|---|
  | `package.json` (JS or TS — the plugin covers both) | `typescript-lsp` | `typescript-language-server` | `npm install -g typescript-language-server typescript` |
  | `pyproject.toml` / `requirements*.txt` | `pyright-lsp` | `pyright-langserver` | `npm install -g pyright` |
  | `composer.json` | `php-lsp` | `intelephense` | `npm install -g intelephense` |
  | `go.mod` | `gopls-lsp` | `gopls` | `go install golang.org/x/tools/gopls@latest` |
  | `Cargo.toml` | `rust-analyzer-lsp` | `rust-analyzer` | `rustup component add rust-analyzer` |
  | anything else (`pubspec.yaml`, …) | — | — | `skipped(no mapped official LSP plugin for this stack — see the Code intelligence table in the Claude Code plugin docs)` |

  For a mapped manifest, in order:
  1. **Declare.** Requires `jq`; absent → `skipped(jq not on PATH — add "<plugin>@claude-plugins-official": true under enabledPlugins in .claude/settings.json by hand)`. Merge `{"enabledPlugins": {"<plugin>@claude-plugins-official": true}}` into `.claude/settings.json` (deep merge, nothing else touched): compute the merged text with `jq` on stdout and write the file with the Edit or Write tool — never a redirection or a move over `settings.json`, which the team egress guard denies (row 7 of `.agents/reference/security-egress.md`). Already `true` → `kept`. This committed entry is what makes every clone see the plugin: Claude Code reports an enabled-but-uninstalled plugin at startup and prints the install command.
  2. **Watch the binary.** Insert `command -v <binary> >/dev/null 2>&1 || add "<binary> not on PATH — the <plugin> plugin is declared but its language server cannot start; the LSP tool falls back to rg. Install: <human install>"` into the toolchain block, same markers as step 6. Already present → `kept`.
  3. **Print the activation gate** — three human steps, network included, never run from this command:
     ```
     claude plugin install <plugin>@claude-plugins-official --scope project
     <human install>
     /reload-plugins        # or restart Claude Code — plugins and their LSP servers load at startup
     ```
     Every later route that needs a loaded LSP (`/setup:create-CLAUDE_MD`, `/setup:map-codebase`) refers to this as **the activation gate**. No manifest → `skipped(no manifest yet)`, as in step 6.

  `/setup:create-CLAUDE_MD` reads this declaration (the `enabledPlugins` key with value `true`) to emit the `## Code Navigation (LSP)` section, and `/maintain:cleanup-workflow` 1.6 uses the same predicate — so the section appears only in a repo that declared the plugin, never off machine state.

**7. Command pruning — validate before deleting; there is no rollback** (`git checkout -- *` is denied in `settings.json`). For each **disabled** group, in this order:

Groups and their known coupled edits:

| Group (`commands.*` = false) | Files removed | Coupled edits in the same confirmed step |
|---|---|---|
| `pr` | `.claude/commands/pr-create.md`, `.claude/skills/pr-comments/`, `.agents/reference/pr-host-api.md` | drop the `Bash(bash .claude/skills/pr-comments/references/pr-api.sh:*)` allow entry in `.claude/settings.json`; delete the **Recorded exception: `pr-api.sh`** paragraph in `CLAUDE.md → Security`; drop the `/pr-create` and `/pr-comments` rows in `.claude/docs/guide.md → Daily workflow` |
| `jira` | `.claude/skills/jira/`, `.claude/commands/start-task.md` **only while neither tracker answer is `github`** (Q4 and, with a kept `teams` block, `teams.tracker` — `/start-task` serves `tracker=github` too), `.agents/reference/jira-mcp-atlassian.md`, `.agents/memory/domain/jira.md` **only while its frontmatter says `status: empty` or `status: seeded`** (template knowledge; `populated` = project knowledge → keep) | drop only `mcp__atlassian__jira_*` entries in `.claude/settings.json` (keep `confluence_*` while Confluence is enabled; drop all Atlassian entries only when both are disabled); the `/start-task` row in `.claude/docs/guide.md` (only when `start-task.md` is removed); the `jira-mcp-atlassian.md` links in `.claude/commands/qa-verify.md` and `docs/TUTORIAL.md` |
| `confluence` | `.claude/skills/confluence/` | `mcp__atlassian__confluence_*` entries in `.claude/settings.json` (only if Jira is also disabled — otherwise they are harmless, keep); `/confluence` row in `.claude/docs/guide.md` |
| `codex` | `.claude/commands/codex-review.md` (every other Codex hook fails open — keep them) | `/codex-review` mentions in `.claude/docs/guide.md`, `.claude/commands/check-implementation.md`, `.claude/commands/quick-change.md` |
| `qa_runtime_ui` | `.claude/agents/qa-runtime-ui.md` (keep `qa-runtime-app.md.example` and `qa-runtime-device.md.example`) | `qa-runtime-ui` and `qa-runtime-device` mentions in `.agents/reference/qa-evidence-families.md`, `.claude/docs/guide.md` |
| `herdr` | `.claude/commands/maintain/sync-herdr-kit.md`, `.claude/lib/herdr-kit-sync.sh`, `.claude/lib/tests/herdr-kit-sync-test.sh` (when present) | drop `herdr-kit-sync-test` from `STANDALONE` in `.claude/lib/tests/team-suite.sh` (when present); the `/maintain:sync-herdr-kit` mentions in `.claude/docs/guide.md` ("Session and upkeep" and the command table); the pointer line in `.claude/team/herdr-mod/panels/README.md` (when present); the mentions in `.claude/commands/maintain/sync-from-starter.md` stay — its hint checks the command file first |

(i) **Inventory.** For every identifier of the group's files — full path, basename, stem, slash name (`/codex-review`), skill name (`pr-comments`), agent name (`qa-runtime-ui`) — run `rg --hidden -g '!.git' -l -F '<identifier>' .claude .agents CLAUDE.md README.md docs`, **excluding the control documents** `.claude/commands/setup/start.md`, `.agents/specs/**`, `.agents/plans/**` (they name every group by design). Add every hit to the coupled-edit list. Classify each hit as *link/row* (delete the line) or *sentence* (reword to "(not installed in this project)"). **Any hit you cannot classify → keep the group**, print the hits, move to the next group.

(ii) **Confirm.** One `AskUserQuestion` per group listing exactly the files to delete and the coupled edits, with the recommendation **(Recommended) Remove**. A "keep" answer sets `commands.<group>=false` in the profile anyway (the user opted out of the tooling) but deletes nothing and records nothing in `excluded`.

(iii) **Coupled edits first**, with the Edit tool, one file at a time.

(iv) **Delete.** Partition: `git ls-files --error-unmatch <path> >/dev/null 2>&1` → tracked → collect for one `git rm -r -q <paths…>` call (ask-tier); untracked (brownfield right after `cp -R`) → `rm -r <paths…>` after the same confirmation. Do not chain the delete with a commit.

(v) **Record.** Append the deleted paths to `.claude/.starter-sync.json → excluded` (directory entries with a trailing `/`). `/maintain:sync-from-starter` skips them and respects the profile when merging `.mcp.json` / `settings.json`.

After all groups: run the six reference sweeps from `.claude/commands/maintain/cleanup-workflow.md → Phase 1` (markdown links 1.1, inline path refs 1.2, section anchors 1.3, slash commands 1.4, MCP refs 1.5, CLAUDE.md contract 1.6) **inline, read-only**, with the same control-document exclusion, and print leftovers verbatim. Never invoke `/maintain:cleanup-workflow` itself — it has a pruning phase. Leftovers are a report, not a gate: they mean step (i) missed an identifier; tell the user to fix them by hand.

**8. Convention docs.** Three files, each `created | kept` — never overwrite an existing one.

- `.claude/templates/TESTING-template.md → TESTING.md`, with the three slots resolved by this **stack table** (`/setup:create-CLAUDE_MD` references it as "the TESTING slot table in `setup/start.md` step 8" — one table, two callers; do not duplicate it):

  | Manifest | `{test-runner}` | `{test-command}` | `{coverage-tool}` |
  |---|---|---|---|
  | `package.json` | first of `vitest` / `jest` / `mocha` / `node:test` found in `devDependencies`, else `unknown` | `<pm> test`, where `<pm>` comes from the `packageManager` field, else the lockfile (`pnpm-lock.yaml` → `pnpm`, `yarn.lock` → `yarn`, `bun.lockb`/`bun.lock` → `bun`, `package-lock.json` or none → `npm`) — **never the raw `scripts.test` body** (local binaries are on PATH only under the package manager); `unknown` when `scripts.test` is absent | `@vitest/coverage-v8` or `@vitest/coverage-istanbul` if listed; else `jest --coverage` when the runner is jest; else `c8` / `nyc` if listed; else `unknown` |
  | `pyproject.toml` / `requirements*.txt` | `pytest` | `pytest` | `pytest-cov` — all three `unknown` if `pytest` is absent from the deps |
  | `go.mod` | `go test` | `go test ./...` | `go test -cover ./...` |
  | `Cargo.toml` | `cargo test` | `cargo test` | `cargo llvm-cov` if in dev-deps, else `unknown` |
  | `pubspec.yaml` | `flutter test` | `flutter test` | `flutter test --coverage` |
  | *(no manifest)* | `unknown` | `unknown` | `unknown` |

  Any `unknown` stays as the literal `{slot}` in the file and is listed in the report as "fill after the scaffold".
- `.claude/templates/DEFINITION-OF-DONE-template.md → docs/DEFINITION-OF-DONE.md`.
- `.claude/templates/PULL_REQUEST_TEMPLATE.md` → the host path from `pr-create.md` → PR template lookup order: `github` → `.github/PULL_REQUEST_TEMPLATE.md`, `bitbucket` → `.bitbucket/pull_request_template.md`, `gitlab` → `.gitlab/merge_request_templates/Default.md`, `azure-devops` → `.azuredevops/pull_request_template.md`, `none` → `skipped(no remote)`.

**`mkdir -p` the destination directory first** (`docs/`, `.github/`, `.bitbucket/`, `.gitlab/merge_request_templates/`, `.azuredevops/` — none exists in a fresh clone; idempotent).

**9. Team merge rules.** The four rules: `Bash(bash .claude/lib/team-merge-check.sh*)`, `Bash(bash .claude/lib/team-integrate.sh*)`, `Bash(bash .claude/lib/team-integrate-lock.sh*)`, `Bash(bash .claude/lib/team-starter-land.sh*)` (the same four `team-setup.sh` reconciles). Requires `jq`; absent → `skipped(jq not on PATH — edit permissions.ask in .claude/settings.json by hand: …)` with the four strings. Profile has no `teams` object → `skipped(team layer not installed — /setup:teams applies workflow.team_merge)`. Otherwise this step runs on **every approved run**, an all-keep rerun included, reading the saved `workflow.team_merge` — so a stop between the A.3 commit and this step is repaired by the next run. Edit `.claude/settings.json`: compute the new file with the block below, saved to a temp file and run as `jq --arg tm <saved workflow.team_merge, confirm when absent> -f <that file> .claude/settings.json`, and write the printed result with the Edit or Write tool (never a redirection or a move over `settings.json` — the team egress guard denies it, row 7 of `.agents/reference/security-egress.md`): `auto` or `policy` → remove exactly the four strings from `.permissions.ask`; `confirm` → add each one missing; every other ask entry is kept in order.

```jq
# setup-start:ask-rules
["Bash(bash .claude/lib/team-merge-check.sh*)", "Bash(bash .claude/lib/team-integrate.sh*)",
 "Bash(bash .claude/lib/team-integrate-lock.sh*)", "Bash(bash .claude/lib/team-starter-land.sh*)"] as $r
| (.permissions.ask // []) as $a
| .permissions.ask = (if ($tm == "auto" or $tm == "policy")
    then [$a[] | select(. as $x | $r | index($x) | not)]
    else $a + [$r[] | select(. as $x | $a | index($x) | not)] end)
```

Nothing changed → `kept`; else `created (<auto|policy: N ask rules removed | confirm: N ask rules added>)` — N is the number of exact strings actually removed or added — plus the human step "running role sessions keep their materialized copy of the ask list — restart them: `bash .claude/lib/roles.sh stop <role>`, then `/roles`; team clones are cut from `origin/<trunk>` and read their own committed `.claude/settings.json` — commit and push this change before the next team run, else the clones' roles keep the old ask list".

**10. Tracker history count.** Brownfield with Jira in use (A.3) only; else `skipped(<greenfield | tracker not jira>)`. Runs on every approved run, an all-keep rerun included (re-evaluation). `node` absent → `skipped(node not on PATH — the count needs the reader)`; nothing is written. Q11 skipped → `node .claude/lib/tracker-history.mjs record --failed scope-not-confirmed`. No `atlassian` Jira tools in this session (first run before `.env` and the restart) → `node .claude/lib/tracker-history.mjs record --failed mcp-not-connected --project <KEY>…`. Otherwise read the cap once with `node .claude/lib/tracker-history.mjs threshold`, then per project, with a fresh state file `<scratchpad>/count-<attempt>/<KEY>.json` — `<attempt>` is the lowest number from 1 whose `<scratchpad>/count-<attempt>/` does not exist yet, a new directory for every count, retries included (the reader replays an existing state's result):
- `node .claude/lib/jira-search-read.mjs jql --project <KEY> --all` prints the JQL;
- `jira_search(jql=<printed JQL>, fields="status", limit=50)`; save each result to `<scratchpad>/count-<attempt>/<KEY>-<p>.json` and run `node .claude/lib/jira-search-read.mjs page --state <scratchpad>/count-<attempt>/<KEY>.json --page <that file> --max-keys <the threshold output>`; make the next call exactly as its line says (`next page_token=<t>` → `page_token`, `next start_at=<n>` → `start_at`) until it prints `done`, `capped` or `incomplete`;
- an MCP error, or a `page` exit 2 → `node .claude/lib/jira-search-read.mjs fail --state <scratchpad>/count-<attempt>/<KEY>.json --reason "<HTTP <code> | MCP error | unreadable page>"` — never the connector's text.

Then `node .claude/lib/tracker-history.mjs record --limit 50 --project <KEY>=<state file> …` (one `--project` per key). Report `created (<state> — <count> <bound>)` from its line. Never print an issue key or summary. The record, its states and the threshold: `.agents/reference/tracker-history.md`.

---

## Phase C — Route

Print one numbered list. Run nothing. State that the listed commands continue in this same primed conversation, or that `/prime` must be repeated after a fresh chat (`/discover`, `/architect`, `/setup:create-backlog` and `/brainstorm` stop without it).

**Plan owner.** Read `bash .claude/lib/backlog-source.sh show` on the written profile. The steps marked *(local plan)* print only when `backlog_source` is `local` or `unset`; with `tracker` print in their place the tracker route below; with `none` leave them out.

**Plan owner — route** (`bash .claude/lib/backlog-source.sh owner`; rules: `.agents/reference/plan-owner.md`). Under `tracker` the *(local plan)* steps are replaced by the saved route `/prime-ba` → `/brainstorm-ba` → `/jira create` (tracker jira) or `/create-task` (tracker github) → `/start-task <KEY>` → `/maintain:checks-verification` → `/qa-verify <KEY>`. Under `none` the *(local plan)* steps are omitted and the work starts with `/brainstorm <topic>`. Under `tracker` and `none` the solo lines of greenfield step 11 take the tracker key (`tracker`) or the topic (`none`) in place of `<Task>`. Under `local` (and `unset`) the lists stand as written.

**Greenfield:**
1. `/prime` — this command ran unprimed; `/discover` and `/architect` need the Loader Convention context
2. `/discover` — business analysis only (flows, business rules, requirements tracing them, scope in/out; no goals, stakeholders or qualities); interview (or `--import` existing requirements); reads `.agents/sources/` and the designs first. A UI product with no design gets a choice: on **design first** it writes `docs/design-brief.md` and stops → `/design-ui` → `/discover` (`/design-ui` designs the brief's screens, then `/discover` runs again on them); on **continue without a design** it goes on from the text sources. Writes `docs/discovery.md` + `docs/PRD.md`
3. `/architect` — subdomains, decisions (`AD-n`), stack, qualities (`NFR-n` under `## Qualities`), infrastructure and environments (default local + staging + production); writes `docs/architecture.md` + `docs/map/system.yaml`
   `/setup:regression` — when `/architect` reported `app_surface: web` (catalog stage, before the backlog)
4. `/maintain:refresh-brief` — distill the PRD into `project-brief.md`
5. `/prime` — reload with the new brief
6. `/setup:create-backlog` — Epics/Tasks, Scope, story map, then the criteria and design ties per Task, then one review recorded as the baseline *(local plan)*
7. `/check-backlog` — only when step 6 did not record a review (its last line says so) or the backlog changed since; `/setup:delivery-plan` and both syncs refuse an unreviewed backlog *(local plan)*
8. `/setup:delivery-plan` — computes the plan: waves per machine and team, working days — CORE first, then parallel work; after a later backlog change run `/check-backlog` first (it and the syncs refuse a stale review) *(local plan)*
9. `/jira sync` — when `tracker=jira`; `/github-sync` — when `tracker=github` *(local plan)*
10. `/setup:teams <path to the starter clone>` — once, to run parallel AI teams (opt-in, macOS). A team run needs a supported `pr_provider` (not `none`), and the configured profile must be committed and pushed to the trunk before the first `/start-team` (`teams.md` → its closing reminder). With a local plan, the team tracker it asks for must be the tracker step 9 synced the plan to (`teams.tracker` wins over the top-level `tracker`): step 9 skipped and a tracker chosen here → run that tracker's sync now, before `/start-team` (a `jira` group this command pruned is restored first: remove its paths from `.claude/.starter-sync.json` → `excluded`, then `/maintain:sync-from-starter`); a different tracker than step 9 used → stop and resolve the mismatch first (the sync refuses cells another tracker owns); with plan owner `tracker` or `none` there is no local backlog to sync
11. `/start-team <team> <key>` — the first work item, by plan owner:
    - local plan: the first Task of the delivery plan's CORE phase (on a fresh product the scaffold `E0-1`)
    - tracker: the first item the tracker orders
    - none: the item the Operator picks (ad hoc)

    GitHub only: when the first sync ran with "No Project" or the team configured a different board, add the issue to the team's Project first — `bash .claude/lib/team-tracker.sh project-add <key>` — or `/start-team` releases its claim and exits 4. The invocation follows the **effective tracker**: `jira` / `github` → the synced key; `none` → `--brief-file <file>` holding only that Task's block of its Epic file, from its `## <id> — ` heading up to the next `## ` heading (never the whole Epic file — `team-tracker.sh` takes the whole input as the ticket body), or `--brief "<text>"`. Solo instead, one line per branch:
    - H/XH: `/brainstorm <Task>` → `/plan-feature` → `/execute`
    - M: `/quick-change <Task>` — it plans, implements and validates itself; no spec, no further planning step
12. `/setup:start --rerun` — fills the toolchain block and declares the LSP plugin now that a manifest exists; pass its activation gate (step 6b) **before step 13**
13. `/setup:create-CLAUDE_MD` — generates `CLAUDE.md`, `architecture.md`, README from the scaffold; detects `app_surface`

**Brownfield** (the manifest exists, so step 6b already ran — pass its activation gate first; `map-codebase` cascades into `/setup:create-CLAUDE_MD` in the same session):
1. `/prime`
2. `/setup:map-codebase` — architecture map + reconstructed PRD, then its own cascade
   Tracker history (brownfield with Jira): one line from the record, the `# setup-start:tracker-history-line` block below (`--arg node yes|no`); no record → count unknown — not evaluated.

   ```jq
   # setup-start:tracker-history-line
   # jq -r --arg node <yes|no> -f <this block> .agents/tracker-history.json
   (.counted_at // "" | .[0:10]) as $d
   | if $node == "no" then "tracker history: count unknown — node not on PATH; the recorded \(.state) of \($d) was not re-evaluated"
     elif .state == "required" or .state == "optional" then
       "tracker history: \(.state) (\(.count) \(.bound), \($d)) — after the map-codebase cascade: agree the client's permission, scope and readers, then ! node .claude/lib/tracker-history.mjs consent …, ! node .claude/lib/history-index.mjs sync, then /setup:distil-history" + (if .state == "optional" then " (optional)" else "" end)
     else "tracker history: count unknown — \(.method); never treat it as small — rerun /setup:start once the reason is fixed" end
   ```
3. `/discover --import <your requirements>` — when discovery exists outside the repo
4. `/setup:create-backlog` — optional *(local plan)*
5. `/setup:delivery-plan` — computes the plan: waves per machine and team, working days (after the backlog) *(local plan)*

**Suggestions — printed, never executed.** `/setup:start` installs no packages and adds no MCP servers (the LSP plugin in step 6b is *declared*, its install stays a printed human step); these are for the human to copy if wanted:

- **(a) Commit-message enforcement (JS projects).** A commitlint `parserPreset.headerPattern` accepting an optional `[<KEY>-NN] ` prefix — derive the `<KEY>` regex from the tracker key pattern (default `[A-Z]+-\d+`), e.g. `^(?:\[[A-Z]+-\d+\] )?(\w+)(?:\(([^)]+)\))?!?: (.+)$` with `headerCorrespondence: ['type', 'scope', 'subject']` — plus a husky `commit-msg` hook running `commitlint --edit "$1"`. Install only if you want local enforcement of `/commit`'s format.
- **(b) Harness ownership.** A CODEOWNERS stanza routing the AI-workflow files to a tech-lead owner, so a change to the rules gets a rules-owner review:

  ```
  .claude/**                  @<tech-lead>
  .agents/**                  @<tech-lead>
  CLAUDE.md                   @<tech-lead>
  TESTING.md                  @<tech-lead>
  docs/DEFINITION-OF-DONE.md  @<tech-lead>
  ```

---

## Re-run (profile exists, or `--rerun`)

- Show the current profile as a table; for each screen ask **keep / change**. Changed answers re-derive the profile (A.3 merges into the existing file — keys it does not derive stay) and re-run Phase B — steps report `kept` for anything already in place.
- Enabled → disabled for a group: the normal pruning path (step 7).
- A profile without `workflow.team_merge` shows Q7 as `confirm (default)`; `policy` shows with its mode (`policy — merge policy <mode | pending>`); step 9 reconciles on every approved run, an all-keep rerun included.
- A profile without `upkeep` shows Q8 as `yes (default)`; a kept answer keeps the block as it is.
- Platform: `git_host` + `git_web` — one row, keep / change (change re-asks Q2 and the web-address follow-up).
- Solo PR path: one row *Solo PR path* (`workflow.pr_open` + `workflow.solo_merge` + `workflow.pr_open_unasked`) — keep / change (change re-asks Q12 and Q13 whenever the `setup` op prints `applies=yes`, a recorded value as the current answer — even when it prints `keep` for that key — then Q14 whenever the second call prints `keep <b>` or `ask`, a recorded value as the current answer; the Screen 3 recompute and discard rule applies); on keep, a recorded `true` or `false` is kept per key and shown; only a missing or invalid key is asked — right after the screens even when every screen is kept (the Q11 precedent), and only when the `setup` op prints `ask` for it.
- Team merge mode: for a GitLab platform without `teams.gitlab`, one row *Team merge mode* (`gitlab.merge_mode`) — keep / change (change re-asks Q10). With `teams.gitlab` the row shows the effective mode and the `/setup:teams --rerun` step instead.
- Legacy profile: a recorded gitlab or bitbucket-dc platform without a valid git_web asks the web address even when kept (the follow-up, or the derived address of a port-less HTTPS origin; then the pair is written with it) — the recovery `pr-api.sh` and `/pr-create` point a legacy profile to.
- A recorded valid `workflow.backlog_source` shows as Q9's current answer and a kept Screen 2 keeps it (A.3 derives the recorded value). Keep is not offered for Q9 whenever recommend prints current_source=invalid — an invalid value (`"jira"`, `null`, `""`, a number) or a recorded `tracker` whose effective tracker is or becomes `none`: Q9 is asked again from `recommend`, so the write never carries an invalid value. A tracker profile that does not load (`show` exits 2 with `tracker=unresolved`) is not a Q9 question: print the adapter's message and stop before the write until it is fixed. A profile without the key shows Q9 as `unset (legacy — commands keep their file-presence behaviour)`; Q9 is then asked right after Screen 2, before A.3 prepares the candidate, with the extra answer **Zostaw bez zmian / Leave unset (legacy)**, which writes nothing — so Screen 3 shows the chosen owner and its effect before approval.
- Q11 shows the recorded `scope.jira_projects` as its current answer and a kept Screen 2 keeps it. Brownfield with Jira in use and no recorded scope (a record from before this change, or none): Q11 is asked right after Screen 2 even when every screen is kept. Step 10 recounts on every approved run.
- While `app_surface` is still `unknown`, ask one question after the screens: *Which surface do users operate?* — `web` · `none` · `mobile` · `desktop` · `tui` · `still unknown`. The answer goes through A.3 (it wins over the stored value) and step 5; `still unknown` changes nothing. A known value is never asked again (`/architect` or an earlier answer set it).
- **Disabled → enabled for a pruned group is refused.** Print exactly: `Group <x> was pruned. To restore: remove its paths from .claude/.starter-sync.json → excluded, then run /maintain:sync-from-starter — it re-offers them.` Restoring is not built into this command.
- Never re-create a file reported `kept`; never re-delete. Step 6b is idempotent: an `enabledPlugins` entry already `true` and a preflight line already present both report `kept`. Unresolved `{slot}` tokens in `TESTING.md` are filled by `/setup:create-CLAUDE_MD`, not by a re-run.

---

## Report

Terminal report, in the chosen language:

1. Profile summary (one line per top-level field); the `workflow.team_merge` line names the **Merge policy mode** from the saved profile (same values as Screen 3); the `workflow.backlog_source` line is `bash .claude/lib/backlog-source.sh show` on the written profile (value and source); a non-zero exit puts its `repair:` line under item 4; a *Solo PR path* line (the Screen 3 row: the path label, with `, no question` when `workflow.pr_open_unasked` is `true`, or `not asked — <reason>`); a `tracker history:` line — the Phase C `# setup-start:tracker-history-line` read.
2. Phase B table — step · status · detail. **The table never truncates.**
3. Pruned groups and the paths recorded in `excluded`; groups kept because of unclassifiable hits, with the hits.
4. Human TODOs: the `! cp .env.example .env && chmod 600 .env` line, keys to fill, restart; the step 6b activation gate, when a manifest was present; the step 9 human step (role-session restart, commit + push for the clones), when printed; the A.3 `teams` compatibility notes, when any; under the same condition as Screen 3, the mode switch with `/setup:teams --rerun` → *Merge policy mode* and the commit + push of the profile; the plan-owner repair line, when `show` exited 2; the kept-teams GitLab steps of A.3 (change the team merge mode with `/setup:teams --rerun`; change `teams.pr_provider` with `/setup:teams`; read the project id again with `/setup:teams --rerun`), when Screen 3 listed them.
5. The Phase C list, then one line: `/setup:personal` — optional, any time: each developer sees their trust level (0–4) and may make it stricter on their own machine; it writes no committed file.

Do not repeat the interview transcript. Reference-sweep leftovers, if any, go under item 3 verbatim — never summarised away.
