#!/usr/bin/env bash
# Pane check and proxy URL parse. No pools, SSH, or vCenter.
set -euo pipefail

_SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
_E2E_DIR="$(cd "$_SCRIPT_DIR/.." && pwd)"

pass=0
fail=0
_assert() {
	local desc="$1"; shift
	if "$@"; then
		echo "  PASS: $desc"
		pass=$(( pass + 1 ))
	else
		echo "  FAIL: $desc"
		fail=$(( fail + 1 ))
	fi
}

_tmp=$(mktemp -d)
trap 'rm -rf "$_tmp"' EXIT

# Fake tmux. TMUX_FAKE_MODE selects what the current user and the sudo user see.
mkdir -p "$_tmp/bin"
cat > "$_tmp/bin/tmux" <<'EOF'
#!/usr/bin/env bash
mode="${TMUX_FAKE_MODE:-none}"
other="${SUDO_USER_TEST:-0}"
case "$mode" in
	live) [ "$other" = 1 ] && exit 1 ;;
	dead) [ "$other" = 1 ] && exit 1 ;;
	other-live|other-dead) [ "$other" = 1 ] || exit 1 ;;
	*) exit 1 ;;
esac
if [ "$1" = has-session ]; then
	exit 0
fi
if [ "$1" = list-panes ]; then
	case "$mode" in
		dead|other-dead) echo 1 ;;
		*) echo 0 ;;
	esac
	exit 0
fi
exit 1
EOF
chmod +x "$_tmp/bin/tmux"

_mode=""
_user_file_saved=""
if [ -f /tmp/e2e-suite-user ]; then
	_user_file_saved=$(cat /tmp/e2e-suite-user)
fi
_restore_user_file() {
	if [ -n "$_user_file_saved" ]; then
		printf '%s\n' "$_user_file_saved" > /tmp/e2e-suite-user
	else
		rm -f /tmp/e2e-suite-user
	fi
}
trap '_restore_user_file; rm -rf "$_tmp"' EXIT

_ssh_con() {
	local script="$2"
	PATH="$_tmp/bin:$PATH" TMUX_FAKE_MODE="$_mode" bash -c '
		sudo() { shift 2; SUDO_USER_TEST=1 "$@"; }
		eval "$1"
	' _ "$script"
}
_essh() { return 0; }
_con_target() { printf 'con%s\n' "$1"; }

# shellcheck disable=SC1091
source "$_E2E_DIR/lib/constants.sh"
# shellcheck disable=SC1091
source "$_E2E_DIR/lib/dispatcher.sh"

_run_pane() {
	_mode="$1"
	_tmux_suite_running 1 || true
}

rm -f /tmp/e2e-suite-user
_assert "a live pane is running" test "$(_run_pane live)" = "yes"
_assert "a dead pane is finished" test -z "$(_run_pane dead)"
_assert "no session is finished" test -z "$(_run_pane none)"

printf '%s\n' otheruser > /tmp/e2e-suite-user
_assert "the other user's live pane is running" test "$(_run_pane other-live)" = "yes"
_assert "the other user's dead pane is finished" test -z "$(_run_pane other-dead)"

printf '%s\n' "$(whoami)" > /tmp/e2e-suite-user
_assert "the same user is not checked twice" test "$(_run_pane live)" = "yes"
_assert "the same user's dead pane is finished" test -z "$(_run_pane dead)"

# shellcheck disable=SC1091
source "$_E2E_DIR/lib/vm-provision.sh"

_home=$(mktemp -d)
printf 'export HTTPS_PROXY="http://10.9.9.9:8080"\n' > "$_home/.proxy-set.sh"
(
	unset https_proxy HTTPS_PROXY http_proxy HTTP_PROXY
	export https_proxy="http://10.0.1.8:3128"
	_proxy_url=""
	_proxy_host=""
	_proxy_port=""
	_vm_proxy_from_env
	printf '%s %s %s\n' "$_proxy_url" "$_proxy_host" "$_proxy_port"
) > "$_tmp/proxy-env"
_assert "the environment proxy is split into host and port" grep -qx 'http://10.0.1.8:3128 10.0.1.8 3128' "$_tmp/proxy-env"

(
	unset https_proxy HTTPS_PROXY http_proxy HTTP_PROXY
	export HOME="$_home"
	_proxy_url=""
	_proxy_host=""
	_proxy_port=""
	_vm_proxy_from_env
	printf '%s %s %s\n' "$_proxy_url" "$_proxy_host" "$_proxy_port"
) > "$_tmp/proxy-file"
_assert "a missing environment proxy is read from proxy-set.sh" grep -qx 'http://10.9.9.9:8080 10.9.9.9 8080' "$_tmp/proxy-file"

(
	unset https_proxy HTTPS_PROXY http_proxy HTTP_PROXY
	export HOME="$_tmp"
	_proxy_url="stale"
	_proxy_host="stale"
	_proxy_port="stale"
	_vm_proxy_from_env
	printf '%s|%s|%s\n' "$_proxy_url" "$_proxy_host" "$_proxy_port"
) > "$_tmp/proxy-none"
_assert "no proxy leaves the three values empty" grep -qx '||' "$_tmp/proxy-none"

echo ""
echo "PASS: $pass  FAIL: $fail"
[ "$fail" -eq 0 ]
