#!/bin/bash
# Unit: deploy removes a shipped file that left the worktree, and nothing else.
# Tier: unit (no network, no pools)
set -euo pipefail
cd "$(dirname "$0")/../.." || exit 1
exec test/e2e/scripts/test-deploy-delete.sh
