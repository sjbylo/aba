#!/bin/bash
# catalog-extract-functions.sh -- Shared FBC catalog extraction functions
#
# Sourced by:
#   scripts/download-catalog-index.sh   (local catalog extraction)
#   tools/refresh-catalog-indexes.sh    (catalog refresh verification)
#
# No ABA-specific dependencies (no include_all.sh). Safe to source from
# any bash environment with jq, awk, grep, find, and base64 available.
#
# Provides:
#   _index_unquote STR              — peel wrapping ' or " from a YAML scalar
#   _index_print PKG DISPLAY CH     — one index line (display defaults to -)
#   _index_syntax_bad_lines FILE    — print malformed index lines (quoted name/channel, …)
#   _index_missing_display_lines FILE — print lines whose display name is missing (-)
#   _csv_display_name_from_b64 B64  — displayName from one olm.bundle.object blob
#   _display_name_from_json_file F  — csv.metadata or per-blob CSV decode
#   _display_name_from_yaml_file F  — YAML displayName: or per-blob CSV decode
#   _display_name_from_bundles DIR  — extract display name from bundle JSON/YAML files
#   _extract_from_json DIR PKG_SRC  — extract operator info from JSON FBC data
#   _extract_from_yaml YAML_FILE    — extract operator info from YAML FBC data
#   _extract_catalog_dir DIR OUTFILE [SKIPPED_FILE] [DEPS_FILE]
#   _catalog_deps_path CAT VER      — .index file, else the shipped catalogs/ copy
#   _catalog_load_deps VER [CAT]    — direct edges for the image set and the tools
#   _catalog_deps_closure PKG       — required packages, one per line

#
# Output format (whitespace-separated, not column-padded):
#   <package_name> <display_name_or_dash> <default_channel>
# Package and channel have no spaces. Display name may contain spaces.
# Consumers use $1 (package) and $NF (channel). Do not pad — UTF-8 marks and
# long names make fixed/dynamic column widths a lie.

# Peel a single leading/trailing ' or " from a YAML scalar. No-op if unquoted.
_index_unquote() {
	printf '%s' "$1" | sed "s/^['\"]//;s/['\"]$//"
}

# One record. Display names may contain spaces; package and channel must not.
_index_print() {
	printf '%s %s %s\n' "$1" "${2:--}" "$3"
}

# Index contract: package name and channel are never quoted. Fail any line that
# wraps $1 or $NF in " (do not relax the $NF ~ /"/ / token checks to allow ").
_index_syntax_bad_lines() {
	awk '!/^[a-z0-9][a-z0-9._-]+[[:space:]]/ || NF < 3 || $1 ~ /"/ || $NF ~ /"/ || $NF !~ /^[a-zA-Z0-9][a-zA-Z0-9._-]*$/' "$1"
}

# Missing display name is a lone "-" between package and channel.
_index_missing_display_lines() {
	awk '{
		dn = $0
		sub(/^[^[:space:]]+[[:space:]]+/, "", dn)
		sub(/[[:space:]]+[^[:space:]]+$/, "", dn)
		if (dn == "" || dn == "-") print
	}' "$1"
}

_jq_olm_package() {
	# catalog.json is often concatenated JSON values, not one document.
	jq -n -r 'inputs | (if type == "array" then .[] else . end) | select(.schema=="olm.package") | "\(.name) \(.defaultChannel)"' "$1" 2>/dev/null
}

