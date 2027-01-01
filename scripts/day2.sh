#!/bin/bash -e
# Run some day 2 changes
# Set up cluster trust CA with the internal registry's Root CA
# Configure OperatorHub using the internal mirror registry.
# Apply IDMS/ITMS resource files created by oc-mirror v2 (aba -d mirror sync or load)
# For disconnected environments, disable online public catalog sources
# Install any CatalogSources
# Apply any user-provided custom manifests from day2-custom-manifests/ in cluster folder
# Note: https://docs.redhat.com/en/documentation/openshift_container_platform/4.21/html-single/registry/index#images-configuration-cas_configuring-registry-operator

# `day2.sh plan` prints this object's steps and exits. The caller submits
# them. Answer before loading cluster config: a connected cluster returns
# below without a plan, and this query must not.
if [ "${1:-}" = "plan" ]; then
	cat <<'EOF'
PLAN|access|Accessing cluster|3
PLAN|credentials|Registry credentials|5
PLAN|trustca|Registry trust CA|5
PLAN|resources|IDMS/ITMS resources|10
PLAN|catalogs|CatalogSources|10
PLAN|signatures|Release signatures|5
PLAN|manifests|Custom manifests|5
PLAN|stabilize|Cluster stabilization|20
EOF
	exit 0
fi

# aba upgrade passes --skip-manifests: it needs only the mirror config here.
opt_skip_manifests=
[ "${1:-}" = "--skip-manifests" ] && opt_skip_manifests=1

[ -n "${ABA_ROOT:-}" ] || { echo "Always run aba, abatui or make commands. Otherwise set/export ABA_ROOT first" >&2; exit 1; }
source "$ABA_ROOT/scripts/include_all.sh"

aba_debug "Starting: $0 $* in $PWD"

umask 077

source <(normalize-aba-conf)
source <(normalize-cluster-conf)
# TODO(ADR-017): image_source is a scalar today — only one mirror per cluster dir.
# Planned: comma-separated list so day2 loops over all mirrors in one pass.
# See BACKLOG "Multi-value image_source" and devel/adr/017-multi-value-image-source.md
export regcreds_dir=$HOME/.aba/mirror/${image_source:-mirror}
export regcreds_display="${image_source:-mirror}/regcreds"
source <(normalize-mirror-conf)

verify-aba-conf || aba_abort "$_ABA_CONF_ERR"
verify-cluster-conf || exit 1
verify-mirror-conf || aba_abort "Invalid or incomplete mirror.conf. Check the errors above and fix mirror/mirror.conf."

# Stop processing (CatalogSources and Signatures etc) if this cluster is a connected cluster!
if ! image_source_is_mirror; then
	aba_info "This cluster connects directly to the internet (image_source=$image_source)."
	aba_info "OperatorHub is already configured to pull from public registries — no mirror integration needed."

	exit 0
fi

# Progress: declare all steps upfront for TUI progress dialog
"$ABA_ROOT/scripts/progress-plan.sh" day2

aba_progress "START|access"

"$ABA_ROOT/scripts/cli-install-all.sh" --wait oc

aba_info "Accessing the cluster ..."

# Private copy. The login below must not rewrite the install kubeconfig.
use_cluster_auth || { aba_progress "FAIL|access"; aba_abort "kubeconfig not found for this cluster"; }

# Fast fail if cluster API is unreachable
cluster_api_reachable "$KUBECONFIG" || { aba_progress "FAIL|access"; aba_abort "Cluster API is not reachable. Is the cluster running?"; }

aba_debug "Running: oc whoami --request-timeout=20s"
if ! oc whoami --request-timeout='20s' >/dev/null 2>/dev/null; then
	aba_debug "Running: oc whoami (with KUBECONFIG=$KUBECONFIG)"
	if ! oc whoami >/dev/null; then
		aba_warn "Unable to access the cluster using KUBECONFIG=$KUBECONFIG"

		. <(aba login)

		aba_debug "Running: oc whoami --request-timeout=20s (after login)"
		if ! oc whoami --request-timeout='20s' >/dev/null; then
			aba_progress "FAIL|access"
			aba_abort "Unable to log into the cluster" 
		fi
	fi
fi

warn_if_cluster_unstable

aba_progress "DONE|access"

# Restart OSUS pod early if graph-image was updated since the pod started.
# oc-mirror creates updateService.yaml when it builds/updates the graph-image.
# If that file is newer than the running OSUS pod, the pod has stale graph data.
# Restarting here lets the pod rebuild in parallel with the rest of day2 work.
_us_file="mirror/data/working-dir/cluster-resources/updateService.yaml"
_osus_restarted=""
if [ -f "$_us_file" ]; then
	_osus_upstream=$(oc get clusterversion version -o jsonpath='{.spec.upstream}' 2>/dev/null) || _osus_upstream=""
	if [ -n "$_osus_upstream" ]; then
		_us_ts=$(stat -c %Y "$_us_file" 2>/dev/null) || _us_ts=0
		_pod_start_iso=$(oc get pod -n openshift-update-service -l app=osus \
			-o jsonpath='{.items[0].status.startTime}' 2>/dev/null) || _pod_start_iso=""
		_pod_start_ts=0
		[ -n "$_pod_start_iso" ] && _pod_start_ts=$(date -d "$_pod_start_iso" +%s 2>/dev/null) || _pod_start_ts=0
		if [ "$_us_ts" -gt "$_pod_start_ts" ] 2>/dev/null; then
			aba_info "Graph data updated since OSUS pod started — restarting OSUS pod to refresh update graph ..."
			oc delete pod -n openshift-update-service -l app=osus --grace-period=0 2>/dev/null || true
			_osus_restarted=1
		else
			aba_debug "OSUS pod already newer than updateService.yaml — no restart needed"
		fi
	fi
