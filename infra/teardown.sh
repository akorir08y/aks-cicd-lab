#!/usr/bin/env bash
# Deletes everything the lab created. Run this when you finish (or before the 30 days end).
set -euo pipefail
# shellcheck disable=SC1091
source .lab-env
az group delete -n "$RG" --yes --no-wait
[ -n "${APP_ID:-}" ] && az ad app delete --id "$APP_ID" || true
echo "Deletion started. Verify in the portal that rg-aks-lab and MC_* groups are gone."
