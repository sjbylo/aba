#!/usr/bin/env bash
# =============================================================================
# E2E Test Framework v2 -- Deploy / Harness Sync
# =============================================================================
# Consolidates ALL scp operations into a single module.
# The old run.sh had 4 copies of the same scp block -- this eliminates that.
#
# Functions:
#   sync_harness     -- push test harness to ~/.e2e-harness/ on a conN target
#   sync_infra_aba   -- push infra-owned aba binary to conN + disN
#   sync_source      -- push ABA source tarball to ~/aba on a conN target ONLY
#   sync_extras      -- push notify.sh, vmware.conf, root essentials
#   deploy_pool      -- full deploy to one pool (source + harness + extras)
#
# Rule (framework.sh 10b2): NEVER scp/rsync the ABA repo (~/aba) to disN.
# disN gets the tree only via aba transfer/bundle. Lab configs (~/.vmware.conf)
# are not the repo and may still be pushed to disN.
#
# Dependencies: remote.sh (for _essh, _escp, _con_target)
# =============================================================================

# Where verify-code and the next deploy remember what was shipped.
# Tests point these at a temp dir so they do not clobber a real deploy.
_deploy_state_path() {
	case "$1" in
		source-filelist) printf '%s\n' "${E2E_SOURCE_FILELIST:-/tmp/e2e-source-filelist}" ;;
		source-md5sums) printf '%s\n' "${E2E_SOURCE_MD5SUMS:-/tmp/e2e-source-md5sums}" ;;
		deploy-md5sums) printf '%s\n' "${E2E_DEPLOY_MD5SUMS:-/tmp/e2e-deploy-md5sums}" ;;
		deploy-filelist) printf '%s\n' "${E2E_DEPLOY_FILELIST:-/tmp/e2e-deploy-filelist}" ;;
		last-deploy-meta) printf '%s\n' "${E2E_LAST_DEPLOY_META:-/tmp/e2e-last-deploy.meta}" ;;
		*) return 1 ;;
	esac
}

# Manifest paths, one per line. A missing manifest uses the historical fallback.
_deploy_manifest_paths() {
	local _manifest _line
	_manifest="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/.deploy-manifest"
	if [ ! -f "$_manifest" ]; then
		printf '%s\n' scripts/ templates/ tools/ test/lib.sh Makefile cli/Makefile aba install
		return 0
	fi
	while IFS= read -r _line; do
		_line="${_line%%#*}"
		_line="${_line## }"
		_line="${_line%% }"
		[ -z "$_line" ] && continue
		printf '%s\n' "$_line"
	done < "$_manifest"
}

# Relative path we are willing to delete on a pool.
_deploy_path_ok() {
	local _p="$1"
	[ -n "$_p" ] || return 1
	case "$_p" in
		/*|..|../*|*/..|*/../*|*[[:space:]]*|*'\'*) return 1 ;;
	esac
	return 0
}

# True when the path is one of the manifest entries (a directory prefix or an exact file).
_deploy_path_in_manifest() {
	local _f="$1" _p
	while IFS= read -r _p; do
		[ -n "$_p" ] || continue
		case "$_p" in
			*/)
				case "$_f" in
					"$_p"*) return 0 ;;
				esac
				;;
			*)
				[ "$_f" = "$_p" ] && return 0
				;;
		esac
	done < <(_deploy_manifest_paths)
	return 1
}

