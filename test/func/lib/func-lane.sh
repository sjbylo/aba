# Sourced by the functional runner. Records which unit scripts left the
# shared files alone, so a later run can start four of those at a time.
# A script that writes aba.conf, ~/.aba, or ~/bin, or that runs sudo or
# podman, stays in the serial lane.

_FUNC_LEDGER="${HOME}/.aba/func-isolate/ledger"

func_sha() {
	sha256sum "$1" | awk '{print $1}'
}

# Two hashes: aba.conf, then the names and sizes under ~/.aba and ~/bin.
# The ledger directory is left out so recording a result is not a write.
func_snap() {
	local conf="missing" tree
	if [ -f aba.conf ]; then
		conf=$(sha256sum aba.conf | awk '{print $1}')
	fi
	tree=$(find "${HOME}/.aba" "${HOME}/bin" \
		\( -path "${HOME}/.aba/func-isolate" -prune \) -o \
		-printf '%P %s %T@\n' 2>/dev/null | sort | sha256sum | awk '{print $1}')
	printf '%s %s\n' "$conf" "$tree"
}

# sudo, podman, or a listen. A mention keeps the script serial.
func_shared_tool() {
	grep -E -q '(^|[^[:alnum:]_])(sudo|podman)([^[:alnum:]_]|$)|nc -l|ncat -l|socat TCP-LISTEN' "$1"
}

func_ledger_record() {
	local path="$1" sha="$2" secs="$3" isolated="$4"
	local tmp
	mkdir -p "$(dirname "$_FUNC_LEDGER")"
	tmp=$(mktemp "${_FUNC_LEDGER}.XXXXXX")
	if [ -f "$_FUNC_LEDGER" ]; then
		awk -v p="$path" '$NF != p' "$_FUNC_LEDGER" > "$tmp" || true
	fi
	printf '%s %s %s %s\n' "$isolated" "$sha" "$secs" "$path" >> "$tmp"
	mv "$tmp" "$_FUNC_LEDGER"
}

# 0 when this exact file was isolated on a previous run.
func_ledger_isolated() {
	local path="$1" sha line got isolated
	[ -f "$_FUNC_LEDGER" ] || return 1
	func_shared_tool "$path" && return 1
	sha=$(func_sha "$path")
	line=$(awk -v p="$path" '$NF == p { line = $0 } END { print line }' "$_FUNC_LEDGER")
	[ -n "$line" ] || return 1
	isolated=${line%% *}
	got=$(printf '%s\n' "$line" | awk '{print $2}')
	[ "$isolated" = 1 ] && [ "$got" = "$sha" ]
}

# Run the named tests together. run_test is the runner's function.
# Each child writes meta: rc wrote secs sha isolated
# A script that changes shared files fails this lane and is recorded serial.
func_run_parallel() {
	local t dir n=0 i rc wrote secs sha isolated name
	dir=$(mktemp -d /tmp/aba-func/lane.XXXXXX)
	for t in "$@"; do
		n=$(( n + 1 ))
		printf '%s\n' "$t" > "$dir/$n.name"
		FUNC_LANE=parallel run_test "$t" "$dir/$n.meta" > "$dir/$n.out" 2>&1 &
		printf '%s\n' "$!" > "$dir/$n.pid"
	done
	i=1
	while [ "$i" -le "$n" ]; do
		wait "$(cat "$dir/$i.pid")" || true
		i=$(( i + 1 ))
	done
	i=1
	while [ "$i" -le "$n" ]; do
		cat "$dir/$i.out"
		name=$(cat "$dir/$i.name")
		rc=1
		wrote=1
		secs=0
		sha=""
		isolated=0
		if [ -s "$dir/$i.meta" ]; then
			read -r rc wrote secs sha isolated < "$dir/$i.meta"
		else
			echo -e "${RED}✗ FAILED${NC}: $(basename "$name" .sh) stopped before it reported a result"
		fi
		if [ "$wrote" = 1 ]; then
			isolated=0
			if [ "$rc" -eq 0 ]; then
				echo -e "${RED}✗ FAILED${NC}: $(basename "$name" .sh) wrote shared files while running beside other tests"
				rc=1
			fi
		fi
		func_ledger_record "$name" "$sha" "$secs" "$isolated"
		if [ "$rc" -eq 0 ]; then
			passed=$(( passed + 1 ))
		else
			failed=$(( failed + 1 ))
		fi
		i=$(( i + 1 ))
	done
	rm -rf "$dir"
}
