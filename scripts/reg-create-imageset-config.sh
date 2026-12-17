#!/bin/bash
# INTENT:      Generate data/imageset-config.yaml for oc-mirror from config files
# CALLED BY:   mirror/Makefile (data/imageset-config.yaml target)
# CWD:         mirror/
# REQUIRES:    aba.conf (ocp_version, ocp_channel, op_sets, ops),
#              mirror.conf (optional ocp_upgrade_to, catalog_versions, op_sets/ops overrides),
#              .index/ catalogs (for operator channel resolution; with catalog_versions=all
#              in cross-minor upgrade mode the indexes of both the source and target minor)
# PRODUCES:    data/imageset-config.yaml, touches data/.created after generation
# GUARDS:
#   - Skips regeneration if the ISC stands alone or is strictly newer than data/.created
#   - In bundle mode (.bundle exists): prints info message explaining ISC is preserved
#   - In non-bundle mode: prints warning with instructions to force regeneration
# IDEMPOTENT:  Yes (same config inputs produce same ISC; user edits are preserved)
# ENV:         INFO_ABA (default: 1 when called from make)

# Generate the imageset configuration file for oc-mirror (used by save, sync, and load workflows).

# CWD is set by mirror/Makefile to the correct mirror directory

# Enable INFO messages by default when called directly from make
# (unless explicitly disabled by parent process via --quiet)
[ -z "${INFO_ABA+x}" ] && export INFO_ABA=1

[ -n "${ABA_ROOT:-}" ] || { echo "Always run aba, abatui or make commands. Otherwise set/export ABA_ROOT first" >&2; exit 1; }
source "$ABA_ROOT/scripts/include_all.sh"
# Dependency edges recorded when the catalog index was parsed.
source "$ABA_ROOT/scripts/catalog-extract-functions.sh"

[ "$1" = "-f" ] && _isc_force=$2 && shift 2

aba_debug "Starting: $0 $* in $PWD"

umask 077

# aba.conf is sourced first (global defaults), then mirror.conf (per-mirror overrides).
# mirror.conf can override ops and op_sets to use different operators per mirror directory.
aba_debug "Loading configuration files"
source <(normalize-aba-conf)
source <(normalize-mirror-conf)

verify-aba-conf || aba_abort "$_ABA_CONF_ERR"
verify-mirror-conf || aba_abort "Invalid or incomplete mirror.conf. Check the errors above and fix mirror/mirror.conf."
# --arch selects the release for this run. A mirror_arch= line is ignored.
apply_mirror_arch
aba_debug "Configuration validated"

# Note that any existing data/* files will not be deleted
mkdir -p data

# --- Operator resolution helpers ---

# Return 0 (true) if the display name adds information beyond the operator package name.
# Skip comments when the display name is just a reformatted version of the op name
# (e.g. web-terminal -> "Web Terminal") -- only add when genuinely different
# (e.g. cincinnati-operator -> "OpenShift Update Service").
_display_name_adds_info() {
	local op_name="$1" display_name="$2"

	local norm_op="${op_name%-operator-rh}"
	norm_op="${norm_op%-operator}"
	norm_op="${norm_op%-rh}"
	norm_op="${norm_op//-/ }"
	norm_op="${norm_op,,}"

	local norm_dn="${display_name,,}"

	local word filtered_op="" filtered_dn=""
	for word in $norm_op; do
		[[ "$word" == "operator" ]] || filtered_op+="$word "
	done
	for word in $norm_dn; do
		[[ "$word" == "operator" ]] || filtered_dn+="$word "
	done
	norm_op="${filtered_op% }"
	norm_dn="${filtered_dn% }"

	local all_found=true
	for word in $norm_op; do
		[[ "$norm_dn" != *"$word"* ]] && { all_found=false; break; }
	done
	$all_found && return 1

	all_found=true
	for word in $norm_dn; do
		[[ "$norm_op" != *"$word"* ]] && { all_found=false; break; }
	done
	$all_found && return 1

	return 0
}

