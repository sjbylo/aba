#!/usr/bin/env bash
# After a cluster is installed: set a new kubeadmin password and prove it.
# The new password is generated here. It is never written to the suite log.
# oc on this host has no --password-stdin, so login uses --password from a
# variable. xtrace stays off so that assignment is not printed.

set +x
set -euo pipefail

name="${1:-}"
[ -n "$name" ] || { echo "usage: $0 <cluster-dir>" >&2; exit 1; }
[ -d "$name" ] || { echo "cluster dir not found: $name" >&2; exit 1; }

kc="$name/iso-agent-based/auth/kubeconfig"
[ -f "$kc" ] || { echo "kubeconfig not found: $kc" >&2; exit 1; }

if ! command -v htpasswd >/dev/null; then
	sudo dnf install -y httpd-tools
fi
command -v htpasswd >/dev/null || { echo "htpasswd is not installed" >&2; exit 1; }
command -v oc >/dev/null || { echo "oc is not installed" >&2; exit 1; }

local_pw="$name/iso-agent-based/auth/kubeadmin-password"
state_pw=""
if [ -d "$name/clusterstate" ]; then
	state_pw="$name/clusterstate/kubeadmin-password"
fi

oldpw=""
if [ -f "$local_pw" ]; then
	oldpw=$(cat "$local_pw")
elif [ -n "$state_pw" ] && [ -f "$state_pw" ]; then
	oldpw=$(cat "$state_pw")
else
	echo "no kubeadmin-password file to replace" >&2
	exit 1
fi
[ -n "$oldpw" ] || { echo "existing kubeadmin password is empty" >&2; exit 1; }

# 32 hex chars. od/tr avoids a SIGPIPE from head closing /dev/urandom.
newpw=$(od -An -N16 -tx1 /dev/urandom | tr -d ' \n')
[ "${#newpw}" -eq 32 ] || { echo "could not generate a password" >&2; exit 1; }
[ "$newpw" != "$oldpw" ] || { echo "generated password matched the existing one" >&2; exit 1; }

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
chmod 700 "$work"

printf '%s\n' "$newpw" | aba --dir "$name" setpassword

expect="$work/expect"
printf '%s\n' "$newpw" > "$expect"
chmod 600 "$expect"

if [ -f "$local_pw" ]; then
	cmp -s "$expect" "$local_pw" || { echo "local kubeadmin-password was not updated" >&2; exit 1; }
fi
if [ -n "$state_pw" ] && [ -f "$state_pw" ]; then
	cmp -s "$expect" "$state_pw" || { echo "state kubeadmin-password was not updated" >&2; exit 1; }
fi

# The secret value is base64(bcrypt). Check it against the new password and
# reject the install-time password. kubeconfig is a client cert, so this read
# does not depend on the password we just replaced.
hash=$(oc --kubeconfig "$kc" get secret kubeadmin -n kube-system -o jsonpath='{.data.kubeadmin}' | base64 -d)
printf 'kubeadmin:%s\n' "$hash" > "$work/ht"
if ! htpasswd -vb "$work/ht" kubeadmin "$newpw" >/dev/null 2>&1; then
	echo "cluster secret does not match the new password" >&2
	exit 1
fi
if htpasswd -vb "$work/ht" kubeadmin "$oldpw" >/dev/null 2>&1; then
	echo "cluster secret still matches the previous password" >&2
	exit 1
fi

server=$(oc --kubeconfig "$kc" config view --minify -o jsonpath='{.clusters[0].cluster.server}')
[ -n "$server" ] || { echo "could not read the API server from kubeconfig" >&2; exit 1; }

# A throwaway kubeconfig so this login does not replace the cert the suite uses.
newkc="$work/new.kubeconfig"
oc login "$server" --username=kubeadmin --password="$newpw" --insecure-skip-tls-verify=true --kubeconfig="$newkc" >/dev/null
who=$(oc --kubeconfig "$newkc" whoami)
# oc login names this user kube:admin. Older clients print kubeadmin.
case "$who" in
	kubeadmin|kube:admin) ;;
	*) echo "oc whoami after login returned '$who'" >&2; exit 1 ;;
esac

oldkc="$work/old.kubeconfig"
login_err="$work/old-login.err"
if oc login "$server" --username=kubeadmin --password="$oldpw" --insecure-skip-tls-verify=true --kubeconfig="$oldkc" >"$login_err" 2>&1; then
	echo "previous kubeadmin password still logs in" >&2
	exit 1
fi
if ! grep -Eq '401|Unauthorized' "$login_err"; then
	echo "previous password was not rejected as unauthorized" >&2
	grep -v -F -e "$oldpw" -e "$newpw" "$login_err" >&2 || true
	exit 1
fi

echo "kubeadmin password changed; oc login as kubeadmin succeeded; previous password rejected"
