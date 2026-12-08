<!-- The prompts the /discover split removed (Operator decisions 2026-12-06), put back one at a time
by discover-split-contract-test.sh: each must turn the scan red. Verbatim from the pre-split wording
of discover.md and its skill files; crafted: the `## ask` line and the last eleven `## bank` blocks —
priority, never a bank line; a budget bullet, not a numbered entry; a budget question about a legacy
system; then one paraphrase per removed topic in words the original prompts never used (goal,
stakeholder, quality, time, budget, priority, infrastructure); then a budget question whose
`→ feeds:` target names the handoff notes. One block per item; blocks are separated by a blank
line. -->

## bank

2. **Users and the money/power map.** Who uses it day to day, who pays for it, who approves it,
   who operates it when it runs? Name roles (and people when known). `→ feeds: PRD §3 Users &
   stakeholders, discovery Stakeholders`

3. **Measurable success, with a date.** What number changes, from what to what, by when, and who
   will read that number? `→ feeds: PRD G-n`

4. **Why now.** What changed (deadline, regulation, lost deal, new team, cost spike) that makes this
   worth doing now rather than last year or next year? `→ feeds: PRD §1, PRD §12 Risks`

5. **Appetite and what gives first.** How much time and money is this worth (weeks, headcount,
   budget), and when it runs over, what is dropped first — scope, polish, or the date? `→ feeds:
   PRD §4 Scope, PRD Release intent`

8. **Hard constraints.** What is fixed regardless of design — platform, language, hosting, vendor,
   regulation, data residency, existing contracts, team skills? `→ feeds: PRD §9 Security &
   Configuration, discovery Business rules BR-n, PRD NFR-n`

2. **Performance efficiency** — time behaviour, resource use, capacity: response time at which
   percentile, throughput, concurrent users? `→ feeds: PRD NFR-n`

1. **Budget ceiling.** What is the total budget, and who approves overruns? `→ feeds: PRD §4
   Scope (appetite), discovery Stakeholders`

1. **Must / later per capability.** For each capability, is it a must for slice 1 or later? `→ feeds: PRD §4 Scope`

- **Budget.** What is the budget for slice 1?

9. **Legacy system budget.** How much may replacing the legacy system cost? `→ feeds: PRD §4 Scope`

3. **Business objective.** Which business objective should slice 1 move, and to what target value?

2. **Sign-off.** Who has to sign off on slice 1 before it goes out?

6. **Speed.** How fast must a page open for the user on a busy day?

4. **Target date.** When must slice 1 be live?

5. **Spend.** How much can the company spend on slice 1 per month?

6. **What matters most.** Which capability matters most for slice 1?

8. **Where it runs.** Will slice 1 run on-premises or in a rented data centre?

4. **Fixed figures.** What budget and launch date are fixed regardless of design? `→ feeds:
   discovery Handoff notes for /architect`

## coverage

| 4 ★ | Non-functional qualities | every applicable ISO/IEC 25010 characteristic has a number + measurement method, or an explicit N/A with reason | some characteristics have numbers, others adjectives ("fast") | no NFR stated | `NFR-n` |

| 7 | Constraints & tradeoffs | hard constraints listed; appetite and the cut order are stated | constraints listed, appetite or cut order missing | neither | PRD §4, Release intent |

| 9 ★ | Completion signals | ≥1 `G-n` with a target value and a date; "done" for slice 1 is unambiguous | goals stated without numbers or dates | no success definition | `G-n`, Release intent |

| 11 | Stakeholders & decision rights | who uses / pays / approves / operates is named, plus the decision owner and their latency | roles named, decision owner missing | nobody knows who decides | discovery Stakeholders, PRD §3, `Q-n` owner |

## dor

- [ ] At least one `G-n` with a target value **and** a date (category 9).

- [ ] Appetite and what gives first when it overruns (category 7).

- [ ] Stakeholders mapped (uses / pays / approves / operates) and a decision owner named with their
      latency (category 11).

- [ ] A measurable `NFR-n` for every applicable ISO/IEC 25010 characteristic; the rest marked N/A
      with a reason (category 4).

## gate

**Gate G1:** *problem*, *outcome* (≥1 `G-n` candidate with a number) and *appetite* are Clear.
Not yet → another Tier 0 round. Still not after the second → stop and say which of the three the
user needs to decide; do not start Phase 2 on a project whose problem is unknown.

## ask

Ask the owner for the budget ceiling and the launch date.