fi

aba_info "What this 'day2' script does:"
aba_info "- Ensure the cluster's global pull secret includes mirror registry credentials."
aba_info "- Add the internal mirror registry's Root CA to the cluster trust store."
aba_info "- Configure OperatorHub to integrate with the internal mirror registry."
aba_info "- Apply any/all idms/itms resource files under aba/mirror/data/working-dir/cluster-resources that were created by oc-mirror (aba -d mirror sync or load)."
aba_info "- For fully disconnected environments, disable online public catalog sources."
aba_info "- Install any CatalogSources found under working-dir/cluster-resources."
aba_info "- Apply any release image signatures found under working-dir/cluster-resources."
if [ ! "${opt_skip_manifests:-}" ]; then
	aba_info "- Apply any user-provided custom manifests from day2-custom-manifests/ directory."
fi
echo

aba_progress "START|credentials"

# Ensure the cluster's global pull secret includes mirror registry credentials.
# ABA-installed clusters already have these from install-config, but imported
# clusters (aba import) or externally installed clusters will not.
_mirror_ps="$regcreds_dir/pull-secret-mirror.json"
if [ -s "$_mirror_ps" ]; then
	_mirror_auth=$(jq -r ".auths[\"$reg_host:$reg_port\"].auth // empty" "$_mirror_ps" 2>/dev/null)
	if [ "$_mirror_auth" ]; then
		_cluster_ps=$(oc get secret/pull-secret -n openshift-config \
			--template='{{index .data ".dockerconfigjson" | base64decode}}' 2>/dev/null)

		if [ -z "$_cluster_ps" ] || ! echo "$_cluster_ps" | jq empty 2>/dev/null; then
			aba_warn "Could not read cluster global pull secret — skipping credential injection"
		else
			_cluster_auth=$(echo "$_cluster_ps" | jq -r ".auths[\"$reg_host:$reg_port\"].auth // empty" 2>/dev/null)
			if [ "$_cluster_auth" != "$_mirror_auth" ]; then
				aba_info "Adding mirror registry credentials ($reg_host:$reg_port) to cluster global pull secret ..."
				_merged_ps=$(echo "$_cluster_ps" | jq --argjson mirror "$(cat "$_mirror_ps")" '.auths += $mirror.auths')
				if [ -z "$_merged_ps" ] || ! echo "$_merged_ps" | jq empty 2>/dev/null; then
					aba_warn "Failed to merge mirror credentials into pull secret — skipping"
				else
					_tmp_ps=$(mktemp)
					echo "$_merged_ps" > "$_tmp_ps"
					oc set data secret/pull-secret -n openshift-config --from-file=.dockerconfigjson="$_tmp_ps"
					rm -f "$_tmp_ps"
					aba_success "Mirror registry credentials added to cluster global pull secret"
				fi
			else
				aba_debug "Cluster global pull secret already contains mirror registry credentials"
			fi
		fi
	fi
fi


# Check if the default catalog sources need to be disabled (e.g. air-gapped)
if image_source_is_mirror; then
	aba_debug "Running: oc patch OperatorHub cluster --type json (disable default sources)"
	oc patch OperatorHub cluster --type json \
		-p '[{"op": "add", "path": "/spec/disableAllDefaultSources", "value": true}]' >/dev/null
	aba_info "Disabled default catalog sources (disconnected mode)"
else
	aba_info "Assuming internet connection (e.g. proxy) in use, not disabling default catalog sources"
fi

aba_progress "DONE|credentials"
aba_progress "START|trustca"

# Workaround: https://access.redhat.com/solutions/5514331
# Fixes 'Imagestream openshift/oauth-proxy x509 certificate signed by unknown authority'
aba_info "Adding mirror registry CA to cluster trust store"
aba_debug "Running: oc get cm registry-config -n openshift-config"
cm_existing=$(oc get cm registry-config -n openshift-config 2>/dev/null || true)
# Detect whether this mirror's CA needs to be added to the cluster trust bundle.
# Cases: (a) configmap doesn't exist at all, (b) configmap exists but has no key
# for this mirror (multi-mirror: another mirror's CA is already there), or
# (c) key exists but cert content has changed (registry reinstalled with new CA).
_cert_changed=""
_cert_new_key=""
_existing_bundle=""
if [ -s "$regcreds_dir/rootCA.pem" ] && [ "$cm_existing" ]; then
	_cm_key="${reg_host}..${reg_port}"
	_existing_bundle=$(oc get cm registry-config -n openshift-config -o go-template='{{index .data "'"$_cm_key"'"}}' 2>/dev/null || true)
	# go-template returns literal "<no value>" for missing keys
	[ "$_existing_bundle" = "<no value>" ] && _existing_bundle=""
	_new_cert_body=$(grep -v '^-' "$regcreds_dir/rootCA.pem" | tr -d '[:space:]')
	if [ -z "$_existing_bundle" ]; then
		_cert_new_key=1
		_cert_changed=1
	else
		_bundle_body=$(echo "$_existing_bundle" | grep -v '^-' | tr -d '[:space:]')
		if [ -n "$_new_cert_body" ] && [ -n "$_bundle_body" ] && \
		   ! echo "$_bundle_body" | grep -qF "$_new_cert_body"; then
			_local_fp=$(openssl x509 -noout -fingerprint -in "$regcreds_dir/rootCA.pem" 2>/dev/null || true)
			aba_warn "Registry CA has changed. Appending new CA to the cluster trust bundle." \
				"New CA:  $_local_fp"
			_cert_changed=1
		fi
	fi
