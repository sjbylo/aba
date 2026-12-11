#!/bin/bash 
# Output the oc cluster login command

[ -n "${ABA_ROOT:-}" ] || { echo "Always run aba, abatui or make commands. Otherwise set/export ABA_ROOT first" >&2; exit 1; }
source "$ABA_ROOT/scripts/include_all.sh"
aba_debug "Starting: $0 $* in $PWD"

source <(normalize-cluster-conf)

# Resolve kubeconfig (prefer externalized state, fall back to local)
_kc=$(cluster_kubeconfig)
[ -z "$_kc" ] && aba_abort "Cluster not installed. Run 'aba install' to install the cluster or 'aba iso' to create the iso boot image."

# Resolve kubeadmin password (externalized or local)
_sd=$(cluster_state_dir 2>/dev/null) || _sd=""
if [ -n "$_sd" ] && [ -f "$_sd/kubeadmin-password" ]; then
	_pw=$(cat "$_sd/kubeadmin-password")
else
	_pw=$(cat iso-agent-based/auth/kubeadmin-password 2>/dev/null) || true
fi

if [ -z "$_pw" ]; then
	aba_abort "No kubeadmin password available. Use 'aba shell' instead."
fi

# Ensure oc is available (only wait for oc, not all CLIs)
ensure_oc >&2

# oc login writes the kubeconfig it is pointed at. It adds a kube:admin
# bearer token and makes that the current context. The token expires in
# about a day, so the next oc whoami is Unauthorized while the admin
# certificate is still in the file. A stored cluster file (install auth,
# auth.backup, or ~/.aba/clusters) must not receive that token: auth.backup
# is the unmodified file the fallback copies back, and a token written
# there leaves no clean file.
# Resolve the path first so a relative name is still that stored file.
# Unset KUBECONFIG, a private ~/.aba/tmp copy, or iso-agent-based/kubeconfig
# (the file aba shell prints) keeps the usual target. That last file is
# the one the user has, so the token belongs there.
_login_kc=""
if [ -n "${KUBECONFIG:-}" ]; then
	_kc_real=$(readlink -f "$KUBECONFIG" 2>/dev/null || printf '%s\n' "$KUBECONFIG")
	case "$_kc_real" in
		"$HOME/.aba/tmp/"*)
			;;
		"$HOME/.aba/clusters/"*/kubeconfig|*/iso-agent-based/auth/kubeconfig|*/iso-agent-based/auth.backup/kubeconfig)
			_login_kc="$HOME/.kube/config"
			;;
	esac
fi

_server=$(grep server "$_kc" | awk '{print $NF}' | head -1)
if [ -n "$_login_kc" ]; then
	echo "oc login -u kubeadmin -p '$_pw' --insecure-skip-tls-verify --kubeconfig $_login_kc $_server"
else
	echo "oc login -u kubeadmin -p '$_pw' --insecure-skip-tls-verify $_server"
fi
