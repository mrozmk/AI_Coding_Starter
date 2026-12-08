# Architecture — Shop

**Status:** published

## Decisions

| AD | Context | Dimension | Decision | Binds | Prevents | Rule | Status | Evidence |
|---|---|---|---|---|---|---|---|---|
| AD-1 | all | deployment unit | modular monolith, one repository | … | … | … | active | `R-2` |
| AD-2 | identity | auth | sessions | … | … | … | active | `R-1` |
| AD-3 | all | environments and delivery | local, staging, production; staging on a merge to `main` | … | … | … | active | `FL-1.A2` |
| AD-4 | all | hosting | managed container platform in eu-central-1 | … | … | … | active | `NFR-1` |
| AD-5 | all | edge, packaging, local setup | Cloudflare edge, one image, `docker compose up` locally | … | … | … | active | `NFR-1` |
| AD-6 | all | config, secrets and ownership | `.env.example` in the repository, values in the platform's secret store | … | … | … | active | `NFR-1` |

## Infrastructure and delivery

| Item | Decided by | Owner | Note |
|---|---|---|---|
| hosting | `AD-4` | dev | region eu-central-1; EU residency `NFR-1` |
| edge | `AD-5` | shared | DNS move to Cloudflare with the client's consent (client-ops); SPF/DKIM/DMARC for the order e-mails (dev); Cloudflare under its signed DPA for the EU residency `NFR-1` |
| packaging | existing — see .agents/memory/domain/infrastructure.md | dev | the existing `Dockerfile` |
| local setup | existing — see .agents/memory/domain/infrastructure.md | dev | `docker compose up`; stop with `docker compose down`; http://localhost:8080; readiness `/health` |
| delivery pipeline | `AD-3`, `AD-5` | dev | gates = the Validation block; staging on a merge to `main`, production by promoting the same image; rollback = redeploy the previous image; migrations forward-compatible |
| config and secrets | `AD-6` | shared | `.env.example` kept current in the repository (dev); values entered and rotated in the platform's secret store, one path per environment (client-ops) |
| operations | deferred — until the first paying customer | dev | |
| infrastructure as code | N/A — no cloud account, the platform's config file is in the repo | dev | |
| ownership and access | `AD-6` | client-ops | hosting, registrar / DNS and CI accounts are the client's |
| environments | `AD-3` | shared | test data and one test account per role seeded by the team (dev); the payment provider's sandbox account opened by the client (client-ops) |

## Environments

| Environment | Purpose | Address | Deploys from | Deploy method | Config and secrets | Data | Third-party mode | Test target |
|---|---|---|---|---|---|---|---|---|
| local | development | http://localhost:8080 | the working tree | `docker compose up` | local `.env` from `.env.example` | seed script, one account per role | sandbox | no |
| staging | QA and regression before a release | https://staging.shop.example | a merge to `main` | the pipeline deploys the image | the platform's secret store, staging path | seeded test data, one account per role | sandbox | yes |
| production | the users | https://shop.example | promotion of the staging image | the pipeline promotes the image | the platform's secret store, production path | real data | live | no |