# Why per-blob: FBC stores the CSV as base64 in olm.bundle.object (often with no
# olm.csv.metadata). Piping every blob through one base64 -d concatenates them
# into garbage. First blob is often a CRD, not the CSV. YAML catalogs hide the
# same blob — grep displayName: on the file finds nothing.
_csv_display_name_from_b64() {
	local decoded kind dn
	decoded=$(printf '%s' "$1" | base64 -d 2>/dev/null) || return 1
	kind=$(printf '%s' "$decoded" | jq -r '.kind // empty' 2>/dev/null || true)
	if [ "$kind" = "ClusterServiceVersion" ]; then
		dn=$(printf '%s' "$decoded" | jq -r '.spec.displayName // empty' 2>/dev/null || true)
		[ -n "$dn" ] && { printf '%s' "$dn"; return 0; }
	fi
	printf '%s' "$decoded" | grep -q '^kind: ClusterServiceVersion' || return 1
	dn=$(printf '%s' "$decoded" | awk '
		/^spec:/{s=1}
		s && /^  displayName:[[:space:]]*/ {
			sub(/^  displayName:[[:space:]]*/, "")
			print
			exit
		}')
	dn=$(_index_unquote "$dn")
	[ -n "$dn" ] && printf '%s' "$dn"
}

_display_name_from_json_file() {
	local f="$1" dn b64
	dn=$(jq -n -r 'inputs | (if type == "array" then .[] else . end) | select(.schema=="olm.bundle") | .properties[]? | select(.type=="olm.csv.metadata") | .value.displayName // empty' "$f" 2>/dev/null | grep -v '^$' | tail -1)
	[ -n "$dn" ] && { printf '%s' "$dn"; return 0; }
	while IFS= read -r b64; do
		[ -z "$b64" ] && continue
		dn=$(_csv_display_name_from_b64 "$b64") && { printf '%s' "$dn"; return 0; }
	done < <(jq -n -r 'inputs | (if type == "array" then .[] else . end) | select(.schema=="olm.bundle") | .properties[]? | select(.type=="olm.bundle.object") | .value.data // empty' "$f" 2>/dev/null)
	return 1
}

_yaml_display_name() {
	local raw
	raw=$(grep '^ *displayName:' "$1" 2>/dev/null | grep -v 'x-descriptors' | tail -1 | sed 's/.*displayName: *//')
	[ -n "$raw" ] || return 1
	_index_unquote "$raw"
}

_display_name_from_yaml_file() {
	local f="$1" dn b64
	dn=$(_yaml_display_name "$f") && { printf '%s' "$dn"; return 0; }
	while IFS= read -r b64; do
		[ -z "$b64" ] && continue
		dn=$(_csv_display_name_from_b64 "$b64") && { printf '%s' "$dn"; return 0; }
	done < <(grep -E '^[[:space:]]+data:[[:space:]]+[A-Za-z0-9+/=]+[[:space:]]*$' "$f" | awk '{print $2}')
	return 1
}

_display_name_from_bundles() {
	local search_dir="$1"
	local dn="" f
	while IFS= read -r -d '' f; do
		dn=$(_display_name_from_json_file "$f") && { echo "$dn"; return 0; }
	done < <(find "$search_dir" -name '*.json' -print0 2>/dev/null)
	while IFS= read -r -d '' f; do
		dn=$(_display_name_from_yaml_file "$f") && { echo "$dn"; return 0; }
	done < <(find "$search_dir" \( -name '*.yaml' -o -name '*.yml' \) -print0 2>/dev/null)
	echo ""
}

_extract_from_json() {
	local dir="$1" pkg_src="$2"

	local pkg="" def_ch=""
	read -r pkg def_ch < <(_jq_olm_package "$pkg_src") || true

	if [ -z "$pkg" ] || [ -z "$def_ch" ]; then
		local f
		for f in "$dir"/*.json; do
			[ -f "$f" ] || continue
			[ "$f" = "$pkg_src" ] && continue
			read -r pkg def_ch < <(_jq_olm_package "$f") || true
			[ -n "$pkg" ] && [ -n "$def_ch" ] && break
		done
	fi
	pkg=$(_index_unquote "$pkg")
	def_ch=$(_index_unquote "$def_ch")
	[ -z "$pkg" ] || [ -z "$def_ch" ] && return 1

	local display_name=""
	display_name=$(_display_name_from_json_file "$pkg_src") || true
	if [ -z "$display_name" ]; then
		display_name=$(_display_name_from_bundles "$dir")
	fi

	# Record before printing. The index line is this function's stdout.
	_catalog_record_deps "$dir" "$pkg" "$pkg_src"
	_index_print "$pkg" "$display_name" "$def_ch"
}

_extract_from_yaml() {
	local yf="$1"

	local pkg="" def_ch=""
	read pkg def_ch < <(awk '
		/^---/ {
			if (schema == "olm.package" && name && defch) { print name, defch; exit }
			name=""; defch=""; schema=""
		}
		/^name: /           { name=$2 }
		/^defaultChannel: / { defch=$2 }
		/^schema: /         { schema=$2 }
		END {
			if (schema == "olm.package" && name && defch) print name, defch
		}
	' "$yf" 2>/dev/null) || true
	pkg=$(_index_unquote "$pkg")
	def_ch=$(_index_unquote "$def_ch")
	[ -z "$pkg" ] || [ -z "$def_ch" ] && return 1

	local dn="" dir_path
	dir_path="$(dirname "$yf")"
	dn=$(_display_name_from_yaml_file "$yf") || true
	if [ -z "$dn" ]; then
		dn=$(_display_name_from_bundles "$dir_path")
	fi
	_catalog_record_deps "$dir_path" "$pkg" "$yf"
	_index_print "$pkg" "$dn" "$def_ch"
}

# Direct OLM requirements of one package. catalog.json is a stream of JSON
# values, not one document. Prints one package name per line.
_catalog_required_names() {
	local file=$1 pkg=$2 first
	[ -f "$file" ] || return 0
	first=$(head -c 1 "$file" 2>/dev/null || true)
	if [ "$first" = "{" ] || [ "$first" = "[" ]; then
		jq -n -r --arg pkg "$pkg" '
			inputs | (if type == "array" then .[] else . end)
			| select(.package == $pkg or .name == $pkg)
			| .properties[]?
			| select(.type == "olm.package.required")
			| .value.packageName // empty
		' "$file" 2>/dev/null | awk 'NF && !seen[$0]++'
		return 0
	fi
	# YAML catalogs use the same property. A later type: line ends the match
	# so a packageName from a different property is not collected.
	awk '
		/^---/ { req=0 }
		/type:/ && !/olm\.package\.required/ { req=0 }
		/olm\.package\.required/ { req=1; next }
		req && /packageName:/ {
			sub(/^[[:space:]]*packageName:[[:space:]]*/, "")
			gsub(/["'\'']/, "")
			sub(/[[:space:]]+$/, "")
			if ($0 != "") print
			req=0
		}
	' "$file" | awk 'NF && !seen[$0]++'
}

# catalog.json lists every bundle. bundles/ is the fallback when that file
# is not in the operator directory.
_catalog_required_from_dir() {
	local dir=$1 pkg=$2 src=$3
	local names="" latest file=""
	if [ -f "$dir/catalog.json" ]; then
		file="$dir/catalog.json"
	elif [ -n "$src" ] && [ -f "$src" ]; then
		file=$src
	fi
	if [ -n "$file" ]; then
		names=$(_catalog_required_names "$file" "$pkg")
	fi
	if [ -z "$names" ] && [ -d "$dir/bundles" ]; then
		latest=$(ls -1 "$dir/bundles" 2>/dev/null | sort -V | tail -1)
		if [ -n "$latest" ] && [ -f "$dir/bundles/$latest" ]; then
			names=$(_catalog_required_names "$dir/bundles/$latest" "$pkg")
		fi
	fi
	[ -n "$names" ] && printf '%s\n' "$names"
}

# Append "package required" lines. The caller sorts them. A package that
# requires itself is not an edge the image set can add.
_catalog_record_deps() {
	local dir=$1 pkg=$2 src=$3 dep
	[ -n "${_CATALOG_DEPS_FILE:-}" ] || return 0
	[ -n "$pkg" ] || return 0
	while IFS= read -r dep; do
		[ -n "$dep" ] || continue
		[ "$dep" = "$pkg" ] && continue
		printf '%s %s\n' "$pkg" "$dep" >> "$_CATALOG_DEPS_FILE"
	done < <(_catalog_required_from_dir "$dir" "$pkg" "$src")
}

# .index wins, including an empty file: that catalog was parsed and nothing
# was required. catalogs/ is the shipped copy used before the first download.
_catalog_deps_path() {
	local cat=$1 ver=$2 f root
	root=${ABA_ROOT:-.}
	for f in "$root/.index/${cat}-deps-v${ver}" "$root/catalogs/${cat}-deps-v${ver}"; do
		if [ -f "$f" ]; then
			printf '%s\n' "$f"
			return 0
		fi
	done
	return 1
}

# Load direct edges for one minor. $2 limits the load to one catalog.
# Returns 1 when no dependency file exists. An empty file is present.
_catalog_load_deps() {
	local ver=$1 only=${2:-} cat f name dep
	local -a cats=()
	local found=0
	declare -gA _CATALOG_DEP_OF=()
	if [ -n "$only" ]; then
		cats=("$only")
	else
		cats=(redhat-operator certified-operator community-operator)
	fi
	for cat in "${cats[@]}"; do
		f=$(_catalog_deps_path "$cat" "$ver") || continue
		found=1
		while read -r name dep _; do
			[ -n "$name" ] && [ -n "$dep" ] || continue
			case " ${_CATALOG_DEP_OF[$name]:-} " in
				*" $dep "*) ;;
				*) _CATALOG_DEP_OF[$name]="${_CATALOG_DEP_OF[$name]:-} $dep" ;;
			esac
		done < "$f"
	done
	[ "$found" -eq 1 ]
}

