#!/bin/bash
# Cleanup script for run_once background tasks and runner cache
# Usage: scripts/cleanup-runner.sh

[ -z "${ABA_ROOT:-}" ] && ABA_ROOT=$(dirname "$(dirname "${BASH_SOURCE[0]}")")
source "$ABA_ROOT/scripts/include_all.sh"
aba_debug "Starting: $0 $* in $PWD"

# Kill all background run_once tasks and clean runner directory
if ls "$HOME/.aba/runner"/*/ &>/dev/null; then
	echo "[ABA] Cleaning up background tasks and runner cache..."
	run_once -G || true
fi