# Resolve operators from op_sets and ops into JSON for the Jinja template.
# Outputs a JSON array of catalog objects on stdout.
# All user messages go to stderr.
_resolve_operators_json() {
	local catalog_ver="$1"

	# Track added operators for dedup
	declare -A _added_ops
	local _op_count=0
	# One read of each catalog index. Lookup is then a hash, not a grep.
	# First catalog in dist_catalogs wins (redhat, then certified, then community).
	declare -A _idx_cat=()
	declare -A _idx_channel=()
	declare -A _idx_display=()
	# Channel pins from name:channel entries, keyed by package name.
	declare -A _pin=()
	# Entries are queued, then resolved: a pin read later (in ops) must reach
	# a package that an earlier set file or a dependency adds.
	local -a _todo_op=() _todo_grp=()

	# Per-catalog package lists (arrays of JSON strings)
	local _redhat_pkgs=()
	local _certified_pkgs=()
	local _community_pkgs=()

	# Special "all" operator set — mirrors entire redhat catalog.
	# This does not read the dependency file: the catalog is already complete.
	if echo "$op_sets" | grep -qe "^all$" -e "^all," -e ",all$" -e ",all,"; then
		aba_success "Adding all redhat-operator operators (catalog v$catalog_ver) to your image-set config file!" >&2
		echo '[{"catalog":"'"$(dist_catalog_ref redhat-operator "$catalog_ver")"'","all":true,"packages":[]}]'
		return 0
	fi

	# aba.conf ops= stays the names that were typed. Requirements are added
	# only here. No file means this catalog was parsed before dependencies
	# were recorded, so leave the image set as it is today.
	_catalog_load_deps "$catalog_ver" || true

	# Verify catalog index files exist
	local _cat_errors="" _cat
	for _cat in $(dist_catalogs); do
		if [ ! -s "$ABA_ROOT/.index/${_cat}-index-v${catalog_ver}" ]; then
			_cat_errors=1
			aba_warn "Missing operator catalog file: $ABA_ROOT/.index/${_cat}-index-v${catalog_ver}" >&2
		fi
	done
	if [ "$_cat_errors" ]; then
		aba_abort \
			"Cannot add required operators to the image-set config file!" \
			"Your options are:" \
			"- Refresh any existing catalog files by running: 'rm -f $ABA_ROOT/.index/redhat-operator-index-v${catalog_ver}*' and try again." \
			"- run 'aba show-operators --refresh' to download the catalog file again." \
			"- Re-download the operator catalog:  aba show-operators --refresh" \
			"- Check access to registry is working: 'curl -IL http://registry.redhat.io/v2'"
	fi

	# Resolve a single operator: look up in the in-memory index, add to the right catalog's package list
	_resolve_op() {
		local _op="$1" _group_label="$2" _required_by="${3:-}"
		local _found_cat _op_name _op_channel _op_display _dep

		# Skip duplicates. A requirement that is already in the set is quiet:
		# the operator listed it, and saying so for every requirement is noise.
		[ -n "${_added_ops[$_op]+x}" ] && {
			if [ -z "$_required_by" ]; then
				aba_info "Operator '$_op' already added. Skipping..." >&2
			fi
			return 0
		}

		_found_cat="${_idx_cat[$_op]:-}"
		if [ -z "$_found_cat" ]; then
			if [ -n "$_required_by" ]; then
				aba_warn "Operator '$_op' (required by '$_required_by') not found in any catalog for $(dist_display) $catalog_ver -- skipping" >&2
			else
				aba_warn "Operator '$_op' (from set '$_group_label') not found in any catalog for $(dist_display) $catalog_ver -- skipping" >&2
			fi
			return 0
		fi

		_op_name=$_op
		_op_channel=${_pin[$_op]:-${_idx_channel[$_op]}}
		_op_display=${_idx_display[$_op]}
		# oc-mirror refuses a filter that drops the catalog's default channel.
		local _op_default=""
		[ "$_op_channel" != "${_idx_channel[$_op]}" ] && _op_default=$_op_channel

		_added_ops["$_op"]=1
		_op_count=$(( _op_count + 1 ))

		# Build display comment
		local _comment=""
		if [ -n "$_op_display" ] && [ "$_op_display" != "-" ] && _display_name_adds_info "$_op_name" "$_op_display"; then
			_comment="$_op_display"
		fi

		# Build JSON object for this package
		local _pkg_json
		_pkg_json=$(printf '{"name":"%s","channel":"%s","default_channel":"%s","comment":"%s","group":"%s"}' \
			"$_op_name" "$_op_channel" "$_op_default" "$_comment" "$_group_label")

		# Add to the right catalog array
		case "$_found_cat" in
			redhat-operator)    _redhat_pkgs+=("$_pkg_json") ;;
			certified-operator) _certified_pkgs+=("$_pkg_json") ;;
			community-operator) _community_pkgs+=("$_pkg_json") ;;
		esac

		# Say this only after the package was added. The group stays the
		# set the operator asked for, so the image set comment does not change.
		if [ -n "$_required_by" ]; then
			aba_info "Adding $_op (required by $_required_by)" >&2
		fi
		for _dep in ${_CATALOG_DEP_OF[$_op]:-}; do
			[ -n "$_dep" ] || continue
			_resolve_op "$_dep" "$_group_label" "$_op"
		done
	}

	# Read each catalog once. A later lookup does not start grep or awk.
	local _file _line _name _channel _display _n _i _op
	local -a _f=() _op_names=()
	for _cat in $(dist_catalogs); do
		_file="$ABA_ROOT/.index/${_cat}-index-v${catalog_ver}"
		[ -s "$_file" ] || continue
		while IFS= read -r _line || [ -n "$_line" ]; do
			[ -n "$_line" ] || continue
			read -ra _f <<< "$_line"          # split the line into the array _f
			_n=${#_f[@]}
			[ "$_n" -ge 1 ] || continue
			_name=${_f[0]}
			# An earlier catalog already owns this name.
			[ -n "${_idx_cat[$_name]+x}" ] && continue   # ${var+x} is set when the key exists
			_channel=${_f[$((_n - 1))]}    # last word
			_display=""
			if [ "$_n" -gt 2 ]; then
				_display=${_f[1]}
				_i=2
				while [ "$_i" -lt $((_n - 1)) ]; do
					_display+=" ${_f[_i]}"
					_i=$((_i + 1))
				done
			fi
			_idx_cat[$_name]=$_cat
			_idx_channel[$_name]=$_channel
			_idx_display[$_name]=$_display
		done < "$_file"
	done

	# Queue one entry. The last pin read wins; an entry without one keeps it.
	_queue_op() {
		if [[ "$1" == *:* ]]; then
			# verify-aba-conf checks ops=, but not the lines of a set file.
			if ! _valid_channel_name "${1#*:}"; then
				aba_warn "Operator '$1' (from set '$2') has an invalid channel -- skipping" >&2
				return 0
			fi
			_pin[${1%%:*}]=${1#*:}
		fi
		_todo_op+=("${1%%:*}")
		_todo_grp+=("$2")
	}

	# Build source label for the info line
	local _src_parts=""
	[ "$op_sets" ] && _src_parts="op_sets: $op_sets"
	[ "$ops" ] && _src_parts="${_src_parts:+$_src_parts, }ops: $ops"   # ${var:+text} inserts text only when var is non-empty
	aba_info "Adding operators to the image-set config file [$_src_parts] (catalog v$catalog_ver) ..." >&2

	# Color the name list once. Stderr: stdout of this function is the JSON.
	# Same test as echo_white, but fd 1 here is the JSON pipe, so test stderr.
	local _color_names=0 _ncolors=0
	if [ -z "${PLAIN_OUTPUT:-}" ] && [ -t 2 ]; then
		_ncolors=$(tput colors 2>/dev/null || echo 0)
		[ "${_ncolors:-0}" -ge 8 ] && _color_names=1
	fi

	# Process operator sets
	local _set_name
	for _set_name in $(echo "$op_sets" | tr "," " "); do
		if [ -s "$ABA_ROOT/templates/operator-set-${_set_name}" ]; then
			_op_names=()
			while IFS= read -r _line || [ -n "$_line" ]; do
				_line=${_line%%#*}         # ${var%%pat} drops from the first # to the end
				_line="${_line#"${_line%%[![:space:]]*}"}"   # trim left
				_line="${_line%"${_line##*[![:space:]]}"}"   # trim right
				[ -n "$_line" ] || continue
				_op_names+=("$_line")
			done < "$ABA_ROOT/templates/operator-set-${_set_name}"

			aba_info -n "${_set_name}: " >&2
			if [ "${#_op_names[@]}" -gt 0 ]; then
				[ "$_color_names" -eq 1 ] && tput setaf 7 >&2
				for _op in "${_op_names[@]}"; do
					echo -n "$_op " >&2
				done
				[ "$_color_names" -eq 1 ] && tput sgr0 >&2
			fi
			echo >&2
			if [ "${#_op_names[@]}" -gt 0 ]; then
				for _op in "${_op_names[@]}"; do
					_queue_op "$_op" "$_set_name"
				done
			fi
		else
			aba_warn \
				"Missing operator set file: 'templates/operator-set-${_set_name}'." \
				"Please adjust your operator settings (in aba.conf) or create the missing file: aba -d mirror catalog"
		fi
	done

	# Process individual operators
	if [ "$ops" ]; then
		_op_names=()
		IFS=',' read -ra _f <<< "$ops"   # split the comma list into _f
		for _op in "${_f[@]}"; do
			_op="${_op#"${_op%%[![:space:]]*}"}"   # trim left
			_op="${_op%"${_op##*[![:space:]]}"}"   # trim right
			[ -n "$_op" ] || continue
			_op_names+=("$_op")
		done

		aba_info -n "misc: " >&2
		if [ "${#_op_names[@]}" -gt 0 ]; then
			[ "$_color_names" -eq 1 ] && tput setaf 7 >&2
			for _op in "${_op_names[@]}"; do
				echo -n "$_op " >&2
			done
			[ "$_color_names" -eq 1 ] && tput sgr0 >&2
		fi
		echo >&2
		if [ "${#_op_names[@]}" -gt 0 ]; then
			for _op in "${_op_names[@]}"; do
				_queue_op "$_op" "misc"
			done
		fi
	fi

	_i=0
	while [ "$_i" -lt "${#_todo_op[@]}" ]; do
		_resolve_op "${_todo_op[$_i]}" "${_todo_grp[$_i]}"
		_i=$(( _i + 1 ))
	done

	aba_debug "Number of operators included: $_op_count" >&2

	# Build the JSON array of catalog objects
	_build_catalog_json() {
		local _cat_name="$1" _cat_registry="$2"
		shift 2
		local _pkgs=("$@")

		[ ${#_pkgs[@]} -eq 0 ] && return

		printf '{"catalog":"%s","all":false,"packages":[' "$_cat_registry"
		local _first=true
		for _p in "${_pkgs[@]}"; do
			$_first || printf ','
			printf '%s' "$_p"
			_first=false
		done
		printf ']}'
	}

	local _catalogs=()
	local _rj _cj _cmj

	_rj=$(_build_catalog_json "redhat" "$(dist_catalog_ref redhat-operator "$catalog_ver")" "${_redhat_pkgs[@]+"${_redhat_pkgs[@]}"}")
	[ -n "$_rj" ] && _catalogs+=("$_rj")

	_cj=$(_build_catalog_json "certified" "$(dist_catalog_ref certified-operator "$catalog_ver")" "${_certified_pkgs[@]+"${_certified_pkgs[@]}"}")
	[ -n "$_cj" ] && _catalogs+=("$_cj")

	_cmj=$(_build_catalog_json "community" "$(dist_catalog_ref community-operator "$catalog_ver")" "${_community_pkgs[@]+"${_community_pkgs[@]}"}")
	[ -n "$_cmj" ] && _catalogs+=("$_cmj")

	# Output final JSON array
	printf '['
	local _first=true
	for _c in "${_catalogs[@]}"; do
		$_first || printf ','
		printf '%s' "$_c"
		_first=false
	done
	printf ']'
}

# ISC regeneration guard:
#   Regenerate when ABA should write the file: it is missing or empty, or
#   .created exists and the file is not strictly newer. That covers the
#   generated copy, including equal timestamps on s390x.
#   Skip when the caller owns it. A standalone file has no .created because
#   the caller put it there. Regenerating would replace their mirror contents.
#   Deleting .created does not regenerate: the file then stands alone and
#   is caller-owned. Force with: aba --force -d mirror imagesetconf
if [ "${_isc_force:-}" != "no" ] && [ -n "${_isc_force:-}" ] || \
   [ ! -s data/imageset-config.yaml ] || \
   { [ -f data/.created ] && [ ! data/imageset-config.yaml -nt data/.created ]; }; then
	aba_debug "Generating new imageset-config.yaml"
	{ [ ! "$ocp_channel" ] || [ ! "$ocp_version" ]; } && aba_abort "ocp_channel or ocp_version incorrectly defined in aba.conf"

	export ocp_ver_major=$(echo $ocp_version | cut -d. -f1-2)

	# No channels block: the release is a digest. Resolve it before rendering
	# so a failed lookup leaves an existing image set file untouched.
	export release_ref=""
	if ! dist_supports_channels; then
		if [ "${ocp_upgrade_to:-}" ] && [ "$ocp_upgrade_to" != "$ocp_version" ]; then
			dist_stop_unsupported "mirroring an upgrade target"
		fi
		_ref_rc=0
		release_ref="$(dist_release_payload_ref "$ocp_version" "$ocp_channel")" || _ref_rc=$?
		if [ "$_ref_rc" -ne 0 ] && [ "${excl_platform:-}" ]; then
			release_ref="(not resolved, platform excluded)"
		elif [ "$_ref_rc" -eq 1 ]; then
			aba_abort \
				"Cannot find the release image digest of $ocp_version (channel $ocp_channel)." \
				"It is read from $(dist_cli_base_url "$ocp_version")/release.txt." \
				"Check that ocp_version is a published build and that GitHub can be reached."
		elif [ "$_ref_rc" -ne 0 ]; then
			aba_abort \
				"Cannot read the release image manifest of $ocp_version from $(dist_release_payload_repo)." \
				"release.txt names a manifest list, and the image of architecture $ARCH is needed." \
				"The release signature belongs to that image." \
				"Check that the registry can be reached and that skopeo is installed."
		fi
	fi

	# Upgrade mode: export target version variables for the Jinja template
	export ocp_upgrade_to="${ocp_upgrade_to:-}"
	export tgt_major=""
	if [ "$ocp_upgrade_to" ] && [ "$ocp_upgrade_to" != "$ocp_version" ]; then
		# Guard: target must be > source (upgrades only, not downgrades)
		if ! is_version_greater "$ocp_upgrade_to" "$ocp_version"; then
			# Stale target — clear it and proceed without upgrade mode
			aba_warn "ocp_upgrade_to ($ocp_upgrade_to) is lower than ocp_version ($ocp_version) — ignoring."
			replace-value-conf -q -n ocp_upgrade_to -v "" -f mirror.conf
			ocp_upgrade_to=""
		else
			export tgt_major=$(echo "$ocp_upgrade_to" | cut -d. -f1-2)

			# Same reject as --upgrade-to, save, and sync.
			upgrade_path_or_abort "$ocp_version" "$ocp_upgrade_to" "$ocp_channel"

			if [ "${excl_platform:-}" ]; then
				aba_debug "Upgrade target set ($ocp_version → $ocp_upgrade_to) but release images excluded"
			else
				aba_info "Upgrade mode: $ocp_version → $ocp_upgrade_to (channel ${ocp_channel}-${tgt_major}, shortestPath)"
			fi

			_upath=$(compute_upgrade_path "$ocp_version" "$ocp_upgrade_to" "${ocp_channel}-${tgt_major}" 2>/dev/null) || true
			export upgrade_path="${_upath:-}"
			if [[ -n "$_upath" ]]; then
				aba_debug "Upgrade path: $_upath"
			fi
		fi
	fi

	aba_info "Generating image set configuration: data/imageset-config.yaml ..."
	[ ! "$excl_platform" ] && aba_debug "OpenShift platform release images for 'v$ocp_version', channel '$ocp_channel' and arch '$ARCH'"

	aba_debug Values: ARCH=$ARCH ocp_channel=$ocp_channel ocp_version=$ocp_version ocp_upgrade_to=$ocp_upgrade_to

	# Resolve operators into JSON for the template
	export json_operators_data='[]'
	export has_operators=false
	_op_catalog_vers="${tgt_major:-$ocp_ver_major}"
	if [ "${excl_operators:-}" ]; then
		aba_debug "Operators excluded (excl_operators=$excl_operators)"
	elif [ "$ops" ] || [ "$op_sets" ]; then
		# For cross-minor upgrades, use the target version's catalog. catalog_versions=all
		# also adds the source version's catalog, for a registry filled only from this
		# archive: the cluster runs the source minor (and needs its catalogs) until upgraded.
		if [ "${catalog_versions:-}" ] && [ "$catalog_versions" != "all" ]; then
			aba_warn "Unknown value catalog_versions=$catalog_versions in mirror.conf, expected 'all'. Ignoring it."
		fi
		if [ "${tgt_major:-}" ] && [ "$tgt_major" != "$ocp_ver_major" ]; then
			if [ "${catalog_versions:-}" = "all" ]; then
				_op_catalog_vers="$ocp_ver_major $tgt_major"
				aba_debug "Upgrade mode (catalog_versions=all): adding operator catalog indexes v$ocp_ver_major (source) and v$tgt_major (target)"
			else
				aba_debug "Upgrade mode: using operator catalog index v$tgt_major (target) instead of v$ocp_ver_major"
			fi
		fi
		# Each call runs in a subshell, so aba_abort inside it does not stop this script.
		json_operators_data=""
		for _op_catalog_ver in $_op_catalog_vers; do
			if ! _op_json=$(_resolve_operators_json "$_op_catalog_ver"); then
				aba_abort "Operator resolution failed (see errors above)."
			fi
			# Concatenate the JSON arrays of catalog objects
			_op_json="${_op_json#\[}"
			_op_json="${_op_json%\]}"
			[ "$_op_json" ] && json_operators_data="${json_operators_data:+$json_operators_data,}$_op_json"
		done
		json_operators_data="[$json_operators_data]"
		has_operators=true
	else
		aba_info "No operators to add to the image-set config file since values ops or op_sets not defined in aba.conf or mirror.conf."
	fi

	# Merge additional images from images.conf files
	export json_additional_images
	if [ "${excl_additional:-}" ]; then
		json_additional_images='[]'
		aba_debug "Additional images excluded (excl_additional=$excl_additional)"
	else
		json_additional_images=$(_merge_images_conf .)
		if [ "$json_additional_images" != "[]" ]; then
			_img_count=$(echo "$json_additional_images" | python3 -c "import sys,json; print(len(json.load(sys.stdin)))" 2>/dev/null || echo "?")
			aba_info "Additional images: $_img_count image(s) from images.conf"
		fi
	fi

	# Atomic write: render to temp file, then move into place
	_tmp_isc=$(mktemp data/imageset-config.yaml.XXXXXX) || aba_abort "Cannot create temp file in data/"
	"$ABA_ROOT/scripts/j2" "$ABA_ROOT/templates/imageset-config.yaml.j2" > "$_tmp_isc"

	[ "$excl_platform" ] && sed -i -E "/ platform:/,/ graph: (true|false)/ s/^/#/" "$_tmp_isc" && aba_debug "Excluded platform images (excl_platform=$excl_platform)"

	# Add friendly comments when sections are excluded (aba.conf toggles)
	if [ "$excl_platform" ]; then
		sed -i '1a # NOTE: Platform/release images excluded (excl_platform in aba.conf)' "$_tmp_isc"
	fi
	if [ "${excl_operators:-}" ]; then
		sed -i '/^#  operators:/i # NOTE: Operator images excluded (excl_operators in aba.conf)' "$_tmp_isc"
	fi
	if [ "${excl_additional:-}" ] && ! grep -q 'additionalImages:' "$_tmp_isc"; then
		echo '# NOTE: Additional images excluded (excl_additional in aba.conf)' >> "$_tmp_isc"
	fi

	mv -f "$_tmp_isc" data/imageset-config.yaml
	touch data/.created

	aba_success "Image set config file created: mirror/data/imageset-config.yaml"
	[ ! "$ops" ] && [ ! "$op_sets" ] && \
		aba_info "To add operators, set 'op_sets' or 'ops' in aba.conf, then re-run 'aba save' or 'aba sync'."
	if [ ! "${_ABA_BUNDLE_MODE:-}" ]; then
		aba_info "For advanced customization, edit this file directly (your edits will be preserved)."
	fi
else
	aba_debug "Using existing imageset-config.yaml (not regenerating)"

	# Insert user-managed notice if the user edited the ISC and it's not already marked.
	# When the user deletes the file (or resets via TUI), ABA regenerates from the
	# template and the notice is naturally absent.
	if ! grep -q "^# This file .* is user-managed" data/imageset-config.yaml 2>/dev/null; then
		_mir_name=$(basename "$PWD")
		# Clean up whitespace, mark as user-managed, insert notice after header
		sed -i -e '/[^[:space:]]/,$!d' -e 's/[[:space:]]*$//' -e :a -e '/^[[:space:]]*$/{$d;N;ba' -e '}' \
			-e "s/^# File generated by ABA/# File originally generated by ABA/" \
			-e "/^# File originally generated by ABA/a # This file (${_mir_name}/data/imageset-config.yaml) is user-managed. To regenerate: delete this file, or run aba --force -d ${_mir_name} imagesetconf" \
			data/imageset-config.yaml
	fi

	if [ -f ../.bundle ]; then
		if [ -f data/.isc-pinned ]; then
			aba_info "Preserving user-customized imageset-config from bundle (pinned)."
		else
			aba_info "Preserving bundled imageset-config (matches saved images). Will unlock after 'aba load'."
		fi
	else
		aba_warn "Image set config (data/imageset-config.yaml) was modified by user — preserving edits (not regenerating)." \
			"To force regeneration: aba --force -d mirror imagesetconf"
	fi
fi