# Required packages of $1, not including itself. Cycles stop at a name already seen.
_catalog_deps_closure() {
	local start=$1 cur dep
	declare -A _seen=()
	local -a _q=("$start")
	_seen[$start]=1
	while [ ${#_q[@]} -gt 0 ]; do
		cur=${_q[0]}
		if [ ${#_q[@]} -eq 1 ]; then
			_q=()
		else
			_q=("${_q[@]:1}")
		fi
		for dep in ${_CATALOG_DEP_OF[$cur]:-}; do
			[ -n "$dep" ] || continue
			[ -n "${_seen[$dep]:-}" ] && continue
			_seen[$dep]=1
			printf '%s\n' "$dep"
			_q+=("$dep")
		done
	done
}

# _extract_catalog_dir CONFIGS_DIR OUTFILE [SKIPPED_FILE] [DEPS_FILE]
#   Iterate all operator subdirectories in CONFIGS_DIR, extract index data,
#   write sorted output to OUTFILE. Optionally record skipped dirs.
#   DEPS_FILE receives one "package required" line per direct requirement.
#   The index stays on stdout: a requirement is not an index line. An empty
#   deps file means the catalog was parsed and nothing was required. A missing
#   file means the caller did not ask, and the image set must not invent edges.
_extract_catalog_dir() {
	local configs_dir="$1" outfile="$2" skipped_file="${3:-/dev/null}" depsfile="${4:-}"

	if [ -n "$depsfile" ]; then
		: > "$depsfile"
	fi

	(
		set +e
		# The pipeline below is a subshell. The deps file is the way out.
		_CATALOG_DEPS_FILE=$depsfile
		for dir in "$configs_dir"/*/; do
			[ -d "$dir" ] || continue
			[[ "$(basename "$dir")" == _* ]] && continue
			if [ -f "$dir/package.json" ]; then
				_extract_from_json "$dir" "$dir/package.json"
			elif [ -f "$dir/catalog.json" ]; then
				_extract_from_json "$dir" "$dir/catalog.json"
			elif [ -f "$dir/index.json" ]; then
				_extract_from_json "$dir" "$dir/index.json"
			elif [ -f "$dir/package.yaml" ]; then
				# Some .yaml files are actually JSON (e.g. serverless-operator)
				if [[ "$(head -c1 "$dir/package.yaml")" == "{" ]]; then
					_extract_from_json "$dir" "$dir/package.yaml"
				else
					_extract_from_yaml "$dir/package.yaml"
				fi
			elif compgen -G "$dir"'*.yaml' >/dev/null 2>&1 || compgen -G "$dir"'*.yml' >/dev/null 2>&1; then
				for yf in "$dir"/*.yaml "$dir"/*.yml; do
					[ -f "$yf" ] || continue
					# Detect JSON content in .yaml files
					if [[ "$(head -c1 "$yf")" == "{" ]]; then
						_extract_from_json "$dir" "$yf" && break
					else
						_extract_from_yaml "$yf" && break
					fi
				done
			else
				_found=
				for f in "$dir"/*.json; do
					[ -f "$f" ] || continue
					if _extract_from_json "$dir" "$f"; then
						_found=1
						break
					fi
				done
				[ -z "$_found" ] && echo "$(basename "$dir")" >> "$skipped_file"
			fi
		done
	) | sort > "$outfile"
	local rc=$?
	if [ -n "$depsfile" ] && [ -f "$depsfile" ]; then
		sort -u -o "$depsfile" "$depsfile"
	fi
	return $rc
}