fi
if [ -s "$regcreds_dir/rootCA.pem" ] && { [ ! "$cm_existing" ] || [ "$_cert_changed" ]; }; then
	aba_info "Adding the trust CA of the registry ($reg_host) ..."
	if [ "$_cert_new_key" ]; then
		# Configmap exists but has no key for this mirror (multi-mirror scenario).
		# Patch to add the new key without overwriting other mirrors' CAs.
		aba_info "Adding mirror CA ($reg_host:$reg_port) to existing trust bundle"
		_ca_value=$(awk '{printf "%s\\n", $0}' "$regcreds_dir/rootCA.pem")
		oc patch configmap registry-config -n openshift-config \
			--type merge -p '{"data":{"'"${reg_host}..${reg_port}"'":"'"$_ca_value"'"}}'
	elif [ "$_cert_changed" ] && [ -n "$_existing_bundle" ]; then
		# Same key, different cert -- append new cert to existing bundle
		export additional_trust_bundle="${_existing_bundle}
$(cat "$regcreds_dir/rootCA.pem")"
		aba_info "Appending new CA to existing trust bundle"
		aba_debug "Running: $ABA_ROOT/scripts/j2 ... | oc apply -f - (trust bundle configmap)"
		"$ABA_ROOT/scripts/j2" "$ABA_ROOT/templates/cm-additional-trust-bundle.j2" | oc apply -f -
	else
		# No configmap at all -- create fresh
		export additional_trust_bundle=$(cat "$regcreds_dir/rootCA.pem")
		aba_debug "Running: $ABA_ROOT/scripts/j2 ... | oc apply -f - (trust bundle configmap)"
		"$ABA_ROOT/scripts/j2" "$ABA_ROOT/templates/cm-additional-trust-bundle.j2" | oc apply -f -
	fi
	aba_info "Using root CA file at $regcreds_display/rootCA.pem"

	_day2_patch_additional_ca() {
		aba_debug "Running: oc patch image.config.openshift.io cluster (additionalTrustedCA)"
		oc patch image.config.openshift.io cluster \
			--type='json' \
			-p='[{"op": "add", "path": "/spec/additionalTrustedCA", "value": {"name": "registry-config"}}]' \
			>/dev/null 2>&1
	}

	if ! aba_wait_show "Patching cluster trust CA" 5 180 _day2_patch_additional_ca; then
		aba_progress "FAIL|trustca"
		aba_abort "Timed out patching cluster trust CA (3 min)"
	fi

	aba_info "Waiting for cluster to accept the new registry CA before continuing ..."

	_day2_imagestream_available() {
		aba_debug "Running: oc get imagestream"
		oc get imagestream >/dev/null 2>&1
	}

	if ! aba_wait_show "Waiting for imagestream API" 5 180 _day2_imagestream_available; then
		aba_progress "FAIL|trustca"
		aba_abort "Timed out waiting for imagestream API (3 min)"
	fi

	_day2_oauth_proxy_available() {
		aba_debug "Running: oc get imagestream -n openshift oauth-proxy"
		oc get imagestream -n openshift oauth-proxy >/dev/null 2>&1
	}

	if ! aba_wait_show "Waiting for oauth-proxy imagestream" 5 180 _day2_oauth_proxy_available; then
		aba_progress "FAIL|trustca"
		aba_abort "Timed out waiting for oauth-proxy imagestream (3 min)"
	fi

	aba_debug "Running: oc get imagestream -n openshift oauth-proxy -o yaml"
	if oc get imagestream -n openshift oauth-proxy -o yaml 2>&1 | grep -qi "unknown authority"; then
		aba_info "Waiting for registry CA trust to propagate to the cluster ..."
		aba_debug "Running: oc delete imagestream -n openshift oauth-proxy"
		oc delete imagestream -n openshift oauth-proxy >/dev/null 2>&1 || true

		_day2_oauth_proxy_recreated() {
			aba_debug "Running: oc get imagestream -n openshift oauth-proxy"
			oc get imagestream -n openshift oauth-proxy >/dev/null 2>&1
		}

		if ! aba_wait_show "Waiting for oauth-proxy imagestream recreation" 10 360 _day2_oauth_proxy_recreated; then
			aba_progress "FAIL|trustca"
			aba_abort "Timed out waiting for oauth-proxy imagestream recreation (6 min)"
		fi
	else
		aba_info "Registry CA trust already propagated."
	fi
	# Note, might still need to restart operators, e.g. 'oc delete pod -l name=jaeger-operator -n openshift-distributed-tracing'
else
	aba_info "Registry trust bundle already added (cm registry-config -n openshift-config). Assuming workaround has already been applied or not necessary."
fi

aba_progress "DONE|trustca"

