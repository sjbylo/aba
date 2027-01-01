# Sourced by the functional runner. Splits a run across the hosts named
# on the command line. The dispatcher stays on this machine and does not
# run the tests itself.
#
# A name with no dot gets .example.com. user@host is kept. This machine
# is rejected: the runner here is the dispatcher, and a local shard would
# take the same lock.

func_remote_host() {
	local h="$1" user=""
	case "$h" in
		*@*) user="${h%%@*}"; h="${h#*@}" ;;
	esac
	case "$h" in
		localhost|127.0.0.1|*.*) ;;
		*) h="${h}.example.com" ;;
	esac
	if [ -n "$user" ]; then
		printf '%s@%s\n' "$user" "$h"
	else
		printf '%s\n' "$h"
	fi
}

# 0 when the host is the machine running the dispatcher.
func_remote_is_local() {
	local h="$1" short
	h="${h#*@}"
	short=$(hostname -s 2>/dev/null || true)
	case "$h" in
		localhost|127.0.0.1|"$(hostname 2>/dev/null)"|"$(hostname -f 2>/dev/null)"|"$short")
			return 0
			;;
	esac
	return 1
}

# Assign paths to n hosts using ledger seconds. Heaviest first.
# A path with no ledger line weighs 30 seconds.
# Prints "index<TAB>path", one test per line.
func_shard_assign() {
	local n="$1" ledger="$2" p s best bi i
	shift 2
	local -a loads=()
	local tmp
	[ "$n" -ge 1 ] || return 1
	tmp=$(mktemp)
	i=0
	while [ "$i" -lt "$n" ]; do
		loads[$i]=0
		i=$(( i + 1 ))
	done
	for p in "$@"; do
		s=30
		if [ -f "$ledger" ]; then
			s=$(awk -v p="$p" '$NF == p { sec = $3 } END { if (sec == "") sec = 30; print sec }' "$ledger")
		fi
		printf '%s\t%s\n' "$s" "$p" >> "$tmp"
	done
	while IFS=$(printf '\t') read -r s p; do
		[ -n "$p" ] || continue
		bi=0
		best=${loads[0]}
		i=1
		while [ "$i" -lt "$n" ]; do
			if [ "${loads[$i]}" -lt "$best" ]; then
				best=${loads[$i]}
				bi=$i
			fi
			i=$(( i + 1 ))
		done
		loads[$bi]=$(( ${loads[$bi]} + s ))
		printf '%s\t%s\n' "$bi" "$p"
	done < <(sort -nr -k1,1 "$tmp")
	rm -f "$tmp"
}

# git ls-files skips aba.conf and images.conf. They are gitignored, and
# the tests read them. It also skips .git, and some tests run git.
# Print a null-separated list for tar --null -T. root is the checkout.
func_remote_pack_list() {
	local root="$1" out="$2"
	git -C "$root" ls-files -co --exclude-standard -z > "$out" || return 1
	if [ -f "$root/aba.conf" ]; then
		printf 'aba.conf\0' >> "$out"
	fi
	if [ -f "$root/images.conf" ]; then
		printf 'images.conf\0' >> "$out"
	fi
	if [ -e "$root/.git" ]; then
		printf '.git\0' >> "$out"
	fi
	# Installer blobs are gitignored. The bundle test links them instead of
	# downloading them again on every pool.
	local _blob
	for _blob in \
		mirror/quay/mirror-registry-amd64.tar.gz \
		mirror/docker/docker-reg-image-amd64.tgz \
		mirror/omr/omr-image-amd64.tgz
	do
		if [ -f "$root/$_blob" ]; then
			printf '%s\0' "$_blob" >> "$out"
		fi
	done
}

