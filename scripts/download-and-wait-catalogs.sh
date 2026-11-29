#!/bin/bash
# Simple wrapper to download and wait for all catalog indexes
# Used by mirror/Makefile 'index' target

set -eo pipefail

# Derive aba root from script location (this script is in scripts/)
# Use pwd -P to resolve symlinks (important when called via cluster-dir/scripts/ symlink)
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd -P)"
cd "$SCRIPT_DIR/.." || exit 1

source "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")/include_all.sh"
aba_debug "Starting: $0 $* in $PWD"

# Get OCP version from aba.conf
source <(normalize-aba-conf)
verify-aba-conf || aba_abort "$_ABA_CONF_ERR"

# Extract major.minor version (e.g., 4.20.8 -> 4.20, 4.22.0-rc.1 -> 4.22)
ocp_ver_short=$(_ver_minor "$ocp_version")

# Download all catalogs in parallel (TTL from ~/.aba/config)
download_all_catalogs "$ocp_ver_short"

# Wait for all to complete
wait_for_all_catalogs "$ocp_ver_short"

aba_success "All operator catalogs ready for $(dist_display) $ocp_ver_short"