# Shipped source paths that exist in the worktree, sorted.
# git ls-files --cached still names a worktree deletion. tar then
# exits "Cannot stat" and the checksum skips the file, so the pool
# copy is invisible to verify-code. Omit paths that are not on disk.
_deploy_source_files() {
	local aba_root="$1"
	local _paths=() _p _out
	while IFS= read -r _p; do
		[ -n "$_p" ] && _paths+=("$_p")
	done < <(_deploy_manifest_paths)
	[ ${#_paths[@]} -eq 0 ] && return 0
	_out=$(mktemp /tmp/aba-deploy-files.XXXXXX)
	if ! (
		set -o pipefail
		cd "$aba_root" && git ls-files --cached --others --exclude-standard -- "${_paths[@]}" | LC_ALL=C sort > "$_out"
	); then
		rm -f "$_out"
		return 1
	fi
	while IFS= read -r _p; do
		[ -n "$_p" ] || continue
		if [ -e "$aba_root/$_p" ] || [ -L "$aba_root/$_p" ]; then
			printf '%s\n' "$_p"
		fi
	done < "$_out"
	rm -f "$_out"
}

# Tracked deletions under the manifest: unstaged (still in the index)
# and staged (already removed from the index).
_deploy_tracked_deletions() {
	local aba_root="$1"
	local _paths=() _p
	while IFS= read -r _p; do
		[ -n "$_p" ] && _paths+=("$_p")
	done < <(_deploy_manifest_paths)
	[ ${#_paths[@]} -eq 0 ] && return 0
	(
		set -o pipefail
		cd "$aba_root" || exit 1
		{ git ls-files --deleted -- "${_paths[@]}" && git diff --cached --name-only --diff-filter=D -- "${_paths[@]}"; } | LC_ALL=C sort -u
	)
}

# Paths to remove on the pool after extract.
# A path qualifies only when this deploy ships it (manifest), it is a
# safe relative path, and it is gone from the worktree. A dirty file
# that auto-deploy left out of the archive still exists here, so it
# stays on the pool. Cluster dirs and mirror data are not in the list.
_deploy_removed_paths() {
	local aba_root="$1"
	local _tmp _tracked _prev _f
	_tmp=$(mktemp /tmp/aba-deploy-removed.XXXXXX.txt)
	_tracked=$(mktemp /tmp/aba-deploy-tracked.XXXXXX.txt)
	# Checked before the pipeline. A failure inside the pipeline would be sort's status.
	if ! _deploy_tracked_deletions "$aba_root" > "$_tracked"; then
		rm -f "$_tmp" "$_tracked"
		return 1
	fi
	{
		cat "$_tracked"
		_prev=$(_deploy_state_path deploy-filelist)
		if [ -f "$_prev" ]; then
			cat "$_prev"
		else
			_prev=$(_deploy_state_path deploy-md5sums)
			# "hash  path" — path starts after the 32-char hash and two spaces.
			if [ -f "$_prev" ]; then
				sed -n 's/^[0-9a-f]\{32\}  //p' "$_prev"
			fi
		fi
	} | LC_ALL=C sort -u > "$_tmp" || { rm -f "$_tmp" "$_tracked"; return 1; }
	rm -f "$_tracked"
	while IFS= read -r _f; do
		[ -n "$_f" ] || continue
		_deploy_path_ok "$_f" || continue
		_deploy_path_in_manifest "$_f" || continue
		if [ -e "$aba_root/$_f" ] || [ -L "$aba_root/$_f" ]; then
			continue
		fi
		printf '%s\n' "$_f"
	done < "$_tmp"
	rm -f "$_tmp"
}

# Shell run on the pool. The tarball and the removal list are already in /tmp.
# Directories are kept: a path that is a directory on the pool can hold
# cluster or mirror data. A ".." or absolute path is ignored.
_deploy_overlay_remote_sh() {
	cat <<'EOF'
set -e
mkdir -p "$HOME/aba"
tar xzf "${ABA_DEPLOY_TAR:-/tmp/aba-deploy.tar.gz}" -C "$HOME/aba"
_removed="${ABA_DEPLOY_REMOVED:-/tmp/aba-deploy-removed.txt}"
if [ -f "$_removed" ]; then
	while IFS= read -r f || [ -n "$f" ]; do
		case "$f" in
			""|/*|..|../*|*/..|*/../*|*[[:space:]]*) continue ;;
		esac
		if [ -d "$HOME/aba/$f" ] && [ ! -L "$HOME/aba/$f" ]; then
			continue
		fi
		rm -f -- "$HOME/aba/$f"
	done < "$_removed"
fi
EOF
}

# Build an ABA source tarball from the developer's checkout.
# Writes path to temp tarball on stdout. Fails if tar cannot read a listed path.
_make_source_tar() {
	local aba_root="$1"
	local _tar _list
	_tar=$(mktemp /tmp/aba-deploy.XXXXXX.tar.gz)
	_list=$(mktemp /tmp/aba-deploy-files.XXXXXX)
	if ! _deploy_source_files "$aba_root" > "$_list"; then
		rm -f "$_tar" "$_list"
		return 1
	fi
	if ! tar czf "$_tar" -C "$aba_root" -T "$_list"; then
		rm -f "$_tar" "$_list"
		return 1
	fi
	rm -f "$_list"
	printf '%s\n' "$_tar"
}

# Checksum of the files on disk, plus any shipped path that is gone.
# The tar must not name a missing path (tar exits "Cannot stat").
# verify-code must name it: the pool hashes the path when the old file
# is still there, and this side does not, so the aggregates differ.
# Outputs one md5 on stdout. Writes the path list and the per-file md5s.
# Usage: _source_checksum <aba_root>
_source_checksum() {
	local aba_root="$1"
	local _list _have _gone _md5 _cksum
	_list=$(_deploy_state_path source-filelist)
	_md5=$(_deploy_state_path source-md5sums)
	_have=$(mktemp /tmp/aba-deploy-have.XXXXXX)
	_gone=$(mktemp /tmp/aba-deploy-gone.XXXXXX.txt)
	if ! _deploy_source_files "$aba_root" > "$_have"; then
		rm -f "$_have" "$_gone"
		return 1
	fi
	if ! _deploy_removed_paths "$aba_root" > "$_gone"; then
		rm -f "$_have" "$_gone"
		return 1
	fi
	cat "$_have" "$_gone" | LC_ALL=C sort -u > "$_list"
	rm -f "$_gone"
	if [ ! -s "$_have" ]; then
		: > "$_md5"
		rm -f "$_have"
		printf '%s\n' "d41d8cd98f00b204e9800998ecf8427e"
		return 0
	fi
	if ! _cksum=$(
		set -o pipefail
		cd "$aba_root" && xargs -d $'\n' md5sum < "$_have" | tee "$_md5" | md5sum | awk '{print $1}'
	); then
		rm -f "$_have"
		return 1
	fi
	rm -f "$_have"
	printf '%s\n' "$_cksum"
}

# Record the snapshot verify-code compares against this workspace.
# The checksum is the per-file aggregate from _source_checksum. A tarball
# md5 never matches that aggregate, so the per-file md5s are what gets saved.
# The path list is that same list, deletions included, so the next deploy
# still removes a path a pool missed.
# Optional second arg is appended to the meta line (for example git:<sha>).
_record_source_deploy() {
	local aba_root="$1"
	local _note="${2:-}"
	local _cksum _meta
	_cksum=$(_source_checksum "$aba_root") || return 1
	_meta=$(_deploy_state_path last-deploy-meta)
	if [ -n "$_note" ]; then
		echo "$_cksum $(date '+%Y-%m-%d %H:%M:%S') $_note" > "$_meta"
	else
		echo "$_cksum $(date '+%Y-%m-%d %H:%M:%S')" > "$_meta"
	fi
	cp -f "$(_deploy_state_path source-md5sums)" "$(_deploy_state_path deploy-md5sums)" 2>/dev/null || true
	cp -f "$(_deploy_state_path source-filelist)" "$(_deploy_state_path deploy-filelist)" || return 1
	# Reset "all suites passed since last code update" when the fingerprint changes.
	if declare -F _e2e_cov_on_deploy >/dev/null 2>&1; then
		_e2e_cov_on_deploy "$_cksum" "${_note:-dev}"
	fi
}

# Compute the source checksum on a remote pool over SSH.
# Uses the file list from /tmp/e2e-source-filelist (generated by _source_checksum)
# so the EXACT same files are hashed, even if the pool has stale extras.
# Usage: _remote_source_checksum <ssh_target>
_remote_source_checksum() {
	local target="$1"
	local _filelist
	_filelist=$(cat "$(_deploy_state_path source-filelist)" 2>/dev/null) || return 1
	_essh "$target" "cd ~/aba && echo '$_filelist' | xargs md5sum 2>/dev/null | md5sum | cut -d' ' -f1"
}

# Get per-file md5sums from a remote pool (for diff display).
# Usage: _remote_source_md5sums <ssh_target>
_remote_source_md5sums() {
	local target="$1"
	local _filelist
	_filelist=$(cat "$(_deploy_state_path source-filelist)" 2>/dev/null) || return 1
	_essh "$target" "cd ~/aba && echo '$_filelist' | xargs md5sum 2>/dev/null"
}

# Push test harness to the STAGING area (~/.e2e-harness/) on conN.
# Preserves logs/ directory (only code is replaced).
#
# NOTE: This updates STAGING only — the runner executes from a separate
# run/ snapshot.  Changes here take effect on the NEXT suite dispatch
# (runner.sh copies staging → run/ at startup) or when the user presses
# '0' to restart (the restart handler re-copies staging → run/).
# See the "Two-tier staging/run layout" comment in runner.sh.
#
# Usage: sync_harness <user@host> <aba_root> <deploy_config_env>
sync_harness() {
	local target="$1"
	local aba_root="$2"
	local deploy_config="$3"

	# Staging area is always safe to overwrite — runner.sh copies staging to a
	# separate run/ dir before executing, so scp here never clobbers live scripts.
	if ! _essh "$target" "mkdir -p ~/.e2e-harness/{lib,suites,scripts,logs}"; then
		echo "    DIAG: sync_harness: dir create failed on ${target}" >&2
		return 1
	fi

	# Clean stale regular-file summary.log left by old rsync deploys.
	# suite_begin creates these as symlinks; a regular file blocks ln -sf and tail -F.
	# Only target the short-name aliases — never the timestamped data files
	# (e.g. suite-20261015-224619-summary.log) that the symlinks point to.
	_essh "$target" "cd ~/.e2e-harness/logs && for f in summary.log; do [ -f \"\$f\" ] && [ ! -L \"\$f\" ] && rm -f \"\$f\"; done" || true

	# Atomic replace of runner.sh (scp to tmp + mv) so a concurrent bash reading
	# the old runner.sh never sees a truncated in-place write.
	_escp "${aba_root}/test/e2e/runner.sh"          "${target}:~/.e2e-harness/runner.sh.new" || { echo "    DIAG: sync_harness: scp runner.sh failed to ${target}" >&2; return 1; }
	_essh "$target" "mv -f ~/.e2e-harness/runner.sh.new ~/.e2e-harness/runner.sh"            || { echo "    DIAG: sync_harness: mv runner.sh failed on ${target}" >&2; return 1; }
	_escp "$deploy_config"                           "${target}:~/.e2e-harness/config.env"   || { echo "    DIAG: sync_harness: scp config.env failed to ${target}" >&2; return 1; }
	_escp "${aba_root}/test/e2e/pools.conf"          "${target}:~/.e2e-harness/pools.conf"   || { echo "    DIAG: sync_harness: scp pools.conf failed to ${target}" >&2; return 1; }
	_escp "${aba_root}/test/e2e/lib/"*.sh            "${target}:~/.e2e-harness/lib/"         || { echo "    DIAG: sync_harness: scp lib/*.sh failed to ${target}" >&2; return 1; }
	_escp "${aba_root}/test/e2e/suites/"suite-*.sh   "${target}:~/.e2e-harness/suites/"      || { echo "    DIAG: sync_harness: scp suites/*.sh failed to ${target}" >&2; return 1; }
	_escp "${aba_root}/test/e2e/scripts/"*.sh        "${target}:~/.e2e-harness/scripts/"     || { echo "    DIAG: sync_harness: scp scripts/*.sh failed to ${target}" >&2; return 1; }
}

# Deploy infra-owned aba binary to ~/.e2e-harness/bin/aba on both conN and disN.
# In dev mode (local file present), uses the working-copy scripts/aba.sh so
# uncommitted changes are picked up. Otherwise falls back to git show.
# Deploys for both root and $VM_DEFAULT_USER so cleanup functions can SSH as either.
# Usage: sync_infra_aba <pool_num> <aba_root>
sync_infra_aba() {
	local pool_num="$1"
	local aba_root="$2"
	local branch="${E2E_GIT_BRANCH:-dev}"
	local default_user="${VM_DEFAULT_USER:-steve}"
	local domain="${VM_BASE_DOMAIN:-example.com}"
	local con_fqdn="con${pool_num}.${domain}"
	local dis_fqdn="dis${pool_num}.${domain}"

	local _tmp
	_tmp=$(mktemp /tmp/aba-infra.XXXXXX.sh)
	if [ -f "$aba_root/scripts/aba.sh" ]; then
		cp "$aba_root/scripts/aba.sh" "$_tmp"
	else
		git -C "$aba_root" show "${branch}:scripts/aba.sh" > "$_tmp" || {
			echo "    WARNING: could not extract aba.sh from branch $branch" >&2
			rm -f "$_tmp"
			return 1
		}
	fi

	local _host _user _target
	for _host in "$con_fqdn" "$dis_fqdn"; do
		for _user in root "$default_user"; do
			_target="${_user}@${_host}"
			_essh "$_target" "mkdir -p ~/.e2e-harness/bin" &&
			_escp "$_tmp" "${_target}:~/.e2e-harness/bin/aba" &&
			_essh "$_target" "chmod +x ~/.e2e-harness/bin/aba" || {
				echo "    WARNING: failed to deploy infra aba to $_target" >&2
				rm -f "$_tmp"
				return 1
			}
		done
	done
	rm -f "$_tmp"
}
# Backward-compat alias
sync_dis_aba() { sync_infra_aba "$@"; }

# Push ABA source tarball to ~/aba on conN (for --dev mode and auto-deploy).
# Overlays files from the archive, then removes shipped paths that are
# gone from the worktree. Does not wipe ~/aba: cluster dirs, mirror data,
# and anything this deploy did not ship stay in place.
# Deploys to BOTH the target user's ~/aba AND root's ~/aba, because
# the runner may run as root (-u root) which uses /root/aba/ -- a
# separate directory from /home/<user>/aba/.
# Also refreshes ~/bin/aba for both users (installed by ./install).
# Usage: sync_source <user@host> <tarball_path>
sync_source() {
	local target="$1"
	local tarball="$2"
	local _user="${target%%@*}"
	local _host="${target#*@}"
	local aba_root="${_ABA_ROOT:-}"
	local _removed _overlay

	if [ -z "$aba_root" ]; then
		aba_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
	fi
	_removed=$(mktemp /tmp/aba-deploy-removed.XXXXXX.txt)
	if ! _deploy_removed_paths "$aba_root" > "$_removed"; then
		rm -f "$_removed"
		return 1
	fi

	local _remote_tar="${E2E_DEPLOY_REMOTE_TAR:-/tmp/aba-deploy.tar.gz}"
	local _remote_list="${E2E_DEPLOY_REMOTE_REMOVED:-/tmp/aba-deploy-removed.txt}"

	# Upload once to a path both users can read.
	_escp "$tarball" "${target}:${_remote_tar}" || { rm -f "$_removed"; return 1; }
	_escp "$_removed" "${target}:${_remote_list}" || { rm -f "$_removed"; return 1; }
	rm -f "$_removed"

	_overlay="export ABA_DEPLOY_TAR=$(printf '%q' "$_remote_tar") ABA_DEPLOY_REMOVED=$(printf '%q' "$_remote_list")
$(_deploy_overlay_remote_sh)"

	# Extract, then delete shipped paths that are no longer in the source tree.
	if ! _essh "$target" "$_overlay"; then
		_essh "$target" "rm -f $(printf '%q' "$_remote_tar") $(printf '%q' "$_remote_list")" || true
		return 1
	fi

	# Same tree for root when the suite runs as root.
	if [ "$_user" != "root" ]; then
		_essh "root@${_host}" "$_overlay" || true
	fi

	# Refresh ~/bin/aba for both users (./install copies scripts/aba.sh there).
	# Atomic replace (cp to tmp + mv) so a suite mid-exec of ~/bin/aba cannot
	# read a half-written file and die with a bogus syntax error (seen on con2).
	_essh "$target" "[ -f ~/aba/scripts/aba.sh ] && mkdir -p ~/bin && cp ~/aba/scripts/aba.sh ~/bin/aba.new && mv -f ~/bin/aba.new ~/bin/aba && chmod +x ~/bin/aba" || true
	if [ "$_user" != "root" ]; then
		_essh "root@${_host}" "[ -f ~/aba/scripts/aba.sh ] && mkdir -p ~/bin && cp ~/aba/scripts/aba.sh ~/bin/aba.new && mv -f ~/bin/aba.new ~/bin/aba && chmod +x ~/bin/aba" || true
	fi

	# Cleanup
	_essh "${target}" "rm -f $(printf '%q' "$_remote_tar") $(printf '%q' "$_remote_list")"
	if [ "$_user" != "root" ]; then
		_essh "root@${_host}" "rm -f $(printf '%q' "$_remote_tar") $(printf '%q' "$_remote_list")" || true
	fi
}

# Install bastion ~/.kvm.conf when the pool copy is missing or empty, then
# set KVM_STORAGE_POOL. sed -i on an empty file replaces the inode and hides
# when the file was emptied, so record that state before writing.
# Usage: _kvm_conf_seed_and_patch <user@host> <storage-pool-path>
_kvm_conf_seed_and_patch() {
	local target="$1"
	local pool_path="$2"
	local _stat _size

	_stat=$(_essh "$target" 'if [ -e ~/.kvm.conf ]; then stat -c "%s %y" ~/.kvm.conf; else echo missing; fi' 2>/dev/null) || _stat="unreachable"
	_size="${_stat%% *}"
	if [[ "$_size" =~ ^[0-9]+$ ]] && [ "$_size" != "0" ]; then
		_essh "$target" "sed -i 's|^KVM_STORAGE_POOL=.*|KVM_STORAGE_POOL=${pool_path}|' ~/.kvm.conf" || true
		return 0
	fi

	echo "    kvm.conf on ${target}: ${_stat} -- installing bastion ~/.kvm.conf before storage-pool patch"
	if [ ! -s "$HOME/.kvm.conf" ]; then
		echo "    kvm.conf on ${target}: bastion ~/.kvm.conf is missing or empty -- not patched"
		return 0
	fi
	_escp "$HOME/.kvm.conf" "${target}:~/.kvm.conf" || true
	_essh "$target" "sed -i 's|^KVM_STORAGE_POOL=.*|KVM_STORAGE_POOL=${pool_path}|' ~/.kvm.conf" || true
}

# Push optional extras: notify.sh, vmware.conf, root essentials.
# Usage: sync_extras <user@host> <user> [pool_num]
sync_extras() {
	local target="$1"
	local user="$2"
	local pool_num="${3:-}"

	# notify.sh
	if [ -x ~/bin/notify.sh ]; then
		_essh "$target" "mkdir -p ~/bin" &&
		_escp ~/bin/notify.sh "${target}:~/bin/notify.sh" &&
		_essh "$target" "chmod +x ~/bin/notify.sh"
	fi

	# Deploy vmware.conf to all pool VMs so runner.sh sources correct
	# GOVC_ credentials (golden snapshot may have stale values).
	local _vf="${CLI_VMWARE_CONF:-$HOME/.vmware.conf}"
	if [ -f "$_vf" ]; then
		[ -n "${CLI_VMWARE_CONF:-}" ] && _escp "$_vf" "${target}:${CLI_VMWARE_CONF}"
		_escp "$_vf" "${target}:~/.vmware.conf"
		local _host="${target#*@}"
		local _dis_host="${_host/con/dis}"
		for _dt in "root@${_host}" "${target/con/dis}" "root@${_dis_host}"; do
			_escp "$_vf" "${_dt}:~/.vmware.conf" || true
		done
	fi

	# Deploy per-pool VMWARE_CONF from pools.conf (e.g. ~/.vmware.conf.vc.pools)
	# so suites using $VMWARE_CONF find the file at the expected path.
	if [ -n "$pool_num" ]; then
		local _pool_vconf
		_pool_vconf=$(_pool_vmware_conf "${_RUN_DIR}/pools.conf" "$pool_num") || true
		if [ -n "$_pool_vconf" ]; then
			local _pool_vf
			_pool_vf="$(eval echo "$_pool_vconf")"
			if [ -f "$_pool_vf" ] && [ "$_pool_vf" != "$_vf" ]; then
				local _host="${target#*@}"
				local _dis_host="${_host/con/dis}"
				_escp "$_pool_vf" "${target}:${_pool_vconf}"
				for _dt in "root@${_host}" "${target/con/dis}" "root@${_dis_host}"; do
					_escp "$_pool_vf" "${_dt}:${_pool_vconf}" || true
				done
			fi
		fi
	fi

	# Always deploy ESXi config so ESXi-specific tests work regardless of -v flag
	if [ -f "$HOME/.vmware.conf.esxi" ] && [ "$_vf" != "$HOME/.vmware.conf.esxi" ]; then
		_escp "$HOME/.vmware.conf.esxi" "${target}:~/.vmware.conf.esxi"
	fi

	# Patch ~/.kvm.conf with per-pool KVM_STORAGE_POOL from pools.conf
	if [ -n "${KVM_STORAGE_POOL:-}" ]; then
		_kvm_conf_seed_and_patch "$target" "$KVM_STORAGE_POOL"
		if [ "$user" != "root" ]; then
			_kvm_conf_seed_and_patch "root@${target#*@}" "$KVM_STORAGE_POOL"
		fi
	fi

	# Ensure KVM VLAN route survives provisioning gaps or snapshot reverts.
	local _root_target="root@${target#*@}"
	_essh "$_root_target" \
		"nmcli -g ipv4.routes connection show ens192 | grep -q '10.10.123.0/24' || \
		 { nmcli connection modify ens192 +ipv4.routes '10.10.123.0/24 ${KVM_HOST_LAB_IP:-10.0.1.10}' && \
		   nmcli connection up ens192; }" || true

	# Ensure dnsmasq config includes all cluster entries (e.g. kvm-sno-vlan, primed-sno).
	# VMs provisioned before new entries were added won't have them.
	# Re-run _vm_setup_dnsmasq() (single source of truth) if stale.
	if [ -n "$pool_num" ]; then
		if ! _essh "$_root_target" "grep -q 'cidr-sno' /etc/dnsmasq.d/e2e-pool.conf"; then
			if type _vm_setup_dnsmasq &>/dev/null; then
				_vm_setup_dnsmasq "con${pool_num}" "${user}" "con${pool_num}"
			else
				local _lib_dir
				_lib_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
				source "$_lib_dir/vm-network.sh"
				_vm_setup_dnsmasq "con${pool_num}" "${user}" "con${pool_num}"
			fi
		fi
	fi

	# ABA repo → conN only (rule 10b2). Never push ~/aba or Makefile/templates
	# to disN here; airgap suites must transfer/bundle from conN.

	# Root essentials (govc, pull-secret, vmware.conf)
	_deploy_root_essentials "$target" "$user"
}

# Deploy govc, pull-secret, and vmware.conf so that root users (or freshly
# reverted VMs) have the essentials before runner.sh's pre-suite checks.
_deploy_root_essentials() {
	local target="$1"
	local user="$2"

	_essh "$target" "mkdir -p ~/.e2e-harness/bin ~/bin"

	local _govc_src="${HOME}/bin/govc"
	if [ -x "$_govc_src" ]; then
		_escp "$_govc_src" "${target}:~/.e2e-harness/bin/govc"
		_essh "$target" "cp ~/.e2e-harness/bin/govc ~/bin/govc && chmod 755 ~/bin/govc"
	fi

	if [ "$user" = "root" ]; then
		local _ps="$HOME/.pull-secret.json"
		[ -f "$_ps" ] && _escp "$_ps" "${target}:~/.pull-secret.json"
	fi
}

# Resolve per-pool SSH users: CLI flags > pools.conf > ambient/default.
# Exports CON_SSH_USER and DIS_SSH_USER so _con_target/_dis_target and nested
# helpers (sync_infra_aba, etc.) all hit the same account the suite runner uses.
# Usage: _export_pool_ssh_users <pool_num>
_export_pool_ssh_users() {
	local pool_num="$1"
	local _con_u="" _dis_u=""
	local _pools="${_RUN_DIR:-}/pools.conf"

	_con_u=$(_pool_con_user "$_pools" "$pool_num") || true
	_dis_u=$(_pool_dis_user "$_pools" "$pool_num") || true
	[ -n "${CLI_CON_USER:-}" ] && _con_u="$CLI_CON_USER"
	[ -n "${CLI_DIS_USER:-}" ] && _dis_u="$CLI_DIS_USER"
	export CON_SSH_USER="${_con_u:-${CON_SSH_USER:-steve}}"
	export DIS_SSH_USER="${_dis_u:-${DIS_SSH_USER:-steve}}"

	local _kvm_pool=""
	_kvm_pool=$(_pool_conf_get "$_pools" "$pool_num" KVM_STORAGE_POOL) || true
	export KVM_STORAGE_POOL="${_kvm_pool:-${KVM_STORAGE_POOL:-}}"
}

# Full deploy to one pool: source (if --dev) + harness + extras.
# Always deploys as the pool's CON_SSH_USER (from pools.conf / CLI), so root
# pools get /root/.e2e-harness and /root/aba -- not steve's home.
# Usage: deploy_pool <pool_num> <aba_root> <deploy_config> [source_tarball]
deploy_pool() {
	local pool_num="$1"
	local aba_root="$2"
	local deploy_config="$3"
	local source_tar="${4:-}"

	_export_pool_ssh_users "$pool_num"
	local user="${CON_SSH_USER}"
	local target
	target=$(_con_target "$pool_num" "$user")

	echo -n "    con${pool_num} (${user}): "

	# Check for running suite under any user (skip unless --force)
	local _running_sess=""
	_running_sess=$(_essh "$target" "
		tmux has-session -t '$E2E_TMUX_SESSION' 2>/dev/null && echo yes && exit 0
		_su=\$(cat /tmp/e2e-suite-user 2>/dev/null) || true
		[ -z \"\$_su\" ] && exit 1
		[ \"\$_su\" = \"\$(whoami)\" ] && exit 1
		sudo -u \"\$_su\" tmux has-session -t '$E2E_TMUX_SESSION' 2>/dev/null && echo yes || exit 1
	") || _running_sess=""
	if [ "$_running_sess" = "yes" ]; then
		if [ -z "${CLI_FORCE:-}" ]; then
			echo "RUNNING (skipped -- use --force to deploy anyway)"
			return 0
		fi
		echo -n "RUNNING (hot-deploy) "
	fi

	# Source deploy (--dev mode)
	if [ -n "$source_tar" ]; then
		if sync_source "$target" "$source_tar"; then
			echo -n "source "
		else
			echo "FAILED (source deploy)"
			return 1
		fi
	fi

	# Harness deploy
	if sync_harness "$target" "$aba_root" "$deploy_config"; then
		sync_infra_aba "$pool_num" "$aba_root" || echo "WARNING: infra aba deploy to pool ${pool_num} failed"
		sync_extras "$target" "$user" "$pool_num"
		echo "+ harness done"
	else
		echo "+ harness FAILED"
		return 1
	fi
}

# Deploy harness + source/git to all pools.
# Wraps the per-pool harness deploy, dev-mode source push, and git branch sync.
# Globals: CLI_POOL_LIST, CLI_DEV, CLI_CON_USER, _RUN_DIR, _ABA_ROOT,
#          _DEPLOY_CONFIG_ENV, E2E_GIT_BRANCH, E2E_GIT_REPO_SLUG, CON_SSH_USER
_deploy_to_pools() {
	local _saved_con_ssh_user="${CON_SSH_USER:-}"
	local _saved_dis_ssh_user="${DIS_SSH_USER:-}"

	echo ""
	echo "  Deploying test harness to conN hosts ..."
	local _p target
	for _p in $CLI_POOL_LIST; do
		_export_pool_ssh_users "$_p"
		target=$(_con_target "$_p")
		if sync_harness "$target" "$_ABA_ROOT" "$_DEPLOY_CONFIG_ENV"; then
			sync_dis_aba "$_p" "$_ABA_ROOT" || echo "    WARNING: infra aba deploy to dis${_p} failed"
			sync_extras "$target" "${CON_SSH_USER}" "$_p"
			_essh "$target" "sudo loginctl enable-linger ${CON_SSH_USER}"
			# Quay mirror on disN runs as rootless podman with systemd user services;
			# without linger, services die when the SSH session ends (suite interrupt/pause).
			local _dis_tgt
			_dis_tgt=$(_dis_target "$_p")
			_essh "$_dis_tgt" "sudo loginctl enable-linger root" || true
			echo "    con${_p} (${CON_SSH_USER}): harness deployed to ~/.e2e-harness/"
		else
			echo "    con${_p} (${CON_SSH_USER}): FAILED to deploy harness (skipping)" >&2
		fi
	done
	export CON_SSH_USER="${_saved_con_ssh_user:-steve}"
	export DIS_SSH_USER="${_saved_dis_ssh_user:-steve}"

	if [ -n "${CLI_DEV:-}" ]; then
		echo ""
		echo "  Developer mode: pushing ABA source to conN hosts ..."
		local _deploy_tar _deploy_size
		_deploy_tar=$(_make_source_tar "$_ABA_ROOT") || {
			echo "  FAILED to build source tarball" >&2
			return 1
		}
		_deploy_size=$(du -h "$_deploy_tar" | cut -f1)
		echo "  Source tarball: $_deploy_size"
		for _p in $CLI_POOL_LIST; do
			_export_pool_ssh_users "$_p"
			target=$(_con_target "$_p")
			echo -n "    con${_p} (${CON_SSH_USER}): "
			if sync_source "$target" "$_deploy_tar"; then
				echo "done"
			else
				echo "FAILED"
			fi
		done
		export CON_SSH_USER="${_saved_con_ssh_user:-steve}"
		export DIS_SSH_USER="${_saved_dis_ssh_user:-steve}"
		rm -f "$_deploy_tar"

		# Store local deploy checksum for verify-code
		_record_source_deploy "$_ABA_ROOT"
	else
		# Non-dev mode: install ABA from git on any conN that doesn't have it yet.
		local _need_install=""
		for _p in $CLI_POOL_LIST; do
			_export_pool_ssh_users "$_p"
			target=$(_con_target "$_p")
			if ! _essh "$target" "test -x ~/aba/install"; then
				_need_install=1
				break
			fi
		done
		if [ -n "$_need_install" ]; then
			echo ""
			echo "  Installing ABA from git ($E2E_GIT_BRANCH) on conN hosts ..."
			for _p in $CLI_POOL_LIST; do
				_export_pool_ssh_users "$_p"
				target=$(_con_target "$_p")
				echo -n "    con${_p} (${CON_SSH_USER}): "
				if _essh "$target" "test -x ~/aba/install"; then
					echo "already installed"
				elif _essh "$target" "cd ~ && rm -rf ~/aba && bash -c \"\$(curl -fsSL https://raw.githubusercontent.com/$E2E_GIT_REPO_SLUG/refs/heads/$E2E_GIT_BRANCH/install)\" -- $E2E_GIT_BRANCH $E2E_GIT_REPO_SLUG" 2>&1; then
					echo "done"
				else
					echo "FAILED"
				fi
			done
		fi

		# After -V revert, ~/aba may exist (from snapshot) but on the wrong branch.
		# Ensure all conN hosts are on E2E_GIT_BRANCH.
		echo ""
		echo "  Ensuring ABA is on branch '$E2E_GIT_BRANCH' on conN hosts ..."
		local _cur_branch
		for _p in $CLI_POOL_LIST; do
			_export_pool_ssh_users "$_p"
			target=$(_con_target "$_p")
			echo -n "    con${_p} (${CON_SSH_USER}): "
			_cur_branch=$(_essh "$target" "cd ~/aba && git rev-parse --abbrev-ref HEAD") || _cur_branch=""
			if [ "$_cur_branch" = "$E2E_GIT_BRANCH" ]; then
				_essh "$target" "cd ~/aba && git fetch origin $E2E_GIT_BRANCH && git reset --hard FETCH_HEAD" >/dev/null
				echo "ok (already on $E2E_GIT_BRANCH)"
			elif [ -n "$_cur_branch" ]; then
				if _essh "$target" "cd ~/aba && git fetch origin $E2E_GIT_BRANCH && git checkout -B $E2E_GIT_BRANCH FETCH_HEAD" >/dev/null; then
					echo "switched $_cur_branch -> $E2E_GIT_BRANCH"
				else
					echo "FAILED to switch to $E2E_GIT_BRANCH"
				fi
			else
				echo "skipped (no git repo)"
			fi
		done
		export CON_SSH_USER="${_saved_con_ssh_user:-steve}"
		export DIS_SSH_USER="${_saved_dis_ssh_user:-steve}"
	fi
}
