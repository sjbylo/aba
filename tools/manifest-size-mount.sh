# Sourced by the manifest size tools. Not run on its own.
#
# Copy the named operators' catalog files out of the catalog index image.
# That image is pulled when it is not already local. Operator blobs are
# not downloaded. On success, configs is a directory of <operator>/.
# name and configs_tmp are left set for the caller's cleanup trap.

manifest_size_materialize_configs() {
	local image ops_file op
	# Same prefix the size table uses, so a line from this step names the catalog.
	size_say() { printf '%s v%s\t%s\n' "$catalog" "$version" "$1" >&2; }
	image="registry.redhat.io/redhat/${catalog}-index:v${version}"
	if ! podman image exists "$image"; then
		# The index image holds the catalog files. It is not the operator
		# blobs. Some catalogs are signed with a key this host does not
		# have, so the pull accepts the signature the way the catalog
		# download does.
		local policy
		local -a pull_auth=()
		policy=$(mktemp)
		echo '{"default":[{"type":"insecureAcceptAnything"}]}' > "$policy"
		if [ -n "${auth:-}" ] && [ -f "$auth" ]; then
			pull_auth=(--authfile "$auth")
		fi
		size_say "Pulling catalog image $image"
		if ! podman pull --signature-policy="$policy" "${pull_auth[@]}" "$image"; then
			rm -f "$policy"
			size_say "Could not pull $image"
			return 1
		fi
		rm -f "$policy"
	fi
	name="aba-manifest-sizes-$$"
	if ! podman create --name "$name" "$image" >/dev/null; then
		size_say "Could not create a container from $image"
		return 1
	fi
	configs_tmp=$(mktemp -d)
	configs=$configs_tmp
	ops_file=$(mktemp)
	for op in "${ops[@]}"; do
		printf '%s\n' "$op" >> "$ops_file"
	done
	MAN_MOUNT_NAME=$name
	MAN_CONFIGS_OUT=$configs
	MAN_OPS_FILE=$ops_file
	MAN_SIZE_PY=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/manifest_size.py
	export MAN_MOUNT_NAME MAN_CONFIGS_OUT MAN_OPS_FILE MAN_SIZE_PY
	export MAN_CATALOG="$catalog" MAN_VERSION="$version"
	if ! podman unshare bash -c '
		m=$(podman mount "$MAN_MOUNT_NAME") || exit 1
		while IFS= read -r op; do
			[ -n "$op" ] || continue
			src="$m/configs/$op"
			if [ ! -d "$src" ]; then
				# The directory is usually the package name. A few catalogs
				# use a different directory (job-set lives in jobset-operator).
				src=$(python3 "$MAN_SIZE_PY" find-package "$m/configs" "$op" || true)
			fi
			if [ -z "$src" ] || [ ! -d "$src" ]; then
				printf "%s v%s\tNo catalog configs for %s\n" "$MAN_CATALOG" "$MAN_VERSION" "$op" >&2
				continue
			fi
			mkdir -p "$MAN_CONFIGS_OUT/$op"
			cp -a "$src/." "$MAN_CONFIGS_OUT/$op/"
		done < "$MAN_OPS_FILE"
		podman umount "$MAN_MOUNT_NAME" >/dev/null 2>&1 || true
	'; then
		size_say "Could not read configs from $image"
		rm -f "$ops_file"
		return 1
	fi
	rm -f "$ops_file"
}
