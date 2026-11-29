#!/bin/bash
# Cleanup script for run_once background tasks and runner cache
# Usage: scripts/cleanup-runner.sh

# Use pwd -P to resolve symlinks (important when called via cluster-dir/scripts/ symlink)
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd -P)"
cd "$SCRIPT_DIR/.." || exit 1

source "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")/include_all.sh"
aba_debug "Starting: $0 $* in $PWD"

# Kill all background run_once tasks and clean runner directory
if ls "$HOME/.aba/runner"/*/ &>/dev/null; then
	echo "[ABA] Cleaning up background tasks and runner cache..."
	run_once -G || true
fi
