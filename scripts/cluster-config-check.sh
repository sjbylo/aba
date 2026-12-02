#!/bin/bash 
# This script checks to see if the needed values can be extracted from the agent-config.yaml and the install-config.yaml files.

[ -z "${ABA_ROOT:-}" ] && ABA_ROOT=$(dirname "$(dirname "${BASH_SOURCE[0]}")")
source "$ABA_ROOT/scripts/include_all.sh"

aba_debug "Starting: $0 $* in $PWD"

export MANIFEST_SRC_DIR=.

ICONF=$MANIFEST_SRC_DIR/install-config.yaml  
ACONF=$MANIFEST_SRC_DIR/agent-config.yaml  

# If one of the files is missing, stop!
if [ ! -s "$ICONF" ] || [ ! -s "$ACONF" ]; then
	aba_abort "Cannot parse cluster configuration. 'install-config.yaml' and/or 'agent-config.yaml' do not exist.  Try 'aba -d mycluster agentconf'"
fi

