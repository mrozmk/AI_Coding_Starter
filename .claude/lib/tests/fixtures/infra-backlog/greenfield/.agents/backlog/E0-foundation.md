# E0 — Foundation

## E0-1 — Project scaffold and local setup
**Summary:** The repository skeleton and `docker compose up` serving `/health` on http://localhost:8080.

## E0-2 — Delivery pipeline
**Summary:** The pipeline file runs the Validation block on every push and builds the one image.

## E0-3 — Staging deploy and build-revision route
**Summary:** A merge to `main` deploys the image to staging, which answers its build revision.

## E0-4 — E-mail sender authentication
**Summary:** SPF, DKIM and DMARC records for the order e-mails, kept in the repository.
