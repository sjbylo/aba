#!/bin/bash
# Set the kubeadmin password on a running cluster.
# The new password is read from stdin so it is not stored in the shell history
# or in the process list. OpenShift keeps a bcrypt hash in the kube-system
# kubeadmin secret, not the plaintext.

[ -n "${ABA_ROOT:-}" ] || { echo "Always run aba, abatui or make commands. Otherwise set/export ABA_ROOT first" >&2; exit 1; }
source "$ABA_ROOT/scripts/include_all.sh"
aba_debug "Starting: $0 $* in $PWD"

source <(normalize-cluster-conf)

# The password is never an argument. aba.sh rejects extras before this script runs.
[ $# -eq 0 ] || aba_abort "setpassword reads the new password from standard input." \
	"Pipe it in: printf '%s\n' '<password>' | aba -d <cluster> setpassword"

# A prompt would be swallowed by a pipe. Only a terminal needs one, and it
# stays on stderr so a captured stdout cannot contain the password.
_pw=
if [ -t 0 ]; then
	printf 'Password (at least 23 characters): ' >&2
	IFS= read -rs _pw || true
	printf '\n' >&2
else
	IFS= read -r _pw || true
fi
if [ -z "$_pw" ]; then
	aba_abort "No password on standard input." \
		"Pipe the new password, for example: printf '%s\n' '<password>' | aba -d <cluster> setpassword"
fi
# library-go bootstrapauthenticator minPasswordLen. Count bytes, as Go's len does.
# A shorter password is stored, then oc login fails with HTTP 500.
_pw_len=$(printf '%s' "$_pw" | wc -c)
_pw_len=${_pw_len// /}
if [ "$_pw_len" -lt 23 ]; then
	aba_abort "kubeadmin password must be at least 23 characters long."
fi

command -v htpasswd >/dev/null || aba_abort "htpasswd is required to set the kubeadmin password." \
	"Install it with: sudo dnf install httpd-tools"

ensure_oc >&2

_kc=$(cluster_kubeconfig 2>/dev/null) || _kc=""
[ -z "$_kc" ] && _kc="$PWD/iso-agent-based/auth/kubeconfig"
[ -f "$_kc" ] || aba_abort "Cluster not installed. Run 'aba install' to install the cluster or 'aba iso' to create the iso boot image."

cluster_api_reachable "$_kc" || aba_abort "Cluster API is not reachable. Is the cluster running?"

# htpasswd -i reads the password from stdin. -B is bcrypt, -C 10 is the cost
# OpenShift uses, and the empty username matches the kubeadmin secret.
# The secret stores the hash (the field after ':'), base64-encoded, not the plaintext.
_hash=$(
	set -o pipefail
	printf '%s' "$_pw" | htpasswd -nBi -C 10 "" | cut -d: -f2
) || aba_abort "Could not hash the password."
# A bcrypt hash always starts with $2. Anything else is not a hash we can store.
[ -n "$_hash" ] && [ "$_hash" != "${_hash#\$2}" ] || aba_abort "Could not hash the password."  # ${var#pat} drops that leading text

_b64=$(printf '%s' "$_hash" | base64 -w 0) || aba_abort "Could not encode the password hash."
[ -n "$_b64" ] || aba_abort "Could not encode the password hash."

_patch="[{\"op\":\"replace\",\"path\":\"/data/kubeadmin\",\"value\":\"${_b64}\"}]"
if ! oc --kubeconfig "$_kc" patch secret -n kube-system kubeadmin --type json -p "$_patch" >/dev/null; then
	aba_abort "Could not update the kubeadmin secret."
fi

# aba login and aba info read these files. They must match the cluster or the
# next login command uses the password from install time.
_write_pw_file() {
	local _f="$1"
	umask 077
	printf '%s\n' "$_pw" > "$_f" || return 1
	chmod 600 "$_f" || return 1
}

if [ -d iso-agent-based/auth ]; then
	if ! _write_pw_file iso-agent-based/auth/kubeadmin-password; then
		aba_warn "The cluster password was updated, but iso-agent-based/auth/kubeadmin-password was not."
	fi
fi
_sd=$(cluster_state_dir 2>/dev/null) || _sd=""
if [ -n "$_sd" ] && [ -d "$_sd" ]; then
	if ! _write_pw_file "$_sd/kubeadmin-password"; then
		aba_warn "The cluster password was updated, but $_sd/kubeadmin-password was not."
	fi
fi

aba_success "kubeadmin password updated."
