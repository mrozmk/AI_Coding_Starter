#!/usr/bin/env bash
# Compatibility shim, not a provider (no adapter marker): the pre-#482 monolithic team-pr.sh — still
# installed in a downstream whose team-pr.sh is a /setup:teams conflict — execs this path for
# create/publish/by-branch on Azure DevOps. It forwards to the adapter; retire it once no shipped
# dispatcher calls it.
exec bash "$(dirname "${BASH_SOURCE[0]}")/team-pr-azure-devops.sh" "$@"