# FUNC_MODE, FUNC_HOSTS, FUNC_FORCE, and FUNC_DRY are set by the runner.
# unit_tests, integration_tests, and env_tests are the runner's arrays.
# Caller is at the repo root.
func_remote_dispatch() {
	local -a hosts=() tests=()
	local h n i state payload list assign rc failed
	local -a pids=()

	for h in "${FUNC_HOSTS[@]}"; do
		[ -n "$h" ] || continue
		if func_remote_is_local "$h" || func_remote_is_local "$(func_remote_host "$h")"; then
			echo "Error: $h is this machine. Name the other hosts. This machine runs them." >&2
			return 1
		fi
		h=$(func_remote_host "$h")
		hosts+=("$h")
	done
	n=${#hosts[@]}
	if [ "$n" -lt 1 ]; then
		echo "Error: no hosts" >&2
		return 1
	fi

	case "$FUNC_MODE" in
		--unit) tests=("${unit_tests[@]}") ;;
		--integration) tests=("${integration_tests[@]}") ;;
		--env) tests=("${env_tests[@]}") ;;
		--all|*) tests=("${unit_tests[@]}" "${integration_tests[@]}") ;;
	esac

	assign=$(mktemp)
	func_shard_assign "$n" "${HOME}/.aba/func-isolate/ledger" "${tests[@]}" > "$assign"

	if [ "$FUNC_DRY" = 1 ]; then
		echo "Dry run. No host is contacted."
		i=0
		while [ "$i" -lt "$n" ]; do
			echo ""
			echo "Host ${hosts[$i]}"
			awk -F '\t' -v i="$i" '$1 == i { print "  " $2 }' "$assign"
			i=$(( i + 1 ))
		done
		rm -f "$assign"
		return 0
	fi

	i=0
	while [ "$i" -lt "$n" ]; do
		if ! state=$(ssh -F "$HOME/.aba/ssh.conf" "${hosts[$i]}" 'tmux has-session -t e2e-suite 2>/dev/null && echo BUSY || echo FREE'); then
			echo "Error: cannot reach ${hosts[$i]}" >&2
			rm -f "$assign"
			return 1
		fi
		if [ "$state" = "BUSY" ] && [ "$FUNC_FORCE" != 1 ]; then
			echo "Error: ${hosts[$i]} has an e2e suite running. Not starting functional tests there." >&2
			echo "Wait until that suite finishes, or pass --force." >&2
			rm -f "$assign"
			return 1
		fi
		i=$(( i + 1 ))
	done

	payload=$(mktemp)
	list=$(mktemp)
	if ! func_remote_pack_list "$PWD" "$list"; then
		echo "Error: could not list the checkout. Run this from the aba repo." >&2
		rm -f "$assign" "$payload" "$list"
		return 1
	fi
	tar --null -czf "$payload" -T "$list"
	rm -f "$list"

	mkdir -p /tmp/aba-func
	i=0
	while [ "$i" -lt "$n" ]; do
		awk -F '\t' -v i="$i" '$1 == i { print $2 }' "$assign" > "/tmp/aba-func/shard.$i"
		echo "Syncing ${hosts[$i]} ($(wc -l < "/tmp/aba-func/shard.$i") tests)"
		if ! ssh -F "$HOME/.aba/ssh.conf" "${hosts[$i]}" 'rm -rf "$HOME/aba-func" && mkdir -p "$HOME/aba-func" && tar -C "$HOME/aba-func" --no-same-owner -xzf -' < "$payload"; then
			echo "Error: sync to ${hosts[$i]} failed" >&2
			rm -f "$assign" "$payload"
			return 1
		fi
		if ! ssh -F "$HOME/.aba/ssh.conf" "${hosts[$i]}" 'cat > "$HOME/aba-func/.func-shard"' < "/tmp/aba-func/shard.$i"; then
			echo "Error: could not write the test list on ${hosts[$i]}" >&2
			rm -f "$assign" "$payload"
			return 1
		fi
		i=$(( i + 1 ))
	done
	rm -f "$assign" "$payload"

	i=0
	while [ "$i" -lt "$n" ]; do
		echo "Starting ${hosts[$i]}"
		ssh -F "$HOME/.aba/ssh.conf" "${hosts[$i]}" 'cd "$HOME/aba-func" && test/func/run-all-tests.sh --shard "$HOME/aba-func/.func-shard"' > "/tmp/aba-func/out.$i" 2>&1 &
		pids[$i]=$!
		i=$(( i + 1 ))
	done

	failed=0
	i=0
	while [ "$i" -lt "$n" ]; do
		rc=0
		wait "${pids[$i]}" || rc=$?
		echo ""
		echo "======== ${hosts[$i]} rc=$rc ========"
		cat "/tmp/aba-func/out.$i"
		if [ "$rc" -ne 0 ]; then
			failed=$(( failed + 1 ))
		fi
		i=$(( i + 1 ))
	done
	if [ "$failed" -ne 0 ]; then
		echo "Hosts failed: $failed of $n" >&2
		return 1
	fi
	echo "Hosts failed: 0 of $n"
	return 0
}