apply_custom_manifests() {
	# Apply user-provided custom manifests from day2-custom-manifests/ in cluster folder.
	# Supports two modes:
	#   1. Waved: numbered subdirs (10-ns/, 20-app/) applied in sort -V order.
	#      Optional .wait file in a wave dir gates the next wave via oc wait.
	#   2. Flat (legacy): all .yaml/.yml files applied in alphabetical order.
	# Mode is auto-detected: if ANY numbered subdir exists, waved mode is used.

	local custom_manifest_dir="$PWD/day2-custom-manifests"

	if [ ! -d "$custom_manifest_dir" ]; then
		aba_info "No custom manifests directory found at $custom_manifest_dir (this is optional)"
		return 0
	fi

	# Inner helper: apply a list of manifest files (one per line on stdin)
	_apply_manifest_list() {
		local _success=0 _fail=0
		local _file
		while IFS= read -r _file; do
			[ -z "$_file" ] && continue
			local _rel="${_file#"$custom_manifest_dir"/}"
			if [ ! -s "$_file" ]; then
				aba_warn "Skipping empty file: $_rel"
				_fail=$(( _fail + 1 ))
				continue
			fi
			aba_info "oc apply -f $_rel"
			if oc apply -f "$_file"; then
				_success=$(( _success + 1 ))
			else
				aba_warn "Failed to apply: $_rel (continuing)"
				_fail=$(( _fail + 1 ))
			fi
		done
		[ $_success -gt 0 ] && aba_success "Applied $_success manifest(s) in this batch"
		[ $_fail -gt 0 ] && aba_warn "Failed $_fail manifest(s) in this batch"

		# This helper always succeeds: per-file failures are warnings, not errors.
		# Without an explicit return, a batch with no failures ends on a false test
		# and returns 1, which under this script's `-e` aborted the wave loop after
		# the first wave that worked.
		return 0
	}

	# Detect waved mode: any numbered subdir?
	local _waves
	_waves=$(find "$custom_manifest_dir" -maxdepth 1 -type d -name '[0-9]*' 2>/dev/null | sort -V)

	if [ -z "$_waves" ]; then
		# --- Flat (legacy) mode ---
		local found_files
		found_files="$(find "$custom_manifest_dir" -type f \( -name '*.yaml' -o -name '*.yml' \) | sort)"
		local file_count
		file_count="$(printf '%s\n' "$found_files" | grep -c . || true)"

		if [ "$file_count" -eq 0 ]; then
			aba_debug "No custom manifest files (.yaml/.yml) found in $custom_manifest_dir"
			return 0
		fi

		aba_info "Found $file_count custom manifest file(s) (flat mode)"
		aba_info "Applying user-provided custom manifests ..."
		echo "$found_files" | _apply_manifest_list
		return 0
	fi

	# --- Waved mode ---
	aba_info "Waved manifest application detected"

	# Also collect any top-level (non-subdir) manifests to apply first
	local _top_files
	_top_files=$(find "$custom_manifest_dir" -maxdepth 1 -type f \( -name '*.yaml' -o -name '*.yml' \) | sort)
	if [ "$_top_files" ]; then
		aba_info "Applying top-level manifests (before waves) ..."
		echo "$_top_files" | _apply_manifest_list
	fi

	local _wave_num=0
	while IFS= read -r _wave_dir; do
		[ -z "$_wave_dir" ] && continue
		_wave_num=$(( _wave_num + 1 ))
		local _wave_name
		_wave_name=$(basename "$_wave_dir")

		local _wave_files
		_wave_files=$(find "$_wave_dir" -type f \( -name '*.yaml' -o -name '*.yml' \) | sort)

		if [ -z "$_wave_files" ]; then
			aba_debug "Wave $_wave_name: no manifest files, skipping"
			continue
		fi

		local _wf_count
		_wf_count=$(echo "$_wave_files" | grep -c . || true)
		aba_info "Wave $_wave_name: applying $_wf_count manifest(s) ..."
		echo "$_wave_files" | _apply_manifest_list

		# Process .wait gate if present
		local _wait_file="$_wave_dir/.wait"
		if [ -f "$_wait_file" ]; then
			aba_info "Wave $_wave_name: processing .wait gate ..."
			while IFS= read -r _wait_line; do
				# Skip empty lines and comments
				[[ -z "$_wait_line" || "$_wait_line" =~ ^[[:space:]]*# ]] && continue
				aba_info "oc wait $_wait_line"
				local _wait_args=()
				read -ra _wait_args <<< "$_wait_line"
				if ! oc wait "${_wait_args[@]}"; then
					aba_abort "Wait gate failed in wave $_wave_name: oc wait $_wait_line" \
						"Fix the issue and re-run: aba -d <cluster> day2"
				fi
			done < "$_wait_file"
		fi
	done <<< "$_waves"

	aba_success "Waved manifest application complete ($_wave_num wave(s) processed)"
	return 0
}


####################################
# Only oc-mirror v2 is supported now
# Note for oc-mirror v2:
# resources/idms-oc-mirror.yaml
# mirror/data/working-dir/cluster-resources/itms-oc-mirror.yaml
# ls mirror/data/working-dir/cluster-resources/{idms,itms}*yaml

working_dir="mirror/data/working-dir"

ns=openshift-marketplace

if [ -d "$working_dir/cluster-resources" ]; then
	_our_host="${reg_host}:${reg_port}"
	_our_host_short="${reg_host%%.*}"

	aba_progress "START|resources"

	# Apply any idms/itms files created by oc-mirror v2.
	# Detect name collisions: if an existing resource with the same name points
	# to a different registry, suffix ours to avoid overwriting the other mirror's entries.
	for f in $(ls $working_dir/cluster-resources/{idms,itms}*yaml 2>/dev/null || true) 
	do
		if [ -s "$f" ]; then
			_res_name=$(awk '/^  name:/{print $2; exit}' "$f")
			_res_kind=$(awk '/^kind:/{print $2; exit}' "$f")
			_needs_rename=""
			if [ "$_res_name" ]; then
				_existing_mirror=""
				case "$_res_kind" in
					ImageDigestMirrorSet)
						_existing_mirror=$(oc get imagedigestmirrorset "$_res_name" \
							-o jsonpath='{.spec.imageDigestMirrors[0].mirrors[0]}' 2>/dev/null) || true ;;
					ImageTagMirrorSet)
						_existing_mirror=$(oc get imagetagmirrorset "$_res_name" \
							-o jsonpath='{.spec.imageTagMirrors[0].mirrors[0]}' 2>/dev/null) || true ;;
				esac
				if [ "$_existing_mirror" ]; then
					_existing_host="${_existing_mirror%%/*}"
					[ "$_existing_host" != "$_our_host" ] && _needs_rename=1
				fi
			fi
			if [ "$_needs_rename" ]; then
				_new_name="${_res_name}-${_our_host_short}"
				aba_info "Renaming $_res_kind '$_res_name' -> '$_new_name' (existing resource serves from ${_existing_host})"
				sed "s/  name: ${_res_name}$/  name: ${_new_name}/" "$f" | oc apply -f -
			else
				aba_info "oc apply -f $f"
				oc apply -f "$f"
			fi
		else
			aba_warn "no such file: $f"
		fi
	done

	aba_progress "DONE|resources"
	aba_progress "START|catalogs"

	# Apply any CatalogSource files created by oc-mirror v2
	cs_file_list=$(ls $working_dir/cluster-resources/cs-*-index*yaml 2>/dev/null || true)

	# Only warn about missing CatalogSources when operators are actually in the ISC.
	# If the ISC has no operators section, CatalogSource files are expected to be absent.
	if [ ! "$cs_file_list" ]; then
		_isc="mirror/data/imageset-config.yaml"
		if [ -f "$_isc" ] && grep -q '^[[:space:]]*operators:' "$_isc"; then
			aba_warn -p IMPORTANT \
				"No CatalogSource files found under $working_dir/cluster-resources" \
				"Your imageset-config.yaml includes operators, but no CatalogSource files were generated." \
				"Run 'aba -d mirror sync' or 'aba -d mirror save' (transfer ISC and archive files), then 'aba -d mirror load' to mirror operator images."
		else
			aba_info "No operators configured — skipping CatalogSource setup."
		fi
	fi

	cs_applied=()

	# Pre-scan: detect multi-mirror scenario and collect existing CS images.
	# If any existing CatalogSource (not managed by marketplace-operator)
	# points to a different registry, suffix ALL of our CatalogSources.
	# Also build an image list so we can skip duplicates later.
	_multi_mirror=""
	_existing_cs_images=""
	_existing_cs=""
	while IFS='|' read -r _cs_name _cs_image _cs_managed; do
		[ -z "$_cs_image" ] && continue
		# A version-suffixed CatalogSource (e.g. redhat-operators-v4-21) does not count as
		# serving its image: the standard name must still move to it when it becomes the
		# only catalog of its family
		[[ "$_cs_name" =~ ^(redhat|certified|community)-operators-v[0-9]+-[0-9]+(-.+)?$ ]] || \
			_existing_cs_images="${_existing_cs_images}${_cs_image}"$'\n'
		_existing_cs="${_existing_cs}${_cs_name}|${_cs_image}"$'\n'
		_cs_host=$(echo "$_cs_image" | cut -d/ -f1)
		if [ "$_cs_host" != "$_our_host" ] && [ "$_cs_managed" != "marketplace-operator" ]; then
			_multi_mirror=1
			aba_info "Multi-mirror detected: existing CatalogSource '$_cs_name' serves from $_cs_host"
		fi
	done < <(oc get catalogsource -n "$ns" \
		-o jsonpath='{range .items[*]}{.metadata.name}|{.spec.image}|{.metadata.annotations.operatorframework\.io/managed-by}{"\n"}{end}' 2>/dev/null || true)

	# Fetch the catalog (index) names and adjust them to suit the standard names
	_cs_standard_name() {
		local _n
		# Extract the base catalog name and normalize it
		# Example filename: cs-redhat-operator-index.yaml
		_n=${1#*cs-}            # remove everything up to 'cs-'
		_n=${_n%-index*}        # remove everything from '-index' onward

		# Normalize standard names
		case "$_n" in
			redhat-operator)	_n="redhat-operators" ;;
			certified-operator)	_n="certified-operators" ;;
			community-operator)	_n="community-operators" ;;
		esac
		echo "$_n"
	}

	# A bundle made in upgrade mode carries the catalogs of two OCP minors per family
	# (e.g. redhat-operator-index v4.20 and v4.21). oc-mirror names their files by digest,
	# so read each catalog's minor to give them distinct names. The catalog matching the
	# cluster's minor keeps the standard name, so Subscriptions using it follow the cluster
	# (and move to the new minor when day2 runs after the cluster upgrade).
	declare -A _cs_family_count=() _cs_family_minors=() _cs_minor=() _cs_std_given=()
	_cs_applied=()
	_cluster_minor=""
	for f in $cs_file_list; do
		[ -s "$f" ] || continue
		cs_name=$(_cs_standard_name "$f")
		_cs_family_count[$cs_name]=$(( ${_cs_family_count[$cs_name]:-0} + 1 ))
	done
	for f in $cs_file_list; do
		[ -s "$f" ] || continue
		cs_name=$(_cs_standard_name "$f")
		[ "${_cs_family_count[$cs_name]}" -gt 1 ] || continue
		if [ ! "$_cluster_minor" ]; then
			# Use history[Completed] not desired.version: desired flips as soon as an upgrade is requested
			aba_debug "Running: oc get clusterversion version (completed history)"
			_cluster_ver=$(oc get clusterversion version \
				-o jsonpath='{.status.history[?(@.state=="Completed")].version}' 2>/dev/null \
				| awk '{print $1}') || _cluster_ver=""
			_cluster_minor=$(_ver_minor "${_cluster_ver:-$ocp_version}")
		fi
		_cs_file_image=$(awk '/image:/{print $2; exit}' "$f")
		_cs_minor[$f]=$(catalog_image_minor "$_cs_file_image" "$regcreds_dir/pull-secret-mirror.json" "$regcreds_dir/rootCA.pem")
		[ "${_cs_minor[$f]}" ] || aba_warn "Cannot read the $(dist_display) version of catalog image $_cs_file_image (is the mirror registry reachable?)" \
			"Its CatalogSource gets a name derived from the file name: $f"
		_cs_family_minors[$cs_name]+=" ${_cs_minor[$f]}"
	done

	# Name of the CatalogSource that already serves this image.
	# Prefer the name this run would apply. A version-suffixed catalog
	# (redhat-operators-v4-21) is not the one dedup treats as serving it.
	_cs_serving_name() {
		local want_name="$1" image="$2" existing="$3"
		local name img serving=""
		while IFS='|' read -r name img; do
			[ "$img" = "$image" ] || continue
			[[ "$name" =~ ^(redhat|certified|community)-operators-v[0-9]+-[0-9]+(-.+)?$ ]] && continue
			serving="$name"
			[ "$name" = "$want_name" ] && break
		done <<< "$existing"
		printf '%s\n' "$serving"
	}

	for f in $cs_file_list
	do
		if [ ! -s "$f" ]; then
			echo_red "Error: CatalogSource file does not exist: [$f]" >&2
			
			continue
		fi

		cs_name=$(_cs_standard_name "$f")

		if [ ! "$cs_name" ]; then
			echo_red "Error: Cannot parse CatalogSource name: [$f]" >&2

			continue
		fi

		_cs_multi_version=""
		if [ "${_cs_family_count[$cs_name]:-0}" -gt 1 ]; then
			_cs_multi_version=1
			# File id for catalogs of unknown minor, e.g. sha256-69ac9 from cs-redhat-operator-index-sha256-69ac9.yaml
			_cs_file_id=$(basename "$f" .yaml)
			_cs_file_id=${_cs_file_id##*-index}
			_cs_file_id=${_cs_file_id#-}
			# shellcheck disable=SC2086 # word-split the list of minors
			_cs_preferred=$(catalog_source_preferred_minor "$_cluster_minor" ${_cs_family_minors[$cs_name]})
			_cs_std="$cs_name"
			cs_name=$(catalog_source_name "$cs_name" "${_cs_minor[$f]}" "$_cs_preferred" "${_cs_family_count[$cs_name]}" "${_cs_file_id:-index}")
			# No catalog minor of this family could be read: the first catalog keeps the
			# standard name, so Subscriptions using it still resolve
			if [ ! "$_cs_preferred" ] && [ ! "${_cs_std_given[$_cs_std]:-}" ]; then
				cs_name="$_cs_std"
				_cs_std_given[$_cs_std]=1
			fi
		fi

		if [ "$_multi_mirror" ]; then
			# A catalog of several minors keeps an unsuffixed name it already has from this
			# mirror, as it is always applied by name (no skip on an already served image)
			if [ "$_cs_multi_version" ] && awk -F'|' -v n="$cs_name" -v h="$_our_host/" '$1 == n && index($2, h) == 1 {f = 1} END {exit !f}' <<< "$_existing_cs"; then
				aba_debug "Keeping CatalogSource name $cs_name, it is already served from this mirror"
			else
				cs_name="${cs_name}-${_our_host_short}"
			fi
		fi

		# Skip if an existing CatalogSource already serves the same image.
		# This avoids duplicates when day2 runs again from the same mirror
		# after multi-mirror suffixing was triggered by another mirror's CS.
		# Catalogs of several minors are always applied by name: after a cluster
		# upgrade the standard name must move to the catalog of the new minor.
		_cs_file_image=$(awk '/image:/{print $2; exit}' "$f")
		if [ ! "$_cs_multi_version" ] && [ "$_cs_file_image" ] && echo "$_existing_cs_images" | grep -qxF "$_cs_file_image"; then
			aba_info "CatalogSource image already served by an existing CatalogSource, skipping: $cs_name"
			# A retry after a failed READY wait must not return success while
			# the catalog pod is still crashlooping. Wait for the object that
			# already serves this image.
			_serving=$(_cs_serving_name "$cs_name" "$_cs_file_image" "$_existing_cs")
			if [ -n "$_serving" ]; then
				cs_applied+=("$_serving")
			fi
			continue
		fi
		_cs_applied+=("$cs_name|$_cs_file_image")

		aba_info Applying CatalogSource: $cs_name
		aba_debug "Running: cat $f | sed ... | oc apply -f - (CatalogSource $cs_name)"
	       	cat $f | sed "s/name: cs-.*-index.*/name: $cs_name/g" | oc apply -f - # 2>/dev/null

		aba_info "Patching CatalogSource display name for $cs_name: $cs_name ($reg_host)"
		aba_debug "Running: oc patch CatalogSource $cs_name -n $ns --type merge (displayName)"
		oc patch CatalogSource $cs_name  -n $ns --type merge -p '{"spec": {"displayName": "'$cs_name' ('$reg_host')"}}'

		aba_info "Patching CatalogSource poll interval for $cs_name to 2m"
		aba_debug "Running: oc patch CatalogSource $cs_name -n $ns --type merge (pollInterval)"
		oc patch CatalogSource $cs_name  -n $ns --type merge -p '{"spec": {"updateStrategy": {"registryPoll": {"interval": "2m"}}}}'

		cs_applied+=("$cs_name")
	done

	# Wait for each applied CatalogSource to become READY, sequentially.
	# Order: fastest (smallest image) to slowest (largest image):
	#   certified-operators ~1.1 GB, community-operators ~1.2 GB, redhat-operators ~1.8 GB
	# By the time the slower ones are checked, they've had extra time to start.
	# One shared budget for ALL catalogs (not per-catalog) — failing catalogs must
	# not multiply wall-clock wait (3× budget would be terrible UX).
	_cs_budget=480   # 8 minutes shared across all CatalogSources
	_cs_deadline=$(( $(date +%s) + _cs_budget ))
	_cs_wait_order=(certified-operators community-operators redhat-operators)
	cs_failed=0

	_cs_wait_one() {
		local cs_name="$1"
		local _remain=$(( _cs_deadline - $(date +%s) ))
		if [ "$_remain" -le 0 ]; then
			echo_red "Error: CatalogSource wait budget (${_cs_budget}s) exhausted; $cs_name still not READY." >&2
			cs_failed=1
			return 1
		fi
		if aba_wait_show "Waiting for CatalogSource $cs_name" 5 "$_remain" \
			"[ \"\$(oc -n $ns get catalogsource $cs_name -o jsonpath='{.status.connectionState.lastObservedState}' 2>/dev/null)\" = READY ]"; then
			aba_success "CatalogSource $cs_name is ready!"
			return 0
		fi
		echo_red "Error: CatalogSource $cs_name failed to become READY in time." >&2
		cs_failed=1
		return 1
	}

	for cs_name in "${_cs_wait_order[@]}"; do
		# cs_applied holds catalogs applied this run and catalogs already
		# serving this mirror's image. Both have to reach READY.
		_applied=false
		for _a in "${cs_applied[@]}"; do
			[[ "$_a" == "$cs_name" ]] && _applied=true && break
		done
		[[ "$_applied" == "false" ]] && continue

		# Already READY? Announce and move on
		_state=$(oc -n "$ns" get catalogsource "$cs_name" -o jsonpath='{.status.connectionState.lastObservedState}' 2>/dev/null) || _state=""
		if [ "$_state" = "READY" ]; then
			aba_success "CatalogSource $cs_name is ready!"
			continue
		fi

		_cs_wait_one "$cs_name"
	done

	# Also wait for any non-standard catalogs (e.g. multi-mirror suffixed names)
	for cs_name in "${cs_applied[@]}"; do
		case "$cs_name" in
			certified-operators|community-operators|redhat-operators) continue ;;
		esac
		_state=$(oc -n "$ns" get catalogsource "$cs_name" -o jsonpath='{.status.connectionState.lastObservedState}' 2>/dev/null) || _state=""
		if [ "$_state" = "READY" ]; then
			aba_success "CatalogSource $cs_name is ready!"
			continue
		fi
		_cs_wait_one "$cs_name"
	done

	[ "$cs_failed" = "1" ] && aba_progress "FAIL|catalogs" && aba_abort "One or more CatalogSources failed to become READY. Check the errors above."

	# When the standard name moved to another minor's catalog (cluster upgraded, or only
	# one catalog of the family is left), the old version-suffixed CatalogSource now serves
	# the same image twice. Remove it, unless a Subscription still uses it.
	if [ ${#_cs_applied[@]} -gt 0 ]; then
		aba_debug "Running: oc get subscriptions.operators.coreos.com -A -o jsonpath='{range .items[*]}{.spec.source}{\"\\n\"}{end}'"
		if ! _sub_sources=$(oc get subscriptions.operators.coreos.com -A -o jsonpath='{range .items[*]}{.spec.source}{"\n"}{end}'); then
			aba_warn "Cannot list Subscriptions, not removing duplicate CatalogSources"
		else
			_applied_names=$(printf '%s\n' "${_cs_applied[@]}" | cut -d'|' -f1)
			_applied_images=$(printf '%s\n' "${_cs_applied[@]}" | cut -d'|' -f2)
			while IFS='|' read -r _cs_name _cs_image; do
				[[ "$_cs_name" =~ ^(redhat|certified|community)-operators-v[0-9]+-[0-9]+(-${_our_host_short})?$ ]] || continue
				echo "$_applied_names" | grep -qxF "$_cs_name" && continue
				echo "$_applied_images" | grep -qxF "$_cs_image" || continue
				if echo "$_sub_sources" | grep -qxF "$_cs_name"; then
					aba_info "CatalogSource $_cs_name duplicates another CatalogSource but is used by a Subscription, keeping it"
					continue
				fi
				aba_info "Deleting CatalogSource $_cs_name (its catalog is now served under another name)"
				exec_cmd="oc delete catalogsource $_cs_name -n $ns"
				aba_debug "Running: $exec_cmd"
				$exec_cmd || aba_warn "Failed to delete CatalogSource $_cs_name, delete it manually if it is not needed"
			done <<< "$_existing_cs"
		fi
	fi

	aba_info "Showing status of all CatalogSource resources:"
	exec_cmd="oc get CatalogSource -A"
	aba_debug "Running: $exec_cmd"
	$exec_cmd

	aba_progress "DONE|catalogs"
	aba_progress "START|signatures"

	sig_file=$working_dir/signature-configmap-merged.json
	[ -s "$sig_file" ] || sig_file=$working_dir/cluster-resources/signature-configmap.json
	if [ -s "$sig_file" ]; then
		aba_info "Applying signatures from: $sig_file ..."
		if oc get configmap mirrored-release-signatures -n openshift-config-managed >/dev/null 2>&1; then
			# Merge new signatures into existing ConfigMap (additive).
			# oc apply would prune signatures from prior syncs because
			# last-applied-configuration tracks the previous key set.
			oc patch configmap mirrored-release-signatures -n openshift-config-managed \
				--type=merge -p "$(jq '{binaryData: .binaryData}' "$sig_file")"
		else
			oc apply -f "$sig_file"
		fi
	else
		aba_info "No Signature files found in $working_dir/cluster-resources" >&2
	fi

	aba_progress "DONE|signatures"
else
	aba_progress "DONE|resources"
	aba_progress "DONE|catalogs"
	aba_progress "DONE|signatures"
	# FIXME: Only show warning IF the mirror has been used for this cluster
	aba_warn "Missing oc-mirror working directory: $PWD/mirror/data/working-dir"
	aba_warn -p IMPORTANT \
		"No cluster resource files found (CatalogSource, idms/itms ...) " \
		"This usually occurs when ABA has not yet pushed any operator images to your mirror registry — either because mirroring" \
		"hasn’t been run, or it wasn’t done from this host." \
		"If the registry was filled using another method, you must manually create and apply the required CatalogSources for the operators." \
		"If the oc-mirror data/working-dir/ is on another host, copy the directory to this host and try again!" 

		#"This usually means that ABA has not yet pushed any operator images to your mirror registry (or not from this host)." \
		#"If your mirror registry was populated with images separately, you will need to apply the CatalogSources manually."

fi

# Note that if any operators fail to install after 600 seconds ... need to read this: https://access.redhat.com/solutions/6459071

# Nothing to apply is a No-op, not a success. An empty file is not a manifest.
if find "$PWD/day2-custom-manifests" -type f \( -name '*.yaml' -o -name '*.yml' \) -size +0c -print -quit 2>/dev/null | grep -q .; then
	# Custom waves can change workloads or nodes, and their gates can wait long.
	# During an upgrade they run after it, from aba day2.
	if [ "${opt_skip_manifests:-}" ]; then
		aba_info "Custom manifests are not applied during an upgrade. Run '$(aba_cmd day2)' after it completes to apply them."
		aba_progress "NOOP|manifests"
	else
		aba_progress "START|manifests"
		apply_custom_manifests
		aba_progress "DONE|manifests"
	fi
else
	aba_info "No custom manifests to apply (day2-custom-manifests/ is optional)"
	aba_progress "NOOP|manifests"
fi

# If we restarted the OSUS pod at the start, verify it's ready before finishing.
# The pod rebuilt in parallel with the day2 work above, so this wait is usually short.
if [ "$_osus_restarted" ]; then
	_osus_pod_ready() {
		local _ready
		_ready=$(oc get pod -n openshift-update-service -l app=osus \
			-o jsonpath='{.items[0].status.conditions[?(@.type=="Ready")].status}' 2>/dev/null) || return 1
		[ "$_ready" = "True" ]
	}
	if _osus_pod_ready; then
		aba_info "OSUS pod is ready — update graph refreshed"
	else
		aba_wait_show "Waiting for OSUS pod to be ready" 10 300 _osus_pod_ready || \
			aba_warn "OSUS pod did not become ready in 5 minutes — upgrade may need to wait for graph data"
		_osus_pod_ready && aba_info "OSUS pod is ready — update graph refreshed"
	fi
fi

aba_progress "START|stabilize"

aba_info "Day-2 configuration applied. Waiting for cluster to stabilize ..."

# Day2 changes (IDMS, CA trust, ITMS) trigger CO reconciliation and MCP rolling restarts.
# Wait for operators to settle so subsequent commands (e.g. day2-osus, upgrade) see a stable cluster.
aba_wait_show "Ensuring cluster operators are stable after day2 changes (Ctrl-C to skip)" 15 600 cluster_is_ready || true

# MCP restarts can outlast the CO stability check. Wait for nodes to finish updating
# so that CatalogSources are healthy before the user runs day2-osus or upgrade.
if ! mcp_is_updated; then
	aba_wait_show "Waiting for node updates to finish (mcp) (Ctrl-C to skip)" 15 900 mcp_is_updated || true
fi

aba_progress "DONE|stabilize"

aba_success "Day-2 configuration completed successfully."

exit 0

